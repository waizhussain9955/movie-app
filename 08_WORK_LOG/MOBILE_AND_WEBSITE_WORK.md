# StreamMax Mobile App and Website — Work Before TV App

## Repos
- Development: `waizhussain9955/testing-app` (mobile app in `streammax_app/`, backend, web player, website files).
- Live website and mobile releases: `waizhussain9955/movie-app`, site https://waizhussain9955.github.io/movie-app/
- Plan: copy testing repo work to movie-app repo and make TV releases from there, only when Abdul says so.

## Mobile App
- Version v1.0.7 (version_code 8). Users see only v1.0.7, old versions get update popup, v1.0.7 users get no popup.
- Game of Thrones seasons 1-8 Hindi works: Watch, direct Hindi download, offline playback with video + Hindi audio, confirmed on device.
- Servers 1-4 plus final HD Hindi server via play4u.org by IMDb ID. Missing titles show not found on that server only.
- PlayDesi is verified but kept out by Abdul's decision. Do not re-add unless he asks.
- NetMirror Hindi is only a 10-minute video preview; not used for full episodes.
- Profile: editable name/avatar, watch history latest 3 with See more, per-item delete, Clear all.
- In-app Privacy Policy, Terms & Conditions, About Us under My Profile. No AdMob or Firebase mention in in-app pages. Website privacy page is separate and discloses AdMob because AdMob required it.
- Volume stays on every server; brightness follows phone; keep-screen-on while player is open.
- Notification icon: white S, red notification colour, download/push use the same icon.

## AdMob
- 5 formats: native + banner on home, rewarded before download (5-min cap), rewarded interstitial on movie open (10-min cap), app-open (30-min cap). Caps persist across restarts.
- Five is enough, no plain Interstitial.
- Console has no Pause, only irreversible Remove. How to turn ads off is undecided; make no change until Abdul decides.

## Website
- Professional redesign: flat dark design, red accent, no emoji icons, no glow/gradient headings, plain copy, Sora + Plus Jakarta Sans fonts, square plain version tag.
- No Telegram anywhere. No mobile hamburger; nav links in a scrollable line.
- Coming Soon section: movies watchable directly on website.
- SEO: robots.txt, sitemap.xml, canonical, OG/Twitter, JSON-LD.
- Privacy/Terms footer only, verified live on movie-app.
- Guide page widening is prepared locally, not pushed yet; push only on Abdul's approval.

## Release
- Release workflow builds signed APK on version tag or manual run; plain push does not trigger it.
- Signing secrets live only in GitHub Settings, never in chat or public files.
- v1.0.7 release confirmed correct by Abdul on 2026-12-19.

## Folder Order
- 01_REVERSE_ENGINEERING, 02_SPECIFICATIONS, 03_DEVELOPMENT_PLAN, 04_BACKEND,
  05_ISSUES_AND_HANDLING, 06_RESEARCH, 07_API_DOCUMENTATION, 08_WORK_LOG, 09_TV_APP.
- App code stays in streammax_app/ (mobile) and streammax_tv/ (TV). Backend in backend/, web player in web_player/.
