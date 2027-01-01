// Findings 96/98/99: exact-alias title match (no substring),
// Hindi Watch server detection (all watch hosts + configId),
// and visible-position server display names.
// Run: dart tool/title_watch_server_test.dart
import '../lib/models/movie.dart';

void check(bool actual, bool expected, String label) {
  if (actual != expected) {
    throw StateError('FAIL $label: got $actual want $expected');
  }
}

StreamServer server(String name, String url, [String? configId]) =>
    StreamServer(id: 1, name: name, quality: 'HD', url: url, configId: configId);

void main() {
  // 96: exact alias only.
  check(
      titlesMatchExactAlias(titleA: 'It', titleB: 'It Chapter Two'),
      false,
      'short title substring must not match');
  check(
      titlesMatchExactAlias(titleA: 'The Matrix', titleB: 'Matrix (1999)'),
      true,
      'article + year normalize');
  check(
      titlesMatchExactAlias(
          titleA: 'Money Heist',
          titleB: 'La Casa de Papel',
          originalTitleB: 'Money Heist'),
      true,
      'original-title alias');
  check(titlesMatchExactAlias(titleA: '', titleB: ''), false, 'empty no match');
  check(
      titlesMatchExactAlias(titleA: 'Dune', titleB: 'Dune: Part Two'),
      false,
      'sequel is not exact');

  // 99: every watch host, configId first, no lookalikes.
  for (final host in hindiWatchHosts) {
    check(isHindiWatchServer(server('S', 'https://$host/watch/1')), true,
        'watch host $host');
  }
  check(
      isHindiWatchServer(
          server('S', 'https://cdn.example.com/x.m3u8', 'hdhub4u')),
      true,
      'configId hdhub4u');
  check(
      isHindiWatchServer(
          server('S', 'https://cdn.example.com/x.m3u8', 'play4u')),
      true,
      'configId play4u');
  check(
      isHindiWatchServer(
          server('S', 'https://hdplay4u.net.evil.example/watch')),
      false,
      'lookalike host');
  check(
      isHindiWatchServer(
          server('S', 'https://example.com/hdplay4u.net/watch')),
      false,
      'host string in path');
  check(isHindiWatchServer(server('S', 'https://vidlink.pro/movie/1')),
      false, 'normal embed');

  // 98: visible number replaces pool number; ad-hoc names untouched.
  check(
      serverDisplayName(server('Server 9 (VidLink)', 'https://x'), 5) ==
          'Server 6 (VidLink)',
      true,
      'pool 9 shown as visible 6');
  check(
      serverDisplayName(
              server('Hindi — HDHub4u Watch', 'https://hdplay4u.net'), 5) ==
          'Hindi — HDHub4u Watch',
      true,
      'ad-hoc name unchanged');

  print('title_watch_server_test: all checks passed');
}
