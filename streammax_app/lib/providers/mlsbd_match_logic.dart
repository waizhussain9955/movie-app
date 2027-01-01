/// Pure MLSBD search-result matching (finding 61).
///
/// The MLSBD search page carries sidebar/category/author/genre anchors
/// whose text mentions "Dual Audio"/"Hindi" just like real post titles.
/// A listing is only kept when its path is a post slug (not a taxonomy
/// page) AND its title/slug tokens actually match the query, so a search
/// for one title never returns unrelated dual-audio posts.

const Set<String> _excludedSegments = {
  'category',
  'tag',
  'page',
  'author',
  'genre',
};

const Set<String> _stopwords = {
  'the', 'a', 'an', 'of', 'and', 'or', 'in', 'on', 'to', 'for', 'with',
};

/// True when [href] points at a taxonomy/listing page instead of a post.
bool mlsbdIsExcludedPath(String href) {
  final uri = Uri.tryParse(href);
  final segments = (uri?.pathSegments ?? const <String>[])
      .map((s) => s.toLowerCase())
      .where((s) => s.isNotEmpty)
      .toList();
  if (segments.isEmpty) return true; // site root is never a post
  return segments.any(_excludedSegments.contains);
}

/// Significant lowercase tokens: stopwords dropped, 1-char noise dropped
/// (single digits kept, e.g. a sequel number).
List<String> mlsbdSignificantTokens(String text) {
  final raw = text
      .toLowerCase()
      .split(RegExp(r'[^a-z0-9]+'))
      .where((t) => t.isNotEmpty)
      .toList();
  final significant = raw
      .where((t) => !_stopwords.contains(t) && (t.length >= 2 || int.tryParse(t) != null))
      .toList();
  // A query of pure stopwords ("The") still has to match something.
  return significant.isEmpty ? raw : significant;
}

bool _tokenMatches(String queryToken, Set<String> listingTokens) {
  if (listingTokens.contains(queryToken)) return true;
  // Soft prefix match for plural/spelling drift ("avenger"/"avengers"),
  // only for tokens long enough that a prefix is meaningful.
  if (queryToken.length < 4) return false;
  // Finding 267: prefix drift only for a small length gap
  // (avenger/avengers), never home/homeland or dead/deadpool.
  return listingTokens.any((t) {
    if (t.length < 4) return false;
    final gap = (t.length - queryToken.length).abs();
    if (gap > 2) return false;
    return t.startsWith(queryToken) || queryToken.startsWith(t);
  });
}

/// Whether a candidate anchor is a real post for [query]: post-like path,
/// a year in the title or a multi-word post slug, and enough of the
/// query's significant tokens present in the title/slug. Short queries
/// are strict on their one token; longer ones may miss a token or two.
bool mlsbdListingMatchesQuery({
  required String query,
  required String title,
  required String href,
}) {
  if (mlsbdIsExcludedPath(href)) return false;
  final slug = (Uri.tryParse(href)?.pathSegments ?? const <String>[])
      .where((s) => s.isNotEmpty)
      .join('-');
  final hasYear = RegExp(r'\b(19|20)\d{2}\b').hasMatch(title) ||
      RegExp(r'(^|-)(19|20)\d{2}(-|$)').hasMatch(slug);
  final isPostSlug = slug.contains('-') && slug.length >= 8;
  if (!hasYear && !isPostSlug) return false;

  final queryTokens = mlsbdSignificantTokens(query).toSet();
  if (queryTokens.isEmpty) return false;
  final listingTokens = <String>{
    ...mlsbdSignificantTokens(title),
    ...mlsbdSignificantTokens(slug.replaceAll('-', ' ')),
  };
  // Finding 266: a number token (sequel/part/year) is a hard
  // gate — Chapter 4 must never pass a Chapter 3 listing.
  final numberTokens =
      queryTokens.where((t) => int.tryParse(t) != null).toList();
  if (numberTokens.any((t) => !listingTokens.contains(t))) {
    return false;
  }
  final matched =
      queryTokens.where((t) => _tokenMatches(t, listingTokens)).length;
  // 1 token: must match. 2: both. 3-4: all but one. 5+: at least 60%.
  final needed = queryTokens.length <= 2
      ? queryTokens.length
      : (queryTokens.length * 0.6).ceil();
  return matched >= needed;
}
