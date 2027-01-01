import '../lib/services/episode_server_logic.dart';
import '../lib/services/server_config.dart';

void check(bool ok, String label) {
  if (!ok) throw StateError('FAIL: $label');
}

void main() {
  check(ServerConfig.visibleCount(hindi: true) == 3, 'Hindi visible 3');
  check(ServerConfig.visibleCount(hindi: false) == 3, 'English visible 3');

  const pool = ['play4u', 'vumeto', 'vidrift', 'ollyembed'];
  check(
    EpisodeServerLogic.startIndex(pool, 'vidrift') == 2,
    'selected Server 3 stays first on next episode',
  );
  check(
    EpisodeServerLogic.startIndex(pool, 'missing') == 0,
    'missing selected server falls to ranked backup',
  );
  check(
    EpisodeServerLogic.startIndex(pool, null) == 0,
    'no selection uses ranked first',
  );
  check(
    EpisodeServerLogic.startIndex(const [], 'vidrift') == 0,
    'empty pool safe',
  );
  check(
    EpisodeServerLogic.shouldFallbackDespitePin(userPinned: true, isTv: true),
    'series selected server failure falls to backup',
  );
  check(
    !EpisodeServerLogic.shouldFallbackDespitePin(userPinned: true, isTv: false),
    'movie manual pin unchanged',
  );
  print('episode_server_test: all checks passed');
}
