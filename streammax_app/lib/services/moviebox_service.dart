import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

class MovieBoxStreamMatch {
  final String streamUrl;
  final String qualityLabel;
  final String? sizeLabel;
  final bool isHindiDubConfirmed;

  const MovieBoxStreamMatch({
    required this.streamUrl,
    required this.qualityLabel,
    this.sizeLabel,
    this.isHindiDubConfirmed = false,
  });
}

class MovieBoxService {
  static final Map<String, String> _streamCache = {};
  static String? _cachedToken;
  static DateTime? _tokenFetchedAt;
  static Future<void>? _tokenInFlight;
  static void _invalidateToken() {
    _cachedToken = null;
    _tokenFetchedAt = null;
  }

  static const Map<String, String> _baseHeaders = {
    'Origin': 'https://movie-box.co',
    'Referer': 'https://movie-box.co/',
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
    'Accept': 'application/json, text/plain, */*',
  };

  // Known MovieBox mapping for top global series & movies
  static final Map<int, Map<String, String>> _knownHindiDubs = {
    // Money Heist (La Casa de Papel) - TMDB 71446 (All 5 Seasons Hindi)
    71446: {
      'type': 'tv',
      'subjectId': '7147213651240699592',
      'detailPath': 'money-heist-hindi-0A6xcmujYv8',
    },
    // Avengers: Endgame - TMDB 299534 (Hindi dub, verified live: play MP4 480/1080)
    // MovieBox lists it as "Avengers Endgame: Encore" (2026 re-release of the
    // 2019 film); the original 2019 entry is not in MovieBox's search index.
    // NOTE: TMDB 24428 (The Avengers, 2012) was REMOVED from this map on
    // 2026-12-08: both ids previously pointed at subjectId 5608459269503862552
    // ("AVENGERS", a Nigerian Yoruba film with no dubs at all) and no Hindi
    // subject for the 2012 film exists on MovieBox — see README.
    299534: {
      'type': 'movie',
      'subjectId': '2001358232157047888',
      'detailPath': 'avengers-endgame-encore-hindi-cSWV900fQn2',
    },
    // Breaking Bad - TMDB 1396 (All 5 Seasons)
    1396: {
      'type': 'tv',
      'subjectId': '6207982430134357800',
      'detailPath': 'breaking-bad-ej6Bp0MCAo7',
    },
    // Stranger Things - TMDB 66732 (All Seasons)
    66732: {
      'type': 'tv',
      'subjectId': '4956801153355891744',
      'detailPath': 'stranger-things-wsymkZvcaU5',
    },
    // The Boys - TMDB 76479 (All Seasons)
    76479: {
      'type': 'tv',
      'subjectId': '5139196938264400928',
      'detailPath': 'the-boys-c8bx84KzD76',
    },
    // Pirates of the Caribbean: The Curse of the Black Pearl - TMDB 22 (Hindi dub)
    22: {
      'type': 'movie',
      'subjectId': '88077511741112392',
      'detailPath': 'pirates-of-the-caribbean-hindi-WBS0aZxov6',
    },
    // Pirates of the Caribbean: Dead Man's Chest - TMDB 58 (Hindi dub, verified live)
    58: {
      'type': 'movie',
      'subjectId': '397208987072087184',
      'detailPath': 'pirates-of-the-caribbean-dead-mans-chest-hindi-y7pvPXIdlt',
    },
    // Pirates of the Caribbean: At World's End - TMDB 285 (Hindi dub, verified live)
    285: {
      'type': 'movie',
      'subjectId': '7612860482231631704',
      'detailPath': 'pirates-of-the-caribbean-at-worlds-end-SDaLwWRYm49',
    },
    // Pirates of the Caribbean: On Stranger Tides - TMDB 1865 (Hindi dub, verified live)
    1865: {
      'type': 'movie',
      'subjectId': '3988161186830450952',
      'detailPath': 'pirates-of-the-caribbean-on-stranger-tides-UosqkbSOBK4',
    },
    // Pirates of the Caribbean: Dead Men Tell No Tales - TMDB 166426 (Hindi dub, verified live)
    166426: {
      'type': 'movie',
      'subjectId': '6623011621453661232',
      'detailPath': 'pirates-of-the-caribbean-dead-men-tell-no-tales-hindi-WliHXEJsfT7',
    },
    // My Demon - TMDB 218539 (Hindi dub, verified live: S1E1/E2/E8 MP4 360/720/1080)
    218539: {
      'type': 'tv',
      'subjectId': '8598850449111924848',
      'detailPath': 'my-demon-hindi-SfaaEeePcfa',
    },
    // Queen of Tears - TMDB 215720 (Hindi dub, verified live: S1E1/E2/E8 MP4 360/720/1080)
    215720: {
      'type': 'tv',
      'subjectId': '448518584629952800',
      'detailPath': 'queen-of-tears-hindi-o4wiCcDd8x',
    },
    // Crash Landing on You - TMDB 94796 (Hindi dub, verified live: S1E1/E2/E8 MP4 360/480/1080)
    94796: {
      'type': 'tv',
      'subjectId': '13309505576601376',
      'detailPath': 'crash-landing-on-you-hindi-ad4mbjnXY',
    },
    // Alchemy of Souls - TMDB 135157 (Hindi dub S1, verified live: S1E1/E2/E8 MP4 480 only)
    135157: {
      'type': 'tv',
      'subjectId': '706553840136512104',
      'detailPath': 'alchemy-of-souls-hindi-YmaCQzu1cQ',
    },
    // Guardian: The Lonely and Great God (Goblin) - TMDB 67915 (Hindi dub, verified live: S1E1/E2/E8 MP4 720 only)
    67915: {
      'type': 'tv',
      'subjectId': '8546195331179054264',
      'detailPath': 'guardian-the-lonely-and-great-god-hindi-QAtl8mfFjba',
    },
    // Vincenzo - TMDB 117376 (Hindi dub, verified live: S1E1/E2/E8 MP4 360/480/1080)
    117376: {
      'type': 'tv',
      'subjectId': '1152403551952454480',
      'detailPath': 'vincenzo-ORQ7jMg18n1',
    },
  };

  // Known MovieBox mapping for titles whose displayed (TMDB en-US) title
  // differs from the name MovieBox indexes them under, so a title search
  // finds nothing even though MovieBox has the title live.
  static final Map<int, Map<String, String>> _knownTitles = {
    // Jo Bachay Hain Sang Samait Lo - TMDB 233732. TMDB search (en-US)
    // returns the US alternative title "All the Love Our Hearts Carry",
    // which MovieBox has no match for; it is indexed under its original
    // Urdu name (subjectId/detailPath verified live, S1E1/E2/E7 all MP4).
    233732: {
      'type': 'tv',
      'subjectId': '8404920515034499792',
      'detailPath': 'jo-bachay-hain-sang-samait-lo-48BzEZKCS0a',
    },
  };

  static Future<void> warmUp() async {
    try {
      await _getAuthHeaders();
    } catch (_) {}
  }

  /// True when a stream's real duration is implausibly short for the
  /// title it claims to be — the MovieBox legacy/unofficial-client
  /// dummy is a ~23 second "version discontinued" notice served in
  /// place of a feature film or episode (proven on Minnal Murali,
  /// 2026-12-28). Conservative by design so real short content is
  /// never rejected:
  /// - expected runtime unknown or under 20 minutes: never dummy;
  /// - otherwise dummy only when the stream is under 5 minutes AND
  ///   under 15% of the expected runtime.
  static bool isDummyDuration({
    required double durationSeconds,
    required int? expectedRuntimeMinutes,
  }) {
    if (durationSeconds <= 0) return false;
    if (expectedRuntimeMinutes == null || expectedRuntimeMinutes < 20) {
      return false;
    }
    final expectedSeconds = expectedRuntimeMinutes * 60.0;
    return durationSeconds < 300 && durationSeconds < expectedSeconds * 0.15;
  }

  /// Drops a cached stream URL (e.g. a dummy notice the player
  /// rejected) so a retry re-resolves instead of replaying it.
  static void evictCachedStreamUrl(String streamUrl) {
    _streamCache.removeWhere((_, url) => url == streamUrl);
  }

  static double? _streamDurationSeconds(Map<String, dynamic> stream) {
    for (final key in const [
      'durationSeconds',
      'duration_seconds',
      'duration',
      'length',
    ]) {
      final raw = stream[key];
      final value = raw is num ? raw.toDouble() : double.tryParse('${raw ?? ''}');
      if (value == null || value <= 0) continue;
      // Values far beyond any film runtime are milliseconds.
      return value > 20000 ? value / 1000 : value;
    }
    return null;
  }

  static bool _isDummyStream(
    Map<String, dynamic> stream,
    int? expectedRuntimeMinutes,
  ) {
    final duration = _streamDurationSeconds(stream);
    if (duration != null &&
        isDummyDuration(
          durationSeconds: duration,
          expectedRuntimeMinutes: expectedRuntimeMinutes,
        )) {
      return true;
    }
    // No duration field: a feature-length title (>= 60 min expected)
    // cannot be a file under 12 MB at any offered resolution; the
    // ~23s notice is only a few MB. Episodes/short titles are exempt.
    if (expectedRuntimeMinutes != null && expectedRuntimeMinutes >= 60) {
      final bytes = int.tryParse((stream['size'] ?? '').toString());
      if (bytes != null && bytes > 0 && bytes < 12 * 1024 * 1024) {
        return true;
      }
    }
    return false;
  }

  static Future<Map<String, String>> _getAuthHeaders() async {
    final now = DateTime.now();
    if (_cachedToken == null ||
        _tokenFetchedAt == null ||
        now.difference(_tokenFetchedAt!).inMinutes >= 20) {
      // Finding 149: single in-flight token fetch.
      _tokenInFlight ??= () async {
      try {
        final tokenRes = await http
            .get(
              Uri.parse(
                'https://h5-api.aoneroom.com/wefeed-h5api-bff/subject/everyone-search',
              ),
              headers: _baseHeaders,
            )
            .timeout(const Duration(seconds: 6));
        if (tokenRes.statusCode != 200) return;
        final xUser = tokenRes.headers['x-user'];
        if (xUser != null && xUser.isNotEmpty) {
          final parsed = json.decode(xUser) as Map<String, dynamic>;
          final tok = parsed['token']?.toString();
          if (tok != null && tok.isNotEmpty) {
            _cachedToken = tok;
            _tokenFetchedAt = now;
          }
        }
      } catch (e) {
        debugPrint('[MovieBox] Token fetch notice: $e');
      } finally {
        _tokenInFlight = null;
      }
      }();
      await _tokenInFlight;
    }

    return {
      ..._baseHeaders,
      if (_cachedToken != null) 'Authorization': 'Bearer $_cachedToken',
      'Content-Type': 'application/json',
      'X-Client-Info': json.encode({'timezone': 'Asia/Karachi'}),
      'X-No-High-Risk-Restrict': '0',
      'X-Request-Lang': 'en',
    };
  }

  static String _normalizeTitle(String raw) => raw
      .toLowerCase()
      .replaceAll(RegExp(r'[^\w\s]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static const List<String> _noiseClipKeywords = [
    'lyric video',
    'video song',
    'full song',
    'official trailer',
    'official teaser',
    'teaser',
    'trailer',
    'jukebox',
    'bgm',
    'promo',
  ];

  /// Ranks MovieBox search items against [title], optional [year], and [isTv].
  /// Excludes unrelated titles, lyric videos, and trailers.
  static List<Map<String, dynamic>> rankSearchItems(
    List<dynamic> rawItems, {
    required String title,
    String? year,
    bool isTv = false,
    bool preferHindi = false,
  }) {
    final queryClean = _normalizeTitle(title);
    if (queryClean.isEmpty) return [];
    final queryWords =
        queryClean.split(' ').where((w) => w.isNotEmpty).toList();
    final targetYear = year != null && year.length >= 4
        ? int.tryParse(year.substring(0, 4))
        : null;

    final scored = <(Map<String, dynamic> item, int score)>[];
    for (final raw in rawItems) {
      if (raw is! Map) continue;
      final item = Map<String, dynamic>.from(raw);
      final candTitle = (item['title'] ?? '').toString();
      final candLower = candTitle.toLowerCase();
      if (_noiseClipKeywords.any((kw) => candLower.contains(kw)) &&
          !queryClean.contains('song') &&
          !queryClean.contains('trailer')) {
        continue;
      }

      // Strip trailing [Hindi], [Tamil], etc. for fair base-title scoring
      final candNoTag = _normalizeTitle(
        candTitle.replaceAll(RegExp(r'\[[^\]]*\]'), ' '),
      );
      final candClean = _normalizeTitle(candTitle);
      if (candClean.isEmpty) continue;

      // Identity gates first: a Hindi bonus must never override a wrong
      // title/year/type. Match on the tag-stripped title so a [Hindi]
      // tag cannot count as a title word.
      final candWords =
          candNoTag.split(' ').where((w) => w.isNotEmpty).toSet();
      var matches = 0;
      for (final qw in queryWords) {
        // Whole-token match only: "it" must not match inside "little"
        // and "up" must not match inside "superman". A prefix match is
        // allowed only for long words (e.g. plurals/possessives).
        final hit = candWords.contains(qw) ||
            (qw.length >= 5 &&
                candWords.any((cw) =>
                    cw.length >= 5 &&
                    (cw.startsWith(qw) || qw.startsWith(cw))));
        if (hit) matches++;
      }
      final minNeeded = queryWords.length <= 2
          ? queryWords.length
          : (queryWords.length * 0.65).ceil();
      if (matches < minNeeded) continue;
      // Short titles need an exact or phrase-prefix identity, not just
      // the same word buried in a longer unrelated title.
      if (queryWords.length <= 2 &&
          candNoTag != queryClean &&
          !candNoTag.startsWith('$queryClean ')) {
        continue;
      }

      var score = matches * 20;
      if (candClean == queryClean || candNoTag == queryClean) {
        score += 80;
      } else if (candClean.startsWith(queryClean) ||
          candNoTag.startsWith(queryClean)) {
        score += 50;
      }

      final hindiTagged =
          candLower.contains('hindi') || candLower.contains('[hi]');
      if (preferHindi && hindiTagged) {
        score += 45;
      }
      // Language lock: English manga ho to Hindi-tagged dub
      // candidate khud nahi uthaya jayega.
      if (!preferHindi && hindiTagged && !queryClean.contains('hindi')) {
        continue;
      }

      final releaseStr = (item['releaseDate'] ?? '').toString();
      final candYear = releaseStr.length >= 4
          ? int.tryParse(releaseStr.substring(0, 4))
          : null;
      if (targetYear != null && candYear != null) {
        if (candYear == targetYear) {
          score += 50;
        } else if ((candYear - targetYear).abs() <= 1) {
          score += 20;
        } else {
          // Same-name remake/sequel from another year: reject, a
          // language bonus must not resurrect it.
          continue;
        }
      }

      final st = item['subjectType'];
      if (st == 1 || st == 2) {
        final candIsTv = st == 2;
        if (candIsTv != isTv) continue;
        score += 15;
      }
      scored.add((item, score));
    }

    scored.sort((a, b) => b.$2.compareTo(a.$2));
    return scored.map((e) => e.$1).toList();
  }

  /// Picks the best playable `.mp4` stream matching [preferredQuality].
  static Map<String, dynamic>? pickBestMp4Stream(
    List<dynamic> streams, {
    String preferredQuality = '720p',
    int? expectedRuntimeMinutes,
  }) {
    final valid = streams.whereType<Map>().map((s) => Map<String, dynamic>.from(s)).where((s) {
      final url = (s['url'] ?? '').toString().toLowerCase();
      final locked = s['vipLocked'] == true;
      if (!url.startsWith('http') ||
          locked ||
          !(url.contains('.mp4') ||
              (s['format'] ?? '').toString().toUpperCase() == 'MP4')) {
        return false;
      }
      // Reject the ~23s legacy-notice dummy at selection time when
      // the stream object itself carries duration/size evidence.
      return !_isDummyStream(s, expectedRuntimeMinutes);
    }).toList();

    if (valid.isEmpty) return null;

    final order = switch (preferredQuality) {
      '1080p' || 'Auto' => ['1080', '720', '480', '360'],
      '480p' => ['480', '720', '360', '1080'],
      _ => ['720', '1080', '480', '360'],
    };

    for (final q in order) {
      for (final s in valid) {
        final resVal = (s['resolutions'] ?? s['resolution'] ?? '').toString();
        if (resVal == q) return s;
      }
    }
    return valid.first;
  }

  static String? _formatStreamSize(dynamic sizeRaw, String resLabel) {
    final bytes = int.tryParse(sizeRaw?.toString() ?? '');
    if (bytes == null || bytes <= 0) {
      return resLabel.isNotEmpty ? '${resLabel}p MP4' : null;
    }
    final sizeText = bytes >= 1024 * 1024 * 1024
        ? '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB'
        : '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';
    return resLabel.isNotEmpty ? '${resLabel}p • $sizeText' : sizeText;
  }

  static Future<MovieBoxStreamMatch?> _fetchPlayForSubject({
    required String subjectId,
    required String detailPath,
    required Map<String, String> authHeaders,
    bool isTv = false,
    int season = 1,
    int episode = 1,
    String preferredQuality = '720p',
    bool isHindiDubConfirmed = false,
    int? expectedRuntimeMinutes,
    bool retriedAuth = false,
  }) async {
    final uri = isTv
        ? Uri.parse(
            'https://h5-api.aoneroom.com/wefeed-h5api-bff/subject/play'
            '?subjectId=$subjectId'
            '&se=$season'
            '&ep=$episode'
            '&detailPath=$detailPath'
            '&streamSignType=1',
          )
        : Uri.parse(
            'https://h5-api.aoneroom.com/wefeed-h5api-bff/subject/play'
            '?subjectId=$subjectId'
            '&detailPath=$detailPath'
            '&streamSignType=1',
          );

    final referer = isTv
        ? 'https://movie-box.co/movies/$detailPath?id=$subjectId&type=/movie/detail&detailSe=$season&detailEp=$episode&lang=hi'
        : 'https://movie-box.co/movies/$detailPath?id=$subjectId&type=/movie/detail';

    final res = await http
        .get(
          uri,
          headers: {
            ...authHeaders,
            'Referer': referer,
          },
        )
        .timeout(const Duration(seconds: 8));

    if ((res.statusCode == 401 || res.statusCode == 403) && !retriedAuth) {
      _invalidateToken();
      return _fetchPlayForSubject(
        subjectId: subjectId,
        detailPath: detailPath,
        authHeaders: await _getAuthHeaders(),
        isTv: isTv,
        season: season,
        episode: episode,
        preferredQuality: preferredQuality,
        isHindiDubConfirmed: isHindiDubConfirmed,
        expectedRuntimeMinutes: expectedRuntimeMinutes,
        retriedAuth: true,
      );
    }
    if (res.statusCode != 200) return null;
    final data = json.decode(res.body);
    final rawStreams = data['data']?['streams'];
    if (rawStreams is! List || rawStreams.isEmpty) return null;

    final selected = pickBestMp4Stream(
      rawStreams,
      preferredQuality: preferredQuality,
      expectedRuntimeMinutes: expectedRuntimeMinutes,
    );
    if (selected == null || selected['url'] == null) return null;

    final streamUrl = selected['url'].toString();
    final resNum =
        (selected['resolutions'] ?? selected['resolution'] ?? '').toString();
    return MovieBoxStreamMatch(
      streamUrl: '$streamUrl#referer=https://videodownloader.site/',
      qualityLabel: resNum.isNotEmpty ? '${resNum}p' : 'HD MP4',
      sizeLabel: _formatStreamSize(selected['size'], resNum),
      isHindiDubConfirmed: isHindiDubConfirmed,
    );
  }

  static Future<List<dynamic>> _searchKeyword(
    String keyword,
    Map<String, String> authHeaders, {
    bool retriedAuth = false,
  }) async {
    try {
      final res = await http
          .post(
            Uri.parse(
              'https://h5-api.aoneroom.com/wefeed-h5api-bff/subject/search',
            ),
            headers: authHeaders,
            body: utf8.encode(json.encode({
              'keyword': keyword,
              'page': 1,
              'perPage': 10,
              'subjectType': 0,
            })),
          )
          .timeout(const Duration(seconds: 8));
      if ((res.statusCode == 401 || res.statusCode == 403) && !retriedAuth) {
        _invalidateToken();
        return _searchKeyword(keyword, await _getAuthHeaders(),
            retriedAuth: true);
      }
      if (res.statusCode != 200) return const [];
      final parsed = json.decode(res.body);
      return (parsed['data']?['items'] as List?) ?? const [];
    } catch (_) {
      return const [];
    }
  }

  /// Dynamically searches MovieBox by [title] (+ optional [year] & [tmdbId])
  /// and resolves a direct downloadable `.mp4` URL with `Referer` suffix.
  static Future<MovieBoxStreamMatch?> resolveDownloadStream({
    required String title,
    String? year,
    int? tmdbId,
    bool isTv = false,
    int season = 1,
    int episode = 1,
    bool preferHindi = false,
    bool requireConfirmedHindi = false,
    String preferredQuality = '720p',
    int? expectedRuntimeMinutes,
  }) async {
    try {
      final authHeaders = await _getAuthHeaders();

      // Fast path for pre-mapped popular multi-audio dubs
      if (preferHindi &&
          tmdbId != null &&
          _knownHindiDubs[tmdbId]?['type'] == (isTv ? 'tv' : 'movie')) {
        final info = _knownHindiDubs[tmdbId]!;
        final knownMatch = await _fetchPlayForSubject(
          subjectId: info['subjectId']!,
          detailPath: info['detailPath']!,
          authHeaders: authHeaders,
          isTv: isTv,
          season: season,
          episode: episode,
          preferredQuality: preferredQuality,
          isHindiDubConfirmed: true,
          expectedRuntimeMinutes: expectedRuntimeMinutes,
        );
        if (knownMatch != null) return knownMatch;
      }

      // Fast path for pre-mapped titles indexed under a different name
      if (tmdbId != null &&
          _knownTitles[tmdbId]?['type'] == (isTv ? 'tv' : 'movie') &&
          (preferHindi ||
              !(_knownTitles[tmdbId]!['detailPath'] ?? '')
                  .toLowerCase()
                  .contains('hindi'))) {
        final info = _knownTitles[tmdbId]!;
        final knownMatch = await _fetchPlayForSubject(
          subjectId: info['subjectId']!,
          detailPath: info['detailPath']!,
          authHeaders: authHeaders,
          isTv: isTv,
          season: season,
          episode: episode,
          preferredQuality: preferredQuality,
          isHindiDubConfirmed: false,
          expectedRuntimeMinutes: expectedRuntimeMinutes,
        );
        if (knownMatch != null) return knownMatch;
      }

      final cleanQuery = title.split('(').first.split(':').first.trim();
      if (cleanQuery.isEmpty) return null;

      // When Hindi is preferred (e.g. South Indian Tamil/Telugu movies), search both
      // "<title>" and "<title> Hindi" in parallel so dedicated "[Hindi]" entries also appear.
      final searchFutures = <Future<List<dynamic>>>[
        _searchKeyword(cleanQuery, authHeaders),
        if (preferHindi && !cleanQuery.toLowerCase().contains('hindi'))
          _searchKeyword('$cleanQuery Hindi', authHeaders),
      ];
      final batches = await Future.wait(searchFutures);

      final seenIds = <String>{};
      final combinedItems = <dynamic>[];
      for (final batch in batches) {
        for (final item in batch) {
          if (item is Map) {
            final sid = (item['subjectId'] ?? '').toString();
            if (sid.isNotEmpty && seenIds.add(sid)) {
              combinedItems.add(item);
            }
          }
        }
      }

      final ranked = rankSearchItems(
        combinedItems,
        title: title,
        year: year,
        isTv: isTv,
        preferHindi: preferHindi,
      );

      for (final item in ranked.take(3)) {
        var subjectId = item['subjectId']?.toString();
        var detailPath = item['detailPath']?.toString();
        if (subjectId == null || detailPath == null) continue;

        final itemTitleLower = (item['title'] ?? '').toString().toLowerCase();
        var hindiConfirmed = itemTitleLower.contains('hindi');

        if (preferHindi) {
          try {
            final detRes = await http
                .get(
                  Uri.parse(
                    'https://h5-api.aoneroom.com/wefeed-h5api-bff/detail?detailPath=$detailPath',
                  ),
                  headers: authHeaders,
                )
                .timeout(const Duration(seconds: 5));
            if (detRes.statusCode == 401 || detRes.statusCode == 403) {
              _invalidateToken();
            }
            if (detRes.statusCode == 200) {
              final detData = json.decode(detRes.body);
              final dubs = detData['data']?['subject']?['dubs'] as List? ?? [];
              for (final d in dubs) {
                final lanCode =
                    (d['lanCode'] ?? '').toString().toLowerCase().trim();
                final lanName =
                    (d['lanName'] ?? '').toString().toLowerCase();
                if (lanCode == 'hi' ||
                    lanCode == 'ur' ||
                    lanName.contains('hindi') ||
                    lanName.contains('urdu')) {
                  subjectId = d['subjectId']?.toString() ?? subjectId;
                  detailPath = d['detailPath']?.toString() ?? detailPath;
                  hindiConfirmed = true;
                  break;
                }
              }
            }
          } catch (_) {}
        }

        if (requireConfirmedHindi && !hindiConfirmed) {
          continue;
        }

        final match = await _fetchPlayForSubject(
          subjectId: subjectId!,
          detailPath: detailPath!,
          authHeaders: authHeaders,
          isTv: isTv,
          season: season,
          episode: episode,
          preferredQuality: preferredQuality,
          isHindiDubConfirmed: hindiConfirmed,
          expectedRuntimeMinutes: expectedRuntimeMinutes,
        );
        if (match != null) return match;
      }
    } catch (e) {
      debugPrint('[MovieBox] Dynamic resolve error ($title): $e');
    }
    return null;
  }

  /// Resolve MovieBox direct Hindi stream (.mp4) with clean 720p/1080p audio
  static Future<String?> getHindiStream({
    required int tmdbId,
    bool isTv = false,
    int season = 1,
    int episode = 1,
    String? title,
    String? year,
    int? expectedRuntimeMinutes,
  }) async {
    final cacheKey = '${tmdbId}_${isTv}_${season}_${episode}_${title ?? ''}';
    if (_streamCache.containsKey(cacheKey)) {
      return _streamCache[cacheKey];
    }

    final info = _knownHindiDubs[tmdbId];
    if (info != null && info['type'] == (isTv ? 'tv' : 'movie')) {
      try {
        final authHeaders = await _getAuthHeaders();
        final knownMatch = await _fetchPlayForSubject(
          subjectId: info['subjectId']!,
          detailPath: info['detailPath']!,
          authHeaders: authHeaders,
          isTv: isTv,
          season: season,
          episode: episode,
          isHindiDubConfirmed: true,
          expectedRuntimeMinutes: expectedRuntimeMinutes,
        );
        if (knownMatch != null) {
          _streamCache[cacheKey] = knownMatch.streamUrl;
          return knownMatch.streamUrl;
        }
      } catch (e) {
        debugPrint('[MovieBox] Known stream error: $e');
      }
    }

    if (title != null && title.trim().isNotEmpty) {
      final dynamicMatch = await resolveDownloadStream(
        title: title,
        year: year,
        tmdbId: tmdbId,
        isTv: isTv,
        season: season,
        episode: episode,
        preferHindi: true,
        requireConfirmedHindi: true,
        expectedRuntimeMinutes: expectedRuntimeMinutes,
      );
      if (dynamicMatch != null) {
        _streamCache[cacheKey] = dynamicMatch.streamUrl;
        return dynamicMatch.streamUrl;
      }
    }
    return null;
  }
}

