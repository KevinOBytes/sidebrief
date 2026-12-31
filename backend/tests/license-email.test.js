// Sends through a small mail server on this computer, so the settings must be in place before the app loads.
import assert from 'node:assert/strict';
import net from 'node:net';
import { after, test } from 'node:test';

let delivered = 0;
const mail = net.createServer((socket) => {
  let inMessage = false;
  socket.write('220 test\r\n');
  socket.on('data', (data) => {
    const input = data.toString();
    if (inMessage) {
      if (!input.endsWith('\r\n.\r\n')) return;
      inMessage = false;
      delivered += 1;
      socket.write('250 ok\r\n');
    } else if (/^EHLO/i.test(input)) socket.write('250-test\r\n250 AUTH PLAIN\r\n');
    else if (/^AUTH/i.test(input)) socket.write('235 ok\r\n');
    else if (/^DATA/i.test(input)) { inMessage = true; socket.write('354 go\r\n'); }
    else if (/^QUIT/i.test(input)) socket.end('221 bye\r\n');
    else socket.write('250 ok\r\n');
  });
  socket.on('error', () => {});
});
await new Promise((ready) => mail.listen(0, '127.0.0.1', ready));
after(() => mail.close());

delete process.env.RESEND_API_KEY;
process.env.EMAIL_SMTP_HOST = '127.0.0.1';
process.env.EMAIL_SMTP_PORT = String(mail.address().port);
process.env.EMAIL_ADDRESS = 'sender@example.com';
process.env.EMAIL_PASSWORD = 'x';
const { useDatabase } = await import('../dist/db.js');
const { call } = await import('./helpers.js');

test('asking again and again does not flood a buyer with email', async (t) => {
  const license = { id: 'l1', email: 'buyer@example.com', license_key: 'SB-TEST', status: 'active' };
  useDatabase({ connect: async () => ({ query: async () => ({ rows: [license], rowCount: 1 }), release() {} }) });
  t.after(() => useDatabase(null));
  let now = Date.now();
  t.mock.method(Date, 'now', () => now);
  const ask = async () => {
    const answer = await call('POST', '/api/v1/auth/magic-link', { body: { email: license.email } });
    assert.equal(answer.status, 200);
    await new Promise((done) => setTimeout(done, 200));
    return answer.text();
  };

  const first = await ask();
  assert.equal(delivered, 1);
  assert.equal(await ask(), first);
  assert.equal(delivered, 1);
  now += 5 * 60 * 1000;
  await ask();
  assert.equal(delivered, 2);
});
