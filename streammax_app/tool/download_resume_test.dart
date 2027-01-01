// Run: dart run tool/download_resume_test.dart
import '../lib/services/download_resume_logic.dart';

int _failures = 0;
void check(String name, bool ok) {
  if (!ok) {
    _failures++;
    print('FAIL: $name');
  }
}

void main() {
  // Near-complete early close: resume, never delete/fail.
  check(
      'short part resumes',
      dlPartVerdict(
              actualBytes: 990,
              expectedTotalBytes: 1000,
              receivedBytes: 990,
              writeFailed: false) ==
          DlPartVerdict.resumeSameSource);
  check(
      'exact part completes',
      dlPartVerdict(
              actualBytes: 1000,
              expectedTotalBytes: 1000,
              receivedBytes: 1000,
              writeFailed: false) ==
          DlPartVerdict.complete);
  check(
      'unknown total clean end completes',
      dlPartVerdict(
              actualBytes: 500,
              expectedTotalBytes: 0,
              receivedBytes: 500,
              writeFailed: false) ==
          DlPartVerdict.complete);
  check(
      'unknown total short disk resumes',
      dlPartVerdict(
              actualBytes: 480,
              expectedTotalBytes: 0,
              receivedBytes: 500,
              writeFailed: false) ==
          DlPartVerdict.resumeSameSource);
  check(
      'write failure unusable',
      dlPartVerdict(
              actualBytes: 990,
              expectedTotalBytes: 1000,
              receivedBytes: 990,
              writeFailed: true) ==
          DlPartVerdict.unusable);
  check(
      'over-total all received completes',
      dlPartVerdict(
              actualBytes: 1010,
              expectedTotalBytes: 1000,
              receivedBytes: 1010,
              writeFailed: false) ==
          DlPartVerdict.complete);

  // Progress resets the consecutive-failure budget.
  check('small progress no reset', !dlSessionMadeProgress(1024));
  check('real progress resets',
      dlSessionMadeProgress(dlProgressResetBytes));

  // Fresh signed URL identity.
  check(
      'same url ok',
      dlResumeIdentityOk(
          sameUrl: true,
          storedEtag: 'a',
          responseEtag: 'a',
          storedTotalBytes: 1000,
          responseTotalBytes: 1000));
  check(
      'same url changed etag rejected',
      !dlResumeIdentityOk(
          sameUrl: true,
          storedEtag: 'a',
          responseEtag: 'b',
          storedTotalBytes: 1000,
          responseTotalBytes: 1000));
  check(
      'fresh url etag match resumes',
      dlResumeIdentityOk(
          sameUrl: false,
          storedEtag: 'a',
          responseEtag: 'a',
          storedTotalBytes: 1000,
          responseTotalBytes: 1000));
  check(
      'fresh url total match resumes',
      dlResumeIdentityOk(
          sameUrl: false,
          storedEtag: null,
          responseEtag: null,
          storedTotalBytes: 1000,
          responseTotalBytes: 1000));
  check(
      'fresh url total mismatch rejected',
      !dlResumeIdentityOk(
          sameUrl: false,
          storedEtag: null,
          responseEtag: null,
          storedTotalBytes: 1000,
          responseTotalBytes: 2000));
  check(
      'fresh url no proof rejected',
      !dlResumeIdentityOk(
          sameUrl: false,
          storedEtag: null,
          responseEtag: null,
          storedTotalBytes: 0,
          responseTotalBytes: 1000));

  check('416 total parse',
      dlRangeNotSatisfiableTotal('bytes */12345') == 12345);
  check('416 total missing', dlRangeNotSatisfiableTotal(null) == 0);

  if (_failures > 0) {
    throw StateError('$_failures download resume checks failed');
  }
  print('download_resume_test: all checks passed');
}
