import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Backend Phase 5 (2026-12-29): the TV app reads the same
/// servers.json as the mobile app and the streaming website, so one
/// edit on GitHub (enable/disable, dead/slow, order, new embed)
/// reaches every client with no app update.
///
/// Safety rules mirror the mobile config reader:
/// - Built-in defaults below mirror the shipped servers.json lineup,
///   so the TV works offline and before the first fetch lands.
/// - A failed or invalid fetch keeps the last good config (cached
///   for up to 7 days) or the defaults; it never empties the list.
/// - enabled=false or status=dead hides a server; status=slow is
///   pushed 6 order points back. Duplicate ids: first entry wins.
/// - Known lineup ids missing from the file are backfilled from the
///   defaults, so a partial file cannot silently delete servers;
///   hiding one takes an explicit enabled=false / status=dead entry.
/// - kind=provider entries (MovieBox / NetMirror / HDHub4u) are
///   resolved by mobile-only code and are skipped here; unknown ids
///   are accepted only as embeds with a URL template, which is how
///   a future backup server is added by config alone.
/// - Real server names stay hidden: buttons only ever show
///   "Server 1 HD" .. "Server 5 HD" and "HD Hindi Server 1" .. 5.
class TvServerEntry {
  final String id;
  final bool enabled;
  final String status; // 'alive', 'slow' or 'dead'
  final int orderEnglish;
  final int orderHindi;
  final String? movieUrlTemplate;
  final String? tvUrlTemplate;

  const TvServerEntry({
    required this.id,
    this.enabled = true,
    this.status = 'alive',
    required this.orderEnglish,
    required this.orderHindi,
    this.movieUrlTemplate,
    this.tvUrlTemplate,
  });

  bool get isVisible => enabled && status != 'dead';

  int sortKey({required bool hindi}) =>
      (hindi ? orderHindi : orderEnglish) + (status == 'slow' ? 6 : 0);

  /// Hosts this entry can navigate to, for the player allow-list.
  Set<String> get hosts {
    final out = <String>{};
    for (final t in [movieUrlTemplate, tvUrlTemplate]) {
      if (t == null) continue;
      final host = Uri.tryParse(t)?.host ?? '';
      if (host.isNotEmpty) out.add(host);
    }
    return out;
  }

  /// Fills {tmdb} {imdb} {season} {episode} {season2} {episode2}.
  /// Returns null when a needed value or the template is missing, so
  /// callers skip the server instead of opening a broken URL.
  String? buildUrl({
    required int tmdbId,
    String? imdbId,
    bool isTv = false,
    int season = 1,
    int episode = 1,
  }) {
    if (tmdbId <= 0) return null;
    season = season.clamp(1, 999);
    episode = episode.clamp(1, 9999);
    final template = isTv ? tvUrlTemplate : movieUrlTemplate;
    if (template == null || template.isEmpty) return null;
    if (template.contains('{imdb}') && (imdbId == null || imdbId.isEmpty)) {
      return null;
    }
    final url = template
        .replaceAll('{tmdb}', tmdbId.toString())
        .replaceAll('{imdb}', imdbId ?? '')
        .replaceAll('{season2}', season.toString().padLeft(2, '0'))
        .replaceAll('{episode2}', episode.toString().padLeft(2, '0'))
        .replaceAll('{season}', season.toString())
        .replaceAll('{episode}', episode.toString());
    if (url.contains('{') || url.contains('}')) return null;
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return null;
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;
    return url;
  }
}

/// Backend ads control for TV (2026-12-30): servers.json `ads.tv`.
/// Default OFF and no unit ids, so the shipped TV behaviour is
/// unchanged until Abdul writes real AdMob unit ids in the backend
/// and flips enabled=true. A malformed block stays OFF (fail-safe
/// for TV, unlike mobile where ads already run). The AdMob App ID
/// itself lives in AndroidManifest and cannot come from the backend;
/// it must be added in one build before ads are switched on.
class TvAdsConfig {
  final bool enabled;
  final bool banner;
  final bool interstitial;
  final int interstitialCooldownMinutes;
  final String bannerUnitId;
  final String interstitialUnitId;
  final bool scheduleEnabled;
  final List<int> scheduleAdTimesMinutes;
  final int scheduleMaxAdsPerSession;
  final int autoDismissSeconds;
  final int bannerAutoDismissSeconds;
  final int bannerRepeatSeconds;
  final int scheduleAutoDismissSeconds;

  const TvAdsConfig({
    this.enabled = false,
    this.banner = true,
    this.interstitial = true,
    this.interstitialCooldownMinutes = 10,
    this.bannerUnitId = '',
    this.interstitialUnitId = '',
    this.scheduleEnabled = false,
    this.scheduleAdTimesMinutes = const [20, 70],
    this.scheduleMaxAdsPerSession = 2,
    this.autoDismissSeconds = 15,
    this.bannerAutoDismissSeconds = 30,
    this.bannerRepeatSeconds = 60,
    this.scheduleAutoDismissSeconds = 15,
  });

  static const TvAdsConfig defaults = TvAdsConfig();

  bool get bannerOn => enabled && banner && bannerUnitId.isNotEmpty;
  bool get interstitialOn =>
      enabled && interstitial && interstitialUnitId.isNotEmpty;
  bool get anyOn => bannerOn || interstitialOn;
  bool get scheduleOn => scheduleEnabled && (bannerOn || interstitialOn);

  static TvAdsConfig tryParse(Object? rawAds) {
    try {
      if (rawAds is! Map) return defaults;
      final tv = rawAds['tv'];
      if (tv is! Map) return defaults;
      bool flag(String key, bool fallback) =>
          tv[key] is bool ? tv[key] as bool : fallback;
      String unit(String key) {
        final ids = tv['unitIds'];
        if (ids is! Map) return '';
        final v = ids[key];
        if (v is! String) return '';
        final t = v.trim();
        return RegExp(r'^ca-app-pub-\d+/\d+$').hasMatch(t) ? t : '';
      }

      final cooldown = tv['interstitialCooldownMinutes'];
      // TV schedule is separate: ads.tv.schedule only. Mobile
      // schedule must never switch TV ads on by itself.
      final scheduleRaw = tv['schedule'];
      final schedule = scheduleRaw is Map ? scheduleRaw : const {};
      final rawTimes = schedule['adTimesMinutes'];
      final times = <int>[];
      if (rawTimes is List) {
        for (final v in rawTimes) {
          if (v is num) {
            final m = v.toInt().clamp(1, 1440);
            if (!times.contains(m)) times.add(m);
          }
        }
        times.sort();
      }
      final effectiveTimes = times.isEmpty ? const [20, 70] : times;
      final rawMax = schedule['maxAdsPerSession'];
      int seconds(Object? v, int fallback, int lo, int hi) =>
          v is num && v.isFinite ? v.toInt().clamp(lo, hi) : fallback;
      return TvAdsConfig(
        enabled: flag('enabled', false),
        banner: flag('banner', true),
        interstitial: flag('interstitial', true),
        interstitialCooldownMinutes: cooldown is num
            ? cooldown.toInt().clamp(1, 1440)
            : 10,
        bannerUnitId: unit('banner'),
        interstitialUnitId: unit('interstitial'),
        scheduleEnabled: schedule['enabled'] == true,
        scheduleAdTimesMinutes: effectiveTimes,
        scheduleMaxAdsPerSession: rawMax is num
            ? rawMax.toInt().clamp(0, effectiveTimes.length)
            : effectiveTimes.length,
        autoDismissSeconds:
            seconds(tv['autoDismissSeconds'], 15, 5, 120),
        bannerAutoDismissSeconds:
            seconds(tv['bannerAutoDismissSeconds'], 30, 5, 300),
        bannerRepeatSeconds:
            seconds(tv['bannerRepeatSeconds'], 60, 10, 3600),
        scheduleAutoDismissSeconds:
            seconds(schedule['autoDismissSeconds'],
                seconds(tv['autoDismissSeconds'], 15, 5, 120), 5, 120),
      );
    } catch (_) {
      return defaults;
    }
  }
}


/// Generic editable slot from backend `slots` (same 5 slots as
/// mobile). Disabled/empty/invalid slots are skipped; existing
/// servers and backups are preserved. No provider is built in.
class TvSlotConfig {
  final int slot;
  final String? movieUrlTemplate;
  final String? tvUrlTemplate;
  final String idType;
  final bool enabled;
  final int displayOrder;
  final String language;
  final bool hindiSupport;
  const TvSlotConfig({required this.slot, this.movieUrlTemplate,
    this.tvUrlTemplate, this.idType = 'tmdb', this.enabled = false,
    this.displayOrder = 1, this.language = 'english',
    this.hindiSupport = false});
  bool _valid(String? t) {
    if (t == null || t.trim().isEmpty) return false;
    if (!t.contains(idType == 'imdb' ? '{imdb}' : '{tmdb}')) return false;
    final probe = t.replaceAll('{tmdb}', '1')
        .replaceAll('{imdb}', 'tt0000001')
        .replaceAll('{season2}', '01').replaceAll('{episode2}', '01')
        .replaceAll('{season}', '1').replaceAll('{episode}', '1');
    if (probe.contains('{') || probe.contains('}')) return false;
    final uri = Uri.tryParse(probe);
    return uri != null && uri.host.contains('.') &&
        (uri.scheme == 'https' || uri.scheme == 'http');
  }
  bool get hasValidMovie => _valid(movieUrlTemplate);
  bool get hasValidTv => _valid(tvUrlTemplate) &&
      (tvUrlTemplate!.contains('{season}') ||
          tvUrlTemplate!.contains('{season2}')) &&
      (tvUrlTemplate!.contains('{episode}') ||
          tvUrlTemplate!.contains('{episode2}'));
  TvServerEntry? toEntry() {
    if (!enabled || (!hasValidMovie && !hasValidTv)) return null;
    final order = displayOrder.clamp(1, 99);
    final hindi = language == 'hindi' || language == 'both' || hindiSupport;
    final english = language == 'english' || language == 'both';
    return TvServerEntry(
      id: 'slot-$slot',
      orderEnglish: english ? order : 200 + order,
      orderHindi: hindi ? order : 200 + order,
      movieUrlTemplate: hasValidMovie ? movieUrlTemplate : null,
      tvUrlTemplate: hasValidTv ? tvUrlTemplate : null,
    );
  }
  static List<TvSlotConfig> tryParseList(Object? raw) {
    if (raw is! List) return const [];
    String str(Object? v) => v is String ? v.trim() : '';
    final out = <TvSlotConfig>[]; final seen = <int>{};
    for (final item in raw) {
      try {
        if (item is! Map) continue;
        final map = item.map((k, v) => MapEntry(k.toString(), v));
        final n = map['slot'] is num ? (map['slot'] as num).toInt()
            : int.tryParse(str(map['slot'])) ?? 0;
        if (n < 1 || n > 10 || !seen.add(n)) continue;
        final lang = str(map['language']).toLowerCase();
        String? tpl(String k) { final v = str(map[k]); return v.isEmpty ? null : v; }
        out.add(TvSlotConfig(slot: n,
          movieUrlTemplate: tpl('movieUrlTemplate'),
          tvUrlTemplate: tpl('tvUrlTemplate'),
          idType: str(map['idType']).toLowerCase() == 'imdb' ? 'imdb' : 'tmdb',
          enabled: map['enabled'] == true,
          displayOrder: map['displayOrder'] is num
              ? (map['displayOrder'] as num).toInt() : n,
          language: const {'english','hindi','both'}.contains(lang) ? lang : 'english',
          hindiSupport: map['hindiSupport'] == true));
      } catch (_) { continue; }
    }
    out.sort((a, b) => a.slot.compareTo(b.slot));
    return out;
  }
}

class TvServerConfig {
  final int version;
  final List<TvServerEntry> servers;
  final TvAdsConfig ads;
  final List<TvSlotConfig> slots;

  /// Cloudflare Worker backend base URL from servers.json
  /// `backend.workersUrl`; empty until a config carrying it has
  /// been fetched once (raw/mirror bootstrap that first round).
  final String workersUrl;

  const TvServerConfig({
    required this.version,
    required this.servers,
    this.ads = TvAdsConfig.defaults,
    this.slots = const [],
    this.workersUrl = '',
  });

  TvServerEntry? byId(String id) {
    for (final s in servers) {
      if (s.id == id) return s;
    }
    return null;
  }

  /// Every host a visible config server may load in the player.
  Set<String> get visibleHosts {
    final out = <String>{};
    for (final s in servers) {
      if (s.isVisible) out.addAll(s.hosts);
    }
    return out;
  }

  /// Best [count] buildable servers for one language, in config
  /// order. Backups fill a slot when a higher server has no template
  /// for this title type (e.g. a movie-only Hindi server on a series
  /// episode), so the row still shows five working buttons.
  List<(String, String)> topServers({
    required bool hindi,
    required int tmdbId,
    String? imdbId,
    bool isTv = false,
    int season = 1,
    int episode = 1,
    int count = 5,
  }) {
    final visible = servers.where((s) => s.isVisible).toList()
      ..sort((a, b) {
        final cmp = a.sortKey(hindi: hindi).compareTo(b.sortKey(hindi: hindi));
        return cmp != 0 ? cmp : a.id.compareTo(b.id);
      });
    final out = <(String, String)>[];
    for (final s in visible) {
      if (out.length >= count) break;
      final url = s.buildUrl(
        tmdbId: tmdbId,
        imdbId: imdbId,
        isTv: isTv,
        season: season,
        episode: episode,
      );
      if (url == null) continue;
      final n = out.length + 1;
      out.add((hindi ? 'HD Hindi Server $n' : 'Server $n HD', url));
    }
    return out;
  }

  /// Built-in defaults, identical to the shipped servers.json
  /// visible + backup lineup (Backend Phase 1 ranking).
  static const TvServerConfig defaults = TvServerConfig(
    version: 3,
    servers: [
      TvServerEntry(
        id: 'bingeapi',
        orderEnglish: 10,
        orderHindi: 200,
        movieUrlTemplate: 'https://bingeapi.st/embed/movie/{tmdb}',
        tvUrlTemplate: 'https://bingeapi.st/embed/tv/{tmdb}/{season}/{episode}',
      ),
      TvServerEntry(
        id: 'play4u',
        orderEnglish: 200,
        orderHindi: 10,
        movieUrlTemplate: 'https://play4u.org/{imdb}',
        tvUrlTemplate:
            'https://play4u.org/series/{imdb}/s-{season2}/ep-{episode2}',
      ),
      TvServerEntry(
        id: 'streamflix',
        orderEnglish: 20,
        orderHindi: 210,
        movieUrlTemplate: 'https://embed.streamflix.one/embed/movie/{tmdb}',
        tvUrlTemplate:
            'https://embed.streamflix.one/embed/tv/{tmdb}/{season}/{episode}',
      ),
      TvServerEntry(
        id: 'vumeto',
        orderEnglish: 210,
        orderHindi: 20,
        movieUrlTemplate: 'https://player.vumeto.live/embed/movie/{tmdb}',
        tvUrlTemplate:
            'https://player.vumeto.live/embed/tv/{tmdb}/{season}/{episode}',
      ),
      TvServerEntry(
        id: 'vidlink',
        orderEnglish: 30,
        orderHindi: 220,
        movieUrlTemplate:
            'https://vidlink.pro/movie/{tmdb}?primaryColor=e50914',
        tvUrlTemplate: 'https://vidlink.pro/tv/{tmdb}/{season}/{episode}?primaryColor=e50914',
      ),
      TvServerEntry(
        id: 'vidrift',
        orderEnglish: 220,
        orderHindi: 30,
        movieUrlTemplate: 'https://embed.vidrift.net/embed/movie/{tmdb}',
      ),
      TvServerEntry(
        id: 'ollyembed',
        orderEnglish: 230,
        orderHindi: 40,
        movieUrlTemplate: 'https://ollyembed.pages.dev/movie/{tmdb}?server=06',
        tvUrlTemplate: 'https://ollyembed.pages.dev/tv/{tmdb}/{season}/{episode}?server=06',
      ),
      TvServerEntry(
        id: 'xpass',
        orderEnglish: 40,
        orderHindi: 230,
        movieUrlTemplate: 'https://play.xpass.top/e/movie/{tmdb}',
        tvUrlTemplate: 'https://play.xpass.top/e/tv/{tmdb}/{season}/{episode}',
      ),
      TvServerEntry(
        id: 'beamcube',
        orderEnglish: 50,
        orderHindi: 240,
        movieUrlTemplate: 'https://embed.beamcube.top/embed/movie/{tmdb}',
        tvUrlTemplate:
            'https://embed.beamcube.top/embed/tv/{tmdb}/{season}/{episode}',
      ),
      TvServerEntry(
        id: 'vidsrc-pk',
        orderEnglish: 240,
        orderHindi: 50,
        movieUrlTemplate: 'https://embed.vidsrc.pk/movies/{tmdb}',
        tvUrlTemplate: 'https://embed.vidsrc.pk/tv/{tmdb}/{season}/{episode}',
      ),
      TvServerEntry(
        id: 'flaxmovies',
        orderEnglish: 250,
        orderHindi: 60,
        movieUrlTemplate: 'https://flaxmovies.xyz/embed/movie/{tmdb}',
        tvUrlTemplate:
            'https://flaxmovies.xyz/embed/tv/{tmdb}/{season}/{episode}',
      ),
      TvServerEntry(
        id: 'vidfast',
        orderEnglish: 60,
        orderHindi: 250,
        movieUrlTemplate: 'https://player.vidfast.vc/movie/{tmdb}',
        tvUrlTemplate: 'https://player.vidfast.vc/tv/{tmdb}/{season}/{episode}',
      ),
      TvServerEntry(
        id: 'apiplayer',
        orderEnglish: 260,
        orderHindi: 70,
        movieUrlTemplate: 'https://apiplayer.ru/embed/movie/{tmdb}',
        tvUrlTemplate:
            'https://apiplayer.ru/embed/tv/{tmdb}/{season}/{episode}',
      ),
      TvServerEntry(
        id: 'hexa',
        orderEnglish: 70,
        orderHindi: 260,
        movieUrlTemplate: 'https://hexa.su/watch/movie/{tmdb}',
        tvUrlTemplate: 'https://hexa.su/watch/tv/{tmdb}/{season}/{episode}',
      ),
      TvServerEntry(
        id: 'cinemaos',
        orderEnglish: 80,
        orderHindi: 270,
        movieUrlTemplate: 'https://cinemaos.tech/player/{tmdb}',
        tvUrlTemplate: 'https://cinemaos.tech/player/{tmdb}/{season}/{episode}',
      ),
      TvServerEntry(
        id: 'nxsha',
        orderEnglish: 270,
        orderHindi: 80,
        movieUrlTemplate: 'https://web.nxsha.app/embed/movie/{tmdb}',
        tvUrlTemplate:
            'https://web.nxsha.app/embed/tv/{tmdb}/{season}/{episode}',
      ),
      TvServerEntry(
        id: 'vidmeth',
        orderEnglish: 90,
        orderHindi: 280,
        movieUrlTemplate: 'https://vidmeth.pro/embed/movie/{tmdb}',
        tvUrlTemplate: 'https://vidmeth.pro/embed/tv/{tmdb}/{season}/{episode}',
      ),
      TvServerEntry(
        id: 'zxcstream',
        orderEnglish: 280,
        orderHindi: 90,
        movieUrlTemplate: 'https://zxcstream.cc/player/movie/{tmdb}',
        tvUrlTemplate:
            'https://zxcstream.cc/player/tv/{tmdb}/{season}/{episode}',
      ),
      TvServerEntry(
        id: 'vidly',
        orderEnglish: 100,
        orderHindi: 290,
        movieUrlTemplate: 'https://vidly.pro/movie/{tmdb}',
        tvUrlTemplate: 'https://vidly.pro/tv/{tmdb}/{season}/{episode}',
      ),
    ],
  );

  static TvServerConfig? tryParse(String raw) {
    try {
      final decoded = json.decode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final rawServers = decoded['servers'];
      if (rawServers is! List || rawServers.isEmpty) return null;
      final version = decoded['version'] is num
          ? (decoded['version'] as num).toInt()
          : 1;
      if (version < defaults.version) return null;
      String? softString(Object? value) => value is String ? value : null;
      final seen = <String>{};
      final entries = <TvServerEntry>[];
      for (final item in rawServers) {
        try {
          if (item is! Map) continue;
          final map = item.map((k, v) => MapEntry(k.toString(), v));
          final id = softString(map['id'])?.trim() ?? '';
          if (id.isEmpty || !seen.add(id)) continue;
          final fallback = defaults.byId(id);
          final kind = softString(map['kind'])?.trim() ?? 'embed';
          // Provider resolvers exist only in the mobile app.
          if (kind != 'embed') continue;
          final movieTemplate =
              softString(map['movieUrlTemplate']) ?? fallback?.movieUrlTemplate;
          final tvTemplate =
              softString(map['tvUrlTemplate']) ?? fallback?.tvUrlTemplate;
          if ((movieTemplate == null || movieTemplate.isEmpty) &&
              (tvTemplate == null || tvTemplate.isEmpty)) {
            continue;
          }
          int orderValue(String key, int? fallbackValue) {
            final v = map[key];
            if (v is num) return v.toInt();
            return fallbackValue ?? 500;
          }

          final statusRaw =
              (softString(map['status']) ?? fallback?.status ?? 'alive')
                  .trim()
                  .toLowerCase();
          entries.add(
            TvServerEntry(
              id: id,
              enabled: map['enabled'] is bool
                  ? map['enabled'] as bool
                  : (fallback?.enabled ?? true),
              status: const {'alive', 'slow', 'dead'}.contains(statusRaw)
                  ? statusRaw
                  : 'alive',
              orderEnglish: orderValue('orderEnglish', fallback?.orderEnglish),
              orderHindi: orderValue('orderHindi', fallback?.orderHindi),
              movieUrlTemplate: movieTemplate,
              tvUrlTemplate: tvTemplate,
            ),
          );
        } catch (_) {
          continue;
        }
      }
      final slots = TvSlotConfig.tryParseList(decoded['slots']);
      for (final slot in slots) {
        final entry = slot.toEntry();
        if (entry != null && seen.add(entry.id)) entries.add(entry);
      }
      if (entries.isEmpty) return null;
      // A config that hides every server it lists is treated as
      // invalid; checked before backfill so a hide-all edit cannot
      // be undone by resurrecting omitted defaults.
      if (!entries.any((e) => e.isVisible)) return null;
      final presentIds = entries.map((e) => e.id).toSet();
      for (final known in defaults.servers) {
        if (!presentIds.contains(known.id)) entries.add(known);
      }
      String workersUrl = '';
      final backend = decoded['backend'];
      if (backend is Map) {
        final raw = backend['workersUrl'];
        if (raw is String) {
          final t = raw.trim();
          final uri = Uri.tryParse(t);
          if (uri != null &&
              uri.scheme == 'https' &&
              uri.host.contains('.') &&
              uri.userInfo.isEmpty &&
              uri.query.isEmpty &&
              uri.fragment.isEmpty &&
              (uri.path.isEmpty || uri.path == '/')) {
            workersUrl = t.endsWith('/') ? t.substring(0, t.length - 1) : t;
          }
        }
      }
      return TvServerConfig(
        version: version,
        servers: entries,
        ads: TvAdsConfig.tryParse(decoded['ads']),
        slots: slots,
        workersUrl: workersUrl,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Fetches and caches servers.json. Never blocks launch or playback:
/// [current] starts as the built-in defaults and is swapped only
/// when a valid newer-or-equal config arrives.
class TvServerConfigService {
  static const String configUrl =
      'https://raw.githubusercontent.com/waizhussain9955/testing-app/main/servers.json';
  static const String mirrorConfigUrl =
      'https://cdn.jsdelivr.net/gh/waizhussain9955/testing-app@main/servers.json';
  static const List<String> configUrls = [configUrl, mirrorConfigUrl];
  static const String _cacheKey = 'tv_servers_config_v1';
  static const String _cacheAtKey = 'tv_servers_config_at_v1';
  static const Duration _maxCacheAge = Duration(days: 7);
  static const Duration _retryThrottle = Duration(seconds: 60);

  static TvServerConfig _current = TvServerConfig.defaults;
  static Future<void>? _loading;
  static bool _loadedOnce = false;
  static DateTime? _lastFailedAttemptAt;

  static TvServerConfig get current => _current;
  static String? _token;
  static DateTime? _tokenExpiry;
  static Future<String?> _backendToken(String workers) async {
    if (_token != null && _tokenExpiry != null && DateTime.now().isBefore(_tokenExpiry!)) return _token;
    try {
      final prefs = await SharedPreferences.getInstance();
      var install = prefs.getString('sm_tv_install_id');
      if (install == null || install.trim().isEmpty) {
        final r = Random.secure();
        install = List.generate(16, (_) => r.nextInt(16).toRadixString(16)).join();
        await prefs.setString('sm_tv_install_id', install);
      }
      final res = await http.post(Uri.parse('$workers/token'),
          headers: const {'X-StreamMax-Package': 'com.waiz.streammax.tv', 'Content-Type': 'application/json'},
          body: jsonEncode({'install': install})).timeout(const Duration(seconds: 5));
      if (res.statusCode != 200) return null;
      final d = jsonDecode(res.body) as Map;
      _token = d['token'] as String?;
      if (_token == null || _token!.trim().isEmpty) {
        _token = null;
        return null;
      }
      _tokenExpiry = DateTime.now().add(Duration(
          seconds: (((d['expiresIn'] as num?)?.toInt() ?? 3600) - 60)
              .clamp(60, 86400)));
      return _token;
    } catch (_) { return null; }
  }

  /// Safe to call repeatedly; concurrent calls share one load. After
  /// a successful fetch, later calls return immediately. After a
  /// failure, a later call retries once the throttle has passed, so
  /// the network returning mid-session still picks up the config.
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

  static Future<void> _load() async {
    var fetchSucceeded = false;
    try {
      try {
        final prefs = await SharedPreferences.getInstance();
        final cached = prefs.getString(_cacheKey);
        final savedAt = prefs.getInt(_cacheAtKey);
        if (cached != null && cached.isNotEmpty && savedAt != null) {
          final age = DateTime.now().millisecondsSinceEpoch - savedAt;
          if (age >= 0 && age <= _maxCacheAge.inMilliseconds) {
            final parsed = TvServerConfig.tryParse(cached);
            if (parsed != null) _current = parsed;
          } else {
            await prefs.remove(_cacheKey);
            await prefs.remove(_cacheAtKey);
          }
        }
      } catch (_) {}
      try {
        // Raw + mirror in parallel: one dead address must not leave
        // TV on stale cache/defaults. Highest version wins; raw
        // (first) wins a tie so a lagging mirror cannot overwrite.
        Future<(int, String, TvServerConfig)?> fetchOne(
            int index, String url) async {
          try {
            // Backend access gate: Worker recognises the TV app
            // by package name (not a secret, casual-access stop).
            final isWorker = _current.workersUrl.isNotEmpty &&
                url.startsWith(_current.workersUrl);
            final token = isWorker ? await _backendToken(_current.workersUrl) : null;
            final res = await http
                .get(
                  Uri.parse(url),
                  headers: isWorker
                      ? {
                          'X-StreamMax-Package': 'com.waiz.streammax.tv',
                          if (token != null) 'Authorization': 'Bearer $token',
                        }
                      : null,
                )
                .timeout(const Duration(seconds: 4));
            if (res.statusCode != 200) return null;
            final parsed = TvServerConfig.tryParse(res.body);
            if (parsed == null) return null;
            return (index, res.body, parsed);
          } catch (_) {
            return null;
          }
        }

        final urls = <String>[
          if (_current.workersUrl.isNotEmpty)
            '${_current.workersUrl}/config',
          ...configUrls,
        ];
        final results = await Future.wait([
          for (var i = 0; i < urls.length; i++) fetchOne(i, urls[i]),
        ]);
        (int, String, TvServerConfig)? best;
        for (final r in results) {
          if (r == null) continue;
          if (best == null ||
              r.$3.version > best.$3.version ||
              (r.$3.version == best.$3.version && r.$1 < best.$1)) {
            best = r;
          }
        }
        if (best != null && best.$3.version >= _current.version) {
          _current = best.$3;
          fetchSucceeded = true;
          try {
            final prefs = await SharedPreferences.getInstance();
            await prefs.setString(_cacheKey, best.$2);
            await prefs.setInt(
              _cacheAtKey,
              DateTime.now().millisecondsSinceEpoch,
            );
          } catch (_) {}
        }
      } catch (_) {}
    } finally {
      if (fetchSucceeded) {
        _loadedOnce = true;
        _lastFailedAttemptAt = null;
      } else {
        _lastFailedAttemptAt = DateTime.now();
      }
      _loading = null;
    }
  }
}
