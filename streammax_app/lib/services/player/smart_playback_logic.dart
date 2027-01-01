/// Smart parallel playback logic for StreamMax (pure Dart, no Flutter).
///
/// This file contains the decision logic only. The player integration layer
/// is responsible for actually starting WebView/native players, observing
/// poster/buffering/progress events, and feeding them into
/// [ServerAttemptTracker] / [PlaybackRaceCoordinator].
///
/// Core rules implemented here:
///  * Up to [SmartPlaybackConfig.maxParallel] server attempts run at once;
///    the first *actual playable* success wins and losers are cancelled.
///  * A failed / timed-out attempt is replaced by the next candidate until
///    candidates run out (network interruption counts as a failure).
///  * Fetching / poster / buffering are never premature failures; each has
///    a grace period before it may become a timeout.
///  * Playback is "confirmed" only when the player is playing with
///    progress > 0.25s (and a valid duration, when one is provided).
///    A poster/embed alone never confirms anything.
///  * A black screen is a definitive failure, grace periods do not apply.
///  * Manual server list order: working, slow, unverified, failed (stable).
///  * Hindi is verified only by confirmed playback in Hindi mode, or by a
///    known Hindi-only source id. Poster/embed never verifies Hindi.
library;

import 'dart:async';

/// Lifecycle state of a single server playback attempt.
enum PlaybackAttemptState {
  idle,
  fetching,
  posterVisible,
  buffering,
  playing,
  failed,
  timeout,
}

/// How a server is presented in the manual server-selection list.
enum ManualServerState {
  /// Confirmed actually playing (progress > 0.25s).
  working,

  /// Currently fetching/poster/buffering, or has a slow history.
  slow,

  /// Failed or timed out.
  failed,

  /// Never proven either way.
  unverified,
}

/// Tunable timings/limits for smart playback. All durations are per attempt.
///
/// A duration of [Duration.zero] (or negative) disables that particular
/// deadline check. Defaults are starting points; the player integration may
/// override them per device/region via the backend config.
class SmartPlaybackConfig {
  const SmartPlaybackConfig({
    this.maxParallel = 4,
    this.attemptTimeout = const Duration(seconds: 20),
    this.fetchingGrace = const Duration(seconds: 10),
    this.bufferingGrace = const Duration(seconds: 15),
    this.posterGrace = const Duration(seconds: 8),
    this.blackScreenTimeout = const Duration(seconds: 18),
  });

  /// Maximum number of server attempts running concurrently.
  /// Values below 1 are clamped to 1 by the coordinator.
  final int maxParallel;

  /// Hard cap for one attempt in [PlaybackRaceCoordinator.race]. An attempt
  /// that has not succeeded within this time is cancelled and replaced by
  /// the next candidate.
  final Duration attemptTimeout;

  /// How long an attempt may stay in `fetching` before it becomes a
  /// timeout. Also used as the "slow starter" threshold: a server that
  /// takes longer than this to confirm playback gets a slow history.
  final Duration fetchingGrace;

  /// How long an attempt may stay in `buffering` before it becomes a
  /// timeout. Buffering is governed by this grace only; the black-screen
  /// deadline does not apply while a buffering indicator is showing.
  final Duration bufferingGrace;

  /// How long an attempt may stay in `posterVisible` before it becomes a
  /// timeout (unless the black-screen deadline hits first).
  final Duration posterGrace;

  /// Deadline, measured from attempt start, by which playback must be
  /// confirmed. Applies while fetching, poster-visible, or playing without
  /// confirmed progress (frozen/black frame). Exceeding it is a definitive
  /// black-screen failure, not a timeout.
  final Duration blackScreenTimeout;

  SmartPlaybackConfig copyWith({
    int? maxParallel,
    Duration? attemptTimeout,
    Duration? fetchingGrace,
    Duration? bufferingGrace,
    Duration? posterGrace,
    Duration? blackScreenTimeout,
  }) {
    return SmartPlaybackConfig(
      maxParallel: maxParallel ?? this.maxParallel,
      attemptTimeout: attemptTimeout ?? this.attemptTimeout,
      fetchingGrace: fetchingGrace ?? this.fetchingGrace,
      bufferingGrace: bufferingGrace ?? this.bufferingGrace,
      posterGrace: posterGrace ?? this.posterGrace,
      blackScreenTimeout: blackScreenTimeout ?? this.blackScreenTimeout,
    );
  }
}

/// Cancellation signal handed to each race attempt.
///
/// The attempt implementation should stop its player/WebView as soon as the
/// token is cancelled (subscribe with [onCancel] and/or check [isCancelled]
/// at await points, and/or race its work against [whenCancelled]).
class AttemptCancellationToken {
  bool _cancelled = false;
  final List<void Function()> _callbacks = <void Function()>[];
  final Completer<void> _whenCancelled = Completer<void>();

  bool get isCancelled => _cancelled;

  /// Completes (never with an error) when [cancel] is called.
  Future<void> get whenCancelled => _whenCancelled.future;

  /// Cancels the token. Idempotent: callbacks run exactly once.
  /// A throwing callback does not prevent the remaining callbacks from
  /// running; callback errors are swallowed so cleanup always completes.
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final callbacks = List<void Function()>.of(_callbacks);
    _callbacks.clear();
    for (final callback in callbacks) {
      try {
        callback();
      } catch (_) {
        // Cleanup must not be blocked by one bad callback.
      }
    }
    if (!_whenCancelled.isCompleted) {
      _whenCancelled.complete();
    }
  }

  /// Registers [callback] to run on cancellation and returns an
  /// unsubscribe function. If the token is already cancelled, [callback]
  /// runs immediately (synchronously) and the returned function is a no-op.
  void Function() onCancel(void Function() callback) {
    if (_cancelled) {
      try {
        callback();
      } catch (_) {
        // Same swallow rule as cancel().
      }
      return () {};
    }
    _callbacks.add(callback);
    var active = true;
    return () {
      if (!active) return;
      active = false;
      _callbacks.remove(callback);
    };
  }

  /// Alias for [onCancel].
  void Function() addListener(void Function() callback) => onCancel(callback);
}

/// Marker exception for a network interruption during an attempt.
///
/// The coordinator treats *any* thrown error as an attempt failure and
/// refills with the next candidate; wrapping platform network errors in
/// this type lets the integration layer distinguish "network dropped" from
/// "server dead" in callbacks/UI if it wants to.
class PlaybackNetworkInterruptionException implements Exception {
  const PlaybackNetworkInterruptionException([this.message = 'Network interrupted']);

  final String message;

  @override
  String toString() => 'PlaybackNetworkInterruptionException: $message';
}

/// One candidate attempt: starts playback for one server and completes with
/// a value (e.g. the winning server/session) only when playback is actually
/// playable, or throws on failure. It must honour [AttemptCancellationToken]
/// by stopping its player when cancelled.
typedef PlaybackAttempt<T> = Future<T> Function(AttemptCancellationToken token);

class _RaceEntry<T> {
  _RaceEntry(this.index, this.token);

  final int index;
  final AttemptCancellationToken token;
  Timer? timer;
  bool settled = false;
}

/// Runs candidate attempts in parallel and resolves with the first success.
///
/// Semantics:
///  * At most `config.maxParallel` attempts run concurrently; the first
///    batch starts synchronously inside [race].
///  * The first attempt to complete successfully wins. Its token is NOT
///    cancelled (the winner keeps playing); every loser token is cancelled
///    and late loser results/errors are ignored. There is never more than
///    one winner.
///  * An attempt that throws (including
///    [PlaybackNetworkInterruptionException]), throws synchronously, or
///    exceeds `config.attemptTimeout` is a failure: its token is cancelled
///    (timeout case) and the next candidate starts immediately, until
///    candidates run out.
///  * If every candidate fails, or there are no candidates, [race]
///    completes with `null`.
///  * [cancelAll] cancels all running attempts, never starts queued ones,
///    and completes the pending [race] future with `null`.
///  * The coordinator is reusable: after a race completes (win, all-fail,
///    or cancel), [race] may be called again (retry). Calling [race] while
///    one is already running throws a [StateError].
class PlaybackRaceCoordinator<T> {
  PlaybackRaceCoordinator({SmartPlaybackConfig config = const SmartPlaybackConfig()})
      : _config = config;

  final SmartPlaybackConfig _config;

  SmartPlaybackConfig get config => _config;

  bool _running = false;
  bool _finished = false;
  bool _pumping = false;
  List<PlaybackAttempt<T>> _attempts = <PlaybackAttempt<T>>[];
  int _nextIndex = 0;
  final Map<int, _RaceEntry<T>> _active = <int, _RaceEntry<T>>{};
  Completer<T?>? _result;
  void Function(int index)? _onAttemptStarted;
  void Function(int index, Object error)? _onAttemptFailed;
  void Function(int index)? _onAttemptTimeout;

  bool get isRunning => _running;

  /// Number of attempts currently in flight.
  int get activeCount => _active.length;

  int get _effectiveMaxParallel => _config.maxParallel < 1 ? 1 : _config.maxParallel;

  /// Starts the race. See class docs for semantics.
  ///
  /// Optional callbacks (exceptions thrown inside them are swallowed so
  /// they can never break the race):
  ///  * [onAttemptStarted]: an attempt slot was filled (index into
  ///    [attempts]); use it to mark the server fetching in a tracker.
  ///  * [onAttemptFailed]: an attempt failed with [error] (a
  ///    [TimeoutException] for attempt timeouts, otherwise whatever the
  ///    attempt threw, e.g. [PlaybackNetworkInterruptionException]).
  ///  * [onAttemptTimeout]: an attempt hit `config.attemptTimeout`
  ///    (fired in addition to [onAttemptFailed]).
  Future<T?> race(
    List<PlaybackAttempt<T>> attempts, {
    void Function(int index)? onAttemptStarted,
    void Function(int index, Object error)? onAttemptFailed,
    void Function(int index)? onAttemptTimeout,
  }) {
    if (_running) {
      throw StateError(
        'PlaybackRaceCoordinator.race() called while a race is already '
        'running. Await it or cancelAll() first.',
      );
    }
    _running = true;
    _finished = false;
    _pumping = false;
    // Copy so caller-side list mutation cannot affect the running race.
    _attempts = List<PlaybackAttempt<T>>.of(attempts);
    _nextIndex = 0;
    _active.clear();
    _result = Completer<T?>();
    _onAttemptStarted = onAttemptStarted;
    _onAttemptFailed = onAttemptFailed;
    _onAttemptTimeout = onAttemptTimeout;

    _pump();
    return _result!.future;
  }

  /// Cancels every running attempt, prevents queued attempts from starting,
  /// and completes the pending [race] future with `null`. No-op when no
  /// race is running. Safe to call repeatedly.
  void cancelAll() {
    if (!_running || _finished) return;
    _finished = true;
    final entries = List<_RaceEntry<T>>.of(_active.values);
    _active.clear();
    for (final entry in entries) {
      entry.timer?.cancel();
      entry.token.cancel();
    }
    _complete(null);
  }

  void _pump() {
    if (_pumping) return; // Outer pump loop will pick up freed slots.
    _pumping = true;
    try {
      while (!_finished &&
          _active.length < _effectiveMaxParallel &&
          _nextIndex < _attempts.length) {
        final index = _nextIndex;
        _nextIndex++;
        _startAttempt(index);
      }
    } finally {
      _pumping = false;
    }
    _maybeFinishAllFailed();
  }

  void _startAttempt(int index) {
    final token = AttemptCancellationToken();
    final entry = _RaceEntry<T>(index, token);
    _active[index] = entry;
    _fireStarted(index);

    // The started-callback (or anything it triggered) may have cancelled
    // the whole race; do not start the player in that case.
    if (_finished) {
      _active.remove(index);
      return;
    }

    final timeout = _config.attemptTimeout;
    if (timeout > Duration.zero) {
      entry.timer = Timer(timeout, () => _handleTimeout(entry));
    }

    final Future<T> future;
    try {
      future = _attempts[index](token);
    } catch (error) {
      // Synchronous throw = immediate failure, refill with next candidate.
      _handleFailure(entry, error);
      return;
    }

    // Handlers are always attached, so late loser completions/errors are
    // consumed here and never surface as unhandled async errors.
    future.then(
      (value) => _handleSuccess(entry, value),
      onError: (Object error) => _handleFailure(entry, error),
    );
  }

  void _handleSuccess(_RaceEntry<T> entry, T value) {
    if (entry.settled || _finished) return; // Late/duplicate winner: ignore.
    entry.settled = true;
    entry.timer?.cancel();
    _active.remove(entry.index);
    _finished = true;

    // Cancel losers; the winner's token is deliberately left uncancelled.
    final losers = List<_RaceEntry<T>>.of(_active.values);
    _active.clear();
    for (final loser in losers) {
      loser.timer?.cancel();
      loser.token.cancel();
    }
    _complete(value);
  }

  void _handleFailure(_RaceEntry<T> entry, Object error) {
    if (entry.settled || _finished) return;
    entry.settled = true;
    entry.timer?.cancel();
    _active.remove(entry.index);
    _fireFailed(entry.index, error);
    _pump(); // Refill the freed slot with the next candidate.
  }

  void _handleTimeout(_RaceEntry<T> entry) {
    if (entry.settled || _finished) return;
    entry.settled = true;
    _active.remove(entry.index);
    entry.token.cancel();
    _fireTimeout(entry.index);
    _fireFailed(
      entry.index,
      TimeoutException(
        'Playback attempt ${entry.index} exceeded attemptTimeout',
        _config.attemptTimeout,
      ),
    );
    _pump(); // Refill the freed slot with the next candidate.
  }

  void _maybeFinishAllFailed() {
    if (_finished) return;
    if (_active.isEmpty && _nextIndex >= _attempts.length) {
      _finished = true;
      _complete(null);
    }
  }

  void _complete(T? value) {
    _running = false;
    final result = _result;
    _result = null;
    _onAttemptStarted = null;
    _onAttemptFailed = null;
    _onAttemptTimeout = null;
    if (result != null && !result.isCompleted) {
      result.complete(value);
    }
  }

  void _fireStarted(int index) {
    final callback = _onAttemptStarted;
    if (callback == null) return;
    try {
      callback(index);
    } catch (_) {
      // Observer callbacks must never break the race.
    }
  }

  void _fireFailed(int index, Object error) {
    final callback = _onAttemptFailed;
    if (callback == null) return;
    try {
      callback(index, error);
    } catch (_) {
      // Observer callbacks must never break the race.
    }
  }

  void _fireTimeout(int index) {
    final callback = _onAttemptTimeout;
    if (callback == null) return;
    try {
      callback(index);
    } catch (_) {
      // Observer callbacks must never break the race.
    }
  }
}

/// Source ids that are known to serve Hindi-dubbed content only.
///
/// Matching is exact after trimming and lower-casing (so `Play4U` matches,
/// `play4u-hd` does not).
const Set<String> kKnownHindiOnlySourceIds = <String>{
  'play4u',
  'hdhub4u',
  'netmirror',
};

/// Whether [sourceId] is a known Hindi-only source.
bool isKnownHindiOnlySourceId(String sourceId) {
  return kKnownHindiOnlySourceIds.contains(sourceId.trim().toLowerCase());
}

/// Immutable point-in-time view of one server's tracked attempt.
class ServerAttemptSnapshot {
  const ServerAttemptSnapshot({
    required this.serverId,
    required this.state,
    required this.manualState,
    required this.isConfirmedPlaying,
    required this.hasSlowHistory,
    required this.attemptCount,
    required this.failureCount,
    required this.timeoutCount,
    required this.blackScreenCount,
    required this.lastConfirmationLatency,
    required this.lastFailureReason,
  });

  final String serverId;
  final PlaybackAttemptState state;
  final ManualServerState manualState;

  /// True only while playing with confirmed progress > 0.25s.
  final bool isConfirmedPlaying;

  /// True if this server previously took longer than `fetchingGrace` to
  /// confirm playback (or was explicitly marked slow).
  final bool hasSlowHistory;

  final int attemptCount;

  /// Failures including black-screen failures (timeouts counted separately
  /// in [timeoutCount]).
  final int failureCount;
  final int timeoutCount;

  /// Black-screen failures, explicit and deadline-detected.
  final int blackScreenCount;

  /// Time from attempt start to first confirmed playback, last time it
  /// confirmed; null if it never has.
  final Duration? lastConfirmationLatency;

  final String? lastFailureReason;
}

class _ServerRecord {
  PlaybackAttemptState state = PlaybackAttemptState.idle;
  DateTime? attemptStartedAt;
  DateTime? stateEnteredAt;
  bool confirmed = false;
  bool slowHistory = false;
  int attemptCount = 0;
  int failureCount = 0;
  int timeoutCount = 0;
  int blackScreenCount = 0;
  Duration? lastConfirmationLatency;
  String? lastFailureReason;

  bool get isTerminal =>
      state == PlaybackAttemptState.failed ||
      state == PlaybackAttemptState.timeout;
}

/// Tracks per-server attempt state and derives manual-list state/order.
///
/// Lifecycle: a new attempt starts with [markFetching] (also the only way
/// to restart after failed/timeout, besides [reset]). Poster/buffering/
/// playing marks may also start an attempt implicitly from `idle`.
/// Late poster/buffering/playing events arriving after failed/timeout are
/// ignored, so a dead attempt cannot resurrect itself. [markFailed],
/// [markTimeout] and [markBlackScreen] always apply.
///
/// Time-based transitions (grace expiry -> timeout, black-screen deadline
/// -> failed) are applied by [evaluate], which every read method
/// ([stateOf], [manualStateOf], [isConfirmedPlaying], [snapshotOf],
/// [orderForManualSelection], [verifiedHindi]) calls first, so reads are
/// never stale. The integration layer should still poll [evaluate] (or a
/// read) periodically if it needs to react the moment a deadline passes.
///
/// A [clock] may be injected for tests; production uses [DateTime.now].
class ServerAttemptTracker {
  ServerAttemptTracker({
    SmartPlaybackConfig config = const SmartPlaybackConfig(),
    DateTime Function()? clock,
  })  : _config = config,
        _clock = clock ?? DateTime.now;

  final SmartPlaybackConfig _config;
  final DateTime Function() _clock;
  final Map<String, _ServerRecord> _records = <String, _ServerRecord>{};

  SmartPlaybackConfig get config => _config;

  /// Progress (seconds) that must be exceeded to confirm real playback.
  static const double confirmationProgressSeconds = 0.25;

  _ServerRecord _recordFor(String serverId) {
    return _records.putIfAbsent(serverId, () => _ServerRecord());
  }

  Duration _elapsedSince(DateTime? start, DateTime now) {
    if (start == null) return Duration.zero;
    final elapsed = now.difference(start);
    return elapsed.isNegative ? Duration.zero : elapsed;
  }

  void _enterState(_ServerRecord record, PlaybackAttemptState state, DateTime now) {
    if (record.state != state) {
      record.state = state;
      record.stateEnteredAt = now;
    }
  }

  void _beginAttempt(_ServerRecord record, DateTime now) {
    record.attemptCount++;
    record.attemptStartedAt = now;
    record.confirmed = false;
    record.lastFailureReason = null;
  }

  /// Starts a new attempt for [serverId] in `fetching`. Valid from any
  /// state; this is how a failed/timed-out server is retried. History
  /// (counts, slow history) is retained.
  void markFetching(String serverId) {
    final record = _recordFor(serverId);
    final now = _clock();
    _beginAttempt(record, now);
    record.state = PlaybackAttemptState.fetching;
    record.stateEnteredAt = now;
  }

  /// Poster/embed became visible. This is NOT playback and never confirms
  /// anything; it only means the attempt is progressing slowly.
  void markPosterVisible(String serverId) {
    final record = _recordFor(serverId);
    if (record.isTerminal) return; // Late event from a dead attempt.
    final now = _clock();
    if (record.state == PlaybackAttemptState.idle) _beginAttempt(record, now);
    _enterState(record, PlaybackAttemptState.posterVisible, now);
  }

  /// Player is buffering. Not a failure; protected by `bufferingGrace`.
  /// Also used for re-buffering after playback had started.
  void markBuffering(String serverId) {
    final record = _recordFor(serverId);
    if (record.isTerminal) return;
    final now = _clock();
    if (record.state == PlaybackAttemptState.idle) _beginAttempt(record, now);
    _enterState(record, PlaybackAttemptState.buffering, now);
  }

  /// Player reports playing at [progressSeconds].
  ///
  /// Playback is *confirmed* only when `progressSeconds > 0.25`, the
  /// progress is finite, and [durationSeconds] (when provided) is finite
  /// and > 0. Confirmation latches for the rest of the attempt, but
  /// [isConfirmedPlaying]/manual `working` additionally require the
  /// current state to be `playing` (re-buffering drops back to slow).
  void markPlaying(
    String serverId, {
    double progressSeconds = 0,
    double? durationSeconds,
  }) {
    final record = _recordFor(serverId);
    if (record.isTerminal) return;
    final now = _clock();
    if (record.state == PlaybackAttemptState.idle) _beginAttempt(record, now);
    _enterState(record, PlaybackAttemptState.playing, now);

    final durationValid = durationSeconds == null ||
        (durationSeconds.isFinite && durationSeconds > 0);
    final progressConfirms = progressSeconds.isFinite &&
        progressSeconds > confirmationProgressSeconds;
    if (progressConfirms && durationValid && !record.confirmed) {
      record.confirmed = true;
      final latency = _elapsedSince(record.attemptStartedAt, now);
      record.lastConfirmationLatency = latency;
      // Slow starter: took longer than the fetching grace to actually
      // play. A fast confirmation clears any earlier slow history.
      if (_config.fetchingGrace > Duration.zero) {
        record.slowHistory = latency > _config.fetchingGrace;
      }
    }
  }

  /// Definitive failure (e.g. embed error, title not found on this server,
  /// network interruption). Applies from any state.
  void markFailed(String serverId, {String? reason}) {
    final record = _recordFor(serverId);
    final now = _clock();
    if (record.state == PlaybackAttemptState.idle) _beginAttempt(record, now);
    if (record.state != PlaybackAttemptState.failed) {
      record.failureCount++;
    }
    record.lastFailureReason = reason;
    _enterState(record, PlaybackAttemptState.failed, now);
  }

  /// The attempt timed out. Applies from any state.
  void markTimeout(String serverId, {String? reason}) {
    final record = _recordFor(serverId);
    final now = _clock();
    if (record.state == PlaybackAttemptState.idle) _beginAttempt(record, now);
    if (record.state != PlaybackAttemptState.timeout) {
      record.timeoutCount++;
    }
    record.lastFailureReason = reason;
    _enterState(record, PlaybackAttemptState.timeout, now);
  }

  /// Black screen detected. Definitive failure: applies immediately from
  /// any state (including confirmed playing and inside grace periods).
  void markBlackScreen(String serverId) {
    final record = _recordFor(serverId);
    final now = _clock();
    if (record.state == PlaybackAttemptState.idle) _beginAttempt(record, now);
    if (record.state != PlaybackAttemptState.failed) {
      record.failureCount++;
      record.blackScreenCount++;
    }
    record.lastFailureReason = 'black-screen';
    _enterState(record, PlaybackAttemptState.failed, now);
  }

  /// Explicitly records that this server has been slow (e.g. from backend
  /// scoring). Cleared by a fast confirmed playback or [reset].
  void markSlowHistory(String serverId) {
    _recordFor(serverId).slowHistory = true;
  }

  /// Ends the current attempt and returns the server to `idle`, retaining
  /// history (slow history, counts). Failed/timeout are sticky and are NOT
  /// cleared by this; use [markFetching] to retry or [reset] to forget.
  void endAttempt(String serverId) {
    final record = _records[serverId];
    if (record == null || record.isTerminal) return;
    record.state = PlaybackAttemptState.idle;
    record.stateEnteredAt = _clock();
    record.attemptStartedAt = null;
    record.confirmed = false;
  }

  /// Forgets everything about [serverId]: back to idle/unverified, counts
  /// and slow history cleared.
  void reset(String serverId) {
    _records.remove(serverId);
  }

  /// Forgets every tracked server.
  void resetAll() {
    _records.clear();
  }

  /// Applies time-based transitions for [serverId] and returns its state:
  ///  * fetching/poster/buffering past its grace -> `timeout`;
  ///  * fetching/poster/unconfirmed-playing past `blackScreenTimeout`
  ///    from attempt start -> `failed` (black screen). This takes
  ///    precedence when both deadlines have passed. Buffering is exempt
  ///    from the black-screen deadline (spinner != black screen) and is
  ///    governed by `bufferingGrace` only.
  /// Exactly at a deadline the attempt is still within grace; it must be
  /// strictly past it. Confirmed playing never expires here.
  PlaybackAttemptState evaluate(String serverId) {
    final record = _records[serverId];
    if (record == null) return PlaybackAttemptState.idle;
    final state = record.state;
    if (state == PlaybackAttemptState.idle || record.isTerminal) return state;
    if (state == PlaybackAttemptState.playing && record.confirmed) {
      return state;
    }

    final now = _clock();
    final attemptElapsed = _elapsedSince(record.attemptStartedAt, now);
    final stateElapsed = _elapsedSince(record.stateEnteredAt, now);

    final blackScreenApplicable = state == PlaybackAttemptState.fetching ||
        state == PlaybackAttemptState.posterVisible ||
        state == PlaybackAttemptState.playing; // unconfirmed (checked above)
    if (blackScreenApplicable &&
        _config.blackScreenTimeout > Duration.zero &&
        attemptElapsed > _config.blackScreenTimeout) {
      record.failureCount++;
      record.blackScreenCount++;
      record.lastFailureReason = 'black-screen-timeout';
      _enterState(record, PlaybackAttemptState.failed, now);
      return record.state;
    }

    Duration? grace;
    if (state == PlaybackAttemptState.fetching) {
      grace = _config.fetchingGrace;
    } else if (state == PlaybackAttemptState.posterVisible) {
      grace = _config.posterGrace;
    } else if (state == PlaybackAttemptState.buffering) {
      grace = _config.bufferingGrace;
    }
    if (grace != null && grace > Duration.zero && stateElapsed > grace) {
      record.timeoutCount++;
      record.lastFailureReason = 'grace-expired';
      _enterState(record, PlaybackAttemptState.timeout, now);
    }
    return record.state;
  }

  /// Current attempt state (deadlines applied). Unknown server: `idle`.
  PlaybackAttemptState stateOf(String serverId) => evaluate(serverId);

  /// True only while actually playing with confirmed progress > 0.25s.
  bool isConfirmedPlaying(String serverId) {
    final record = _records[serverId];
    if (record == null) return false;
    evaluate(serverId);
    return record.state == PlaybackAttemptState.playing && record.confirmed;
  }

  bool hasSlowHistory(String serverId) {
    return _records[serverId]?.slowHistory ?? false;
  }

  /// Manual-list state derivation:
  ///  * `working`: confirmed playing only;
  ///  * `failed`: failed or timeout;
  ///  * `slow`: fetching/poster/buffering, or slow history;
  ///  * `unverified`: everything else (idle/unknown, and playing that has
  ///    not yet confirmed progress).
  ManualServerState manualStateOf(String serverId) {
    final record = _records[serverId];
    if (record == null) return ManualServerState.unverified;
    evaluate(serverId);
    final state = record.state;
    if (state == PlaybackAttemptState.playing && record.confirmed) {
      return ManualServerState.working;
    }
    if (record.isTerminal) return ManualServerState.failed;
    if (state == PlaybackAttemptState.fetching ||
        state == PlaybackAttemptState.posterVisible ||
        state == PlaybackAttemptState.buffering ||
        record.slowHistory) {
      return ManualServerState.slow;
    }
    return ManualServerState.unverified;
  }

  /// Orders [serverIds] for manual selection: working first, then slow,
  /// then unverified, failed last. Stable: servers in the same group keep
  /// their input order. Returns a new list; the input is not mutated.
  List<String> orderForManualSelection(List<String> serverIds) {
    int rank(String serverId) {
      switch (manualStateOf(serverId)) {
        case ManualServerState.working:
          return 0;
        case ManualServerState.slow:
          return 1;
        case ManualServerState.unverified:
          return 2;
        case ManualServerState.failed:
          return 3;
      }
    }

    final indexed = <MapEntry<int, String>>[
      for (var i = 0; i < serverIds.length; i++) MapEntry(i, serverIds[i]),
    ];
    indexed.sort((a, b) {
      final byRank = rank(a.value).compareTo(rank(b.value));
      return byRank != 0 ? byRank : a.key.compareTo(b.key);
    });
    return <String>[for (final entry in indexed) entry.value];
  }

  /// Whether Hindi audio is verified for this server.
  ///
  /// True only in Hindi mode ([hindiMode] must be the mode the attempt was
  /// started in) AND either playback is confirmed actually playing, or the
  /// source is a known Hindi-only source ([kKnownHindiOnlySourceIds]).
  /// Poster/embed/buffering never verify Hindi. [sourceId] defaults to
  /// [serverId]; pass it when the tracked server id differs from the
  /// provider/source id.
  bool verifiedHindi({
    required String serverId,
    required bool hindiMode,
    String? sourceId,
  }) {
    if (!hindiMode) return false;
    if (isKnownHindiOnlySourceId(sourceId ?? serverId)) return true;
    return isConfirmedPlaying(serverId);
  }

  /// Point-in-time snapshot (deadlines applied).
  ServerAttemptSnapshot snapshotOf(String serverId) {
    final record = _records[serverId];
    if (record == null) {
      return ServerAttemptSnapshot(
        serverId: serverId,
        state: PlaybackAttemptState.idle,
        manualState: ManualServerState.unverified,
        isConfirmedPlaying: false,
        hasSlowHistory: false,
        attemptCount: 0,
        failureCount: 0,
        timeoutCount: 0,
        blackScreenCount: 0,
        lastConfirmationLatency: null,
        lastFailureReason: null,
      );
    }
    evaluate(serverId);
    return ServerAttemptSnapshot(
      serverId: serverId,
      state: record.state,
      manualState: manualStateOf(serverId),
      isConfirmedPlaying:
          record.state == PlaybackAttemptState.playing && record.confirmed,
      hasSlowHistory: record.slowHistory,
      attemptCount: record.attemptCount,
      failureCount: record.failureCount,
      timeoutCount: record.timeoutCount,
      blackScreenCount: record.blackScreenCount,
      lastConfirmationLatency: record.lastConfirmationLatency,
      lastFailureReason: record.lastFailureReason,
    );
  }
}
