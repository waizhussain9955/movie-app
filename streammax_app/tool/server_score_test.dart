// Standalone test for Phase 4 local server score logic.
// Run from streammax_app/:  dart tool/server_score_test.dart
import 'dart:io';

import '../lib/services/server_score_logic.dart';

int _checks = 0;

void check(bool condition, String name) {
  _checks++;
  if (!condition) {
    stderr.writeln('FAIL: $name');
    exit(1);
  }
  stdout.writeln('ok: $name');
}

void main() {
  const now = 1798000000000; // fixed clock
  final buckets = <String, ServerScoreBucket>{};

  int adj(String id, {bool hindi = false, int at = now}) =>
      ServerScoreLogic.adjustmentFor(buckets,
          serverId: id, hindi: hindi, region: 'PK', device: 'phone', nowMs: at);

  void rec(String id, ServerScoreEvent e,
          {bool hindi = false, int at = now, int? startMs}) =>
      ServerScoreLogic.record(buckets,
          serverId: id,
          hindi: hindi,
          region: 'PK',
          device: 'phone',
          event: e,
          nowMs: at,
          startMs: startMs);

  // No evidence / too little evidence: no adjustment.
  check(adj('vidlink') == 0, 'no evidence = 0');
  rec('vidlink', ServerScoreEvent.success, startMs: 2000);
  check(adj('vidlink') == 0, 'one success below min samples = 0');

  // Repeated success promotes (negative), repeated fail demotes.
  for (var i = 0; i < 5; i++) {
    rec('vidlink', ServerScoreEvent.success, startMs: 2000);
    rec('xpass', ServerScoreEvent.fail);
  }
  check(adj('vidlink') < 0, 'proven server promoted');
  check(adj('xpass') > 0, 'failing server demoted');
  check(adj('xpass') <= ServerScoreLogic.maxAdjustment, 'adjustment capped');

  // Fresh fail demotes even with little evidence; after 6h the
  // server gets another chance (dobara mauqa).
  rec('beamcube', ServerScoreEvent.fail);
  // B6: fresh-fail demotion is 15 (one+ slot), bounded by maxAdjustment.
  check(adj('beamcube') == 15, 'fresh fail temporary demotion');
  check(adj('beamcube', at: now + 7 * 60 * 60 * 1000) == 0,
      'fresh-fail demotion expires after 6h');
  // A success clears the fresh-fail demotion at once.
  rec('beamcube', ServerScoreEvent.success);
  // Fresh demotion cleared; the 1-fail/1-success evidence itself
  // still counts until successes outweigh it.
  check(adj('beamcube') < 15, 'success clears fresh-fail demotion');
  for (var i = 0; i < 4; i++) {
    rec('beamcube', ServerScoreEvent.success);
  }
  check(adj('beamcube') <= 0, 'repeated success recovers ranking');

  // Language buckets are separate: Hindi evidence never moves
  // the English ranking and vice versa.
  for (var i = 0; i < 5; i++) {
    rec('play4u', ServerScoreEvent.fail, hindi: true);
  }
  check(adj('play4u', hindi: true) > 0, 'hindi fail demotes in hindi');
  check(adj('play4u') == 0, 'hindi evidence ignored in english');

  // Ads/slow hurt less than fail but still count.
  for (var i = 0; i < 4; i++) {
    rec('streamflix', ServerScoreEvent.success);
    rec('streamflix', ServerScoreEvent.ads);
    rec('streamflix', ServerScoreEvent.slow);
  }
  final adAdj = adj('streamflix');
  check(adAdj > adj('vidlink'), 'ads+slow server below clean fast server');

  // Decay: 90+ day old evidence is dropped entirely.
  final old = <String, ServerScoreBucket>{};
  for (var i = 0; i < 6; i++) {
    ServerScoreLogic.record(old,
        serverId: 'vidfast',
        hindi: false,
        region: 'PK',
        device: 'phone',
        event: ServerScoreEvent.fail,
        nowMs: now - 100 * 24 * 60 * 60 * 1000);
  }
  check(
      ServerScoreLogic.adjustmentFor(old,
              serverId: 'vidfast',
              hindi: false,
              region: 'PK',
              device: 'phone',
              nowMs: now) ==
          0,
      'old evidence dropped after 90 days');

  // B5: fresh fail in another region/device bucket must not
  // instantly demote here (exact bucket only).
  final other = <String, ServerScoreBucket>{};
  ServerScoreLogic.record(other,
      serverId: 'vidlink',
      hindi: false,
      region: 'US',
      device: 'tv',
      event: ServerScoreEvent.fail,
      nowMs: now);
  check(
      ServerScoreLogic.adjustmentFor(other,
              serverId: 'vidlink',
              hindi: false,
              region: 'PK',
              device: 'phone',
              nowMs: now) ==
          0,
      'fresh fail other bucket = no instant demotion');

  // B11: corrupt stored counts/timestamps are clamped on decode.
  final clamped = ServerScoreLogic.decode(
      '{"v":1,"buckets":{"x|en|PK|PHONE":{"s":-5,"f":999999,"a":0,"w":0,'
      '"last":${now + 999999999},"lastOk":0,"lastFail":$now,'
      '"startTotal":999999999,"startN":2}}}',
      now);
  final cb = clamped['x|en|PK|PHONE']!;
  check(cb.success == 0 && cb.fail == 1000, 'decode clamps counts');
  check(cb.lastAtMs <= now + 5 * 60 * 1000, 'decode clamps future time');
  check(cb.startMsTotal <= 2 * 120000, 'decode clamps start total');
  check(
      ServerScoreLogic.decode('{"v":99,"buckets":{}}', now).isEmpty,
      'unknown score format = empty');

  // Encode/decode round-trip + junk safety.
  final encoded = ServerScoreLogic.encode(buckets, now);
  final decoded = ServerScoreLogic.decode(encoded, now);
  check(decoded.length == buckets.length, 'encode/decode round-trip');
  check(ServerScoreLogic.decode('junk', now).isEmpty, 'junk decode = empty');
  check(ServerScoreLogic.decode(null, now).isEmpty, 'null decode = empty');

  // Report payload is anonymous: no title / user fields.
  final payload = ServerScoreLogic.reportPayload(
      serverId: 'vidlink',
      hindi: false,
      region: 'pk',
      device: 'phone',
      event: ServerScoreEvent.success,
      nowMs: now,
      startMs: 1500);
  check(
      payload['server'] == 'vidlink' &&
          payload['region'] == 'PK' &&
          !payload.containsKey('title') &&
          !payload.containsKey('userId'),
      'report payload anonymous');

  stdout.writeln('server_score_test: $_checks checks passed');
}
