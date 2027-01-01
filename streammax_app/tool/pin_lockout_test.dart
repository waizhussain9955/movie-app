// Finding 82: PIN lockout schedule checks.
// Run: dart tool/pin_lockout_test.dart
import '../lib/services/pin_lockout_logic.dart';

void check(bool actual, bool expected, String label) {
  if (actual != expected) {
    throw StateError('FAIL $label: got $actual want $expected');
  }
}

void main() {
  // Free attempts: no lockout for the first 4 failures.
  check(pinLockoutForAttempts(0) == Duration.zero, true, '0 free');
  check(pinLockoutForAttempts(4) == Duration.zero, true, '4 free');
  // Escalation: 5th failure locks 1 minute, then doubles.
  check(pinLockoutForAttempts(5) == const Duration(minutes: 1), true,
      '5th = 1m');
  check(pinLockoutForAttempts(6) == const Duration(minutes: 2), true,
      '6th = 2m');
  check(pinLockoutForAttempts(7) == const Duration(minutes: 4), true,
      '7th = 4m');
  check(pinLockoutForAttempts(9) == const Duration(minutes: 16), true,
      '9th = 16m');
  // Cap: never more than 30 minutes, even for a huge stored count.
  check(pinLockoutForAttempts(10) == const Duration(minutes: 30), true,
      '10th capped');
  check(pinLockoutForAttempts(100000) == const Duration(minutes: 30),
      true, 'huge capped');

  // Remaining-time math.
  check(pinLockoutRemainingMs(null, 1000) == Duration.zero, true,
      'no deadline');
  check(pinLockoutRemainingMs(0, 1000) == Duration.zero, true,
      'zero deadline');
  check(pinLockoutRemainingMs(500, 1000) == Duration.zero, true,
      'past deadline');
  check(
      pinLockoutRemainingMs(61000, 1000) ==
          const Duration(seconds: 60),
      true,
      '60s left');

  // Finding 264: remaining capped at 30 minutes.
  check(pinLockoutRemainingMs(1000 + 86400000 * 365, 1000) ==
      const Duration(minutes: 30), true, 'remaining capped');
  // ignore: avoid_print
  print('pin_lockout_test: all checks passed');
}
