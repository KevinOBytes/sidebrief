import { fileURLToPath } from 'url';
import { serve } from '@hono/node-server';
import { Hono, type Context } from 'hono';
import { bodyLimit } from 'hono/body-limit';
import { requireToken } from './auth.js';
import { DatabaseNotConfigured, inSpace } from './db.js';
import { InvalidInput, identifier, object, optionalText, text } from './input.js';
import {
  PaymentsNotConfigured, activateLicense, createCheckoutSession, handleStripeWebhook, requestMagicLink,
  validateLicense,
} from './licensing.js';
import { search } from './retrieval.js';
import { downloadExists, serveSite } from './site.js';
import { applySync, readSyncRequest } from './sync.js';
import { LATEST_RELEASE, checkUpdate, getAppcastFeed } from './updates.js';

const app = new Hono();
const MEGABYTE = 1024 * 1024;

app.onError((error, c) => {
  if (error instanceof InvalidInput) return c.json({ error: error.message }, 400);
  if (error instanceof DatabaseNotConfigured || error instanceof PaymentsNotConfigured) {
    return c.json({ error: error.message }, 503);
  }
  // Details go to the server's log only: they can name tables, hosts or people.
  console.error(`${c.req.method} ${c.req.path} failed:`, error);
  return c.json({ error: 'Something went wrong on the server.' }, 500);
});

async function readBody(c: Context): Promise<Record<string, unknown>> {
  try {
    return object(await c.req.json(), 'body');
  } catch (error) {
    if (error instanceof InvalidInput) throw error;
    throw new InvalidInput('The request must contain JSON');
  }
}

function origin(c: Context): string {
  return process.env.SIDEBRIEF_PUBLIC_URL?.replace(/\/+$/, '') || new URL(c.req.url).origin;
}

app.get('/health', (c) => c.json({ status: 'ok', service: 'sidebrief-api' }));

// Meeting data. Every route here needs the server's token.
app.use('/api/v1/sync', requireToken, bodyLimit({ maxSize: 20 * MEGABYTE }));
app.use('/api/v1/search', requireToken, bodyLimit({ maxSize: MEGABYTE }));
app.use('/api/v1/memory', requireToken);

app.post('/api/v1/sync', async (c) => c.json(await applySync(readSyncRequest(await readBody(c)))));

app.post('/api/v1/search', async (c) => {
  const body = await readBody(c);
  const words = text(body.query, 'query').trim();
  if (!words) throw new InvalidInput('query must not be empty');
  const limit = Math.min(Math.max(Math.trunc(Number(body.limit)) || 10, 1), 50);
  return c.json({ results: await search(identifier(body.spaceId, 'spaceId'), words, limit) });
});

app.get('/api/v1/memory', async (c) => {
  const spaceId = identifier(c.req.query('spaceId'), 'spaceId');
  const facts = await inSpace(spaceId, async (client) => {
    const found = await client.query(
      `SELECT id, category, key, value, source, is_pinned AS "isPinned", updated_at AS "updatedAt"
       FROM memory_facts WHERE space_id = $1 ORDER BY is_pinned DESC, updated_at DESC`,
      [spaceId]
    );
    return found.rows;
  });
  return c.json({ facts });
});

// Buying and licences.
app.use('/api/v1/checkout/*', bodyLimit({ maxSize: MEGABYTE }));
app.use('/api/v1/license/*', bodyLimit({ maxSize: MEGABYTE }));
app.use('/api/v1/auth/*', bodyLimit({ maxSize: MEGABYTE }));

app.post('/api/v1/checkout/create-session', async (c) => {
  const email = optionalText((await readBody(c)).email, 'email') || undefined;
  return c.json(await createCheckoutSession({ email, origin: origin(c) }));
});

app.post('/api/v1/checkout/webhook', async (c) => {
  await handleStripeWebhook(await c.req.text(), c.req.header('stripe-signature') ?? '');
  return c.json({ received: true });
});

function caller(c: Context) {
  return { ipAddress: c.req.header('x-forwarded-for'), userAgent: c.req.header('user-agent') };
}

app.post('/api/v1/license/activate', async (c) => {
  const body = await readBody(c);
  const result = await activateLicense({
    licenseKey: identifier(body.licenseKey, 'licenseKey'),
    hardwareUuid: optionalText(body.hardwareUuid, 'hardwareUuid') ?? undefined,
    machineName: optionalText(body.machineName, 'machineName') ?? undefined,
    ...caller(c),
  });
  return c.json(result, result.valid ? 200 : 400);
});

app.get('/api/v1/license/validate', async (c) =>
  c.json(await validateLicense({
    licenseKey: identifier(c.req.query('key'), 'key'),
    hardwareUuid: c.req.query('hwid'),
    machineName: c.req.query('machineName'),
    ...caller(c),
  }))
);

app.post('/api/v1/auth/magic-link', async (c) =>
  c.json(await requestMagicLink(text((await readBody(c)).email, 'email')))
);

// Updates.
app.get('/api/v1/updates/check', async (c) => {
  const available = await downloadExists(LATEST_RELEASE.file);
  return c.json(checkUpdate(c.req.query('version') ?? '1.0.0', origin(c), available));
});

app.get('/api/v1/updates/appcast.json', async (c) =>
  c.json(getAppcastFeed(origin(c), await downloadExists(LATEST_RELEASE.file)))
);

serveSite(app);

export default app;

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const port = parseInt(process.env.PORT || process.env.SIDEBRIEF_API_PORT || '3100', 10);
  serve({ fetch: app.fetch, port }, () => console.log(`Sidebrief API listening on port ${port}`));
}
