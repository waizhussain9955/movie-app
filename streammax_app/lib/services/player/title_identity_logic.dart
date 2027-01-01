/// Pure title-identity logic (no Flutter imports, so
/// tool/title_identity_test.dart can run it standalone).
///
/// Abdul's rule (2026-12-28): only show servers playing the same
/// title. An embed page that clearly names a different movie is
/// hidden for that title; a page that names nothing usable (JS-only
/// shell, site brand only, region block) is inconclusive and the
/// server stays listed — good servers must not hide on weak evidence.
enum TitleVerdict { match, mismatch, inconclusive }

class TitleIdentityLogic {
  /// Words that carry no title identity: site brands, player chrome,
  /// language/quality tags, and filler around the real title.
  static const Set<String> _filler = {
    'watch', 'watching', 'online', 'free', 'stream', 'streaming',
    'player', 'movie', 'movies', 'film', 'full', 'hd', 'quality',
    'hindi', 'dubbed', 'dub', 'english', 'subtitle', 'subtitles',
    'sub', 'audio', 'dual', 'multi', 'download', 'youre', 'you',
    'are', 'almost', 'ready', 'now', 'the', 'a', 'an',
    // Embed site brands seen in page titles/headings.
    'nxsha', 'vidlink', 'vidzee', 'vidsrc', 'videasy', 'smashy',
    'smashystream', '2embed', 'multiembed', 'play4u', 'vidfast',
    'netmirror', 'moviebox', 'hdhub4u', 'bingeapi', 'streamflix',
    'xxiku', 'embedmaster', 'viduki', 'vidcore', 'vidup',
    'screenscape',
  };

  /// Page text that means the embed refuses this browser/WebView
  /// outright (it will never play here, however long the user
  /// waits). A definite rejection, like a not-found page: the
  /// server is hidden for the title and playback falls back.
  static const List<String> browserBlockMarkers = [
    'open in chrome',
    "browser can't play",
    'browser cannot play',
    "can't play in this browser",
    'cannot play in this browser',
    'unsupported browser',
    'your browser is not supported',
    'use chrome',
    'switch to chrome',
    'playback not supported in this browser',
  ];

  /// True when [text] (visible page text, any case) carries a
  /// browser-block message. Curly apostrophes are normalised so
  /// "browser can’t play" matches too.
  static bool isBrowserBlocked(String text) {
    final lower = text.toLowerCase().replaceAll('’', "'");
    return browserBlockMarkers.any(lower.contains);
  }

  static const Map<String, String> _roman = {
    'ii': '2', 'iii': '3', 'iv': '4', 'v': '5', 'vi': '6',
    'vii': '7', 'viii': '8', 'ix': '9', 'x': '10',
    'one': '1', 'two': '2', 'three': '3', 'four': '4', 'five': '5',
    'six': '6', 'seven': '7', 'eight': '8', 'nine': '9', 'ten': '10',
  };

  static String _fold(String input) {
    var s = input.toLowerCase();
    const fold = {
      'ı': 'i', 'i̇': 'i', 'ş': 's', 'ğ': 'g', 'ü': 'u', 'ö': 'o',
      'ç': 'c', 'â': 'a', 'î': 'i', 'û': 'u', 'é': 'e', 'è': 'e',
      'á': 'a', 'à': 'a', 'í': 'i', 'ó': 'o', 'ú': 'u', 'ñ': 'n',
    };
    fold.forEach((k, v) => s = s.replaceAll(k, v));
    s = s.replaceAll(RegExp('[\u0300-\u036f]'), '');
    return s.replaceAll('&', ' and ');
  }

  /// Identity tokens of a title: lowercased, punctuation removed,
  /// years / language tags / site brands dropped, roman and word
  /// numerals normalised to digits so "Part Two" == "Part 2" and
  /// sequel numbers stay comparable.
  static List<String> tokens(String title) {
    final rawList = _fold(title)
        .replaceAll(RegExp(r"['’]"), '')
        .split(RegExp(r'[^a-z0-9]+'))
        .where((t) => t.isNotEmpty)
        .toList();
    // Finding 155: a lone year-number title (1917, 2012) keeps
    // its only token instead of becoming invisible to the guard.
    final raw = rawList;
    final out = <String>[];
    var skipNextNumber = false;
    for (final t in raw) {
      if (t == 'season' || t == 'episode') {
        skipNextNumber = true;
        continue;
      }
      if (RegExp(r'^[se]\d{1,2}$').hasMatch(t)) continue;
      final num = int.tryParse(t);
      if (num != null &&
          num >= 1900 &&
          num <= 2099 &&
          rawList.length > 1) {
        continue;
      }
      if (skipNextNumber && num != null) {
        skipNextNumber = false;
        continue;
      }
      skipNextNumber = false;
      final mapped = _roman[t] ?? t;
      if (_filler.contains(mapped)) continue;
      out.add(mapped);
    }
    return out;
  }

  static Set<String> _numbers(List<String> toks) =>
      toks.where((t) => int.tryParse(t) != null).toSet();

  /// Compare the expected catalogue title with one candidate string
  /// taken from a server page (document title / og:title / heading).
  ///
  /// Mismatch is returned only on clear evidence:
  /// - almost no token overlap with a meaningful candidate, or
  /// - same base title but a different sequel/part number
  ///   (Recep Ivedik 7 vs 8, Dune Part 1 vs Part 2).
  /// A candidate that simply omits the sequel number is not a
  /// mismatch (headings often shorten titles).
  static TitleVerdict verdict(String expectedTitle, String candidate) {
    final exp = tokens(expectedTitle).toSet();
    final cand = tokens(candidate).toSet();
    if (exp.isEmpty || cand.isEmpty) return TitleVerdict.inconclusive;

    final overlap = exp.intersection(cand).length / exp.length;
    final expNums = _numbers(exp.toList());
    final candNums = _numbers(cand.toList());
    final numberConflict = expNums.isNotEmpty &&
        candNums.isNotEmpty &&
        expNums.intersection(candNums).isEmpty;

    // Shortened heading ("Dune" for "Dune: Part Two"): every
    // candidate token belongs to the expected title.
    if (cand.difference(exp).isEmpty && !numberConflict) {
      return TitleVerdict.match;
    }
    if (overlap >= 0.6) {
      if (numberConflict) return TitleVerdict.mismatch;
      // Sequel-subtitle guard (Finding 41): the expected title is
      // fully present but the candidate adds a subtitle/part the
      // catalogue title does not have ("Avatar" vs "Avatar: The
      // Way of Water", "Dune" vs "Dune: Part 2"). That can be a
      // sequel serving under the base name, so it is not a
      // confirmed match — inconclusive only demotes the server
      // behind confirmed ones, it never hides it.
      final extra = cand.difference(exp);
      const sequelMarkers = {'part', 'chapter', 'volume', 'vol', 'book'};
      final hasSequelMarker = extra.any(sequelMarkers.contains) &&
          candNums.isNotEmpty &&
          expNums.isEmpty;
      final colon = candidate.indexOf(':');
      var subtitleExtra = false;
      if (colon > 0 && !expectedTitle.contains(':')) {
        final head = tokens(candidate.substring(0, colon)).toSet();
        final tail = tokens(candidate.substring(colon + 1)).toSet();
        subtitleExtra = head.isNotEmpty &&
            exp.containsAll(head) &&
            tail.difference(exp).isNotEmpty;
      }
      if (hasSequelMarker || subtitleExtra) {
        return TitleVerdict.inconclusive;
      }
      return TitleVerdict.match;
    }
    if (overlap <= 0.34) return TitleVerdict.mismatch;
    return TitleVerdict.inconclusive;
  }

  /// Verdict over several candidate strings from one page. Any clear
  /// match wins (pages also carry recommendation headings); a clear
  /// mismatch with no match anywhere is a mismatch.
  static TitleVerdict verdictForCandidates(
    String expectedTitle,
    Iterable<String> candidates, {
    // Other names the same title legitimately appears under:
    // TMDB original title ("La Casa de Papel" for Money Heist)
    // and the episode's own name. A candidate matching any of
    // them is a match, so a localized/original heading can no
    // longer read as a wrong movie (Finding 41).
    Iterable<String?> alsoExpectedTitles = const [],
  }) {
    final expectedTitles = <String>[
      expectedTitle,
      for (final t in alsoExpectedTitles)
        if (t != null && t.trim().isNotEmpty && t != expectedTitle) t,
    ];
    var sawMismatch = false;
    for (final c in candidates) {
      var candidateMismatch = false;
      for (final expected in expectedTitles) {
        final v = verdict(expected, c);
        if (v == TitleVerdict.match) return TitleVerdict.match;
        if (v == TitleVerdict.mismatch) candidateMismatch = true;
      }
      if (candidateMismatch) sawMismatch = true;
    }
    return sawMismatch
        ? TitleVerdict.mismatch
        : TitleVerdict.inconclusive;
  }

  /// Verdict for a whole embed page. [strongCandidates] name the
  /// actual stream (video title/aria/data-title, JSON-LD name,
  /// twitter:title); [candidates] are page chrome (document
  /// title / og:title / h1). Inherit screenshot (2026-12-31):
  /// heading said "Inherit" while the stream was "Diary of
  /// Victoria" — a heading match must never outvote a stream
  /// naming a different title, or the wrong server stays
  /// Server 1 forever and even records a success each open.
  static TitleVerdict verdictForPage(
    String expectedTitle, {
    Iterable<String> candidates = const [],
    Iterable<String> strongCandidates = const [],
    Iterable<String?> alsoExpectedTitles = const [],
  }) {
    final strong = verdictForCandidates(
      expectedTitle,
      strongCandidates,
      alsoExpectedTitles: alsoExpectedTitles,
    );
    if (strong != TitleVerdict.inconclusive) return strong;
    return verdictForCandidates(
      expectedTitle,
      candidates,
      alsoExpectedTitles: alsoExpectedTitles,
    );
  }

  /// Strong candidates from embed HTML: names attached to the
  /// stream itself, not page chrome. JSON-LD "name",
  /// twitter:title, and <video> title/aria-label/data-title.
  /// Recommendation rails do not use these.
  static List<String> extractStrongCandidates(String html) {
    final out = <String>[];
    void add(String? v) {
      if (v == null) return;
      final t = _stripTags(v).trim();
      if (t.isNotEmpty && !out.contains(t)) out.add(t);
    }

    for (final m in RegExp(r'"name"\s*:\s*"([^"]{2,120})"')
        .allMatches(html)
        .take(3)) {
      add(m.group(1));
    }
    final tw = RegExp(
            r'''<meta[^>]+(?:property|name)=["']twitter:title["'][^>]+content=(["'])(.+?)\1''',
            caseSensitive: false)
        .firstMatch(html);
    if (tw != null) add(tw.group(2));
    final twAlt = RegExp(
            r'''<meta[^>]+content=(["'])(.+?)\1[^>]+(?:property|name)=["']twitter:title["']''',
            caseSensitive: false)
        .firstMatch(html);
    if (twAlt != null) add(twAlt.group(2));
    for (final tag in RegExp(r'<video\b[^>]*>', caseSensitive: false)
        .allMatches(html)
        .take(3)) {
      final attrs = tag.group(0)!;
      for (final attr in const ['data-title', 'aria-label', 'title']) {
        final m = RegExp('$attr\\s*=\\s*(["\'])(.+?)\\1',
                caseSensitive: false)
            .firstMatch(attrs);
        if (m != null) add(m.group(2));
      }
    }
    return out;
  }

  /// A feature film / TV episode is landscape. A clearly
  /// vertical stream playing for minutes is short-form/reel
  /// content served under the movie's name (Diary of Victoria
  /// case). Old 4:3 films are wider than tall, never fire.
  /// Unknown size never fires.
  static bool isVerticalWrongContent({
    required int videoWidth,
    required int videoHeight,
    required double durationSeconds,
  }) {
    if (videoWidth <= 0 || videoHeight <= 0) return false;
    if (durationSeconds > 0 && durationSeconds <= 300) return false;
    return videoHeight > videoWidth * 1.2;
  }

  static String _stripTags(String html) => html
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&nbsp;', ' ')
      .trim();

  /// Candidate title strings from an embed page: <title>, og:title
  /// and <h1> only. <h2> is skipped on purpose — recommendation
  /// rails use it for other titles.
  static List<String> extractCandidates(String html) {
    final out = <String>[];
    final title = RegExp(r'<title[^>]*>([\s\S]*?)</title>',
            caseSensitive: false)
        .firstMatch(html);
    if (title != null) out.add(_stripTags(title.group(1)!));
    // Finding 155: closing quote must match opening quote, so
    // content="Don't Look Up" is not cut at the apostrophe.
    final og = RegExp(
            r'''<meta[^>]+(?:property|name)=["']og:title["'][^>]+content=(["'])(.+?)\1''',
            caseSensitive: false)
        .firstMatch(html);
    if (og != null) out.add(_stripTags(og.group(2)!));
    final ogAlt = RegExp(
            r'''<meta[^>]+content=(["'])(.+?)\1[^>]+(?:property|name)=["']og:title["']''',
            caseSensitive: false)
        .firstMatch(html);
    if (ogAlt != null) out.add(_stripTags(ogAlt.group(2)!));
    for (final h1 in RegExp(r'<h1[^>]*>([\s\S]*?)</h1>',
            caseSensitive: false)
        .allMatches(html)
        .take(3)) {
      out.add(_stripTags(h1.group(1)!));
    }
    return out.where((c) => c.isNotEmpty).toList();
  }

  /// Duration as a secondary signal only. An extended cut or a
  /// catalogue runtime error must never reject a server alone, so
  /// this fires on a clear difference: movies 25+ min
  /// AND 30% off catalogue runtime; episodes keep extreme gate.
  /// Unknown/short expected runtime never fires.
  static bool isExtremeDurationMismatch({
    required int? expectedRuntimeMinutes,
    required double durationSeconds,
    bool isTv = false,
  }) {
    if (expectedRuntimeMinutes == null || expectedRuntimeMinutes < 30) {
      return false;
    }
    if (durationSeconds <= 0) return false;
    final actualMinutes = durationSeconds / 60;
    final diff = (actualMinutes - expectedRuntimeMinutes).abs();
    final ratio = actualMinutes / expectedRuntimeMinutes;
    // Episodes and short titles: runtimes vary a lot, keep the
    // old extreme gate (double / under 45% AND an hour apart).
    if (isTv || expectedRuntimeMinutes < 60) {
      if (diff <= 60) return false;
      return ratio > 2.0 || ratio < 0.45;
    }
    // Movies: the old gate let a 58-minute wrong film pass
    // under a ~95-minute title and record a success every
    // open (Inherit, 2026-12-31). A catalogue runtime is
    // rarely off by 25+ minutes AND 30%; extended cuts stay
    // inside that, a different film usually does not.
    if (diff < 25) return false;
    return ratio < 0.7 || ratio > 1.4;
  }
}
