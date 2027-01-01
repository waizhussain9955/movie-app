/// Pure search-query cleaning (finding 60), split out of the search
/// screen so it can be unit-tested with plain `dart` — see
/// tool/search_query_test.dart.
///
/// Only a Hindi/Urdu/Dubbed phrase at the END of the query is a
/// language request ("Money Heist in Hindi"). The same word inside
/// a real title ("Hindi Medium", "Urdu ...") is part of the title
/// and must reach TMDB untouched, without switching the Hindi
/// filter on.
class CleanedSearchQuery {
  /// Title to send to TMDB.
  final String cleanTitle;

  /// True when a trailing language phrase was stripped.
  final bool targetedHindi;

  /// True when [cleanTitle] differs from the raw query, so the
  /// caller can fall back to the raw query on zero results.
  final bool stripped;

  const CleanedSearchQuery({
    required this.cleanTitle,
    required this.targetedHindi,
    required this.stripped,
  });
}

CleanedSearchQuery cleanSearchQuery(String rawInput) {
  final raw = rawInput.trim();
  var cleanTitle = raw;
  var targetedHindi = false;

  // Anchored to the end, longest phrases first. The loop handles
  // stacked suffixes ("... in hindi dubbed" -> "... in hindi" ->
  // "..."). A phrase is stripped only when a non-empty title
  // remains, so searching just "Hindi" searches for "Hindi".
  final trailingPatterns = <RegExp>[
    // Finding 260: bracket + dubbed version/audio forms.
    RegExp(r'\s*[\(\[]\s*(?:in\s+)?(?:hindi|urdu)(?:\s+dubbed)?\s*[\)\]][.!?]*$',
        caseSensitive: false),
    RegExp(r'\s+(?:in\s+)?hindi\s+dubbed\s+(?:version|audio)[.!?]*$',
        caseSensitive: false),
    RegExp(r'\s+(?:in\s+)?urdu\s+dubbed\s+(?:version|audio)[.!?]*$',
        caseSensitive: false),
    RegExp(r'\s+in\s+hindi\s+dubbed[.!?]*$', caseSensitive: false),
    RegExp(r'\s+hindi\s+dubbed[.!?]*$', caseSensitive: false),
    RegExp(r'\s+in\s+hindi[.!?]*$', caseSensitive: false),
    RegExp(r'\s+hindi\s+audio[.!?]*$', caseSensitive: false),
    RegExp(r'\s+hindi\s+version[.!?]*$', caseSensitive: false),
    RegExp(r'\s+in\s+urdu[.!?]*$', caseSensitive: false),
    RegExp(r'\s+urdu\s+dubbed[.!?]*$', caseSensitive: false),
    RegExp(r'\s+hindi[.!?]*$', caseSensitive: false),
    RegExp(r'\s+urdu[.!?]*$', caseSensitive: false),
    RegExp(r'\s+dubbed[.!?]*$', caseSensitive: false),
  ];

  var strippedSomething = true;
  while (strippedSomething) {
    strippedSomething = false;
    for (final pattern in trailingPatterns) {
      final match = pattern.firstMatch(cleanTitle);
      if (match == null) continue;
      final prefix = cleanTitle.substring(0, match.start).trim();
      if (prefix.isEmpty) continue;
      cleanTitle = prefix;
      targetedHindi = true;
      strippedSomething = true;
      break;
    }
  }

  // A dangling preposition is cleaned only when our own stripping
  // created it ("Heist in hindi dubbed" -> "Heist in" -> "Heist").
  // A title genuinely ending in in/of/the is left alone.
  if (targetedHindi) {
    // Finding 260: loop — 'in the Hindi' leaves 'in the' behind.
    final dangling = RegExp(r'\s+(in|of|the)$', caseSensitive: false);
    while (true) {
      final match = dangling.firstMatch(cleanTitle);
      if (match == null) break;
      final prefix = cleanTitle.substring(0, match.start).trim();
      if (prefix.isEmpty) break;
      cleanTitle = prefix;
    }
  }

  if (cleanTitle.isEmpty) {
    return CleanedSearchQuery(
      cleanTitle: raw,
      targetedHindi: false,
      stripped: false,
    );
  }
  return CleanedSearchQuery(
    cleanTitle: cleanTitle,
    targetedHindi: targetedHindi,
    stripped: cleanTitle != raw,
  );
}
