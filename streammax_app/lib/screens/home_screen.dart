import '../widgets/ads/ad_widgets.dart';
import '../widgets/ads/publisher_ad_slot.dart';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../main.dart';
import '../models/movie.dart';
import '../services/api_service.dart';
import '../services/moviebox_service.dart';
import '../services/player/stream_resolver_service.dart';
import '../widgets/home/top_latest_slider.dart';
import '../widgets/streammax_logo.dart';
import '../utils/nav_guard.dart';
import 'movie_detail_screen.dart';
import 'player_screen.dart';
import 'provider_search_screen.dart';
import '../services/firebase_service.dart';
import '../services/watch_history_service.dart';
import 'profile_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _isLoading = true;
  bool _isOffline = false;
  List<Movie> _heroMovies = [];
  List<Movie> _latestMovies = [];
  List<Movie> _trendingMovies = [];
  List<Movie> _series = [];
  List<Movie> _bollywood = [];
  List<Movie> _topRated = [];
  List<Movie> _action = [];
  List<Movie> _hollywood = [];
  List<Movie> _hindiDubbed = [];
  List<Movie> _anime = [];
  List<Movie> _pakistaniDramas = [];
  String _selectedCategory = 'All';
  final ScrollController _homeScroll = ScrollController(); // Finding 218
  // Finding 69: per-category pagination for the category grid.
  final Map<String, int> _categoryPage = {};
  final Map<String, int> _categoryTotalPages = {};
  bool _isLoadingMoreCategory = false;
  // Finding 95: load sequence guard. Initial load, pull-to-refresh
  // and Retry can overlap; only the newest request may apply its
  // feed / offline banner.
  int _loadFeedSeq = 0;
  // Finding 281: until the first fresh feed lands, the cached
  // feed is on screen and the user may already Load More a
  // category; that first fresh apply must not wipe the loaded
  // page. Explicit refresh/retry still resets to page 1.
  bool _initialFreshPending = true;
  // Finding 251: hero Play Now in-flight guard. Resolving
  // servers takes seconds and NavGuard only blocks pushes
  // within 700ms, so a second tap used to stack a 2nd player.
  bool _isPlayingFeatured = false;

  final List<Map<String, String>> _categories = [
    {'label': 'All'},
    {'label': 'Latest'},
    {'label': 'Trending'},
    {'label': 'Pakistani Serials'},
    {'label': 'TV Series'},
    {'label': 'Bollywood'},
    {'label': 'Hollywood'},
    {'label': 'Hindi Dubbed'},
    {'label': 'Action'},
    {'label': 'Anime'},
    {'label': 'Top Rated'},
  ];

  @override
  void dispose() {
    _homeScroll.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    FirebaseService().logScreenView('HomeScreen');
    _loadFeed();
    MovieBoxService.warmUp();
    // Finding 64: no HDHub4u warm-up here — it downloaded the ~2.3MB
    // sitemap on every launch. Provider screen still warms it on open.
  }

  Future<void> _loadFeed({bool forceRefresh = false}) async {
    final seq = ++_loadFeedSeq;
    bool isCurrent() => mounted && seq == _loadFeedSeq;

    // 1. Instantly display cached home feed if present (0 ms launch!)
    final cached = await ApiService.getCachedHomeFeed();
    if (!isCurrent()) return;
    if (cached != null && _heroMovies.isEmpty) {
      _applyFeed(cached);
      setState(() => _isLoading = false);
    }

    // 2. Fetch fresh feed from network
    try {
      // Finding 95: source comes back with this request's feed,
      // not from a shared static another refresh may overwrite.
      // Finding 249: pull-to-refresh / Retry force a fresh
      // fetch, bypassing the 45-min cache shortcut.
      final result = await ApiService.getHomeFeedWithSource(
          forceRefresh: forceRefresh);
      if (!isCurrent()) return;
      _applyFeed(result.feed,
          preserveLoadedPages: _initialFreshPending && !forceRefresh);
      _initialFreshPending = false;
      setState(() {
        // 'fresh-cache' is the intentional 45-min shortcut
        // while online, not offline (finding 249).
        _isOffline =
            result.source == 'cache' || result.source == 'sample';
        _isLoading = false;
      });
    } catch (_) {
      if (!isCurrent()) return;
      // If offline and no cache was found, load offline sample feed
      if (_heroMovies.isEmpty) {
        final fallback =
            await ApiService.getHomeFeedWithSource(isOfflineOnly: true);
        if (!isCurrent()) return;
        _applyFeed(fallback.feed);
      }
      if (isCurrent()) {
        setState(() {
          _isOffline = true;
          _isLoading = false;
        });
      }
    }
  }

  void _applyFeed(Map<String, List<Movie>> feed,
      {bool preserveLoadedPages = false}) {
    // Finding 281: snapshot categories the user already paged
    // past page 1 (Latest starts at page 2 in the feed) so the
    // first fresh feed keeps their loaded titles + page state.
    final keptLists = <String, List<Movie>>{};
    final keptPages = <String, int>{};
    final keptTotals = <String, int>{};
    if (preserveLoadedPages) {
      for (final label in _categoryFeedKeys.keys) {
        final page = _categoryPage[label];
        final firstPage = label == 'Latest' ? 2 : 1;
        if (page != null && page > firstPage) {
          keptLists[label] = _listForLabel(label);
          keptPages[label] = page;
          final total = _categoryTotalPages[label];
          if (total != null) keptTotals[label] = total;
        }
      }
    }
    _heroMovies    = feed['hero'] ?? [];
    _latestMovies  = feed['latest'] ?? [];
    _trendingMovies = feed['trending'] ?? [];
    _series        = feed['series'] ?? [];
    _bollywood     = feed['bollywood'] ?? [];
    _topRated      = feed['topRated'] ?? [];
    _action        = feed['action'] ?? [];
    _hollywood     = feed['hollywood'] ?? [];
    _hindiDubbed   = feed['hindiDubbed'] ?? [];
    _anime         = feed['anime'] ?? [];
    _pakistaniDramas = feed['pakistani_dramas'] ?? [];
    // Fresh feed = page 1 of every category again (finding 69),
    // except categories preserved above (finding 281): fresh
    // page 1 first, then the already-loaded extra titles.
    _categoryPage.clear();
    _categoryTotalPages.clear();
    keptLists.forEach((label, oldList) {
      _setListForLabel(
          label,
          ApiService.dedupeMovies(
              [..._listForLabel(label), ...oldList]));
      _categoryPage[label] = keptPages[label]!;
      final total = keptTotals[label];
      if (total != null) _categoryTotalPages[label] = total;
    });
  }

  static const Map<String, String> _categoryFeedKeys = {
    'Latest': 'latest',
    'Trending': 'trending',
    'Pakistani Serials': 'pakistani_dramas',
    'TV Series': 'series',
    'Bollywood': 'bollywood',
    'Hollywood': 'hollywood',
    'Hindi Dubbed': 'hindiDubbed',
    'Action': 'action',
    'Anime': 'anime',
    'Top Rated': 'topRated',
  };

  bool get _categoryHasMore {
    final total = _categoryTotalPages[_selectedCategory];
    final page = _categoryPage[_selectedCategory] ?? 1;
    return total == null || page < total;
  }

  Future<void> _loadMoreCategory() async {
    final label = _selectedCategory;
    final key = _categoryFeedKeys[label];
    if (key == null || _isLoadingMoreCategory || !_categoryHasMore) return;
    // Latest already merges pages 1+2 in the feed, so its next
    // page is 3; every other category starts from page 1.
    final nextPage =
        (_categoryPage[label] ?? (label == 'Latest' ? 2 : 1)) + 1;
    final feedSeq = _loadFeedSeq;
    setState(() => _isLoadingMoreCategory = true);
    final res = await ApiService.getCategoryPage(key, page: nextPage);
    if (!mounted) return;
    // A refresh replaced the feed (and cleared page state) while
    // this page was in flight: merging it would skip pages.
    if (feedSeq != _loadFeedSeq) {
      setState(() => _isLoadingMoreCategory = false);
      return;
    }
    if (res.failed) {
      // Transient failure is not the end of the category: keep
      // Load More available for a retry instead of marking the
      // category exhausted until the next refresh.
      setState(() => _isLoadingMoreCategory = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('More titles load nahi hue. Internet check karo.'),
          backgroundColor: Color(0xFFE50914),
          duration: Duration(seconds: 3),
        ),
      );
      return;
    }
    setState(() {
      _isLoadingMoreCategory = false;
      if (res.results.isEmpty) {
        _categoryTotalPages[label] = nextPage - 1;
        return;
      }
      _categoryPage[label] = nextPage;
      _categoryTotalPages[label] = res.totalPages;
      final merged = ApiService.dedupeMovies(
          [..._listForLabel(label), ...res.results]);
      _setListForLabel(label, merged);
    });
  }

  List<Movie> _listForLabel(String label) {
    switch (label) {
      case 'Latest':            return _latestMovies;
      case 'Trending':          return _trendingMovies;
      case 'Pakistani Serials': return _pakistaniDramas;
      case 'TV Series':         return _series;
      case 'Bollywood':         return _bollywood;
      case 'Hollywood':         return _hollywood;
      case 'Hindi Dubbed':      return _hindiDubbed;
      case 'Action':            return _action;
      case 'Anime':             return _anime;
      case 'Top Rated':         return _topRated;
      default:                  return [];
    }
  }

  void _setListForLabel(String label, List<Movie> movies) {
    switch (label) {
      case 'Latest':            _latestMovies = movies; break;
      case 'Trending':          _trendingMovies = movies; break;
      case 'Pakistani Serials': _pakistaniDramas = movies; break;
      case 'TV Series':         _series = movies; break;
      case 'Bollywood':         _bollywood = movies; break;
      case 'Hollywood':         _hollywood = movies; break;
      case 'Hindi Dubbed':      _hindiDubbed = movies; break;
      case 'Action':            _action = movies; break;
      case 'Anime':             _anime = movies; break;
      case 'Top Rated':         _topRated = movies; break;
    }
  }

  List<Movie> get _currentList {
    switch (_selectedCategory) {
      case 'Latest':            return _latestMovies;
      case 'Trending':          return _trendingMovies;
      case 'Pakistani Serials': return _pakistaniDramas;
      case 'TV Series':         return _series;
      case 'Bollywood':         return _bollywood;
      case 'Hollywood':         return _hollywood;
      case 'Hindi Dubbed':      return _hindiDubbed;
      case 'Action':            return _action;
      case 'Anime':             return _anime;
      case 'Top Rated':         return _topRated;
      default:                  return [];
    }
  }

  Future<void> _playFeaturedMovie(Movie movie) async {
    if (_isPlayingFeatured) return;
    _isPlayingFeatured = true;
    try {
      await _playFeaturedMovieInner(movie);
    } finally {
      _isPlayingFeatured = false;
    }
  }

  Future<void> _playFeaturedMovieInner(Movie movie) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xF0131720),
        margin: const EdgeInsets.symmetric(horizontal: 40, vertical: 20),
        content: const Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.bolt_rounded, color: Colors.amber, size: 20),
            SizedBox(width: 8),
            Text(
              'Connecting to Fast Streaming Mirrors...',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
            ),
          ],
        ),
        duration: const Duration(seconds: 2),
      ),
    );

    final isTv = movie.mediaType == 'tv';
    // Finding 157: catalogue titles carry no imdbId; fetch
    // details first so HD Hindi (play4u) can be offered.
    var playMovie = movie;
    if (playMovie.imdbId == null || playMovie.imdbId!.isEmpty) {
      try {
        final detailed = isTv
            ? (await ApiService.getTVDetails(movie.id))['movie'] as Movie?
            : await ApiService.getMovieDetails(movie.id);
        if (detailed != null &&
            detailed.imdbId != null &&
            detailed.imdbId!.isNotEmpty) {
          playMovie = movie.copyWith(imdbId: detailed.imdbId);
        }
      } catch (_) {}
    }
    if (!mounted) return;
    final isHindiAudio = playMovie.prefersHindiDubByDefault;
    final resolved = await StreamResolverService.resolveServers(
      playMovie,
      isTv: isTv,
      season: 1,
      episode: 1,
      isHindiAudio: isHindiAudio,
    );
    if (!mounted) return;

    NavGuard.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          movie: playMovie,
          servers: resolved.servers,
          seasonNumber: isTv ? 1 : null,
          episodeNumber: isTv ? 1 : null,
          initialHindiAudio: isHindiAudio,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(
        backgroundColor: Color(0xFF0A0C10),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircularProgressIndicator(color: Color(0xFFE50914), strokeWidth: 3),
              SizedBox(height: 16),
              Text(
                'Loading cinema experience...',
                style: TextStyle(color: Color(0xFF9EA3AE), fontSize: 13, fontWeight: FontWeight.w500),
              ),
            ],
          ),
        ),
      );
    }

    final heroSlides = _heroMovies.isNotEmpty
        ? _heroMovies.take(5).toList()
        : ApiService.selectTop5LatestMovies(_latestMovies);

    return Scaffold(
      backgroundColor: const Color(0xFF0A0C10),
      body: RefreshIndicator(
        color: const Color(0xFFE50914),
        backgroundColor: const Color(0xFF131720),
        onRefresh: () => _loadFeed(forceRefresh: true),
        child: CustomScrollView(
          controller: _homeScroll,
          physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
          slivers: [
            // ── 1. App Bar with Brand Logo & Category Tabs ──────────
            SliverAppBar(
              pinned: true,
              floating: false,
              backgroundColor: const Color(0xFF0A0C10),
              elevation: 0,
              scrolledUnderElevation: 0,
              title: Row(
                children: [
                  // Original StreamMax logo (MDPI-01.svg).
                  const StreamMaxLogo(size: 34),
                  const SizedBox(width: 8),
                  const Text(
                    'STREAMMAX',
                    style: TextStyle(
                      color: Color(0xFFE50914),
                      fontWeight: FontWeight.w900,
                      letterSpacing: 2.2,
                      fontSize: 20,
                    ),
                  ),
                ],
              ),
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(50),
                child: Container(
                  color: const Color(0xFF0A0C10),
                  height: 50,
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    itemCount: _categories.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (context, idx) {
                      final cat = _categories[idx];
                      final label = cat['label']!;
                      final isSelected = label == _selectedCategory;
                      return GestureDetector(
                        onTap: () {
                          setState(() => _selectedCategory = label);
                          if (_homeScroll.hasClients) {
                            _homeScroll.animateTo(0,
                                duration: const Duration(milliseconds: 300),
                                curve: Curves.easeOut);
                          }
                        },
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutCubic,
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                          decoration: BoxDecoration(
                            color: isSelected ? const Color(0xFFE50914) : const Color(0xFF131720),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: isSelected ? const Color(0xFFE50914) : const Color(0xFF202634),
                              width: 1,
                            ),
                            boxShadow: isSelected
                                ? [
                                    BoxShadow(
                                      color: const Color(0xFFE50914).withValues(alpha: 0.35),
                                      blurRadius: 8,
                                      offset: const Offset(0, 2),
                                    )
                                  ]
                                : null,
                          ),
                          child: Text(
                            label,
                            style: TextStyle(
                              color: isSelected ? Colors.white : const Color(0xFF9EA3AE),
                              fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),

            // ── Offline Mode Notice Banner ─────────────────────────
            if (_isOffline)
              SliverToBoxAdapter(
                child: Container(
                  margin: const EdgeInsets.fromLTRB(14, 8, 14, 4),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF161B26),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFE50914).withValues(alpha: 0.4), width: 1),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.wifi_off_rounded, color: Color(0xFFE50914), size: 18),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text(
                          'Offline Mode — Viewing saved catalogue.',
                          style: TextStyle(color: Color(0xFFB0B7C3), fontSize: 11.5, fontWeight: FontWeight.w500),
                        ),
                      ),
                      GestureDetector(
                        onTap: () => MainNavigationShell.switchTab(context, 2),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: const Color(0xFFE50914),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Text(
                            'Downloads →',
                            style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            // ── 2. Dynamic Top 5 Latest Movies Slider (All tab only) ─
            if (_selectedCategory == 'All')
              SliverToBoxAdapter(
                child: TopLatestMoviesSlider(
                  movies: heroSlides,
                  isLoading: _isLoading,
                  onRetry: () => _loadFeed(forceRefresh: true),
                  onPlayNow: _playFeaturedMovie,
                  onDetails: (movie) => NavGuard.push(
                    context,
                    MaterialPageRoute(builder: (_) => MovieDetailScreen(movie: movie)),
                  ),
                ),
              ),

            // ── 2a. Continue Watching (local watch history) ─────────────
            if (_selectedCategory == 'All')
              SliverToBoxAdapter(child: _buildContinueWatching()),

            // ── 2b. Provider system entry point (Dual Audio Downloads) ──
            // Opens the Stremio-style provider search (MLSBD / HDHub4u).
            // Additive only — no existing widget or behaviour changed.
            if (_selectedCategory == 'All')
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                  child: InkWell(
                    onTap: () => NavGuard.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const ProviderSearchScreen(),
                      ),
                    ),
                    borderRadius: BorderRadius.circular(14),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 14,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF131720),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: const Color(0xFF1F9D55).withValues(alpha: 0.5),
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: const Color(0xFF1F9D55)
                                  .withValues(alpha: 0.18),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(
                              Icons.download_rounded,
                              color: Color(0xFF34C759),
                              size: 22,
                            ),
                          ),
                          const SizedBox(width: 12),
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Dual Audio Downloads',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                SizedBox(height: 2),
                                Text(
                                  'Hindi dubbed movies & series from MLSBD & HDHub4u',
                                  style: TextStyle(
                                    color: Color(0xFF9EA3AE),
                                    fontSize: 11.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Icon(
                            Icons.arrow_forward_ios_rounded,
                            color: Color(0xFF34C759),
                            size: 16,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

            // ── 3. Filtered Category Grid (when non-All category is picked) ────────
            if (_selectedCategory != 'All')
              ..._buildGridSlivers(
                title: _categories.firstWhere((c) => c['label'] == _selectedCategory, orElse: () => {'label': _selectedCategory})['label']!,
                movies: _currentList,
                onLoadMore: _categoryHasMore ? _loadMoreCategory : null,
                isLoadingMore: _isLoadingMoreCategory,
              ),

            // ── 4. All Tab — 30 Latest Movies Virtualized Grid ───────
            if (_selectedCategory == 'All')
              ..._buildGridSlivers(
                // Finding 69: heading shows the real count.
                title: '${_latestMovies.take(30).length} Latest Movies',
                movies: _latestMovies.take(30).toList(),
              ),

            // ── 5. All Tab — Horizontal Movie Sections ──────────────
            if (_selectedCategory == 'All') ...[
              const SliverToBoxAdapter(child: PublisherAdSlot(placement: 'homeTop')),
              const SliverToBoxAdapter(child: PublisherScriptLoader()),
              _buildSection(title: 'Trending Worldwide',           movies: _trendingMovies, category: 'Trending'),
              const SliverToBoxAdapter(child: NativeAdWidget()),
              if (_pakistaniDramas.isNotEmpty)
                _buildSection(title: 'Pakistani Drama Serials',     movies: _pakistaniDramas, category: 'Pakistani Serials'),
              _buildSection(title: 'Top TV Series & Shows',        movies: _series, category: 'TV Series'),
              _buildSection(title: 'Bollywood & Hindi Cinema',    movies: _bollywood, category: 'Bollywood'),
              const SliverToBoxAdapter(child: NativeAdWidget()),
              _buildSection(title: 'Hollywood Blockbusters',       movies: _hollywood, category: 'Hollywood'),
              _buildSection(title: 'Hindi Dubbed',       movies: _hindiDubbed, category: 'Hindi Dubbed'),
              _buildSection(title: 'Action & Thrillers',           movies: _action, category: 'Action'),
              _buildSection(title: 'Popular Anime',               movies: _anime, category: 'Anime'),
              _buildSection(title: 'Critically Acclaimed',         movies: _topRated, category: 'Top Rated'),
            ],

            const SliverToBoxAdapter(child: PublisherAdSlot(placement: 'homeBottom')),
            const SliverToBoxAdapter(child: BannerAdWidget()),
            const SliverToBoxAdapter(child: SizedBox(height: 36)),
          ],
        ),
      ),
    );
  }


  // ── Continue Watching row (resume from local watch history) ────────
  Widget _buildContinueWatching() {
    return ValueListenableBuilder<int>(
      valueListenable: WatchHistoryService().revision,
      builder: (context, _, __) {
        return FutureBuilder<List<WatchEntry>>(
          // Cached future (finding 65): stable across rebuilds,
          // refreshed only when history revision changes.
          future: WatchHistoryService().getAllFuture(),
          builder: (context, snapshot) {
            final entries = (snapshot.data ?? const <WatchEntry>[])
                .where((e) => !e.isFinished && e.positionSeconds >= 5)
                .toList();
            if (entries.isEmpty) return const SizedBox.shrink();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 18, 16, 10),
                  child: Text(
                    'Continue Watching',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                SizedBox(
                  height: 168,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    itemCount: entries.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 12),
                    itemBuilder: (context, i) =>
                        _buildContinueCard(entries[i]),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  String _formatRemaining(double seconds) {
    final total = seconds.round();
    if (total <= 0) return '';
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    if (h > 0) return '${h}h ${m}m left';
    if (m > 0) return '${m}m left';
    return 'Less than a minute left';
  }

  /// Finding 110: history removal with an Undo snackbar; an
  /// accidental long-press / X tap no longer loses the resume
  /// point for good.
  void _removeHistoryWithUndo(WatchEntry entry) {
    // Same PIN gate as Profile history delete (finding 171):
    // Home long-press / X must not bypass parental control.
    removeHistoryWithUndo(context, entry);
  }

  Widget _buildContinueCard(WatchEntry entry) {
    final imageUrl = entry.backdropUrl ?? entry.posterUrl;
    return GestureDetector(
      onTap: () => NavGuard.push(
        context,
        MaterialPageRoute(
          builder: (_) => MovieDetailScreen(
              movie: entry.toMovie(), resumeEntry: entry),
        ),
      ),
      onLongPress: () => _removeHistoryWithUndo(entry),
      child: SizedBox(
        width: 220,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: imageUrl != null && imageUrl.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: tmdbResizedUrl(imageUrl, 'w300'),
                          memCacheWidth: 300,
                          width: 220,
                          height: 110,
                          fit: BoxFit.cover,
                          placeholder: (_, __) => Container(
                            width: 220,
                            height: 110,
                            color: const Color(0xFF131720),
                          ),
                          errorWidget: (_, __, ___) => Container(
                            width: 220,
                            height: 110,
                            color: const Color(0xFF131720),
                            child: const Icon(Icons.movie_rounded,
                                color: Colors.white24, size: 36),
                          ),
                        )
                      : Container(
                          width: 220,
                          height: 110,
                          color: const Color(0xFF131720),
                          child: const Icon(Icons.movie_rounded,
                              color: Colors.white24, size: 36),
                        ),
                ),
                Positioned.fill(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.55),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.play_arrow_rounded,
                          color: Colors.white, size: 26),
                    ),
                  ),
                ),
                Positioned(
                  top: 6,
                  right: 6,
                  child: GestureDetector(
                    onTap: () => _removeHistoryWithUndo(entry),
                    child: Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.6),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.close_rounded,
                          color: Colors.white, size: 16),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: ClipRRect(
                    borderRadius: const BorderRadius.vertical(
                        bottom: Radius.circular(14)),
                    child: LinearProgressIndicator(
                      value: entry.progress,
                      minHeight: 4,
                      backgroundColor: Colors.white24,
                      valueColor: const AlwaysStoppedAnimation<Color>(
                          Color(0xFFE50914)),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              entry.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              [
                if (entry.episodeLabel.isNotEmpty) entry.episodeLabel,
                _formatRemaining(entry.remainingSeconds),
              ].where((t) => t.isNotEmpty).join(' • '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  color: Color(0xFF9EA3AE), fontSize: 11.5),
            ),
          ],
        ),
      ),
    );
  }

  // ── Native Sliver Grid (Zero ShrinkWrap, 60fps Lazy Virtualization) ──
  List<Widget> _buildGridSlivers({
    required String title,
    required List<Movie> movies,
    VoidCallback? onLoadMore,
    bool isLoadingMore = false,
  }) {
    if (movies.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 20),
            child: Center(
              child: Column(
                children: [
                  const Icon(Icons.movie_filter_rounded, color: Colors.white24, size: 52),
                  const SizedBox(height: 12),
                  Text(
                    'No titles currently available in $title',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 13.5, fontWeight: FontWeight.w500),
                  ),
                  const SizedBox(height: 14),
                  ElevatedButton.icon(
                    onPressed: () => _loadFeed(forceRefresh: true),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Retry'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFE50914),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ];
    }

    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.3,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFF131720),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFF202634)),
                ),
                child: Text(
                  '${movies.length} titles',
                  style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 11, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        sliver: SliverGrid.builder(
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            childAspectRatio: 0.58,
            crossAxisSpacing: 8,
            mainAxisSpacing: 10,
          ),
          itemCount: movies.length,
          itemBuilder: (context, idx) => _buildGridCard(movies[idx]),
        ),
      ),
      // Finding 69: category grid load-more.
      if (onLoadMore != null)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 4),
            child: OutlinedButton(
              onPressed: isLoadingMore ? null : onLoadMore,
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white,
                side: const BorderSide(color: Color(0xFF202634)),
                backgroundColor: const Color(0xFF131720),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
              ),
              child: isLoadingMore
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Color(0xFFE50914)),
                    )
                  : const Text('Load more'),
            ),
          ),
        ),
    ];
  }

  Widget _buildGridCard(Movie movie) {
    // A12: Hindi badge only on a real Hindi flag (South-Indian
    // origin alone never proved a Hindi dub exists).
    final hasHindi = movie.isHindi ||
        movie.isHindiDubbed ||
        movie.id == 1399; // Game of Thrones (Hindi full eps via Providers)
    return GestureDetector(
      onTap: () => NavGuard.push(
        context,
        MaterialPageRoute(
          builder: (_) => MovieDetailScreen(
            movie: movie,
            initialHindiAudio: movie.prefersHindiDubByDefault,
          ),
        ),
      ),
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF131720),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFF202634), width: 1),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.35),
              blurRadius: 4,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Poster
            movie.posterUrl != null
                ? CachedNetworkImage(
                    imageUrl: tmdbResizedUrl(movie.posterUrl!, 'w342'),
                    memCacheWidth: 342,
                    fit: BoxFit.cover,
                    placeholder: (_, _) => Container(color: const Color(0xFF131720)),
                    errorWidget: (_, _, _) => _placeholderCard(movie.title),
                  )
                : _placeholderCard(movie.title),

            // Top Badges
            Positioned(
              top: 5, left: 5,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFFE50914),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  movie.mediaType == 'tv' ? 'TV' : 'MOVIE',
                  style: const TextStyle(color: Colors.white, fontSize: 8.5, fontWeight: FontWeight.bold),
                ),
              ),
            ),
            Positioned(
              top: 5, right: 5,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.82),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: Colors.white12, width: 0.5),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.star_rounded, color: Color(0xFFFFB800), size: 10),
                    const SizedBox(width: 2),
                    Text(
                      movie.rating > 0 ? movie.rating.toStringAsFixed(1) : 'N/A',
                      style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
              ),
            ),

            // Bottom gradient + title
            Positioned(
              bottom: 0, left: 0, right: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(6, 16, 6, 6),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Colors.black.withValues(alpha: 0.75),
                      Colors.black.withValues(alpha: 0.98),
                    ],
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (hasHindi) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                        margin: const EdgeInsets.only(bottom: 2),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1F9D55).withValues(alpha: 0.25),
                          borderRadius: BorderRadius.circular(3),
                          border: Border.all(color: const Color(0xFF1F9D55), width: 0.5),
                        ),
                        child: const Text(
                          'HINDI',
                          style: TextStyle(color: Color(0xFF34C759), fontSize: 7.5, fontWeight: FontWeight.w900),
                        ),
                      ),
                    ],
                    Text(
                      movie.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      movie.year.isNotEmpty ? movie.year : 'N/A',
                      style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 9.5),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _placeholderCard(String title) {
    return Container(
      color: const Color(0xFF131720),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 10, color: Color(0xFF9EA3AE)),
          ),
        ),
      ),
    );
  }

  // ── Horizontal scrollable row section ──────────────────────────
  Widget _buildSection({required String title, required List<Movie> movies, String? category}) {
    if (movies.isEmpty) return const SliverToBoxAdapter(child: SizedBox.shrink());

    return SliverToBoxAdapter(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 22, 16, 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.3,
                    ),
                  ),
                ),
                GestureDetector(
                  onTap: () {
                    // Finding 161: explicit category, no title match.
                    if (category != null) {
                      setState(() => _selectedCategory = category);
                      if (_homeScroll.hasClients) {
                        _homeScroll.animateTo(0,
                            duration: const Duration(milliseconds: 300),
                            curve: Curves.easeOut);
                      }
                    }
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: const Color(0xFF131720),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFF202634)),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'See All',
                          style: TextStyle(color: Color(0xFFE50914), fontSize: 11, fontWeight: FontWeight.bold),
                        ),
                        SizedBox(width: 3),
                        Icon(Icons.arrow_forward_ios_rounded, color: Color(0xFFE50914), size: 10),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 195,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              itemCount: movies.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, idx) {
                final movie = movies[idx];
                final hasHindi = movie.isHindi ||
                    movie.isHindiDubbed ||
                    movie.id == 1399; // Game of Thrones (Hindi via Providers)
                return GestureDetector(
                  onTap: () => NavGuard.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => MovieDetailScreen(
                        movie: movie,
                        initialHindiAudio: movie.prefersHindiDubByDefault,
                      ),
                    ),
                  ),
                  child: Container(
                    width: 122,
                    decoration: BoxDecoration(
                      color: const Color(0xFF131720),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFF202634), width: 1),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.35),
                          blurRadius: 4,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (movie.posterUrl != null)
                          CachedNetworkImage(
                            imageUrl:
                                tmdbResizedUrl(movie.posterUrl!, 'w342'),
                            memCacheWidth: 342,
                            fit: BoxFit.cover,
                            placeholder: (_, _) => Container(color: const Color(0xFF131720)),
                            errorWidget: (_, _, _) => Container(
                              color: const Color(0xFF131720),
                              child: Center(
                                child: Text(movie.title, textAlign: TextAlign.center,
                                    style: const TextStyle(fontSize: 10, color: Colors.white70)),
                              ),
                            ),
                          )
                        else
                          Container(
                            color: const Color(0xFF131720),
                            child: Center(
                              child: Text(movie.title, textAlign: TextAlign.center,
                                  style: const TextStyle(fontSize: 11, color: Colors.white)),
                            ),
                          ),
                        Positioned(
                          top: 5, right: 5,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.82),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: Colors.white12, width: 0.5),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.star_rounded, color: Color(0xFFFFB800), size: 10),
                                const SizedBox(width: 2),
                                Text(
                                  movie.rating > 0 ? movie.rating.toStringAsFixed(1) : 'N/A',
                                  style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Positioned(
                          bottom: 0, left: 0, right: 0,
                          child: Container(
                            padding: const EdgeInsets.fromLTRB(6, 16, 6, 6),
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.transparent,
                                  Colors.black.withValues(alpha: 0.75),
                                  Colors.black.withValues(alpha: 0.98),
                                ],
                              ),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (hasHindi) ...[
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                                    margin: const EdgeInsets.only(bottom: 2),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF1F9D55).withValues(alpha: 0.25),
                                      borderRadius: BorderRadius.circular(3),
                                      border: Border.all(color: const Color(0xFF1F9D55), width: 0.5),
                                    ),
                                    child: const Text(
                                      'HINDI',
                                      style: TextStyle(color: Color(0xFF34C759), fontSize: 7.5, fontWeight: FontWeight.w900),
                                    ),
                                  ),
                                ],
                                Text(
                                  movie.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                                ),
                                const SizedBox(height: 1),
                                Text(
                                  movie.year.isNotEmpty ? movie.year : 'N/A',
                                  style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 9.5),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
