import app from '../dist/index.js';

export const TOKEN = 'test-token-that-is-long-enough-to-use';

export function call(method, path, { body, token, headers = {} } = {}) {
  return app.request(path, {
    method,
    headers: {
      ...(body === undefined ? {} : { 'Content-Type': 'application/json' }),
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
      ...headers,
    },
    body: body === undefined ? undefined : typeof body === 'string' ? body : JSON.stringify(body),
  });
}
