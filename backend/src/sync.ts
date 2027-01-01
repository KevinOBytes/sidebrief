import type { Client } from './db.js';
import { inSpace } from './db.js';
import {
  InvalidInput, date, identifier, list, object, optionalDate, optionalText, text, whole,
} from './input.js';

const DELETED_TYPES = ['meeting', 'memory', 'space'] as const;
type DeletedType = (typeof DELETED_TYPES)[number];

function readTombstone(item: Record<string, unknown>, name: string) {
  const type = text(item.type, `${name}.type`) as DeletedType;
  if (!DELETED_TYPES.includes(type)) {
    throw new InvalidInput(`${name}.type must be one of ${DELETED_TYPES.join(', ')}`);
  }
  return { id: identifier(item.id, `${name}.id`), type };
}

function readTrack(item: Record<string, unknown>, name: string) {
  const sourceType = text(item.sourceType, `${name}.sourceType`);
  if (sourceType !== 'microphone' && sourceType !== 'systemAudio') {
    throw new InvalidInput(`${name}.sourceType must be microphone or systemAudio`);
  }
  return { id: identifier(item.id, `${name}.id`), sourceType };
}

function readSegment(item: Record<string, unknown>, name: string) {
  return {
    id: identifier(item.id, `${name}.id`),
    trackId: identifier(item.trackId, `${name}.trackId`),
    speakerLabel: text(item.speakerLabel, `${name}.speakerLabel`),
    text: text(item.text, `${name}.text`),
    translation: optionalText(item.translation, `${name}.translation`),
    startOffsetMs: whole(item.startOffsetMs, `${name}.startOffsetMs`),
    endOffsetMs: whole(item.endOffsetMs, `${name}.endOffsetMs`),
    revision: whole(item.revision, `${name}.revision`),
  };
}

function readSummary(value: unknown, name: string) {
  if (value === undefined || value === null) return null;
  const item = object(value, name);
  const array = (key: string) => {
    const content = item[key] ?? [];
    if (!Array.isArray(content)) throw new InvalidInput(`${name}.${key} must be a list`);
    return JSON.stringify(content).replaceAll('\\u0000', '');
  };
  return {
    id: identifier(item.id, `${name}.id`),
    version: whole(item.version, `${name}.version`),
    overview: text(item.overview, `${name}.overview`),
    keyPoints: array('keyPoints'),
    decisions: array('decisions'),
    actionItems: array('actionItems'),
    unresolvedQuestions: array('unresolvedQuestions'),
    followUpEmailDraft: optionalText(item.followUpEmailDraft, `${name}.followUpEmailDraft`),
  };
}

function readMeeting(item: Record<string, unknown>, name: string) {
  const meeting = {
    id: identifier(item.id, `${name}.id`),
    title: text(item.title, `${name}.title`),
    scheduledStartTime: optionalDate(item.scheduledStartTime, `${name}.scheduledStartTime`),
    actualStartTime: optionalDate(item.actualStartTime, `${name}.actualStartTime`),
    actualEndTime: optionalDate(item.actualEndTime, `${name}.actualEndTime`),
    state: text(item.state, `${name}.state`),
    agenda: text(item.agenda ?? '', `${name}.agenda`),
    sensitivity: text(item.sensitivity ?? 'internal', `${name}.sensitivity`),
    version: whole(item.version, `${name}.version`),
    tracks: list(item.tracks, `${name}.tracks`, readTrack),
    segments: list(item.segments, `${name}.segments`, readSegment),
    summary: readSummary(item.summary, `${name}.summary`),
  };
  const tracks = new Set(meeting.tracks.map((track) => track.id));
  if (meeting.segments.some((segment) => !tracks.has(segment.trackId))) {
    throw new InvalidInput(`${name}.segments must use tracks listed in ${name}.tracks`);
  }
  if (new Set(meeting.segments.map((segment) => segment.id)).size !== meeting.segments.length) {
    throw new InvalidInput(`${name}.segments must have different ids`);
  }
  return meeting;
}

function readFact(item: Record<string, unknown>, name: string) {
  return {
    id: identifier(item.id, `${name}.id`),
    category: text(item.category, `${name}.category`),
    key: text(item.key, `${name}.key`),
    value: text(item.value, `${name}.value`),
    source: text(item.source, `${name}.source`),
    isPinned: item.isPinned === true,
    createdAt: date(item.createdAt, `${name}.createdAt`),
    updatedAt: date(item.updatedAt, `${name}.updatedAt`),
  };
}

export function readSyncRequest(body: unknown) {
  const request = object(body, 'body');
  const spaceId = identifier(request.spaceId, 'spaceId');
  const tombstones = list(request.tombstones, 'tombstones', readTombstone);
  if (tombstones.some((item) => item.type === 'space' && item.id !== spaceId)) {
    throw new InvalidInput('A request can delete only its own space');
  }
  return {
    spaceId,
    spaceName: optionalText(request.spaceName, 'spaceName') ?? spaceId,
    meetings: list(request.meetings, 'meetings', readMeeting),
    facts: list(request.facts, 'facts', readFact),
    tombstones,
  };
}

export type SyncRequest = ReturnType<typeof readSyncRequest>;

export interface SyncResult {
  saved: number;
  deleted: number;
  /** Items that were deleted before, on this Mac or another. They were not saved again. */
  alreadyDeleted: string[];
}

/**
 * Stores one batch. Sending the same batch again changes nothing, and anything
 * deleted before stays deleted, whatever an older copy of it says.
 */
export async function applySync(request: SyncRequest): Promise<SyncResult> {
  const { spaceId } = request;
  return inSpace(spaceId, async (client) => {
    for (const item of request.tombstones) await applyTombstone(client, spaceId, item);

    const deleted = await client.query('SELECT entity_type, id FROM tombstones WHERE space_id = $1', [spaceId]);
    const gone = new Set(deleted.rows.map((row) => `${row.entity_type}:${row.id}`));
    const result: SyncResult = { saved: 0, deleted: request.tombstones.length, alreadyDeleted: [] };

    if (gone.has(`space:${spaceId}`)) {
      result.alreadyDeleted = [...request.meetings, ...request.facts].map((item) => item.id);
      return result;
    }
    if (request.meetings.length || request.facts.length) {
      await client.query(
        `INSERT INTO spaces (id, name) VALUES ($1, $2)
         ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name, updated_at = NOW()`,
        [spaceId, request.spaceName]
      );
    }
    for (const meeting of request.meetings) {
      if (gone.has(`meeting:${meeting.id}`)) result.alreadyDeleted.push(meeting.id);
      else {
        await saveMeeting(client, spaceId, meeting);
        result.saved += 1;
      }
    }
    for (const fact of request.facts) {
      if (gone.has(`memory:${fact.id}`)) result.alreadyDeleted.push(fact.id);
      else {
        await saveFact(client, spaceId, fact);
        result.saved += 1;
      }
    }
    return result;
  });
}

async function applyTombstone(client: Client, spaceId: string, item: { id: string; type: DeletedType }) {
  await client.query(
    `INSERT INTO tombstones (id, entity_type, space_id) VALUES ($1, $2, $3)
     ON CONFLICT (space_id, entity_type, id) DO NOTHING`,
    [item.id, item.type, spaceId]
  );
  if (item.type === 'space') {
    await client.query('DELETE FROM spaces WHERE id = $1', [spaceId]);
  } else {
    const table = item.type === 'meeting' ? 'meetings' : 'memory_facts';
    await client.query(`DELETE FROM ${table} WHERE id = $1 AND space_id = $2`, [item.id, spaceId]);
  }
}

async function saveMeeting(client: Client, spaceId: string, meeting: SyncRequest['meetings'][number]) {
  const stored = await client.query(
    `INSERT INTO meetings (id, space_id, title, scheduled_start_time, actual_start_time, actual_end_time,
                           state, agenda, sensitivity, version)
     VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)
     ON CONFLICT (id) DO UPDATE SET
       title = EXCLUDED.title, scheduled_start_time = EXCLUDED.scheduled_start_time,
       actual_start_time = EXCLUDED.actual_start_time, actual_end_time = EXCLUDED.actual_end_time,
       state = EXCLUDED.state, agenda = EXCLUDED.agenda, sensitivity = EXCLUDED.sensitivity,
       version = EXCLUDED.version, updated_at = NOW()
     WHERE meetings.space_id = EXCLUDED.space_id
     RETURNING id`,
    [meeting.id, spaceId, meeting.title, meeting.scheduledStartTime, meeting.actualStartTime,
      meeting.actualEndTime, meeting.state, meeting.agenda, meeting.sensitivity, meeting.version]
  );
  requireOwn(stored.rows.length, 1, 'meeting');

  for (const track of meeting.tracks) {
    const saved = await client.query(
      `INSERT INTO audio_tracks (id, meeting_id, source_type, device_name, stream_epoch)
       VALUES ($1, $2, $3, '', 0)
       ON CONFLICT (id) DO UPDATE SET source_type = EXCLUDED.source_type
       WHERE audio_tracks.meeting_id = EXCLUDED.meeting_id
       RETURNING id`,
      [track.id, meeting.id, track.sourceType]
    );
    requireOwn(saved.rows.length, 1, 'track');
  }

  if (meeting.segments.length) {
    // The words and the name can change without a new revision, so an equal revision also updates.
    await client.query(
      `INSERT INTO transcript_segments (id, meeting_id, track_id, speaker_label, text, translation,
                                        start_offset_ms, end_offset_ms, is_provisional, revision)
       SELECT s.id, $1, s."trackId", s."speakerLabel", s.text, s.translation,
              s."startOffsetMs", s."endOffsetMs", FALSE, s.revision
       FROM jsonb_to_recordset($2::jsonb) AS s(
         id TEXT, "trackId" TEXT, "speakerLabel" TEXT, text TEXT, translation TEXT,
         "startOffsetMs" BIGINT, "endOffsetMs" BIGINT, revision INT)
       ON CONFLICT (id) DO UPDATE SET
         speaker_label = EXCLUDED.speaker_label, text = EXCLUDED.text, translation = EXCLUDED.translation,
         start_offset_ms = EXCLUDED.start_offset_ms, end_offset_ms = EXCLUDED.end_offset_ms,
         revision = EXCLUDED.revision, updated_at = NOW()
       WHERE transcript_segments.meeting_id = EXCLUDED.meeting_id
         AND transcript_segments.revision <= EXCLUDED.revision`,
      [meeting.id, JSON.stringify(meeting.segments)]
    );
    const own = await client.query(
      `SELECT COUNT(*)::int AS count FROM transcript_segments WHERE meeting_id = $1 AND id = ANY($2::text[])`,
      [meeting.id, meeting.segments.map((segment) => segment.id)]
    );
    requireOwn(own.rows[0].count, meeting.segments.length, 'transcript line');
  }

  const { summary } = meeting;
  if (summary) {
    await client.query('DELETE FROM meeting_summaries WHERE meeting_id = $1', [meeting.id]);
    const saved = await client.query(
      `INSERT INTO meeting_summaries (id, meeting_id, version, overview, key_points, decisions, action_items,
                                      unresolved_questions, follow_up_email_draft)
       VALUES ($1, $2, $3, $4, $5::jsonb, $6::jsonb, $7::jsonb, $8::jsonb, $9)
       ON CONFLICT (id) DO NOTHING RETURNING id`,
      [summary.id, meeting.id, summary.version, summary.overview, summary.keyPoints, summary.decisions,
        summary.actionItems, summary.unresolvedQuestions, summary.followUpEmailDraft]
    );
    requireOwn(saved.rows.length, 1, 'summary');
  }
}

async function saveFact(client: Client, spaceId: string, fact: SyncRequest['facts'][number]) {
  await client.query(
    `INSERT INTO memory_facts (id, space_id, category, key, value, source, is_pinned, created_at, updated_at)
     VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9)
     ON CONFLICT (id) DO UPDATE SET
       category = EXCLUDED.category, key = EXCLUDED.key, value = EXCLUDED.value, source = EXCLUDED.source,
       is_pinned = EXCLUDED.is_pinned, updated_at = EXCLUDED.updated_at
     WHERE memory_facts.space_id = EXCLUDED.space_id AND memory_facts.updated_at <= EXCLUDED.updated_at`,
    [fact.id, spaceId, fact.category, fact.key, fact.value, fact.source, fact.isPinned, fact.createdAt, fact.updatedAt]
  );
  const own = await client.query('SELECT 1 FROM memory_facts WHERE id = $1 AND space_id = $2', [fact.id, spaceId]);
  requireOwn(own.rows.length, 1, 'fact');
}

/** An id that already belongs to another space or meeting must fail, not be skipped in silence. */
function requireOwn(found: number, expected: number, what: string) {
  if (found !== expected) throw new InvalidInput(`A ${what} in this batch uses an id that belongs elsewhere`);
}
