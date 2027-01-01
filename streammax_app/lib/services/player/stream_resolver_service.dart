import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../../models/movie.dart';
import '../api_service.dart';
import '../server_config_service.dart';
import '../server_failure_memory.dart';
import '../server_score_service.dart';
import '../moviebox_service.dart';
import '../netmirror_service.dart';
import '../../providers/hdhub4u_provider.dart';
import 'title_identity_logic.dart';

enum StreamMediaKind { hls, mp4, embed, invalid }

/// Resolves authorized streaming servers for Movies & TV Episodes,
/// validates URLs, and distinguishes HLS, MP4, and WebView embed playback.
class StreamResolverService {
  /// Per-movie probe cache (Phase 3): a title opened again in the
  /// same session does not re-probe every embed. Confirmed-ok is
  /// cached 6 hours, inconclusive 30 minutes; rejects are not
  /// cached here because failure memory already hides them for
  /// 1-7 days. Key: media|tmdb|season|episode|configId|configVersion
  /// (a servers.json version bump re-probes with fresh URLs).
  static final Map<String, ({_ProbeVerdict verdict, int expiryMs})>
      _probeCache = {};

  static String _probeCacheKey(
          Movie movie, bool isTv, int season, int episode, String configId) =>
      '${isTv ? 'tv' : 'movie'}|${movie.id}|$season|$episode|$configId'
      '|v${ServerConfigService.current.version}';

  /// Determines playback type safely using [Uri.tryParse].
  static StreamMediaKind detectMediaKind(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return StreamMediaKind.invalid;

    final baseUrl = trimmed.split('#').first;
    final uri = Uri.tryParse(baseUrl);
    if (uri == null) return StreamMediaKind.invalid;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return StreamMediaKind.invalid;
    if (uri.host.isEmpty) return StreamMediaKind.invalid;

    // Finding 78: media kind comes from the URL PATH suffix only.
    // A ".mp4"/".m3u8" substring in the query (e.g. an embed page
    // carrying ?file=movie.mp4 or a redirect token) must not turn
    // an embed page into a direct-media player, and a direct file
    // is recognised by its real extension (.m3u8/.mp4/.mkv at the
    // end of the path, query string ignored).
    final pathLower = uri.path.toLowerCase();
    if (pathLower.endsWith('.m3u8')) {
      return StreamMediaKind.hls;
    }
    if (pathLower.endsWith('.mp4') || pathLower.endsWith('.mkv')) {
      return StreamMediaKind.mp4;
    }
    return StreamMediaKind.embed;
  }

  /// Resolves available servers for [movie] in parallel with bounded timeouts
  /// so launching the player is fast and resilient.
  static Future<({
    List<StreamServer> servers,
    String? movieBoxUrl,
    String? netMirrorUrl,
  })> resolveServers(
    Movie movie, {
    bool isTv = false,
    int season = 1,
    int episode = 1,
    required bool isHindiAudio,
    String? episodeTitle,
  }) async {
    String? movieBoxUrl;
    String? netMirrorUrl;
    String? hdHubWatchUrl;

    // Server config (servers.json on GitHub) refreshes in parallel;
    // built-in defaults apply until it lands, so this never blocks
    // or empties the server list. Short bound only.
    await ServerConfigService.ensureLoaded()
        .timeout(const Duration(seconds: 2), onTimeout: () {})
        .catchError((_) {});
    final config = ServerConfigService.current;

    // Finding 273: Play4u is Server 1 in BOTH languages (fixed
    // lineup 2026-12-31), so availability must be checked in
    // English re-resolve too (episode/language switch, retry),
    // not only Hindi. Details page already confirms it in both
    // languages and the check is session-cached, so this normally
    // reuses that result. Play4u still only enters the pool when
    // availability is confirmed (generateServers gate unchanged).
    // Runs in parallel (3s bounded), so the list is not slowed.
    final hdHindiFuture = !config.isVisible('play4u')
        ? Future<bool>.value(false)
        : ApiService.checkHdHindiAvailable(
      imdbId: movie.imdbId,
      tmdbId: movie.id,
      isTv: isTv,
      season: season,
      episode: episode,
    );

    // Language is the tapped section's truth: an English tap on a
    // Hindi-default title (Endgame) must not resolve Hindi
    // providers (slow, up to 6s) and then put Hindi Watch /
    // Hindi MovieBox streams in the English pool (2026-12-29).
    final shouldCheckHindiProviders = isHindiAudio;

    if (shouldCheckHindiProviders) {
      final results = await Future.wait<String?>([
        !config.isVisible('moviebox')
            ? Future<String?>.value(null)
            : MovieBoxService.getHindiStream(
          tmdbId: movie.id,
          isTv: isTv,
          season: season,
          episode: episode,
          title: movie.title,
          year: movie.year,
          expectedRuntimeMinutes: movie.runtime ?? (isTv ? 20 : 40),
        ).timeout(const Duration(seconds: 6), onTimeout: () => null).catchError((_) => null),
        !config.isVisible('netmirror')
            ? Future<String?>.value(null)
            : NetMirrorService.resolveStream(
          movie.title,
          isTv: isTv,
          season: season,
          episode: episode,
          tmdbId: movie.id,
          year: movie.year,
        ).timeout(const Duration(seconds: 6), onTimeout: () => null).catchError((_) => null),
        // HDHub4u Watch Online, availability-gated: only a resolved
        // watch player URL adds the server. Sitemap cache is warmed
        // on Home, so this is normally fast; 6s bound on a cold cache.
        !config.isVisible('hdhub4u')
            ? Future<String?>.value(null)
            : HdHub4uProvider()
                .resolveWatchUrl(
              title: movie.title,
              year: movie.year,
              isTv: isTv,
              season: season,
              episode: episode,
            )
            .timeout(const Duration(seconds: 6), onTimeout: () => null)
            .catchError((_) => null),
      ]);
      movieBoxUrl = results[0];
      netMirrorUrl = results[1];
      hdHubWatchUrl = results[2];
    } else {
      // Even for English movies, try fast MovieBox direct MP4 resolution (~1-1.5s)
      // so playback starts instantly without ad-heavy third-party iframe delays.
      final match = !config.isVisible('moviebox')
          ? null
          : await MovieBoxService.resolveDownloadStream(
        title: movie.title,
        year: movie.year,
        tmdbId: movie.id > 0 ? movie.id : null,
        isTv: isTv,
        season: season,
        episode: episode,
        preferHindi: false,
        expectedRuntimeMinutes: movie.runtime ?? (isTv ? 20 : 40),
      ).timeout(const Duration(seconds: 4), onTimeout: () => null).catchError((_) => null);
      movieBoxUrl = match?.streamUrl;
    }

    final hdHindiAvailable = await hdHindiFuture;

    final rawServers = ApiService.generateServers(
      movie.id,
      isTv: isTv,
      season: season,
      episode: episode,
      isHindiAudio: isHindiAudio,
      netMirrorStreamUrl: netMirrorUrl,
      movieBoxStreamUrl: movieBoxUrl,
      hdHubWatchUrl: hdHubWatchUrl,
      originalLanguage: movie.originalLanguage,
      imdbId: movie.imdbId,
      hdHindiAvailable: hdHindiAvailable,
    );

    // Filter out any malformed/invalid URLs before handing to PlayerScreen
    final validServers = rawServers
        .where((s) => detectMediaKind(s.url) != StreamMediaKind.invalid)
        .toList();

    // Server-list honesty: hide servers that already failed for this
    // title, and embed servers whose page definitely says not-found.
    var honestServers = await filterServersForTitle(
      movie: movie,
      servers: validServers,
      isTv: isTv,
      season: season,
      episode: episode,
      isHindiAudio: isHindiAudio,
      episodeTitle: episodeTitle,
    );
    if (honestServers.isEmpty) {
      // Last-resort recovery: every server soft-banned by
      // slow-network timeouts must not leave the episode with
      // no Hindi pool at all. Definite bans (wrong movie /
      // not-found, 7-14d) stay hidden; probes still run.
      final retryRaw = ApiService.generateServers(
        movie.id,
        isTv: isTv,
        season: season,
        episode: episode,
        isHindiAudio: isHindiAudio,
        netMirrorStreamUrl: netMirrorUrl,
        movieBoxStreamUrl: movieBoxUrl,
        hdHubWatchUrl: hdHubWatchUrl,
        originalLanguage: movie.originalLanguage,
        imdbId: movie.imdbId,
        hdHindiAvailable: hdHindiAvailable,
        ignoreSoftFailureMemory: true,
      );
      honestServers = await filterServersForTitle(
        movie: movie,
        servers: retryRaw
            .where((s) => detectMediaKind(s.url) != StreamMediaKind.invalid)
            .toList(),
        isTv: isTv,
        season: season,
        episode: episode,
        isHindiAudio: isHindiAudio,
        episodeTitle: episodeTitle,
        ignoreSoftFailureMemory: true,
      );
    }

    return (
      servers: honestServers,
      movieBoxUrl: movieBoxUrl,
      netMirrorUrl: netMirrorUrl,
    );
  }

  /// Hide servers that should not be offered for this title:
  /// - servers remembered as failed for this exact title/episode
  ///   (see [ServerFailureMemory], 7-day expiry),
  /// - embed servers whose page definitely answers not-found
  ///   (HTTP 404/410 or a visible not-found message), and
  /// - embed servers whose page clearly names a different title
  ///   (wrong movie; see [TitleIdentityLogic]), and
  /// - embed servers whose page refuses this browser outright
  ///   ("open in Chrome" / "unsupported browser" style messages).
  ///
  /// Ranking order is the fixed config order (Hindi 5 + backup,
  /// English 5 + backup) and is never re-sorted here: probes only
  /// remove definite dead/wrong-title servers, so the number a
  /// user taps on details is the number in the player. A slow
  /// ranked server is handled by the player watchdog fallback.
  ///
  /// Embed probes run in parallel with a short bound and fail OPEN:
  /// a timeout, 403/429/5xx or any inconclusive answer keeps the
  /// server listed, because region/bot blocks must not hide a server
  /// that works from the user's phone. Provider/direct servers
  /// (MovieBox, NetMirror, HDHub4u, Play4u) are already
  /// availability-gated and are not probed here.
  ///
  /// Server numbers are NOT renumbered after filtering: Server 3
  /// must stay the config's third-ranked server even when a server
  /// above it is hidden for this title, so the number the user
  /// taps is the number that plays (2026-12-29). If every server is
  /// rejected/banned the result is EMPTY (finding 113): the
  /// player shows its unavailable view. The old behaviour put
  /// servers.first back — the very wrong-title/banned server
  /// that was just rejected — and auto-played it.
  static Future<List<StreamServer>> filterServersForTitle({
    required Movie movie,
    required List<StreamServer> servers,
    bool isTv = false,
    int season = 1,
    int episode = 1,
    bool probeEmbeds = true,
    bool isHindiAudio = false,
    String? episodeTitle,
    bool ignoreSoftFailureMemory = false,
  }) async {
    if (servers.isEmpty) return servers;
    // Finding 206: kill-switch re-check against current config.
    final config = ServerConfigService.current;
    servers = servers
        .where((s) =>
            s.configId == null || config.isVisible(s.configId!))
        .toList();
    if (servers.isEmpty) return servers;
    await ServerFailureMemory.ensureLoaded()
        .timeout(const Duration(seconds: 1), onTimeout: () {})
        .catchError((_) {});
    // Local score must be loaded before generateServers ranking
    // is trusted in the player (main also loads it at launch).
    await ServerScoreService.ensureLoaded()
        .timeout(const Duration(seconds: 1), onTimeout: () {})
        .catchError((_) {});
    final mediaType = isTv ? 'tv' : 'movie';
    // Failure-memory scope (Finding 41): language mode + config
    // version, so a Hindi-mode failure does not hide the server
    // in English mode and a servers.json version bump ends old
    // per-title bans.
    final failureScope =
        '${isHindiAudio ? 'hi' : 'en'}|v${ServerConfigService.current.version}';
    bool memoryBanned(StreamServer s) =>
        ServerFailureMemory.isFailed(
          mediaType: mediaType,
          tmdbId: movie.id,
          season: season,
          episode: episode,
          configId: s.configId,
          scope: failureScope,
        ) &&
        !(ignoreSoftFailureMemory &&
            ServerFailureMemory.isFailedSoft(
              mediaType: mediaType,
              tmdbId: movie.id,
              season: season,
              episode: episode,
              configId: s.configId,
              scope: failureScope,
            ));
    var kept = servers.where((s) => !memoryBanned(s)).toList();
    if (kept.isEmpty && !ignoreSoftFailureMemory) {
      // Pool emptied only by soft (timeout) bans: bring those
      // back as last resort instead of Stream Unavailable.
      // Definite 7-14d bans remain hidden.
      kept = servers
          .where((s) => ServerFailureMemory.isFailedSoft(
                mediaType: mediaType,
                tmdbId: movie.id,
                season: season,
                episode: episode,
                configId: s.configId,
                scope: failureScope,
              ))
          .toList();
    }

    if (probeEmbeds && kept.length > 1) {
      final config = ServerConfigService.current;
      final embedServers = kept.where((s) {
        final entry = s.configId == null ? null : config.byId(s.configId!);
        return entry != null &&
            entry.isEmbed &&
            entry.id != 'play4u' &&
            // One-title Urdu exception: never probe-demote the
            // only source for that title below the visible cap.
            entry.id != 'vidsrc-buzz';
      })
          // Abdul speed plan (2027-01-01): pehle 12 embed servers
          // ek sath parallel check, taake pehla playable foran
          // mile aur lambi sequential loading chain khatam ho.
          // Probe sirf page ka pehla hissa parhta hai (64KB cap),
          // is liye 12 parallel bhi halka hai. Us ke baad walay
          // backup fail-open rehte hain.
          .take(12)
          .toList();
      if (embedServers.isNotEmpty) {
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        _probeCache.removeWhere((_, v) => v.expiryMs <= nowMs);
        Future<_ProbeVerdict> probeCached(StreamServer server) async {
          final configId = server.configId;
          if (configId == null) {
            return _embedProbe(server.url, movie, episodeTitle: episodeTitle);
          }
          final cacheKey =
              _probeCacheKey(movie, isTv, season, episode, configId);
          final hit = _probeCache[cacheKey];
          if (hit != null && hit.expiryMs > nowMs) return hit.verdict;
          final verdict =
              await _embedProbe(server.url, movie, episodeTitle: episodeTitle);
          if (verdict == _ProbeVerdict.ok ||
              verdict == _ProbeVerdict.inconclusive) {
            _probeCache[cacheKey] = (
              verdict: verdict,
              expiryMs: nowMs +
                  (verdict == _ProbeVerdict.ok
                      ? const Duration(hours: 6).inMilliseconds
                      : const Duration(minutes: 30).inMilliseconds),
            );
          }
          return verdict;
        }

        // ANR guard (Wildwood Server 1 English, 2027-01-01,
        // "StreamMax isn't responding" on Connecting to Fast
        // Streaming Mirrors): 12 probes at once, each reading
        // 64KB and parsing title/visible-text on the UI isolate
        // while the WebView player was loading, saturated the
        // main thread. Same 12 servers, same speed goal, but
        // 4 at a time with a yield between batches, a hard
        // overall deadline (a Future.timeout alone does not
        // cancel the underlying probes), and an early exit as
        // soon as a batch confirms a playable server -- the
        // rest fail open as backup, exactly as before.
        final results = List<_ProbeVerdict>.filled(
            embedServers.length, _ProbeVerdict.inconclusive);
        final probeDeadline =
            DateTime.now().add(const Duration(milliseconds: 2200));
        for (var start = 0; start < embedServers.length; start += 4) {
          if (DateTime.now().isAfter(probeDeadline)) break;
          final end = (start + 4 < embedServers.length)
              ? start + 4
              : embedServers.length;
          final batch = await Future.wait<_ProbeVerdict>(
            embedServers.sublist(start, end).map(probeCached),
          ).timeout(
            const Duration(milliseconds: 1800),
            onTimeout: () => List<_ProbeVerdict>.filled(
                end - start, _ProbeVerdict.inconclusive),
          ).catchError(
            (_) => List<_ProbeVerdict>.filled(
                end - start, _ProbeVerdict.inconclusive),
          );
          for (var i = 0; i < batch.length; i++) {
            results[start + i] = batch[i];
          }
          if (batch.contains(_ProbeVerdict.ok)) break;
          // Let the UI isolate breathe between batches.
          await Future<void>.delayed(const Duration(milliseconds: 16));
        }
        final deadIds = <String>{};
        final titleMatchedIds = <String>{};
        for (var i = 0; i < embedServers.length; i++) {
          final configId = embedServers[i].configId;
          if (configId == null) continue;
          if (results[i] == _ProbeVerdict.reject ||
              results[i] == _ProbeVerdict.rejectTitle) {
            deadIds.add(configId);
            ServerFailureMemory.recordFailure(
              mediaType: mediaType,
              tmdbId: movie.id,
              season: season,
              episode: episode,
              configId: configId,
              // Wrong-title bans 7 days for this title (was 1):
              // a 1-day ban let the same wrong movie return as
              // Server 1 next day (Abdul, 2026-12-31). Other
              // titles/servers unaffected; expiry revives it.
              days: 7,
              scope: failureScope,
            );
          } else if (results[i] == _ProbeVerdict.ok) {
            titleMatchedIds.add(configId);
          }
        }
        if (deadIds.isNotEmpty) {
          kept = kept.where((s) => !deadIds.contains(s.configId)).toList();
        }
        // Abdul speed plan: jis server ke page par sahi title
        // mila, wo pool mein sab se pehle. Ye PLAYABLE confirm
        // nahi hai (poster/page load bhi nahi): asal confirm
        // sirf video progress chalne par hota hai, sheet mein
        // ye server tab tak Unverified hi rahega. Details par ab Server
        // buttons nahi hain (sirf Hindi/English box), is liye
        // purana number-mapping masla nahi raha; pehla playable
        // foran lagana hi maqsad hai. Confirmed ke andar aur
        // baqi pool mein category ranking order barqarar hai.
        if (titleMatchedIds.isNotEmpty) {
          final confirmed = kept
              .where((s) => titleMatchedIds.contains(s.configId))
              .toList();
          final rest = kept
              .where((s) => !titleMatchedIds.contains(s.configId))
              .toList();
          kept = [...confirmed, ...rest];
        }
      }
    }

    return kept;
  }

  /// Three-state embed probe. [_ProbeVerdict.reject] only on a
  /// definite rejection: a not-found answer, a browser-block page
  /// ("open in Chrome" style), or a page that clearly names a
  /// different title than the movie's title (wrong movie).
  /// [_ProbeVerdict.ok] only when the page names the right title.
  /// Everything else (JS shell, brand only, region/bot answer,
  /// timeout) is inconclusive and fails open, keeping its ranked
  /// slot. Visible text only for not-found/browser
  /// markers: script/style payloads are stripped first, because
  /// some players (Nxsha) carry a hidden "PAGE NOT FOUND" boundary
  /// in their JS bundle even when the player page itself is fine.
  static Future<_ProbeVerdict> _embedProbe(String rawUrl, Movie movie,
      {String? episodeTitle}) async {
    final client = http.Client();
    try {
      // Finding 126: stream at most 128 KB, then close.
      final req = http.Request('GET', Uri.parse(rawUrl.split('#').first))
        ..headers['User-Agent'] =
            'Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 Chrome/124 Mobile Safari/537.36';
      final streamed =
          await client.send(req).timeout(const Duration(milliseconds: 2500));
      if (streamed.statusCode == 404 || streamed.statusCode == 410) {
        return _ProbeVerdict.reject;
      }
      if (streamed.statusCode != 200) return _ProbeVerdict.inconclusive;
      final bytes = <int>[];
      await for (final chunk in streamed.stream
          .timeout(const Duration(milliseconds: 2500))) {
        bytes.addAll(chunk);
        if (bytes.length >= 32768) break;
      }
      final bodyText = String.fromCharCodes(bytes.take(32768));
      final candidates = TitleIdentityLogic.extractCandidates(bodyText);
      // Stream's own name (JSON-LD/video attrs) outvotes page
      // heading: heading "Inherit" + stream "Diary of Victoria"
      // is a wrong movie, not a match (2026-12-31).
      final identity = TitleIdentityLogic.verdictForPage(
        movie.title,
        candidates: candidates,
        strongCandidates:
            TitleIdentityLogic.extractStrongCandidates(bodyText),
        // Episode's own name is a legitimate stream title:
        // JSON-LD naming the episode (not the show) must not
        // read as wrong-movie and ban the server 7 days for
        // that episode only (Hindi ek episode ati, dusri nahi).
        alsoExpectedTitles: [movie.originalTitle, episodeTitle],
      );
      if (identity == TitleVerdict.mismatch) {
        return _ProbeVerdict.rejectTitle;
      }
      // ANR fix: no regex over the page body. The old
      // <script[\s\S]*?</script> strip over up to 128 KB of
      // minified JS, times 10 parallel probes on the UI isolate,
      // could saturate the main thread (details/player ANR).
      // Linear scan removes script/style blocks and tags.
      // Title already confirmed: no need for the visible-text
      // scan (ANR guard above). Markers only matter when the
      // title check was inconclusive.
      if (identity == TitleVerdict.match) return _ProbeVerdict.ok;
      final body = _visibleText(bodyText);
      const markers = [
        'media not found',
        'video not found',
        'content not found',
        "we couldn't find this content",
        'episode is not available',
        'cannot get /',
      ];
      if (markers.any(body.contains) ||
          TitleIdentityLogic.isBrowserBlocked(body)) {
        return _ProbeVerdict.reject;
      }
      return identity == TitleVerdict.match
          ? _ProbeVerdict.ok
          : _ProbeVerdict.inconclusive;
    } catch (_) {
      return _ProbeVerdict.inconclusive;
    } finally {
      client.close();
    }
  }


  /// Lowercased visible text: script/style blocks and tags
  /// removed with a single linear scan (no regex backtracking).
  static String _visibleText(String html) {
    final lower = html.toLowerCase();
    final out = StringBuffer();
    var i = 0;
    while (i < lower.length) {
      if (lower.startsWith('<script', i) ||
          lower.startsWith('<style', i)) {
        final closeTag =
            lower.startsWith('<script', i) ? '</script>' : '</style>';
        final end = lower.indexOf(closeTag, i);
        if (end < 0) break;
        i = end + closeTag.length;
        out.write(' ');
        continue;
      }
      final ch = lower[i];
      if (ch == '<') {
        final end = lower.indexOf('>', i);
        if (end < 0) break;
        i = end + 1;
        out.write(' ');
        continue;
      }
      out.write(ch);
      i++;
    }
    return out.toString();
  }

  /// Performs a fast HEAD/GET reachability check for a server URL.
  static Future<bool> probeServerReachable(String rawUrl) async {
    final kind = detectMediaKind(rawUrl);
    if (kind == StreamMediaKind.invalid) return false;
    final cleanUrl = rawUrl.split('#').first;
    try {
      final res = await http
          .get(
            Uri.parse(cleanUrl),
            headers: const {
              'User-Agent':
                  'Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 Chrome/124 Mobile Safari/537.36',
            },
          )
          .timeout(const Duration(seconds: 5));
      if (res.statusCode < 200 || res.statusCode >= 400) return false;
      final bodyLower = res.body.toLowerCase();
      if (bodyLower.contains('media not found') ||
          bodyLower.contains("we couldn't find this content") ||
          bodyLower.contains('captcha-button')) {
        return false;
      }
      return true;
    } catch (e) {
      debugPrint('[StreamResolver] Probe failed for $cleanUrl: $e');
      return false;
    }
  }
}

/// Embed probe outcome for one title (see
/// [StreamResolverService.filterServersForTitle]).
enum _ProbeVerdict { ok, reject, rejectTitle, inconclusive }
