import 'dart:convert';

/// Pure logic for per-title server failure memory (no Flutter imports,
/// so tool/server_failure_memory_test.dart can run it standalone).
///
/// A server that definitely fails for one title (not-found page, dummy
/// notice, player error, audio-only stream) is hidden for that title
/// until the entry expires, instead of showing again next open like
/// nothing happened. Other titles are unaffected.
class ServerFailureMemoryLogic {
  /// B9: hard cap everywhere (decode, record, encode), not only
  /// on decode — a long session must not grow prefs without bound.
  static const int maxEntries = 500;
  static const int formatVersion = 2;

  static void _cap(Map<String, int> entries) {
    if (entries.length <= maxEntries) return;
    final sorted = entries.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    for (final e in sorted.take(entries.length - maxEntries)) {
      entries.remove(e.key);
    }
  }

  static String key({
    required String mediaType,
    required int tmdbId,
    required int season,
    required int episode,
    required String configId,
    // Language mode + server-config version (Finding 41): a
    // failure recorded in Hindi mode must not hide the server in
    // English mode, and a servers.json fix/revive (version bump)
    // must end old per-title bans instead of waiting out 7 days.
    // Empty scope keeps the legacy key for old callers/tests.
    String scope = '',
  }) =>
      scope.isEmpty
          ? '$mediaType|$tmdbId|$season|$episode|$configId'
          : '$mediaType|$tmdbId|$season|$episode|$configId|$scope';

  /// Decode the persisted JSON map of key -> expiry epoch millis,
  /// dropping expired or malformed entries. Never throws.
  static Map<String, int> decode(String? raw, int nowMs) {
    final out = <String, int>{};
    if (raw == null || raw.isEmpty) return out;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return out;
      // B9: versioned format {'v':2,'entries':{...}}; the legacy
      // bare map (v1, no version key) still decodes so existing
      // bans survive the upgrade. Unknown versions start clean.
      final Map<dynamic, dynamic> rawEntries;
      if (decoded.containsKey('v')) {
        if (decoded['v'] != formatVersion) return out;
        final inner = decoded['entries'];
        if (inner is! Map) return out;
        rawEntries = inner;
      } else {
        rawEntries = decoded;
      }
      final maxExpiry = nowMs + 14 * 24 * 60 * 60 * 1000;
      rawEntries.forEach((k, v) {
        if (k is String && v is num && v.toInt() > nowMs) {
          out[k] = v.toInt() > maxExpiry ? maxExpiry : v.toInt();
        }
      });
      _cap(out); // earliest expiry dropped first
    } catch (_) {
      return <String, int>{};
    }
    return out;
  }

  static String encode(Map<String, int> entries, int nowMs) {
    final live = <String, int>{};
    entries.forEach((k, v) {
      if (v > nowMs) live[k] = v;
    });
    _cap(live);
    return jsonEncode({'v': formatVersion, 'entries': live});
  }

  static bool isFailed(
    Map<String, int> entries, {
    required String mediaType,
    required int tmdbId,
    required int season,
    required int episode,
    required String? configId,
    required int nowMs,
    String scope = '',
  }) {
    if (configId == null || configId.isEmpty) return false;
    final expiry = entries[key(
      mediaType: mediaType,
      tmdbId: tmdbId,
      season: season,
      episode: episode,
      configId: configId,
      scope: scope,
    )];
    return expiry != null && expiry > nowMs;
  }

  /// Soft failure: expiry within ~25h. Plain watchdog timeouts
  /// were recorded for 1 day; definite failures (wrong movie,
  /// not-found, audio-only) for 7-14 days. A soft entry is
  /// most likely "slow network that day", so when EVERY
  /// server for an episode is soft-banned the pool must not
  /// go empty (FROM S1E1 Hindi unavailable, 2026-12-31):
  /// soft servers return as last resort, definite bans stay.
  static bool isFailedSoft(
    Map<String, int> entries, {
    required String mediaType,
    required int tmdbId,
    required int season,
    required int episode,
    required String? configId,
    required int nowMs,
    String scope = '',
  }) {
    if (configId == null || configId.isEmpty) return false;
    final expiry = entries[key(
      mediaType: mediaType,
      tmdbId: tmdbId,
      season: season,
      episode: episode,
      configId: configId,
      scope: scope,
    )];
    return expiry != null &&
        expiry > nowMs &&
        expiry - nowMs <= 25 * 60 * 60 * 1000;
  }

  static void record(
    Map<String, int> entries, {
    required String mediaType,
    required int tmdbId,
    required int season,
    required int episode,
    required String? configId,
    required int nowMs,
    int days = 7,
    String scope = '',
  }) {
    if (configId == null || configId.isEmpty) return;
    entries[key(
      mediaType: mediaType,
      tmdbId: tmdbId,
      season: season,
      episode: episode,
      configId: configId,
      scope: scope,
    )] = nowMs +
        (days < 1 ? 1 : days > 14 ? 14 : days) * 24 * 60 * 60 * 1000;
    _cap(entries);
  }

  static void clear(
    Map<String, int> entries, {
    required String mediaType,
    required int tmdbId,
    required int season,
    required int episode,
    required String? configId,
    String scope = '',
  }) {
    if (configId == null || configId.isEmpty) return;
    entries.remove(key(
      mediaType: mediaType,
      tmdbId: tmdbId,
      season: season,
      episode: episode,
      configId: configId,
      scope: scope,
    ));
  }
}
