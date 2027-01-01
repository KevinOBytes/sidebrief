// These tests write to the database in TEST_DATABASE_URL, which must have db/schema.sql applied.
// They are skipped without it, and never use the real database's setting.
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { after, before, beforeEach, describe, test } from 'node:test';
import pg from 'pg';
import Stripe from 'stripe';
import { useDatabase } from '../dist/db.js';
import { TOKEN, call } from './helpers.js';

const connectionString = process.env.TEST_DATABASE_URL;

describe('with a database', { skip: connectionString ? false : 'TEST_DATABASE_URL is not set' }, () => {
  let pool;
  let space;
  const id = (name) => `${space}-${name}`;
  const rows = async (sql, params) => (await pool.query(sql, params)).rows;

  before(() => {
    process.env.SIDEBRIEF_API_TOKEN = TOKEN;
    pool = new pg.Pool({ connectionString });
    useDatabase(pool);
  });
  beforeEach(() => { space = `test-${crypto.randomUUID()}`; });
  after(async () => {
    await pool.query("DELETE FROM spaces WHERE id LIKE 'test-%'");
    await pool.query("DELETE FROM tombstones WHERE space_id LIKE 'test-%'");
    await pool.query("DELETE FROM licenses WHERE email LIKE 'test-%@example.com'");
    await pool.query("DELETE FROM users WHERE email LIKE 'test-%@example.com'");
    await pool.end();
  });

  const meeting = (changes = {}) => ({
    id: id('meeting'), title: 'Roadmap', state: 'completed', version: 1,
    actualStartTime: '2026-12-01T10:00:00Z', actualEndTime: '2026-12-01T10:30:00Z',
    tracks: [{ id: id('mic'), sourceType: 'microphone' }, { id: id('system'), sourceType: 'systemAudio' }],
    segments: [
      { id: id('s1'), trackId: id('mic'), speakerLabel: 'You', text: 'The launch moves to March.', startOffsetMs: 0, endOffsetMs: 900, revision: 1 },
      { id: id('s2'), trackId: id('system'), speakerLabel: 'Speaker 1', text: 'Bonjour', translation: 'Hello', startOffsetMs: 1000, endOffsetMs: 1900, revision: 1 },
    ],
    summary: { id: id('summary'), version: 1, overview: 'Launch is in March.', keyPoints: ['March'], decisions: [{ title: 'Move launch' }] },
    ...changes,
  });
  const fact = (changes = {}) => ({
    id: id('fact'), category: 'Project', key: 'Launch', value: 'The budget is approved', source: 'manual', isPinned: true,
    createdAt: '2026-12-01T10:00:00Z', updatedAt: '2026-12-01T10:00:00Z', ...changes,
  });
  const sync = async (body, status = 200) => {
    const response = await call('POST', '/api/v1/sync', { body: { spaceId: space, spaceName: 'Test', ...body }, token: TOKEN });
    const answer = await response.json();
    assert.equal(response.status, status, JSON.stringify(answer));
    return answer;
  };

  test('the same batch twice stores everything once', async () => {
    const batch = { meetings: [meeting()], facts: [fact()] };
    assert.equal((await sync(batch)).saved, 2);
    assert.equal((await sync(batch)).saved, 2);
    const lines = await rows('SELECT speaker_label, translation FROM transcript_segments WHERE meeting_id = $1 ORDER BY start_offset_ms', [id('meeting')]);
    assert.deepEqual(lines, [{ speaker_label: 'You', translation: null }, { speaker_label: 'Speaker 1', translation: 'Hello' }]);
    const [summary] = await rows('SELECT overview, decisions FROM meeting_summaries WHERE meeting_id = $1', [id('meeting')]);
    assert.deepEqual(summary, { overview: 'Launch is in March.', decisions: [{ title: 'Move launch' }] });
  });

  test('a renamed speaker and a new summary replace the old ones', async () => {
    await sync({ meetings: [meeting()] });
    const changed = meeting({ summary: { id: id('summary-2'), version: 2, overview: 'New' } });
    changed.segments[1].speakerLabel = 'Ana';
    await sync({ meetings: [changed] });
    const names = await rows('SELECT speaker_label FROM transcript_segments WHERE id = $1', [id('s2')]);
    assert.equal(names[0].speaker_label, 'Ana');
    assert.deepEqual(await rows('SELECT overview FROM meeting_summaries WHERE meeting_id = $1', [id('meeting')]), [{ overview: 'New' }]);
  });

  test('an older copy never replaces a newer one', async () => {
    const newer = meeting();
    newer.segments[0] = { ...newer.segments[0], text: 'Corrected', revision: 3 };
    await sync({ meetings: [newer], facts: [fact({ value: 'New', updatedAt: '2026-12-05T10:00:00Z' })] });
    await sync({ meetings: [meeting()], facts: [fact({ value: 'Old' })] });
    assert.equal((await rows('SELECT text FROM transcript_segments WHERE id = $1', [id('s1')]))[0].text, 'Corrected');
    assert.equal((await rows('SELECT value FROM memory_facts WHERE id = $1', [id('fact')]))[0].value, 'New');
  });

  test('deleted items stay deleted when a stale Mac sends them again', async () => {
    await sync({ meetings: [meeting()], facts: [fact()] });
    await sync({ tombstones: [{ id: id('meeting'), type: 'meeting' }, { id: id('fact'), type: 'memory' }] });
    const answer = await sync({ meetings: [meeting()], facts: [fact()] });
    assert.deepEqual(answer.alreadyDeleted, [id('meeting'), id('fact')]);
    for (const table of ['meetings', 'memory_facts']) {
      assert.equal((await rows(`SELECT id FROM ${table} WHERE space_id = $1`, [space])).length, 0, table);
    }
    assert.equal((await rows('SELECT id FROM transcript_segments WHERE meeting_id = $1', [id('meeting')])).length, 0);
  });

  test('deleting a space removes all of it for good', async () => {
    await sync({ meetings: [meeting()] });
    await sync({ tombstones: [{ id: space, type: 'space' }] });
    assert.deepEqual((await sync({ meetings: [meeting()] })).alreadyDeleted, [id('meeting')]);
    assert.equal((await rows('SELECT id FROM spaces WHERE id = $1', [space])).length, 0);
  });

  test('one space cannot read, change or delete another', async () => {
    const owner = space;
    const theirs = { meetings: [meeting()], facts: [fact()] };
    await sync(theirs);
    space = `${owner}-other`;
    await sync(theirs, 400);
    await sync({ facts: theirs.facts }, 400);
    await sync({ tombstones: [{ id: theirs.meetings[0].id, type: 'meeting' }, { id: theirs.facts[0].id, type: 'memory' }] });
    const stolen = meeting({ segments: [{ ...theirs.meetings[0].segments[0], trackId: `${space}-mic`, text: 'Taken over' }] });
    await sync({ meetings: [stolen] }, 400);

    assert.equal((await rows('SELECT title FROM meetings WHERE space_id = $1', [owner])).length, 1);
    assert.equal((await rows('SELECT text FROM transcript_segments WHERE id = $1', [`${owner}-s1`]))[0].text, 'The launch moves to March.');
    const found = await call('POST', '/api/v1/search', {
      body: { spaceId: space, additionalAllowedSpaces: [owner], query: 'launch' }, token: TOKEN,
    });
    assert.deepEqual(await found.json(), { results: [] });
    const facts = await call('GET', `/api/v1/memory?spaceId=${space}`, { token: TOKEN });
    assert.deepEqual(await facts.json(), { facts: [] });
  });

  test('a batch that fails halfway stores nothing', async () => {
    const other = { ...meeting(), id: id('second'), tracks: meeting().tracks };
    await sync({ meetings: [meeting(), other] }, 400);
    assert.equal((await rows('SELECT id FROM meetings WHERE space_id = $1', [space])).length, 0);
  });

  test('search finds transcript lines and facts', async () => {
    await sync({ meetings: [meeting()], facts: [fact()] });
    const response = await call('POST', '/api/v1/search', { body: { spaceId: space, query: 'launch' }, token: TOKEN });
    const { results } = await response.json();
    assert.deepEqual(results.map((item) => item.type).sort(), ['memory', 'transcript']);
    assert.equal(results.find((item) => item.type === 'transcript').startOffsetMs, 0);
  });

  test('a paid checkout makes one licence however often Stripe repeats it', async (t) => {
    process.env.STRIPE_SECRET_KEY = 'sk_test_x';
    process.env.STRIPE_WEBHOOK_SECRET = 'whsec_test';
    t.mock.method(console, 'error', () => {});
    const email = `${space}@example.com`;
    const stripe = new Stripe('sk_test_x');
    const send = (paymentStatus) => {
      const body = JSON.stringify({
        id: 'evt_1', object: 'event', type: 'checkout.session.completed',
        data: { object: { id: `cs_${space}`, payment_status: paymentStatus, customer_details: { email } } },
      });
      const signature = stripe.webhooks.generateTestHeaderString({ payload: body, secret: 'whsec_test' });
      return call('POST', '/api/v1/checkout/webhook', { body, headers: { 'stripe-signature': signature } });
    };
    const licences = () => rows('SELECT license_key, emailed_at FROM licenses WHERE email = $1', [email]);

    assert.equal((await send('unpaid')).status, 200);
    assert.equal((await licences()).length, 0);

    // No email is set up here, so Stripe has to be told to try again, and the key must not change.
    assert.equal((await send('paid')).status, 500);
    const [first] = await licences();
    assert.equal((await send('paid')).status, 500);
    assert.deepEqual(await licences(), [first]);
    assert.equal(first.emailed_at, null);

    await pool.query('UPDATE licenses SET emailed_at = NOW() WHERE email = $1', [email]);
    const done = await send('paid');
    assert.equal(done.status, 200);
    assert.doesNotMatch(await done.text(), /SB-/);

    const activated = await call('POST', '/api/v1/license/activate', { body: { licenseKey: first.license_key, hardwareUuid: 'mac' } });
    assert.equal((await activated.json()).valid, true);
    const known = await call('POST', '/api/v1/auth/magic-link', { body: { email } });
    const unknown = await call('POST', '/api/v1/auth/magic-link', { body: { email: 'nobody@example.com' } });
    assert.equal(await known.text(), await unknown.text());
  });
});
