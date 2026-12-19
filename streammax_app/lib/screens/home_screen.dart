import '../widgets/ads/ad_widgets.dart';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../main.dart';
import '../models/movie.dart';
import '../providers/hdhub4u_provider.dart';
import '../services/api_service.dart';
import '../services/moviebox_service.dart';
import '../services/player/stream_resolver_service.dart';
import '../widgets/home/top_latest_slider.dart';
import '../widgets/streammax_logo.dart';
import 'movie_detail_screen.dart';
import 'player_screen.dart';
import 'provider_search_screen.dart';
import '../services/firebase_service.dart';
import '../services/watch_history_service.dart';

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

  final List<Map<String, String>> _categories = [
    {'label': 'All', 'icon': '🏠'},
    {'label': 'Latest', 'icon': '🆕'},
    {'label': 'Trending', 'icon': '🔥'},
    {'label': 'Pakistani Serials', 'icon': '🇵🇰'},
    {'label': 'TV Series', 'icon': '📺'},
    {'label': 'Bollywood', 'icon': '🇮🇳'},
    {'label': 'Hollywood', 'icon': '🎬'},
    {'label': 'Hindi Dubbed', 'icon': '🎧'},
    {'label': 'Action', 'icon': '💥'},
    {'label': 'Anime', 'icon': '⛩️'},
    {'label': 'Top Rated', 'icon': '⭐'},
  ];

  @override
  void initState() {
    super.initState();
    FirebaseService().logScreenView('HomeScreen');
    _loadFeed();
    MovieBoxService.warmUp();
    HdHub4uProvider.warmUp();
  }

  Future<void> _loadFeed() async {
    // 1. Instantly display cached home feed if present (0 ms launch!)
    final cached = await ApiService.getCachedHomeFeed();
    if (cached != null && mounted && _heroMovies.isEmpty) {
      _applyFeed(cached);
      if (mounted) setState(() => _isLoading = false);
    }

    // 2. Fetch fresh feed from network
    try {
      final feed = await ApiService.getHomeFeed();
      if (mounted) {
        _applyFeed(feed);
        setState(() {
          _isOffline = false;
          _isLoading = false;
        });
      }
    } catch (_) {
      // If offline and no cache was found, load offline sample feed
      if (_heroMovies.isEmpty) {
        final fallback = await ApiService.getHomeFeed(isOfflineOnly: true);
        if (mounted) _applyFeed(fallback);
      }
      if (mounted) {
        setState(() {
          _isOffline = true;
          _isLoading = false;
        });
      }
    }
  }

  void _applyFeed(Map<String, List<Movie>> feed) {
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
    final isHindiAudio = movie.prefersHindiDubByDefault;
    final resolved = await StreamResolverService.resolveServers(
      movie,
      isTv: isTv,
      season: 1,
      episode: 1,
      isHindiAudio: isHindiAudio,
    );
    if (!mounted) return;

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          movie: movie,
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
        onRefresh: _loadFeed,
        child: CustomScrollView(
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
                      final icon = cat['icon']!;
                      final isSelected = label == _selectedCategory;
                      return GestureDetector(
                        onTap: () => setState(() => _selectedCategory = label),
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
                            '$icon $label',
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
                  onRetry: _loadFeed,
                  onPlayNow: _playFeaturedMovie,
                  onDetails: (movie) => Navigator.push(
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
                    onTap: () => Navigator.push(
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
                          color: const Color(0xFF00C853).withValues(alpha: 0.5),
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: const Color(0xFF00C853)
                                  .withValues(alpha: 0.18),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(
                              Icons.download_rounded,
                              color: Color(0xFF00E676),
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
                            color: Color(0xFF00E676),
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
                title: '${_categories.firstWhere((c) => c['label'] == _selectedCategory)['icon']!} $_selectedCategory',
                movies: _currentList,
              ),

            // ── 4. All Tab — 30 Latest Movies Virtualized Grid ───────
            if (_selectedCategory == 'All')
              ..._buildGridSlivers(
                title: '🆕 30 Latest Movies',
                movies: _latestMovies.take(30).toList(),
              ),

            // ── 5. All Tab — Horizontal Movie Sections ──────────────
            if (_selectedCategory == 'All') ...[
              _buildSection(title: '🔥 Trending Worldwide',           movies: _trendingMovies),
              const SliverToBoxAdapter(child: NativeAdWidget()),
              if (_pakistaniDramas.isNotEmpty)
                _buildSection(title: '🇵🇰 Pakistani Drama Serials',     movies: _pakistaniDramas),
              _buildSection(title: '📺 Top TV Series & Shows',        movies: _series),
              _buildSection(title: '🇮🇳 Bollywood & Hindi Cinema',    movies: _bollywood),
              const SliverToBoxAdapter(child: NativeAdWidget()),
              _buildSection(title: '🎬 Hollywood Blockbusters',       movies: _hollywood),
              _buildSection(title: '🎧 Hindi Dubbed Hollywood',       movies: _hindiDubbed),
              _buildSection(title: '💥 Action & Thrillers',           movies: _action),
              _buildSection(title: '⛩️ Popular Anime',               movies: _anime),
              _buildSection(title: '⭐ Critically Acclaimed',         movies: _topRated),
            ],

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
          future: WatchHistoryService().getAll(),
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
                    '▶ Continue Watching',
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

  Widget _buildContinueCard(WatchEntry entry) {
    final imageUrl = entry.backdropUrl ?? entry.posterUrl;
    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => MovieDetailScreen(movie: entry.toMovie()),
        ),
      ),
      onLongPress: () => WatchHistoryService().remove(entry.key),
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
                          imageUrl: imageUrl,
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
                    onTap: () => WatchHistoryService().remove(entry.key),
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
  List<Widget> _buildGridSlivers({required String title, required List<Movie> movies}) {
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
                    onPressed: _loadFeed,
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
    ];
  }

  Widget _buildGridCard(Movie movie) {
    final hasHindi = movie.isHindi ||
        movie.isHindiDubbed ||
        movie.isSouthIndian ||
        movie.id == 1399; // Game of Thrones (Hindi full eps via Providers)
    return GestureDetector(
      onTap: () => Navigator.push(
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
                    imageUrl: movie.posterUrl!,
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
                  movie.mediaType == 'tv' ? 'TV' : 'HD',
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
                      movie.rating.toStringAsFixed(1),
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
                          color: const Color(0xFF00C853).withValues(alpha: 0.25),
                          borderRadius: BorderRadius.circular(3),
                          border: Border.all(color: const Color(0xFF00C853), width: 0.5),
                        ),
                        child: const Text(
                          '🎧 HINDI',
                          style: TextStyle(color: Color(0xFF00E676), fontSize: 7.5, fontWeight: FontWeight.w900),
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
                      movie.year.isNotEmpty ? movie.year : '2024',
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
  Widget _buildSection({required String title, required List<Movie> movies}) {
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
                    final catMap = {
                      'Trending': 'Trending', 'Pakistani': 'Pakistani Serials',
                      'TV Series': 'TV Series', 'Bollywood': 'Bollywood',
                      'Hollywood': 'Hollywood', 'Hindi Dubbed': 'Hindi Dubbed',
                      'Action': 'Action', 'Anime': 'Anime', 'Critically': 'Top Rated',
                    };
                    final matchKey = catMap.keys.firstWhere(
                        (k) => title.contains(k), orElse: () => '');
                    if (matchKey.isNotEmpty) {
                      setState(() => _selectedCategory = catMap[matchKey]!);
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
                    movie.isSouthIndian ||
                    movie.id == 1399; // Game of Thrones (Hindi via Providers)
                return GestureDetector(
                  onTap: () => Navigator.push(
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
                            imageUrl: movie.posterUrl!,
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
                                  movie.rating.toStringAsFixed(1),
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
                                      color: const Color(0xFF00C853).withValues(alpha: 0.25),
                                      borderRadius: BorderRadius.circular(3),
                                      border: Border.all(color: const Color(0xFF00C853), width: 0.5),
                                    ),
                                    child: const Text(
                                      '🎧 HINDI',
                                      style: TextStyle(color: Color(0xFF00E676), fontSize: 7.5, fontWeight: FontWeight.w900),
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
                                  movie.year.isNotEmpty ? movie.year : '2024',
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
