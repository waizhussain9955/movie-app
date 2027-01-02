// StreamMax backend Worker (Phase 3/4) — READY TO DEPLOY, not deployed.
//
// What it does once Abdul deploys it (see ../README.md) and pastes
// the Worker URL into servers.json `backend.workersUrl`:
//   GET  /config   -> servers.json, edge-cached, with the health
//                     fields merged from KV report aggregates when
//                     KV is bound. Falls back GitHub raw -> mirror
//                     -> last KV copy, so one dead source cannot
//                     freeze the app server list.
//   GET  /health   -> { ok: true } only, nothing else.
//   POST /report   -> anonymous phone reports (server/lang/region/
//                     device/event only, no title, no user id).
//                     Aggregated in KV by day+server+lang+region+
//                     device. Without KV bound it validates and
//                     accepts, storing nothing (still 200, so the
//                     app queue drains instead of retrying forever).
//   /scores is NOT public: it answers 404 to everyone. Scores
//   only merge into /config internally.
//
// Free-tier friendly: one Worker, Cache API, optional KV.
// No account data, no API keys in code. Optional env vars:
//   CONFIG_URL   primary servers.json URL (default GitHub raw)
//   MIRROR_URL   second source (default jsDelivr mirror)
//   REPORT_TOKEN optional shared token; when set, /report needs
//                header `x-report-token`. Leave unset for now:
//                reports are anonymous aggregates, rate-limited
//                by validation + batch cap below.

const DEFAULT_CONFIG_URL =
  'https://raw.githubusercontent.com/waizhussain9955/testing-app/main/servers.json';
const DEFAULT_MIRROR_URL =
  'https://cdn.jsdelivr.net/gh/waizhussain9955/testing-app@main/servers.json';
const CONFIG_CACHE_SECONDS = 300; // edge cache: 5 min
const MAX_REPORTS_PER_BATCH = 50;
const EVENTS = new Set(['success', 'fail', 'ads', 'slow']);
// Token system (2027-01-02): short-lived HMAC token, secret only in
// Cloudflare env TOKEN_SECRET (never in code/repo/app). Apps POST
// /token with package header + random install id, get 1h token,
// send Authorization: Bearer on /config and /report. Enforcement
// only when REQUIRE_TOKEN=1, so old apps keep working until Abdul
// flips it after the token build is live. KV config: when KV key
// 'config' exists it wins; CONFIG_SOURCE=kv disables GitHub fetch
// entirely (private-repo mode), app still gets config from Worker.
const TOKEN_TTL_SECONDS = 3600;
function b64url(buf){return btoa(String.fromCharCode(...new Uint8Array(buf))).replace(/\+/g,'-').replace(/\//g,'_').replace(/=+$/,'');}
async function hmac(secret,msg){const k=await crypto.subtle.importKey('raw',new TextEncoder().encode(secret),{name:'HMAC',hash:'SHA-256'},false,['sign']);return b64url(await crypto.subtle.sign('HMAC',k,new TextEncoder().encode(msg)));}
async function issueToken(env,pkg,install){const exp=Math.floor(Date.now()/1000)+TOKEN_TTL_SECONDS;const payload=b64url(new TextEncoder().encode(JSON.stringify({pkg,install,exp})));return {token:payload+'.'+await hmac(env.TOKEN_SECRET,payload),expiresIn:TOKEN_TTL_SECONDS};}
async function validToken(request,env){if(!env.TOKEN_SECRET)return false;const a=request.headers.get('Authorization')||'';if(!a.startsWith('Bearer '))return false;const [payload,sig]=a.slice(7).split('.');if(!payload||!sig)return false;if(await hmac(env.TOKEN_SECRET,payload)!==sig)return false;try{const d=JSON.parse(atob(payload.replace(/-/g,'+').replace(/_/g,'/')));return d.exp>Math.floor(Date.now()/1000)&&ALLOWED_PACKAGES.has(d.pkg);}catch{return false;}}

// Access gate (2027-01-02, Abdul): only the StreamMax apps and
// the 9771.help website may read the backend. Apps send their
// package name in X-StreamMax-Package; the website is recognised
// by its Origin. Honest limit: a package name is NOT a secret —
// anyone who extracts the APK or reads this repo can copy the
// header, and a non-browser client can fake an Origin. This
// stops casual browsing, other websites, and accidental leaks;
// it is not authentication. Real secrecy needs a private config
// source plus a per-install token / Play Integrity check.
const ALLOWED_PACKAGES = new Set([
  'com.waiz.streammax',
  'com.waiz.streammax.tv',
]);
const ALLOWED_ORIGINS = new Set([
  'https://9771.help',
  'https://www.9771.help',
]);

function allowedOrigin(request) {
  const origin = request.headers.get('Origin');
  return origin && ALLOWED_ORIGINS.has(origin) ? origin : null;
}

function hasAllowedPackage(request) {
  return ALLOWED_PACKAGES.has(
    (request.headers.get('X-StreamMax-Package') || '').trim(),
  );
}

// Config/report caller: an app (package header) or the website
// (allowed Origin). Everyone else gets a bare 403.
function isAuthorized(request) {
  return hasAllowedPackage(request) || allowedOrigin(request) !== null;
}

function corsHeaders(request) {
  const origin = allowedOrigin(request);
  if (!origin) return {};
  return {
    'Access-Control-Allow-Origin': origin,
    Vary: 'Origin',
  };
}

function withCors(request, response) {
  const extra = corsHeaders(request);
  if (Object.keys(extra).length === 0) return response;
  const headers = new Headers(response.headers);
  for (const [k, v] of Object.entries(extra)) headers.set(k, v);
  return new Response(response.body, {
    status: response.status,
    headers,
  });
}

function json(body, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store',
      ...extraHeaders,
    },
  });
}

function validConfig(text) {
  try {
    const parsed = JSON.parse(text);
    return (
      parsed &&
      typeof parsed === 'object' &&
      Array.isArray(parsed.servers) &&
      parsed.servers.length > 0 &&
      parsed.servers.some((s) => s && s.enabled !== false && s.status !== 'dead')
    );
  } catch {
    return false;
  }
}

async function fetchConfigText(env) {
  const sources = [
    env.CONFIG_URL || DEFAULT_CONFIG_URL,
    env.MIRROR_URL || DEFAULT_MIRROR_URL,
  ];
  for (const url of sources) {
    try {
      const res = await fetch(url, {
        headers: { 'User-Agent': 'StreamMax-Worker/1.0' },
        cf: { cacheTtl: CONFIG_CACHE_SECONDS, cacheEverything: true },
      });
      if (!res.ok) continue;
      const text = await res.text();
      if (validConfig(text)) return { text, source: url };
    } catch {
      // try next source
    }
  }
  return null;
}

// Merge KV report aggregates into each server as `reportScore`
// (extra field; old app versions ignore unknown fields). A server
// phones keep failing gets a visible penalty the app can use in
// a later ranking round; nothing is hidden from here alone.
async function mergeReportScores(env, config) {
  if (!env.SCORES) return config;
  try {
    const raw = await env.SCORES.get('aggregates');
    if (!raw) return config;
    const aggregates = JSON.parse(raw);
    for (const server of config.servers) {
      let success = 0, fail = 0, ads = 0, slow = 0;
      for (const [key, counts] of Object.entries(aggregates)) {
        const parts = key.split('|'); // day|server|lang|region|device
        if (parts[1] !== server.id) continue;
        success += counts.success || 0;
        fail += counts.fail || 0;
        ads += counts.ads || 0;
        slow += counts.slow || 0;
      }
      const total = success + fail + ads + slow;
      if (total >= 5) {
        server.reportScore = {
          total,
          successRate: Math.round((success / total) * 100) / 100,
          fail, ads, slow,
        };
      }
    }
  } catch {
    // KV trouble must never break /config.
  }
  return config;
}

async function handleConfig(request, env, ctx) {
  const cache = caches.default;
  const cacheKey = new Request(new URL('/config', request.url), request);
  const cached = await cache.match(cacheKey);
  if (cached) return cached.clone();

  let kvText = null;
  if (env.SCORES) { try { const t = await env.SCORES.get('config'); if (t && validConfig(t)) kvText = t; } catch {} }
  const fetched = kvText ? { text: kvText, source: 'kv-config' }
    : (env.CONFIG_SOURCE === 'kv' ? null : await fetchConfigText(env));
  let text = fetched?.text;
  let source = fetched?.source;
  if (!text && env.SCORES) {
    // Last good copy in KV: GitHub + mirror both down.
    text = await env.SCORES.get('last-good-config');
    if (text && validConfig(text)) source = 'kv-last-good';
    else text = null;
  }
  if (!text) {
    return json({ error: 'config unavailable from all sources' }, 502);
  }
  if (env.SCORES && source !== 'kv-last-good') {
    ctx.waitUntil(env.SCORES.put('last-good-config', text));
  }
  const config = await mergeReportScores(env, JSON.parse(text));
  const response = json(config, 200, {
    'Cache-Control': `private, max-age=${CONFIG_CACHE_SECONDS}`,
  });
  ctx.waitUntil(cache.put(cacheKey, response.clone()));
  return response;
}

function cleanField(value, maxLen, pattern) {
  if (typeof value !== 'string') return null;
  const t = value.trim();
  if (!t || t.length > maxLen || !pattern.test(t)) return null;
  return t;
}

function validateReport(r) {
  if (!r || typeof r !== 'object') return null;
  const server = cleanField(r.server, 40, /^[a-z0-9][a-z0-9-]*$/i);
  const lang = r.lang === 'hi' || r.lang === 'en' ? r.lang : null;
  const region = cleanField(r.region, 8, /^[A-Za-z]+$/) || 'UNKNOWN';
  const device =
    cleanField(r.device, 12, /^[a-z]+$/i)?.toLowerCase() || 'phone';
  const event = EVENTS.has(r.event) ? r.event : null;
  if (!server || !lang || !event) return null;
  return { server: server.toLowerCase(), lang, region: region.toUpperCase(), device, event };
}

async function handleReport(request, env) {
  if (env.REPORT_TOKEN) {
    if (request.headers.get('x-report-token') !== env.REPORT_TOKEN) {
      return json({ error: 'unauthorized' }, 401);
    }
  }
  let body;
  try {
    body = await request.json();
  } catch {
    return json({ error: 'invalid json' }, 400);
  }
  const reports = Array.isArray(body?.reports) ? body.reports : [body];
  if (reports.length > MAX_REPORTS_PER_BATCH) {
    return json({ error: 'batch too large' }, 413);
  }
  const valid = reports.map(validateReport).filter(Boolean);
  if (valid.length === 0) return json({ error: 'no valid reports' }, 400);

  if (env.SCORES) {
    const day = new Date().toISOString().slice(0, 10);
    const raw = await env.SCORES.get('aggregates');
    const aggregates = raw ? JSON.parse(raw) : {};
    for (const r of valid) {
      const key = `${day}|${r.server}|${r.lang}|${r.region}|${r.device}`;
      aggregates[key] = aggregates[key] || { success: 0, fail: 0, ads: 0, slow: 0 };
      aggregates[key][r.event]++;
    }
    // Keep 30 days of day-buckets, drop older keys.
    const cutoff = new Date(Date.now() - 30 * 864e5).toISOString().slice(0, 10);
    for (const key of Object.keys(aggregates)) {
      if (key.slice(0, 10) < cutoff) delete aggregates[key];
    }
    await env.SCORES.put('aggregates', JSON.stringify(aggregates));
  }
  return json({ accepted: valid.length, stored: Boolean(env.SCORES) });
}

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    if (request.method === 'OPTIONS') {
      // Preflight only for the website origin; apps do not need
      // CORS and other sites get nothing.
      if (!allowedOrigin(request)) {
        return json({ error: 'forbidden' }, 403);
      }
      return new Response(null, {
        headers: {
          ...corsHeaders(request),
          'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
          'Access-Control-Allow-Headers':
            'Content-Type, X-StreamMax-Package, x-report-token, Authorization',
          'Access-Control-Max-Age': '86400',
        },
      });
    }
    if (url.pathname === '/health' && request.method === 'GET') {
      return json({ ok: true });
    }
    if (url.pathname === '/token' && request.method === 'POST') {
      if (!hasAllowedPackage(request) || !env.TOKEN_SECRET) return json({ error: 'forbidden' }, 403);
      let install = 'anon';
      try { const b = await request.json(); if (typeof b.install === 'string' && /^[a-zA-Z0-9-]{8,64}$/.test(b.install)) install = b.install; } catch {}
      return json(await issueToken(env, request.headers.get('X-StreamMax-Package').trim(), install));
    }
    if (url.pathname === '/config' && request.method === 'GET') {
      if (env.REQUIRE_TOKEN === '1' && !allowedOrigin(request) && !(await validToken(request, env))) {
        return json({ error: 'forbidden' }, 403);
      }
      if (!isAuthorized(request)) {
        return json({ error: 'forbidden' }, 403);
      }
      return withCors(request, await handleConfig(request, env, ctx));
    }
    if (url.pathname === '/report' && request.method === 'POST') {
      // Reports come from the apps only, never the website.
      if (!hasAllowedPackage(request)) {
        return json({ error: 'forbidden' }, 403);
      }
      return handleReport(request, env);
    }
    // /scores and everything else: not public, no hints.
    return json({ error: 'not found' }, 404);
  },
};

// Exported for node tests (workers/test/worker.test.mjs).
export { validConfig, validateReport, mergeReportScores, isAuthorized };
