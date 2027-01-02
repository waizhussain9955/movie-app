import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'server_config.dart';
import 'update_service.dart';

/// Free backend config loader (Phase 1 GitHub, Phase 3 hardened):
/// the server list lives in servers.json at the testing-app repo
/// root, so servers can be enabled/disabled/reordered by editing
/// that file on GitHub — no app update needed.
///
/// Source chain, first good answer wins:
/// 1. Cloudflare Workers `/config`, only when `backend.workersUrl`
///    is set in the last known config (empty = not deployed yet,
///    skipped entirely, app runs GitHub-only exactly as before).
/// 2. GitHub raw servers.json (conditional request with ETag, so
///    an unchanged file costs a tiny 304 instead of a full body).
/// 3. Mirror config URL (jsDelivr copy of the same GitHub file),
///    so GitHub raw being down/blocked cannot freeze the list.
/// 4. Last good config cached on disk (7 days, same app version).
/// 5. Built-in defaults identical to the shipped servers.json.
///
/// Safety rules:
/// - [current] starts as built-in defaults, so the app works
///   before any fetch lands and fully offline.
/// - Fetch is short-timeout and never blocks launch or playback.
/// - A stale/invalid answer from one source never replaces a
///   newer config; the next source is tried instead. A failed
///   round keeps the previous config and retries next call
///   (throttled), instead of needing an app restart.
/// - Finding 274: the mirror answer is HELD until the canonical
///   GitHub raw answer settles, so a lagging same-version mirror
///   copy can never win the parallel race and discard the correct
///   raw answer (fresh install included, where no cached body
///   hash exists yet). Defaults/cache stand meanwhile, so startup
///   and playback never wait on this.
/// - Finding 275: a mirror older than the built-in defaults is
///   never applied, never cached and never session-locks the
///   round: the fixed defaults lineup stands and the canonical
///   source is retried (throttled) on a later call.
class ServerConfigService {
  static const String configUrl =
      'https://raw.githubusercontent.com/waizhussain9955/testing-app/main/servers.json';
  static const String _cacheKey = 'streammax_servers_config_v1';
  static const String _cacheAtKey = 'streammax_servers_config_at_v1';
  static const String _cacheAppVersionKey =
      'streammax_servers_config_app_version_v1';
  static const String _etagKey = 'streammax_servers_config_etag_v1';
  static const String _etagUrlKey = 'streammax_servers_config_etag_url_v1';
  static const Duration _retryThrottle = Duration(seconds: 60);

  static ServerConfig _current = ServerConfig.defaults;
  static Future<void>? _loading;
  static bool _loadedOnce = false;
  static DateTime? _lastFailedAttemptAt;

  static ServerConfig get current => _current;

  /// Finding 226: true once a config round has settled (fresh,
  /// cached, or all sources failed and defaults stand). Ads must
  /// wait for this before first load, otherwise built-in defaults
  /// (ads ON) win the race against a backend ads-OFF switch.
  static final ValueNotifier<bool> settled = ValueNotifier<bool>(false);

  /// Finding 238: bumps whenever [current] is replaced (cache or
  /// fresh fetch), so ads/UI listening here react to a backend
  /// switch in the same session instead of only on next launch.
  static final ValueNotifier<int> configRevision = ValueNotifier<int>(0);
  static String? _currentBodyHash;
  static String? _token;
  static DateTime? _tokenExpiry;

  /// Short-lived backend token (secret stays on Worker). Fail-soft:
  /// no token = package-header mode, app never breaks.
  static Future<String?> _backendToken(String workers) async {
    if (_token != null && _tokenExpiry != null && DateTime.now().isBefore(_tokenExpiry!)) return _token;
    try {
      final prefs = await SharedPreferences.getInstance();
      var install = prefs.getString('sm_install_id');
      if (install == null) {
        final r = Random.secure();
        install = List.generate(16, (_) => r.nextInt(16).toRadixString(16)).join();
        await prefs.setString('sm_install_id', install);
      }
      final res = await http.post(Uri.parse('$workers/token'),
          headers: const {'X-StreamMax-Package': 'com.waiz.streammax', 'Content-Type': 'application/json'},
          body: jsonEncode({'install': install})).timeout(const Duration(seconds: 5));
      if (res.statusCode != 200) return null;
      final d = jsonDecode(res.body) as Map;
      _token = d['token'] as String?;
      _tokenExpiry = DateTime.now().add(Duration(seconds: ((d['expiresIn'] as num?)?.toInt() ?? 3600) - 60));
      return _token;
    } catch (_) { return null; }
  }

  static void _setCurrent(ServerConfig config, String body) {
    final hash = _hash(body);
    if (identical(_current, config) && _currentBodyHash == hash) return;
    _current = config;
    _currentBodyHash = hash;
    configRevision.value++;
  }

  static String _hash(String body) {
    var h = 0x811c9dc5;
    for (final c in body.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16);
  }

  static bool isVisible(String id) => _current.isVisible(id);

  /// Ordered config sources for this round. Workers first only
  /// when a URL is known from cache/defaults/config; mirror last.
  /// Pure-ish (reads [current]) so the chain is easy to reason
  /// about: no Workers URL = [GitHub raw, mirror], the old
  /// behaviour plus one free fallback.
  static List<String> sourceUrls() {
    final urls = <String>[];
    final workers = _current.backend.workersUrl;
    if (workers.isNotEmpty) urls.add('$workers/config');
    urls.add(configUrl);
    final mirror = _current.backend.mirrorConfigUrl;
    if (mirror.isNotEmpty && !urls.contains(mirror)) urls.add(mirror);
    return urls;
  }

  /// Loads cached config, then refreshes from the source chain.
  /// Safe to call repeatedly; concurrent calls share one load.
  /// After a successful fetch, later calls return immediately
  /// (config is refreshed once per app session). After a failed
  /// round, a later call retries once the throttle has passed, so
  /// network returning mid-session still picks up fresh config.
  static Future<void> ensureLoaded() {
    if (_loadedOnce) return Future.value();
    final lastFail = _lastFailedAttemptAt;
    if (_loading == null &&
        lastFail != null &&
        DateTime.now().difference(lastFail) < _retryThrottle) {
      return Future.value();
    }
    return _loading ??= _load();
  }

  /// Finding 238: how long ads may wait for the config round to
  /// settle. GitHub raw and the mirror now race in parallel
  /// (2026-12-31: sequential 8s + 8s on slow 4G meant the
  /// backend answer arrived after the user had already given
  /// up, and a lagging mirror older than the built-in defaults
  /// was rejected outright, so no backend response landed at
  /// all). One parallel round is bounded by a single 10s fetch
  /// timeout; Workers, when deployed, gets its own round first.
  static Duration get settledWaitTimeout =>
      Duration(seconds: _current.backend.workersUrl.isEmpty ? 12 : 22);

  /// Waits until the current config round settles (or the whole
  /// source chain has had its chance), whichever comes first.
  /// Never throws: on timeout the caller proceeds with whatever
  /// config stands, and the configRevision listener still
  /// applies a late backend switch in-session.
  static Future<void> waitForSettled() async {
    if (settled.value) return;
    try {
      await ensureLoaded().timeout(settledWaitTimeout);
    } catch (_) {}
  }

  static Future<void> _load() async {
    var fetchSucceeded = false;
    try {
      // 1. Last good config from disk (instant, offline-safe), but
      // only while it is still usable: fresh enough, saved by this
      // app version, and not older than the built-in defaults.
      // This also restores a known Workers URL for step 2.
      try {
        final prefs = await SharedPreferences.getInstance();
        final cached = prefs.getString(_cacheKey);
        if (cached != null && cached.isNotEmpty) {
          final parsed = ServerConfig.tryParse(cached);
          final usable =
              parsed != null &&
              ServerConfig.isCacheUsable(
                cachedVersion: parsed.version,
                savedAtMs: prefs.getInt(_cacheAtKey),
                savedAppVersionCode: prefs.getInt(_cacheAppVersionKey),
                currentAppVersionCode: UpdateService.currentVersionCode,
                nowMs: DateTime.now().millisecondsSinceEpoch,
              );
          if (parsed != null && usable) {
            _setCurrent(parsed, cached);
          } else {
            debugPrint(
              '[ServerConfig] cached config stale/old, using defaults',
            );
            await prefs.remove(_cacheKey);
            await prefs.remove(_cacheAtKey);
            await prefs.remove(_cacheAppVersionKey);
            await prefs.remove(_etagKey);
            await prefs.remove(_etagUrlKey);
          }
        }
      } catch (e) {
        debugPrint('[ServerConfig] cache read error: $e');
      }

      // 2. Fresh config: Workers first when deployed, then
      // GitHub raw (canonical) and the mirror race in parallel.
      // Finding 274: the mirror answer is held until raw settles
      // and only applied if raw fails/answers older, so a stale
      // same-version mirror copy cannot beat the correct raw
      // answer. Finding 275: a mirror older than the built-in
      // defaults (e.g. v5 vs defaults v6 fixed lineup) is not
      // applied at all; defaults stand, nothing is cached, and
      // the round does not session-lock, so raw is retried
      // (throttled) instead of the old lineup ruling the session.
      final urls = sourceUrls();
      final hasWorkers = _current.backend.workersUrl.isNotEmpty;
      var startIndex = 0;
      if (hasWorkers && urls.isNotEmpty) {
        final outcome = await _fetchFrom(urls[0], sourceIndex: 0);
        startIndex = 1;
        if (outcome == _FetchOutcome.accepted ||
            outcome == _FetchOutcome.notModified) {
          fetchSucceeded = true;
        } else if (outcome == _FetchOutcome.settledOlder) {
          // Real but older answer: still race GitHub/mirror
          // for a newer config, but settle the round either way.
          fetchSucceeded = true;
          if (startIndex < urls.length) {
            await _raceSources(urls.sublist(startIndex),
                firstSourceIndex: startIndex);
          }
        }
      }
      if (!fetchSucceeded && startIndex < urls.length) {
        fetchSucceeded = await _raceSources(urls.sublist(startIndex),
            firstSourceIndex: startIndex);
      }
    } finally {
      // Only a settled round ends loading for the session; total
      // failure leaves the door open for a throttled retry.
      if (fetchSucceeded) {
        _loadedOnce = true;
        _lastFailedAttemptAt = null;
      } else {
        _lastFailedAttemptAt = DateTime.now();
      }
      _loading = null;
      settled.value = true;
    }
  }

  /// Races the remaining sources in parallel. The first source
  /// is canonical (GitHub raw); every later source (mirror) is
  /// held until the canonical answer settles (finding 274).
  /// Returns true when the round settled on a real config
  /// (accepted, unchanged, held mirror applied after canonical
  /// failure, or a valid older-than-current canonical answer).
  /// Returns false when only failures / an older-than-defaults
  /// mirror arrived (finding 275), so the caller retries later
  /// instead of session-locking on defaults or an old lineup.
  static Future<bool> _raceSources(List<String> urls,
      {required int firstSourceIndex}) async {
    if (urls.length == 1) {
      final outcome =
          await _fetchFrom(urls[0], sourceIndex: firstSourceIndex);
      return outcome != _FetchOutcome.failed &&
          outcome != _FetchOutcome.heldOlder;
    }
    final generation = ++_fetchGeneration;
    _heldMirror = null;
    final pending = <int, Future<_FetchOutcome>>{
      for (var i = 0; i < urls.length; i++)
        i: _fetchFrom(urls[i],
            sourceIndex: firstSourceIndex + i,
            holdForCanonical: i > 0,
            generation: generation),
    };
    var gotRealAnswer = false;
    while (pending.isNotEmpty) {
      final done = await Future.any(
        pending.entries.map(
          (e) => e.value.then((outcome) => (index: e.key, outcome: outcome)),
        ),
      );
      pending.remove(done.index);
      if (done.outcome == _FetchOutcome.accepted ||
          done.outcome == _FetchOutcome.notModified) {
        // Canonical (or an already-applied) answer won: discard
        // any held mirror and invalidate still-running sources,
        // so a late answer cannot swap the config under a
        // playing title.
        _fetchGeneration++;
        _heldMirror = null;
        return true;
      }
      if (done.outcome == _FetchOutcome.settledOlder) {
        gotRealAnswer = true;
      }
      // held: mirror answer waiting on canonical. heldOlder:
      // mirror older than defaults, deliberately not applied
      // and not a settled round (finding 275). Either way, keep
      // waiting while another source is still pending.
      if (pending.isEmpty && _heldMirror != null) {
        // Canonical failed or answered older than current, so
        // the held mirror is the best real answer: apply it now.
        final held = _heldMirror!;
        _heldMirror = null;
        await _applyFetched(held.url, held.config, held.body, held.etag);
        return true;
      }
    }
    _heldMirror = null;
    return gotRealAnswer;
  }

  static ({String url, ServerConfig config, String body, String? etag})?
      _heldMirror;
  static int _fetchGeneration = 0;

  static Future<void> _applyFetched(
      String url, ServerConfig parsed, String body, String? etag) async {
    _setCurrent(parsed, body);
    // Finding 275: never cache a body older than the built-in
    // defaults with a fresh timestamp; the next launch would
    // reject it as stale anyway, and writing it only risks the
    // old lineup being re-applied. (Held older mirrors are not
    // applied at all now; this guards any future caller.)
    if (parsed.version < ServerConfig.defaults.version) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_cacheKey, body);
      await prefs.setInt(
        _cacheAtKey,
        DateTime.now().millisecondsSinceEpoch,
      );
      await prefs.setInt(
        _cacheAppVersionKey,
        UpdateService.currentVersionCode,
      );
      if (etag != null && etag.isNotEmpty) {
        await prefs.setString(_etagKey, etag);
        await prefs.setString(_etagUrlKey, url);
      } else {
        await prefs.remove(_etagKey);
        await prefs.remove(_etagUrlKey);
      }
    } catch (_) {}
    debugPrint(
      '[ServerConfig] loaded v${parsed.version} '
      '(${parsed.servers.length} servers) from $url',
    );
  }

  static Future<_FetchOutcome> _fetchFrom(String url,
      {required int sourceIndex,
      bool holdForCanonical = false,
      int? generation}) async {
    try {
      final headers = <String, String>{};
      // Backend access gate (2027-01-02): the Worker only answers
      // the StreamMax apps / 9771.help. Send the package name so
      // it recognises this app. A package name is not a secret;
      // it only stops casual/other-site access.
      final workers = _current.backend.workersUrl;
      if (workers.isNotEmpty && url.startsWith(workers)) {
        headers['X-StreamMax-Package'] = 'com.waiz.streammax';
        final token = await _backendToken(workers);
        if (token != null) headers['Authorization'] = 'Bearer $token';
      }
      // Conditional request: only reuse an ETag for the exact URL
      // it came from (GitHub raw and the mirror have different
      // ETags for the same file).
      try {
        final prefs = await SharedPreferences.getInstance();
        final etag = prefs.getString(_etagKey);
        if (etag != null &&
            etag.isNotEmpty &&
            prefs.getString(_etagUrlKey) == url) {
          headers['If-None-Match'] = etag;
        }
      } catch (_) {}
      final res = await http
          .get(Uri.parse(url), headers: headers)
          .timeout(const Duration(seconds: 10)); // slow mobile data: 32KB config
      if (res.statusCode == 304) {
        debugPrint('[ServerConfig] $url unchanged (304), keeping cache');
        return _FetchOutcome.notModified;
      }
      if (res.statusCode != 200) {
        debugPrint('[ServerConfig] $url HTTP ${res.statusCode}');
        return _FetchOutcome.failed;
      }
      final parsed = ServerConfig.tryParse(res.body);
      if (parsed == null) {
        debugPrint('[ServerConfig] $url invalid, trying next source');
        return _FetchOutcome.failed;
      }
      if (parsed.version < ServerConfig.defaults.version) {
        // Finding 275: lagging mirror (jsDelivr caches @main)
        // older than the built-in defaults carries an OLD
        // lineup/order (v5 vs defaults v6 fixed Server 1-3).
        // Never apply it, never cache it, and do not let it
        // settle/session-lock the round: defaults stand and
        // the canonical source is retried (throttled) later.
        debugPrint('[ServerConfig] $url v${parsed.version} older '
            'than defaults v${ServerConfig.defaults.version}, '
            'not applied');
        return holdForCanonical
            ? _FetchOutcome.heldOlder
            : _FetchOutcome.failed;
      }
      if (parsed.version < _current.version) {
        debugPrint(
          '[ServerConfig] $url v${parsed.version} older than '
          'current v${_current.version}, trying next source',
        );
        return _FetchOutcome.settledOlder;
      }
      // Finding 227: a lagging mirror (non-canonical source)
      // must not overwrite a same-version config we already hold
      // with different content; only the canonical source may
      // replace same-version content (ads switch edits). Keyed
      // on holdForCanonical, not sourceIndex, so canonical raw
      // still counts as canonical when Workers sits before it.
      if (holdForCanonical &&
          parsed.version == _current.version &&
          _currentBodyHash != null &&
          _hash(res.body) != _currentBodyHash) {
        debugPrint('[ServerConfig] $url same-version mirror '
            'differs, keeping current');
        return _FetchOutcome.settledOlder;
      }
      if (generation != null && generation != _fetchGeneration) {
        return _FetchOutcome.settledOlder;
      }
      // Finding 274: a non-canonical (mirror) answer must not
      // win the race before the canonical raw answer settles.
      // This covers fresh install too: _current is then the
      // built-in defaults with no body hash, so the finding-227
      // same-version guard above cannot tell a stale mirror
      // copy from the correct one. Hold it; _raceSources
      // applies it only if canonical fails/answers older, and
      // discards it if canonical accepts or is unchanged (304).
      if (holdForCanonical) {
        _heldMirror = (
          url: url,
          config: parsed,
          body: res.body,
          etag: res.headers['etag'],
        );
        debugPrint('[ServerConfig] $url v${parsed.version} held '
            'until canonical source settles');
        return _FetchOutcome.held;
      }
      await _applyFetched(url, parsed, res.body, res.headers['etag']);
      return _FetchOutcome.accepted;
    } catch (e) {
      debugPrint('[ServerConfig] fetch error $url: $e');
      return _FetchOutcome.failed;
    }
  }
}

enum _FetchOutcome { accepted, notModified, settledOlder, held, heldOlder, failed }
