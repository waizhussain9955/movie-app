/// Pure parental-PIN brute-force lockout schedule (finding 82).
/// Kept dependency-free so it can be unit-checked from
/// tool/pin_lockout_test.dart without Flutter.
///
/// The first few wrong tries are free (a parent mistyping should
/// not be punished). At [kPinFreeAttempts] consecutive failures a
/// 1-minute wait starts, doubling on each further failure:
/// 1, 2, 4, 8, 16 minutes, capped at
/// [kPinMaxLockout]. A 4-digit PIN has only 10,000 combinations;
/// with this schedule guessing them all would take years, while
/// the real owner waits at most half an hour after a bad run.
const int kPinFreeAttempts = 5;
const Duration kPinMaxLockout = Duration(minutes: 30);

/// Lockout earned by [failedAttempts] consecutive wrong PINs.
/// Zero while the count is still within the free attempts.
Duration pinLockoutForAttempts(int failedAttempts) {
  if (failedAttempts < kPinFreeAttempts) return Duration.zero;
  final doublings = failedAttempts - kPinFreeAttempts;
  // 1 << 5 = 32 minutes already exceeds the cap; clamp the shift
  // so a huge stored count can never overflow.
  final minutes = doublings >= 5 ? 32 : (1 << doublings);
  final wait = Duration(minutes: minutes);
  return wait > kPinMaxLockout ? kPinMaxLockout : wait;
}

/// Time still to wait given a persisted lockout deadline
/// ([lockoutUntilMs], epoch milliseconds; null/0 = no lockout)
/// and the current time. A deadline in the past means no wait.
/// Finding 264: the wait is capped at [kPinMaxLockout] — a clock
/// moved backwards (or a corrupt deadline) must never lock the
/// owner out beyond the 30-minute design maximum.
Duration pinLockoutRemainingMs(int? lockoutUntilMs, int nowMs) {
  if (lockoutUntilMs == null || lockoutUntilMs <= nowMs) {
    return Duration.zero;
  }
  final remaining = Duration(milliseconds: lockoutUntilMs - nowMs);
  return remaining > kPinMaxLockout ? kPinMaxLockout : remaining;
}

/// Finding 265: failed attempts older than this stop counting
/// as consecutive.
const Duration kPinFailureExpiry = Duration(hours: 24);
