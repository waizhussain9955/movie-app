import 'package:http/http.dart' as http;

/// Resolves a Game of Thrones Hindi episode stream from PlayDesi.
///
/// Chain (verified live 2026-12-18): the PlayDesi episode page has no
/// player, only watch links to groundbanks.net/post.php?id=... Those
/// pages show a player only when arrived at from PlayDesi (Referer
/// check); direct visits show finance articles. The player page embeds
/// flow.tvlogy.to, whose page carries a direct HLS (m3u8) stream —
/// full episode, Hindi audio muxed in (S6E10: 67.5 min, 720x480).
class PlayDesiService {
  static const _ua =
      'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36';

  static String episodePageUrl(int season, int episode) =>
      'https://playdesi.tv/game-of-thrones-season-$season-hindi-'
      'episode-$episode-watch-online/';

  /// Returns the direct HLS stream URL for the episode, or null.
  static Future<String?> resolveGotHindiStream(
      int season, int episode) async {
    try {
      final pageUrl = episodePageUrl(season, episode);
      final page = await http
          .get(Uri.parse(pageUrl), headers: {'User-Agent': _ua})
          .timeout(const Duration(seconds: 20));
      if (page.statusCode != 200) return null;

      // Five watch links with consecutive ids; the 3rd (Dailymotion)
      // and 4th (NetFlix) carry the tvlogy player. Try all, in order
      // 3rd, 4th, then the rest.
      final ids = RegExp(r'groundbanks\.net/post\.php\?id=(\d+)')
          .allMatches(page.body)
          .map((m) => m.group(1)!)
          .toSet()
          .toList();
      if (ids.isEmpty) return null;
      final ordered = <String>[
        if (ids.length > 2) ids[2],
        if (ids.length > 3) ids[3],
        ...ids,
      ].toSet().toList();

      for (final id in ordered) {
        final stream = await _streamFromPost(id, pageUrl);
        if (stream != null) return stream;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static Future<String?> _streamFromPost(String id, String referer) async {
    try {
      final postUrl = 'https://groundbanks.net/post.php?id=$id';
      final post = await http.get(Uri.parse(postUrl), headers: {
        'User-Agent': _ua,
        'Referer': referer,
      }).timeout(const Duration(seconds: 20));
      if (post.statusCode != 200) return null;

      final embed = RegExp(
              r"""<iframe[^>]+src=['"](https://[^'"]*tvlogy[^'"]*)['"]""",
              caseSensitive: false)
          .firstMatch(post.body)
          ?.group(1);
      if (embed == null) return null;

      final embedPage = await http.get(Uri.parse(embed), headers: {
        'User-Agent': _ua,
        'Referer': postUrl,
      }).timeout(const Duration(seconds: 20));
      if (embedPage.statusCode != 200) return null;

      return RegExp(r"""https://[^\s"'<>]+\.m3u8[^\s"'<>]*""")
          .firstMatch(embedPage.body)
          ?.group(0);
    } catch (_) {
      return null;
    }
  }
}
