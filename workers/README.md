# StreamMax backend Worker (Phase 3/4) — deploy guide

**Status: code ready, NOT deployed.** The app runs GitHub-only
right now (`backend.workersUrl` in `servers.json` is empty) and
keeps working exactly as before. Deploying is Abdul's step,
with his own free Cloudflare account. No app update is needed
after deploy — one line in `servers.json` switches it on.

## What the Worker does

| Endpoint | Kaam |
|---|---|
| `GET /config` | `servers.json` edge-cached 5 min. Sources: GitHub raw → jsDelivr mirror → last-good KV copy. Merges phone report scores (`reportScore`) when KV is bound. |
| `POST /report` | Anonymous phone reports (server/lang/region/device/event — no title, no user id). Aggregated in KV by day. |
| `GET /scores` | Aggregated report counts. |
| `GET /health` | Status check, safe to open in browser. |

## Deploy steps (one time, ~10 minutes)

PowerShell, repo folder mein:

```powershell
cd workers
npm install
npx wrangler login
```

Browser khulega, apne Cloudflare account se allow karo.
Phir KV banao (report store, free tier):

```powershell
npx wrangler kv namespace create SCORES
```

Output mein `id = "..."` milega. `wrangler.toml` mein
`[[kv_namespaces]]` wali 3 lines uncomment karke wo id paste karo.
Phir deploy:

```powershell
npx wrangler deploy
```

Output mein URL milega, jese
`https://streammax-backend.<account>.workers.dev`.
Check karo browser mein: `<url>/health` par `ok: true` aana chahiye,
`<url>/config` par servers.json dikhna chahiye.

## Switch ON (app update nahi chahiye)

GitHub par `servers.json` kholo, `backend.workersUrl` mein
Worker URL likh do:

```json
"backend": {
  "workersUrl": "https://streammax-backend.<account>.workers.dev",
  ...
}
```

Commit karo. App next launch par pehle Worker se config legi,
fail ho to GitHub raw, phir mirror — aur phone par queued
anonymous reports Worker ko jana shuru ho jayengi.

## Switch OFF / rollback

`workersUrl` wapas `""` kar do. App foran GitHub-only mode par
wapas. Worker delete karna ho to Cloudflare dashboard →
Workers → streammax-backend → Delete. App par koi asar nahi.

## Local test (deploy baghair)

```powershell
cd workers
node --test test/worker.test.mjs
```

## Limits / saaf baat

- Deploy baghair: cross-phone score, server-side aggregation aur
  edge cache nahi chal sakte. Phone-local score, GitHub+mirror
  fallback, cache, health ranking, per-movie probe — ye sab
  app mein abhi se chal raha hai, deploy ka wait nahi.
- Free tier: Workers 100k requests/day, KV free limits ke andar
  ye design rehta hai (config 5-min edge cache, reports batch).
- `REPORT_TOKEN` env optional hai; abhi unset rakho, reports
  anonymous hain aur batch/validation capped hai.
