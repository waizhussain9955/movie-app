import 'package:shared_preferences/shared_preferences.dart';

import 'server_failure_memory_logic.dart';

/// Persisted per-title server failure memory.
///
/// When a server definitely fails for a title, it is hidden for that
/// title for [defaultDays] days (1 day for a plain timeout, which can
/// be the network, not the server). A successful playback clears the
/// entry immediately, so a recovered server comes back at once.
class ServerFailureMemory {
  static const String _prefsKey = 'server_failure_memory_v1';
  static const int defaultDays = 7;

  static Map<String, int> _entries = <String, int>{};
  static bool _loaded = false;
  static Future<void>? _loading;
  // Finding 124: mutations queue behind load; a failed load never
  // persists (it would wipe disk entries) and stays retryable.
  static Future<void> _queue = Future<void>.value();

  static int get _nowMs => DateTime.now().millisecondsSinceEpoch;

  static Future<void> ensureLoaded() {
    if (_loaded) return Future<void>.value();
    return _loading ??= () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        _entries =
            ServerFailureMemoryLogic.decode(prefs.getString(_prefsKey), _nowMs);
        _loaded = true;
      } catch (_) {
        _loading = null; // retry on next call; do not wipe disk
      }
    }();
  }

  static bool isFailed({
    required String mediaType,
    required int tmdbId,
    required int season,
    required int episode,
    required String? configId,
    String scope = '',
  }) =>
      ServerFailureMemoryLogic.isFailed(
        _entries,
        mediaType: mediaType,
        tmdbId: tmdbId,
        season: season,
        episode: episode,
        configId: configId,
        nowMs: _nowMs,
        scope: scope,
      );

  static Future<void> _persist() async {
    if (!_loaded) return; // Finding 124
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _prefsKey,
        ServerFailureMemoryLogic.encode(_entries, _nowMs),
      );
    } catch (_) {}
  }

  // Sweep1: one failed queue task must not poison the chain
  // (every later record/clear would silently never run).
  static void _enqueue(Future<void> Function() task) {
    _queue = _queue.then((_) => task()).catchError((_) {});
  }

  static bool isFailedSoft({
    required String mediaType,
    required int tmdbId,
    required int season,
    required int episode,
    required String? configId,
    String scope = '',
  }) =>
      ServerFailureMemoryLogic.isFailedSoft(
        _entries,
        mediaType: mediaType,
        tmdbId: tmdbId,
        season: season,
        episode: episode,
        configId: configId,
        nowMs: _nowMs,
        scope: scope,
      );

  static void recordFailure({
    required String mediaType,
    required int tmdbId,
    required int season,
    required int episode,
    required String? configId,
    int days = defaultDays,
    String scope = '',
  }) {
    _enqueue(() async {
      await ensureLoaded();
      if (!_loaded) return;
      ServerFailureMemoryLogic.record(
      _entries,
      mediaType: mediaType,
      tmdbId: tmdbId,
      season: season,
      episode: episode,
      configId: configId,
      nowMs: _nowMs,
      days: days,
        scope: scope,
      );
      await _persist();
    });
  }

  static void clearFailure({
    required String mediaType,
    required int tmdbId,
    required int season,
    required int episode,
    required String? configId,
    String scope = '',
  }) {
    _enqueue(() async {
      await ensureLoaded();
      if (!_loaded) return;
      final before = _entries.length;
      ServerFailureMemoryLogic.clear(
      _entries,
      mediaType: mediaType,
      tmdbId: tmdbId,
      season: season,
      episode: episode,
      configId: configId,
        scope: scope,
      );
      if (_entries.length != before) await _persist();
    });
  }
}
