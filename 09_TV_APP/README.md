# StreamMax TV App — Work Log

## Overview
- StreamMax TV is a separate Flutter app in `streammax_tv/` inside the testing-app repo.
- Mobile app (`streammax_app/`) is untouched by TV work.
- Build target for now: Android TV + Google TV only. Code is written with other TV models in mind.
- TV app first, streaming website after.
- Package: `com.waiz.streammax.tv`
- TV version: v1.0.0 (version_code 1), separate from mobile v1.0.7.
- Tested on a real 40-inch TCL TV (UnionTV, Android 9 / API 28) over Wi-Fi ADB. TV IP changes; confirm before commands.

## UI
- Premium dark design: black `#050505`, StreamMax red `#F00012`.
- Header: official logo + STREAMMAX, search icon, bell icon, time and date.
- Left sidebar (scrollable, black buttons, red selected/focused): Home, Movies, Series, Cartoon, Korean Drama, Favorites, Watch History, Settings, About.
- Hero slider: 5 trending movies, big movie name, Watch Now, dots, auto-slide every 6 seconds, remote left/right also slides, auto-slide continues when focus moves below.
- Category cards: Movies, Series, Cartoon, Favorites, Watch History.
- Rows: Trending Now, Trending Series, Recently Added, Popular Movies, Top Rated Movies, Action & Thriller, Pakistani Dramas, Cartoon, Top Rated Series, Top Cartoon, Korean Drama.
- Live TV and Sports were removed. Kids was renamed Cartoon.
- UI language is English. Bottom messages are centered, dark with red border.
- Back on Home asks Exit / Cancel before closing.
- Animated splash with official logo, black launch screen, no white screen.
- Official logo same-to-same in app, launcher, splash, and TV home banner (320x180).

## Details, Seasons, Resume
- Details: backdrop, title, year, rating, type, overview glass box, genres, runtime, cast, Similar row.
- Series: Seasons buttons, then episode buttons with episode names.
- Resume: saved position per title (`resume_<tmdbId>`), Resume button when position is over 30 seconds.
- Watch History: poster rows, Play (direct resume), Delete per item, Clear All.
- Favorites: poster rows, Open to Details, old entries fetch missing poster from TMDB.
- Search: live results while typing, poster list, Search History inside Search with rerun, delete one, Clear All. Down arrow leaves the search box to history/results.
- Settings: Your Name (save/change), About short text, Version v1.0.0. No Watch History, no Search History in Settings.
- About: logo, StreamMax TV, Version 1.0.0, About, Features, Terms & Conditions, Privacy Policy, Contact.

## Servers and Player
- Backend Phase 5 (2026-12-29): TV reads the same `servers.json` as mobile + website (`streammax_tv/lib/server_config.dart`, cached 7 days, built-in defaults mirror the shipped lineup). Details shows English Server 1-5, then HD Hindi Server 1-5 once the IMDb id is known; real names hidden, provider servers (mobile-only) skipped, backups fill missing-template slots. Player allow-list = existing trusted hosts + visible config hosts. History Play and Resume use English Server 1 from the config. Remote/focus rules unchanged: same focus buttons, first button autofocus, OK plays directly.
- Ads blocked: trusted-domain navigation only, untrusted iframes/popups removed, casino/gift/QR ad elements removed.
- Remote: OK / Play / Pause toggles play-pause (native center tap, player only). Arrows seek/volume.
- Caption / language / quality: press 1 = caption, 2 = language, 3 = quality. Red circle appears, arrows move it, OK selects, Back or 0 removes it.
- Quality is capped toward 720p because the TV decoder cannot handle 1080p HEVC (decoder error).
- No mouse cursor in normal navigation; button-to-button focus only. Red circle is only in player menu mode.

## Update System
- Separate TV update file: `tv_version.json` in repo root (version_code 1, version_name 1.0.0).
- App checks on Home open; newer version_code shows update popup with Later (hover first) and Update buttons, white border + red glow on hover.
- Known limit: Update button currently only closes the popup; APK download/install still to be added before release.
- Plan: copy testing repo work to movie-app repo and make TV releases from there, only when Abdul says so. Do not release until he explicitly says.

## Firebase Analytics
- Same Firebase project as mobile, separate Android app `com.waiz.streammax.tv`.
- `google-services.json` in `streammax_tv/android/app/`.
- Events: app open, select_section, open_details, play_title (title/type/season/episode/server), search, favorite_add, favorite_remove, set_name.
- User properties: `device_name` (TV manufacturer + model, automatic), `user_name` (entered by user).
- Name popup: one time only, on 4th app launch, Save or Later; never again after that. Name can be changed anytime in Settings.
- Note: TV data was not showing in console yet (Realtime 0, mobile data shown under All Users). Check TV app filter, date, and that the new build is running.

## Known Issues From Audit (2026-12-26)
- TV home banner/icon files missing in this copy; build can fail.
- Update button does not download/install yet.
- Search has no debounce; old results can overwrite new ones; partial words save to history/Analytics.
- Name popup and update popup can open together on 4th launch.
- HD Hindi button does nothing until IMDb ID loads; details retry loop has no limit.
- Hero auto-slide can lose focus; focus scroll can push banner down.
- Player menu mode may stay on after closing player.
- Favorites has no Delete/direct Play; History Play uses Server 1 only.
- About/Privacy text says no personal data collected, but name/device/search go to Firebase. Fix wording.
- Release signing is still debug; final signing before release.

## Rules
- Tell Abdul first, then act on his word. Code review findings first, changes after approval.
- Fixes complete in one go, not one by one. Tell remote button method upfront.
- Do not release the TV app until Abdul explicitly says so.
- Mobile app stays untouched by TV work.
