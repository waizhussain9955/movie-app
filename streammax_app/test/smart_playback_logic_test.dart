import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:streammax_app/services/player/smart_playback_logic.dart';

Future<void> _tick([int milliseconds = 0]) {
  return Future<void>.delayed(Duration(milliseconds: milliseconds));
}

/// A race attempt that only completes when the test completes [completer].
PlaybackAttempt<String> _manualAttempt(
  String name,
  Completer<String> completer,
  List<String> started,
  List<AttemptCancellationToken> tokens,
) {
  return (token) {
    started.add(name);
    tokens.add(token);
    return completer.future;
  };
}

void main() {
  group('SmartPlaybackConfig', () {
    test('defaults: maxParallel 4 and positive durations', () {
      const config = SmartPlaybackConfig();
      expect(config.maxParallel, 4);
      expect(config.attemptTimeout, greaterThan(Duration.zero));
      expect(config.fetchingGrace, greaterThan(Duration.zero));
      expect(config.bufferingGrace, greaterThan(Duration.zero));
      expect(config.posterGrace, greaterThan(Duration.zero));
      expect(config.blackScreenTimeout, greaterThan(Duration.zero));
    });

    test('copyWith overrides only named fields', () {
      const config = SmartPlaybackConfig();
      final copy = config.copyWith(maxParallel: 2);
      expect(copy.maxParallel, 2);
      expect(copy.attemptTimeout, config.attemptTimeout);
      expect(copy.blackScreenTimeout, config.blackScreenTimeout);
    });
  });

  group('AttemptCancellationToken', () {
    test('cancel is idempotent and callbacks run exactly once', () {
      final token = AttemptCancellationToken();
      var calls = 0;
      token.onCancel(() => calls++);
      expect(token.isCancelled, isFalse);
      token.cancel();
      token.cancel();
      expect(token.isCancelled, isTrue);
      expect(calls, 1);
    });

    test('onCancel after cancel runs immediately; unsubscribe works', () {
      final token = AttemptCancellationToken();
      var calls = 0;
      final unsubscribe = token.onCancel(() => calls++);
      unsubscribe();
      token.cancel();
      expect(calls, 0);

      var lateCalls = 0;
      token.onCancel(() => lateCalls++);
      expect(lateCalls, 1);

      var aliasCalls = 0;
      token.addListener(() => aliasCalls++);
      expect(aliasCalls, 1);
    });

    test('a throwing callback does not block other callbacks', () async {
      final token = AttemptCancellationToken();
      var calls = 0;
      token.onCancel(() => throw StateError('boom'));
      token.onCancel(() => calls++);
      token.cancel();
      expect(calls, 1);
      await token.whenCancelled; // completes, never errors
    });
  });

  group('PlaybackRaceCoordinator', () {
    test('starts up to 4 attempts in parallel, refills on failure', () async {
      final started = <String>[];
      final tokens = <AttemptCancellationToken>[];
      final completers = List.generate(6, (_) => Completer<String>());
      final attempts = <PlaybackAttempt<String>>[
        for (var i = 0; i < 6; i++)
          _manualAttempt('s$i', completers[i], started, tokens),
      ];

      final coordinator = PlaybackRaceCoordinator<String>();
      final resultFuture = coordinator.race(attempts);

      // First batch starts synchronously, capped at maxParallel = 4.
      expect(started, ['s0', 's1', 's2', 's3']);
      expect(coordinator.activeCount, 4);
      expect(coordinator.isRunning, isTrue);

      // One failure frees a slot for the next candidate.
      completers[0].completeError(StateError('dead'));
      await _tick();
      expect(started, ['s0', 's1', 's2', 's3', 's4']);

      completers[2].complete('winner');
      expect(await resultFuture, 'winner');
      // The 6th candidate never needed to start.
      expect(started, isNot(contains('s5')));
      expect(coordinator.isRunning, isFalse);
      expect(coordinator.activeCount, 0);
    });

    test('respects a custom maxParallel', () async {
      final started = <String>[];
      final tokens = <AttemptCancellationToken>[];
      final completers = List.generate(4, (_) => Completer<String>());
      final coordinator = PlaybackRaceCoordinator<String>(
        config: const SmartPlaybackConfig(maxParallel: 2),
      );
      final resultFuture = coordinator.race(<PlaybackAttempt<String>>[
        for (var i = 0; i < 4; i++)
          _manualAttempt('s$i', completers[i], started, tokens),
      ]);
      expect(started, ['s0', 's1']);
      completers[1].complete('ok');
      expect(await resultFuture, 'ok');
    });

    test('first playable success wins, losers are cancelled', () async {
      final started = <String>[];
      final tokens = <AttemptCancellationToken>[];
      final slow = Completer<String>();
      final loserCancelled = <String>[];

      final coordinator = PlaybackRaceCoordinator<String>();
      final resultFuture = coordinator.race(<PlaybackAttempt<String>>[
        (token) {
          started.add('slow');
          tokens.add(token);
          token.onCancel(() => loserCancelled.add('slow'));
          return slow.future;
        },
        (token) async {
          started.add('fast');
          tokens.add(token);
          return 'fast-server';
        },
        (token) {
          started.add('hanging');
          tokens.add(token);
          token.onCancel(() => loserCancelled.add('hanging'));
          return Completer<String>().future;
        },
      ]);

      expect(await resultFuture, 'fast-server');
      // Winner token stays alive (winner keeps playing), losers cancelled.
      expect(tokens[1].isCancelled, isFalse);
      expect(tokens[0].isCancelled, isTrue);
      expect(tokens[2].isCancelled, isTrue);
      expect(loserCancelled, containsAll(<String>['slow', 'hanging']));

      // Late loser success cannot replace the winner (no duplicate winner).
      slow.complete('slow-server');
      await _tick();
      expect(await resultFuture, 'fast-server');
    });

    test('simultaneous completions produce exactly one winner', () async {
      final tokens = <AttemptCancellationToken>[];
      final a = Completer<String>();
      final b = Completer<String>();
      final coordinator = PlaybackRaceCoordinator<String>();
      final resultFuture = coordinator.race(<PlaybackAttempt<String>>[
        (token) {
          tokens.add(token);
          return a.future;
        },
        (token) {
          tokens.add(token);
          return b.future;
        },
      ]);

      a.complete('a');
      b.complete('b');
      expect(await resultFuture, 'a');
      expect(tokens[0].isCancelled, isFalse);
      expect(tokens[1].isCancelled, isTrue);
    });

    test('all attempts failing completes with null after trying everyone',
        () async {
      final started = <int>[];
      final failures = <int>[];
      final coordinator = PlaybackRaceCoordinator<String>(
        config: const SmartPlaybackConfig(maxParallel: 2),
      );
      final result = await coordinator.race(
        <PlaybackAttempt<String>>[
          for (var i = 0; i < 5; i++)
            (token) async {
              started.add(i);
              throw StateError('fail $i');
            },
        ],
        onAttemptFailed: (index, error) => failures.add(index),
      );
      expect(result, isNull);
      expect(started, [0, 1, 2, 3, 4]);
      expect(failures, [0, 1, 2, 3, 4]);
      expect(coordinator.isRunning, isFalse);
    });

    test('synchronous throw is a failure and refills', () async {
      final coordinator = PlaybackRaceCoordinator<String>(
        config: const SmartPlaybackConfig(maxParallel: 1),
      );
      final result = await coordinator.race(<PlaybackAttempt<String>>[
        (token) => throw StateError('sync boom'),
        (token) async => 'recovered',
      ]);
      expect(result, 'recovered');
    });

    test('network interruption is a failure, next candidate wins; '
        'coordinator is reusable for retry', () async {
      final coordinator = PlaybackRaceCoordinator<String>(
        config: const SmartPlaybackConfig(maxParallel: 1),
      );

      final first = await coordinator.race(<PlaybackAttempt<String>>[
        (token) async =>
            throw const PlaybackNetworkInterruptionException('wifi dropped'),
        (token) async => 'backup-server',
      ]);
      expect(first, 'backup-server');

      // Retry after a fully failed race.
      final failed = await coordinator.race(<PlaybackAttempt<String>>[
        (token) async =>
            throw const PlaybackNetworkInterruptionException('offline'),
      ]);
      expect(failed, isNull);

      final retried = await coordinator.race(<PlaybackAttempt<String>>[
        (token) async => 'after-retry',
      ]);
      expect(retried, 'after-retry');
    });

    test('attempt timeout cancels the attempt and refills', () async {
      final tokens = <AttemptCancellationToken>[];
      final hanging = Completer<String>();
      final timedOut = <int>[];
      final failureErrors = <Object>[];
      final coordinator = PlaybackRaceCoordinator<String>(
        config: const SmartPlaybackConfig(
          maxParallel: 1,
          attemptTimeout: Duration(milliseconds: 40),
        ),
      );

      final resultFuture = coordinator.race(
        <PlaybackAttempt<String>>[
          (token) {
            tokens.add(token);
            return hanging.future;
          },
          (token) async => 'next-server',
        ],
        onAttemptTimeout: timedOut.add,
        onAttemptFailed: (index, error) => failureErrors.add(error),
      );

      expect(await resultFuture, 'next-server');
      expect(tokens[0].isCancelled, isTrue);
      expect(timedOut, [0]);
      expect(failureErrors.single, isA<TimeoutException>());

      // Late completion of the timed-out attempt is ignored.
      hanging.complete('too-late');
      await _tick();
      expect(await resultFuture, 'next-server');
    });

    test('cancelAll cancels running attempts, queued never start, '
        'race completes null, coordinator reusable', () async {
      final started = <String>[];
      final tokens = <AttemptCancellationToken>[];
      final completers = List.generate(6, (_) => Completer<String>());
      final coordinator = PlaybackRaceCoordinator<String>();

      final resultFuture = coordinator.race(<PlaybackAttempt<String>>[
        for (var i = 0; i < 6; i++)
          _manualAttempt('s$i', completers[i], started, tokens),
      ]);
      expect(started.length, 4);

      coordinator.cancelAll();
      expect(await resultFuture, isNull);
      expect(started.length, 4); // s4/s5 never started
      expect(tokens.every((t) => t.isCancelled), isTrue);
      expect(coordinator.isRunning, isFalse);
      expect(coordinator.activeCount, 0);

      // Late completions after cancelAll are ignored, no crash.
      completers[0].complete('ghost');
      completers[1].completeError(StateError('ghost error'));
      await _tick();
      expect(await resultFuture, isNull);

      coordinator.cancelAll(); // no-op, safe

      final again = await coordinator.race(<PlaybackAttempt<String>>[
        (token) async => 'fresh',
      ]);
      expect(again, 'fresh');
    });

    test('empty candidate list completes with null', () async {
      final coordinator = PlaybackRaceCoordinator<String>();
      expect(await coordinator.race(<PlaybackAttempt<String>>[]), isNull);
      expect(coordinator.isRunning, isFalse);
    });

    test('race while already running throws StateError', () async {
      final coordinator = PlaybackRaceCoordinator<String>();
      final hanging = Completer<String>();
      final resultFuture = coordinator.race(<PlaybackAttempt<String>>[
        (token) => hanging.future,
      ]);
      expect(
        () => coordinator.race(<PlaybackAttempt<String>>[
          (token) async => 'x',
        ]),
        throwsStateError,
      );
      coordinator.cancelAll();
      expect(await resultFuture, isNull);
    });

    test('observer callbacks throwing do not break the race', () async {
      final coordinator = PlaybackRaceCoordinator<String>(
        config: const SmartPlaybackConfig(maxParallel: 1),
      );
      final result = await coordinator.race(
        <PlaybackAttempt<String>>[
          (token) async => throw StateError('nope'),
          (token) async => 'ok',
        ],
        onAttemptStarted: (index) => throw StateError('observer boom'),
        onAttemptFailed: (index, error) => throw StateError('observer boom'),
      );
      expect(result, 'ok');
    });
  });

  group('ServerAttemptTracker', () {
    late DateTime now;
    late ServerAttemptTracker tracker;

    // Black-screen deadline far away so grace tests are isolated.
    const graceConfig = SmartPlaybackConfig(
      fetchingGrace: Duration(seconds: 10),
      posterGrace: Duration(seconds: 8),
      bufferingGrace: Duration(seconds: 15),
      blackScreenTimeout: Duration(seconds: 60),
    );

    setUp(() {
      now = DateTime(2027, 1, 1, 12);
      tracker = ServerAttemptTracker(config: graceConfig, clock: () => now);
    });

    void advance(Duration duration) {
      now = now.add(duration);
    }

    test('unknown server is idle/unverified, not confirmed', () {
      expect(tracker.stateOf('nope'), PlaybackAttemptState.idle);
      expect(tracker.manualStateOf('nope'), ManualServerState.unverified);
      expect(tracker.isConfirmedPlaying('nope'), isFalse);
      expect(tracker.hasSlowHistory('nope'), isFalse);
    });

    test('fetching/poster/buffering are slow, never confirmed, '
        'never premature failures', () {
      tracker.markFetching('s1');
      expect(tracker.stateOf('s1'), PlaybackAttemptState.fetching);
      expect(tracker.manualStateOf('s1'), ManualServerState.slow);
      expect(tracker.isConfirmedPlaying('s1'), isFalse);

      advance(const Duration(seconds: 3));
      tracker.markPosterVisible('s1');
      expect(tracker.stateOf('s1'), PlaybackAttemptState.posterVisible);
      expect(tracker.manualStateOf('s1'), ManualServerState.slow);
      // Poster/embed alone is NOT playback confirmation.
      expect(tracker.isConfirmedPlaying('s1'), isFalse);

      advance(const Duration(seconds: 3));
      tracker.markBuffering('s1');
      expect(tracker.stateOf('s1'), PlaybackAttemptState.buffering);
      expect(tracker.manualStateOf('s1'), ManualServerState.slow);
      expect(tracker.isConfirmedPlaying('s1'), isFalse);
    });

    test('confirmation needs playing + progress > 0.25 + valid duration',
        () {
      tracker.markFetching('exact');
      tracker.markPlaying('exact', progressSeconds: 0.25);
      expect(tracker.stateOf('exact'), PlaybackAttemptState.playing);
      expect(tracker.isConfirmedPlaying('exact'), isFalse);
      // Unconfirmed playing is unverified, not working.
      expect(tracker.manualStateOf('exact'), ManualServerState.unverified);

      tracker.markPlaying('exact', progressSeconds: 0.26);
      expect(tracker.isConfirmedPlaying('exact'), isTrue);
      expect(tracker.manualStateOf('exact'), ManualServerState.working);

      tracker.markFetching('zero-duration');
      tracker.markPlaying('zero-duration',
          progressSeconds: 5, durationSeconds: 0);
      expect(tracker.isConfirmedPlaying('zero-duration'), isFalse);

      tracker.markFetching('nan-duration');
      tracker.markPlaying('nan-duration',
          progressSeconds: 5, durationSeconds: double.nan);
      expect(tracker.isConfirmedPlaying('nan-duration'), isFalse);

      tracker.markFetching('nan-progress');
      tracker.markPlaying('nan-progress', progressSeconds: double.nan);
      expect(tracker.isConfirmedPlaying('nan-progress'), isFalse);

      tracker.markFetching('valid');
      tracker.markPlaying('valid', progressSeconds: 1.5, durationSeconds: 5400);
      expect(tracker.isConfirmedPlaying('valid'), isTrue);
    });

    test('re-buffering after confirmation drops working back to slow, '
        'resuming playing restores it', () {
      tracker.markFetching('s1');
      tracker.markPlaying('s1', progressSeconds: 2);
      expect(tracker.manualStateOf('s1'), ManualServerState.working);

      tracker.markBuffering('s1');
      expect(tracker.isConfirmedPlaying('s1'), isFalse);
      expect(tracker.manualStateOf('s1'), ManualServerState.slow);

      tracker.markPlaying('s1', progressSeconds: 2.1);
      expect(tracker.isConfirmedPlaying('s1'), isTrue);
      expect(tracker.manualStateOf('s1'), ManualServerState.working);
    });

    test('grace periods: within grace stays, past grace becomes timeout',
        () {
      tracker.markFetching('fetch');
      advance(const Duration(seconds: 10)); // exactly at grace: still ok
      expect(tracker.stateOf('fetch'), PlaybackAttemptState.fetching);
      advance(const Duration(seconds: 1));
      expect(tracker.stateOf('fetch'), PlaybackAttemptState.timeout);
      expect(tracker.manualStateOf('fetch'), ManualServerState.failed);
      expect(tracker.snapshotOf('fetch').timeoutCount, 1);

      tracker.markFetching('poster');
      tracker.markPosterVisible('poster');
      advance(const Duration(seconds: 8));
      expect(tracker.stateOf('poster'), PlaybackAttemptState.posterVisible);
      advance(const Duration(seconds: 1));
      expect(tracker.stateOf('poster'), PlaybackAttemptState.timeout);

      tracker.markFetching('buffer');
      tracker.markBuffering('buffer');
      advance(const Duration(seconds: 15));
      expect(tracker.stateOf('buffer'), PlaybackAttemptState.buffering);
      advance(const Duration(seconds: 1));
      expect(tracker.stateOf('buffer'), PlaybackAttemptState.timeout);
      expect(tracker.manualStateOf('buffer'), ManualServerState.failed);
    });

    test('black screen is a definitive immediate failure from any state',
        () {
      tracker.markFetching('from-buffering');
      tracker.markBuffering('from-buffering');
      tracker.markBlackScreen('from-buffering'); // inside grace, still fails
      expect(tracker.stateOf('from-buffering'), PlaybackAttemptState.failed);
      expect(tracker.manualStateOf('from-buffering'), ManualServerState.failed);
      expect(tracker.snapshotOf('from-buffering').blackScreenCount, 1);

      tracker.markFetching('from-playing');
      tracker.markPlaying('from-playing', progressSeconds: 10);
      expect(tracker.isConfirmedPlaying('from-playing'), isTrue);
      tracker.markBlackScreen('from-playing');
      expect(tracker.stateOf('from-playing'), PlaybackAttemptState.failed);
      expect(tracker.isConfirmedPlaying('from-playing'), isFalse);
    });

    test('black-screen deadline: poster past deadline fails even with '
        'long poster grace; buffering is exempt but grace still applies',
        () {
      final blackTracker = ServerAttemptTracker(
        config: const SmartPlaybackConfig(
          fetchingGrace: Duration(seconds: 60),
          posterGrace: Duration(seconds: 60),
          bufferingGrace: Duration(seconds: 30),
          blackScreenTimeout: Duration(seconds: 18),
        ),
        clock: () => now,
      );

      blackTracker.markFetching('poster');
      blackTracker.markPosterVisible('poster');
      advance(const Duration(seconds: 18)); // exactly at deadline: still ok
      expect(blackTracker.stateOf('poster'),
          PlaybackAttemptState.posterVisible);
      advance(const Duration(seconds: 1));
      expect(blackTracker.stateOf('poster'), PlaybackAttemptState.failed);
      expect(blackTracker.snapshotOf('poster').blackScreenCount, 1);
      expect(blackTracker.snapshotOf('poster').lastFailureReason,
          'black-screen-timeout');

      // Unconfirmed playing (frozen frame) also hits the deadline.
      blackTracker.markFetching('frozen');
      blackTracker.markPlaying('frozen', progressSeconds: 0.1);
      advance(const Duration(seconds: 19));
      expect(blackTracker.stateOf('frozen'), PlaybackAttemptState.failed);

      // Buffering spinner is not a black screen: only bufferingGrace rules.
      blackTracker.markFetching('buffering');
      blackTracker.markBuffering('buffering');
      advance(const Duration(seconds: 25)); // past black deadline, in grace
      expect(blackTracker.stateOf('buffering'),
          PlaybackAttemptState.buffering);
      advance(const Duration(seconds: 6)); // past bufferingGrace (30s)
      expect(blackTracker.stateOf('buffering'), PlaybackAttemptState.timeout);
    });

    test('confirmed playing never expires by deadlines', () {
      tracker.markFetching('s1');
      tracker.markPlaying('s1', progressSeconds: 1);
      advance(const Duration(minutes: 30));
      expect(tracker.stateOf('s1'), PlaybackAttemptState.playing);
      expect(tracker.manualStateOf('s1'), ManualServerState.working);
    });

    test('late events after failure are ignored; markFetching retries', () {
      tracker.markFetching('s1');
      tracker.markFailed('s1', reason: 'not-found');
      tracker.markPosterVisible('s1');
      tracker.markBuffering('s1');
      tracker.markPlaying('s1', progressSeconds: 10);
      expect(tracker.stateOf('s1'), PlaybackAttemptState.failed);
      expect(tracker.isConfirmedPlaying('s1'), isFalse);

      tracker.markFetching('s1'); // new attempt
      expect(tracker.stateOf('s1'), PlaybackAttemptState.fetching);
      tracker.markPlaying('s1', progressSeconds: 1);
      expect(tracker.isConfirmedPlaying('s1'), isTrue);
      final snapshot = tracker.snapshotOf('s1');
      expect(snapshot.attemptCount, 2);
      expect(snapshot.failureCount, 1);
      expect(snapshot.lastFailureReason, isNull);
    });

    test('slow history: slow confirmation stays slow after attempt ends, '
        'fast confirmation does not', () {
      tracker.markFetching('slowpoke');
      advance(const Duration(seconds: 11)); // > fetchingGrace (10s)
      tracker.markPlaying('slowpoke', progressSeconds: 1);
      expect(tracker.isConfirmedPlaying('slowpoke'), isTrue);
      expect(tracker.hasSlowHistory('slowpoke'), isTrue);
      expect(tracker.snapshotOf('slowpoke').lastConfirmationLatency,
          const Duration(seconds: 11));

      tracker.endAttempt('slowpoke');
      expect(tracker.stateOf('slowpoke'), PlaybackAttemptState.idle);
      expect(tracker.manualStateOf('slowpoke'), ManualServerState.slow);

      tracker.markFetching('speedy');
      advance(const Duration(seconds: 2));
      tracker.markPlaying('speedy', progressSeconds: 1);
      expect(tracker.hasSlowHistory('speedy'), isFalse);
      tracker.endAttempt('speedy');
      expect(tracker.manualStateOf('speedy'), ManualServerState.unverified);

      // Explicit slow marking (e.g. backend score) also derives slow.
      tracker.markSlowHistory('backend-slow');
      expect(tracker.manualStateOf('backend-slow'), ManualServerState.slow);
    });

    test('endAttempt does not clear failed; reset forgets everything', () {
      tracker.markFetching('s1');
      tracker.markFailed('s1');
      tracker.endAttempt('s1');
      expect(tracker.manualStateOf('s1'), ManualServerState.failed);

      tracker.reset('s1');
      expect(tracker.stateOf('s1'), PlaybackAttemptState.idle);
      expect(tracker.manualStateOf('s1'), ManualServerState.unverified);
      expect(tracker.snapshotOf('s1').failureCount, 0);
      expect(tracker.snapshotOf('s1').attemptCount, 0);
    });

    test('manual ordering: working, slow, unverified, failed; stable; '
        'input not mutated', () {
      tracker.markFetching('working1');
      tracker.markPlaying('working1', progressSeconds: 3);

      tracker.markFetching('slow1');
      tracker.markBuffering('slow1');
      tracker.markSlowHistory('slow2');

      tracker.markFetching('failed1');
      tracker.markFailed('failed1');
      tracker.markFetching('failed2');
      tracker.markTimeout('failed2');

      // unverified1 / unverified2 are unknown to the tracker.
      final input = <String>[
        'failed1',
        'unverified1',
        'slow1',
        'working1',
        'unverified2',
        'slow2',
        'failed2',
      ];
      final ordered = tracker.orderForManualSelection(input);
      expect(ordered, <String>[
        'working1',
        'slow1',
        'slow2',
        'unverified1',
        'unverified2',
        'failed1',
        'failed2',
      ]);
      // Input untouched.
      expect(input.first, 'failed1');
      expect(input.length, 7);
    });

    test('Hindi flag: only confirmed Hindi-mode playback or known '
        'Hindi-only source; poster never verifies', () {
      // Poster in Hindi mode: not verified.
      tracker.markFetching('generic');
      tracker.markPosterVisible('generic');
      expect(tracker.verifiedHindi(serverId: 'generic', hindiMode: true),
          isFalse);

      // Buffering in Hindi mode: not verified.
      tracker.markBuffering('generic');
      expect(tracker.verifiedHindi(serverId: 'generic', hindiMode: true),
          isFalse);

      // Confirmed playback in Hindi mode: verified.
      tracker.markPlaying('generic', progressSeconds: 1);
      expect(tracker.verifiedHindi(serverId: 'generic', hindiMode: true),
          isTrue);
      // Same confirmed playback is not a Hindi verification in English mode.
      expect(tracker.verifiedHindi(serverId: 'generic', hindiMode: false),
          isFalse);

      // Known Hindi-only sources verify in Hindi mode even before playback.
      for (final source in ['play4u', 'hdhub4u', 'netmirror', 'Play4U']) {
        expect(tracker.verifiedHindi(serverId: source, hindiMode: true),
            isTrue,
            reason: source);
        expect(tracker.verifiedHindi(serverId: source, hindiMode: false),
            isFalse,
            reason: source);
      }

      // Tracked id different from provider id: sourceId is what counts.
      expect(
        tracker.verifiedHindi(
            serverId: 'server-7', hindiMode: true, sourceId: 'netmirror'),
        isTrue,
      );
      expect(
        tracker.verifiedHindi(
            serverId: 'server-8', hindiMode: true, sourceId: 'vidsrc'),
        isFalse,
      );

      expect(isKnownHindiOnlySourceId(' play4u '), isTrue);
      expect(isKnownHindiOnlySourceId('play4u-hd'), isFalse);
      expect(isKnownHindiOnlySourceId('vidsrc'), isFalse);
    });
  });
}
