// Standalone search-query cleaner test (finding 60).
// Run from streammax_app/:  dart tool/search_query_test.dart
// Exits non-zero on the first failed check.
import 'dart:io';

import '../lib/services/search_query_logic.dart';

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
  // Real titles containing the word are untouched, filter stays off.
  var q = cleanSearchQuery('Hindi Medium');
  check(q.cleanTitle == 'Hindi Medium', 'Hindi Medium title kept whole');
  check(!q.targetedHindi, 'Hindi Medium does not enable Hindi filter');
  check(!q.stripped, 'Hindi Medium not stripped');

  q = cleanSearchQuery('Urdu Academy');
  check(q.cleanTitle == 'Urdu Academy', 'leading Urdu kept');
  check(!q.targetedHindi, 'leading Urdu no filter');

  q = cleanSearchQuery('The Dubbed Club');
  check(q.cleanTitle == 'The Dubbed Club', 'middle Dubbed kept');

  // Trailing language phrases still strip and target Hindi.
  q = cleanSearchQuery('Money Heist in Hindi');
  check(q.cleanTitle == 'Money Heist', 'trailing in Hindi stripped');
  check(q.targetedHindi && q.stripped, 'trailing in Hindi targets Hindi');

  q = cleanSearchQuery('Avengers Hindi Dubbed');
  check(q.cleanTitle == 'Avengers', 'trailing Hindi Dubbed stripped');

  q = cleanSearchQuery('Heist in hindi dubbed');
  check(q.cleanTitle == 'Heist', 'stacked suffix + dangling in cleaned');

  q = cleanSearchQuery('Squid Game urdu');
  check(q.cleanTitle == 'Squid Game', 'trailing urdu stripped');
  check(q.targetedHindi, 'trailing urdu targets Hindi filter');

  q = cleanSearchQuery('Fight Club dubbed');
  check(q.cleanTitle == 'Fight Club', 'trailing dubbed stripped');

  // Title ending in in/of/the without a language phrase is kept.
  q = cleanSearchQuery('Man of');
  check(q.cleanTitle == 'Man of', 'dangling of kept without Hindi strip');
  q = cleanSearchQuery('Winnie the');
  check(q.cleanTitle == 'Winnie the', 'dangling the kept');

  // Finding 260 forms.
  q = cleanSearchQuery('Money Heist (Hindi)');
  check(q.cleanTitle == 'Money Heist' && q.targetedHindi, 'bracket hindi');
  q = cleanSearchQuery('Money Heist hindi dubbed version');
  check(q.cleanTitle == 'Money Heist' && q.targetedHindi, 'dubbed version');
  q = cleanSearchQuery('Money Heist hindi dubbed audio');
  check(q.cleanTitle == 'Money Heist' && q.targetedHindi, 'dubbed audio');
  q = cleanSearchQuery('Money Heist in the Hindi');
  check(q.cleanTitle == 'Money Heist', 'double preposition cleaned');

  // Bare language word searches for itself.
  q = cleanSearchQuery('Hindi');
  check(q.cleanTitle == 'Hindi', 'bare Hindi kept as title');
  check(!q.targetedHindi, 'bare Hindi no filter');

  // Plain title unchanged.
  q = cleanSearchQuery('The Dark Knight');
  check(q.cleanTitle == 'The Dark Knight', 'plain title unchanged');
  check(!q.stripped && !q.targetedHindi, 'plain title no strip/filter');

  stdout.writeln('ALL $_checks CHECKS PASSED');
}
