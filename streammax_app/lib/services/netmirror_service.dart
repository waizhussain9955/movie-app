import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'netmirror_match_logic.dart';

class NetMirrorService {
  static String? _resolvedApiUrl;
  static DateTime? _apiResolvedAt;
  /// Finding 77: resolved streams are cached with the title's
  /// identity in the key and a 45-minute TTL. Signed CDN URLs
  /// expire, and two different titles that share a search string
  /// (remakes, same-name movies) must never share an entry.
  static final Map<String, ({String url, DateTime savedAt})> _streamCache =
      {};
  static const Duration _streamCacheTtl = Duration(minutes: 45);

  static String _streamCacheKey({
    required String searchTitle,
    required bool isTv,
    required int season,
    required int episode,
    int? tmdbId,
    String? year,
  }) {
    final yearPart = (year ?? '').trim();
    return 'tmdb:${tmdbId ?? 0}|year:$yearPart|'
        '${searchTitle.trim().toLowerCase()}|$isTv|$season|$episode';
  }

  /// Drop the cached stream for one title (finding 77): called
  /// when playback of a NetMirror stream fails, so the next
  /// resolve fetches a fresh signed URL instead of replaying the
  /// dead one for the rest of the session.
  static void evictCachedStream({
    required String title,
    bool isTv = false,
    int season = 1,
    int episode = 1,
    int? tmdbId,
    String? year,
  }) {
    final searchTitle = (tmdbId != null && !isTv && _knownTitles.containsKey(tmdbId))
        ? _knownTitles[tmdbId]!
        : title;
    _streamCache.remove(_streamCacheKey(
      searchTitle: searchTitle,
      isTv: isTv,
      season: season,
      episode: episode,
      tmdbId: tmdbId,
      year: year,
    ));
  }

  /// Drop every cached entry pointing at [url] (finding 77).
  /// Identity-free safety net for the player failure path, where
  /// the exact resolve-time title/year may not be at hand.
  static void evictCachedStreamByUrl(String? url) {
    if (url == null || url.isEmpty) return;
    _streamCache.removeWhere((_, entry) => entry.url == url);
  }

  /// Known NetMirror search titles for TMDB ids whose catalogue title
  /// differs from the TMDB title (same pattern as
  /// MovieBoxService._knownTitles). The alias makes the lookup direct
  /// instead of relying on contains-matching and result order.
  static const Map<int, String> _knownTitles = {
    // Pirates of the Caribbean: Dead Men Tell No Tales - TMDB 166426.
    // NetMirror (Hotstar) indexes it under its international title
    // "Pirates of the Caribbean - Salazar's Revenge" (id 1260018339);
    // its HLS master lists a full-length Hindi audio rendition
    // (LANGUAGE="hin", 861 segments, ~129 min).
    166426: "Salazar's Revenge",
    // The Avengers (2012) - TMDB 24428. NetMirror (Hotstar) indexes it as
    // "Marvel's The Avengers" (id 1660000015); its HLS master lists a
    // full-length Hindi audio rendition (LANGUAGE="hin", 953 segments,
    // ~143 min). Without the alias the app's contains-match resolves the
    // plain title to "The Avengers: Earth's Mightiest Heroes" (animated
    // series), which is the first result of the plain-title search.
    24428: "Marvel's The Avengers",
    // Avengers: Age of Ultron - TMDB 99861. NetMirror (Hotstar) indexes it
    // as "Marvel's Avengers: Age Of Ultron" (id 1260018315); Hindi audio
    // rendition full-length (942 segments, ~141 min). Without the alias
    // the colon-split clean title is just "Avengers", and the app's
    // contains-match resolves it to "Avengers Endgame: Encore" (first
    // result containing "Avengers").
    99861: "Marvel's Avengers: Age Of Ultron",
    // Avengers: Infinity War - TMDB 299536 needs NO alias: the app's exact
    // match finds "Avengers: Infinity War" (Hotstar id 1660010677) by its
    // own title; Hindi audio rendition full-length (996 segments, ~149 min).
  };

  static const List<String> _discoveryDomains = [
    'https://mobiledetects.com',
    'https://mobiledetect.app',
    'https://mobidetect.store',
    'https://mobidetect.cc',
    'https://mobidetect.art',
    'https://mobidetect.live',
    'https://mobidetect.pro',
    'https://mobidetect.xyz',
  ];

  static const Map<String, String> _headers = {
    'X-Requested-With': 'NetmirrorNewTV v1.0',
    'Ott': 'nf',
    'User-Agent': 'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 Chrome/124 Mobile Safari/537.36',
    'Accept': 'application/json, text/plain, */*',
  };

  /// Resolve active NewTV backend URL (with 1-hour cache and fast parallel probe)
  static Future<String?> getApiUrl() async {
    if (_resolvedApiUrl != null && _apiResolvedAt != null) {
      if (DateTime.now().difference(_apiResolvedAt!).inMinutes < 60) {
        return _resolvedApiUrl;
      }
    }

    // Finding 148: probe ALL domains (two waves of 4).
    Future<String?> probeWave(List<String> domains) async {
    final results = await Future.wait(
      domains.map((domain) async {
        try {
          final res = await http.get(
            Uri.parse('$domain/checknewtv.php'),
            headers: _headers,
          ).timeout(const Duration(seconds: 4));

          if (res.statusCode == 200) {
            final data = json.decode(res.body);
            if (data['token_hash'] != null) {
              final decoded = utf8.decode(base64.decode(data['token_hash'].toString()));
              return decoded.replaceAll(RegExp(r'/+$'), '');
            }
          }
        } catch (_) {}
        return null;
      }),
    );

    for (final url in results) {
      if (url != null && url.startsWith('https://')) {
        return url;
      }
    }
    return null;
    }
    final found = await probeWave(_discoveryDomains.take(4).toList()) ??
        await probeWave(_discoveryDomains.skip(4).toList());
    if (found != null) {
      _resolvedApiUrl = found;
      _apiResolvedAt = DateTime.now();
      return _resolvedApiUrl;
    }
    // Finding 148: fallback is NOT cached; next call re-discovers.
    return 'https://tv.imgcdn.kim';
  }

  static const List<String> _abuseMarkers = [
    '220884',
    'veed',
    'abuse',
    'ratelimit',
    'stop_abuse',
    'too many requests',
    'wait few minutes',
  ];

  static bool _looksAbusive(String text) {
    final lower = text.toLowerCase();
    return _abuseMarkers.any(lower.contains);
  }

  /// Check whether a resolved HLS link is actually the NetMirror
  /// abuse / rate-limit clip ("STOP — Too Many Requests").
  /// The audio rendition stays clean, so only a playlist check can catch it.
  /// Returns true when the stream must be rejected (caller falls back to a
  /// clean embed server and must NOT cache the flagged URL).
  static Future<bool> _isAbuseStream(String videoLink, String referer) async {
    // 1. The link itself sometimes carries the marker.
    if (_looksAbusive(videoLink)) return true;

    try {
      // 2. Master playlist. The CDN needs the Referer header here —
      //    without it the request answers 404 and the check silently passes
      //    (that is why the old filter, which sent no Referer, never caught
      //    anything even before it was removed).
      final masterRes = await http.get(
        Uri.parse(videoLink),
        headers: {..._headers, 'Referer': referer},
      ).timeout(const Duration(seconds: 4));
      if (masterRes.statusCode != 200) return false;
      final master = masterRes.body;
      if (_looksAbusive(master)) return true;

      // 3. Video rendition playlist. The abuse clip usually hides here —
      //    the master only lists rendition URIs. Check the first (default)
      //    video level; when the IP is rate-limited every level carries the
      //    same clip, so one check is representative.
      final lines = master.split('\n');
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i].trim();
        if (line.startsWith('#EXT-X-STREAM-INF')) {
          var j = i + 1;
          while (j < lines.length &&
              (lines[j].trim().isEmpty || lines[j].trim().startsWith('#'))) {
            j++;
          }
          if (j >= lines.length) break;
          final renditionUri = lines[j].trim();
          final renditionUrl = renditionUri.startsWith('http')
              ? renditionUri
              : Uri.parse(videoLink).resolve(renditionUri).toString();
          try {
            final renditionRes = await http.get(
              Uri.parse(renditionUrl),
              headers: {..._headers, 'Referer': referer},
            ).timeout(const Duration(seconds: 4));
            if (renditionRes.statusCode == 200 &&
                _looksAbusive(renditionRes.body)) {
              return true;
            }
          } catch (_) {}
          break;
        }
      }
    } catch (_) {}
    return false;
  }

  /// Search and resolve direct HLS stream (.m3u8) with Multi-Audio (Hindi, English, etc.)
  /// [tmdbId] lets known-title aliases override the search title (see [_knownTitles]).
  static Future<String?> resolveStream(
    String title, {
    bool isTv = false,
    int season = 1,
    int episode = 1,
    int? tmdbId,
    String? year,
  }) async {
    // Known-title alias: search NetMirror under the catalogue title.
    final searchTitle = (tmdbId != null && !isTv && _knownTitles.containsKey(tmdbId))
        ? _knownTitles[tmdbId]!
        : title;

    final cacheKey = _streamCacheKey(
      searchTitle: searchTitle,
      isTv: isTv,
      season: season,
      episode: episode,
      tmdbId: tmdbId,
      year: year,
    );
    final cachedEntry = _streamCache[cacheKey];
    if (cachedEntry != null) {
      if (DateTime.now().difference(cachedEntry.savedAt) <
          _streamCacheTtl) {
        debugPrint('⚡ [NetMirror] Cache hit for $cacheKey');
        return cachedEntry.url;
      }
      // Expired signed URL: evict and resolve fresh below.
      _streamCache.remove(cacheKey);
    }

    try {
      final api = await getApiUrl();
      if (api == null) return null;

      // 1. Clean title for search (e.g. remove year or extra text)
      final cleanTitle = searchTitle.split('(').first.split(':').first.trim();

      // Search across OTT providers in parallel for fast response (nf=Netflix, hs=Hotstar, pv=Prime Video)
      final ottList = ['nf', 'hs', 'pv'];
      final searchBatches = await Future.wait(
        ottList.map((ott) async {
          try {
            final searchRes = await http.get(
              Uri.parse('$api/newtv/search.php?s=${Uri.encodeComponent(cleanTitle)}'),
              headers: {..._headers, 'Ott': ott},
            ).timeout(const Duration(seconds: 4));

            if (searchRes.statusCode == 200) {
              final searchData = json.decode(searchRes.body);
              final r = searchData['searchResult'] as List? ?? [];
              if (r.isNotEmpty) return (ott, r);
            }
          } catch (_) {}
          return (ott, <dynamic>[]);
        }),
      );

      // Finding 71: merge ALL OTT batches and pick the best scored
      // match. The old code took the first non-empty batch and, with
      // no match, played its first result (a different movie); a
      // blank title also won the contains check. Now: empty titles
      // are skipped, no reasonable match means null (server hidden),
      // and the first result is never auto-played.
      final merged = <({String ott, Map<String, dynamic> item})>[];
      final seenKeys = <String>{};
      for (final batch in searchBatches) {
        for (final raw in batch.$2) {
          if (raw is! Map) continue;
          final item = Map<String, dynamic>.from(raw);
          final candidateTitle =
              (item['t'] ?? item['title'] ?? item['name'] ?? '')
                  .toString()
                  .trim();
          if (candidateTitle.isEmpty) continue;
          final dedupeKey = '${batch.$1}:${item['id']}';
          if (!seenKeys.add(dedupeKey)) continue;
          merged.add((ott: batch.$1, item: item));
        }
      }
      if (merged.isEmpty) return null;

      int? yearOf(Object? raw) {
        if (raw == null) return null;
        final m = RegExp(r'(19|20)\d{2}').firstMatch(raw.toString());
        return m == null ? null : int.tryParse(m.group(0)!);
      }

      final bestIndex = bestNetMirrorMatchIndex(
        fullTitle: searchTitle,
        cleanTitle: cleanTitle,
        candidates: merged
            .map((e) =>
                (e.item['t'] ?? e.item['title'] ?? e.item['name'] ?? '')
                    .toString())
            .toList(),
        candidateYears: merged
            .map((e) => yearOf(
                e.item['y'] ?? e.item['year'] ?? e.item['releaseYear']))
            .toList(),
        queryYear: yearOf(year),
        isTv: isTv,
        season: season,
      );
      if (bestIndex < 0) {
        debugPrint(
            '[NetMirror] No reasonable title match for "$searchTitle" '
            'in ${merged.length} results; hiding server');
        return null;
      }
      final match = merged[bestIndex].item;
      final ottHeaders = {..._headers, 'Ott': merged[bestIndex].ott};
      final targetShowId = match['id']?.toString();
      if (targetShowId == null || targetShowId.isEmpty) return null;

      // 2. Fetch Post Details (seasons & episodes)
      final postRes = await http.get(
        Uri.parse('$api/newtv/post.php?id=$targetShowId'),
        headers: {...ottHeaders, 'Lastep': '', 'Usertoken': ''},
      ).timeout(const Duration(seconds: 14));

      if (postRes.statusCode != 200) return null;
      final postData = json.decode(postRes.body);

      String? targetEpisodeId;

      if (isTv) {
        // Digit-boundary matching: S1 must not match S10, E1 not E10.
        bool hasToken(String str, String token) =>
            RegExp('(^|[^0-9])${RegExp.escape(token)}([^0-9]|\$)')
                .hasMatch(str);

        bool matchesSeasonInfo(List info) {
          return info.any((i) {
            final str = i.toString().toLowerCase();
            return hasToken(str, 's$season') ||
                hasToken(str, 'season $season');
          });
        }

        bool matchesEpInfo(int? epNum, List info) {
          if (epNum != null) return epNum == episode;
          return info.any((i) {
            final str = i.toString().toLowerCase();
            return hasToken(str, 'e$episode') ||
                hasToken(str, 'episode $episode');
          });
        }

        final episodes = (postData['episodes'] as List? ?? []).cast<Map<String, dynamic>>();

        // Try to find matching episode in initial list
        for (final ep in episodes) {
          final epNum = int.tryParse(ep['ep']?.toString() ?? '');
          final infoList = (ep['info'] as List? ?? []);
          if (matchesSeasonInfo(infoList) && matchesEpInfo(epNum, infoList)) {
            targetEpisodeId = ep['id']?.toString();
            break;
          }
        }

        // If not found in page 1, fetch season-specific episodes
        if (targetEpisodeId == null && postData['season'] is List) {
          final seasons = (postData['season'] as List).cast<Map<String, dynamic>>();
          Map<String, dynamic>? seasonObj;
          for (final s in seasons) {
            final sLabel = (s['s'] ?? '').toString().toLowerCase();
            if (hasToken(sLabel, 'season $season') ||
                hasToken(sLabel, 's$season')) {
              seasonObj = s;
              break;
            }
          }
          // Finding 203: no label match = season unavailable.
          // Never index/first fallback to a wrong season.

          if (seasonObj != null) {
            final seasonId = seasonObj['id']?.toString();
            if (seasonId != null) {
              final epRes = await http.get(
                Uri.parse('$api/newtv/episodes.php?id=${Uri.encodeComponent(seasonId)}'),
                headers: ottHeaders,
              ).timeout(const Duration(seconds: 14));

              if (epRes.statusCode == 200) {
                final epData = json.decode(epRes.body);
                final sEpisodes = (epData['episodes'] as List? ?? []).cast<Map<String, dynamic>>();
                for (final ep in sEpisodes) {
                  final epNum = int.tryParse(ep['ep']?.toString() ?? '');
                  final infoList = (ep['info'] as List? ?? []);
                  if (matchesEpInfo(epNum, infoList)) {
                    targetEpisodeId = ep['id']?.toString();
                    break;
                  }
                }
              }
            }
          }
        }
      } else {
        // For Movies, use main_id or showId
        targetEpisodeId = postData['main_id']?.toString() ?? targetShowId;
      }

      if (targetEpisodeId == null) return null;

      // 3. Resolve Player Stream URL
      final playerRes = await http.get(
        Uri.parse('$api/newtv/player.php?id=$targetEpisodeId'),
        headers: {...ottHeaders, 'Usertoken': ''},
      ).timeout(const Duration(seconds: 14));

      if (playerRes.statusCode != 200) return null;
      final playerData = json.decode(playerRes.body);
      final videoLink = playerData['video_link']?.toString();
      final referer = playerData['referer']?.toString() ?? 'https://net52.cc';

      if (videoLink != null && videoLink.isNotEmpty) {
        // Abuse filter: reject the rate-limit clip so the player falls back
        // to a clean embed server. Never cache a flagged stream — even
        // with the 45-minute TTL (finding 77) one bad resolve would
        // poison every retry until it expired.
        if (await _isAbuseStream(videoLink, referer)) {
          debugPrint(
              '⚠️ [NetMirror] Abuse/rate-limit stream detected, falling back to clean embed server');
          return null;
        }

        final fullStream = '$videoLink#referer=$referer';
        _streamCache[cacheKey] = (url: fullStream, savedAt: DateTime.now());
        debugPrint('🎯 [NetMirror] Found dual-audio HLS stream: $fullStream');
        return fullStream;
      }
    } catch (e) {
      debugPrint('⚠️ [NetMirror] Stream resolution error: $e');
    }
    return null;
  }
}

