import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/movie.dart';
import 'server_config_service.dart';
import 'server_failure_memory.dart';
import 'server_score_service.dart';

class ApiService {
  static const String tmdbFallbackUrl = 'https://api.themoviedb.org/3';
  // 100% verified active TMDB Key
  static const String tmdbApiKey = '15d2ea6d0dc1d476efbca3eba2b9bbfb';

  static const String _kHomeFeedCacheKey = 'streammax_home_feed_cache_v2';
  static const String _kHomeFeedCacheAtKey = 'streammax_home_feed_cache_at';
  // Per-category save times (finding 59): one fresh category must
  // not renew every stale category for another 24 hours.
  static const String _kHomeFeedCacheAtMapKey =
      'streammax_home_feed_cache_at_map_v1';
  static const Duration _homeCacheMaxAge = Duration(hours: 24);
  static const Set<String> _homeFeedKeys = {
    'hero',
    'latest',
    'trending',
    'series',
    'bollywood',
    'topRated',
    'action',
    'hollywood',
    'hindiDubbed',
    'anime',
    'pakistani_dramas',
  };

  /// Where the last [getHomeFeed] result came from: 'fresh',
  /// 'fresh-cache' (45-min shortcut, finding 249), 'cache' or
  /// 'sample'. Kept for compatibility; new callers should use
  /// [getHomeFeedWithSource], because this shared static can be
  /// overwritten by a concurrent request before it is read
  /// (finding 95).
  static String lastFeedSource = 'fresh';

  // ── Safe parsing (finding 89) ────────────────────────────────
  // TMDB / cache payloads are external data: a field with an
  // unexpected type (string rating, double runtime, non-map list
  // entry) must degrade or skip that one item, never throw and
  // take the whole category, search page or cache down.
  static int _safeInt(Object? value, [int fallback = 0]) {
    if (value is num) return value.toInt();
    if (value is String) {
      final text = value.trim();
      return int.tryParse(text) ?? double.tryParse(text)?.toInt() ?? fallback;
    }
    return fallback;
  }

  static int? _safeIntOrNull(Object? value) {
    if (value is num) return value.toInt();
    if (value is String) {
      final text = value.trim();
      return int.tryParse(text) ?? double.tryParse(text)?.toInt();
    }
    return null;
  }

  static double _safeDouble(Object? value, [double fallback = 0.0]) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value.trim()) ?? fallback;
    return fallback;
  }

  static String? _safeString(Object? value) {
    if (value is String) return value;
    if (value is num || value is bool) return value.toString();
    return null;
  }

  static Map<String, dynamic>? _asStringMap(Object? value) {
    if (value is! Map) return null;
    return value.map((k, v) => MapEntry(k.toString(), v));
  }

  static List<String> _genreNames(Object? value) {
    if (value is! List) return const [];
    final names = <String>[];
    for (final genre in value) {
      final name =
          genre is Map ? _safeString(genre['name']) : _safeString(genre);
      if (name != null && name.isNotEmpty) names.add(name);
    }
    return names;
  }

  /// Parses a raw list item by item: non-map entries and items
  /// whose parse throws are skipped, the rest survive.
  static List<T> _parseItems<T>(
    Object? raw,
    T Function(Map<String, dynamic> item) parse, {
    bool Function(Map<String, dynamic> item)? include,
  }) {
    if (raw is! List) return [];
    final out = <T>[];
    for (final entry in raw) {
      final item = _asStringMap(entry);
      if (item == null) continue;
      if (include != null && !include(item)) continue;
      try {
        out.add(parse(item));
      } catch (_) {
        // Finding 89: skip the malformed item only.
      }
    }
    return out;
  }

  // In-memory query cache for instant search responses.
  // Bounded LRU (insertion order = least-recently-used first) with a
  // TTL, so a long session cannot grow it forever and a query that
  // once came back empty / stale is retried against the network
  // instead of staying dead until app restart (finding 51).
  static final Map<String, List<Movie>> _searchCache = {};
  static final Map<String, DateTime> _searchCacheAt = {};
  static const int _searchCacheMaxEntries = 30;
  static const Duration _searchCacheTtl = Duration(minutes: 15);

  /// Per-category cache timestamps. Falls back to the legacy single
  /// global timestamp for caches written before finding 59, so an
  /// existing cache keeps its original (bounded) age instead of
  /// becoming immortal or instantly dead.
  static Map<String, int> _readHomeCacheTimestamps(
    SharedPreferences prefs,
    Iterable<String> cachedKeys,
  ) {
    final result = <String, int>{};
    try {
      final raw = prefs.getString(_kHomeFeedCacheAtMapKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = json.decode(raw);
        if (decoded is Map) {
          decoded.forEach((key, value) {
            if (value is num) result[key.toString()] = value.toInt();
          });
        }
      }
    } catch (_) {}
    if (result.isEmpty) {
      final legacyAt = prefs.getInt(_kHomeFeedCacheAtKey);
      if (legacyAt != null) {
        for (final key in cachedKeys) {
          result[key] = legacyAt;
        }
      }
    }
    return result;
  }

  static bool _isHomeCategoryFresh(int? savedAtMs, int nowMs) {
    if (savedAtMs == null) return false;
    final ageMs = nowMs - savedAtMs;
    return ageMs >= 0 && ageMs <= _homeCacheMaxAge.inMilliseconds;
  }

  /// Loads cached home feed from disk instantly (0ms) so app opens
  /// without internet. Each category expires on its own timestamp
  /// (finding 59); expired or unknown categories are dropped, the
  /// rest still serve offline.
  static Future<Map<String, List<Movie>>?> getCachedHomeFeed() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kHomeFeedCacheKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = json.decode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final timestamps = _readHomeCacheTimestamps(prefs, decoded.keys);
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final Map<String, List<Movie>> result = {};
      decoded.forEach((key, val) {
        if (!_homeFeedKeys.contains(key)) return;
        if (!_isHomeCategoryFresh(timestamps[key], nowMs)) return;
        if (val is! List) return;
        // Finding 89: per-item parse; one corrupt cached item is
        // skipped instead of killing its whole category.
        final movies = _parseItems(val, Movie.fromJson);
        if (movies.isNotEmpty) result[key] = movies;
      });
      if (result.isNotEmpty) return result;
    } catch (e) {
      debugPrint('[ApiService] Cache read error: $e');
    }
    return null;
  }

  /// Saves only [freshKeys] categories, merging into the existing
  /// cache: a category filled from cache must not be re-saved as if
  /// fresh (that kept dead categories alive forever). Only fresh
  /// categories get a new timestamp; expired/unknown categories are
  /// pruned from the stored cache (finding 59).
  static Future<void> _saveHomeFeedToCache(
      Map<String, List<Movie>> feed, Set<String> freshKeys) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final Map<String, dynamic> serializable = {};
      final existingRaw = prefs.getString(_kHomeFeedCacheKey);
      Map<String, int> timestamps = {};
      if (existingRaw != null && existingRaw.isNotEmpty) {
        final decoded = json.decode(existingRaw);
        if (decoded is Map<String, dynamic>) {
          timestamps = _readHomeCacheTimestamps(prefs, decoded.keys);
          decoded.forEach((key, val) {
            if (!_homeFeedKeys.contains(key)) return;
            if (!_isHomeCategoryFresh(timestamps[key], nowMs)) return;
            serializable[key] = val;
          });
        }
      }
      timestamps.removeWhere(
        (key, savedAt) =>
            !_homeFeedKeys.contains(key) ||
            !_isHomeCategoryFresh(savedAt, nowMs),
      );
      for (final key in freshKeys) {
        final list = feed[key];
        if (list != null && list.isNotEmpty) {
          serializable[key] = list.map((m) => m.toJson()).toList();
          timestamps[key] = nowMs;
        }
      }
      await prefs.setString(_kHomeFeedCacheKey, json.encode(serializable));
      await prefs.setString(_kHomeFeedCacheAtMapKey, json.encode(timestamps));
    } catch (e) {
      debugPrint('[ApiService] Cache save error: $e');
    }
  }

  static Future<http.Response?> _safeGet(String url, String tag) async {
    try {
      final res = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) {
        debugPrint('[ApiService] $tag failed with HTTP ${res.statusCode}');
        return null;
      }
      return res;
    } catch (e) {
      debugPrint('[ApiService] $tag request error: $e');
      return null;
    }
  }

  /// Selects the Top 5 Latest Eligible Movies sorted by verified release date descending.
  static List<Movie> selectTop5LatestMovies(List<Movie> candidates) {
    final now = DateTime.now();
    final eligible = candidates.where((m) {
      if ((m.backdropUrl == null || m.backdropUrl!.isEmpty) &&
          (m.posterUrl == null || m.posterUrl!.isEmpty)) {
        return false;
      }
      if (m.releaseDate == null || m.releaseDate!.isEmpty) return false;
      final parsed = DateTime.tryParse(m.releaseDate!);
      if (parsed == null) return false;
      return !parsed.isAfter(now);
    }).toList();

    eligible.sort((a, b) {
      final da = DateTime.tryParse(a.releaseDate ?? '') ?? DateTime(1900);
      final db = DateTime.tryParse(b.releaseDate ?? '') ?? DateTime(1900);
      final cmp = db.compareTo(da);
      if (cmp != 0) return cmp;
      return b.rating.compareTo(a.rating);
    });

    if (eligible.length >= 5) {
      return eligible.take(5).toList();
    }
    // Backfill only with remaining valid latest items if fewer than 5 had dates
    final seen = eligible.map((m) => m.id).toSet();
    final merged = List<Movie>.from(eligible);
    for (final m in candidates) {
      if (merged.length >= 5) break;
      if (!m.isUpcoming && seen.add(m.id)) {
        merged.add(m);
      }
    }
    return merged.take(5).toList();
  }

  /// Fetch Home Feed with isolated per-category resilience (one timeout never drops other categories)
  static Future<Map<String, List<Movie>>> getHomeFeed(
      {bool isOfflineOnly = false}) async {
    final result = await getHomeFeedWithSource(isOfflineOnly: isOfflineOnly);
    return result.feed;
  }

  /// Finding 95: same feed, but the source ('fresh' /
  /// 'fresh-cache' / 'cache' / 'sample') travels with the return
  /// value instead of the shared [lastFeedSource] static, so a
  /// concurrent refresh cannot make this result report another
  /// request's source.
  static Future<({Map<String, List<Movie>> feed, String source})>?
      _homeFeedInFlight;
  static bool _homeFeedInFlightForce = false;

  static Future<({Map<String, List<Movie>> feed, String source})>
      getHomeFeedWithSource(
          {bool isOfflineOnly = false, bool forceRefresh = false}) {
    // Finding 162: coalesce concurrent refreshes. Finding 249:
    // a forced (pull-to-refresh) request must not be coalesced
    // into an earlier non-forced one that may return the 45-min
    // cache shortcut; it runs fresh once that request settles.
    final inFlight = _homeFeedInFlight;
    if (!isOfflineOnly && inFlight != null) {
      if (!forceRefresh || _homeFeedInFlightForce) return inFlight;
      final chained = () async {
        try {
          await inFlight;
        } catch (_) {}
        return _getHomeFeedWithSourceInner(forceRefresh: true);
      }();
      _homeFeedInFlight = chained;
      _homeFeedInFlightForce = true;
      chained.whenComplete(() {
        if (identical(_homeFeedInFlight, chained)) {
          _homeFeedInFlight = null;
          _homeFeedInFlightForce = false;
        }
      }).ignore();
      return chained;
    }
    final future = _getHomeFeedWithSourceInner(
        isOfflineOnly: isOfflineOnly, forceRefresh: forceRefresh);
    if (!isOfflineOnly) {
      _homeFeedInFlight = future;
      _homeFeedInFlightForce = forceRefresh;
      future.whenComplete(() {
        if (identical(_homeFeedInFlight, future)) {
          _homeFeedInFlight = null;
          _homeFeedInFlightForce = false;
        }
      }).ignore();
    }
    return future;
  }

  static Future<({Map<String, List<Movie>> feed, String source})>
      _getHomeFeedWithSourceInner(
          {bool isOfflineOnly = false, bool forceRefresh = false}) async {
    if (isOfflineOnly) {
      final cached = await getCachedHomeFeed();
      if (cached != null) {
        lastFeedSource = 'cache';
        return (feed: cached, source: 'cache');
      }
      lastFeedSource = 'sample';
      return (feed: _buildSampleFeed(), source: 'sample');
    }

    final cachedFeed = await getCachedHomeFeed();
    if (!forceRefresh && cachedFeed != null && cachedFeed.length >= 8) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final ts = _readHomeCacheTimestamps(prefs, cachedFeed.keys);
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        // Finding 249: the 45-min shortcut (finding 162) must be
        // gated on the OLDEST cached category, not the newest:
        // one just-saved category used to renew every stale
        // category for another 45 minutes. A category with no
        // timestamp also blocks the shortcut.
        final allWithinTtl = cachedFeed.keys.every((key) {
          final savedAt = ts[key];
          if (savedAt == null) return false;
          final ageMs = nowMs - savedAt;
          return ageMs >= 0 && ageMs < 45 * 60 * 1000;
        });
        if (allWithinTtl) {
          // Intentional fresh cache, not an offline fallback:
          // report 'fresh-cache' so the Offline banner does not
          // show while the user is online (finding 249).
          lastFeedSource = 'fresh-cache';
          return (feed: cachedFeed, source: 'fresh-cache');
        }
      } catch (_) {}
    }

    try {
      final today = DateTime.now().toIso8601String().split('T').first;
      final responses = await Future.wait([
        // 0: Trending Movies
        _safeGet('$tmdbFallbackUrl/trending/movie/week?api_key=$tmdbApiKey&page=1', 'trending'),
        // 1: Trending TV Series
        _safeGet('$tmdbFallbackUrl/trending/tv/week?api_key=$tmdbApiKey&page=1', 'series'),
        // 2: Bollywood & Hindi Original
        _safeGet('$tmdbFallbackUrl/discover/movie?api_key=$tmdbApiKey&with_original_language=hi&sort_by=popularity.desc&release_date.lte=$today&page=1', 'bollywood'),
        // 3: Top Rated Movies
        _safeGet('$tmdbFallbackUrl/movie/top_rated?api_key=$tmdbApiKey&page=1', 'topRated'),
        // 4: Latest / Now Playing in Cinemas
        _safeGet('$tmdbFallbackUrl/movie/now_playing?api_key=$tmdbApiKey&page=1', 'latest'),
        // 5: Action & Thriller Movies
        _safeGet('$tmdbFallbackUrl/discover/movie?api_key=$tmdbApiKey&with_genres=28,53&sort_by=popularity.desc&release_date.lte=$today&page=1', 'action'),
        // 6: Hollywood Blockbusters (English language, high revenue)
        _safeGet('$tmdbFallbackUrl/discover/movie?api_key=$tmdbApiKey&with_original_language=en&sort_by=revenue.desc&release_date.lte=$today&page=1', 'hollywood'),
        // 7: Hindi Dubbed / Pan-India Multi-Audio Releases
        _safeGet('$tmdbFallbackUrl/discover/movie?api_key=$tmdbApiKey&with_original_language=te|ta|kn|ml&region=IN&sort_by=popularity.desc&release_date.lte=$today&page=1', 'hindiDubbed'),
        // 8: Popular Anime (Japanese animation)
        _safeGet('$tmdbFallbackUrl/discover/tv?api_key=$tmdbApiKey&with_genres=16&with_original_language=ja&sort_by=popularity.desc&first_air_date.lte=$today&page=1', 'anime'),
        // 9: Pakistani Drama Serials (Urdu Drama genre 18 from PK)
        _safeGet('$tmdbFallbackUrl/discover/tv?api_key=$tmdbApiKey&with_original_language=ur&with_origin_country=PK&with_genres=18&sort_by=popularity.desc&first_air_date.lte=$today&page=1', 'pakistani_dramas'),
        // 10: Latest page 2 (finding 69) — one TMDB page is only
        // ~20 titles, so the 30-title Latest grid needs two pages.
        _safeGet('$tmdbFallbackUrl/movie/now_playing?api_key=$tmdbApiKey&page=2', 'latest_page2'),
      ]);

      List<Movie> parseMovies(http.Response? res, String type, {bool hindiDubbed = false, int? limit}) {
        if (res == null) return [];
        try {
          final decoded = _asStringMap(json.decode(res.body));
          // Finding 89: per-item parse; one malformed entry is
          // skipped, the rest of the category survives.
          var mapped = _parseItems(
            decoded?['results'],
            (item) =>
                _mapJsonToMovie(item, type, isHindiDubbed: hindiDubbed),
            include: (item) => item['poster_path'] != null,
          );
          if (limit != null) mapped = mapped.take(limit).toList();
          return mapped;
        } catch (e) {
          debugPrint('[ApiService] JSON parse error ($type): $e');
          return [];
        }
      }

      final movies = parseMovies(responses[0], 'movie');
      final tvShows = parseMovies(responses[1], 'tv');
      final bollywood = parseMovies(responses[2], 'movie');
      final topRated = parseMovies(responses[3], 'movie');
      // Finding 69: merge Latest pages 1+2, dedupe, cap at 30.
      final latestMovies = dedupeMovies([
        ...parseMovies(responses[4], 'movie'),
        ...parseMovies(responses[10], 'movie'),
      ])
        ..sort((a, b) => (b.releaseDate ?? '').compareTo(a.releaseDate ?? ''));
      final latest30 = latestMovies.take(30).toList();
      final actionMovies = parseMovies(responses[5], 'movie');
      final hollywood = parseMovies(responses[6], 'movie');
      final hindiDubbed = parseMovies(responses[7], 'movie', hindiDubbed: true);
      final anime = parseMovies(responses[8], 'tv');
      var pakistaniDramas = parseMovies(responses[9], 'tv');

      // Finding 158: fallback only on a real 200-empty strict
      // result (not network failure), origin country PK kept.
      if (pakistaniDramas.isEmpty && responses[9] != null) {
        final urFallbackRes = await _safeGet(
          '$tmdbFallbackUrl/discover/tv?api_key=$tmdbApiKey&with_original_language=ur&with_origin_country=PK&without_genres=10763,10764,10767&sort_by=popularity.desc&first_air_date.lte=$today&page=1',
          'pakistani_dramas_fallback',
        );
        pakistaniDramas = parseMovies(urFallbackRes, 'tv');
      }

      // Every category counts (findings 59+87): fresh anime/action/etc.
      // must not be discarded just because the first four failed.
      final anyFresh = movies.isNotEmpty ||
          latest30.isNotEmpty ||
          tvShows.isNotEmpty ||
          bollywood.isNotEmpty ||
          topRated.isNotEmpty ||
          actionMovies.isNotEmpty ||
          hollywood.isNotEmpty ||
          hindiDubbed.isNotEmpty ||
          anime.isNotEmpty ||
          pakistaniDramas.isNotEmpty;

      if (anyFresh) {
        var usedCache = false;
        List<Movie> pickOrCache(List<Movie> fresh, String cacheKey) {
          if (fresh.isNotEmpty) return fresh;
          final cached = cachedFeed?[cacheKey] ?? <Movie>[];
          if (cached.isNotEmpty) usedCache = true;
          return cached;
        }

        final resolvedLatest = pickOrCache(latest30, 'latest');
        // Prefer a fresh hero source over a cached one.
        final heroFromLatest =
            latest30.isNotEmpty ||
            (resolvedLatest.isNotEmpty && movies.isEmpty);
        final heroSource =
            heroFromLatest ? resolvedLatest : pickOrCache(movies, 'trending');
        // Hero is only as fresh as the list it was built from: a
        // hero derived from cached latest/trending must not be
        // saved (or reported) as fresh (finding 59).
        final heroFresh = heroFromLatest
            ? latest30.isNotEmpty
            : movies.isNotEmpty;

        final feed = {
          'hero': selectTop5LatestMovies(heroSource),
          'latest': resolvedLatest,
          'trending': pickOrCache(movies, 'trending'),
          'series': pickOrCache(tvShows, 'series'),
          'bollywood': pickOrCache(bollywood, 'bollywood'),
          'topRated': pickOrCache(topRated, 'topRated'),
          'action': pickOrCache(actionMovies, 'action'),
          'hollywood': pickOrCache(hollywood, 'hollywood'),
          'hindiDubbed': pickOrCache(hindiDubbed, 'hindiDubbed'),
          'anime': pickOrCache(anime, 'anime'),
          'pakistani_dramas': pickOrCache(pakistaniDramas, 'pakistani_dramas'),
        };

        // Partially cached feed is reported as cache so the stale
        // banner shows instead of presenting old rows as live.
        final source = usedCache ? 'cache' : 'fresh';
        lastFeedSource = source;
        final freshKeys = <String>{
          if (latest30.isNotEmpty) 'latest',
          if (heroFresh) 'hero',
          if (movies.isNotEmpty) 'trending',
          if (tvShows.isNotEmpty) 'series',
          if (bollywood.isNotEmpty) 'bollywood',
          if (topRated.isNotEmpty) 'topRated',
          if (actionMovies.isNotEmpty) 'action',
          if (hollywood.isNotEmpty) 'hollywood',
          if (hindiDubbed.isNotEmpty) 'hindiDubbed',
          if (anime.isNotEmpty) 'anime',
          if (pakistaniDramas.isNotEmpty) 'pakistani_dramas',
        };
        _saveHomeFeedToCache(feed, freshKeys);
        return (feed: feed, source: source);
      }
    } catch (e) {
      debugPrint('[ApiService] Home feed fetch error: $e');
    }

    if (cachedFeed != null) {
      lastFeedSource = 'cache';
      return (feed: cachedFeed, source: 'cache');
    }

    lastFeedSource = 'sample';
    return (feed: _buildSampleFeed(), source: 'sample');
  }

  static Map<String, List<Movie>> _buildSampleFeed() {
    final sampleMovies = _getSampleMovies();
    return {
      'hero': sampleMovies.take(3).toList(),
      'latest': sampleMovies,
      'trending': sampleMovies.where((m) => m.mediaType == 'movie').toList(),
      'series': sampleMovies.where((m) => m.mediaType == 'tv').toList(),
      'bollywood': sampleMovies.where((m) => m.isHindi).toList(),
      'topRated': sampleMovies,
      'action': sampleMovies.where((m) => m.mediaType == 'movie').toList(),
      'hollywood': sampleMovies.where((m) => m.originalLanguage == 'en' && m.mediaType == 'movie').toList(),
      'hindiDubbed': sampleMovies.where((m) => m.isHindiDubbed).toList(),
      'anime': <Movie>[],
      'pakistani_dramas': <Movie>[],
    };
  }

  /// Get Movie Details + All 6 Servers
  static Future<Movie?> getMovieDetails(int id) async {
    try {
      final res = await http.get(
        Uri.parse('$tmdbFallbackUrl/movie/$id?api_key=$tmdbApiKey&append_to_response=credits'),
      ).timeout(const Duration(seconds: 8));

      if (res.statusCode == 200) {
        final d = _asStringMap(json.decode(res.body));
        if (d == null) return null;
        // Finding 96: the response must be for the id asked for.
        // Defaulting a missing/malformed id to the requested one
        // made every response look like an id match.
        final movieId = _safeInt(d['id'], -1);
        if (movieId != id) return null;
        final imdb = _safeString(d['imdb_id']);
        final language = _safeString(d['original_language']) ?? 'en';
        return Movie(
          id: movieId,
          title: _safeString(d['title']) ?? 'Movie',
          overview: _safeString(d['overview']) ?? '',
          posterUrl: tmdbImageUrl(d['poster_path'], 'w342'),
          backdropUrl: tmdbImageUrl(d['backdrop_path'], 'w780'),
          rating: _safeDouble(d['vote_average']),
          year: (_safeString(d['release_date']) ?? '').split('-').first,
          mediaType: 'movie',
          genres: _genreNames(d['genres']),
          runtime: _safeIntOrNull(d['runtime']),
          releaseDate: _safeString(d['release_date']),
          originalLanguage: language,
          originalTitle: _safeString(d['original_title']),
          imdbId: (imdb == null || imdb.isEmpty) ? null : imdb,
          servers: generateServers(movieId,
              isTv: false, imdbId: imdb, originalLanguage: language),
        );
      }
    } catch (_) {}

    return null;
  }

  /// Get TV Series Details + Seasons List
  static Future<Map<String, dynamic>> getTVDetails(int id) async {
    try {
      final res = await http.get(
        Uri.parse('$tmdbFallbackUrl/tv/$id?append_to_response=external_ids&api_key=$tmdbApiKey'),
      ).timeout(const Duration(seconds: 8));

      if (res.statusCode == 200) {
        final d = _asStringMap(json.decode(res.body));
        if (d == null) throw const FormatException('TV details not a map');
        // Finding 89: per-season parse; a malformed season entry
        // is skipped instead of failing the whole details fetch.
        final seasons = _parseItems(d['seasons'], Season.fromJson)
            .where((s) => s.seasonNumber > 0) // exclude specials (season 0)
            .toList();
        // Finding 96: same id verification as movie details; a
        // mismatched TV response goes to the error fallback
        // instead of merging another show's seasons.
        final showId = _safeInt(d['id'], -1);
        if (showId != id) {
          throw const FormatException('TV details id mismatch');
        }
        final imdb = _safeString(
            _asStringMap(d['external_ids'])?['imdb_id'] ?? d['imdb_id']);
        final language = _safeString(d['original_language']) ?? 'en';

        final movie = Movie(
          id: showId,
          title: _safeString(d['name']) ?? 'TV Show',
          overview: _safeString(d['overview']) ?? '',
          posterUrl: tmdbImageUrl(d['poster_path'], 'w342'),
          backdropUrl: tmdbImageUrl(d['backdrop_path'], 'w780'),
          rating: _safeDouble(d['vote_average']),
          year: (_safeString(d['first_air_date']) ?? '').split('-').first,
          mediaType: 'tv',
          genres: _genreNames(d['genres']),
          releaseDate: _safeString(d['first_air_date']),
          originalLanguage: language,
          originalTitle: _safeString(d['original_name']),
          imdbId: (imdb == null || imdb.isEmpty) ? null : imdb,
          servers: generateServers(showId,
              isTv: true,
              season: 1,
              episode: 1,
              imdbId: imdb,
              originalLanguage: language),
        );

        // Money Heist (71446): TMDB lists only 3 broadcast parts. Override with full 5 Netflix seasons!
        if (id == 71446) {
          final fullMoneyHeistSeasons = [
            Season(id: 714461, seasonNumber: 1, name: 'Season 1', episodeCount: 13),
            Season(id: 714462, seasonNumber: 2, name: 'Season 2', episodeCount: 9),
            Season(id: 714463, seasonNumber: 3, name: 'Season 3', episodeCount: 8),
            Season(id: 714464, seasonNumber: 4, name: 'Season 4', episodeCount: 8),
            Season(id: 714465, seasonNumber: 5, name: 'Season 5', episodeCount: 10),
          ];
          return {'movie': movie, 'seasons': fullMoneyHeistSeasons, 'error': false};
        }

        return {'movie': movie, 'seasons': seasons, 'error': false};
      }
    } catch (_) {}

    return {
      'movie': Movie(
        id: id,
        title: 'TV Series',
        rating: 0,
        year: '',
        mediaType: 'tv',
        servers: generateServers(id, isTv: true, season: 1, episode: 1),
      ),
      'seasons': <Season>[],
      // Lets the detail screen tell a failed fetch apart from a show
      // that genuinely has no seasons, and offer Retry. The fallback
      // movie above stays for any caller that only reads 'movie'.
      'error': true,
    };
  }

  /// Get Episodes for a TV Season
  static Future<List<Episode>> getSeasonEpisodes(int tvId, int seasonNumber) async {
    // Money Heist (71446): Netflix 5 Seasons episode structure
    if (tvId == 71446) {
      final counts = {1: 13, 2: 9, 3: 8, 4: 8, 5: 10};
      final total = counts[seasonNumber] ?? 8;
      try {
        final res = await http.get(
          Uri.parse('$tmdbFallbackUrl/tv/$tvId/season/$seasonNumber?api_key=$tmdbApiKey'),
        ).timeout(const Duration(seconds: 5));

        if (res.statusCode == 200) {
          final d = _asStringMap(json.decode(res.body));
          final rawEpisodes = d?['episodes'];
          if (rawEpisodes is List && rawEpisodes.isNotEmpty) {
            final list = _parseItems(
                rawEpisodes, (e) => Episode.fromJson(e, seasonNumber));
            if (list.length < total) {
              for (int i = list.length + 1; i <= total; i++) {
                list.add(Episode(
                  id: 7144600 + seasonNumber * 100 + i,
                  name: 'Episode $i',
                  episodeNumber: i,
                  seasonNumber: seasonNumber,
                  overview: 'Money Heist Season $seasonNumber Episode $i (Hindi Dubbed)',
                  stillUrl: list.isNotEmpty ? list.first.stillUrl : null,
                ));
              }
            }
            return list;
          }
        }
      } catch (_) {}

      // Fallback generator for Seasons 4 & 5 or offline/failed TMDB
      return List.generate(total, (i) {
        final epNum = i + 1;
        return Episode(
          id: 7144600 + seasonNumber * 100 + epNum,
          name: 'Episode $epNum',
          episodeNumber: epNum,
          seasonNumber: seasonNumber,
          overview: 'Money Heist Season $seasonNumber Episode $epNum (Hindi Dubbed)',
          stillUrl: null,
        );
      });
    }

    try {
      final res = await http.get(
        Uri.parse('$tmdbFallbackUrl/tv/$tvId/season/$seasonNumber?api_key=$tmdbApiKey'),
      ).timeout(const Duration(seconds: 8));

      if (res.statusCode == 200) {
        final d = _asStringMap(json.decode(res.body));
        // Finding 89: per-episode parse, malformed entries skipped.
        return _parseItems(
            d?['episodes'], (e) => Episode.fromJson(e, seasonNumber));
      }
    } catch (_) {}
    return [];
  }

  /// Search Movies & TV Shows with live query + caching.
  /// [page] defaults to 1 so existing callers are unchanged
  /// (finding 69).
  static Future<List<Movie>> search(String query, {int page = 1}) async =>
      (await searchPage(query, page: page)).results;

  /// Finding 69: paged search with TMDB total_pages for load-more.
  /// Only page 1 uses/populates the query cache.
  /// Finding 119: [failed] distinguishes a network/server
  /// failure from a genuine zero-result answer. Failures return
  /// NO results — the old sample-title fallback presented
  /// hardcoded titles as real search results offline.
  static Future<
      ({List<Movie> results, int page, int totalPages, bool failed})>
      searchPage(String query, {int page = 1}) async {
    final clean = query.trim().toLowerCase();
    if (clean.isEmpty) {
      return (results: <Movie>[], page: page, totalPages: page, failed: false);
    }

    final cachedAt = _searchCacheAt[clean];
    if (page == 1 &&
        cachedAt != null &&
        DateTime.now().difference(cachedAt) < _searchCacheTtl) {
      // Refresh LRU position and hand out a copy so callers can
      // never mutate the cached list.
      final cached = _searchCache.remove(clean)!;
      _searchCache[clean] = cached;
      // Cached page 1: total unknown, assume more may exist so
      // load-more still tries page 2 (it stops on an empty page).
      return (
        results: List<Movie>.of(cached),
        page: 1,
        totalPages: 1 << 30,
        failed: false,
      );
    }
    if (page == 1) {
      _searchCache.remove(clean);
      _searchCacheAt.remove(clean);
    }

    try {
      final res = await http.get(
        Uri.parse('$tmdbFallbackUrl/search/multi?api_key=$tmdbApiKey&query=${Uri.encodeComponent(clean)}&include_adult=false&page=$page'),
      ).timeout(const Duration(seconds: 8));

      if (res.statusCode == 200) {
        final decoded = _asStringMap(json.decode(res.body));
        final totalPages = _safeInt(decoded?['total_pages'], page);
        // Finding 89: per-item parse; one malformed result is
        // skipped instead of dropping search to sample fallback.
        final results = _parseItems(
          decoded?['results'],
          (item) => _mapJsonToMovie(
              item, _safeString(item['media_type']) ?? 'movie'),
          include: (item) {
            final hasTitle = item['title'] != null || item['name'] != null;
            final hasImage =
                item['poster_path'] != null || item['backdrop_path'] != null;
            return hasTitle && hasImage;
          },
        );

        // Never cache an empty result: the title may appear later
        // and the same query must be allowed to hit the network
        // again in this session.
        if (page == 1 && results.isNotEmpty) {
          _searchCache[clean] = List<Movie>.of(results);
          _searchCacheAt[clean] = DateTime.now();
          while (_searchCache.length > _searchCacheMaxEntries) {
            final oldest = _searchCache.keys.first;
            _searchCache.remove(oldest);
            _searchCacheAt.remove(oldest);
          }
        }
        return (
          results: results,
          page: page,
          totalPages: totalPages,
          failed: false,
        );
      }
    } catch (_) {}

    // Network error / timeout / non-200: an honest failure the
    // UI can show with Retry (finding 119), never sample titles
    // dressed as results and never a fake "No results".
    return (results: <Movie>[], page: page, totalPages: page, failed: true);
  }

  /// Finding 69: first occurrence wins, keyed by media type + id
  /// (a movie and a series can share a TMDB id).
  static List<Movie> dedupeMovies(Iterable<Movie> movies) {
    final seen = <String>{};
    final out = <Movie>[];
    for (final m in movies) {
      if (seen.add('${m.mediaType}/${m.id}')) out.add(m);
    }
    return out;
  }

  /// Finding 69: one page of a home category, for load-more in the
  /// category grid. [category] is a home-feed key ('latest',
  /// 'trending', 'series', 'bollywood', 'topRated', 'action',
  /// 'hollywood', 'hindiDubbed', 'anime', 'pakistani_dramas').
  /// Same endpoints as [getHomeFeed]; page defaults to 1.
  static Future<
          ({List<Movie> results, int page, int totalPages, bool failed})>
      getCategoryPage(String category, {int page = 1}) async {
    final today = DateTime.now().toIso8601String().split('T').first;
    final spec = switch (category) {
      'latest' => ('movie/now_playing', 'movie', false),
      'trending' => ('trending/movie/week', 'movie', false),
      'series' => ('trending/tv/week', 'tv', false),
      // Finding 250: same date filters as the home feed, so
      // Load More cannot surface upcoming/unreleased titles
      // that page 1 (home feed) correctly excluded.
      'bollywood' => (
          'discover/movie?with_original_language=hi&sort_by=popularity.desc&release_date.lte=$today',
          'movie',
          false
        ),
      'topRated' => ('movie/top_rated', 'movie', false),
      'action' => (
          'discover/movie?with_genres=28,53&sort_by=popularity.desc&release_date.lte=$today',
          'movie',
          false
        ),
      'hollywood' => (
          'discover/movie?with_original_language=en&sort_by=revenue.desc&release_date.lte=$today',
          'movie',
          false
        ),
      'hindiDubbed' => (
          'discover/movie?with_original_language=te|ta|kn|ml&region=IN&sort_by=popularity.desc&release_date.lte=$today',
          'movie',
          true
        ),
      'anime' => (
          'discover/tv?with_genres=16&with_original_language=ja&sort_by=popularity.desc&first_air_date.lte=$today',
          'tv',
          false
        ),
      'pakistani_dramas' => (
          'discover/tv?with_original_language=ur&with_origin_country=PK&with_genres=18&sort_by=popularity.desc&first_air_date.lte=$today',
          'tv',
          false
        ),
      _ => null,
    };
    if (spec == null) {
      return (results: <Movie>[], page: page, totalPages: page, failed: false);
    }
    final (path, type, hindiDubbed) = spec;
    final sep = path.contains('?') ? '&' : '?';
    // Finding 248: page is its own explicit segment so Load
    // More always requests the requested page, never page 1.
    final url = '$tmdbFallbackUrl/$path${sep}api_key=$tmdbApiKey'
        '&page=$page';
    try {
      final res = await http
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 8));
      if (res.statusCode == 200) {
        final decoded = _asStringMap(json.decode(res.body));
        final totalPages = _safeInt(decoded?['total_pages'], page);
        // Finding 89: per-item parse, malformed entries skipped.
        final results = _parseItems(
          decoded?['results'],
          (item) =>
              _mapJsonToMovie(item, type, isHindiDubbed: hindiDubbed),
          include: (item) => item['poster_path'] != null,
        );
        return (
            results: results, page: page, totalPages: totalPages, failed: false);
      }
    } catch (_) {}
    // Failure is distinct from a genuine empty last page, so the
    // caller can offer a retry instead of ending pagination.
    return (results: <Movie>[], page: page, totalPages: page, failed: true);
  }

  static Movie _mapJsonToMovie(Map<String, dynamic> json, String defaultType, {bool isHindiDubbed = false}) {
    // Finding 89: safe scalars; finding 88: keep imdbId when the
    // payload carries one (list endpoints usually do not, details
    // fetch remains the main source) plus originalTitle.
    final type = _safeString(json['media_type']) ?? defaultType;
    final isTv = type == 'tv';
    final id = _safeInt(json['id']);
    final imdb = _safeString(
        json['imdb_id'] ?? _asStringMap(json['external_ids'])?['imdb_id']);
    final language = _safeString(json['original_language']) ?? '';

    return Movie(
      id: id,
      title: _safeString(json['title'] ?? json['name']) ?? 'Untitled',
      overview: _safeString(json['overview']) ?? '',
      posterUrl: tmdbImageUrl(json['poster_path'], 'w342'),
      backdropUrl: tmdbImageUrl(json['backdrop_path'], 'w780'),
      rating: _safeDouble(json['vote_average']),
      year: (_safeString(json['release_date'] ?? json['first_air_date']) ?? '')
          .split('-')
          .first,
      mediaType: type.isEmpty ? defaultType : type,
      releaseDate:
          _safeString(json['release_date'] ?? json['first_air_date']),
      originalLanguage: language.isEmpty ? 'en' : language,
      originalTitle:
          _safeString(json['original_title'] ?? json['original_name']),
      isHindiDubbed: isHindiDubbed,
      imdbId: (imdb == null || imdb.isEmpty) ? null : imdb,
      servers: generateServers(id, isTv: isTv),
    );
  }

  /// Definite Play4u availability answers, cached per title/episode
  /// so server lists do not re-check on every open.
  // Finding 151: TTL cache + in-flight dedupe, key includes URL.
  // Finding 252: expired entries are pruned and the cache is
  // size-capped; before, entries (incl. old config-version keys)
  // were never removed and the map grew for the whole session.
  static final Map<String, ({bool value, int atMs})>
      _hdHindiAvailabilityCache = {};
  static final Map<String, Future<bool>> _hdHindiInFlight = {};
  static const int _hdHindiCacheTtlMs = 30 * 60 * 1000;
  static const int _hdHindiCacheMaxEntries = 256;

  static void _pruneHdHindiCache(int nowMs) {
    _hdHindiAvailabilityCache.removeWhere((_, entry) {
      final ageMs = nowMs - entry.atMs;
      return ageMs < 0 || ageMs >= _hdHindiCacheTtlMs;
    });
    while (_hdHindiAvailabilityCache.length >
        _hdHindiCacheMaxEntries) {
      var oldestKey = _hdHindiAvailabilityCache.keys.first;
      var oldestAt = _hdHindiAvailabilityCache[oldestKey]!.atMs;
      for (final entry in _hdHindiAvailabilityCache.entries) {
        if (entry.value.atMs < oldestAt) {
          oldestAt = entry.value.atMs;
          oldestKey = entry.key;
        }
      }
      _hdHindiAvailabilityCache.remove(oldestKey);
    }
  }

  static String _hdHindiCacheKey(String imdbId, bool isTv, int season, int episode) =>
      isTv ? '$imdbId/s$season/e$episode' : imdbId;

  /// Checks whether Play4u actually carries this title/episode before the
  /// HD Hindi server is offered (Abdul's rule: only servers where the
  /// movie is actually available should show, Hindi server last).
  ///
  /// Definite answers (HTTP 200 player page / HTTP 404 not-found) are
  /// cached for 30 minutes (finding 252: expired entries pruned,
  /// cache size-capped). A timeout or network error returns false
  /// (server hidden) but is NOT cached, so the next open retries instead
  /// of hiding HD Hindi for the whole session on one bad network moment.
  static Future<bool> checkHdHindiAvailable({
    String? imdbId,
    int? tmdbId,
    bool isTv = false,
    int season = 1,
    int episode = 1,
  }) async {
    // Finding 252: clean expired/oversized cache on every check.
    _pruneHdHindiCache(DateTime.now().millisecondsSinceEpoch);
    final imdb = (imdbId != null && imdbId.isNotEmpty)
        ? imdbId
        : (tmdbId == 1399 && isTv ? 'tt0944947' : null);
    if (imdb == null) return false;
    final baseKey = _hdHindiCacheKey(imdb, isTv, season, episode);
    final s = season.toString().padLeft(2, '0');
    final e = episode.toString().padLeft(2, '0');
    // Availability is checked on the exact URL the server would open,
    // taken from servers.json when present.
    final url = ServerConfigService.current
            .byId('play4u')
            ?.buildUrl(
              tmdbId: tmdbId ?? 0,
              imdbId: imdb,
              isTv: isTv,
              season: season,
              episode: episode,
            ) ??
        (isTv
            ? 'https://play4u.org/series/$imdb/s-$s/ep-$e'
            : 'https://play4u.org/$imdb');
    final key = '$baseKey|$url|v${ServerConfigService.current.version}';
    final cached = _hdHindiAvailabilityCache[key];
    if (cached != null) return cached.value; // pruned above if expired
    final inFlight = _hdHindiInFlight[key];
    if (inFlight != null) return inFlight;
    final future = () async {
    try {
      final res = await http.get(
        Uri.parse(url),
        headers: const {
          'User-Agent':
              'Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 Chrome/124 Mobile Safari/537.36',
        },
      ).timeout(const Duration(seconds: 3));
      if (res.statusCode == 404) {
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        _hdHindiAvailabilityCache[key] = (value: false, atMs: nowMs);
        _pruneHdHindiCache(nowMs);
        return false;
      }
      if (res.statusCode != 200) return false;
      final body = res.body.toLowerCase();
      // Finding 151: soft-404 guard — page must name the IMDb id
      // or carry a player marker, and not say not-found.
      final available = !body.contains('video not found') &&
          !body.contains('content not found') &&
          (body.contains(imdb.toLowerCase()) ||
              body.contains('<video') ||
              body.contains('iframe') ||
              body.contains('player'));
      // Only a confirmed-available page is cached. A 200 page
      // without player markers can be a partial/slow answer;
      // caching that false for 30 minutes made Hindi vanish
      // for one episode and appear for the next (2026-12-31).
      // Definite 404 above stays cached.
      if (available) {
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        _hdHindiAvailabilityCache[key] = (value: true, atMs: nowMs);
        _pruneHdHindiCache(nowMs);
      }
      return available;
    } catch (_) {
      return false;
    } finally {
      _hdHindiInFlight.remove(key);
    }
    }();
    _hdHindiInFlight[key] = future;
    return future;
  }

  /// Generate servers for a Movie or TV Episode.
  ///
  /// Phase 1 GitHub backend (2026-12-28, Abdul approved): order,
  /// labels, enabled/dead/slow status and embed URL templates come
  /// from servers.json via [ServerConfigService] (built-in defaults
  /// identical to the shipped file when offline/not yet fetched).
  ///
  /// English pool: VidLink, BingeAPI, StreamFlix, XXIKU, VidSrc.sh
  /// (visible best 5), then the hidden fallback pool, HD Hindi
  /// last. Hindi pool: HD Hindi (Play4u) first when confirmed,
  /// HDHub4u, Nxsha, ScreenScape, Viduki2 (visible best 5), then
  /// MovieBox, VidLink and the rest of the pool. Only the best 5
  /// show in the app; the pool is for auto-fallback. Embeds whose
  /// template needs an IMDb id (Play4u, ScreenScape) are skipped
  /// when no IMDb id is known (buildUrl returns null).
  ///
  /// Availability gates are unchanged: Play4u only when
  /// [hdHindiAvailable] confirmed it, HDHub4u only when a watch URL
  /// resolved, MovieBox/NetMirror only when a stream resolved, and
  /// the dummy-notice guard still rejects the ~23s legacy notice.
  static List<StreamServer> generateServers(
    int id, {
    bool ignoreSoftFailureMemory = false,
    bool isTv = false,
    int season = 1,
    int episode = 1,
    String? imdbId,
    bool isHindiAudio = false,
    String? netMirrorStreamUrl,
    String? movieBoxStreamUrl,
    String? hdHubWatchUrl,
    String? originalLanguage,
    bool hdHindiAvailable = false,
  }) {
    final config = ServerConfigService.current;
    final imdb = (imdbId != null && imdbId.isNotEmpty)
        ? imdbId
        : (id == 1399 && isTv ? 'tt0944947' : null);
    final List<StreamServer> list = [];

    void addServer(String configId, String label, String quality, String url) {
      list.add(
        StreamServer(
          id: list.length + 1,
          name: 'Server ${list.length + 1} ($label)',
          quality: quality,
          url: url,
          configId: configId,
          // B8: inconclusive/slow health is visible text in the
          // server sheet, not hidden behind a quality claim.
          status: config.byId(configId)?.healthStatusText ?? 'active',
        ),
      );
    }

    // Phase 4: phone-local score reorders inside each tier
    // (visible 5 / backups / pool); tier lock still applies.
    // Details and player both build from this one list, so the
    // tapped Server number stays the player Server number.
    for (final entry in config.ordered(
      hindi: isHindiAudio,
      adjustments: ServerScoreService.adjustments(hindi: isHindiAudio),
    )) {
      // Abdul plan (2027-01-01): saare backend servers pool mein
      // hain. Selected language ki category pehle (ordered()),
      // dusri category baad mein search/backup. Language ki
      // hifazat provider gates se hai: Play4u/HDHub/NetMirror
      // sirf Hindi mode mein, aur player Hindi track auto-select
      // karta hai. Is se movie jahan mile foran chalti hai,
      // lambi sequential loading chain nahi banti.
      // Failure memory yahan bhi (2026-12-30): jo server is title
      // par band/fail ho chuka hai wo details list mein dobara
      // Server 1 ban kar na aye. Pehle ye filter sirf player
      // resolver mein tha, details par band walay show hote thay.
      final failedScope =
          '${isHindiAudio ? 'hi' : 'en'}|v${config.version}';
      if (ServerFailureMemory.isFailed(
            mediaType: isTv ? 'tv' : 'movie',
            tmdbId: id,
            season: season,
            episode: episode,
            configId: entry.id,
            scope: failedScope,
          ) &&
          !(ignoreSoftFailureMemory &&
              ServerFailureMemory.isFailedSoft(
                mediaType: isTv ? 'tv' : 'movie',
                tmdbId: id,
                season: season,
                episode: episode,
                configId: entry.id,
                scope: failedScope,
              ))) {
        continue;
      }
      switch (entry.id) {
        case 'moviebox':
          // Direct MP4 (Hindi dub when resolved in Hindi mode). The
          // dummy-notice guard rejects the ~23s legacy notice and
          // auto-falls-back, so this can never trap the user.
          if (movieBoxStreamUrl != null && movieBoxStreamUrl.isNotEmpty) {
            addServer(
              entry.id,
              entry.labelFor(hindi: isHindiAudio),
              entry.quality,
              movieBoxStreamUrl,
            );
          }
        case 'netmirror':
          // Multi-audio HLS, only when user chose Hindi mode.
          if (isHindiAudio &&
              netMirrorStreamUrl != null &&
              netMirrorStreamUrl.isNotEmpty) {
            addServer(entry.id, entry.label, entry.quality, netMirrorStreamUrl);
          }
        case 'hdhub4u':
          // Watch Online only when a real player URL resolved.
          if (isHindiAudio &&
              hdHubWatchUrl != null &&
              hdHubWatchUrl.isNotEmpty) {
            addServer(entry.id, entry.label, entry.quality, hdHubWatchUrl);
          }
        case 'play4u':
          // Only when availability confirmed the title is there.
          if (isHindiAudio && hdHindiAvailable) {
            final url = entry.buildUrl(
              tmdbId: id,
              imdbId: imdb,
              isTv: isTv,
              season: season,
              episode: episode,
            );
            if (url != null) {
              addServer(entry.id, entry.label, entry.quality, url);
            }
          }
        case 'vidsrc-buzz':
          // One-title exception: TMDB 233732 Urdu drama has no other
          // source (verified live); only embed listing Urdu servers.
          if (isTv && originalLanguage == 'ur' && id == 233732) {
            final url = entry.buildUrl(
              tmdbId: id,
              imdbId: imdb,
              isTv: isTv,
              season: season,
              episode: episode,
            );
            if (url != null) {
              addServer(entry.id, entry.label, entry.quality, url);
            }
          }
        default:
          // Embed servers (vidlink, vidfast, and any future backup
          // added by config alone): template filled from servers.json.
          if (entry.isEmbed) {
            final url = entry.buildUrl(
              tmdbId: id,
              imdbId: imdb,
              isTv: isTv,
              season: season,
              episode: episode,
            );
            if (url != null) {
              addServer(
                entry.id,
                entry.labelFor(hindi: isHindiAudio),
                entry.quality,
                url,
              );
            }
          }
      }
    }

    // Empty list (only unresolved providers visible, or embed
    // templates invalid): fall back to the proven VidLink embed
    // ONLY when the config still shows VidLink (finding 112).
    // A disabled/dead VidLink is a kill-switch — resurrecting it
    // here made the health bot / manual disable useless and
    // auto-played the very server that was turned off. With no
    // visible fallback the list stays empty and the player
    // shows its unavailable view instead.
    if (list.isEmpty && !ignoreSoftFailureMemory) {
      // Soft timeout bans emptied the pool: retry allowing
      // those servers back (definite bans stay hidden), so
      // details still shows Hindi buttons and the player
      // still has a pool instead of Stream Unavailable.
      return generateServers(
        id,
        ignoreSoftFailureMemory: true,
        isTv: isTv,
        season: season,
        episode: episode,
        imdbId: imdbId,
        isHindiAudio: isHindiAudio,
        netMirrorStreamUrl: netMirrorStreamUrl,
        movieBoxStreamUrl: movieBoxStreamUrl,
        hdHubWatchUrl: hdHubWatchUrl,
        originalLanguage: originalLanguage,
        hdHindiAvailable: hdHindiAvailable,
      );
    }
    // Hindi pool empty must never fall back to the English
    // VidLink embed under a Hindi header (FROM S1E1 showed
    // Mirror 1 / unavailable after that embed was rejected).
    if (list.isEmpty && !isHindiAudio && config.isVisible('vidlink')) {
      addServer(
        'vidlink',
        'VidLink HD',
        'Auto',
        isTv
            ? 'https://vidlink.pro/tv/$id/$season/$episode?primaryColor=e50914'
            : 'https://vidlink.pro/movie/$id?primaryColor=e50914',
      );
    }

    return list;
  }

  static List<Movie> _getSampleMovies() {
    return [
      Movie(
        id: 550,
        title: 'Fight Club',
        overview: 'An insomniac office worker looking for a way to change his life crosses paths with a devil-may-care soap maker.',
        posterUrl: 'https://image.tmdb.org/t/p/w342/pB8BM7pdSp6B6Ih7QZ4DrQ3PmJK.jpg',
        backdropUrl: 'https://image.tmdb.org/t/p/w780/hZkgoQYus5vegHoetLkCJzb17zJ.jpg',
        rating: 8.4,
        year: '1999',
        originalLanguage: 'en',
        servers: generateServers(550, isTv: false, imdbId: 'tt0137523'),
      ),
      Movie(
        id: 1399,
        title: 'Game of Thrones',
        overview: 'Seven noble families fight for control of the mythical land of Westeros. Friction leads to full-scale war.',
        posterUrl: 'https://image.tmdb.org/t/p/w342/1XS1oqL89opfnbLl8WnZY1O1uJx.jpg',
        backdropUrl: 'https://image.tmdb.org/t/p/w780/2OMB0ynKlyIenMJWI2Dy9IWT4c.jpg',
        rating: 8.5,
        year: '2011',
        mediaType: 'tv',
        originalLanguage: 'en',
        servers: generateServers(1399, isTv: true, season: 1, episode: 1),
      ),
      Movie(
        id: 64880,
        title: 'Tum Bin',
        overview: 'Shekhar accidentally kills his associate Amar, and ridden with guilt, decides to take care of his family and company.',
        posterUrl: 'https://image.tmdb.org/t/p/w342/7T8EZ7M6cFYwAnzRxuiT023PgId.jpg',
        backdropUrl: 'https://image.tmdb.org/t/p/w780/afeyaWN9U6TQrVrPF4wrkQsDvYC.jpg',
        rating: 7.5,
        year: '2001',
        originalLanguage: 'hi',
        servers: generateServers(64880, isTv: false),
      ),
    ];
  }
}
