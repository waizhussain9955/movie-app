# StreamMax backend Phase 3 + 4 (2026-12-29)

Testing-app only. Live (movie-app / 9771.help / TV / web) untouched.
Worker code ready in `workers/`, **not deployed** — Abdul ke
Cloudflare account se deploy hoga (`workers/README.md` steps).

## Kya ban gaya

### Phase 3 — per-movie check + Workers backend (code ready)
- **App-side per-movie probe** (pehle se tha, ab cached): har title
  par embed servers probe hote hain (sahi title / not-found /
  wrong-movie / browser-block). Confirmed-ok 6 ghante, inconclusive
  30 minute cache — title dobara kholo to dobara probe nahi.
  Reject failure-memory mein 1–7 din hide rehta hai.
- **Workers code** `workers/src/index.js`: `/config` (edge cache
  5 min, GitHub raw → mirror → KV last-good, report scores merge),
  `/report` (anonymous aggregate), `/scores`, `/health`.
- **App integration fallback**: `servers.json` mein
  `backend.workersUrl` khali hai to app GitHub-only chalti hai
  (purana behaviour). Deploy ke baad URL likhte hi app pehle
  Worker, phir GitHub raw, phir mirror try karegi — app update
  nahi chahiye.

### Phase 4 — phone-local score/report
- Phone har playback ka result record karta hai: success / fail /
  heavy ads (≥3 blocked ad navigations) / slow start (>8s ya
  watchdog timeout), bucket = server + language (hi/en) + region
  (locale, jese PK) + device (phone/tablet/tv).
- Ranking mein use: adjustment −9..+9, tier lock ke andar
  (visible 5 / backups / pool) — proven server upar, failing
  neeche, lekin backup visible 5 ko score se jump nahi karta.
- Report queue phone par capped (50), anonymous (title/user id
  nahi). Workers URL set hote hi queue flush hogi; baghair URL
  kuch phone se bahar nahi jata.

## Backend mazbooti checklist

| Point | Status | Kaise |
|---|---|---|
| Cache (app) | ✅ | Last-good config disk par 7 din + ETag 304 conditional request; per-movie probe cache 6h/30min; score/failure memory persisted |
| Cache (Workers) | ✅ code, deploy baqi | Edge Cache API 5 min + KV last-good config copy |
| Fallback do source | ✅ | Workers (agar URL ho) → GitHub raw → jsDelivr mirror → disk cache → built-in defaults |
| Region/device score khane | ✅ | Bucket server\|lang\|region\|device; exact region+device evidence double weight |
| Health status use | ✅ | `status slow` +6, consecutive failures +2 each (cap 4), latency ≥6s +2, total cap 12 — ranking mein, sirf store nahi |
| Per-movie check | ✅ | Embed probe title-identity + not-found/browser-block, availability-gated providers, probe cache |
| Failure memory | ✅ | Per-title ban 1 din (timeout/wrong-title) – 7 din (definite fail), success par foran clear |
| Dobara mauqa | ✅ | Ban expiry, fresh-fail demotion sirf 6 ghante, score evidence 30-day half-life decay, 90 din baad drop, health bot revive |
| Score/report local | ✅ | Success/fail/ads/slow record, ranking use, anonymous queue |
| Cross-phone score | ⏳ deploy baqi | Worker `/report` + KV aggregate + `/config` merge code ready; baghair deploy mumkin nahi |
| Server-side aggregation | ⏳ deploy baqi | Upar wala hi; phone-local score abhi se chal raha hai |

## Deploy baghair jo nahi ho sakta (saaf)

1. Dusre phones ka data ek jagah jama karna (cross-phone score).
2. Edge cache se config tez/global dena.
3. Report aggregates ko sab users ki ranking mein lagana.
Ye teeno Worker deploy + `workersUrl` likhne se on ho jayenge.
Baaki sab (cache, do-source fallback, health ranking, per-movie
probe, failure memory, local score) abhi app mein chal raha hai.

## Files

- `workers/` — Worker code, wrangler.toml, README (deploy steps), node tests
- `servers.json` v4 — `backend` block (workersUrl khali, mirror set)
- `streammax_app/lib/services/server_config.dart` — backend parse, health penalty, tier+score ordering
- `streammax_app/lib/services/server_config_service.dart` — source chain + ETag cache
- `streammax_app/lib/services/server_score_logic.dart` + `server_score_service.dart` — Phase 4 score/report
- Player hooks (success/fail/ads/slow), resolver probe cache, `generateServers` score use
- Tests: `tool/server_config_test.dart`, `tool/server_score_test.dart`, `workers/test/`
