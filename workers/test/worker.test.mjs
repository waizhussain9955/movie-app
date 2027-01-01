// Run: node --test workers/test/   (no wrangler, no account)
import test from 'node:test';
import assert from 'node:assert/strict';
import worker, { validConfig, validateReport } from '../src/index.js';

const ctx = { waitUntil() {} };
const configBody = JSON.stringify({
  version: 3,
  servers: [{ id: 'vidlink', enabled: true, status: 'alive' }],
});

test('validConfig accepts real config, rejects junk', () => {
  assert.equal(validConfig(configBody), true);
  assert.equal(validConfig('not json'), false);
  assert.equal(validConfig('{"servers":[]}'), false);
  assert.equal(
    validConfig('{"servers":[{"id":"x","enabled":false}]}'),
    false,
  );
});

test('validateReport keeps only anonymous fields', () => {
  const r = validateReport({
    server: 'VidLink', lang: 'hi', region: 'pk', device: 'TV',
    event: 'fail', title: 'Secret Movie', userId: 'abc',
  });
  assert.deepEqual(r, {
    server: 'vidlink', lang: 'hi', region: 'PK', device: 'tv', event: 'fail',
  });
  assert.equal(validateReport({ server: 'x', lang: 'fr', event: 'fail' }), null);
  assert.equal(validateReport({ server: 'x', lang: 'en', event: 'hack' }), null);
});

test('/health answers without KV', async () => {
  const res = await worker.fetch(new Request('https://w.dev/health'), {}, ctx);
  assert.equal(res.status, 200);
  const body = await res.json();
  assert.equal(body.ok, true);
  assert.deepEqual(body, { ok: true });
});

test('/report validates and accepts without KV (stored=false)', async () => {
  const res = await worker.fetch(
    new Request('https://w.dev/report', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'X-StreamMax-Package': 'com.waiz.streammax' },
      body: JSON.stringify({
        reports: [{ server: 'play4u', lang: 'hi', region: 'PK', device: 'phone', event: 'success' }],
      }),
    }),
    {},
    ctx,
  );
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), { accepted: 1, stored: false });
});

test('/report aggregates into KV when bound', async () => {
  const store = new Map();
  const env = {
    SCORES: {
      get: async (k) => store.get(k) ?? null,
      put: async (k, v) => store.set(k, v),
    },
  };
  const res = await worker.fetch(
    new Request('https://w.dev/report', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'X-StreamMax-Package': 'com.waiz.streammax' },
      body: JSON.stringify({
        reports: [
          { server: 'vidlink', lang: 'en', region: 'PK', device: 'phone', event: 'fail' },
          { server: 'vidlink', lang: 'en', region: 'PK', device: 'phone', event: 'success' },
        ],
      }),
    }),
    env,
    ctx,
  );
  assert.equal(res.status, 200);
  const aggregates = JSON.parse(store.get('aggregates'));
  const counts = Object.values(aggregates)[0];
  assert.equal(counts.fail, 1);
  assert.equal(counts.success, 1);
});

test('/config falls back to mirror when primary fails', async () => {
  globalThis.caches = {
    default: { match: async () => undefined, put: async () => {} },
  };
  const realFetch = globalThis.fetch;
  globalThis.fetch = async (url) => {
    if (String(url).includes('raw.githubusercontent')) {
      return new Response('down', { status: 503 });
    }
    return new Response(configBody, { status: 200 });
  };
  try {
    const res = await worker.fetch(new Request('https://w.dev/config', { headers: { 'X-StreamMax-Package': 'com.waiz.streammax.tv' } }), {}, ctx);
    assert.equal(res.status, 200);
    assert.equal(res.headers.get('x-config-source'), null);
    assert.equal((await res.json()).version, 3);
  } finally {
    globalThis.fetch = realFetch;
  }
});

test('access gate: no package and no allowed origin is rejected', async () => {
  for (const path of ['/config', '/scores']) {
    const res = await worker.fetch(new Request('https://w.dev' + path), {}, ctx);
    assert.ok(res.status === 403 || res.status === 404, path);
    assert.equal(res.headers.get('access-control-allow-origin'), null);
  }
  const badOrigin = await worker.fetch(
    new Request('https://w.dev/config', { headers: { Origin: 'https://evil.example' } }),
    {}, ctx,
  );
  assert.equal(badOrigin.status, 403);
  const report = await worker.fetch(
    new Request('https://w.dev/report', { method: 'POST', body: '{}' }),
    {}, ctx,
  );
  assert.equal(report.status, 403);
});

test('access gate: website origin gets exact CORS, never wildcard', async () => {
  globalThis.caches = {
    default: { match: async () => undefined, put: async () => {} },
  };
  const realFetch = globalThis.fetch;
  globalThis.fetch = async () => new Response(configBody, { status: 200 });
  try {
    const res = await worker.fetch(
      new Request('https://w.dev/config', { headers: { Origin: 'https://9771.help' } }),
      {}, ctx,
    );
    assert.equal(res.status, 200);
    assert.equal(res.headers.get('access-control-allow-origin'), 'https://9771.help');
    const pre = await worker.fetch(
      new Request('https://w.dev/config', {
        method: 'OPTIONS',
        headers: { Origin: 'https://9771.help' },
      }),
      {}, ctx,
    );
    assert.equal(pre.headers.get('access-control-allow-origin'), 'https://9771.help');
    const preBad = await worker.fetch(
      new Request('https://w.dev/config', {
        method: 'OPTIONS',
        headers: { Origin: 'https://evil.example' },
      }),
      {}, ctx,
    );
    assert.equal(preBad.status, 403);
  } finally {
    globalThis.fetch = realFetch;
  }
});

test('/scores stays closed even for the app', async () => {
  const res = await worker.fetch(
    new Request('https://w.dev/scores', {
      headers: { 'X-StreamMax-Package': 'com.waiz.streammax' },
    }),
    {}, ctx,
  );
  assert.equal(res.status, 404);
});
