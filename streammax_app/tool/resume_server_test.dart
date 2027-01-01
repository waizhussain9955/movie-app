import '../lib/services/resume_server_logic.dart';

int _failures = 0;

void check(String name, Object? actual, Object? expected) {
  if (actual == expected) {
    print('PASS $name');
  } else {
    _failures++;
    print('FAIL $name: got $actual, want $expected');
  }
}

void main() {
  // Abdul 2026-12-31: last-played server resume timing.
  check('no fails is first attempt',
      ResumeServerLogic.attemptFromFails(0), 1);
  check('one fail is second attempt',
      ResumeServerLogic.attemptFromFails(1), 2);
  check('negative fails clamp to first',
      ResumeServerLogic.attemptFromFails(-3), 1);
  // Outer caps while progress keeps arriving: 20/10 resume
  // rule unchanged, normal cap 12s.
  check(
      'first resume cap 20s',
      ResumeServerLogic.watchdogSeconds(
          isResumeServer: true, resumeAttempt: 1),
      20);
  check(
      'second resume cap 10s',
      ResumeServerLogic.watchdogSeconds(
          isResumeServer: true, resumeAttempt: 2),
      10);
  check(
      'third resume cap still 10s',
      ResumeServerLogic.watchdogSeconds(
          isResumeServer: true, resumeAttempt: 3),
      10);
  check(
      'normal server cap 12s',
      ResumeServerLogic.watchdogSeconds(
          isResumeServer: false, resumeAttempt: 1),
      12);
  check(
      'fallback server cap 12s',
      ResumeServerLogic.watchdogSeconds(
          isResumeServer: false, resumeAttempt: 2),
      12);
  // No progress at all: switch early, dead server does not
  // eat the full cap.
  check(
      'normal no-progress switches at 7s',
      ResumeServerLogic.noProgressSeconds(
          isResumeServer: false, resumeAttempt: 1),
      7);
  check(
      'first resume no-progress switches at 12s',
      ResumeServerLogic.noProgressSeconds(
          isResumeServer: true, resumeAttempt: 1),
      12);
  check(
      'second resume no-progress switches at 8s',
      ResumeServerLogic.noProgressSeconds(
          isResumeServer: true, resumeAttempt: 2),
      8);
  // Progress pushes the deadline, capped, never backwards.
  check(
      'loading progress at 6s extends 7s deadline to 9s',
      ResumeServerLogic.extendedDeadlineSeconds(
          currentDeadlineSeconds: 7,
          elapsedSeconds: 6,
          level: ResumeServerLogic.progressLoading,
          capSeconds: 12),
      9.0);
  check(
      'near-play progress at 6s extends to 11s',
      ResumeServerLogic.extendedDeadlineSeconds(
          currentDeadlineSeconds: 7,
          elapsedSeconds: 6,
          level: ResumeServerLogic.progressNearPlay,
          capSeconds: 12),
      11.0);
  check(
      'progress never past cap',
      ResumeServerLogic.extendedDeadlineSeconds(
          currentDeadlineSeconds: 11,
          elapsedSeconds: 10,
          level: ResumeServerLogic.progressNearPlay,
          capSeconds: 12),
      12.0);
  check(
      'stale progress never moves deadline backwards',
      ResumeServerLogic.extendedDeadlineSeconds(
          currentDeadlineSeconds: 11,
          elapsedSeconds: 4,
          level: ResumeServerLogic.progressLoading,
          capSeconds: 12),
      11.0);
  check(
      'no progress earns no extension',
      ResumeServerLogic.extendedDeadlineSeconds(
          currentDeadlineSeconds: 7,
          elapsedSeconds: 6,
          level: ResumeServerLogic.progressNone,
          capSeconds: 12),
      7.0);
  check('near-play grace is 4s', ResumeServerLogic.nearPlayGraceSeconds, 4);
  check(
      'video-ready normal cap is 18s',
      ResumeServerLogic.capForVideoReady(
          isResumeServer: false, resumeAttempt: 1),
      18);
  check(
      'video-ready first resume keeps 20s',
      ResumeServerLogic.capForVideoReady(
          isResumeServer: true, resumeAttempt: 1),
      20);
  check(
      'video-ready second resume keeps 10s rule',
      ResumeServerLogic.capForVideoReady(
          isResumeServer: true, resumeAttempt: 2),
      10);

  if (_failures > 0) {
    throw StateError('$_failures resume-server checks failed');
  }
  print('All resume-server checks passed');
}
