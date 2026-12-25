import crypto from 'crypto';
import type { MiddlewareHandler } from 'hono';

const MINIMUM_TOKEN_LENGTH = 32;

function digest(value: string): Buffer {
  return crypto.createHash('sha256').update(value).digest();
}

/**
 * Lets a request through only with the server's own token. Without a token configured,
 * nothing gets through: meeting data must never be readable because a setting was forgotten.
 */
export const requireToken: MiddlewareHandler = async (c, next) => {
  const expected = process.env.SIDEBRIEF_API_TOKEN ?? '';
  if (expected.length < MINIMUM_TOKEN_LENGTH) {
    return c.json(
      { error: `Set SIDEBRIEF_API_TOKEN to at least ${MINIMUM_TOKEN_LENGTH} characters on the server.` },
      503
    );
  }
  const [scheme, token] = (c.req.header('authorization') ?? '').split(' ', 2);
  const matches =
    scheme?.toLowerCase() === 'bearer' && crypto.timingSafeEqual(digest(token ?? ''), digest(expected));
  if (!matches) {
    c.header('WWW-Authenticate', 'Bearer');
    return c.json({ error: 'The access token is missing or wrong.' }, 401);
  }
  await next();
};
