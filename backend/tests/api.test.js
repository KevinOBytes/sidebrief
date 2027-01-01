// These tests need no database, keys or network.
import assert from 'node:assert/strict';
import { afterEach, beforeEach, test } from 'node:test';
import { useDatabase } from '../dist/db.js';
import { sendEmail } from '../dist/email.js';
import { checkUpdate, isNewerVersion } from '../dist/updates.js';
import { TOKEN, call } from './helpers.js';

const SETTINGS = ['SIDEBRIEF_API_TOKEN', 'STRIPE_SECRET_KEY', 'STRIPE_WEBHOOK_SECRET', 'NEON_DATABASE_URL',
  'DATABASE_URL', 'SIDEBRIEF_PUBLIC_URL', 'ELEVENLABS_API_KEY'];
let saved;

beforeEach(() => {
  saved = Object.fromEntries(SETTINGS.map((name) => [name, process.env[name]]));
  for (const name of SETTINGS) delete process.env[name];
  useDatabase({ connect: () => assert.fail('This request must not reach the database') });
});

afterEach(() => {
  for (const [name, value] of Object.entries(saved)) {
    if (value === undefined) delete process.env[name];
    else process.env[name] = value;
  }
  useDatabase(null);
});

const PROTECTED = [
  ['POST', '/api/v1/sync', { spaceId: 'a' }],
  ['POST', '/api/v1/search', { spaceId: 'a', query: 'budget' }],
  ['GET', '/api/v1/memory?spaceId=a'],
];

test('meeting data is closed while the server has no token, or a short one', async () => {
  for (const configured of [undefined, 'short']) {
    if (configured) process.env.SIDEBRIEF_API_TOKEN = configured;
    for (const [method, path, body] of PROTECTED) {
      assert.equal((await call(method, path, { body, token: configured })).status, 503, path);
    }
  }
});

test('meeting data needs the right token', async () => {
  process.env.SIDEBRIEF_API_TOKEN = TOKEN;
  for (const [method, path, body] of PROTECTED) {
    assert.equal((await call(method, path, { body })).status, 401, path);
    assert.equal((await call(method, path, { body, token: `${TOKEN}x` })).status, 401, path);
    const basic = await call(method, path, { body, headers: { Authorization: `Basic ${TOKEN}` } });
    assert.equal(basic.status, 401, path);
  }
});

test('routes that gave out keys or only pretended to work are gone', async () => {
  process.env.SIDEBRIEF_API_TOKEN = TOKEN;
  process.env.ELEVENLABS_API_KEY = 'secret-provider-key';
  for (const [method, path] of [
    ['POST', '/api/v1/auth/broker-stt'], ['POST', '/api/v1/storage/grant-upload'],
    ['POST', '/api/v1/connectors/github/sync'], ['DELETE', '/api/v1/memory/some-id'],
  ]) {
    const response = await call(method, path, { token: TOKEN });
    assert.equal(response.status, 404, path);
    assert.doesNotMatch(await response.text(), /secret-provider-key/);
  }
});

test('downloads never leave their folder', async () => {
  for (const name of ['..%2Fpackage.json', '..%2Fbackend%2Fpackage.json', '%2e%2e%2f.env', '%2Fetc%2Fpasswd',
    '..%5Cpackage.json', 'package.json']) {
    assert.equal((await call('GET', `/downloads/${name}`)).status, 404, name);
  }
});

test('nothing is sold and no licence is issued until payments are set up', async () => {
  const event = { type: 'checkout.session.completed', data: { object: { id: 'cs_1', payment_status: 'paid' } } };
  for (const secretKey of [undefined, 'sk_test_x']) {
    if (secretKey) process.env.STRIPE_SECRET_KEY = secretKey;
    assert.equal((await call('POST', '/api/v1/checkout/create-session', { body: {} })).status, 503);
    assert.equal((await call('POST', '/api/v1/checkout/webhook', { body: event })).status, 503);
  }
});

test('a webhook that Stripe did not sign is refused', async () => {
  process.env.STRIPE_SECRET_KEY = 'sk_test_x';
  process.env.STRIPE_WEBHOOK_SECRET = 'whsec_test';
  const response = await call('POST', '/api/v1/checkout/webhook', {
    body: { type: 'checkout.session.completed' }, headers: { 'stripe-signature': 't=1,v1=bad' },
  });
  assert.equal(response.status, 400);
});

test('bad requests are explained, and server errors are not', async () => {
  process.env.SIDEBRIEF_API_TOKEN = TOKEN;
  const cases = [
    'not json', [], {}, { spaceId: 5 }, { spaceId: 'a', meetings: {} },
    { spaceId: 'a', tombstones: [{ id: 'b', type: 'space' }] },
    { spaceId: 'a', tombstones: [{ id: 'b', type: 'users' }] },
    { spaceId: 'a', meetings: [{ id: 'm', title: 't', state: 'completed', version: 1,
      segments: [{ id: 's', trackId: 'unlisted', speakerLabel: 'You', text: 'x', startOffsetMs: 0, endOffsetMs: 1, revision: 1 }] }] },
  ];
  for (const body of cases) {
    assert.equal((await call('POST', '/api/v1/sync', { body, token: TOKEN })).status, 400, JSON.stringify(body));
  }

  useDatabase({ connect: async () => { throw new Error('host db.internal refused user admin'); } });
  const log = console.error;
  console.error = () => {};
  try {
    const failed = await call('POST', '/api/v1/sync', { body: { spaceId: 'a' }, token: TOKEN });
    assert.equal(failed.status, 500);
    assert.doesNotMatch(await failed.text(), /db\.internal|admin/);
  } finally {
    console.error = log;
  }
});

test('an email that nobody sent is an error', async () => {
  await assert.rejects(sendEmail({ to: 'someone@example.com', subject: 'x', html: 'x' }), /No email was sent/);
});

test('an update is offered only when it is newer and can be downloaded', async () => {
  assert.equal(isNewerVersion('1.10.0', '1.9.9'), true);
  assert.equal(isNewerVersion('1.0.0', 'v1.0.0'), false);
  assert.equal(checkUpdate('1.0.0', 'https://example.com', true).hasUpdate, true);
  assert.equal(checkUpdate('1.0.0', 'https://example.com', false).hasUpdate, false);
  assert.equal(checkUpdate('99.0.0', 'https://example.com', true).hasUpdate, false);
  assert.equal((await call('GET', '/api/v1/updates/check?version=1.0.0')).status, 200);
});

test('the website is served', async () => {
  for (const path of ['/health', '/', '/success', '/docs', '/style.css']) {
    assert.equal((await call('GET', path)).status, 200, path);
  }
});
