// Finding 108: HDHub4u per-episode watch-link selection must
// match the requested episode; a shared season-player URL is
// used only when every marked row points at the same URL.
// Run: dart tool/hdhub_watch_test.dart
import '../lib/providers/hdhub_watch_logic.dart';

void check(Object? actual, Object? expected, String label) {
  if (actual != expected) {
    throw StateError('FAIL $label: got $actual want $expected');
  }
}

void main() {
  check(episodeMarkerOfLabel('E05 - Watch'), 5, 'marker parse');
  check(episodeMarkerOfLabel('WATCH Online'), null, 'no marker');
  check(episodeMarkerOfLabel('Watch (full season)'), null, 'legacy label');

  final perEpisode = [
    (label: 'E01 - Watch', url: 'https://hdplay4u.net/e1'),
    (label: 'E02 - Watch', url: 'https://hdplay4u.net/e2'),
    (label: 'E05 - Watch', url: 'https://hdplay4u.net/e5'),
  ];
  check(pickHdHubWatchUrl(perEpisode, isTv: true, episode: 5),
      'https://hdplay4u.net/e5', 'requested episode wins, not first');
  check(pickHdHubWatchUrl(perEpisode, isTv: true, episode: 3), null,
      'missing episode with distinct urls = no wrong-episode fallback');

  final shared = [
    (label: 'E01 - Watch', url: 'https://hdplay4u.net/season'),
    (label: 'E02 - Watch', url: 'https://hdplay4u.net/season'),
  ];
  check(pickHdHubWatchUrl(shared, isTv: true, episode: 7),
      'https://hdplay4u.net/season', 'shared season player stands in');

  final unmarked = [
    (label: 'PLAYER-2', url: 'https://hdstream4u.com/x'),
    (label: 'WATCH Online', url: 'https://playdrive.vip/y'),
  ];
  check(pickHdHubWatchUrl(unmarked, isTv: true, episode: 2),
      'https://playdrive.vip/y', 'unmarked prefers watch online');
  check(pickHdHubWatchUrl(unmarked, isTv: false, episode: 1),
      'https://playdrive.vip/y', 'movie prefers watch online');
  check(pickHdHubWatchUrl(const [], isTv: true, episode: 1), null, 'empty');
  print('hdhub_watch_test: all checks passed');
}
