import { inSpace } from './db.js';

export interface SearchResult {
  id: string;
  type: 'transcript' | 'memory';
  title: string;
  snippet: string;
  meetingId?: string;
  startOffsetMs?: number;
}

/** Full-text search over one space's transcripts and remembered facts, best match first. */
export async function search(spaceId: string, words: string, limit: number): Promise<SearchResult[]> {
  const rows = await inSpace(spaceId, async (client) => {
    const found = await client.query(
      `WITH wanted AS (SELECT websearch_to_tsquery('english', $2) AS q)
       SELECT * FROM (
         SELECT s.id, 'transcript' AS type, m.title, s.text AS snippet, m.id AS meeting_id,
                s.start_offset_ms::float8 AS start_offset_ms, ts_rank_cd(s.search_vector, wanted.q) AS rank
         FROM transcript_segments s JOIN meetings m ON m.id = s.meeting_id, wanted
         WHERE m.space_id = $1 AND s.search_vector @@ wanted.q
         UNION ALL
         SELECT f.id, 'memory', f.key, f.value, NULL, NULL,
                ts_rank_cd(to_tsvector('english', f.key || ' ' || f.value), wanted.q)
         FROM memory_facts f, wanted
         WHERE f.space_id = $1 AND to_tsvector('english', f.key || ' ' || f.value) @@ wanted.q
       ) results
       ORDER BY rank DESC, id LIMIT $3`,
      [spaceId, words, limit]
    );
    return found.rows;
  });
  return rows.map((row) => ({
    id: row.id,
    type: row.type,
    title: row.title,
    snippet: row.snippet,
    ...(row.meeting_id ? { meetingId: row.meeting_id, startOffsetMs: row.start_offset_ms } : {}),
  }));
}
