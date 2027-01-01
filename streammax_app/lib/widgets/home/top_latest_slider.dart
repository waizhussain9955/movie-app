import 'dart:async';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../models/movie.dart';

/// Interactive Top 5 Latest Movies cinematic carousel for the Home Screen.
class TopLatestMoviesSlider extends StatefulWidget {
  final List<Movie> movies;
  final bool isLoading;
  final VoidCallback onRetry;
  final ValueChanged<Movie> onPlayNow;
  final ValueChanged<Movie> onDetails;

  const TopLatestMoviesSlider({
    super.key,
    required this.movies,
    this.isLoading = false,
    required this.onRetry,
    required this.onPlayNow,
    required this.onDetails,
  });

  @override
  State<TopLatestMoviesSlider> createState() => _TopLatestMoviesSliderState();
}

class _TopLatestMoviesSliderState extends State<TopLatestMoviesSlider>
    with WidgetsBindingObserver {
  late final PageController _pageController;
  int _currentIndex = 0;
  Timer? _autoPlayTimer;
  Timer? _resumeTimer;
  bool _userInteracting = false;

  /// Finding 65: auto-slide only while this tab is the visible one
  /// (TickerMode from the tab shell) and no route covers the home
  /// screen. Timer.periodic itself ignores TickerMode, so gate here.
  bool _tickerEnabled = true;
  bool _routeIsCurrent = true;
  bool _appResumed = true;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Timer.periodic keeps firing in background: gate auto-slide
    // so pages do not advance (and animate) while app is away.
    _appResumed = state == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerEnabled = TickerMode.of(context);
    _routeIsCurrent = ModalRoute.of(context)?.isCurrent ?? true;
  }

  @override
  void initState() {
    super.initState();
    _pageController = PageController(viewportFraction: 1.0);
    WidgetsBinding.instance.addObserver(this);
    _startAutoPlay();
  }

  @override
  void didUpdateWidget(covariant TopLatestMoviesSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.movies.length != oldWidget.movies.length &&
        _currentIndex >= widget.movies.length) {
      _currentIndex = 0;
      if (_pageController.hasClients) {
        _pageController.jumpToPage(0);
      }
    }
  }

  void _startAutoPlay() {
    _autoPlayTimer?.cancel();
    _autoPlayTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!mounted || _userInteracting || widget.movies.length <= 1) return;
      if (!_tickerEnabled || !_routeIsCurrent || !_appResumed) return;
      if (!_pageController.hasClients) return;
      final next = (_currentIndex + 1) % widget.movies.length;
      _pageController.animateToPage(
        next,
        duration: const Duration(milliseconds: 520),
        curve: Curves.easeInOutCubic,
      );
    });
  }

  void _pauseForUserInteraction() {
    _userInteracting = true;
    _resumeTimer?.cancel();
  }

  void _scheduleAutoPlayResume() {
    _resumeTimer?.cancel();
    _resumeTimer = Timer(const Duration(seconds: 6), () {
      if (mounted) {
        _userInteracting = false;
      }
    });
  }

  void _goToPage(int target) {
    if (!_pageController.hasClients || widget.movies.isEmpty) return;
    _pauseForUserInteraction();
    final safeIdx = (target + widget.movies.length) % widget.movies.length;
    _pageController.animateToPage(
      safeIdx,
      duration: const Duration(milliseconds: 380),
      curve: Curves.easeOutCubic,
    );
    _scheduleAutoPlayResume();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _autoPlayTimer?.cancel();
    _resumeTimer?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screenHeight = MediaQuery.sizeOf(context).height;
    final heroHeight = (screenHeight * 0.48).clamp(330.0, 440.0);

    if (widget.isLoading && widget.movies.isEmpty) {
      return Container(
        height: heroHeight,
        margin: const EdgeInsets.fromLTRB(14, 12, 14, 6),
        decoration: BoxDecoration(
          color: const Color(0xFF131720),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: const Color(0xFF202634)),
        ),
        child: const Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircularProgressIndicator(color: Color(0xFFE50914), strokeWidth: 3),
              SizedBox(height: 12),
              Text(
                'Loading Top 5 Latest Movies...',
                style: TextStyle(color: Color(0xFF9EA3AE), fontSize: 12.5),
              ),
            ],
          ),
        ),
      );
    }

    if (widget.movies.isEmpty) {
      return Container(
        height: 230,
        margin: const EdgeInsets.fromLTRB(14, 12, 14, 6),
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: const Color(0xFF131720),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: const Color(0xFF202634)),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.cloud_off_rounded, color: Color(0xFFE50914), size: 36),
            const SizedBox(height: 10),
            const Text(
              'Unable to load latest featured movies',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14),
            ),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: widget.onRetry,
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
      );
    }

    final slides = widget.movies.take(5).toList();

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          height: heroHeight,
          margin: const EdgeInsets.fromLTRB(14, 12, 14, 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0xFF202634), width: 1),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.65),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Listener(
            onPointerDown: (_) => _pauseForUserInteraction(),
            onPointerUp: (_) => _scheduleAutoPlayResume(),
            onPointerCancel: (_) => _scheduleAutoPlayResume(),
            child: Stack(
              fit: StackFit.expand,
              children: [
                PageView.builder(
                  controller: _pageController,
                  physics: const BouncingScrollPhysics(),
                  itemCount: slides.length,
                  onPageChanged: (index) {
                    if (mounted) setState(() => _currentIndex = index);
                  },
                  itemBuilder: (context, idx) => _buildSlide(context, slides[idx], idx),
                ),

                // Top-left slide counter pill
                Positioned(
                  top: 12,
                  left: 12,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.65),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Text(
                      'TOP ${idxLabel(_currentIndex, slides.length)} LATEST',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ),
                ),

                // Subtle Left / Right navigation arrows
                if (slides.length > 1) ...[
                  Positioned(
                    left: 8,
                    top: 0,
                    bottom: 80,
                    child: Center(
                      child: _NavArrowButton(
                        icon: Icons.chevron_left_rounded,
                        tooltip: 'Previous Movie',
                        onTap: () => _goToPage(_currentIndex - 1),
                      ),
                    ),
                  ),
                  Positioned(
                    right: 8,
                    top: 0,
                    bottom: 80,
                    child: Center(
                      child: _NavArrowButton(
                        icon: Icons.chevron_right_rounded,
                        tooltip: 'Next Movie',
                        onTap: () => _goToPage(_currentIndex + 1),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),

        // Carousel Slide Indicator Dots
        if (slides.length > 1)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: List.generate(slides.length, (idx) {
              final active = idx == _currentIndex;
              // Finding 225: 48dp hit area + TalkBack label,
              // visual dot stays small.
              return Semantics(
                button: true,
                selected: active,
                label: 'Slide ${idx + 1} of ${slides.length}',
                child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _goToPage(idx),
                child: Container(
                  width: 48,
                  height: 48,
                  alignment: Alignment.center,
                  child: AnimatedContainer(
                  duration: const Duration(milliseconds: 240),
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  width: active ? 22 : 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: active ? const Color(0xFFE50914) : const Color(0xFF2B3244),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  ),
                ),
                ),
              );
            }),
          ),
      ],
    );
  }

  String idxLabel(int index, int total) => '${index + 1}/$total';

  Widget _buildSlide(BuildContext context, Movie movie, int index) {
    final imageUrl = movie.backdropUrl ?? movie.posterUrl;
    return GestureDetector(
      onTap: () => widget.onDetails(movie),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (imageUrl != null && imageUrl.isNotEmpty)
            CachedNetworkImage(
              imageUrl: tmdbResizedUrl(imageUrl, 'w780'),
              memCacheWidth: 780,
              fit: BoxFit.cover,
              placeholder: (_, _) => Container(color: const Color(0xFF131720)),
              errorWidget: (_, _, _) => _fallbackArtwork(),
            )
          else
            _fallbackArtwork(),

          // Multi-stop dark cinematic gradient
          Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0.0, 0.42, 0.76, 1.0],
                colors: [
                  Colors.black.withValues(alpha: 0.32),
                  Colors.transparent,
                  Colors.black.withValues(alpha: 0.78),
                  const Color(0xFF0A0C10),
                ],
              ),
            ),
          ),

          // Bottom metadata + CTA buttons
          Positioned(
            bottom: 16,
            left: 16,
            right: 16,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE50914),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    movie.isUpcoming
                        ? 'COMING SOON'
                        : 'NOW PLAYING IN CINEMAS',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 9.5,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  movie.title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    height: 1.2,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 8),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFB800),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.star_rounded, color: Colors.black, size: 12),
                          const SizedBox(width: 2),
                          Text(
                            movie.rating.toStringAsFixed(1),
                            style: const TextStyle(
                              color: Colors.black,
                              fontWeight: FontWeight.bold,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      movie.year.isNotEmpty ? movie.year : 'Latest',
                      style: const TextStyle(
                        color: Color(0xFFCFD4DF),
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        movie.mediaType == 'tv' ? 'SERIES' : 'MOVIE',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    if (movie.isHindi || movie.isHindiDubbed)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1F9D55).withValues(alpha: 0.22),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: const Color(0xFF1F9D55), width: 0.7),
                        ),
                        child: const Text(
                          'Multi-Audio',
                          style: TextStyle(
                            color: Color(0xFF34C759),
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    ElevatedButton.icon(
                      icon: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 22),
                      label: const Text(
                        'Play Now',
                        style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFE50914),
                        foregroundColor: Colors.white,
                        minimumSize: const Size(124, 42),
                        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
                        elevation: 4,
                      ),
                      onPressed: () => widget.onPlayNow(movie),
                    ),
                    const SizedBox(width: 12),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.info_outline_rounded, color: Colors.white, size: 18),
                      label: const Text(
                        'Details',
                        style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: Color(0xFF2B3244), width: 1.2),
                        backgroundColor: Colors.black.withValues(alpha: 0.45),
                        minimumSize: const Size(110, 42),
                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
                      ),
                      onPressed: () => widget.onDetails(movie),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _fallbackArtwork() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF1E0B10), Color(0xFF0A0C10)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 90),
          child: Icon(
            Icons.movie_creation_outlined,
            size: 64,
            color: Colors.white.withValues(alpha: 0.12),
          ),
        ),
      ),
    );
  }
}

class _NavArrowButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  const _NavArrowButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withValues(alpha: 0.45),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Tooltip(
          message: tooltip,
          child: SizedBox(
            width: 36,
            height: 36,
            child: Icon(icon, color: Colors.white, size: 22),
          ),
        ),
      ),
    );
  }
}
