import 'dart:convert';

import 'package:http/http.dart' as http;

import 'hdhub_watch_logic.dart';
import 'provider.dart';

/// HDHub4u (hdhub4v.cc; domain moved from hdhubinfo.com, verified
/// 2026-12-18 — old domain 301-redirects here) — WordPress download index ("HDHub4u Official"
/// 2026 catalog) with a rich Hindi dual-audio catalogue (Hindi Dubbed
/// Movies, South Hindi Dubbed, Dual Audio Packs categories).
///
/// v2 SEARCH (sitemap): `hdhub4v.cc/?s=<query>` IGNORES the query and
/// always returns the same Latest Releases list (~10 items), so the v1
/// provider could never find old titles (Game of Thrones returned []).
/// The site DOES publish a sitemap index (verified 2026-11-14 via curl):
///   https://hdhub4v.cc/sitemap.xml
///     -> sitemap-posts-1.xml (5,002 URLs) + sitemap-posts-2.xml (5,000)
///        + sitemap-posts-3.xml (4,396) = ~14,400 post URLs, ~2.3MB.
/// [search] now matches the query against those post-URL slugs
/// (client-side) and builds listings from the slugs. The sitemap list is
/// cached in memory for 60 minutes and one in-flight fetch is shared by
/// concurrent searches, so the ~2.3MB is never downloaded twice at once.
/// If the sitemap fetch fails, search falls back to the old ?s= + JSON-LD
/// Latest list path.
///
/// Post page DOWNLOAD LINKS (verified 2026-11-14 via curl):
///   <a ... href="https://hubcdn.club/file/...">480p⚡[730MB]</a>
///   <a ... href="https://hblinks.lol/archives/122613">720p x264 [1.8GB]</a>
///   <a ... href="https://hubdrive.blog/file/2050972273">1080p MULTi WEB-DL [9GB]</a>
///   <a ... href="https://4khdhub.one/avengers-endgame-encore-movie-8563/">4K | SDR | HDR | DV | REMUX</a>
///   <a ... href="https://playdrive.vip/e/AQA_ZawAAqKnhg"><span>WATCH Online</span></a>
///   <a ... href="https://hdstream4u.com/file/0yrm059janih"><span>PLAYER-2</span></a>
///
/// No direct .m3u8 / .mp4 is exposed anywhere; no public API.
class HdHub4uProvider implements ContentProvider {
  @override
  String get id => 'hdhub4u';

  @override
  String get name => 'HDHub4u';

  @override
  Future<String?> Function(String url)? webViewFetch;

  static const _base = 'https://hdhub4v.cc';

  static const _headers = <String, String>{
    'User-Agent':
        'Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36',
    'Accept':
        'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
    'Accept-Language': 'en-US,en;q=0.9',
  };

  static const _downloadHosts = <String>[
    'hubcdn.club',
    'hubcdn.wiki', // per-episode "Instant" links (verified on GOT S1-S8)
    'hubdrive.blog',
    'hblinks.lol',
    '4khdhub.one',
    '4khdhub.lol', // current 4K link host (verified 2026-12-28)
  ];

  static const _watchHosts = <String>[
    'hdplay4u.tv',
    'hdplay4u.net', // current per-episode "Watch" host (verified GOT S1, 2026-12-28)
    'playdrive.vip',
    'hdstream4u.com',
  ];

  /// Sitemap index (verified 2026-11-14): lists sitemap-posts-1/2/3.xml
  /// (~14,400 post URLs) + sitemap-categories.xml.
  static const _sitemapIndex = 'https://hdhub4v.cc/sitemap.xml';

  /// In-memory cache of all post URLs from the sitemaps, 60-minute TTL.
  /// One in-flight fetch is shared by concurrent searches.
  static List<String>? _cachedPostUrls;
  static DateTime? _cacheFetchedAt;
  static Future<({List<String> urls, bool complete})>? _inFlightFetch;
  static const _cacheTtl = Duration(minutes: 60);

  /// Warms the sitemap cache in the background (fire-and-forget). Call it
  /// when the provider screen opens so the first search usually hits a
  /// warm cache instead of downloading ~2.3MB of sitemaps on demand.
  static void warmUp() {
    _getPostUrls().catchError((_) => <String>[]);
  }

  static Future<List<String>> _getPostUrls() async {
    final now = DateTime.now();
    if (_cachedPostUrls != null &&
        _cacheFetchedAt != null &&
        now.difference(_cacheFetchedAt!) < _cacheTtl) {
      return _cachedPostUrls!;
    }
    // Finding 64: TTL expired — evict the stale ~2.3MB URL list now
    // instead of holding it in memory until a refetch replaces it
    // (a failed refetch then leaves nothing stale behind either).
    _cachedPostUrls = null;
    _cacheFetchedAt = null;
    _inFlightFetch ??= _fetchPostUrls();
    try {
      final fetched = await _inFlightFetch!;
      final urls = fetched.urls;
      // Only cache a complete, healthy sitemap. Caching an
      // empty/partial result (audit finding 32) hid titles for the
      // whole 60-minute TTL after one bad network moment.
      if (fetched.complete && urls.length >= 1000) {
        _cachedPostUrls = urls;
        _cacheFetchedAt = DateTime.now();
      }
      return urls;
    } finally {
      _inFlightFetch = null;
    }
  }

  /// Reads the sitemap list from the index (do NOT hardcode 1/2/3),
  /// downloads every post sitemap in parallel and returns all `loc` URLs.
  static Future<({List<String> urls, bool complete})> _fetchPostUrls() async {
    List<String> sitemapUrls = [];
    try {
      final indexRes = await http
          .get(Uri.parse(_sitemapIndex), headers: _headers)
          .timeout(const Duration(seconds: 15));
      if (indexRes.statusCode == 200) {
        sitemapUrls = RegExp(
          r'<loc>(https://hdhub4v\.cc/sitemap-posts[^<]*\.xml)</loc>',
        ).allMatches(indexRes.body).map((m) => m.group(1)!).toList();
      }
    } catch (_) {}

    // Fallback if sitemap index timed out or failed
    if (sitemapUrls.isEmpty) {
      sitemapUrls = [
        'https://hdhub4v.cc/sitemap-posts-1.xml',
        'https://hdhub4v.cc/sitemap-posts-2.xml',
        'https://hdhub4v.cc/sitemap-posts-3.xml',
      ];
    }

    final bodies = await Future.wait(
      sitemapUrls.map((u) => http
          .get(Uri.parse(u), headers: _headers)
          .timeout(const Duration(seconds: 20))
          .then((r) => r.statusCode == 200 ? r.body : '')
          .catchError((_) => '')),
    );
    final urls = <String>{};
    final locRe = RegExp(r'<loc>(https://hdhub4v\.cc/[^<]+)</loc>');
    for (final body in bodies) {
      for (final m in locRe.allMatches(body)) {
        urls.add(m.group(1)!);
      }
    }
    final complete = bodies.isNotEmpty && bodies.every((b) => b.isNotEmpty);
    return (urls: urls.toList(), complete: complete);
  }

  @override
  // Finding 146: one normalization for query, slug and titles.
  static List<String> _normWords(String raw) => raw
      .toLowerCase()
      .replaceAll("'", '')
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .split(' ')
      .where((w) => w.isNotEmpty)
      .toList();

  Future<List<ProviderListing>> search(String query) async {
    final words = _normWords(query);
    if (words.isEmpty) return [];
    // Primary path (2026-12-30, cloud-verified): WordPress REST
    // search returns matching posts in ~3KB. The old sitemap path
    // downloads ~2.3MB first, which on slow mobile data timed out
    // inside the download flow and left downloads stuck on
    // 'Checking dual-audio providers...'.
    try {
      final rest = await _searchWpRest(query, words)
          .timeout(const Duration(seconds: 15));
      if (rest.isNotEmpty) return rest;
    } catch (_) {}
    // Fallback: match the query against every post-URL slug in the
    // sitemap. This finds old titles (e.g. Game of Thrones) that the
    // Latest Releases list never shows.
    try {
      final urls = await _getPostUrls().timeout(const Duration(seconds: 25));
      if (urls.isNotEmpty) {
        final results = _searchSlugs(urls, words);
        if (results.isNotEmpty) return results;
        // No sitemap hit — fall through to the legacy Latest list, which
        // can still catch a brand-new post the sitemap does not list yet.
      }
    } catch (_) {}
    return _searchLegacy(query);
  }

  /// WordPress REST search: GET /wp-json/wp/v2/search?search=<q>
  /// returns [{title, url}] for matching posts (cloud-verified
  /// 2026-12-30 on Avengers Endgame: 200, ~2.7KB, correct post in
  /// results). Titles carry HTML entities; fromTitle decodes them.
  /// Only listings whose title/slug contain every query word are
  /// kept, so a loose REST hit can never become a wrong movie.
  Future<List<ProviderListing>> _searchWpRest(
      String query, List<String> words) async {
    // Finding 233: sirf pehla page nahi, 3 pages (60 results)
    // dekho; sahi post peeche ho to bhi mil jaye.
    final results = <ProviderListing>[];
    final seen = <String>{};
    for (var page = 1; page <= 3; page++) {
      final uri = Uri.parse('$_base/wp-json/wp/v2/search').replace(
        queryParameters: {
          'search': query.trim(),
          'per_page': '20',
          'page': '$page',
          'type': 'post',
        },
      );
      final res = await http.get(uri, headers: _headers);
      if (res.statusCode != 200) break;
      final decoded = jsonDecode(res.body);
      if (decoded is! List || decoded.isEmpty) break;
      for (final entry in decoded) {
        if (entry is! Map) continue;
        final title = entry['title'];
        final url = entry['url'];
        if (title is! String || url is! String) continue;
        if (!url.startsWith(_base) || !seen.add(url)) continue;
        final hayWords = _normWords('$title $url').toSet();
        if (!words.every(hayWords.contains)) continue;
        results.add(ProviderListing.fromTitle(
          title: title,
          postUrl: url,
          providerId: id,
          providerName: name,
        ));
      }
      if (decoded.length < 20 || results.length >= 60) break;
    }
    return results;
  }

  /// Matches ALL query words against each post slug (hyphens = spaces)
  /// and builds a listing from the slug. Caps at 50 results.
  List<ProviderListing> _searchSlugs(List<String> urls, List<String> words) {
    final results = <ProviderListing>[];
    for (final url in urls) {
      final uri = Uri.tryParse(url);
      if (uri == null) continue;
      final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
      if (segments.isEmpty) continue;
      final slug = segments.last;
      final hayWords = _normWords(slug).toSet();
      if (!words.every(hayWords.contains)) continue;
      results.add(ProviderListing.fromSlug(
        slug: slug,
        postUrl: url,
        providerId: id,
        providerName: name,
      ));
      if (results.length >= 50) break;
    }
    return results;
  }

  /// Legacy path (v1): the ?s= page ignores the query and returns the
  /// Latest Releases list; parse it (JSON-LD ItemList, aria-label
  /// anchors as fallback) and filter client-side. Only used when the
  /// sitemap fetch fails or finds nothing.
  Future<List<ProviderListing>> _searchLegacy(String query) async {
    try {
      final url =
          Uri.parse('$_base/?s=${Uri.encodeQueryComponent(query.trim())}');
      final res = await http
          .get(url, headers: _headers)
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return [];
      final all = _parseSearchPage(res.body);
      final words = _normWords(query);
      if (words.isEmpty) return all;
      return all.where((l) {
        final titleWords = _normWords(l.title).toSet();
        return words.every(titleWords.contains);
      }).toList();
    } catch (_) {
      return [];
    }
  }

  List<ProviderListing> _parseSearchPage(String html) {
    final results = <ProviderListing>[];
    final seen = <String>{};

    // 1) JSON-LD ItemList — the most reliable source (url + name pairs).
    final ldRe =
        RegExp(r'"url":"(https://hdhub4v\.cc/[^"]+)","name":"([^"]+)"');
    for (final m in ldRe.allMatches(html)) {
      final href = decodeHtmlEntities(m.group(1)!); // Finding 216
      final title = stripHtmlTags(m.group(2)!);
      if (title.isEmpty || !seen.add(href)) continue;
      results.add(ProviderListing.fromTitle(
        title: title,
        postUrl: href,
        providerId: id,
        providerName: name,
      ));
    }

    // 2) Fallback: listing anchors carrying the title in aria-label.
    if (results.isEmpty) {
      final anchorRe = RegExp(
        r'<a\s+href="(/[^"]+)"[^>]*aria-label="([^"]+)"',
        dotAll: true,
      );
      for (final m in anchorRe.allMatches(html)) {
        final href = '$_base${decodeHtmlEntities(m.group(1)!)}';
        final title = stripHtmlTags(m.group(2)!);
        if (title.isEmpty || !seen.add(href)) continue;
        results.add(ProviderListing.fromTitle(
          title: title,
          postUrl: href,
          providerId: id,
          providerName: name,
        ));
      }
    }
    return results;
  }

  @override
  Future<List<ProviderLink>> fetchLinks(ProviderListing listing) async {
    try {
      final res = await http
          .get(Uri.parse(listing.postUrl), headers: _headers)
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return _fallback(listing);
      final links = _parsePostPage(res.body);
      return links.isEmpty ? _fallback(listing) : links;
    } catch (_) {
      return _fallback(listing);
    }
  }

  /// Download anchors point at the four file hosts; WATCH Online / PLAYER-2
  /// anchors point at the two third-party players. Labels come from the
  /// anchor text ("480p⚡[730MB]", "720p x264 [1.8GB]", "WATCH Online", …).
  List<ProviderLink> _parsePostPage(String html) {
    final links = <ProviderLink>[];
    final seen = <String>{};
    final anchorRe = RegExp(
      r'<a[^>]+href="(https?://[^"]+)"[^>]*>(.*?)</a>',
      dotAll: true,
    );
    for (final m in anchorRe.allMatches(html)) {
      final href = decodeHtmlEntities(m.group(1)!); // Finding 216
      var label = stripHtmlTags(m.group(2)!).trim();
      // Per-episode rows look like: E01 - <a>Drive</a> | <a>Instant</a> |
      // <a>Watch ...</a>. The anchor text alone repeats for every episode,
      // so prefix the episode marker that precedes the row (within the
      // same <h4>) to keep links distinguishable in the sheet/download.
      // Finding 263: real labels include 'WATCH Online' and
      // 'PLAYER-2'; the marker check must be case-insensitive
      // and cover player rows, else the episode marker is lost
      // and the first episode can play/cache under another.
      final lowerLabel = label.toLowerCase();
      if (lowerLabel == 'drive' ||
          lowerLabel == 'instant' ||
          lowerLabel.startsWith('watch') ||
          lowerLabel.startsWith('player')) {
        final start = m.start > 400 ? m.start - 400 : 0;
        final before = html.substring(start, m.start);
        final rowStart = before.lastIndexOf('<h4');
        final row = rowStart >= 0 ? before.substring(rowStart) : '';
        // S01E05 style first, then the bare E05 row marker.
        final ep = RegExp(r'\bS\d{1,2}E(\d{1,3})\b', caseSensitive: false)
                .firstMatch(row) ??
            RegExp(r'\bE(\d{1,3})\b').firstMatch(row);
        if (ep != null) {
          // Finding 108: keep the episode marker on Watch rows
          // too. Rewriting them all to "Watch (full season)"
          // destroyed the identity the resolver needs when
          // per-episode watch URLs differ.
          label = 'E${ep.group(1)!.padLeft(2, '0')} - $label';
        }
      }
      // Skip bare-homepage links (e.g. the "4K Movies" nav link to
      // https://4khdhub.one) — real file links always carry a path.
      final uri = Uri.tryParse(href);
      if (uri == null || uri.path.isEmpty || uri.path == '/') continue;
      final host = uri.host.toLowerCase();
      // Finding 108: dedupe key includes the episode marker, so
      // one shared season-player URL still yields one row per
      // episode (the resolver needs every marker to prove the
      // URL is genuinely shared).
      final seenKey = '$href|${episodeMarkerOfLabel(label) ?? ''}';
      if (_isHost(host, _downloadHosts)) {
        if (seen.add(seenKey)) {
          links.add(ProviderLink(
            label: label.isEmpty ? 'Download' : label,
            url: href,
            kind: 'download',
          ));
        }
      } else if (_isHost(host, _watchHosts)) {
        if (seen.add(seenKey)) {
          links.add(ProviderLink(
            label: label.isEmpty ? 'Watch Online' : label,
            url: href,
            kind: 'watch',
          ));
        }
      }
    }
    return links;
  }

  bool _isHost(String host, List<String> allowed) {
    for (final h in allowed) {
      if (host == h || host.endsWith('.$h')) return true;
    }
    return false;
  }


  /// Session cache of confirmed Watch Online URLs, keyed by
  /// title|year|tv|season|episode. Only positive results are cached.
  static final Map<String, String> _watchUrlCache = {};

  /// Finds a Watch Online player URL for [title] on HDHub4u, or null
  /// when the title/episode is not there or carries no watch link.
  ///
  /// Used to offer an availability-gated "HDHub4u Hindi Watch" server:
  /// the server only shows when this returns a real player URL
  /// (playdrive.vip / hdstream4u.com / hdplay4u.* — verified live
  /// 2026-12-28 on Avengers Endgame and Game of Thrones S1).
  Future<String?> resolveWatchUrl({
    required String title,
    String year = '',
    bool isTv = false,
    int season = 1,
    int episode = 1,
  }) async {
    final key = '${title.toLowerCase()}|$year|$isTv|$season|$episode';
    final cached = _watchUrlCache[key];
    if (cached != null) return cached;
    try {
      final listings = await search(title);
      if (listings.isEmpty) return null;
      final titleWords = title
          .toLowerCase()
          .split(RegExp(r'[^a-z0-9]+'))
          .where((w) => w.isNotEmpty)
          .toList();
      int score(ProviderListing l) {
        var value = 0;
        final hay = '${l.title} ${l.postUrl}'.toLowerCase();
        if (titleWords.every((w) => hay.contains(w))) value += 40;
        if (isTv) {
          if (l.mediaKind == 'tv') value += 10;
          final seasonRe = RegExp(
              '(season\\s*0?$season\\b|s0?$season\\b)');
          if (seasonRe.hasMatch(hay)) value += 30;
        } else if (l.mediaKind == 'movie') {
          value += 10;
        }
        if (hay.contains('hindi')) value += 10;
        final listingYear = int.tryParse(l.year);
        final wantedYear = int.tryParse(year);
        if (listingYear != null && wantedYear != null) {
          final diff = (listingYear - wantedYear).abs();
          if (diff == 0) {
            value += 20;
          } else if (diff == 1) {
            value += 8;
          } else {
            value -= 15;
          }
        }
        return value;
      }

      // Finding 147: season/kind/year/title are hard gates.
      final ranked = listings.where((l) {
        final hay = '${l.title} ${l.postUrl}'.toLowerCase();
        if (!titleWords.every(
            (w) => _normWords(hay).toSet().contains(w))) {
          return false;
        }
        if (isTv && l.mediaKind == 'movie') return false;
        if (!isTv && l.mediaKind == 'tv') return false;
        if (isTv) {
          final seasonRe =
              RegExp('(season\\s*0?$season\\b|s0?$season\\b)');
          if (!seasonRe.hasMatch(hay)) return false;
        }
        final listingYear = int.tryParse(l.year);
        final wantedYear = int.tryParse(year);
        if (listingYear != null &&
            wantedYear != null &&
            (listingYear - wantedYear).abs() > 1) {
          return false;
        }
        return true;
      }).toList()
        ..sort((a, b) => score(b).compareTo(score(a)));
      for (final listing in ranked.take(3)) {
        if (score(listing) < 40) continue;
        final links = await fetchLinks(listing);
        final watchLinks = links.where((l) => l.kind == 'watch').toList();
        if (watchLinks.isEmpty) continue;
        // Finding 108: select the requested episode's watch
        // link. Per-episode rows may carry different URLs; a
        // shared season player is used only when every marked
        // row points at the same URL. No match = try the next
        // listing, never cache another episode's URL under this
        // episode's key.
        final url = pickHdHubWatchUrl(
          [
            for (final l in watchLinks) (label: l.label, url: l.url),
          ],
          isTv: isTv,
          episode: episode,
        );
        if (url == null) continue;
        _watchUrlCache[key] = url;
        return url;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Last resort so the user can always open the post itself in the player.
  List<ProviderLink> _fallback(ProviderListing listing) {
    return [
      ProviderLink(
        label: 'Open post page',
        url: listing.postUrl,
        kind: 'download',
      ),
    ];
  }
}
