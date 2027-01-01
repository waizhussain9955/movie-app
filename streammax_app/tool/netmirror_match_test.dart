// Standalone NetMirror match-scoring test (finding 71).
// Run from streammax_app/:  dart tool/netmirror_match_test.dart
// Exits non-zero on the first failed check.
import 'dart:io';

import '../lib/services/netmirror_match_logic.dart';

int _checks = 0;

void check(bool condition, String name) {
  _checks++;
  if (!condition) {
    stderr.writeln('FAIL: $name');
    exit(1);
  }
  stdout.writeln('ok: $name');
}

int pick(String full, List<String> candidates,
        {int? year, List<int?> years = const [], bool isTv = false, int? season}) =>
    bestNetMirrorMatchIndex(
      fullTitle: full,
      cleanTitle: full.split('(').first.split(':').first.trim(),
      candidates: candidates,
      queryYear: year,
      candidateYears: years,
      isTv: isTv,
      season: season,
    );

void main() {
  // Exact match wins even when it is not first (merged OTT batches).
  check(pick('Avengers: Endgame', ['Avengers', 'Avengers: Endgame']) == 1,
      'exact beats earlier franchise prefix');
  // No reasonable match -> -1, never the first result.
  check(pick('Avengers: Endgame', ['Iron Man', 'Thor']) == -1,
      'unrelated results rejected, no first-result play');
  // Empty titles are skipped (old contains-empty bug).
  check(pick('Dangal', ['', '   ', 'Dangal']) == 2, 'empty titles skipped');
  check(pick('Dangal', ['']) == -1, 'only empty title rejected');
  // Clean-prefix-only candidate is a different movie.
  check(pick('Avengers: Age of Ultron', ['Avengers']) == -1,
      'clean prefix alone rejected');
  check(
      pick('Avengers: Age of Ultron',
              ['Avengers Endgame: Encore', "Marvel's Avengers: Age Of Ultron"]) ==
          1,
      'alias-style full title beats encore');
  // Benign extras accepted, sequel extras rejected.
  check(pick('The Avengers', ["Marvel's The Avengers"]) == 0,
      'branding extra accepted');
  check(pick('Dangal', ['Dangal Returns']) == -1, 'sequel extra rejected');
  check(pick('Dangal', ['Dangal (2016)'], year: 2016) == 0,
      'trailing year exact accepted');
  // Year guard: remake with same title, wrong year rejected.
  check(pick('Dune', ['Dune'], year: 2021, years: [1984]) == -1,
      'wrong-year remake rejected');
  check(pick('Dune', ['Dune', 'Dune'], year: 2021, years: [1984, 2021]) == 1,
      'right-year candidate picked');
  // Season guard for TV.
  check(
      pick('Money Heist', ['Money Heist Season 2', 'Money Heist'],
              isTv: true, season: 1) ==
          1,
      'wrong-season candidate demoted');
  // Partial overlap never enough.
  check(pick('The Dark Knight Rises', ['The Dark Knight']) == -1,
      'missing subtitle rejected');

  // Findings 258-259: lone-year and accent titles match.
  check(pick('1917', ['1917'], year: 2019) == 0, 'lone year title matches');
  check(pick('2012', ['2012'], year: 2009) == 0, '2012 title matches');
  check(pick('Amélie', ['Amelie']) == 0, 'accent folded');
  check(pick('Léon', ['Leon']) == 0, 'leon accent folded');

  stdout.writeln('ALL $_checks CHECKS PASSED');
}
