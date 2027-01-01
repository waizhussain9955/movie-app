/// Pure HDHub4u watch-link selection (finding 108), split out of
/// the provider so it can be unit-tested with plain `dart` — see
/// tool/hdhub_watch_test.dart.
///
/// Per-episode rows on an HDHub4u post can carry DIFFERENT watch
/// URLs per episode. The old resolver rewrote every per-episode
/// label to "Watch (full season)" and took the first watch link,
/// so asking for S1E5 could open (and cache) E1's player. Labels
/// now keep their episode marker ("E05 - Watch") and selection
/// must match the requested episode; a shared season-player URL
/// is used only when every marked row really points at the same
/// URL.

/// Episode number from a per-episode label like "E05 - Watch",
/// or null when the label carries no episode marker.
int? episodeMarkerOfLabel(String label) {
  final m = RegExp(r'^E(\d{1,3})\b').firstMatch(label.trim());
  if (m == null) return null;
  return int.tryParse(m.group(1)!);
}

/// Picks the watch URL for the requested episode, or null when
/// the post has per-episode watch links but none for this
/// episode (the caller then tries the next listing instead of
/// playing the wrong episode).
String? pickHdHubWatchUrl(
  List<({String label, String url})> watchLinks, {
  required bool isTv,
  required int episode,
}) {
  if (watchLinks.isEmpty) return null;

  // Prefer an explicit "WATCH Online" / "PLAYER" link, keeping
  // the original order inside each group (List.sort is unstable).
  List<({String label, String url})> preferred(
      List<({String label, String url})> links) {
    final online = links
        .where((l) => l.label.toLowerCase().contains('watch online'))
        .toList();
    final rest = links
        .where((l) => !l.label.toLowerCase().contains('watch online'))
        .toList();
    return [...online, ...rest];
  }

  if (!isTv) return preferred(watchLinks).first.url;

  final marked = watchLinks
      .where((l) => episodeMarkerOfLabel(l.label) != null)
      .toList();
  if (marked.isEmpty) return preferred(watchLinks).first.url;

  final matching = marked
      .where((l) => episodeMarkerOfLabel(l.label) == episode)
      .toList();
  if (matching.isNotEmpty) return preferred(matching).first.url;

  // No row for this episode: only a genuinely shared season
  // player (every marked row = same URL) may stand in.
  final distinctUrls = marked.map((l) => l.url).toSet();
  if (distinctUrls.length == 1) return distinctUrls.first;
  return null;
}
