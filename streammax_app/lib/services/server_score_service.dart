import 'dart:async';
import 'dart:convert';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'server_config_service.dart';
import 'server_score_logic.dart';

/// Phase 4: phone-local server score + anonymous report queue.
///
/// - Every playback outcome (success / fail / heavy ads / slow
///   start) is recorded on-device, bucketed by server + language +
///   region + device class, and feeds ranking via [adjustments].
/// - The same event is queued as an anonymous report (no title,
///   no user/device id). Reports are only sent when a Workers URL
///   is configured in servers.json (`backend.workersUrl`); with no
///   URL they stay queued locally (capped) and nothing leaves the
///   phone. Deploying the Worker later needs no app update: set
///   the URL in servers.json and the queue starts flushing.
/// - Nothing here ever blocks playback or throws into the player.
class ServerScoreService {
  static const String _prefsKey = 'streammax_server_score_v1';
  static const String _queueKey = 'streammax_server_report_queue_v1';
  static const int _maxQueuedReports = 50;

  static Map<String, ServerScoreBucket> _buckets = {};
  static bool _loaded = false;
  static Future<void>? _loading;
  static bool _flushing = false;
  // Sweep1: records serialize; parallel record() calls used
  // to race the report-queue read-modify-write (lost reports)
  // and a flush could delete reports queued while it posted.
  static Future<void> _queue = Future<void>.value();

  static int get _nowMs => DateTime.now().millisecondsSinceEpoch;

  /// Region from the phone locale (e.g. PK). This is a locale
  /// hint, not GPS and not an IP lookup: good enough to separate
  /// "works in Pakistan" from "works elsewhere" buckets.
  static String get region {
    try {
      final code = PlatformDispatcher.instance.locale.countryCode;
      if (code != null && code.trim().isNotEmpty) return code.trim();
    } catch (_) {}
    return 'UNKNOWN';
  }

  /// Coarse device class only: phone / tablet / tv-sized screen.
  static String get deviceClass {
    try {
      final view = PlatformDispatcher.instance.views.first;
      final size = view.physicalSize / view.devicePixelRatio;
      // Finding 229: shortest side decides the class, so a phone
      // in landscape (wide but short) stays 'phone', not 'tablet'.
      final shortest = size.shortestSide;
      if (size.width >= 960 && shortest >= 540) return 'tv';
      if (shortest >= 600) return 'tablet';
    } catch (_) {}
    return 'phone';
  }

  static Future<void> ensureLoaded() {
    if (_loaded) return Future<void>.value();
    return _loading ??= () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        _buckets =
            ServerScoreLogic.decode(prefs.getString(_prefsKey), _nowMs);
      } catch (_) {
        _buckets = {};
      }
      _loaded = true;
      // A Workers URL may have appeared in config since last run.
      // Finding 239: flush on the same serial queue as record(),
      // never beside it. An unqueued flush raced _enqueueReport:
      // reports added (and cap-dropped) while its POST was in
      // flight were then deleted as if sent, though they never
      // left the phone.
      _queue = _queue.then((_) => _flushReports()).catchError((_) {});
    }();
  }

  /// Ranking adjustments (server id -> -9..+9) for this language.
  /// Empty until loaded / until enough evidence exists.
  static Map<String, int> adjustments({required bool hindi}) {
    if (!_loaded || _buckets.isEmpty) return const {};
    return ServerScoreLogic.adjustments(
      _buckets,
      hindi: hindi,
      region: region,
      device: deviceClass,
      nowMs: _nowMs,
    );
  }

  /// Record one playback outcome. Fire-and-forget: safe to call
  /// from the player without awaiting.
  static void record({
    required String? configId,
    required bool hindi,
    required ServerScoreEvent event,
    int? startMs,
  }) {
    if (configId == null || configId.isEmpty) return;
    _queue = _queue.then((_) async {
      try {
        await ensureLoaded();
        final now = _nowMs;
        ServerScoreLogic.record(
          _buckets,
          serverId: configId,
          hindi: hindi,
          region: region,
          device: deviceClass,
          event: event,
          nowMs: now,
          startMs: startMs,
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
            _prefsKey, ServerScoreLogic.encode(_buckets, now));
        await _enqueueReport(ServerScoreLogic.reportPayload(
          serverId: configId,
          hindi: hindi,
          region: region,
          device: deviceClass,
          event: event,
          nowMs: now,
          startMs: startMs,
        ));
        await _flushReports();
      } catch (e) {
        debugPrint('[ServerScore] record error: $e');
      }
    }).catchError((_) {});
  }

  static Future<List<Map<String, Object?>>> _readQueue(
      SharedPreferences prefs) async {
    try {
      final raw = prefs.getString(_queueKey);
      if (raw == null || raw.isEmpty) return [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> _enqueueReport(Map<String, Object?> report) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final queue = await _readQueue(prefs);
      queue.add(report);
      // Cap: oldest reports drop first, queue never grows forever
      // while no Workers URL is configured.
      while (queue.length > _maxQueuedReports) {
        queue.removeAt(0);
      }
      await prefs.setString(_queueKey, jsonEncode(queue));
    } catch (_) {}
  }

  /// Send queued reports to the Workers /report endpoint, but
  /// only when `backend.workersUrl` is set in the live config.
  /// No URL = no network call at all (GitHub-only mode).
  static Future<void> _flushReports() async {
    if (_flushing) return;
    final base = ServerConfigService.current.backend.workersUrl;
    if (base.isEmpty) return;
    _flushing = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final queue = await _readQueue(prefs);
      if (queue.isEmpty) return;
      final res = await http
          .post(
            Uri.parse('$base/report'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'reports': queue}),
          )
          .timeout(const Duration(seconds: 4));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        // Finding 230: remove only the reports actually sent;
        // anything queued while the POST was in flight stays.
        // Finding 239: match by content, never by position. At
        // the 50-report cap, enqueues during the POST drop the
        // oldest (already-sent) entries, so the queue shifts:
        // sublist(sentCount) then deleted unsent reports at the
        // tail. Removing one occurrence of each sent report
        // leaves exactly the unsent ones, cap or no cap.
        final current = await _readQueue(prefs);
        final remaining = List<Map<String, Object?>>.from(current);
        for (final sent in queue) {
          final sentJson = jsonEncode(sent);
          final at =
              remaining.indexWhere((r) => jsonEncode(r) == sentJson);
          if (at >= 0) remaining.removeAt(at);
        }
        if (remaining.isEmpty) {
          await prefs.remove(_queueKey);
        } else {
          await prefs.setString(_queueKey, jsonEncode(remaining));
        }
        debugPrint('[ServerScore] sent ${queue.length} reports');
      }
      // Non-2xx / timeout: keep the queue for the next attempt.
    } catch (_) {
      // Offline or Worker down: queue stays, playback unaffected.
    } finally {
      _flushing = false;
    }
  }
}
