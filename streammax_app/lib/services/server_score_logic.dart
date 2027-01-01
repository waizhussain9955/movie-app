import 'dart:convert';
import 'dart:math' as math;

/// Phase 4 local server score (pure Dart, no Flutter imports, so
/// tool/server_score_test.dart can run it standalone).
///
/// The phone itself records what really happened on THIS device:
/// playback success, definite failure, heavy blocked ads, and slow
/// starts, per server + language + region + device class. Ranking
/// uses a small bounded adjustment (see [adjustmentFor]) inside the
/// existing tier lock, so a backup can never jump the visible 5 on
/// score alone, but a repeatedly failing visible server sinks below
/// the next visible server and a proven one rises.
///
/// Failure memory + dobara mauqa (second chance):
/// - A fresh failure adds a temporary extra demotion for 6 hours.
/// - All evidence decays with a 30-day half-life and is dropped
///   after 90 days, so a server that recovers climbs back by itself.
/// - A success clears the fresh-failure demotion immediately.
enum ServerScoreEvent { success, fail, ads, slow, timeout }

class ServerScoreBucket {
  int success;
  int fail;
  int ads;
  int slow;
  int timeout;
  int lastAtMs;
  int lastSuccessAtMs;
  int lastFailAtMs;
  int startMsTotal;
  int startSamples;

  ServerScoreBucket({
    this.success = 0,
    this.fail = 0,
    this.ads = 0,
    this.slow = 0,
    this.timeout = 0,
    this.lastAtMs = 0,
    this.lastSuccessAtMs = 0,
    this.lastFailAtMs = 0,
    this.startMsTotal = 0,
    this.startSamples = 0,
  });

  int get total => success + fail + ads + slow + timeout;

  /// Average time to first frame (ms), null until a success
  /// with a measured start exists.
  double? get averageStartMs =>
      startSamples <= 0 ? null : startMsTotal / startSamples;

  /// Success share of decisive outcomes (0..1). Slow/ads are
  /// quality signals, not reliability verdicts.
  double get reliability {
    final decisive = success + fail + timeout;
    return decisive <= 0 ? 0.5 : success / decisive;
  }

  Map<String, Object?> toJson() => {
        's': success,
        'f': fail,
        'a': ads,
        'w': slow,
        't': timeout,
        'last': lastAtMs,
        'lastOk': lastSuccessAtMs,
        'lastFail': lastFailAtMs,
        'startTotal': startMsTotal,
        'startN': startSamples,
      };

  static ServerScoreBucket? fromJson(Object? raw, {int? nowMs}) {
    if (raw is! Map) return null;
    // B11: stored evidence is untrusted (old build / corrupt prefs):
    // clamp every count and timestamp so one huge/negative/future
    // value cannot pin a server forever or break the ranking math.
    int v(String k, int max) {
      final n = raw[k];
      if (n is! num || !n.isFinite) return 0;
      return n.toInt().clamp(0, max);
    }

    final timeCap = nowMs == null
        ? 4102444800000 // 2100-01-01, sanity ceiling without a clock
        : nowMs + 5 * 60 * 1000; // small clock-skew allowance
    int ts(String k) => v(k, timeCap);
    final startSamples = v('startN', 1000);
    final b = ServerScoreBucket(
      success: v('s', 1000),
      fail: v('f', 1000),
      ads: v('a', 1000),
      slow: v('w', 1000),
      timeout: v('t', 1000),
      lastAtMs: ts('last'),
      lastSuccessAtMs: ts('lastOk'),
      lastFailAtMs: ts('lastFail'),
      // Each sample was <120s when recorded; total cannot exceed that.
      startMsTotal: v('startTotal', startSamples * 120000),
      startSamples: startSamples,
    );
    if (b.total <= 0 || b.lastAtMs <= 0) return null;
    return b;
  }
}

class ServerScoreLogic {
  // Order gaps between ranked servers are 10 points, so a cap
  // of 9 could NEVER demote a failing Server 1 below Server 2
  // (Abdul, 2026-12-30: band wala bar bar Server 1 aa raha tha).
  // 25 sinks a repeatedly failing server 2+ slots inside its
  // tier; tier lock still stops backups jumping the visible 5.
  static const int maxAdjustment = 25;
  static const double minSamples = 3;
  static const int decayHalfLifeDays = 30;
  static const int dropAfterDays = 90;
  static const int freshFailHours = 6;
  static const int maxBuckets = 200;

  /// Bucket key: server|lang|region|device, e.g.
  /// `vidlink|en|PK|phone`, `play4u|hi|PK|tv`.
  static String key({
    required String serverId,
    required bool hindi,
    required String region,
    required String device,
  }) =>
      '$serverId|${hindi ? 'hi' : 'en'}|${_clean(region)}|${_clean(device)}';

  static String _clean(String s) {
    final t = s.trim().toUpperCase();
    return t.isEmpty ? 'UNKNOWN' : t.replaceAll('|', '_');
  }

  static void record(
    Map<String, ServerScoreBucket> buckets, {
    required String serverId,
    required bool hindi,
    required String region,
    required String device,
    required ServerScoreEvent event,
    required int nowMs,
    int? startMs,
  }) {
    if (serverId.isEmpty) return;
    final k = key(
        serverId: serverId, hindi: hindi, region: region, device: device);
    final b = buckets.putIfAbsent(k, ServerScoreBucket.new);
    // B4: counts are capped evidence, not an ever-growing debt:
    // past the cap a server must be judged by recent outcomes.
    const cap = 50;
    switch (event) {
      case ServerScoreEvent.success:
        if (b.success < cap) b.success++;
        b.lastSuccessAtMs = nowMs;
        if (startMs != null &&
            startMs >= 0 &&
            startMs < 120000 &&
            b.startSamples < 1000) {
          b.startMsTotal += startMs;
          b.startSamples++;
        }
      case ServerScoreEvent.fail:
        if (b.fail < cap) b.fail++;
        b.lastFailAtMs = nowMs;
      case ServerScoreEvent.ads:
        if (b.ads < cap) b.ads++;
      case ServerScoreEvent.slow:
        if (b.slow < cap) b.slow++;
      case ServerScoreEvent.timeout:
        if (b.timeout < cap) b.timeout++;
        b.lastFailAtMs = nowMs;
    }
    b.lastAtMs = nowMs;
    prune(buckets, nowMs);
  }

  /// Drop evidence older than [dropAfterDays] and cap bucket count
  /// (oldest first), so prefs can never grow without bound.
  static void prune(Map<String, ServerScoreBucket> buckets, int nowMs) {
    final cutoff = nowMs - dropAfterDays * 24 * 60 * 60 * 1000;
    buckets.removeWhere((_, b) => b.lastAtMs <= cutoff);
    if (buckets.length > maxBuckets) {
      final keys = buckets.keys.toList()
        ..sort((a, b) => buckets[a]!.lastAtMs.compareTo(buckets[b]!.lastAtMs));
      for (final k in keys.take(buckets.length - maxBuckets)) {
        buckets.remove(k);
      }
    }
  }

  static double _decay(int lastAtMs, int nowMs) {
    final ageDays = (nowMs - lastAtMs) / (24 * 60 * 60 * 1000);
    if (ageDays <= 0) return 1;
    return math.pow(0.5, ageDays / decayHalfLifeDays).toDouble();
  }

  /// Bounded ranking adjustment for one server in one language.
  /// Negative = earlier, positive = later. Exact region+device
  /// evidence counts double; other regions/devices on this phone
  /// count half, so travel / a second form factor still helps but
  /// never outweighs local proof. Fewer than [minSamples] weighted
  /// events = no adjustment (one bad network moment moves nothing).
  static int adjustmentFor(
    Map<String, ServerScoreBucket> buckets, {
    required String serverId,
    required bool hindi,
    required String region,
    required String device,
    required int nowMs,
  }) {
    final lang = hindi ? 'hi' : 'en';
    final exactKey = key(
        serverId: serverId, hindi: hindi, region: region, device: device);
    var weightedTotal = 0.0;
    var weightedBad = 0.0;
    var freshFail = false;
    buckets.forEach((k, b) {
      final parts = k.split('|');
      if (parts.length != 4 || parts[0] != serverId || parts[1] != lang) {
        return;
      }
      final ageMs = nowMs - b.lastAtMs;
      if (ageMs > dropAfterDays * 24 * 60 * 60 * 1000) return;
      final baseWeight = k == exactKey ? 2.0 : 0.5;
      final weight = baseWeight * _decay(b.lastAtMs, nowMs);
      // B4: fail evidence decays from the last FAIL (not from
      // lastAtMs, which any later event refreshed) and its count
      // is capped, so old failures fade instead of pinning a
      // recovered server at the bottom forever.
      final failWeight = baseWeight *
          (b.lastFailAtMs > 0
              ? _decay(b.lastFailAtMs, nowMs)
              : _decay(b.lastAtMs, nowMs));
      final effectiveFail = math.min(b.fail, 20).toDouble();
      final effectiveAds = math.min(b.ads, 20).toDouble();
      final effectiveSlow = math.min(b.slow, 20).toDouble();
      final effectiveTimeout = math.min(b.timeout, 20).toDouble();
      // Finding 228: old successes used to count at full weight
      // forever because lastAtMs refreshed on every fail. Success
      // evidence now decays from the last success (7-day
      // half-life) and is capped, so a server that died after a
      // good run still sinks promptly.
      final successAgeDays = b.lastSuccessAtMs > 0
          ? (nowMs - b.lastSuccessAtMs) / (24 * 60 * 60 * 1000)
          : 999.0;
      final successDecay = successAgeDays <= 0
          ? 1.0
          : math.pow(0.5, successAgeDays / 7).toDouble();
      final effectiveSuccess =
          math.min(b.success, 20) * successDecay;
      // Time-to-first-frame: a proven server that starts in
      // ~2s ranks ahead of one that needs ~15s, even with the
      // same success count. Bounded so one slow network day
      // cannot bury a reliable server.
      final avgStart = b.averageStartMs;
      final startPenalty = avgStart == null
          ? 0.0
          : ((avgStart - 3000) / 12000).clamp(0.0, 1.0) * 0.8;
      weightedTotal += effectiveFail * failWeight +
          effectiveTimeout * failWeight +
          (effectiveAds + effectiveSlow) * weight +
          effectiveSuccess * baseWeight;
      weightedBad += effectiveFail * 2.0 * failWeight +
          effectiveTimeout * 1.6 * failWeight +
          (effectiveAds * 0.7 + effectiveSlow * 1.0) * weight +
          startPenalty * weight -
          effectiveSuccess * 1.2 * baseWeight;
      // B5: the fresh-fail demotion is exact-bucket only (same
      // language + region + device). A fail on another device /
      // region is evidence, not an instant demotion here.
      if (k == exactKey &&
          b.lastFailAtMs > b.lastSuccessAtMs &&
          nowMs - b.lastFailAtMs <
              freshFailHours * 60 * 60 * 1000 &&
          nowMs >= b.lastFailAtMs) {
        freshFail = true;
      }
    });
    if (weightedTotal < minSamples) {
      // Even without enough samples, a fail in the last 6 hours
      // pushes the server a little back; it recovers on its own
      // after that window (dobara mauqa) or instantly on success.
      return freshFail ? 15 : 0; // fresh fail = peeche, foran
    }
    var adj = (weightedBad / weightedTotal * maxAdjustment).round();
    if (freshFail) adj += 3;
    return adj.clamp(-maxAdjustment, maxAdjustment);
  }

  /// Adjustments for every server with evidence in this language.
  static Map<String, int> adjustments(
    Map<String, ServerScoreBucket> buckets, {
    required bool hindi,
    required String region,
    required String device,
    required int nowMs,
  }) {
    final lang = hindi ? 'hi' : 'en';
    final ids = <String>{};
    for (final k in buckets.keys) {
      final parts = k.split('|');
      if (parts.length == 4 && parts[1] == lang) ids.add(parts[0]);
    }
    final out = <String, int>{};
    for (final id in ids) {
      final adj = adjustmentFor(buckets,
          serverId: id,
          hindi: hindi,
          region: region,
          device: device,
          nowMs: nowMs);
      if (adj != 0) out[id] = adj;
    }
    return out;
  }

  static String encode(Map<String, ServerScoreBucket> buckets, int nowMs) {
    prune(buckets, nowMs);
    return jsonEncode({
      'v': 1,
      'buckets': buckets.map((k, b) => MapEntry(k, b.toJson())),
    });
  }

  static Map<String, ServerScoreBucket> decode(String? raw, int nowMs) {
    final out = <String, ServerScoreBucket>{};
    if (raw == null || raw.isEmpty) return out;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return out;
      if (decoded['v'] != 1) return out; // unknown format: start clean
      final rawBuckets = decoded['buckets'];
      if (rawBuckets is! Map) return out;
      rawBuckets.forEach((k, v) {
        if (k is! String) return;
        final b = ServerScoreBucket.fromJson(v, nowMs: nowMs);
        if (b != null) out[k] = b;
      });
    } catch (_) {
      return <String, ServerScoreBucket>{};
    }
    prune(out, nowMs);
    return out;
  }

  /// Anonymous report payload for the Workers /report endpoint.
  /// No title, no user id, no device id: server + language +
  /// region + device class + event only, so reports can never
  /// identify what a person watched.
  static Map<String, Object?> reportPayload({
    required String serverId,
    required bool hindi,
    required String region,
    required String device,
    required ServerScoreEvent event,
    required int nowMs,
    int? startMs,
  }) =>
      {
        'v': 1,
        'server': serverId,
        'lang': hindi ? 'hi' : 'en',
        'region': _clean(region),
        'device': _clean(device).toLowerCase(),
        'event': event.name,
        if (startMs != null && startMs >= 0 && startMs < 120000)
          'startMs': startMs,
        'ts': nowMs,
      };
}
