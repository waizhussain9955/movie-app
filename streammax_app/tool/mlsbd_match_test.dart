// Standalone MLSBD matching + unaired-date test (findings 61-62).
// Run from streammax_app/:  dart tool/mlsbd_match_test.dart
// Exits non-zero on the first failed check.
import 'dart:io';

import '../lib/models/movie.dart';
import '../lib/providers/mlsbd_match_logic.dart';

int _checks = 0;

void check(bool condition, String name) {
  _checks++;
  if (!condition) {
    stderr.writeln('FAIL: $name');
    exit(1);
  }
  stdout.writeln('ok: $name');
}

void main() {
  // Real post for the query passes.
  check(
      mlsbdListingMatchesQuery(
        query: 'Game of Thrones',
        title:
            'Game of Thrones (2019) S08 Dual Audio [Hindi-English] Blu-Ray',
        href: 'https://mlsbd.co/game-of-thrones-2019-s08-dual-audio/',
      ),
      'matching post kept');

  // Taxonomy links never pass, even with a matching title.
  for (final path in [
    'category/dual-audio-hindi/',
    'tag/hindi/',
    'page/2/',
    'author/admin/',
    'genre/action/',
  ]) {
    check(
        !mlsbdListingMatchesQuery(
          query: 'Game of Thrones',
          title: 'Game of Thrones Dual Audio Hindi',
          href: 'https://mlsbd.co/$path',
        ),
        'excluded path $path');
  }

  // Unrelated sidebar post (dual audio, wrong title) is dropped.
  check(
      !mlsbdListingMatchesQuery(
        query: 'Game of Thrones',
        title: 'Avengers Endgame (2019) Dual Audio [Hindi-English]',
        href: 'https://mlsbd.co/avengers-endgame-2019-dual-audio/',
      ),
      'unrelated dual-audio post dropped');

  // Short query must match its token; plural drift is soft-matched.
  check(
      mlsbdListingMatchesQuery(
        query: 'Avenger',
        title: 'Avengers Endgame (2019) Hindi Dubbed',
        href: 'https://mlsbd.co/avengers-endgame-2019-hindi/',
      ),
      'short query prefix match');
  check(
      !mlsbdListingMatchesQuery(
        query: 'Dune',
        title: 'Avengers Endgame (2019) Hindi Dubbed',
        href: 'https://mlsbd.co/avengers-endgame-2019-hindi/',
      ),
      'short query mismatch dropped');

  // No year and no post-like slug: not a post.
  check(
      !mlsbdListingMatchesQuery(
        query: 'Dune',
        title: 'Dune Hindi',
        href: 'https://mlsbd.co/dune/',
      ),
      'bare slug without year dropped');

  // Unaired: future only; empty/unknown/today stay playable.
  final tomorrow = DateTime.now().add(const Duration(days: 30));
  final future =
      '${tomorrow.year}-${tomorrow.month.toString().padLeft(2, '0')}-${tomorrow.day.toString().padLeft(2, '0')}';
  check(isFutureAirDate(future), 'future air_date unaired');
  check(!isFutureAirDate('2019-04-14'), 'past air_date aired');
  check(!isFutureAirDate(''), 'empty air_date not blocked');
  check(!isFutureAirDate(null), 'null air_date not blocked');
  check(!isFutureAirDate('not-a-date'), 'bad air_date not blocked');
  check(
      Season.fromJson({
        'id': 1,
        'name': 'Season 2',
        'season_number': 2,
        'episode_count': 8,
        'air_date': future,
      }).isUnaired,
      'season air_date parsed');
  check(
      !Episode.fromJson({'id': 1, 'episode_number': 1}, 1).isUnaired,
      'episode without air_date playable');

  // TMDB size rewrite (finding 63).
  check(
      tmdbResizedUrl(
              'https://image.tmdb.org/t/p/original/abc.jpg', 'w780') ==
          'https://image.tmdb.org/t/p/w780/abc.jpg',
      'backdrop original -> w780');
  check(tmdbResizedUrl('https://example.com/x.jpg', 'w300') ==
      'https://example.com/x.jpg', 'non-TMDB url untouched');

  // Findings 266-267: sequel number hard gate, tight prefix.
  check(!mlsbdListingMatchesQuery(query: 'John Wick Chapter 4',
      title: 'John Wick Chapter 3 (2019) Dual Audio',
      href: 'https://mlsbd.co/john-wick-chapter-3-2019/'), 'chapter 3 rejected for 4');
  check(mlsbdListingMatchesQuery(query: 'John Wick Chapter 4',
      title: 'John Wick Chapter 4 (2023) Dual Audio',
      href: 'https://mlsbd.co/john-wick-chapter-4-2023/'), 'chapter 4 kept');
  check(!mlsbdListingMatchesQuery(query: 'Home',
      title: 'Homeland (2011) Dual Audio',
      href: 'https://mlsbd.co/homeland-2011-dual-audio/'), 'home not homeland');
  check(!mlsbdListingMatchesQuery(query: 'Dead',
      title: 'Deadpool (2016) Dual Audio',
      href: 'https://mlsbd.co/deadpool-2016-dual-audio/'), 'dead not deadpool');

  stdout.writeln('All $_checks checks passed.');
}
