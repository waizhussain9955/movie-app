import '../services/ads_service.dart';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../models/movie.dart';
import '../services/api_service.dart';
import '../services/download_service.dart';
import '../services/player/stream_resolver_service.dart';
import 'player_screen.dart';
import 'provider_search_screen.dart';
import '../services/firebase_service.dart';
import '../services/watch_history_service.dart';
import '../widgets/player/download_server_sheet.dart';

class MovieDetailScreen extends StatefulWidget {
  final Movie movie;
  final bool initialHindiAudio;

  const MovieDetailScreen({
    super.key,
    required this.movie,
    this.initialHindiAudio = false,
  });

  @override
  State<MovieDetailScreen> createState() => _MovieDetailScreenState();
}

class _MovieDetailScreenState extends State<MovieDetailScreen> {
  late Movie _currentMovie;
  List<Season> _seasons = [];
  int _selectedSeasonNumber = 1;
  List<Episode> _episodes = [];
  bool _isLoadingEpisodes = false;
  late bool _isHindiAudio;
  bool _isOverviewExpanded = false;
  WatchEntry? _resumeEntry;
  late final VoidCallback _historyListener;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      AdsService.instance.maybeShowRewardedInterstitial();
    });
    _currentMovie = widget.movie;
    // Bollywood (hi), Money Heist (71446), Hindi Dubbed catalog items, and South Indian
    // titles (ta/te/kn/ml like Jailer, Pushpa, Salaar, KGF) default to Hindi Dubbed.
    _isHindiAudio = widget.initialHindiAudio || _currentMovie.prefersHindiDubByDefault;
    FirebaseService().logMovieView(
      title: widget.movie.title,
      id: widget.movie.id.toString(),
      category: widget.movie.mediaType,
    );
    _historyListener = () {
      if (mounted) _loadResumeEntry();
    };
    WatchHistoryService().revision.addListener(_historyListener);
    _loadResumeEntry();
    _fetchDetails().then((_) {
      if (mounted) _loadResumeEntry();
    });
  }

  @override
  void dispose() {
    WatchHistoryService().revision.removeListener(_historyListener);
    super.dispose();
  }

  /// Latest unfinished watch entry for this title (TV: most recent
  /// episode), shown as the Resume button. Local history only.
  Future<void> _loadResumeEntry() async {
    final entry =
        await WatchHistoryService().getLatestForTitle(_currentMovie.id);
    if (!mounted) return;
    final usable = entry != null &&
        entry.mediaType == _currentMovie.mediaType &&
        !entry.isFinished &&
        entry.positionSeconds >= 10;
    setState(() => _resumeEntry = usable ? entry : null);
  }

  String _formatPosition(double seconds) {
    final total = seconds.round();
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final sec = total % 60;
    final mm = h > 0 ? m.toString().padLeft(2, '0') : '$m';
    final ss = sec.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  Future<void> _startOver() async {
    final entry = _resumeEntry;
    if (entry != null) {
      await WatchHistoryService().remove(entry.key);
      // Also clear any older S1 E1 position so Start Over truly starts
      // from the beginning instead of resuming episode 1 mid-way.
      if (_currentMovie.mediaType == 'tv') {
        await WatchHistoryService().remove(
          WatchHistoryService.entryKey(_currentMovie.id,
              season: 1, episode: 1),
        );
      }
    }
    if (!mounted) return;
    setState(() => _resumeEntry = null);
    _launchPlayer(season: 1, episode: 1);
  }

  Future<void> _fetchDetails() async {
    final inheritHindiDub = widget.movie.isHindiDubbed;
    // 1. If candidate is explicitly 'tv', load TV details
    if (_currentMovie.mediaType == 'tv') {
      final tvData = await ApiService.getTVDetails(widget.movie.id);
      final seasons = tvData['seasons'] as List<Season>? ?? [];
      if (seasons.isNotEmpty && mounted) {
        final mergedTv = (tvData['movie'] as Movie).copyWith(
          mediaType: 'tv',
          isHindiDubbed: inheritHindiDub,
        );
        setState(() {
          _currentMovie = mergedTv;
          _isHindiAudio = widget.initialHindiAudio || mergedTv.prefersHindiDubByDefault;
          _seasons = seasons;
          _selectedSeasonNumber = seasons.first.seasonNumber;
        });
        _loadEpisodes(_selectedSeasonNumber);
        return;
      }
    }

    // 2. Try Movie Details
    final full = await ApiService.getMovieDetails(widget.movie.id);

    // Verify title matches (so Money Heist ID 71446 isn't misidentified as a random movie with same ID)
    final titleMatch = full != null &&
        (full.title.toLowerCase().contains(widget.movie.title.toLowerCase()) ||
         widget.movie.title.toLowerCase().contains(full.title.toLowerCase()));

    if (full != null && titleMatch && mounted) {
      final merged = full.copyWith(
        isHindiDubbed: full.isHindiDubbed || inheritHindiDub,
      );
      setState(() {
        _currentMovie = merged;
        _isHindiAudio = widget.initialHindiAudio || merged.prefersHindiDubByDefault;
      });
      return;
    }

    // 3. Fallback: If movie returned null (404) or title mismatched, check TV details!
    final tvData = await ApiService.getTVDetails(widget.movie.id);
    final fallbackSeasons = tvData['seasons'] as List<Season>? ?? [];
    if (fallbackSeasons.isNotEmpty && mounted) {
      final mergedTv = (tvData['movie'] as Movie).copyWith(
        mediaType: 'tv',
        isHindiDubbed: inheritHindiDub,
      );
      setState(() {
        _currentMovie = mergedTv;
        _isHindiAudio = widget.initialHindiAudio || mergedTv.prefersHindiDubByDefault;
        _seasons = fallbackSeasons;
        _selectedSeasonNumber = fallbackSeasons.first.seasonNumber;
      });
      _loadEpisodes(_selectedSeasonNumber);
    } else if (full != null && mounted) {
      final merged = full.copyWith(
        isHindiDubbed: full.isHindiDubbed || inheritHindiDub,
      );
      setState(() {
        _currentMovie = merged;
        _isHindiAudio = widget.initialHindiAudio || merged.prefersHindiDubByDefault;
      });
    }
  }

  Future<void> _loadEpisodes(int seasonNumber) async {
    setState(() => _isLoadingEpisodes = true);
    final eps = await ApiService.getSeasonEpisodes(_currentMovie.id, seasonNumber);
    if (mounted) {
      setState(() {
        _episodes = eps;
        _isLoadingEpisodes = false;
      });
    }
  }

  Future<void> _launchPlayer({int? season, int? episode, String? episodeTitle}) async {
    final isTv = _currentMovie.mediaType == 'tv';
    final sNum = season ?? 1;
    final epNum = episode ?? 1;

    // Show instant high-contrast SnackBar while resolving Fast Streaming Mirrors
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xF0131720),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: const Color(0xFFE50914).withValues(alpha: 0.5), width: 1.0),
        ),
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

    // If TV and episodes haven't loaded yet, try to load them right now!
    List<Episode> episodesToPass = List.from(_episodes);
    if (isTv && episodesToPass.isEmpty) {
      try {
        episodesToPass = await ApiService.getSeasonEpisodes(_currentMovie.id, sNum);
        if (mounted) setState(() => _episodes = episodesToPass);
      } catch (_) {}
    }

    // Resolve fast streams in parallel (MovieBox + NetMirror + live mirrors)
    final resolved = await StreamResolverService.resolveServers(
      _currentMovie,
      isTv: isTv,
      season: sNum,
      episode: epNum,
      isHindiAudio: _isHindiAudio,
    );

    if (mounted) {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => PlayerScreen(
            movie: _currentMovie,
            servers: resolved.servers,
            episodeTitle: episodeTitle ?? (isTv ? 'Season $sNum Episode $epNum' : null),
            seasonNumber: isTv ? sNum : null,
            episodeNumber: isTv ? epNum : null,
            initialHindiAudio: _isHindiAudio,
            allEpisodes: isTv ? episodesToPass : null,
          ),
        ),
      );
      if (mounted) _loadResumeEntry();
    }
  }

  void _playEpisode(Episode episode) {
    _launchPlayer(
      season: episode.seasonNumber,
      episode: episode.episodeNumber,
      episodeTitle: 'S${episode.seasonNumber} E${episode.episodeNumber}: ${episode.name}',
    );
  }

  void _showEpisodeDownloadSnack(String message, bool ok) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xF0131720),
        margin: const EdgeInsets.symmetric(horizontal: 32, vertical: 20),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: (ok ? const Color(0xFF00E676) : const Color(0xFFE50914))
                .withValues(alpha: 0.5),
            width: 1.0,
          ),
        ),
        content: Text(
          message,
          style: const TextStyle(
              color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w600),
        ),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  bool get _isGameOfThrones => _currentMovie.id == 1399;

  /// Game of Thrones Hindi: straight to the HDHub4u season list
  /// (Season 1-8 Hindi full episodes in one place).
  void _openHindiProviders() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ProviderSearchScreen(
          initialQuery: _currentMovie.title,
          movie: _currentMovie,
          initialProvider: 'hdhub4u',
        ),
      ),
    );
  }

  /// Downloads one episode as its own offline item
  /// (`movie_<id>_s<season>e<episode>.mp4` in My Downloads). The user picks
  /// the server first: server URLs embed the episode, so the list is
  /// generated for this exact episode. "Auto" keeps the old MovieBox /
  /// providers fallback.
  /// GOT Hindi Watch server for a season, shown in download sheets so
  /// the Hindi server is visible there too (tap opens the Hindi list;
  /// direct stream download happens inside the player).
  StreamServer _gotHindiServer(int season) {
    final s = season.clamp(1, 8).toString().padLeft(2, '0');
    return StreamServer(
      id: 9002,
      name: '🇮🇳 Hindi — HDHub4u Watch (Season $season Full)',
      quality: 'Hindi',
      url: 'https://hdplay4u.tv/series/tt0944947/s-$s',
    );
  }

  /// One-tap Hindi download from the detail screen: opens the Hindi
  /// Watch server in the player, which auto-downloads the live Hindi
  /// stream (video + audio) as soon as playback starts.
  void _downloadHindiEpisode(int season, int episode, String title) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          movie: _currentMovie,
          servers: [
            _gotHindiServer(season),
            ...ApiService.generateServers(
              _currentMovie.id,
              isTv: true,
              season: season,
              episode: episode,
              imdbId: _currentMovie.imdbId,
            ),
          ],
          episodeTitle: title,
          seasonNumber: season,
          episodeNumber: episode,
          initialHindiAudio: true,
          autoDownloadOnPlay: true,
          allEpisodes: _episodes.isEmpty ? null : List.from(_episodes),
        ),
      ),
    );
  }

  /// HD Hindi (Play4u) server for one episode, when an IMDb id is known.
  StreamServer? _hdHindiEpisodeServer(int season, int episode) {
    final imdb = _currentMovie.imdbId;
    if (imdb == null || imdb.isEmpty) return null;
    final s = season.toString().padLeft(2, '0');
    final e = episode.toString().padLeft(2, '0');
    return StreamServer(
      id: 9003,
      name: '🇮🇳 HD Hindi',
      quality: '1080p HD',
      url: 'https://play4u.org/series/$imdb/s-$s/ep-$e',
    );
  }

  /// One-tap HD Hindi download for any series: opens the Play4u server
  /// in the player, which auto-downloads the live Hindi stream.
  void _downloadHdHindiEpisode(int season, int episode, String title) {
    final hindi = _hdHindiEpisodeServer(season, episode);
    if (hindi == null) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          movie: _currentMovie,
          servers: [
            hindi,
            ...ApiService.generateServers(
              _currentMovie.id,
              isTv: true,
              season: season,
              episode: episode,
              imdbId: _currentMovie.imdbId,
            ),
          ],
          episodeTitle: title,
          seasonNumber: season,
          episodeNumber: episode,
          initialHindiAudio: true,
          autoDownloadOnPlay: true,
          allEpisodes: _episodes.isEmpty ? null : List.from(_episodes),
        ),
      ),
    );
  }

  Future<void> _downloadEpisode(Episode episode) async {
    final servers = ApiService.generateServers(
      _currentMovie.id,
      isTv: _currentMovie.mediaType == 'tv',
      season: episode.seasonNumber,
      episode: episode.episodeNumber,
      isHindiAudio: _isHindiAudio,
      originalLanguage: _currentMovie.originalLanguage,
      imdbId: _currentMovie.imdbId,
    );
    if (!mounted) return;
    await showDownloadServerSheet(
      context: context,
      servers: servers,
      currentServerIndex: -1,
      extraRowTitle:
          _isGameOfThrones ? '🇮🇳 Hindi — All Seasons Full Episodes' : null,
      extraRowSubtitle:
          'HDHub4u se Season 1-8 Hindi download / watch, ek hi jagah',
      onExtraRowTap: _isGameOfThrones ? _openHindiProviders : null,
      onWatchOnlyTap: _isGameOfThrones
          ? () => _downloadHindiEpisode(
                episode.seasonNumber,
                episode.episodeNumber,
                'S${episode.seasonNumber} E${episode.episodeNumber} Hindi: ${episode.name}',
              )
          : () => _downloadHdHindiEpisode(
                episode.seasonNumber,
                episode.episodeNumber,
                'S${episode.seasonNumber} E${episode.episodeNumber} Hindi: ${episode.name}',
              ),
      onSelectServer: (server, index) async {
        if (!mounted) return;
        final messenger = ScaffoldMessenger.of(context);
        messenger.showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            backgroundColor: const Color(0xF0131720),
            margin: const EdgeInsets.symmetric(horizontal: 40, vertical: 20),
            content: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Color(0xFFE50914)),
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    'Resolving S${episode.seasonNumber} E${episode.episodeNumber} download...',
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            duration: const Duration(seconds: 2),
          ),
        );
        final result = server == null
            ? await DownloadService().startDownload(
                _currentMovie,
                season: episode.seasonNumber,
                episode: episode.episodeNumber,
                episodeTitle:
                    'S${episode.seasonNumber} E${episode.episodeNumber}: ${episode.name}',
              )
            : await DownloadService().startDownloadFromServer(
                _currentMovie,
                server,
                season: episode.seasonNumber,
                episode: episode.episodeNumber,
                episodeTitle:
                    'S${episode.seasonNumber} E${episode.episodeNumber}: ${episode.name}',
                isHindiAudio: _isHindiAudio,
              );
        if (!mounted) return;
        messenger.hideCurrentSnackBar();
        _showEpisodeDownloadSnack(result.message, result.isOk);
      },
    );
  }

  /// Queues every episode of the currently selected season, one at a time.
  /// The user picks the server first (or Auto for the old fallback); the
  /// same list position is regenerated for every episode, since server
  /// URLs embed the episode number.
  Future<void> _downloadSeason() async {
    var eps = List<Episode>.from(_episodes);
    if (eps.isEmpty) {
      eps = await ApiService.getSeasonEpisodes(
          _currentMovie.id, _selectedSeasonNumber);
      if (mounted) setState(() => _episodes = eps);
    }
    if (eps.isEmpty) {
      _showEpisodeDownloadSnack(
          'No episodes found for Season $_selectedSeasonNumber.', false);
      return;
    }
    final firstEp = eps.first;
    final servers = ApiService.generateServers(
      _currentMovie.id,
      isTv: _currentMovie.mediaType == 'tv',
      season: _selectedSeasonNumber,
      episode: firstEp.episodeNumber,
      isHindiAudio: _isHindiAudio,
      originalLanguage: _currentMovie.originalLanguage,
      imdbId: _currentMovie.imdbId,
    );
    if (!mounted) return;
    await showDownloadServerSheet(
      context: context,
      servers: servers,
      currentServerIndex: -1,
      extraRowTitle:
          _isGameOfThrones ? '🇮🇳 Hindi — All Seasons Full Episodes' : null,
      extraRowSubtitle:
          'HDHub4u se Season 1-8 Hindi download / watch, ek hi jagah',
      onExtraRowTap: _isGameOfThrones ? _openHindiProviders : null,
      onWatchOnlyTap: _isGameOfThrones
          ? () => _downloadHindiEpisode(
                _selectedSeasonNumber,
                1,
                'S$_selectedSeasonNumber E1 Hindi',
              )
          : () => _downloadHdHindiEpisode(
                _selectedSeasonNumber,
                1,
                'S$_selectedSeasonNumber E1 Hindi',
              ),
      onSelectServer: (server, index) async {
        if (!mounted) return;
        final messenger = ScaffoldMessenger.of(context);
        messenger.showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            backgroundColor: const Color(0xF0131720),
            margin: const EdgeInsets.symmetric(horizontal: 40, vertical: 20),
            content: Text(
              'Queueing Season $_selectedSeasonNumber (${eps.length} episodes)...',
              style: const TextStyle(
                  color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
            ),
            duration: const Duration(seconds: 2),
          ),
        );
        final result = await DownloadService().startSeasonDownload(
          _currentMovie,
          seasonNumber: _selectedSeasonNumber,
          episodes: eps,
          server: server,
          serverIndex: server == null ? null : index,
          isHindiAudio: _isHindiAudio,
        );
        if (!mounted) return;
        messenger.hideCurrentSnackBar();
        _showEpisodeDownloadSnack(
            result.message, result.started > 0 || result.already > 0);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final isTv = _currentMovie.mediaType == 'tv';

    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {},
      child: Scaffold(
        backgroundColor: const Color(0xFF0A0C10),
        body: CustomScrollView(
          physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
          slivers: [
            // 1. Sliver App Bar with Backdrop Image & Back Button
            SliverAppBar(
              expandedHeight: 280,
              pinned: true,
              backgroundColor: const Color(0xFF0A0C10),
              elevation: 0,
              scrolledUnderElevation: 0,
              leading: Container(
                margin: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.65),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white12),
                ),
                child: IconButton(
                  icon: const Icon(Icons.arrow_back_rounded, color: Colors.white, size: 20),
                  onPressed: () => Navigator.pop(context),
                ),
              ),
              flexibleSpace: FlexibleSpaceBar(
                background: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (_currentMovie.backdropUrl != null || _currentMovie.posterUrl != null)
                      CachedNetworkImage(
                        imageUrl: _currentMovie.backdropUrl ?? _currentMovie.posterUrl!,
                        fit: BoxFit.cover,
                        placeholder: (_, _) => Container(color: const Color(0xFF131720)),
                        errorWidget: (_, _, _) => Container(color: const Color(0xFF131720)),
                      ),
                    Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          stops: const [0.0, 0.45, 0.8, 1.0],
                          colors: [
                            Colors.black.withValues(alpha: 0.4),
                            Colors.transparent,
                            Colors.black.withValues(alpha: 0.7),
                            const Color(0xFF0A0C10),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // 2. Movie Information & Clean Action Buttons
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Title
                    Text(
                      _currentMovie.title,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 10),

                    // Meta Info Row (Rating, Year, HD Badge, Media Type)
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFB800),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.star_rounded, color: Colors.black, size: 13),
                              const SizedBox(width: 2),
                              Text(
                                _currentMovie.rating.toStringAsFixed(1),
                                style: const TextStyle(
                                  color: Colors.black,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 11.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Text(
                          _currentMovie.year.isNotEmpty ? _currentMovie.year : '2024',
                          style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 13, fontWeight: FontWeight.w500),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                          decoration: BoxDecoration(
                            color: const Color(0xFF131720),
                            border: Border.all(color: const Color(0xFF202634)),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            isTv ? 'TV SERIES' : '1080p FULL HD',
                            style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 10.5, fontWeight: FontWeight.bold),
                          ),
                        ),
                        if (_currentMovie.isUpcoming)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                            decoration: BoxDecoration(
                              color: Colors.orange.withValues(alpha: 0.2),
                              border: Border.all(color: Colors.orange, width: 0.8),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: const Text(
                              'In Theaters',
                              style: TextStyle(color: Colors.orange, fontSize: 10.5, fontWeight: FontWeight.bold),
                            ),
                          )
                        else
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                            decoration: BoxDecoration(
                              color: const Color(0xFF00C853).withValues(alpha: 0.18),
                              border: Border.all(color: const Color(0xFF00C853), width: 0.8),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: const Text(
                              'Stream Ready',
                              style: TextStyle(color: Color(0xFF00E676), fontSize: 10.5, fontWeight: FontWeight.bold),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    // Audio Track / Language Selector (Conditional)
                    if (_currentMovie.originalLanguage == 'ur')
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        decoration: BoxDecoration(
                          color: const Color(0xFF131720),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: const Color(0xFF202634)),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.language_rounded, color: Color(0xFF00E676), size: 18),
                            const SizedBox(width: 8),
                            const Text(
                              'Language: ',
                              style: TextStyle(color: Color(0xFF9EA3AE), fontSize: 13),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: const Color(0xFF00E676).withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: const Color(0xFF00E676)),
                              ),
                              child: const Text(
                                '🇵🇰 Urdu (Original Audio)',
                                style: TextStyle(color: Color(0xFF00E676), fontWeight: FontWeight.bold, fontSize: 12),
                              ),
                            ),
                          ],
                        ),
                      )
                    else if (_currentMovie.id == 71446 ||
                        _currentMovie.isSouthIndian ||
                        _currentMovie.isHindiDubbed ||
                        widget.initialHindiAudio)
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFF131720),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: const Color(0xFF202634)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Row(
                              children: [
                                Icon(Icons.multitrack_audio_rounded, color: Color(0xFFE50914), size: 18),
                                SizedBox(width: 8),
                                Text(
                                  'Audio Track Preference:',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: GestureDetector(
                                    onTap: () => setState(() => _isHindiAudio = false),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(vertical: 9),
                                      decoration: BoxDecoration(
                                        color: !_isHindiAudio ? const Color(0xFFE50914) : const Color(0xFF1B202B),
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(
                                          color: !_isHindiAudio ? const Color(0xFFE50914) : const Color(0xFF2B3244),
                                        ),
                                      ),
                                      child: Center(
                                        child: Text(
                                          _currentMovie.isSouthIndian
                                              ? switch (_currentMovie.originalLanguage) {
                                                  'ta' => 'Original (Tamil)',
                                                  'te' => 'Original (Telugu)',
                                                  'kn' => 'Original (Kannada)',
                                                  'ml' => 'Original (Malayalam)',
                                                  _ => 'Original Audio',
                                                }
                                              : '🇬🇧 English Audio',
                                          style: TextStyle(
                                            color: !_isHindiAudio ? Colors.white : const Color(0xFF9EA3AE),
                                            fontSize: 12,
                                            fontWeight: !_isHindiAudio ? FontWeight.bold : FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: GestureDetector(
                                    onTap: () => setState(() => _isHindiAudio = true),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(vertical: 9),
                                      decoration: BoxDecoration(
                                        color: _isHindiAudio ? const Color(0xFFE50914) : const Color(0xFF1B202B),
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(
                                          color: _isHindiAudio ? const Color(0xFFE50914) : const Color(0xFF2B3244),
                                        ),
                                      ),
                                      child: Center(
                                        child: Text(
                                          '🇮🇳 Hindi Dubbed',
                                          style: TextStyle(
                                            color: _isHindiAudio ? Colors.white : const Color(0xFF9EA3AE),
                                            fontSize: 12,
                                            fontWeight: _isHindiAudio ? FontWeight.bold : FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      )
                    else if (_currentMovie.originalLanguage == 'hi')
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        decoration: BoxDecoration(
                          color: const Color(0xFF131720),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: const Color(0xFF202634)),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.language_rounded, color: Color(0xFFE50914), size: 18),
                            const SizedBox(width: 8),
                            const Text(
                              'Language: ',
                              style: TextStyle(color: Color(0xFF9EA3AE), fontSize: 13),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: const Color(0xFFE50914).withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: const Color(0xFFE50914)),
                              ),
                              child: const Text(
                                '🇮🇳 Hindi (Original Audio)',
                                style: TextStyle(color: Color(0xFFE50914), fontWeight: FontWeight.bold, fontSize: 12),
                              ),
                            ),
                          ],
                        ),
                      )
                    else if (_currentMovie.isHindi)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        decoration: BoxDecoration(
                          color: const Color(0xFF131720),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: const Color(0xFF202634)),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.language_rounded, color: Color(0xFFE50914), size: 18),
                            const SizedBox(width: 8),
                            const Text(
                              'Language: ',
                              style: TextStyle(color: Color(0xFF9EA3AE), fontSize: 13),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: const Color(0xFFE50914).withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: const Color(0xFFE50914)),
                              ),
                              child: const Text(
                                '🇮🇳 Hindi (Original Audio)',
                                style: TextStyle(color: Color(0xFFE50914), fontWeight: FontWeight.bold, fontSize: 12),
                              ),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 18),

                    // Primary CTA Buttons: [WATCH NOW] & [DOWNLOAD]
                    Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: ElevatedButton.icon(
                            icon: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 24),
                            label: Text(
                              _resumeEntry != null
                                  ? (isTv
                                      ? 'RESUME ${_resumeEntry!.episodeLabel} • ${_formatPosition(_resumeEntry!.positionSeconds)}'
                                      : 'RESUME • ${_formatPosition(_resumeEntry!.positionSeconds)}')
                                  : (isTv ? 'WATCH S1 E1' : 'WATCH NOW'),
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 1.0,
                                fontSize: 14,
                              ),
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFFE50914),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 15),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                              elevation: 4,
                            ),
                            onPressed: () {
                              final entry = _resumeEntry;
                              if (entry != null) {
                                _launchPlayer(
                                  season: entry.season ?? 1,
                                  episode: entry.episode ?? 1,
                                  episodeTitle: entry.episodeTitle,
                                );
                              } else {
                                _launchPlayer(season: 1, episode: 1);
                              }
                            },
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          flex: 2,
                          child: ValueListenableBuilder<List<DownloadItem>>(
                            valueListenable: DownloadService().downloadsNotifier,
                            builder: (context, downloads, _) {
                              // Whole-title items only: a saved episode must
                              // not flip the main Download button to 'Saved'.
                              final isDownloaded = downloads.any((d) =>
                                  d.movie.id == _currentMovie.id &&
                                  d.isCompleted &&
                                  !d.isEpisode);
                              return OutlinedButton.icon(
                                icon: Icon(
                                  isDownloaded ? Icons.check_circle_rounded : Icons.file_download_outlined,
                                  color: isDownloaded ? const Color(0xFF00E676) : Colors.white,
                                  size: 20,
                                ),
                                label: Text(
                                  isDownloaded ? 'Saved' : 'Download',
                                  style: TextStyle(
                                    color: isDownloaded ? const Color(0xFF00E676) : Colors.white,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13,
                                  ),
                                ),
                                style: OutlinedButton.styleFrom(
                                  side: BorderSide(
                                    color: isDownloaded ? const Color(0xFF00C853) : const Color(0xFF2B3244),
                                    width: 1.2,
                                  ),
                                  backgroundColor: const Color(0xFF131720),
                                  padding: const EdgeInsets.symmetric(vertical: 15),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                ),
                                onPressed: () async {
                                  if (_isGameOfThrones && !isDownloaded) {
                                    // Same sheet as episode downloads:
                                    // Hindi row on top, then servers.
                                    await _downloadEpisode(Episode(
                                      id: 0,
                                      name: 'Winter Is Coming',
                                      overview: '',
                                      episodeNumber: 1,
                                      seasonNumber: 1,
                                    ));
                                    return;
                                  }
                                  if (isDownloaded) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        behavior: SnackBarBehavior.floating,
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(10),
                                          side: BorderSide(color: const Color(0xFF00E676).withValues(alpha: 0.4), width: 1.0),
                                        ),
                                        margin: const EdgeInsets.symmetric(horizontal: 40, vertical: 20),
                                        backgroundColor: const Color(0xF0131720),
                                        content: const Row(
                                          mainAxisAlignment: MainAxisAlignment.center,
                                          children: [
                                            Icon(Icons.check_circle_outline_rounded, color: Color(0xFF00E676), size: 18),
                                            SizedBox(width: 8),
                                            Text('Saved offline in "My Downloads" tab.', style: TextStyle(color: Colors.white, fontSize: 13)),
                                          ],
                                        ),
                                        duration: const Duration(seconds: 2),
                                      ),
                                    );
                                  } else {
                                    final messenger = ScaffoldMessenger.of(context);
                                    // Capture the Navigator now: by the time
                                    // the SnackBar action is tapped, this
                                    // screen's context may be deactivated
                                    // (user navigated away), and
                                    // Navigator.of(context) would throw.
                                    final navigator = Navigator.of(context);
                                    messenger.showSnackBar(
                                      SnackBar(
                                        behavior: SnackBarBehavior.floating,
                                        backgroundColor: const Color(0xF0131720),
                                        margin: const EdgeInsets.symmetric(horizontal: 40, vertical: 20),
                                        content: Row(
                                          mainAxisAlignment: MainAxisAlignment.center,
                                          children: [
                                            const SizedBox(
                                              width: 16,
                                              height: 16,
                                              child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFFE50914)),
                                            ),
                                            const SizedBox(width: 10),
                                            Flexible(
                                              child: Text(
                                                'Resolving download for "${_currentMovie.title}"...',
                                                style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        ),
                                        duration: const Duration(seconds: 2),
                                      ),
                                    );
                                    final result = await DownloadService().startDownload(_currentMovie);
                                    if (!mounted) return;
                                    messenger.hideCurrentSnackBar();
                                    messenger.showSnackBar(
                                      SnackBar(
                                        behavior: SnackBarBehavior.floating,
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(10),
                                          side: BorderSide(
                                            color: (result.isOk ? const Color(0xFF00E676) : const Color(0xFFE50914)).withValues(alpha: 0.5),
                                            width: 1.0,
                                          ),
                                        ),
                                        margin: const EdgeInsets.symmetric(horizontal: 32, vertical: 20),
                                        backgroundColor: const Color(0xF0131720),
                                        content: Row(
                                          children: [
                                            Icon(
                                              result.isOk ? Icons.file_download_done_rounded : Icons.error_outline_rounded,
                                              color: result.isOk ? const Color(0xFF00E676) : const Color(0xFFE50914),
                                              size: 18,
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                result.message,
                                                style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w600),
                                              ),
                                            ),
                                          ],
                                        ),
                                        duration: const Duration(seconds: 4),
                                        action: result.outcome == DownloadOutcome.noSourceAvailable
                                            ? SnackBarAction(
                                                label: 'Providers',
                                                textColor: const Color(0xFF00E676),
                                                onPressed: () {
                                                  navigator.push(
                                                    MaterialPageRoute(
                                                      builder: (_) => ProviderSearchScreen(
                                                        initialQuery: _currentMovie.title,
                                                        movie: _currentMovie,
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
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                    if (_resumeEntry != null) ...[
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: TextButton.icon(
                          icon: const Icon(Icons.replay_rounded,
                              color: Color(0xFF9EA3AE), size: 18),
                          label: Text(
                            isTv
                                ? 'Start Over from S1 E1'
                                : 'Start Over from Beginning',
                            style: const TextStyle(
                              color: Color(0xFF9EA3AE),
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                          ),
                          onPressed: _startOver,
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),

                    // Providers entry point — dual-audio listings (MLSBD / HDHub4u).
                    // Opens ProviderSearchScreen pre-filled with this title.
                    // Existing Play / Download buttons and _launchPlayer untouched.
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        icon: const Icon(
                          Icons.storage_rounded,
                          color: Color(0xFF00E676),
                          size: 20,
                        ),
                        label: Text(
                          // Game of Thrones (1399): Hindi streaming via
                          // NetMirror is only a 10-minute video preview
                          // (verified 2026-12-18), so Hindi full episodes
                          // come from Providers dual-audio season packs.
                          _currentMovie.id == 1399
                              ? '🇮🇳 Hindi — All Seasons Full Episodes'
                              : 'Providers — Dual Audio Downloads',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          side: const BorderSide(
                            color: Color(0xFF00C853),
                            width: 1.2,
                          ),
                          backgroundColor: const Color(0xFF131720),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: _isGameOfThrones
                            ? _openHindiProviders
                            : () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => ProviderSearchScreen(
                                      initialQuery: _currentMovie.title,
                                      movie: _currentMovie,
                                    ),
                                  ),
                                ),
                      ),
                    ),
                    const SizedBox(height: 22),

                    // Overview Synopsis with Read More / Read Less
                    const Text(
                      'STORYLINE',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 1.0,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _currentMovie.overview ?? 'No synopsis available for this title.',
                      style: const TextStyle(
                        color: Color(0xFFC5CAD4),
                        fontSize: 13.5,
                        height: 1.5,
                      ),
                      maxLines: _isOverviewExpanded ? 20 : 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if ((_currentMovie.overview ?? '').length > 140)
                      GestureDetector(
                        onTap: () => setState(() => _isOverviewExpanded = !_isOverviewExpanded),
                        child: Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            _isOverviewExpanded ? 'Show Less' : 'Read More',
                            style: const TextStyle(
                              color: Color(0xFFE50914),
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                    const SizedBox(height: 24),

                    // 3. TV SERIES SEASONS SECTION
                    if (isTv) ...[
                      Row(
                        children: [
                          const Text(
                            'SEASONS & EPISODES',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 1.0,
                            ),
                          ),
                          const Spacer(),
                          TextButton.icon(
                            onPressed: _downloadSeason,
                            icon: const Icon(
                              Icons.download_for_offline_outlined,
                              color: Color(0xFF00E676),
                              size: 16,
                            ),
                            label: const Text(
                              'Download season',
                              style: TextStyle(
                                color: Color(0xFF00E676),
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 4),
                              minimumSize: Size.zero,
                              tapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),

                      // Horizontal Season Pills
                      if (_seasons.isNotEmpty)
                        SizedBox(
                          height: 40,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            physics: const BouncingScrollPhysics(),
                            itemCount: _seasons.length,
                            separatorBuilder: (_, _) => const SizedBox(width: 8),
                            itemBuilder: (context, idx) {
                              final s = _seasons[idx];
                              final isSelected = s.seasonNumber == _selectedSeasonNumber;
                              return GestureDetector(
                                onTap: () {
                                  setState(() => _selectedSeasonNumber = s.seasonNumber);
                                  _loadEpisodes(s.seasonNumber);
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                                  decoration: BoxDecoration(
                                    color: isSelected ? const Color(0xFFE50914) : const Color(0xFF131720),
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(
                                      color: isSelected ? const Color(0xFFE50914) : const Color(0xFF202634),
                                    ),
                                  ),
                                  child: Center(
                                    child: Text(
                                      'Season ${s.seasonNumber}',
                                      style: TextStyle(
                                        color: isSelected ? Colors.white : const Color(0xFF9EA3AE),
                                        fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                                        fontSize: 12.5,
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      const SizedBox(height: 16),
                    ],
                  ],
                ),
              ),
            ),

            // 4. Native Butter-Smooth Episodes SliverList
            if (isTv) ...[
              if (_isLoadingEpisodes)
                const SliverToBoxAdapter(
                  child: Center(
                    child: Padding(
                      padding: EdgeInsets.all(28.0),
                      child: CircularProgressIndicator(color: Color(0xFFE50914), strokeWidth: 3),
                    ),
                  ),
                )
              else if (_episodes.isEmpty)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.all(16.0),
                    child: Center(
                      child: Text(
                        'Episodes will be loaded shortly...',
                        style: TextStyle(color: Color(0xFF7E8695)),
                      ),
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
                  sliver: SliverList.separated(
                    itemCount: _episodes.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, idx) {
                      final ep = _episodes[idx];
                      return InkWell(
                        onTap: () => _playEpisode(ep),
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: const Color(0xFF131720),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: const Color(0xFF202634)),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              // Episode Thumbnail
                              ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: Stack(
                                  alignment: Alignment.center,
                                  children: [
                                    SizedBox(
                                      width: 104,
                                      height: 64,
                                      child: ep.stillUrl != null
                                          ? CachedNetworkImage(
                                              imageUrl: ep.stillUrl!,
                                              fit: BoxFit.cover,
                                              placeholder: (_, _) => Container(color: const Color(0xFF1B202B)),
                                              errorWidget: (_, _, _) => Container(
                                                color: const Color(0xFF1B202B),
                                                child: const Icon(Icons.movie_rounded, color: Colors.white24),
                                              ),
                                            )
                                          : Container(
                                              color: const Color(0xFF1B202B),
                                              child: const Icon(Icons.movie_rounded, color: Colors.white24),
                                            ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.all(6),
                                      decoration: BoxDecoration(
                                        color: Colors.black.withValues(alpha: 0.65),
                                        shape: BoxShape.circle,
                                        border: Border.all(color: Colors.white24, width: 0.8),
                                      ),
                                      child: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 18),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 12),

                              // Episode Meta
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '${ep.episodeNumber}. ${ep.name}',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.bold,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      ep.overview.isNotEmpty ? ep.overview : 'No description available.',
                                      style: const TextStyle(
                                        color: Color(0xFF9EA3AE),
                                        fontSize: 11,
                                        height: 1.3,
                                      ),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              ValueListenableBuilder<List<DownloadItem>>(
                                valueListenable: DownloadService()
                                    .downloadsNotifier,
                                builder: (context, downloads, _) {
                                  final epDownload = downloads
                                      .where((d) =>
                                          d.movie.id == _currentMovie.id &&
                                          d.seasonNumber ==
                                              ep.seasonNumber &&
                                          d.episodeNumber ==
                                              ep.episodeNumber)
                                      .firstOrNull;
                                  if (epDownload != null &&
                                      epDownload.isCompleted) {
                                    return const Icon(
                                      Icons.check_circle_rounded,
                                      color: Color(0xFF00E676),
                                      size: 24,
                                    );
                                  }
                                  if (epDownload != null &&
                                      epDownload.isActive) {
                                    return const SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Color(0xFFE50914),
                                      ),
                                    );
                                  }
                                  return IconButton(
                                    icon: const Icon(
                                      Icons.file_download_outlined,
                                      color: Colors.white70,
                                      size: 22,
                                    ),
                                    tooltip: 'Download episode',
                                    onPressed: () => _downloadEpisode(ep),
                                  );
                                },
                              ),
                              IconButton(
                                icon: const Icon(Icons.play_circle_fill, color: Color(0xFFE50914), size: 30),
                                onPressed: () => _playEpisode(ep),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
            if (!isTv)
              const SliverToBoxAdapter(child: SizedBox(height: 40)),
          ],
        ),
      ),
    );
  }
}
