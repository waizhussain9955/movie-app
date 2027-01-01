import 'package:flutter_test/flutter_test.dart';
import 'package:streammax_app/services/server_score_logic.dart';

void main() {
  group('Smart server ranking stats', () {
    test('timeout is tracked separately and demotes the server', () {
      final buckets = <String, ServerScoreBucket>{};
      const now = 1700000000000;
      for (var i = 0; i < 4; i++) {
        ServerScoreLogic.record(
          buckets,
          serverId: 'slowpoke',
          hindi: false,
          region: 'PK',
          device: 'phone',
          event: ServerScoreEvent.timeout,
          nowMs: now,
        );
      }
      final bucket = buckets.values.single;
      expect(bucket.timeout, 4);
      expect(bucket.reliability, 0);
      expect(
        ServerScoreLogic.adjustmentFor(
          buckets,
          serverId: 'slowpoke',
          hindi: false,
          region: 'PK',
          device: 'phone',
          nowMs: now,
        ),
        greaterThan(0),
      );
    });

    test('average time to first frame is kept and fast servers rank first',
        () {
      final buckets = <String, ServerScoreBucket>{};
      const now = 1700000000000;
      for (var i = 0; i < 4; i++) {
        ServerScoreLogic.record(
          buckets,
          serverId: 'fast',
          hindi: true,
          region: 'PK',
          device: 'phone',
          event: ServerScoreEvent.success,
          nowMs: now,
          startMs: 2000,
        );
        ServerScoreLogic.record(
          buckets,
          serverId: 'laggy',
          hindi: true,
          region: 'PK',
          device: 'phone',
          event: ServerScoreEvent.success,
          nowMs: now,
          startMs: 15000,
        );
      }
      final fast = buckets.entries
          .firstWhere((e) => e.key.startsWith('fast|'))
          .value;
      expect(fast.averageStartMs, 2000);
      expect(fast.reliability, 1);
      final fastAdj = ServerScoreLogic.adjustmentFor(
        buckets,
        serverId: 'fast',
        hindi: true,
        region: 'PK',
        device: 'phone',
        nowMs: now,
      );
      final laggyAdj = ServerScoreLogic.adjustmentFor(
        buckets,
        serverId: 'laggy',
        hindi: true,
        region: 'PK',
        device: 'phone',
        nowMs: now,
      );
      expect(fastAdj, lessThan(laggyAdj));
    });

    test('timeout count survives encode/decode and success restores', () {
      final buckets = <String, ServerScoreBucket>{};
      const now = 1700000000000;
      ServerScoreLogic.record(
        buckets,
        serverId: 'comeback',
        hindi: false,
        region: 'PK',
        device: 'phone',
        event: ServerScoreEvent.timeout,
        nowMs: now,
      );
      final decoded =
          ServerScoreLogic.decode(ServerScoreLogic.encode(buckets, now), now);
      expect(decoded.values.single.timeout, 1);
      // A later success clears the fresh-fail demotion: the
      // server is demoted, never permanently excluded.
      for (var i = 0; i < 4; i++) {
        ServerScoreLogic.record(
          decoded,
          serverId: 'comeback',
          hindi: false,
          region: 'PK',
          device: 'phone',
          event: ServerScoreEvent.success,
          nowMs: now + 1000,
          startMs: 2500,
        );
      }
      expect(decoded.values.single.reliability, greaterThan(0.5));
    });
  });
}
