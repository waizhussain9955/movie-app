/// Builds a TMDB image URL at a display-appropriate [size]
/// (w185/w300/w342/w500/w780/original). Finding 63: backdrops were
/// fetched at original size and decoded full-size into small cards.
String? tmdbImageUrl(Object? path, String size) {
  if (path == null) return null;
  final p = path.toString();
  if (p.isEmpty) return null;
  return 'https://image.tmdb.org/t/p/$size$p';
}

/// Rewrites an existing TMDB image URL to [size]; non-TMDB URLs (and
/// URLs already at that size) pass through unchanged. Lets small cards
/// shrink a stored w500/original URL without re-fetching metadata.
String tmdbResizedUrl(String url, String size) {
  return url.replaceFirstMapped(
    RegExp(r'(image\.tmdb\.org/t/p/)[^/]+/'),
    (m) => '${m.group(1)}$size/',
  );
}

/// True when [airDate] (TMDB yyyy-mm-dd) is a real future date.
/// Empty/missing/unparseable dates are NOT unaired (finding 62):
/// unknown must keep the old playable behaviour, never block a title.
bool isFutureAirDate(String? airDate) {
  if (airDate == null || airDate.trim().isEmpty) return false;
  final parsed = DateTime.tryParse(airDate.trim());
  if (parsed == null) return false;
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(parsed.year, parsed.month, parsed.day);
  return day.isAfter(today);
}

/// Normalized title for exact-alias comparison (finding 96): case,
/// punctuation, a trailing "(2024)" and a leading article do not
/// matter, but the words themselves must match exactly. Substring
/// matching is deliberately NOT used: "It" must not match every
/// title containing those letters, and a localized title must not
/// reject the right details (the TMDB id decides that, see the
/// detail screen).
String normalizeTitleForMatch(String? title) {
  var text = (title ?? '').toLowerCase().trim();
  text = text.replaceAll(RegExp(r'\(\d{4}\)\s*$'), '');
  text = text.replaceAll('&', ' and ');
  text = text.replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
  text = text.replaceAll(RegExp(r'\s+'), ' ');
  for (final article in const ['the ', 'a ', 'an ']) {
    if (text.startsWith(article)) {
      text = text.substring(article.length);
      break;
    }
  }
  return text;
}

/// True when any title/original-title alias on one side exactly
/// equals an alias on the other side after normalization.
bool titlesMatchExactAlias({
  required String titleA,
  String? originalTitleA,
  required String titleB,
  String? originalTitleB,
}) {
  final a = <String>{
    normalizeTitleForMatch(titleA),
    normalizeTitleForMatch(originalTitleA),
  }..remove('');
  final b = <String>{
    normalizeTitleForMatch(titleB),
    normalizeTitleForMatch(originalTitleB),
  }..remove('');
  return a.intersection(b).isNotEmpty;
}

/// Hosts that serve a Hindi Watch page instead of a direct file
/// (finding 99): the HDHub4u provider's watch hosts plus play4u.
/// hdplay4u.net is the current per-episode Watch host; checking
/// only hdplay4u.tv / play4u.org made the download sheet treat a
/// .net / playdrive / hdstream4u watch page as a normal server
/// and send its page URL to the download resolver (dead end).
const List<String> hindiWatchHosts = <String>[
  'hdplay4u.tv',
  'hdplay4u.net',
  'playdrive.vip',
  'hdstream4u.com',
  'play4u.org',
];

/// True when [url]'s host is a Hindi Watch host (exact host or a
/// subdomain of one; a lookalike host or the string appearing in
/// the path does not count).
bool isHindiWatchUrl(String url) {
  final host = Uri.tryParse(url.trim())?.host.toLowerCase() ?? '';
  if (host.isEmpty) return false;
  return hindiWatchHosts.any((h) => host == h || host.endsWith('.$h'));
}

/// Shared Hindi Watch check (finding 99) for the player, the
/// server sheet and the download sheet: the stable config id
/// decides first (hdhub4u / play4u), the watch-host list covers
/// ad-hoc servers built without one.
bool isHindiWatchServer(StreamServer server) =>
    server.configId == 'hdhub4u' ||
    server.configId == 'play4u' ||
    isHindiWatchUrl(server.url);

/// Display name with the VISIBLE list position (finding 98).
/// Generated names carry the full-pool number ("Server 9 (VidLink)")
/// while every list the user sees is capped/renumbered, so the
/// same server showed as 9 in one place and 6 in another. Rewrite
/// the number to [visibleIndex] + 1; ad-hoc names (GOT Hindi pin,
/// provider rows) pass through unchanged.
///
/// Finding 240 / Abdul rule: numbering sirf 1-5 hai, backup chupa
/// rehta hai. Extra row (visible position 6th ya us se aage, jo
/// sirf selected backup / Hindi pin ke liye aati hai aur Server 5
/// ki jagah nahi leti) kabhi "Server 6" na dikhe — us ka label
/// "Backup Server" hai, provider naam sath taake do extra rows
/// alag pehchani ja saken. Ad-hoc naam (Hindi pin) pehle hi
/// number nahi dikhata, wo waisa hi rehta hai.
String serverDisplayName(StreamServer server, int visibleIndex,
    {int visibleCap = 10}) {
  final match = RegExp(r'^Server \d+ \((.+)\)$').firstMatch(server.name);
  if (match == null) return server.name;
  if (visibleIndex >= visibleCap) {
    return 'Backup Server (${match.group(1)})';
  }
  return 'Server ${visibleIndex + 1} (${match.group(1)})';
}

/// Short label for a VISIBLE position (snackbar, failover banner):
/// "Server 1".."Server 5", extra/backup position par hamesha
/// "Backup Server" — kabhi "Server 6" nahi (finding 240).
String serverShortLabel(int visibleIndex, {int visibleCap = 10}) =>
    visibleIndex >= visibleCap
        ? 'Backup Server'
        : 'Server ${visibleIndex + 1}';

/// Safe scalar parsers (finding 89): one malformed field (string
/// rating, double runtime, numeric title...) must degrade to a
/// default for that field, never throw and take the whole list,
/// category or cache down with it.
int _safeInt(Object? value, [int fallback = 0]) {
  if (value is num) return value.toInt();
  if (value is String) {
    final text = value.trim();
    return int.tryParse(text) ?? double.tryParse(text)?.toInt() ?? fallback;
  }
  return fallback;
}

int? _safeIntOrNull(Object? value) {
  if (value is num) return value.toInt();
  if (value is String) {
    final text = value.trim();
    return int.tryParse(text) ?? double.tryParse(text)?.toInt();
  }
  return null;
}

double _safeDouble(Object? value, [double fallback = 0.0]) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value.trim()) ?? fallback;
  return fallback;
}

String? _safeString(Object? value) {
  if (value is String) return value;
  if (value is num || value is bool) return value.toString();
  return null;
}

bool _safeBool(Object? value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) return value.trim().toLowerCase() == 'true';
  return false;
}

List<String> _safeGenres(Object? value) {
  if (value is! List) return const [];
  final genres = <String>[];
  for (final genre in value) {
    final name = genre is Map
        ? _safeString(genre['name'])
        : _safeString(genre);
    if (name != null && name.isNotEmpty) genres.add(name);
  }
  return genres;
}

class Movie {
  final int id;
  final String title;
  final String? overview;
  final String? posterUrl;
  final String? backdropUrl;
  final double rating;
  final String year;
  final String mediaType; // 'movie' or 'tv'
  final List<String> genres;
  final int? runtime;
  final List<StreamServer> servers;
  final String? releaseDate;
  final String originalLanguage;
  // TMDB original_title/original_name (e.g. "La Casa de Papel").
  // Embed headings often use it instead of the localized title;
  // the wrong-movie guard accepts it as the same title.
  final String? originalTitle;
  // True when this title comes from the "Hindi Dubbed" row: the movie itself
  // is usually English-original (originalLanguage == 'en') but is meant to be
  // played with the Hindi dubbed audio track. Do NOT confuse with isHindi,
  // which only means Hindi-original (Bollywood).
  final bool isHindiDubbed;
  final String? imdbId;

  Movie({
    required this.id,
    required this.title,
    this.overview,
    this.posterUrl,
    this.backdropUrl,
    required this.rating,
    required this.year,
    this.mediaType = 'movie',
    this.genres = const [],
    this.runtime,
    this.servers = const [],
    this.releaseDate,
    this.originalLanguage = 'en',
    this.originalTitle,
    this.isHindiDubbed = false,
    this.imdbId,
  });

  Movie copyWith({
    int? id,
    String? title,
    String? overview,
    String? posterUrl,
    String? backdropUrl,
    double? rating,
    String? year,
    String? mediaType,
    List<String>? genres,
    int? runtime,
    List<StreamServer>? servers,
    String? releaseDate,
    String? originalLanguage,
    String? originalTitle,
    bool? isHindiDubbed,
    String? imdbId,
  }) {
    return Movie(
      id: id ?? this.id,
      title: title ?? this.title,
      overview: overview ?? this.overview,
      posterUrl: posterUrl ?? this.posterUrl,
      backdropUrl: backdropUrl ?? this.backdropUrl,
      rating: rating ?? this.rating,
      year: year ?? this.year,
      mediaType: mediaType ?? this.mediaType,
      genres: genres ?? this.genres,
      runtime: runtime ?? this.runtime,
      servers: servers ?? this.servers,
      releaseDate: releaseDate ?? this.releaseDate,
      originalLanguage: originalLanguage ?? this.originalLanguage,
      originalTitle: originalTitle ?? this.originalTitle,
      isHindiDubbed: isHindiDubbed ?? this.isHindiDubbed,
      imdbId: imdbId ?? this.imdbId,
    );
  }

  bool get isHindi => originalLanguage == 'hi';

  /// True for Tamil, Telugu, Kannada, and Malayalam titles that users expect dubbed in Hindi.
  bool get isSouthIndian =>
      const {'ta', 'te', 'kn', 'ml'}.contains(originalLanguage.toLowerCase());

  /// True when Hindi dubbed / Hindi audio should be selected and resolved by default.
  /// 71446 = Money Heist, 22/58/285/1865/166426 = Pirates of the Caribbean
  /// parts 1-5, 218539 = My Demon, 215720 = Queen of Tears,
  /// 94796 = Crash Landing on You, 135157 = Alchemy of Souls,
  /// 67915 = Guardian: The Lonely and Great God (Goblin), 117376 = Vincenzo
  /// (Hindi dubs mapped in MovieBoxService._knownHindiDubs).
  bool get prefersHindiDubByDefault {
    if (isHindi || isHindiDubbed || isSouthIndian) return true;
    // Finding 156: TMDB movie/TV ids are separate namespaces.
    const tvIds = {71446, 218539, 215720, 94796, 135157, 67915, 117376};
    const movieIds = {22, 58, 285, 1865, 166426, 299534, 24428, 99861, 299536};
    return mediaType == 'tv' ? tvIds.contains(id) : movieIds.contains(id);
  }

  bool get isUpcoming {
    if (releaseDate != null && releaseDate!.isNotEmpty) {
      try {
        final date = DateTime.parse(releaseDate!);
        return date.isAfter(DateTime.now());
      } catch (_) {}
    }
    // Fallback: check numerical release year
    final yr = int.tryParse(year);
    if (yr != null && yr > DateTime.now().year) {
      return true;
    }
    return false;
  }

  factory Movie.fromJson(Map<String, dynamic> json) {
    // Finding 89: per-server guard; a bad entry is skipped, the
    // rest of the list (and the movie) survives.
    final parsedServers = <StreamServer>[];
    final rawServers = json['servers'];
    if (rawServers is List) {
      for (final server in rawServers) {
        if (server is! Map) continue;
        try {
          parsedServers.add(StreamServer.fromJson(
            server.map((k, v) => MapEntry(k.toString(), v)),
          ));
        } catch (_) {
          // Skip the malformed server only.
        }
      }
    }

    String parsedYear = _safeString(json['year']) ?? '';
    if (parsedYear.isEmpty) {
      final dateStr =
          _safeString(json['release_date'] ?? json['first_air_date']) ?? '';
      parsedYear = dateStr.isNotEmpty ? dateStr.split('-').first : '';
    }

    // Finding 88: imdbId must survive the save/load round-trip
    // (download records, home cache, history), or IMDb-based
    // servers such as HD Hindi vanish after a restart. Accept
    // both the stored key and TMDB's imdb_id.
    final imdb = _safeString(json['imdbId'] ?? json['imdb_id']);
    final mediaType =
        _safeString(json['mediaType'] ?? json['media_type']) ?? '';
    final language =
        _safeString(json['originalLanguage'] ?? json['original_language']) ??
            '';

    return Movie(
      id: _safeInt(json['id']),
      title: _safeString(json['title'] ?? json['name']) ?? 'Untitled',
      overview: _safeString(json['overview']) ?? '',
      posterUrl:
          _safeString(json['posterUrl']) ?? tmdbImageUrl(json['poster_path'], 'w342'),
      backdropUrl: _safeString(json['backdropUrl']) ??
          tmdbImageUrl(json['backdrop_path'], 'w780'),
      rating: _safeDouble(json['rating'] ?? json['vote_average']),
      year: parsedYear,
      mediaType: mediaType.isEmpty ? 'movie' : mediaType,
      genres: _safeGenres(json['genres']),
      runtime: _safeIntOrNull(json['runtime']),
      servers: parsedServers,
      releaseDate: _safeString(
          json['releaseDate'] ?? json['release_date'] ?? json['first_air_date']),
      originalLanguage: language.isEmpty ? 'en' : language,
      originalTitle: _safeString(
          json['originalTitle'] ?? json['original_title'] ?? json['original_name']),
      isHindiDubbed: _safeBool(json['isHindiDubbed']),
      imdbId: (imdb == null || imdb.isEmpty) ? null : imdb,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'overview': overview,
    'posterUrl': posterUrl,
    'backdropUrl': backdropUrl,
    'rating': rating,
    'year': year,
    'mediaType': mediaType,
    'genres': genres,
    'runtime': runtime,
    'releaseDate': releaseDate,
    'originalLanguage': originalLanguage,
    'originalTitle': originalTitle,
    'isHindiDubbed': isHindiDubbed,
    // Finding 88: keep imdbId in the stored record.
    'imdbId': imdbId,
    'servers': servers.map((s) => s.toJson()).toList(),
  };
}

class StreamServer {
  final int id;
  final String name;
  final String quality;
  final String url;
  final String? backupUrl;
  final String status;

  /// Stable id from servers.json (e.g. 'vidlink', 'play4u'), so a
  /// picked server can be matched across regenerated lists even when
  /// order/availability shifts indices. Null for ad-hoc servers.
  final String? configId;

  StreamServer({
    required this.id,
    required this.name,
    required this.quality,
    required this.url,
    this.backupUrl,
    this.status = 'active',
    this.configId,
  });

  factory StreamServer.fromJson(Map<String, dynamic> json) {
    return StreamServer(
      id: _safeInt(json['id'], 1),
      name: _safeString(json['name']) ?? 'Server',
      quality: _safeString(json['quality']) ?? 'Auto',
      url: _safeString(json['url']) ?? '',
      backupUrl: _safeString(json['backupUrl']),
      status: _safeString(json['status']) ?? 'active',
      configId: _safeString(json['configId']),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'quality': quality,
    'url': url,
    'backupUrl': backupUrl,
    'status': status,
    'configId': configId,
  };
}

class Season {
  final int id;
  final String name;
  final int seasonNumber;
  final int episodeCount;

  /// TMDB air_date (yyyy-mm-dd), null when unknown (finding 62).
  final String? airDate;

  Season({
    required this.id,
    required this.name,
    required this.seasonNumber,
    required this.episodeCount,
    this.airDate,
  });

  /// Announced season that has not started airing yet.
  bool get isUnaired => isFutureAirDate(airDate);

  factory Season.fromJson(Map<String, dynamic> json) {
    final seasonNumber = _safeInt(json['season_number'], 1);
    return Season(
      id: _safeInt(json['id']),
      name: _safeString(json['name']) ?? 'Season $seasonNumber',
      seasonNumber: seasonNumber,
      episodeCount: _safeInt(json['episode_count']),
      airDate: _safeString(json['air_date']),
    );
  }
}

class Episode {
  final int id;
  final String name;
  final String overview;
  final String? stillUrl;
  final int episodeNumber;
  final int seasonNumber;
  final double rating;

  /// TMDB air_date (yyyy-mm-dd), null when unknown (finding 62).
  final String? airDate;

  Episode({
    required this.id,
    required this.name,
    required this.overview,
    this.stillUrl,
    required this.episodeNumber,
    required this.seasonNumber,
    this.rating = 0.0,
    this.airDate,
  });

  /// Episode announced for a future date: not playable/downloadable yet.
  bool get isUnaired => isFutureAirDate(airDate);

  factory Episode.fromJson(Map<String, dynamic> json, int seasonNum) {
    final episodeNumber = _safeInt(json['episode_number'], 1);
    return Episode(
      id: _safeInt(json['id']),
      name: _safeString(json['name']) ?? 'Episode $episodeNumber',
      overview: _safeString(json['overview']) ?? '',
      stillUrl: tmdbImageUrl(json['still_path'], 'w300'),
      episodeNumber: episodeNumber,
      seasonNumber: seasonNum,
      rating: _safeDouble(json['vote_average']),
      airDate: _safeString(json['air_date']),
    );
  }
}
