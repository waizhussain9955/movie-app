// Plain-Dart checks for update_integrity_logic (finding 48).
// Run with: dart run tool/update_integrity_test.dart
import '../lib/services/update_integrity_logic.dart';

void check(bool actual, bool expected, String label) {
  if (actual != expected) {
    throw StateError('FAIL $label: got $actual, want $expected');
  }
}

void main() {
  // Status: only a full 200 is acceptable; 206 is partial content
  // and no Range header was ever sent.
  check(isAcceptableUpdateStatus(200), true, '200 ok');
  check(isAcceptableUpdateStatus(206), false, '206 rejected');
  check(isAcceptableUpdateStatus(404), false, '404 rejected');

  // Exact expected size wins over everything.
  check(
      updateSizeAcceptable(
          receivedBytes: 100, totalBytes: 0, expectedBytes: 100),
      true,
      'exact bytes match');
  check(
      updateSizeAcceptable(
          receivedBytes: 99, totalBytes: 99, expectedBytes: 100),
      false,
      'exact bytes mismatch');
  // Content-Length must match.
  check(updateSizeAcceptable(receivedBytes: 100, totalBytes: 100), true,
      'content-length match');
  check(updateSizeAcceptable(receivedBytes: 90, totalBytes: 100), false,
      'content-length short');
  // Chunked (no total): 90% of file_size_mb floor. 56.1 MB floor is
  // about 52.9 MB in bytes; a half download must fail, the real
  // 56.3 MB APK must pass.
  check(
      updateSizeAcceptable(
          receivedBytes: 30 * 1024 * 1024, totalBytes: 0, fileSizeMb: 56.1),
      false,
      'chunked truncated');
  check(
      updateSizeAcceptable(
          receivedBytes: 59000000, totalBytes: 0, fileSizeMb: 56.1),
      true,
      'chunked full');
  check(updateSizeAcceptable(receivedBytes: 0, totalBytes: 0), false,
      'empty rejected');
  check(updateSizeAcceptable(receivedBytes: 123, totalBytes: 0), true,
      'no size info passes size check');

  // ZIP structure: minimal fake APK = local header + EOCD record.
  final eocd = List<int>.filled(22, 0);
  eocd[0] = 0x50;
  eocd[1] = 0x4B;
  eocd[2] = 0x05;
  eocd[3] = 0x06;
  final whole = <int>[0x50, 0x4B, 0x03, 0x04, 1, 2, 3, 4, ...eocd];
  check(
      hasApkZipStructure(
          headBytes: whole.sublist(0, 4),
          tailBytes: whole,
          fileLength: whole.length),
      true,
      'zip ok');
  final truncated = whole.sublist(0, whole.length - 10);
  check(
      hasApkZipStructure(
          headBytes: truncated.sublist(0, 4),
          tailBytes: truncated,
          fileLength: truncated.length),
      false,
      'zip truncated');
  check(
      hasApkZipStructure(
          headBytes: const [0x3C, 0x68, 0x74, 0x6D], // "<htm" error page
          tailBytes: whole,
          fileLength: whole.length),
      false,
      'html error page rejected');

  // Finding 52: apk_url validation + soft version.json parses.
  check(
      isValidUpdateApkUrl(
          'https://github.com/waizhussain9955/movie-app/releases/download/v1.0.8/StreamMax.apk'),
      true,
      'github apk url ok');
  check(isValidUpdateApkUrl(''), false, 'empty apk url rejected');
  check(isValidUpdateApkUrl(null), false, 'missing apk url rejected');
  check(isValidUpdateApkUrl('http://github.com/x.apk'), false,
      'http apk url rejected');
  check(isValidUpdateApkUrl('https://evil.example.com/x.apk'), false,
      'unknown host rejected');
  check(isValidUpdateApkUrl('not a url'), false, 'garbage rejected');
  check(parseUpdateInt(9) == 9, true, 'int version_code');
  check(parseUpdateInt(9.0) == 9, true, 'double version_code');
  check(parseUpdateInt('9') == 9, true, 'string version_code');
  check(parseUpdateInt('x') == null, true, 'bad version_code null');
  check(parseUpdateBool(true), true, 'bool force');
  check(parseUpdateBool('true'), true, 'string force');
  check(parseUpdateBool('false'), false, 'string non-force');
  check(parseUpdateDouble('56.3') == 56.3, true, 'string size');

  // Finding 242: changelog as a string must not kill the check.
  check(
      parseUpdateChangelog('Bug fixes').join('|') == 'Bug fixes',
      true,
      'string changelog');
  check(
      parseUpdateChangelog('- One\n• Two\n\nThree').join('|') ==
          'One|Two|Three',
      true,
      'multiline bullet changelog');
  check(
      parseUpdateChangelog(['One', '', null, 2]).join('|') == 'One|2',
      true,
      'list changelog cleaned');
  check(parseUpdateChangelog(null).isEmpty, true, 'null changelog');
  check(parseUpdateChangelog(42).isEmpty, true, 'junk changelog');

  // Finding 84: fixed APK name + stale-APK recognition. The
  // remote version_name must never reach the file path, and only
  // our own update APKs are cleanup candidates.
  check(kUpdateApkFileName == 'streammax_update.apk', true,
      'fixed apk name');
  check(isStaleUpdateApkName('streammax_update.apk'), true,
      'fixed name stale');
  check(isStaleUpdateApkName('StreamMax_v1.0.7.apk'), true,
      'old versioned apk stale');
  check(isStaleUpdateApkName('StreamMax_v../../evil.apk'), true,
      'crafted old name still ours to delete');
  check(isStaleUpdateApkName('movie.mp4'), false, 'movie kept');
  check(isStaleUpdateApkName('other.apk'), false, 'foreign apk kept');
  check(isStaleUpdateApkName('StreamMax_v1.0.7.apk.part'), false,
      'partial suffix kept');

  // Findings 261-262.
  check(parseUpdateInt('Infinity') == null, true, 'infinity int null');
  check(parseUpdateInt('NaN') == null, true, 'nan int null');
  check(parseUpdateInt(1e999) == null, true, 'huge int null');
  check(parseUpdateDouble('Infinity') == null, true, 'infinity double null');
  check(updateSizeAcceptable(receivedBytes: 100, totalBytes: 0,
      fileSizeMb: double.infinity), true, 'infinity size no floor');
  check(isValidUpdateApkUrl('https://www.9771.help/downloads/StreamMax.apk'),
      true, 'www host trusted');
  check(isValidUpdateApkUrl('https://downloads.9771.help/StreamMax.apk'),
      true, 'downloads host trusted');
  check(isValidUpdateApkUrl('https://evil9771.help/StreamMax.apk'),
      false, 'lookalike host rejected');

  // ignore: avoid_print
  print('update_integrity_test: all checks passed');
}
