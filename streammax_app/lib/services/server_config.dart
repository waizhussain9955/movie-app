import 'dart:convert';

import 'ads_schedule_logic.dart';

/// One server entry from servers.json (repo root, fetched from GitHub).
///
/// Pure Dart on purpose (no Flutter/http imports) so the parsing and
/// ordering rules can be unit-tested with plain `dart` — see
/// tool/server_config_test.dart.
class ServerConfigEntry {
  final String id;
  final String label;
  final String? labelHindi;

  /// 'embed' = URL template filled in app; 'provider' = stream resolved
  /// by in-app provider code (MovieBox / NetMirror / HDHub4u).
  final String kind;

  /// Backend categories (Abdul plan 2027-01-01): ek hi backend,
  /// Hindi category aur English category alag saaf. Jo server
  /// dono mein hai wo dono list mein hai. Selected language ki
  /// category pehle try hoti hai, dusri category ke servers bhi
  /// baad mein search/backup mein aate hain taake movie jahan
  /// mile foran chal jaye, loading chain lambi na ho.
  final List<String> languages;
  final bool enabled;

  /// 'alive', 'slow' or 'dead'. Dead hides the server; slow pushes it
  /// a little further back (see [sortKey]).
  final String status;
  final int orderEnglish;
  final int orderHindi;
  final String quality;
  final String? movieUrlTemplate;
  final String? tvUrlTemplate;
  final String? notes;

  /// Health evidence from the automatic checker (servers.json),
  /// used in ranking: a server already failing/slow in checks is
  /// pushed back before the phone wastes a tap on it. Null/0 when
  /// the checker has not reported (built-in defaults).
  final int? lastLatencyMs;
  final int consecutiveFailures;
  final int consecutiveSlow;
  final int consecutiveInconclusive;
  final String? lastChecked;
  final String? healthNote;

  const ServerConfigEntry({
    required this.id,
    required this.label,
    this.labelHindi,
    required this.kind,
    this.languages = const [],
    this.enabled = true,
    this.status = 'alive',
    required this.orderEnglish,
    required this.orderHindi,
    this.quality = 'Auto',
    this.movieUrlTemplate,
    this.tvUrlTemplate,
    this.notes,
    this.lastLatencyMs,
    this.consecutiveFailures = 0,
    this.consecutiveSlow = 0,
    this.consecutiveInconclusive = 0,
    this.lastChecked,
    this.healthNote,
  });

  bool get isVisible => enabled && status != 'dead';

  /// Category membership. Backend `languages` field jeet-ta hai;
  /// purani config/defaults mein field na ho to order se derive:
  /// order < 200 = us language ki category.
  bool inCategory({required bool hindi}) {
    if (languages.isNotEmpty) {
      return languages.contains(hindi ? 'hindi' : 'english');
    }
    return (hindi ? orderHindi : orderEnglish) < 200;
  }
  bool get isEmbed => kind == 'embed';

  String labelFor({required bool hindi}) =>
      hindi && labelHindi != null && labelHindi!.isNotEmpty
      ? labelHindi!
      : label;

  /// Lower sorts earlier. Health status is used, not just stored:
  /// 'slow' pushes 6 points back, each consecutive checker failure
  /// (before it turns 'dead' and hides) pushes 2 more (cap 4), and
  /// a very slow checker latency (>= 6s) pushes 2 more. Total
  /// health penalty is capped at 12 (enough to sink one slot
  /// inside a tier) and [ServerConfig.ordered]
  /// sorts inside tiers, so health/score can reorder a tier but a
  /// backup still cannot jump the visible 5 (tier lock).
  int get healthPenalty {
    var penalty = status == 'slow' ? 6 : 0;
    penalty += consecutiveFailures.clamp(0, 2) * 2;
    // B8: inconclusive/slow checker evidence counts too (small:
    // inconclusive is not proof of death, region/bot blocks do it).
    penalty += consecutiveInconclusive.clamp(0, 3);
    penalty += consecutiveSlow.clamp(0, 2);
    if ((lastLatencyMs ?? 0) >= 6000) penalty += 2;
    return penalty.clamp(0, 12);
  }

  /// B8: honest visible health text for the server sheet.
  /// Inconclusive must read as unconfirmed, never as proven HD.
  String? get healthStatusText {
    if (consecutiveInconclusive > 0 ||
        (healthNote ?? '').toLowerCase().startsWith('inconclusive')) {
      return 'Availability not confirmed for this server';
    }
    if (status == 'slow' || consecutiveSlow > 0) {
      return 'May be slow';
    }
    return null;
  }

  int sortKey({required bool hindi}) =>
      (hindi ? orderHindi : orderEnglish) + healthPenalty;

  /// Ranking tier from the raw order (Abdul 2027-01-01):
  /// English visible 3 = VidLink (FETCHING wala, 10) /
  /// VidSrc.pk (20) / Vidrift (30); Hindi visible 3 =
  /// Play4u (10) / VidSrc.pk (20) / Vidrift (30).
  /// Everything after that is backup
  /// (tier 1, order <= 100) then pool/tail (tier 2) — backup
  /// only auto-fallback mein aata hai, visible number nahi leta
  /// jab tak visible server title par available na ho.
  int tier({required bool hindi}) {
    final order = hindi ? orderHindi : orderEnglish;
    if (order <= 30) return 0;
    if (order <= 100) return 1;
    return 2;
  }

  /// Fills {tmdb} {imdb} {season} {episode} {season2} {episode2}
  /// placeholders. Returns null when a needed value is missing or the
  /// template is absent/invalid, so callers skip the server instead of
  /// handing the player a broken URL.
  String? buildUrl({
    required int tmdbId,
    String? imdbId,
    bool isTv = false,
    int season = 1,
    int episode = 1,
  }) {
    if (tmdbId <= 0) return null; // Finding 139 provider ids
    final template = isTv ? tvUrlTemplate : movieUrlTemplate;
    if (template == null || template.isEmpty) return null;
    // Finding 125: template must identify title/episode.
    if (!template.contains('{tmdb}') && !template.contains('{imdb}')) return null;
    if (isTv && !template.contains('{season}') && !template.contains('{season2}')) return null;
    if (isTv && !template.contains('{episode}') && !template.contains('{episode2}')) return null;
    if (!isTv && (template.contains('{season}') || template.contains('{season2}') || template.contains('{episode}') || template.contains('{episode2}'))) return null;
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


/// Generic editable server slot (Abdul 2027-01-01): backend
/// `slots` mein 10 fixed slots hain (top 10, Abdul 2027-01-02). Slot khali/disabled ho to
/// app mein kuch nahi dikhta aur existing servers/backup bilkul
/// waisay hi chalte hain. Abdul khud naam/provider/domain/movie
/// + TV pattern/language/Hindi flag/ads info bhar kar enabled
/// kare to slot normal server ban kar list mein aa jata hai,
/// app code edit kiye baghair. Ghalat config slot ko skip karti
/// hai, app crash nahi hoti; TV pattern na ho to TV unsupported
/// rehta hai, movie phir bhi chal sakti hai.
class ServerSlotConfig {
  final int slot;
  final String name;
  final String provider;
  final String domain;
  final String? movieUrlTemplate;
  final String? tvUrlTemplate;
  final String idType; // 'tmdb' or 'imdb'
  final bool enabled;
  final int displayOrder;
  final String language; // 'english', 'hindi' or 'both'
  final bool hindiSupport;
  final bool adsHasAds;
  final String adsNote;

  const ServerSlotConfig({
    required this.slot,
    this.name = '',
    this.provider = '',
    this.domain = '',
    this.movieUrlTemplate,
    this.tvUrlTemplate,
    this.idType = 'tmdb',
    this.enabled = false,
    this.displayOrder = 1,
    this.language = 'english',
    this.hindiSupport = false,
    this.adsHasAds = false,
    this.adsNote = '',
  });

  String get id => 'slot-$slot';

  List<String> get languages {
    final langs = <String>{};
    if (language == 'english' || language == 'both') langs.add('english');
    if (language == 'hindi' || language == 'both' || hindiSupport) {
      langs.add('hindi');
    }
    if (langs.isEmpty) langs.add('english');
    return langs.toList();
  }

  bool _validTemplate(String? t) {
    if (t == null || t.trim().isEmpty) return false;
    final need = idType == 'imdb' ? '{imdb}' : '{tmdb}';
    if (!t.contains(need)) return false;
    final probe = t
        .replaceAll('{tmdb}', '1')
        .replaceAll('{imdb}', 'tt0000001')
        .replaceAll('{season2}', '01')
        .replaceAll('{episode2}', '01')
        .replaceAll('{season}', '1')
        .replaceAll('{episode}', '1');
    if (probe.contains('{') || probe.contains('}')) return false;
    final uri = Uri.tryParse(probe);
    return uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.contains('.');
  }

  bool get hasValidMovie => _validTemplate(movieUrlTemplate);
  bool get hasValidTv =>
      _validTemplate(tvUrlTemplate) &&
      (tvUrlTemplate!.contains('{season}') ||
          tvUrlTemplate!.contains('{season2}')) &&
      (tvUrlTemplate!.contains('{episode}') ||
          tvUrlTemplate!.contains('{episode2}'));

  /// Null when disabled or no valid pattern: slot simply does
  /// not appear, existing servers keep working untouched.
  ServerConfigEntry? toEntry() {
    if (!enabled || (!hasValidMovie && !hasValidTv)) return null;
    final order = displayOrder.clamp(1, 99);
    final langs = languages;
    final noteParts = <String>[
      if (provider.isNotEmpty) provider,
      if (domain.isNotEmpty) domain,
      if (adsNote.isNotEmpty) adsNote,
      if (adsHasAds) 'ads: yes',
    ];
    return ServerConfigEntry(
      id: id,
      label: name.isNotEmpty ? name : 'Server $slot',
      labelHindi: langs.contains('hindi') ? 'HD Hindi Server' : null,
      kind: 'embed',
      languages: langs,
      enabled: true,
      status: 'alive',
      orderEnglish: langs.contains('english') ? order : 200 + order,
      orderHindi: langs.contains('hindi') ? order : 200 + order,
      quality: 'Auto',
      movieUrlTemplate: hasValidMovie ? movieUrlTemplate : null,
      tvUrlTemplate: hasValidTv ? tvUrlTemplate : null,
      notes: noteParts.isEmpty ? null : noteParts.join(' | '),
    );
  }

  static List<ServerSlotConfig> tryParseList(Object? raw) {
    if (raw is! List) return const [];
    String str(Object? v) => v is String ? v.trim() : '';
    final out = <ServerSlotConfig>[];
    final seen = <int>{};
    for (final item in raw) {
      try {
        if (item is! Map) continue;
        final map = item.map((k, v) => MapEntry(k.toString(), v));
        final slotNum = map['slot'] is num
            ? (map['slot'] as num).toInt()
            : int.tryParse(str(map['slot'])) ?? 0;
        if (slotNum < 1 || slotNum > 10 || !seen.add(slotNum)) continue;
        final langRaw = str(map['language']).toLowerCase();
        final idRaw = str(map['idType']).toLowerCase();
        final adsRaw = map['ads'];
        final adsMap = adsRaw is Map
            ? adsRaw.map((k, v) => MapEntry(k.toString(), v))
            : const <String, dynamic>{};
        out.add(ServerSlotConfig(
          slot: slotNum,
          name: str(map['name']),
          provider: str(map['provider']),
          domain: str(map['domain']),
          movieUrlTemplate: () {
            final v = str(map['movieUrlTemplate']);
            return v.isEmpty ? null : v;
          }(),
          tvUrlTemplate: () {
            final v = str(map['tvUrlTemplate']);
            return v.isEmpty ? null : v;
          }(),
          idType: idRaw == 'imdb' ? 'imdb' : 'tmdb',
          enabled: map['enabled'] == true,
          displayOrder: map['displayOrder'] is num
              ? (map['displayOrder'] as num).toInt()
              : slotNum,
          language: const {'english', 'hindi', 'both'}.contains(langRaw)
              ? langRaw
              : 'english',
          hindiSupport: map['hindiSupport'] == true,
          adsHasAds: adsMap['hasAds'] == true || map['adsHasAds'] == true,
          adsNote: str(adsMap['note']).isNotEmpty
              ? str(adsMap['note'])
              : str(map['adsInfo']),
        ));
      } catch (_) {
        continue;
      }
    }
    out.sort((a, b) => a.slot.compareTo(b.slot));
    return out;
  }
}

/// Parsed servers.json with defensive validation.
///
/// Rules (config must never break the app):
/// - Invalid JSON / wrong shape / no usable servers -> null, caller
///   keeps built-in defaults.
/// - Duplicate ids: first entry wins.
/// - Known ids with missing fields fall back to the built-in default
///   entry for that id, field by field.
/// - Known ids missing from the file entirely are backfilled from
///   defaults (finding 56): a truncated/partial servers.json must not
///   silently delete HD Hindi / MovieBox / backups. Hiding a known
///   server takes an explicit enabled=false or status=dead entry.
/// - One malformed entry never rejects the whole config: string
///   fields are soft-parsed and each entry parses in its own
///   try/catch.
/// - Unknown ids are accepted only as embeds with a URL template
///   (that is how a future backup server is added by config alone);
///   unknown providers are ignored because no in-app resolver exists.
/// - enabled=false or status=dead hides the server.
/// Backend endpoints from servers.json `backend` block (Phase 3).
///
/// - [workersUrl]: Cloudflare Workers base URL, empty until Abdul
///   deploys workers/ and pastes the URL into servers.json. Empty
///   means GitHub-only mode: config from GitHub raw / mirror,
///   reports stay queued on the phone, nothing else changes.
/// - [mirrorConfigUrl]: second config source (jsDelivr mirror of
///   the same GitHub file) so one dead source cannot freeze the
///   server list. Free, no account.
class BackendConfig {
  final String workersUrl;
  final String mirrorConfigUrl;

  const BackendConfig({
    this.workersUrl = '',
    this.mirrorConfigUrl =
        'https://cdn.jsdelivr.net/gh/waizhussain9955/testing-app@main/servers.json',
  });

  static const BackendConfig defaults = BackendConfig();

  /// Only plain https URLs with a real host are accepted; anything
  /// else (typo, http, credentials in URL) falls back to defaults
  /// so a bad config edit cannot point the app at a junk endpoint.
  static String? validHttpsUrl(Object? raw) {
    if (raw is! String) return null;
    final t = raw.trim();
    if (t.isEmpty) return '';
    final uri = Uri.tryParse(t);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        !uri.host.contains('.') ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    return t.endsWith('/') ? t.substring(0, t.length - 1) : t;
  }

  static BackendConfig tryParse(Object? raw) {
    if (raw is! Map) return defaults;
    final workers = validHttpsUrl(raw['workersUrl']);
    final mirror = validHttpsUrl(raw['mirrorConfigUrl']);
    return BackendConfig(
      workersUrl: workers ?? '',
      mirrorConfigUrl: (mirror == null || mirror.isEmpty)
          ? defaults.mirrorConfigUrl
          : mirror,
    );
  }
}

/// Remote ads control from servers.json `ads` block (2026-12-30).
/// Abdul can turn ads on/off from the backend config alone, no app
/// update: edit `ads.mobile.enabled` or a single format switch in
/// servers.json on GitHub and every app picks it up on next launch
/// (same fetch chain as the server list). Defaults are all ON, so a
/// missing/malformed block keeps today's behaviour exactly.
/// Unit IDs may be overridden per format, but only a well-formed
/// AdMob id (ca-app-pub-<digits>/<digits>) is accepted; anything
/// else falls back to the built-in id, so a typo cannot break ads
/// or point them at a junk account. TV/web switches live in the
/// same block for when those surfaces get ads; they have no ads
/// code yet, so flipping them today changes nothing there.

/// One placement of one publisher network, e.g. adsterra homeTop.
/// Abdul picks placement + format in servers.json; the app only
/// renders it when publisher AND placement are enabled and an
/// https scriptUrl (or directLink) is filled. Empty = no ad.
class PublisherPlacement {
  final bool enabled;
  final String format; // banner/native/sideBanner/sticky/popunder/push/interstitial/directLink
  final int width;
  final int height;
  final String scriptUrl;
  final String zoneId;
  final String directLink;
  final int cooldownMinutes;

  const PublisherPlacement({
    this.enabled = false,
    this.format = 'banner',
    this.width = 320,
    this.height = 50,
    this.scriptUrl = '',
    this.zoneId = '',
    this.directLink = '',
    this.cooldownMinutes = 0,
  });

  bool get hasSource => scriptUrl.isNotEmpty || directLink.isNotEmpty;
  bool get isOn => enabled && hasSource;

  static String _https(Object? raw) {
    if (raw is! String) return '';
    final v = raw.trim();
    final uri = Uri.tryParse(v);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      return '';
    }
    return v;
  }

  static int _int(Object? raw, int fallback, int min, int max) {
    final v = raw is num ? raw.toInt() : fallback;
    return v.clamp(min, max);
  }

  static PublisherPlacement tryParse(Object? raw) {
    if (raw is! Map) return const PublisherPlacement();
    final zone = raw['zoneId'];
    return PublisherPlacement(
      enabled: raw['enabled'] == true,
      format: raw['format'] is String
          ? (raw['format'] as String).trim()
          : 'banner',
      width: _int(raw['width'], 320, 1, 728),
      height: _int(raw['height'], 50, 1, 600),
      scriptUrl: _https(raw['scriptUrl']),
      zoneId: zone is String &&
              RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(zone.trim())
          ? zone.trim()
          : '',
      directLink: _https(raw['directLink']),
      cooldownMinutes: _int(raw['cooldownMinutes'], 0, 0, 1440),
    );
  }
}

class PublisherAdsConfig {
  final bool enabled;
  final Map<String, PublisherPlacement> placements;

  const PublisherAdsConfig({
    this.enabled = false,
    this.placements = const {},
  });

  PublisherPlacement? placement(String name) {
    if (!enabled) return null;
    final p = placements[name];
    return (p != null && p.isOn) ? p : null;
  }

  static PublisherAdsConfig tryParse(Object? raw) {
    if (raw is! Map) return const PublisherAdsConfig();
    final placements = <String, PublisherPlacement>{};
    final rawPlacements = raw['placements'];
    if (rawPlacements is Map) {
      for (final e in rawPlacements.entries) {
        if (e.key is String) {
          placements[e.key as String] =
              PublisherPlacement.tryParse(e.value);
        }
      }
    }
    return PublisherAdsConfig(
      enabled: raw['enabled'] == true,
      placements: placements,
    );
  }
}

class AdsConfig {
  final bool mobileEnabled;
  final bool banner;
  final bool native;
  final bool rewarded;
  final bool rewardedInterstitial;
  final bool appOpen;
  final Map<String, String> unitIds;
  final bool tvEnabled;
  final bool webEnabled;
  final bool scheduleEnabled;
  final List<int> scheduleAdTimesMinutes;
  final int scheduleMaxAdsPerSession;

  /// Publisher ad networks (Adsterra / AdX / Admaven / Galaksion),
  /// backend-controlled, every publisher OFF until Abdul enables
  /// it and fills an https scriptUrl/directLink in servers.json.
  final Map<String, PublisherAdsConfig> publishers;

  const AdsConfig({
    this.mobileEnabled = true,
    this.banner = true,
    this.native = true,
    this.rewarded = true,
    this.rewardedInterstitial = true,
    this.appOpen = true,
    this.unitIds = const {},
    this.tvEnabled = false,
    this.webEnabled = false,
    this.scheduleEnabled = false,
    this.scheduleAdTimesMinutes = const [20, 70],
    this.scheduleMaxAdsPerSession = 2,
    this.publishers = const {},
  });

  static const AdsConfig defaults = AdsConfig();

  bool get bannerOn => mobileEnabled && banner;
  bool get nativeOn => mobileEnabled && native;
  bool get rewardedOn => mobileEnabled && rewarded;
  bool get rewardedInterstitialOn => mobileEnabled && rewardedInterstitial;
  bool get appOpenOn => mobileEnabled && appOpen;

  /// First enabled publisher placement for [name], in backend
  /// order (adsterra, adx, admaven, galaksion as written).
  PublisherPlacement? publisherPlacement(String name) {
    for (final pub in publishers.values) {
      final p = pub.placement(name);
      if (p != null) return p;
    }
    return null;
  }

  static final RegExp _unitIdPattern =
      RegExp(r'^ca-app-pub-\d{10,}/\d{6,}$');

  /// Config unit id for [format] if present and well-formed,
  /// otherwise [fallback] (the built-in id).
  String unitId(String format, String fallback) {
    final v = unitIds[format];
    return (v != null && _unitIdPattern.hasMatch(v)) ? v : fallback;
  }

  static bool _flag(Object? raw, bool fallback) =>
      raw is bool ? raw : fallback;

  static AdsConfig tryParse(Object? raw) {
    if (raw is! Map) return defaults;
    final mobile = raw['mobile'] is Map ? raw['mobile'] as Map : const {};
    final tv = raw['tv'] is Map ? raw['tv'] as Map : const {};
    final web = raw['web'] is Map ? raw['web'] as Map : const {};
    final ids = <String, String>{};
    final rawIds = mobile['unitIds'];
    if (rawIds is Map) {
      for (final e in rawIds.entries) {
        if (e.key is String && e.value is String) {
          ids[e.key as String] = (e.value as String).trim();
        }
      }
    }
    final schedule =
        mobile['schedule'] is Map ? mobile['schedule'] as Map : const {};
    final scheduleTimes =
        AdsScheduleLogic.sanitizeTimes(schedule['adTimesMinutes']);
    final publishers = <String, PublisherAdsConfig>{};
    final rawPublishers = raw['publishers'];
    if (rawPublishers is Map) {
      for (final e in rawPublishers.entries) {
        if (e.key is String) {
          publishers[e.key as String] =
              PublisherAdsConfig.tryParse(e.value);
        }
      }
    }
    return AdsConfig(
      publishers: publishers,
      mobileEnabled: _flag(mobile['enabled'], true),
      banner: _flag(mobile['banner'], true),
      native: _flag(mobile['native'], true),
      rewarded: _flag(mobile['rewarded'], true),
      rewardedInterstitial: _flag(mobile['rewardedInterstitial'], true),
      appOpen: _flag(mobile['appOpen'], true),
      unitIds: ids,
      tvEnabled: _flag(tv['enabled'], false),
      webEnabled: _flag(web['enabled'], false),
      scheduleEnabled: _flag(schedule['enabled'], false),
      scheduleAdTimesMinutes: scheduleTimes,
      scheduleMaxAdsPerSession: AdsScheduleLogic.sanitizeMax(
          schedule['maxAdsPerSession'], scheduleTimes.length),
    );
  }
}

class ServerConfig {
  /// Abdul lineup (2027-01-01): English 3 visible
  /// (VidLink / VidSrc.pk / Vidrift), Hindi 3 visible
  /// (Play4u / VidSrc.pk / Vidrift), baki backup.
  /// Player Change Server sheet mein takreeban 10 servers
  /// (Abdul plan 2027-01-01); us ke baad walay Backup Server.
  static int visibleCount({required bool hindi}) => 10;

  final int version;
  final List<ServerConfigEntry> servers;
  final BackendConfig backend;
  final AdsConfig ads;
  final List<ServerSlotConfig> slots;

  const ServerConfig({
    required this.version,
    required this.servers,
    this.backend = BackendConfig.defaults,
    this.ads = AdsConfig.defaults,
    this.slots = const [],
  });

  ServerConfigEntry? byId(String id) {
    for (final s in servers) {
      if (s.id == id) return s;
    }
    return null;
  }

  bool isVisible(String id) => byId(id)?.isVisible ?? false;

  /// Visible servers in display order for the mode.
  ///
  /// [adjustments] is the phone-local Phase 4 score (server id ->
  /// -25..+25). Sorting is tier-first (fixed visible / backups /
  /// pool). Visible tier ka number FIXED hai (dono language
  /// 1 Play4u, 2 VidSrc.pk, 3 Vidrift):
  /// health/score visible number nahi badalta, sirf backup/pool
  /// ke andar order badalta hai. Dead/unavailable visible server
  /// hide ho to agla backup us slot mein aa kar auto-fallback
  /// deta hai, lekin fixed priority kabhi nahi badalti.
  List<ServerConfigEntry> ordered({
    required bool hindi,
    Map<String, int> adjustments = const {},
  }) {
    final visible = servers.where((s) => s.isVisible).toList();
    int keyOf(ServerConfigEntry e) =>
        e.sortKey(hindi: hindi) +
        (adjustments[e.id] ?? 0).clamp(-25, 25);
    visible.sort((a, b) {
      // Abdul plan: selected language ki category pehle, dusri
      // category ke saare servers us ke baad search/backup mein.
      // Ek bhi server pool se bahar nahi, is liye movie jahan
      // mile wahi se chal sakti hai.
      final groupA = a.inCategory(hindi: hindi) ? 0 : 1;
      final groupB = b.inCategory(hindi: hindi) ? 0 : 1;
      if (groupA != groupB) return groupA.compareTo(groupB);
      if (groupA == 1) {
        // Dusri category apni category ke order mein aaye.
        final otherA = hindi ? a.orderEnglish : a.orderHindi;
        final otherB = hindi ? b.orderEnglish : b.orderHindi;
        final byOther = otherA.compareTo(otherB);
        if (byOther != 0) return byOther;
        return a.id.compareTo(b.id);
      }
      final byTier = a.tier(hindi: hindi).compareTo(b.tier(hindi: hindi));
      if (byTier != 0) return byTier;
      // Fixed visible lineup: raw order hi number hai.
      if (a.tier(hindi: hindi) == 0) {
        final rawA = hindi ? a.orderHindi : a.orderEnglish;
        final rawB = hindi ? b.orderHindi : b.orderEnglish;
        final byRaw = rawA.compareTo(rawB);
        if (byRaw != 0) return byRaw;
        return a.id.compareTo(b.id);
      }
      final cmp = keyOf(a).compareTo(keyOf(b));
      if (cmp != 0) return cmp;
      return a.id.compareTo(b.id);
    });
    return visible;
  }

  /// Built-in defaults, identical to the shipped servers.json, so the
  /// app behaves the same offline / before the first fetch lands.
  static const ServerConfig defaults = ServerConfig(
    version: 11,
    servers: [
      ServerConfigEntry(
        id: 'bingeapi',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 40,
        orderHindi: 200,
        movieUrlTemplate: 'https://bingeapi.st/embed/movie/{tmdb}',
        tvUrlTemplate: 'https://bingeapi.st/embed/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'play4u',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 210,
        orderHindi: 10,
        movieUrlTemplate: 'https://play4u.org/{imdb}',
        tvUrlTemplate: 'https://play4u.org/series/{imdb}/s-{season2}/ep-{episode2}',
      ),
      ServerConfigEntry(
        id: 'streamflix',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 50,
        orderHindi: 210,
        movieUrlTemplate: 'https://embed.streamflix.one/embed/movie/{tmdb}',
        tvUrlTemplate: 'https://embed.streamflix.one/embed/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'vumeto',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 210,
        orderHindi: 40,
        movieUrlTemplate: 'https://player.vumeto.live/embed/movie/{tmdb}',
        tvUrlTemplate: 'https://player.vumeto.live/embed/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'vidlink',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 10,
        orderHindi: 220,
        movieUrlTemplate: 'https://vidlink.pro/movie/{tmdb}?primaryColor=e50914',
        tvUrlTemplate: 'https://vidlink.pro/tv/{tmdb}/{season}/{episode}?primaryColor=e50914',
      ),
      ServerConfigEntry(
        id: 'vidrift',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 30,
        orderHindi: 30,
        movieUrlTemplate: 'https://embed.vidrift.net/embed/movie/{tmdb}',
      ),
      ServerConfigEntry(
        id: 'ollyembed',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 230,
        orderHindi: 45,
        movieUrlTemplate: 'https://ollyembed.pages.dev/movie/{tmdb}?server=06',
        tvUrlTemplate: 'https://ollyembed.pages.dev/tv/{tmdb}/{season}/{episode}?server=06',
      ),
      ServerConfigEntry(
        id: 'xpass',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 70,
        orderHindi: 230,
        movieUrlTemplate: 'https://play.xpass.top/e/movie/{tmdb}',
        tvUrlTemplate: 'https://play.xpass.top/e/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'beamcube',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 80,
        orderHindi: 240,
        movieUrlTemplate: 'https://embed.beamcube.top/embed/movie/{tmdb}',
        tvUrlTemplate: 'https://embed.beamcube.top/embed/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'vidsrc-pk',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 20,
        orderHindi: 20,
        movieUrlTemplate: 'https://embed.vidsrc.pk/movies/{tmdb}',
        tvUrlTemplate: 'https://embed.vidsrc.pk/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'flaxmovies',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 250,
        orderHindi: 60,
        movieUrlTemplate: 'https://flaxmovies.xyz/embed/movie/{tmdb}',
        tvUrlTemplate: 'https://flaxmovies.xyz/embed/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'vidfast',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 90,
        orderHindi: 250,
        movieUrlTemplate: 'https://player.vidfast.vc/movie/{tmdb}',
        tvUrlTemplate: 'https://player.vidfast.vc/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'apiplayer',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 260,
        orderHindi: 70,
        movieUrlTemplate: 'https://apiplayer.ru/embed/movie/{tmdb}',
        tvUrlTemplate: 'https://apiplayer.ru/embed/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'hexa',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 100,
        orderHindi: 260,
        movieUrlTemplate: 'https://hexa.su/watch/movie/{tmdb}',
        tvUrlTemplate: 'https://hexa.su/watch/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'cinemaos',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 110,
        orderHindi: 270,
        movieUrlTemplate: 'https://cinemaos.tech/player/{tmdb}',
        tvUrlTemplate: 'https://cinemaos.tech/player/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'nxsha',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 270,
        orderHindi: 80,
        movieUrlTemplate: 'https://web.nxsha.app/embed/movie/{tmdb}',
        tvUrlTemplate: 'https://web.nxsha.app/embed/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'vidmeth',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 120,
        orderHindi: 280,
        movieUrlTemplate: 'https://vidmeth.pro/embed/movie/{tmdb}',
        tvUrlTemplate: 'https://vidmeth.pro/embed/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'zxcstream',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 280,
        orderHindi: 90,
        movieUrlTemplate: 'https://zxcstream.cc/player/movie/{tmdb}',
        tvUrlTemplate: 'https://zxcstream.cc/player/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'vidly',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 130,
        orderHindi: 290,
        movieUrlTemplate: 'https://vidly.pro/movie/{tmdb}',
        tvUrlTemplate: 'https://vidly.pro/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: '2embed',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        enabled: false,
        orderEnglish: 110,
        orderHindi: 110,
        movieUrlTemplate: 'https://www.2embed.cc/embed/{tmdb}',
        tvUrlTemplate: 'https://www.2embed.cc/embedtv/{tmdb}?s={season}&e={episode}',
      ),
      ServerConfigEntry(
        id: 'embedmaster',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        status: 'slow',
        orderEnglish: 115,
        orderHindi: 115,
        movieUrlTemplate: 'https://embedmaster.link/movie/{tmdb}',
        tvUrlTemplate: 'https://embedmaster.link/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'hdhub4u',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'provider',
        orderEnglish: 320,
        orderHindi: 120,
        quality: 'Hindi Watch Online',
      ),
      ServerConfigEntry(
        id: 'moviebox',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'provider',
        orderEnglish: 125,
        orderHindi: 125,
        quality: 'Auto',
      ),
      ServerConfigEntry(
        id: 'multiembed',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        enabled: false,
        status: 'slow',
        orderEnglish: 130,
        orderHindi: 130,
        movieUrlTemplate: 'https://multiembed.mov/?video_id={tmdb}&tmdb=1',
        tvUrlTemplate: 'https://multiembed.mov/?video_id={tmdb}&tmdb=1&s={season}&e={episode}',
      ),
      ServerConfigEntry(
        id: 'netmirror',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'provider',
        orderEnglish: 335,
        orderHindi: 135,
      ),
      ServerConfigEntry(
        id: 'screenscape',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 340,
        orderHindi: 140,
        movieUrlTemplate: 'https://screenscape.me/embed?type=movie&imdb={imdb}',
        tvUrlTemplate: 'https://screenscape.me/embed?type=tv&imdb={imdb}&s={season}&e={episode}',
      ),
      ServerConfigEntry(
        id: 'smashy',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        status: 'dead',
        orderEnglish: 145,
        orderHindi: 145,
        movieUrlTemplate: 'https://embed.smashystream.com/movie/{tmdb}',
        tvUrlTemplate: 'https://embed.smashystream.com/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'vidcore',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 150,
        orderHindi: 150,
        movieUrlTemplate: 'https://vidcore.to/movie/{tmdb}',
        tvUrlTemplate: 'https://vidcore.to/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'videasy',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 155,
        orderHindi: 355,
        movieUrlTemplate: 'https://player.videasy.org/movie/{tmdb}',
        tvUrlTemplate: 'https://player.videasy.org/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'vidsrc-buzz',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        enabled: false,
        orderEnglish: 160,
        orderHindi: 160,
        movieUrlTemplate: 'https://vidsrc.buzz/embed/movie/{tmdb}',
        tvUrlTemplate: 'https://vidsrc.buzz/embed/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'vidsrc-cc',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        enabled: false,
        orderEnglish: 165,
        orderHindi: 165,
        movieUrlTemplate: 'https://vidsrc.cc/v2/embed/movie/{tmdb}',
        tvUrlTemplate: 'https://vidsrc.cc/v2/embed/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'vidsrc-pm',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        status: 'dead',
        orderEnglish: 170,
        orderHindi: 170,
        movieUrlTemplate: 'https://vidsrc.pm/embed/movie/{tmdb}',
        tvUrlTemplate: 'https://vidsrc.pm/embed/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'vidsrc-sh',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 175,
        orderHindi: 375,
        movieUrlTemplate: 'https://vidsrc.sh/embed/movie/{tmdb}',
        tvUrlTemplate: 'https://vidsrc.sh/embed/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'viduki1',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        status: 'dead',
        orderEnglish: 180,
        orderHindi: 180,
        movieUrlTemplate: 'https://www.viduki.net/1/movie/{tmdb}',
        tvUrlTemplate: 'https://www.viduki.net/1/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'viduki2',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        status: 'dead',
        orderEnglish: 185,
        orderHindi: 185,
        movieUrlTemplate: 'https://www.viduki.net/2/movie/{tmdb}',
        tvUrlTemplate: 'https://www.viduki.net/2/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'vidup',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        orderEnglish: 190,
        orderHindi: 190,
        movieUrlTemplate: 'https://vidup.to/movie/{tmdb}',
        tvUrlTemplate: 'https://vidup.to/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'vidzee',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        enabled: false,
        orderEnglish: 195,
        orderHindi: 195,
        movieUrlTemplate: 'https://player.vidzee.wtf/embed/movie/{tmdb}',
        tvUrlTemplate: 'https://player.vidzee.wtf/embed/tv/{tmdb}/{season}/{episode}',
      ),
      ServerConfigEntry(
        id: 'xxiku',
        label: 'HD Server',
        labelHindi: 'HD Hindi Server',
        kind: 'embed',
        enabled: false,
        orderEnglish: 200,
        orderHindi: 200,
        movieUrlTemplate: 'https://player.xxiku.com/embed/movie/{tmdb}',
        tvUrlTemplate: 'https://player.xxiku.com/embed/tv/{tmdb}/{season}/{episode}',
      ),
    ],
  );

  /// Whether a cached config may still be used (finding 57): it must
  /// carry a save timestamp no older than [maxAge], have been saved
  /// by this app version, and not predate the built-in defaults'
  /// config version. Legacy caches without metadata are rejected so
  /// an app update's new defaults are never overridden forever by a
  /// cache of unknown age. Pure for tool tests.
  static bool isCacheUsable({
    required int cachedVersion,
    required int? savedAtMs,
    required int? savedAppVersionCode,
    required int currentAppVersionCode,
    required int nowMs,
    Duration maxAge = const Duration(days: 7),
  }) {
    if (cachedVersion < defaults.version) return false;
    if (savedAtMs == null || savedAppVersionCode == null) return false;
    if (savedAppVersionCode != currentAppVersionCode) return false;
    final ageMs = nowMs - savedAtMs;
    if (ageMs < 0) return false;
    return ageMs <= maxAge.inMilliseconds;
  }

  static ServerConfig? tryParse(String raw) {
    try {
      final decoded = json.decode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final rawServers = decoded['servers'];
      if (rawServers is! List || rawServers.isEmpty) return null;
      final version = decoded['version'] is num
          ? (decoded['version'] as num).toInt()
          : 1;
      // Soft string parse: a wrong-typed field (e.g. label: 123 from
      // a hand edit) falls back instead of throwing away every good
      // entry in the file (finding 56).
      String? softString(Object? value) => value is String ? value : null;
      final seen = <String>{};
      final entries = <ServerConfigEntry>[];
      for (final item in rawServers) {
        // Per-entry guard: one bad entry is skipped, the rest parse.
        try {
          if (item is! Map) continue;
          final map = item.map((k, v) => MapEntry(k.toString(), v));
          final id = softString(map['id'])?.trim().toLowerCase() ?? ''; // Finding 205
          if (id.isEmpty || !seen.add(id)) continue;
          final fallback = defaults.byId(id);
          var kind =
              softString(map['kind'])?.trim().toLowerCase() ?? fallback?.kind ?? 'embed';
          if (kind != 'embed' && kind != 'provider') {
            if (fallback == null) continue;
            kind = fallback.kind;
          }
          final movieTemplate =
              softString(map['movieUrlTemplate']) ??
              fallback?.movieUrlTemplate;
          final tvTemplate =
              softString(map['tvUrlTemplate']) ?? fallback?.tvUrlTemplate;
          // Unknown provider: no resolver in app, cannot ever play.
          if (fallback == null && kind != 'embed') continue;
          // Unknown embed without any template: nothing to open.
          if (fallback == null &&
              (movieTemplate == null || movieTemplate.isEmpty) &&
              (tvTemplate == null || tvTemplate.isEmpty)) {
            continue;
          }
          int orderValue(String key, int? fallbackValue) {
            final v = map[key];
            if (v is num) return v.toInt();
            return fallbackValue ?? 50;
          }

          final statusRaw =
              (softString(map['status']) ?? fallback?.status ?? 'alive')
                  .trim()
                  .toLowerCase();
          final labelRaw = softString(map['label'])?.trim();
          entries.add(
            ServerConfigEntry(
              id: id,
              label: (labelRaw != null && labelRaw.isNotEmpty)
                  ? labelRaw
                  : (fallback?.label ?? id),
              labelHindi:
                  softString(map['labelHindi']) ?? fallback?.labelHindi,
              kind: kind,
              languages: () {
                final raw = map['languages'];
                if (raw is List) {
                  final langs = raw
                      .whereType<String>()
                      .map((e) => e.trim().toLowerCase())
                      .where((e) => e == 'hindi' || e == 'english')
                      .toSet()
                      .toList();
                  if (langs.isNotEmpty) return langs;
                }
                return fallback?.languages ?? const <String>[];
              }(),
              enabled: map['enabled'] is bool
                  ? map['enabled'] as bool
                  : (fallback?.enabled ?? true),
              status: const {'alive', 'slow', 'dead'}.contains(statusRaw)
                  ? statusRaw
                  : (fallback?.status ?? 'dead'),
              orderEnglish: orderValue('orderEnglish', fallback?.orderEnglish),
              orderHindi: orderValue('orderHindi', fallback?.orderHindi),
              // A12: a blanket '1080p HD' config claim is not proof
              // for this title; show Auto until a source proves it.
              quality: () {
                final q =
                    softString(map['quality']) ?? fallback?.quality ?? 'Auto';
                return q.trim().toLowerCase() == '1080p hd' ? 'Auto' : q;
              }(),
              movieUrlTemplate: movieTemplate,
              tvUrlTemplate: tvTemplate,
              notes: softString(map['notes']),
              lastLatencyMs: map['lastLatencyMs'] is num
                  ? (map['lastLatencyMs'] as num).toInt().clamp(0, 120000)
                  : fallback?.lastLatencyMs,
              consecutiveFailures: map['consecutiveFailures'] is num
                  ? (map['consecutiveFailures'] as num).toInt().clamp(0, 99)
                  : (fallback?.consecutiveFailures ?? 0),
              consecutiveSlow: map['consecutiveSlow'] is num
                  ? (map['consecutiveSlow'] as num).toInt().clamp(0, 99)
                  : (fallback?.consecutiveSlow ?? 0),
              consecutiveInconclusive:
                  map['consecutiveInconclusive'] is num
                  ? (map['consecutiveInconclusive'] as num)
                        .toInt()
                        .clamp(0, 99)
                  : (fallback?.consecutiveInconclusive ?? 0),
              lastChecked:
                  softString(map['lastChecked']) ?? fallback?.lastChecked,
              healthNote:
                  softString(map['healthNote']) ?? fallback?.healthNote,
            ),
          );
        } catch (_) {
          continue;
        }
      }
      // Generic top-10 slots: enabled + valid slot normal server ban
      // kar merge hota hai; disabled/khali/ghalat slot skip,
      // existing servers aur backup bilkul preserve.
      final slots = ServerSlotConfig.tryParseList(decoded['slots']);
      for (final slot in slots) {
        final entry = slot.toEntry();
        if (entry != null && seen.add(entry.id)) entries.add(entry);
      }
      if (entries.isEmpty) return null;
      // A config that hides every server it lists would empty the
      // list; treat it as invalid and keep defaults instead. Checked
      // before backfill so an explicit hide-all cannot be undone by
      // resurrecting omitted defaults.
      if (!entries.any((e) => e.isVisible)) return null;
      // Backfill omitted known ids from defaults (finding 56): a
      // partial file (health-bot truncation, manual edit keeping
      // only 2-3 entries) must not delete the remaining known
      // servers. Only an explicit enabled=false / status=dead
      // entry hides a known server.
      final presentIds = entries.map((e) => e.id).toSet();
      for (final known in defaults.servers) {
        if (!presentIds.contains(known.id)) entries.add(known);
      }
      return ServerConfig(
        version: version,
        servers: entries,
        backend: BackendConfig.tryParse(decoded['backend']),
        ads: AdsConfig.tryParse(decoded['ads']),
        slots: slots,
      );
    } catch (_) {
      return null;
    }
  }
}
