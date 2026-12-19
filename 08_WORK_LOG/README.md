# StreamMax — Work Log (December 2026)

This folder documents all development work done on StreamMax in the
18–19 December 2026 sessions: what was built, which issues were fixed,
and the commit for each change on the `main` branch.

> Note: binary files (PNG icons) cannot be pushed through the snapshot
> route, so the icon commits were pushed by Abdul himself from his PC.
> Commit hashes below are the hashes on `main` (GitHub).

---

## 1. Game of Thrones — Hindi (all seasons 1–8)

**Goal:** Add Game of Thrones seasons 1–8 in Hindi without touching
any other movie, series, or server.

**Investigation findings:**
- MovieBox: no Game of Thrones series available.
- NetMirror: Hindi audio exists for all 8 seasons, but the video is
  only a 10-minute preview (audio is full length). Rejected.
- HDHub4u / HDPlay4u: full Hindi episodes available. Provider domain
  moved to `hdhub4v.cc`. Watch pages on `hdplay4u.tv`.
- Provider "Instant" download files were dead (404); the Drive route
  works. Downloaded 10-bit HEVC MKV files may play audio-only in the
  offline player (codec limit of the phone WebView).
- PlayDesi also plays full Hindi episodes; it was implemented, then
  removed at Abdul's request ("nahi playdesi abhi nahi") and stays out.

**Result (confirmed on device by Abdul):** Watch, direct Hindi-stream
download, and offline playback with video + Hindi audio all work.

**Commits:**
| Commit | Work |
|---|---|
| `95e3f2d` | HDHub4u domain fix, GOT Hindi button/badge, provider download parsing |
| `331a03f` | Hindi row in download sheets, direct sorted season list, push-ad card blocking |
| `35d688b` | Dead Instant → Drive file; Hindi Watch server in Change Server; ad hardening |
| `8ce7729` | Playing Hindi Watch server downloads the live stream |
| `2cb5a79` | One-tap Hindi download from detail screen |
| `edc25b8` | Fix stream capture: strip Android JSON quotes, prefer master playlist |
| `97a763b` | Hindi download from any server (switch, then auto-download) |
| `ffa16be` | PlayDesi direct download (later removed) |
| `a41e0c6` | Remove PlayDesi row/service |
| `97562a2` | `.css` playlist treated as HLS; offline mode never falls back online |
| `fc1ce16` | HLS segment downloads: 8 parallel with retries (was very slow) |

**Issues fixed in this phase:**
- Push-style ad cards on the Watch page ("Trending now" / "special
  offer") — blocked by ad-blocker card removal + notification stubs.
- Hindi download capturing an audio-only playlist — capture now
  prefers the master playlist and never takes audio-only.
- Android WebView returning JS strings JSON-encoded (quoted) — root
  cause of repeated download failures; quotes are now stripped.
- Offline playback falling back to an online ad page for unsupported
  codecs — now shows a clear message instead.
- Very slow Hindi downloads (1702 segments one-by-one) — now
  8 parallel segment downloads with retries.

---

## 2. Servers simplified — HD Hindi server (play4u.org)

- Servers 5, 6, 7 (EmbedSu, VidSrc RIP, 2Embed) removed.
- One final server added: **🇮🇳 HD Hindi**, using direct IMDb links:
  - Movie: `https://play4u.org/<imdb-id>`
  - Series: `https://play4u.org/series/<imdb-id>/s-XX/ep-XX`
- `Movie.imdbId` added and populated from TMDB.
- Note: not every title exists on play4u; those show "not found" on
  the HD Hindi server only — other servers still work.

**Commits:** `defed04` (servers 5–7 replaced with HD Hindi),
`e406224` (HD Hindi via play4u.org direct links).

**Issue fixed:** play4u.org was missing from the ad-blocker trusted
list (would have blocked playback) and download paths only recognised
the old domain — fixed together with the profile history push
(`d1ef653`).

---

## 3. My Profile — Watch History, editable profile

- Watch history on My Profile capped to the latest 3 entries.
- **See more** opens a full Watch History screen with per-item delete
  and Clear all (with confirmation).
- Episode-list Hindi download dead-end fixed.
- Guest Mode replaced with an editable profile: tap avatar to set
  your name (max 30 chars) and pick from 8 avatar colours. Saved on
  the device and shown everywhere the profile appears.

**Commits:** `d1ef653` (history preview + Watch History screen),
`1930d8c` (episode-list Hindi download fix), `04d14e3` (editable
profile name/avatar).

---

## 4. Player — volume, brightness, screen-on

- **Volume always ON:** the player used to start muted for autoplay
  and only unmuted on first tap. Now it starts unmuted on every
  server, with a muted-autoplay fallback that unmutes after 600 ms.
- **Brightness/gesture fix:** vertical swipe gestures for
  volume/brightness interfered with seeking, so they were removed.
  Brightness now follows the phone brightness; the Volume &
  Brightness sheet remains for manual adjustment.
  - One edit in this change broke the build (missing
    `return Stack(children: [`); fixed the same session.
- **Keep screen on:** a friend's phone screen kept going dark
  mid-movie because nothing held the screen awake. The player now
  sets `FLAG_KEEP_SCREEN_ON` while watching and clears it on exit.
- **Lighter polling:** player/ad-blocker checkers ran every 800 ms;
  reduced to every 2 seconds to lower load on the phone.

**Commits:** `47ea22c` (volume on), `6753ca9` (gestures removed),
`18b2313` (build error fix), `d0d7838` (keep screen on + lighter
polling).

---

## 5. AdMob — 5 ad formats

Abdul created the AdMob app and units himself and controls on/off
per unit from the AdMob console (no code switches). Formats were
installed upfront so no new build is needed later.

| Format | Placement | Cap |
|---|---|---|
| Native advanced | Home, after Trending and after Bollywood | — |
| Banner | Home, bottom | — |
| Rewarded | Before download | 5 minutes, never blocks download |
| Rewarded interstitial | On movie open | 10 minutes |
| App open | ~4 seconds after launch | 30 minutes |

- App ID and all 5 unit IDs are set in the app.
- Ad caps were first in-memory only (reset on restart); they are now
  persistent across restarts via SharedPreferences.
- New ad units can take some hours to start serving.

**Commits:** `b033e34` (AdMob, 5 formats), `7f39ec4` (persistent caps).

---

## 6. Notification icon

- Supplied notification-icon PNGs (all densities) integrated exactly
  as provided; old vector icon removed; launcher icon untouched.
- **Issue:** download notification still used an old hand-drawn icon
  and showed blank — fixed to use `ic_stat_streammax`.
- **Issue:** the S filled only ~50% of the icon, so it was invisible
  in the round notification header — regenerated with the S at ~85%
  of the icon (pushed by Abdul: `5489687`).
- **Issue:** in dark theme the header circle turned black and the
  white S disappeared (light theme was fine) — notifications are now
  colourised red, so the white S shows in both themes.

**Commits:** `b029267` (icon PNGs, pushed by Abdul), `2cc248f`
(download notification icon), `5489687` (bigger S, pushed by Abdul),
`acd9341` (colourised notifications for dark theme).
Note: a stray `res/README.txt` went in with `b029267`; harmless,
left for later cleanup.

---

## 7. Crash log

The app sometimes closed while watching a downloaded movie, with no
way to see why. A crash log was added: errors are saved on the
device and can be viewed from **My Profile → Last Crash Log**, so
the next close can be diagnosed from a screenshot of that log.

**Commit:** `48f59cc`.

---

## 8. Privacy Policy, Terms & Conditions, About Us

- Added to My Profile: **Privacy Policy**, **Terms & Conditions**,
  and an **About Us** page.
- At Abdul's request, the texts do **not** mention AdMob or Firebase.
- The default Flutter "View licenses" option in the About dialog was
  hidden; About Us is now a proper page.
- All three pages were then expanded into detailed, professional
  documents (Privacy: 11 sections; Terms: 11 sections; About Us:
  full feature list).
- **Issue fixed:** the first About Us push accidentally removed the
  Privacy/Terms/Crash Log tiles; all four tiles were restored and
  verified to open their correct pages.

**Commits:** `12094cb` (Privacy + Terms), `84824a2` (AdMob mention
removed), `3b21869` (Firebase mention removed), `493112c` (View
licenses hidden), `1bccd07` (About Us page), `3b69763` (tiles
restored), `a5907c6` (detailed pages).

---

## 9. Final verification

Static checks performed (no Flutter toolchain in the agent
environment, so the real confirmation is Abdul's build + device
test):
- All imports resolve; no missing files.
- AdMob App ID + 5 unit IDs correct.
- Notification icon PNGs present in all 5 densities.
- HD Hindi server, keep-screen-on, crash log, and legal pages all
  connected; each profile tile opens its correct page.
- Privacy/Terms contain no AdMob/Firebase mention; View licenses
  hidden; no duplicate tiles.

## Pending device tests (Abdul)

- AdMob formats serving (may take hours after creation).
- Notification header icon in dark + light theme.
- Volume always on; seeking without brightness/volume interference.
- Profile name/avatar persistence; Watch History See more/Clear all.
- HD Hindi server + Hindi download from episode list.
- App-close-while-watching: if it happens again, check
  My Profile → Last Crash Log and share a screenshot.

## Known open items (not yet fixed)

- Swiping the app away stops downloads but can leave a stuck
  "Downloading…" notification (found in 17 Dec static review).
- Episode-switch race could save the old episode's position under
  the new episode (found in 17 Dec static review).
- Provider 10-bit HEVC MKV downloads may play audio-only offline.
- Titles missing on play4u.org show "not found" on HD Hindi server.
- PlayDesi route verified but deferred by Abdul.
