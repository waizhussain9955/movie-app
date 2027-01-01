// Findings 88+89: imdbId round-trip + malformed-field tolerance.
// Run: dart tool/movie_parse_test.dart
import '../lib/models/movie.dart';

void check(bool actual, String label) {
  if (!actual) throw StateError('FAIL $label');
}

void main() {
  // 88: imdbId survives toJson -> fromJson.
  final movie = Movie(
    id: 299534,
    title: 'Avengers: Endgame',
    rating: 8.2,
    year: '2019',
    imdbId: 'tt4154796',
  );
  final restored = Movie.fromJson(movie.toJson());
  check(restored.imdbId == 'tt4154796', 'imdb round-trip');
  check(Movie.fromJson({'id': 1, 'imdb_id': 'tt0000001'}).imdbId ==
      'tt0000001', 'tmdb imdb_id accepted');
  check(Movie.fromJson({'id': 1}).imdbId == null, 'missing imdb is null');

  // 89: unexpected types degrade per field, never throw.
  final messy = Movie.fromJson({
    'id': '42',
    'title': 123,
    'rating': '7.5',
    'year': 2020,
    'runtime': 121.9,
    'isHindiDubbed': 'true',
    'genres': [
      {'name': 'Action'},
      'Drama',
      7,
      null,
      {'bad': true},
    ],
    'servers': [
      {'id': '1', 'name': 'S1', 'url': 'https://example.com/a'},
      'not-a-map',
      {'id': 2.0, 'name': 9, 'configId': 5},
      null,
    ],
  });
  check(messy.id == 42, 'string id');
  check(messy.title == '123', 'numeric title');
  check(messy.rating == 7.5, 'string rating');
  check(messy.runtime == 121, 'double runtime');
  check(messy.isHindiDubbed, 'string bool');
  check(messy.genres.length == 3, 'genres skip bad entries');
  check(messy.servers.length == 2, 'servers skip bad entries');
  check(messy.servers[1].configId == '5', 'numeric configId');

  final badRating = Movie.fromJson({'id': 1, 'vote_average': 'oops'});
  check(badRating.rating == 0.0, 'bad rating defaults');

  final season = Season.fromJson(
      {'id': '3', 'season_number': 2.0, 'episode_count': '8'});
  check(season.seasonNumber == 2 && season.episodeCount == 8, 'season safe');

  final episode = Episode.fromJson(
      {'id': 9, 'episode_number': '4', 'vote_average': '8.1'}, 1);
  check(episode.episodeNumber == 4 && episode.rating == 8.1, 'episode safe');

  // ignore: avoid_print
  print('movie_parse_test: all checks passed');
}
