/// Pure schedule logic (Abdul 2027-01-01): scheduled full-screen
/// ads at fixed minutes after app start, capped per session.
class AdsScheduleLogic {
  static bool isDue({
    required bool enabled,
    required List<int> adTimesMinutes,
    required int maxAdsPerSession,
    required int shownThisSession,
    required Duration elapsed,
  }) {
    if (!enabled || maxAdsPerSession <= 0) return false;
    if (shownThisSession >= maxAdsPerSession) return false;
    if (shownThisSession >= adTimesMinutes.length) return false;
    final dueAt = adTimesMinutes[shownThisSession];
    return elapsed >= Duration(minutes: dueAt);
  }

  static List<int> sanitizeTimes(Object? raw) {
    if (raw is! List) return const [20, 70];
    final times = <int>[];
    for (final v in raw) {
      final n = v is num ? v.toInt() : int.tryParse('$v');
      if (n != null && n > 0 && n <= 24 * 60 && !times.contains(n)) {
        times.add(n);
      }
    }
    times.sort();
    return times.isEmpty ? const [20, 70] : times;
  }

  static int sanitizeMax(Object? raw, int fallback) {
    final n = raw is num ? raw.toInt() : int.tryParse('$raw');
    if (n == null) return fallback;
    return n.clamp(0, 20).toInt();
  }
}
