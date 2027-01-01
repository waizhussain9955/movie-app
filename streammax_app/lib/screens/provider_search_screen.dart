import 'dart:async';

import 'package:flutter/material.dart';

import '../models/movie.dart';
import '../providers/hdhub4u_provider.dart';
import '../providers/provider.dart';
import '../providers/webview_fetcher.dart';
import '../services/download_service.dart';
import 'player_screen.dart';

/// Stremio-style provider search: searches the MLSBD & HDHub4u download
/// indexes for dual-audio (Hindi dubbed) titles and opens the found links
/// in the existing WebView [PlayerScreen].
///
/// Entry points (wired, additive only):
///   * Home screen — "Dual Audio Downloads" card.
///   * Movie detail screen — "Providers" button (pre-fills the movie title).
///
/// NOTE: provider links are plain web pages / file-host links, NOT direct
/// .m3u8 streams. They open in PlayerScreen's WebView, which handles the
/// host's own watch / download flow. See README for the PlayerScreen
/// navigation-whitelist step that is required before these links will load.
class ProviderSearchScreen extends StatefulWidget {
  final String? initialQuery;
  final Movie? movie;

  /// 'all' | 'mlsbd' | 'hdhub4u' — Game of Thrones Hindi opens straight
  /// on HDHub4u so all 8 Hindi seasons list in one place, no MLSBD mix.
  final String initialProvider;

  const ProviderSearchScreen({
    super.key,
    this.initialQuery,
    this.movie,
    this.initialProvider = 'all',
  });

  @override
  State<ProviderSearchScreen> createState() => _ProviderSearchScreenState();
}

class _ProviderSearchScreenState extends State<ProviderSearchScreen> {
  final TextEditingController _controller = TextEditingController();
  List<ProviderListing> _results = [];
  bool _isSearching = false;
  bool _hasSearched = false;
  late String _selectedProvider; // 'all' | 'mlsbd' | 'hdhub4u'

  /// Generation guard: only the latest search may update the screen.
  /// A slow older search (30s timeout) finishing after a newer one
  /// must not overwrite its results or show its error.
  int _searchSeq = 0;
  int _listingOpenSeq = 0; // Finding 187
  bool _searchFailed = false; // Finding 190
  String _lastSearchedQuery = ''; // Finding 222

  /// Hidden WebView that lets the MLSBD provider fetch past Cloudflare.
  /// Mounted as a 1x1 box at the bottom of this screen (see build).
  late final WebViewFetcher _webViewFetcher;

  /// Finding 70: the exact closure handed to the registry, kept so
  /// dispose can clear it only if it is still ours.
  Future<String?> Function(String url)? _ownWebViewFetch;

  @override
  void initState() {
    super.initState();
    _selectedProvider = widget.initialProvider;
    _webViewFetcher = WebViewFetcher();
    // MLSBD is behind Cloudflare: plain http.get gets 403, so give the
    // MLSBD provider the hidden-WebView fetch as a fallback.
    _ownWebViewFetch =
        (url) => _webViewFetcher.fetchHtml(url, siteMarker: 'mlsbd');
    ProviderRegistry.byId('mlsbd')?.webViewFetch = _ownWebViewFetch;
    // Warm the HDHub4u sitemap cache so the first search is fast.
    HdHub4uProvider.warmUp();
    if (widget.initialQuery != null &&
        widget.initialQuery!.trim().isNotEmpty) {
      _controller.text = widget.initialQuery!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _executeSearch(widget.initialQuery!);
      });
    }
  }

  @override
  void dispose() {
    // Finding 70: do not leave the registry holding a closure over
    // this screen's hidden WebView after the screen is gone. Only
    // clear it if it is still our closure (a newer screen may have
    // already replaced it).
    final provider = ProviderRegistry.byId('mlsbd');
    if (provider != null && provider.webViewFetch == _ownWebViewFetch) {
      provider.webViewFetch = null;
    }
    _ownWebViewFetch = null;
    _webViewFetcher.dispose();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _executeSearch(String query) async {
    final q = query.trim();
    if (q.isEmpty) {
      _searchSeq++; // invalidate any search still in flight
      setState(() {
        _results = [];
        _isSearching = false;
        _hasSearched = false;
      });
      return;
    }
    final seq = ++_searchSeq;
    _lastSearchedQuery = q;
    final providerId = _selectedProvider;
    setState(() {
      _isSearching = true;
      _hasSearched = true;
    });
    try {
      List<ProviderListing> res;
      if (providerId == 'all') {
        res = await ProviderRegistry.searchAll(q);
      } else {
        final provider = ProviderRegistry.byId(providerId);
        res = provider == null
            ? <ProviderListing>[]
            : await provider.search(q).timeout(
                  // 30s: a cold HDHub4u sitemap fetch (~2.3MB) or an
                  // MLSBD WebView fetch (Cloudflare challenge) can take
                  // a while on first use; later searches hit the cache.
                  const Duration(seconds: 30),
                  onTimeout: () =>
                      throw TimeoutException('provider search'),
                );
      }
      if (!mounted || seq != _searchSeq) return;
      // Season packs in order (Season 1, 2, 3...) so a Hindi series
      // reads top-to-bottom; other listings keep their search rank.
      int seasonOf(ProviderListing l) {
        final m = RegExp(r'season\s*(\d+)', caseSensitive: false)
            .firstMatch(l.title);
        return m == null ? 999 : int.parse(m.group(1)!);
      }

      final indexed = res.asMap().entries.toList()
        ..sort((a, b) {
          final bySeason = seasonOf(a.value).compareTo(seasonOf(b.value));
          return bySeason != 0 ? bySeason : a.key.compareTo(b.key);
        });
      setState(() {
        _results = indexed.map((e) => e.value).toList();
        _isSearching = false;
        _searchFailed = false;
      });
    } catch (_) {
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _isSearching = false;
        _searchFailed = true;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Provider search failed. Check your connection and try again.',
          ),
          backgroundColor: Color(0xFFE50914),
        ),
      );
    }
  }

  void _selectProvider(String id) {
    if (_selectedProvider == id) return;
    // Invalidate the previous provider's in-flight search even when
    // no new search starts (empty query), so its results cannot land
    // under the newly selected chip.
    _searchSeq++;
    setState(() => _selectedProvider = id);
    if (_controller.text.trim().isNotEmpty) {
      _executeSearch(_controller.text);
    }
  }

  Future<void> _openListing(ProviderListing listing) async {
    final provider = ProviderRegistry.byId(listing.providerId);
    if (provider == null) return;
    // Track the dialog: the user can still dismiss it with the system back
    // button while the fetch runs, and a second pop would close this screen.
    final openSeq = ++_listingOpenSeq;
    var dialogOpen = true;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(
        child: CircularProgressIndicator(color: Color(0xFFE50914)),
      ),
    ).then((_) {
      dialogOpen = false;
      // Finding 187: user dismissed = cancel this request.
      if (openSeq == _listingOpenSeq) _listingOpenSeq++;
    });
    List<ProviderLink> links;
    try {
      links = await provider.fetchLinks(listing).timeout(
            const Duration(seconds: 15),
            onTimeout: () => <ProviderLink>[
              ProviderLink(
                label: 'Open post page',
                url: listing.postUrl,
                kind: 'download',
              ),
            ],
          );
    } catch (_) {
      links = <ProviderLink>[
        ProviderLink(
          label: 'Open post page',
          url: listing.postUrl,
          kind: 'download',
        ),
      ];
    }
    if (!mounted) return;
    if (dialogOpen) Navigator.pop(context); // close loading dialog
    if (openSeq != _listingOpenSeq) return; // cancelled/superseded
    _showLinksSheet(listing, links);
  }

  void _showLinksSheet(ProviderListing listing, List<ProviderLink> links) {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF131720),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.88,
          ),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: const Color(0xFF2B3244),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          listing.title,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close, color: Color(0xFF9EA3AE), size: 20),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: const Color(0xFFE50914).withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          listing.providerName,
                          style: const TextStyle(
                            color: Color(0xFFE50914),
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        listing.audioLabel.isNotEmpty
                            ? listing.audioLabel
                            : 'Dual Audio (Hindi Dubbed)',
                        style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 12),
                      ),
                    ],
                  ),
                  const Divider(color: Color(0xFF202634), height: 20),
                  Flexible(
                    child: SingleChildScrollView(
                      physics: const BouncingScrollPhysics(),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ...links.map((link) => _buildLinkTile(link, listing, links)),
                          const SizedBox(height: 16),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildLinkTile(
      ProviderLink link, ProviderListing listing, List<ProviderLink> allLinks) {
    final isWatch = link.kind == 'watch';
    final host = Uri.tryParse(link.url)?.host ?? '';
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: const Color(0xFF1A1F2C),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF202634)),
      ),
      child: ListTile(
        dense: true,
        leading: Icon(
          isWatch
              ? Icons.play_circle_fill
              : Icons.file_download_outlined,
          color:
              isWatch ? const Color(0xFFE50914) : const Color(0xFF34C759),
          size: 24,
        ),
        title: Text(
          link.label,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w600,
            fontSize: 13.5,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          host,
          style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 11),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: (isWatch ? const Color(0xFFE50914) : const Color(0xFF1F9D55))
                .withValues(alpha: 0.18),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            isWatch ? 'WATCH' : 'DOWNLOAD',
            style: TextStyle(
              color: isWatch ? Colors.white : const Color(0xFF34C759),
              fontSize: 10,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        onTap: () async {
          if (isWatch) {
            _openLinkInPlayer(link, listing);
          } else {
            final messenger = ScaffoldMessenger.of(context);
            Navigator.pop(context);
            messenger.showSnackBar(
              const SnackBar(
                content: Text('Resolving direct download link...'),
                backgroundColor: Color(0xFF131720),
                duration: Duration(seconds: 2),
              ),
            );
            final movie = widget.movie ?? _fallbackMovie(listing);
            // Season/episode identity: without it every provider download
            // of a series shares the movie-id key and file, so episode 2
            // collides with episode 1 ("already downloaded"). Parse the
            // season from the listing title ("Season 1" / "S08") and the
            // episode from the link label ("E01 - Drive"); season packs
            // (no episode in the label) use episode 0 for that season.
            final identity = _seasonEpisodeOf(listing, link);
            final seasonNum = identity.season;
            final epNum = identity.episode;
            // HubCDN "Instant" files are dead (Googleusercontent 404,
            // verified 2026-12-18); the same episode's Drive link
            // resolves to a live file, so download through that.
            var downloadUrl = link.url;
            if ((Uri.tryParse(link.url)?.host ?? '').contains('hubcdn.')) {
              // Finding 188: exact episode (numeric, padded-safe)
              // and exact quality match, else no swap.
              int? epOf(String label) {
                final m =
                    RegExp(r'\bE(\d{1,3})\b').firstMatch(label);
                return m == null ? null : int.tryParse(m.group(1)!);
              }

              String? qualityOf(String label) =>
                  RegExp(r'(2160|1080|720|480)p', caseSensitive: false)
                      .firstMatch(label)
                      ?.group(1);
              final wantEp = epOf(link.label);
              final wantQuality = qualityOf(link.label);
              for (final other in allLinks) {
                if (!(Uri.tryParse(other.url)?.host ?? '')
                    .contains('hubdrive.')) {
                  continue;
                }
                if (wantEp != null && epOf(other.label) != wantEp) {
                  continue;
                }
                if (wantQuality != null &&
                    qualityOf(other.label) != wantQuality) {
                  continue;
                }
                downloadUrl = other.url;
                break;
              }
            }
            final result = await DownloadService().startDownload(
              movie,
              downloadUrl: downloadUrl,
              customTitle: '${listing.title} (${link.label})',
              season: seasonNum,
              episode: epNum,
              episodeTitle: seasonNum == null
                  ? null
                  : (epNum == 0
                      ? 'Season $seasonNum Hindi Pack (${link.label})'
                      : 'S$seasonNum E$epNum Hindi (${link.label})'),
            );
            if (!mounted) return;
            messenger.hideCurrentSnackBar();
            messenger.showSnackBar(
              SnackBar(
                content: Text(result.message),
                backgroundColor: result.isOk
                    ? const Color(0xFF131720)
                    : const Color(0xFFE50914),
                duration: const Duration(seconds: 4),
                action: result.outcome == DownloadOutcome.noSourceAvailable
                    ? SnackBarAction(
                        label: 'Open Host',
                        textColor: Colors.amber,
                        onPressed: () {
                          final providerServer = StreamServer(
                            id: 9001,
                            name: '${listing.providerName} Download',
                            quality: 'Provider',
                            url: link.url,
                          );
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => PlayerScreen(
                                movie: movie,
                                servers: [
                                  providerServer,
                                  ...?widget.movie?.servers,
                                ],
                                initialHindiAudio: true,
                                seasonNumber: seasonNum,
                                episodeNumber:
                                    (epNum == null || epNum == 0)
                                        ? null
                                        : epNum,
                              ),
                            ),
                          );
                        },
                      )
                    : null,
              ),
            );
          }
        },
      ),
    );
  }

  /// Finding 179: shared season/episode identity for Watch,
  /// download and Open Host.
  ({int? season, int? episode}) _seasonEpisodeOf(
      ProviderListing listing, ProviderLink link) {
    final seasonMatch =
        RegExp(r'\bSeason\s*(\d{1,2})\b', caseSensitive: false)
                .firstMatch(listing.title) ??
            RegExp(r'\bS(\d{1,2})\b').firstMatch(listing.title);
    final season = seasonMatch == null
        ? null
        : int.tryParse(seasonMatch.group(1)!);
    final epMatch = RegExp(r'\bE(\d{1,2})\b').firstMatch(link.label);
    final episode = season == null
        ? null
        : (epMatch == null ? 0 : int.tryParse(epMatch.group(1)!) ?? 0);
    return (season: season, episode: episode);
  }

  /// Opens a provider link in the existing WebView player. The provider
  /// link goes first; the movie's existing embed servers (VidLink, Videasy,
  /// …) follow as fallbacks when a [Movie] was passed in. With no [Movie],
  /// the provider link opens on its own.
  void _openLinkInPlayer(ProviderLink link, ProviderListing listing) {
    Navigator.pop(context); // close the bottom sheet
    final providerServer = StreamServer(
      id: 9001,
      name:
          '${listing.providerName} ${link.kind == 'watch' ? 'Watch' : 'Download'}',
      quality: 'Provider',
      url: link.url,
    );
    final movie = widget.movie ?? _fallbackMovie(listing);
    final servers = <StreamServer>[
      providerServer,
      ...?widget.movie?.servers,
    ];
    final identity = _seasonEpisodeOf(listing, link);
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          movie: movie,
          servers: servers,
          initialHindiAudio: true,
          // Finding 179: Watch carries the same identity as
          // download instead of defaulting to S1E1.
          seasonNumber: identity.season,
          episodeNumber:
              (identity.episode == null || identity.episode == 0)
                  ? null
                  : identity.episode,
          episodeTitle: identity.season == null
              ? null
              : 'S${identity.season} E${identity.episode ?? 1} Hindi',
        ),
      ),
    );
  }

  /// Stable unique negative ID for a provider listing, derived from
  /// provider + post URL + title/year/kind. Negative so it can never
  /// collide with a TMDB ID, and stable across restarts so the same
  /// listing resumes its own download while different listings get
  /// different download keys/files (previously every Home provider
  /// download shared ID 0 and one movie_0 file).
  static int _stableProviderId(ProviderListing listing) {
    final seed =
        '${listing.providerId}|${listing.postUrl}|${listing.title}|${listing.year}|${listing.mediaKind}';
    var hash = 0x811c9dc5;
    for (final unit in seed.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x7fffffff;
    }
    return -(hash % 2000000000 + 1);
  }

  /// PlayerScreen requires a Movie. When the search screen was opened
  /// without one (home-screen entry point), build a minimal Movie from the
  /// listing itself.
  Movie _fallbackMovie(ProviderListing listing) {
    return Movie(
      id: _stableProviderId(listing),
      title: listing.title,
      rating: 0.0,
      year: listing.year,
      mediaType: listing.mediaKind == 'tv' ? 'tv' : 'movie',
      isHindiDubbed: listing.isDualAudio,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0A0C10),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0A0C10),
        elevation: 0,
        scrolledUnderElevation: 0,
        titleSpacing: 14,
        title: const Text(
          'Dual Audio Providers',
          style: TextStyle(
            color: Colors.white,
            fontSize: 18,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
      body: Column(
        children: [
          // Search row: TextField + Search button
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
            child: Row(
              children: [
                Expanded(
                  child: Container(
                    height: 44,
                    decoration: BoxDecoration(
                      color: const Color(0xFF131720),
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(
                        color: const Color(0xFF202634),
                        width: 1,
                      ),
                    ),
                    child: TextField(
                      controller: _controller,
                      onChanged: (val) {
                        // Finding 222: edited query = stale results.
                        if (val.trim() != _lastSearchedQuery &&
                            _results.isNotEmpty) {
                          setState(() {
                            _results = [];
                            _hasSearched = false;
                          });
                        }
                      },
                      style:
                          const TextStyle(color: Colors.white, fontSize: 13.5),
                      decoration: const InputDecoration(
                        hintText:
                            'Search dual-audio titles (e.g. Avengers)...',
                        hintStyle: TextStyle(
                          color: Color(0xFF7E8695),
                          fontSize: 13,
                        ),
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.symmetric(vertical: 10),
                        prefixIcon: Icon(
                          Icons.search_rounded,
                          color: Color(0xFFE50914),
                          size: 20,
                        ),
                      ),
                      onSubmitted: _executeSearch,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: () => _executeSearch(_controller.text),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFE50914),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(22),
                    ),
                  ),
                  child: const Text(
                    'Search',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                ),
              ],
            ),
          ),

          // Provider filter chips
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                children: [
                  _buildProviderChip('all', 'All', Icons.apps_rounded),
                  const SizedBox(width: 8),
                  _buildProviderChip(
                    'mlsbd',
                    'MLSBD',
                    Icons.movie_filter_rounded,
                  ),
                  const SizedBox(width: 8),
                  _buildProviderChip(
                    'hdhub4u',
                    'HDHub4u',
                    Icons.video_library_rounded,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 4),

          // Results
          Expanded(
            child: _isSearching
                ? const Center(
                    child: CircularProgressIndicator(
                      color: Color(0xFFE50914),
                      strokeWidth: 3,
                    ),
                  )
                : _results.isEmpty
                    ? _buildEmptyState()
                    : ListView.builder(
                        physics: const BouncingScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(14, 6, 14, 16),
                        itemCount: _results.length,
                        itemBuilder: (context, idx) =>
                            _buildResultCard(_results[idx]),
                      ),
          ),

          // Hidden 1x1 WebView that lets the MLSBD provider fetch past
          // Cloudflare. The page is never shown.
          SizedBox(width: 1, height: 1, child: _webViewFetcher.widget),
        ],
      ),
    );
  }

  Widget _buildProviderChip(String id, String label, IconData icon) {
    final isSelected = _selectedProvider == id;
    return GestureDetector(
      onTap: () => _selectProvider(id),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFFE50914) : const Color(0xFF131720),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: isSelected
                ? const Color(0xFFE50914)
                : const Color(0xFF202634),
            width: 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 13,
              color: isSelected ? Colors.white : const Color(0xFF9EA3AE),
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: isSelected ? Colors.white : const Color(0xFF9EA3AE),
                fontSize: 11.5,
                fontWeight:
                    isSelected ? FontWeight.bold : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: const BoxDecoration(
              color: Color(0xFF131720),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.storage_rounded,
              size: 48,
              color: Color(0xFF7E8695),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            _searchFailed
                ? 'Search failed — provider ya connection ka masla hai. Dobara try karo.'
                : _hasSearched
                    ? 'No results found for "$_lastSearchedQuery"'
                    : 'Search MLSBD & HDHub4u for dual-audio titles',
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Color(0xFF9EA3AE),
              fontSize: 13.5,
              fontWeight: FontWeight.w500,
            ),
          ),
          if (_hasSearched) ...[
            const SizedBox(height: 6),
            Text(
              _searchFailed
                  ? 'Title maujood ho sakta hai; ye khaali result nahi, failure hai.'
                  : 'Try another spelling, or pick one provider above.',
              style: TextStyle(color: Color(0xFF7E8695), fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildResultCard(ProviderListing listing) {
    final meta = <String>[];
    if (listing.year.isNotEmpty) meta.add(listing.year);
    meta.add(listing.mediaKind == 'tv' ? 'TV Series' : 'Movie');
    if (listing.qualities.isNotEmpty) {
      meta.add(listing.qualities.join(' • '));
    }
    final metaText = meta.join('  •  ') +
        (listing.sizes.isNotEmpty ? '\n${listing.sizes.join('  •  ')}' : '');
    return GestureDetector(
      onTap: () => _openListing(listing),
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFF131720),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFF202634), width: 1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              listing.title,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13.5,
                fontWeight: FontWeight.bold,
                height: 1.3,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                _badge(listing.providerName, const Color(0xFFE50914)),
                if (listing.isDualAudio)
                  _badge(
                    'Dual Audio',
                    const Color(0xFF1F9D55),
                    textColor: const Color(0xFF34C759),
                  )
                else if (listing.audioLabel.isNotEmpty)
                  _badge(
                    listing.audioLabel,
                    const Color(0xFF1F9D55),
                    textColor: const Color(0xFF34C759),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              metaText,
              style: const TextStyle(
                color: Color(0xFF9EA3AE),
                fontSize: 11.5,
                height: 1.4,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _badge(String text, Color color, {Color? textColor}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color, width: 0.6),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: textColor ?? Colors.white,
          fontSize: 10,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}
