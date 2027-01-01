import '../lib/services/player/title_identity_logic.dart';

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
  // Abdul's screenshot: Recep Ivedik 8 page serving another film.
  check(
    'recep vs other film heading',
    TitleIdentityLogic.verdict(
        'Recep Ivedik 8 - Part 1: On Tab', 'Jawan (2023) Hindi Dubbed'),
    TitleVerdict.mismatch,
  );
  check(
    'same title with year and hindi suffix',
    TitleIdentityLogic.verdict('Minnal Murali',
        'Watch Minnal Murali (2021) Hindi Dubbed Online Free'),
    TitleVerdict.match,
  );
  check(
    'endgame heading',
    TitleIdentityLogic.verdict(
        'Avengers: Endgame', 'Watch Avengers: Endgame'),
    TitleVerdict.match,
  );
  check(
    'sequel number mismatch',
    TitleIdentityLogic.verdict('Recep Ivedik 8', 'Recep Ivedik 7'),
    TitleVerdict.mismatch,
  );
  check(
    'part mismatch',
    TitleIdentityLogic.verdict('Dune: Part Two', 'Dune Part 1'),
    TitleVerdict.mismatch,
  );
  check(
    'part word equals digit',
    TitleIdentityLogic.verdict('Dune: Part Two', 'Dune: Part 2 (2024)'),
    TitleVerdict.match,
  );
  check(
    'omitted sequel number is not mismatch',
    TitleIdentityLogic.verdict('Dune: Part Two', 'Dune'),
    TitleVerdict.match,
  );
  check(
    'site brand only is inconclusive',
    TitleIdentityLogic.verdict('Minnal Murali', 'Nxsha'),
    TitleVerdict.inconclusive,
  );
  check(
    'almost ready shell is inconclusive',
    TitleIdentityLogic.verdict('Avengers: Endgame', 'Almost Ready'),
    TitleVerdict.inconclusive,
  );
  check(
    'punctuation and case variant',
    TitleIdentityLogic.verdict(
        'Spider-Man: No Way Home', 'spider man no way home'),
    TitleVerdict.match,
  );
  check(
    'turkish diacritics',
    TitleIdentityLogic.verdict('Recep İvedik 8', 'Recep Ivedik 8'),
    TitleVerdict.match,
  );
  check(
    'candidates any match wins',
    TitleIdentityLogic.verdictForCandidates(
        'Minnal Murali', ['Nxsha', 'Watch Minnal Murali']),
    TitleVerdict.match,
  );
  check(
    'sequel subtitle is not a confirmed match',
    TitleIdentityLogic.verdict('Avatar', 'Avatar: The Way of Water'),
    TitleVerdict.inconclusive,
  );
  check(
    'part sequel under base name is not a confirmed match',
    TitleIdentityLogic.verdict('Dune', 'Dune: Part 2'),
    TitleVerdict.inconclusive,
  );
  check(
    'original title heading matches',
    TitleIdentityLogic.verdictForCandidates(
      'Money Heist',
      ['La Casa de Papel'],
      alsoExpectedTitles: ['La Casa de Papel'],
    ),
    TitleVerdict.match,
  );
  check(
    'wrong title still mismatches with original title known',
    TitleIdentityLogic.verdictForCandidates(
      'Money Heist',
      ['Jawan'],
      alsoExpectedTitles: ['La Casa de Papel'],
    ),
    TitleVerdict.mismatch,
  );
  check(
    'extract candidates',
    TitleIdentityLogic.extractCandidates(
            '<title>Watch Minnal Murali | Nxsha</title><h1>Minnal Murali</h1>')
        .length,
    2,
  );
  check(
    'extreme duration wrong film',
    TitleIdentityLogic.isExtremeDurationMismatch(
        expectedRuntimeMinutes: 95, durationSeconds: 3 * 3600 + 14 * 60),
    true,
  );
  check(
    'extended cut not rejected',
    TitleIdentityLogic.isExtremeDurationMismatch(
        expectedRuntimeMinutes: 120, durationSeconds: 150 * 60),
    false,
  );
  check(
    'unknown runtime not rejected',
    TitleIdentityLogic.isExtremeDurationMismatch(
        expectedRuntimeMinutes: null, durationSeconds: 3 * 3600),
    false,
  );

  check(
    'browser block open in chrome',
    TitleIdentityLogic.isBrowserBlocked('Please open in Chrome to watch'),
    true,
  );
  check(
    'browser block curly apostrophe',
    TitleIdentityLogic.isBrowserBlocked('Your browser can’t play this video'),
    true,
  );
  check(
    'browser block unsupported',
    TitleIdentityLogic.isBrowserBlocked('Unsupported browser'),
    true,
  );
  check(
    'normal player text not browser blocked',
    TitleIdentityLogic.isBrowserBlocked('Watch Minnal Murali Hindi Dubbed'),
    false,
  );

  // Inherit screenshot 2026-12-31: heading right, stream wrong.
  check(
    'stream name outvotes heading match',
    TitleIdentityLogic.verdictForPage('Inherit',
        candidates: ['Inherit'],
        strongCandidates: ['Diary of Victoria']),
    TitleVerdict.mismatch,
  );
  check(
    'stream name match wins',
    TitleIdentityLogic.verdictForPage('Inherit',
        candidates: ['Some Player'], strongCandidates: ['Inherit']),
    TitleVerdict.match,
  );
  check(
    'strong candidates extracted',
    TitleIdentityLogic.extractStrongCandidates(
            '<script type="application/ld+json">{"name":"Diary of Victoria"}</script>'
            '<video data-title="Diary of Victoria"></video>')
        .length,
    1,
  );
  check(
    'vertical long stream is wrong content',
    TitleIdentityLogic.isVerticalWrongContent(
        videoWidth: 540, videoHeight: 960, durationSeconds: 58 * 60),
    true,
  );
  check(
    'landscape film not vertical',
    TitleIdentityLogic.isVerticalWrongContent(
        videoWidth: 1280, videoHeight: 720, durationSeconds: 58 * 60),
    false,
  );
  check(
    '58m wrong film under 95m title rejected',
    TitleIdentityLogic.isExtremeDurationMismatch(
        expectedRuntimeMinutes: 95, durationSeconds: 58 * 60),
    true,
  );
  check(
    'episode runtime variance kept',
    TitleIdentityLogic.isExtremeDurationMismatch(
        expectedRuntimeMinutes: 95,
        durationSeconds: 58 * 60,
        isTv: true),
    false,
  );

  check(
    'episode name as stream title is a match for FROM',
    TitleIdentityLogic.verdictForPage('FROM',
        strongCandidates: ['Long Day\'s Journey Into Night'],
        alsoExpectedTitles: ['Long Day\'s Journey Into Night']),
    TitleVerdict.match,
  );

  if (_failures > 0) {
    throw StateError('$_failures title identity checks failed');
  }
  print('All title identity checks passed');
}
