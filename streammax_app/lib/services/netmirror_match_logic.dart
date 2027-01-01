/// Pure NetMirror title-match scoring (finding 71).
///
/// The old lookup took the first non-empty OTT batch and, when no
/// exact/clean/contains match was found, played the FIRST result —
/// a different movie. It also had the empty-title contains bug
/// (`cleanLower.contains('')` is always true), so a result with a
/// blank title could win. This scorer is used over the merged
/// results of all OTT batches: only a reasonable match (>=
/// [netMirrorMatchThreshold]) may play; anything else returns no
/// match and the server stays hidden.

/// Minimum score for a candidate to be accepted as the same title.
const int netMirrorMatchThreshold = 70;

/// Extra candidate words that do not change which movie it is
/// (edition / language / branding noise around the real title).
const Set<String> _benignExtraTokens = {
  'the',
  'marvels',
  'disney',
  'hindi',
  'urdu',
  'dubbed',
  'dual',
  'audio',
  'extended',
  'edition',
  'remastered',
  'encore',
  'uncut',
  'directors',
  'cut',
  'hd',
  'full',
  'movie',
};

/// Lowercase, punctuation-free, single-spaced title form.
/// Returns '' for blank/punctuation-only titles.
const Map<String, String> _accentFold = {
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'æ': 'ae',
  'ç': 'c', 'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e',
  'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i',
  'ñ': 'n', 'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o',
  'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u',
  'ý': 'y', 'ÿ': 'y', 'ß': 'ss', 'ł': 'l', 'đ': 'd', 'œ': 'oe',
};

String normalizeNetMirrorTitle(String raw) {
  var s = raw.toLowerCase().replaceAll('&', ' and ');
  // Finding 259: fold accents (Amélie -> amelie) before stripping
  // punctuation, else the token breaks into 'am lie'.
  s = s.split('').map((c) => _accentFold[c] ?? c).join();
  s = s.replaceAll(RegExp(r"['’]"), '');
  s = s.replaceAll(RegExp(r'[^a-z0-9]+'), ' ');
  return s.trim().replaceAll(RegExp(r'\s+'), ' ');
}

int? _trailingYear(String normalized) {
  final parts = normalized.split(' ');
  if (parts.isEmpty) return null;
  final last = parts.last;
  if (last.length != 4) return null;
  final year = int.tryParse(last);
  if (year == null || year < 1900 || year > 2100) return null;
  return year;
}

String _stripTrailingYear(String normalized) {
  if (_trailingYear(normalized) == null) return normalized;
  final parts = normalized.split(' ');
  // Finding 258: a lone year IS the title (1917, 2012) — never
  // strip it into an empty title that can never match.
  if (parts.length <= 1) return normalized;
  parts.removeLast();
  return parts.join(' ');
}

int? _seasonInTitle(String normalized) {
  final m = RegExp(r'\bseason (\d{1,2})\b').firstMatch(normalized) ??
      RegExp(r'\bs(\d{1,2})\b').firstMatch(normalized);
  return m == null ? null : int.tryParse(m.group(1)!);
}

/// Scores one search candidate against the wanted title.
/// [fullTitle] is the complete title, [cleanTitle] the pre-colon
/// search form. [queryYear]/[candidateYear] are 4-digit years when
/// known. For TV, [season] penalizes a candidate that names a
/// different season. Empty titles always score -1 (never match).
int netMirrorMatchScore({
  required String fullTitle,
  required String cleanTitle,
  required String candidateTitle,
  int? queryYear,
  int? candidateYear,
  bool isTv = false,
  int? season,
}) {
  final full = _stripTrailingYear(normalizeNetMirrorTitle(fullTitle));
  final clean = _stripTrailingYear(normalizeNetMirrorTitle(cleanTitle));
  var cand = normalizeNetMirrorTitle(candidateTitle);
  if (full.isEmpty || cand.isEmpty) return -1;

  // Finding 258: a lone-year candidate title is not a year stamp.
  final candYear = candidateYear ??
      (cand.contains(' ') ? _trailingYear(cand) : null);
  cand = _stripTrailingYear(cand);
  if (cand.isEmpty) return -1;

  final fullTokens = full.split(' ');
  final candTokens = cand.split(' ');
  final fullSet = fullTokens.toSet();
  final candSet = candTokens.toSet();

  int score;
  if (cand == full) {
    score = 100;
  } else if (cand.contains(full)) {
    // Candidate carries the whole title plus extra words: fine when
    // the extras are edition/language/branding noise, risky when
    // they name a sequel/part ("Dangal Returns").
    final extras = candSet.difference(fullSet);
    score = extras.every(_benignExtraTokens.contains) ? 88 : 62;
  } else if (fullSet.every(candSet.contains)) {
    // All wanted words present, different order / extra words.
    final extras = candSet.difference(fullSet);
    score = extras.every(_benignExtraTokens.contains) ? 82 : 64;
  } else if (clean.isNotEmpty && cand == clean && clean != full) {
    // Only the pre-colon part matches ("Avengers" for
    // "Avengers: Age of Ultron"): a different movie, reject.
    score = 50;
  } else if (clean.isNotEmpty &&
      clean != full &&
      cand.contains(clean)) {
    // Shares the franchise prefix but not the subtitle.
    score = 45;
  } else {
    // Partial token overlap is never enough on its own.
    final shared = fullSet.intersection(candSet).length;
    final ratio = fullSet.isEmpty ? 0.0 : shared / fullSet.length;
    score = ratio >= 0.8 ? 60 : (ratio * 50).round();
  }

  // Year guard: same title, different year is a remake/reboot.
  if (queryYear != null && candYear != null) {
    score += candYear == queryYear ? 8 : -45;
  }

  // Season guard for TV candidates that name a season.
  if (isTv && season != null) {
    final candSeason = _seasonInTitle(cand);
    if (candSeason != null) {
      score += candSeason == season ? 5 : -45;
    }
  }

  return score;
}

/// Picks the best candidate index, or -1 when nothing reaches the
/// threshold. [candidates] are raw titles in merged-batch order;
/// ties keep the earlier candidate (stable, no first-result play
/// unless it actually matches).
int bestNetMirrorMatchIndex({
  required String fullTitle,
  required String cleanTitle,
  required List<String> candidates,
  List<int?> candidateYears = const [],
  int? queryYear,
  bool isTv = false,
  int? season,
}) {
  var bestIndex = -1;
  var bestScore = netMirrorMatchThreshold - 1;
  for (var i = 0; i < candidates.length; i++) {
    final title = candidates[i].trim();
    if (title.isEmpty) continue;
    final score = netMirrorMatchScore(
      fullTitle: fullTitle,
      cleanTitle: cleanTitle,
      candidateTitle: title,
      queryYear: queryYear,
      candidateYear: i < candidateYears.length ? candidateYears[i] : null,
      isTv: isTv,
      season: season,
    );
    if (score > bestScore) {
      bestScore = score;
      bestIndex = i;
    }
  }
  return bestIndex;
}
