import '../services/ads_service.dart';
import '../widgets/ads/publisher_ad_slot.dart';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/movie.dart';
import '../services/api_service.dart';
import '../services/server_config.dart';
import '../services/server_config_service.dart';
import '../services/server_failure_memory.dart';
import '../services/server_score_service.dart';
import '../services/download_service.dart';
import '../services/resume_server_logic.dart';
import 'player_screen.dart';
import 'provider_search_screen.dart';
import '../services/firebase_service.dart';
import '../services/watch_history_service.dart';
import '../widgets/player/download_server_sheet.dart';
import '../services/settings_service.dart';
import 'profile_screen.dart';

class MovieDetailScreen extends StatefulWidget {
  final Movie movie;
  final bool initialHindiAudio;

  /// Finding 100: the exact Continue Watching / Watch History
  /// entry the user tapped. Resume must offer THAT episode, not
  /// the most recent entry for the title (tapping the S1E3 card
  /// resumed S1E5 whenever S1E5 was watched later).
  final WatchEntry? resumeEntry;

  const MovieDetailScreen({
    super.key,
    required this.movie,
    this.initialHindiAudio = false,
    this.resumeEntry,
  });

  @override
  State<MovieDetailScreen> createState() => _MovieDetailScreenState();
}

enum _HindiAvailability { checking, available, unavailable }

class _MovieDetailScreenState extends State<MovieDetailScreen> {
  late Movie _currentMovie;
  List<Season> _seasons = [];
  int _selectedSeasonNumber = 1;
  List<Episode> _episodes = [];
  bool _isLoadingEpisodes = false;
  bool _episodesLoadFailed = false; // Finding 189
  late bool _isHindiAudio;

  /// True once the user taps the Hindi/English toggle. Details that
  /// finish loading afterwards must not reset their choice to the
  /// default (finding 50).
  bool _hindiToggleTouched = false;

  /// Finding 101: true once the resume entry's saved audio
  /// language has been applied, so a late details merge cannot
  /// reset it to the title default.
  bool _hindiFromHistory = false;

  /// Backend Phase 2: Hindi Dubbed section is shown only when a
  /// known Hindi signal exists or the Hindi-only Play4u check
  /// confirms this exact title/episode. Checking never flashes
  /// Hindi buttons that may disappear a moment later.
  _HindiAvailability _hindiAvailability = _HindiAvailability.checking;
  bool _play4uHindiConfirmed = false;
  bool _hindiUnavailablePopupShown = false;
  int _hindiAvailabilitySeq = 0;

  /// True when language came from the user (saved preference,
  /// search Hindi intent, history, toggle, or a server button).
  /// Without an explicit choice, Play/Resume defaults to Hindi
  /// Server 1 when Hindi is available, otherwise English Server 1.
  bool _languageChoiceExplicit = false;
  static const String _languagePreferenceKey =
      'streammax_preferred_hindi_audio';

  /// TV details fetch failed (or returned no seasons): show an error
  /// with Retry instead of silently leaving only S1E1 (finding 47).
  bool _tvDetailsFailed = false;
  bool _fetchingDetails = false;
  Future<void>? _detailsFuture;
  bool _isOverviewExpanded = false;
  WatchEntry? _resumeEntry;
  bool _launchingPlayer = false;
  // Finding 285: one download sheet at a time (double-tap guard).
  bool _openingDownloadSheet = false;
  // Finding 283: user tapped a season pill on this screen, so the
  // server/Hindi target follows that season, not the resume entry.
  bool _seasonManuallySelected = false;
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
    _languageChoiceExplicit = widget.initialHindiAudio;
    if (_hasKnownHindiSignal) {
      _hindiAvailability = _HindiAvailability.available;
      if (!_languageChoiceExplicit) _isHindiAudio = true;
    }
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
    _loadLanguagePreference();
    // Finding 236: app khultay hi details kholo to failure
    // memory/score load honay se pehle band server Server 1
    // aa sakta tha. Load mukammal hotay hi list rebuild karo
    // taake band server peeche chala jaye.
    Future.wait([
      ServerFailureMemory.ensureLoaded(),
      ServerScoreService.ensureLoaded(),
      ServerConfigService.ensureLoaded(),
    ]).then((_) {
      if (mounted) setState(() {});
    }).catchError((_) {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refreshHindiAvailability();
    });
    _detailsFuture = _fetchDetails();
    _detailsFuture!.then((_) {
      if (mounted) _loadResumeEntry();
    });
  }

  @override
  void dispose() {
    WatchHistoryService().revision.removeListener(_historyListener);
    super.dispose();
  }

  /// Unfinished watch entry shown as the Resume button. When the
  /// user tapped a specific history card (finding 100) that exact
  /// episode is preferred, refreshed from history so the position
  /// is current; if it was removed/finished since, no other
  /// episode is substituted. Without a tapped card, the latest
  /// entry for the title is used. Local history only.
  Future<void> _loadResumeEntry() async {
    final pinned = widget.resumeEntry;
    WatchEntry? entry;
    if (pinned != null &&
        pinned.movieId == _currentMovie.id &&
        pinned.mediaType == _currentMovie.mediaType) {
      entry = await WatchHistoryService().getEntry(pinned.movieId,
          mediaType: pinned.mediaType,
          season: pinned.season,
          episode: pinned.episode);
      // Legacy TV entry without season/episode has no exact key
      // to look up; the tapped entry itself is the resume point.
      entry ??= (pinned.season == null && pinned.episode == null)
          ? pinned
          : null;
    } else {
      entry = await WatchHistoryService().getLatestForTitle(_currentMovie.id,
          mediaType: _currentMovie.mediaType);
    }
    if (!mounted) return;
    final usable = entry != null &&
        entry.mediaType == _currentMovie.mediaType &&
        !entry.isFinished &&
        entry.positionSeconds >= 10;
    setState(() {
      _resumeEntry = usable ? entry : null;
      // Finding 101: the language the user actually picked last
      // time wins over the title default (unless they already
      // tapped the toggle on this screen). Legacy entries without
      // the field keep the default.
      if (usable && !_hindiToggleTouched && entry?.isHindiAudio != null) {
        _isHindiAudio = entry!.isHindiAudio!;
        _hindiFromHistory = true;
        _languageChoiceExplicit = true;
      }
    });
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
    // Start Over erases this title's history: same PIN gate as
    // Profile history delete (finding 171), no bypass here.
    if (SettingsService().isParentalEnabled) {
      final ok = await ProfileTab.showVerifyPinDialog(context);
      if (!ok || !mounted) return;
    }
    // Finding 102: clear EVERY entry for this title, not just the
    // latest + S1E1. Any surviving older episode entry became the
    // Resume point again as soon as S1E1 was closed early (<5s, no
    // save) or finished.
    await WatchHistoryService().removeAllForTitle(_currentMovie.id,
        mediaType: _currentMovie.mediaType);
    if (!mounted) return;
    setState(() => _resumeEntry = null);
    _launchPlayer(season: 1, episode: 1);
  }

  Future<void> _fetchDetails() async {
    if (_fetchingDetails) return;
    _fetchingDetails = true;
    try {
      final inheritHindiDub = widget.movie.isHindiDubbed;
      // Trust the tapped item's mediaType. TMDB movie/TV IDs are separate
      // namespaces: cross-fetching the other type on failure can open a
      // completely different title with the same numeric ID. On failure
      // keep the tapped data instead of substituting another title.
      if (_currentMovie.mediaType == 'tv') {
        final tvData = await ApiService.getTVDetails(widget.movie.id);
        final seasons = tvData['seasons'] as List<Season>? ?? [];
        if (!mounted) return;
        if (seasons.isNotEmpty && tvData['error'] != true) {
          final mergedTv = (tvData['movie'] as Movie).copyWith(
            mediaType: 'tv',
            isHindiDubbed: inheritHindiDub,
          );
          // Finding 100: open on the tapped card's season so its
          // episode list is the one on screen.
          final pinnedSeason = widget.resumeEntry?.season;
          final startSeason =
              seasons.any((s) => s.seasonNumber == pinnedSeason)
                  ? pinnedSeason!
                  : seasons.first.seasonNumber;
          setState(() {
            _currentMovie = mergedTv;
            if (!_hindiToggleTouched &&
                  !_hindiFromHistory &&
                  !_languageChoiceExplicit) {
              _isHindiAudio =
                  widget.initialHindiAudio || mergedTv.prefersHindiDubByDefault;
            }
            _seasons = seasons;
            _selectedSeasonNumber = startSeason;
            _tvDetailsFailed = false;
          });
          _loadEpisodes(_selectedSeasonNumber);
        } else {
          // Failed/empty TV details: keep the tapped title, but say so
          // and offer Retry instead of silently staying on S1E1.
          setState(() => _tvDetailsFailed = true);
        }
        return;
      }

      final full = await ApiService.getMovieDetails(widget.movie.id);
      if (full != null && mounted) {
        // Finding 96: the TMDB id + mediaType are the primary
        // trust, not a title substring. The old substring guard
        // rejected correct details when the localized/original
        // title differed (losing genres, runtime and imdbId, so
        // HD Hindi could miss), and a short title like "It"
        // matched any title containing those letters.
        final idMatch = full.id == widget.movie.id &&
            full.mediaType == widget.movie.mediaType;
        Movie? merged;
        if (idMatch) {
          merged = full.copyWith(
            isHindiDubbed: full.isHindiDubbed || inheritHindiDub,
          );
        } else if (titlesMatchExactAlias(
              titleA: widget.movie.title,
              originalTitleA: widget.movie.originalTitle,
              titleB: full.title,
              originalTitleB: full.originalTitle,
            ) &&
            (widget.movie.year.isEmpty ||
                full.year.isEmpty ||
                widget.movie.year == full.year)) {
          // Different id but the exact same title/original-title
          // alias and year: merge only the safe detail fields.
          // Title, poster and servers stay the tapped title's, so
          // a same-name remake can never swap the movie itself.
          merged = _currentMovie.copyWith(
            imdbId: full.imdbId ?? _currentMovie.imdbId,
            runtime: full.runtime ?? _currentMovie.runtime,
            genres:
                full.genres.isNotEmpty ? full.genres : _currentMovie.genres,
            originalTitle: full.originalTitle ?? _currentMovie.originalTitle,
            originalLanguage: full.originalLanguage,
            releaseDate: _currentMovie.releaseDate ?? full.releaseDate,
            isHindiDubbed: _currentMovie.isHindiDubbed || inheritHindiDub,
          );
        }
        if (merged != null) {
          final mergedMovie = merged;
          setState(() {
            _currentMovie = mergedMovie;
            if (!_hindiToggleTouched &&
                  !_hindiFromHistory &&
                  !_languageChoiceExplicit) {
              _isHindiAudio = widget.initialHindiAudio ||
                  mergedMovie.prefersHindiDubByDefault;
            }
          });
        }
      }
      // Null/mismatch: keep tapped movie data; never substitute same-ID TV.
    } finally {
      _fetchingDetails = false;
      if (mounted) {
        _refreshHindiAvailability(detailsSettled: true);
      }
    }
  }

  int _episodesLoadSeq = 0;

  Future<void> _loadEpisodes(int seasonNumber) async {
    final seq = ++_episodesLoadSeq;
    if (!mounted) return;
    setState(() => _isLoadingEpisodes = true);
    final eps = await ApiService.getSeasonEpisodes(_currentMovie.id, seasonNumber);
    // Ignore a slow older season landing after a newer selection.
    if (!mounted || seq != _episodesLoadSeq) return;
    if (seasonNumber != _selectedSeasonNumber) return;
    setState(() {
      _episodes = eps;
      _isLoadingEpisodes = false;
      _episodesLoadFailed = eps.isEmpty;
    });
  }

  ({int season, int episode}) get _serverTarget {
    final entry = _resumeEntry;
    if (_currentMovie.mediaType == 'tv' && entry != null) {
      // Finding 283: once the user picks a season themselves, the
      // target is that season (its resume episode when the resume
      // entry belongs to it, else E1) — never the old resume
      // episode from another season.
      if (_seasonManuallySelected) {
        return (
          season: _selectedSeasonNumber,
          episode: (entry.season ?? 1) == _selectedSeasonNumber
              ? (entry.episode ?? 1)
              : 1,
        );
      }
      return (season: entry.season ?? 1, episode: entry.episode ?? 1);
    }
    return (
      season: _currentMovie.mediaType == 'tv' ? _selectedSeasonNumber : 1,
      episode: 1,
    );
  }

  /// Finding 284: Hindi mode that can actually be used on THIS
  /// title. A saved Hindi preference stays saved for other titles,
  /// but once this title confirms Hindi unavailable, downloads
  /// (like Watch) must go English instead of the Hindi pool.
  bool get _effectiveHindiAudio =>
      _isHindiAudio &&
      _hindiAvailability != _HindiAvailability.unavailable;

  bool get _hasKnownHindiSignal =>
      widget.initialHindiAudio ||
      _currentMovie.prefersHindiDubByDefault ||
      _currentMovie.isHindiDubbed;

  Future<void> _loadLanguagePreference() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final preferred = prefs.getBool(_languagePreferenceKey);
      if (!mounted || preferred == null) return;
      if (_hindiToggleTouched || _hindiFromHistory || widget.initialHindiAudio) {
        return;
      }
      setState(() {
        _languageChoiceExplicit = true;
        _isHindiAudio =
            preferred && _hindiAvailability != _HindiAvailability.unavailable;
      });
    } catch (_) {
      // Preference is optional; title defaults still apply.
    }
  }

  void _setLanguagePreference(bool hindi) {
    setState(() {
      _hindiToggleTouched = true;
      _languageChoiceExplicit = true;
      _isHindiAudio = hindi;
    });
    SharedPreferences.getInstance()
        .then((prefs) => prefs.setBool(_languagePreferenceKey, hindi))
        .catchError((_) => false);
  }

  Future<void> _refreshHindiAvailability({bool detailsSettled = false}) async {
    final seq = ++_hindiAvailabilitySeq;
    final knownHindi = _hasKnownHindiSignal;
    if (knownHindi && mounted) {
      setState(() {
        _hindiAvailability = _HindiAvailability.available;
        if (!_languageChoiceExplicit) _isHindiAudio = true;
      });
    }

    final imdb = _currentMovie.imdbId;
    if (imdb == null || imdb.isEmpty) {
      if (!knownHindi && detailsSettled && mounted) {
        setState(() {
          _hindiAvailability = _HindiAvailability.unavailable;
          _play4uHindiConfirmed = false;
          if (!_languageChoiceExplicit) _isHindiAudio = false;
        });
        // User already chose English explicitly: no popup.
        if (_languageChoiceExplicit && !_isHindiAudio) return;
        _showHindiUnavailablePopupOnce();
      }
      return;
    }

    if (!knownHindi && mounted) {
      setState(() => _hindiAvailability = _HindiAvailability.checking);
    }
    await ServerConfigService.ensureLoaded()
        .timeout(const Duration(seconds: 2), onTimeout: () {})
        .catchError((_) {});
    if (!mounted || seq != _hindiAvailabilitySeq) return;

    final target = _serverTarget;
    final confirmed = ServerConfigService.isVisible('play4u') &&
        await ApiService.checkHdHindiAvailable(
          imdbId: imdb,
          tmdbId: _currentMovie.id,
          isTv: _currentMovie.mediaType == 'tv',
          season: target.season,
          episode: target.episode,
        );
    if (!mounted || seq != _hindiAvailabilitySeq) return;

    setState(() {
      _play4uHindiConfirmed = confirmed;
      if (confirmed || knownHindi) {
        _hindiAvailability = _HindiAvailability.available;
        if (!_languageChoiceExplicit) _isHindiAudio = true;
      } else {
        _hindiAvailability = _HindiAvailability.unavailable;
        // Never flip an explicit user language choice.
        if (!_languageChoiceExplicit) _isHindiAudio = false;
      }
    });
    if (!confirmed &&
        !knownHindi &&
        !(_languageChoiceExplicit && !_isHindiAudio)) {
      _showHindiUnavailablePopupOnce();
    }
  }

  void _showHindiUnavailablePopupOnce() {
    if (_hindiUnavailablePopupShown || _isUpcomingBlocked) return;
    _hindiUnavailablePopupShown = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: const Color(0xFF131720),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          content: const Text(
            'Sorry, Hindi dubbed not available',
            style: TextStyle(color: Colors.white, fontSize: 15),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text(
                'OK',
                style: TextStyle(color: Color(0xFFE50914)),
              ),
            ),
          ],
        ),
      );
    });
  }

  List<StreamServer> _detailServers({required bool hindi}) {
    final target = _serverTarget;
    final servers = ApiService.generateServers(
      _currentMovie.id,
      isTv: _currentMovie.mediaType == 'tv',
      season: target.season,
      episode: target.episode,
      isHindiAudio: hindi,
      originalLanguage: _currentMovie.originalLanguage,
      imdbId: _currentMovie.imdbId,
      hdHindiAvailable: _play4uHindiConfirmed,
    );
    // Abdul fixed lineup: Hindi aur English dono 3 visible
    // (teeno same server), baki backup sirf player
    // auto-fallback mein. Play4u availability-confirm par hi
    // dono language mein aata hai.
    return servers
        .take(ServerConfig.visibleCount(hindi: hindi))
        .toList();
  }

  /// Index of the tapped/default server inside the ranked pool.
  /// The pool order itself is never changed: moving the tapped
  /// server to the front renumbered it Server 1 in the player
  /// sheet/header, so details Server 3 opened as "Server 1"
  /// (Abdul phone test 2026-12-29). Fallback then walks the
  /// ranked order from the tapped server (3 -> 4 -> 5 -> backup).
  int _preferredServerIndex(
    List<StreamServer> servers,
    String? preferredConfigId,
  ) {
    if (preferredConfigId == null) return 0;
    final index = servers.indexWhere((s) => s.configId == preferredConfigId);
    return index >= 0 ? index : 0;
  }

  /// Abdul 2027-01-01: details page par Server 1/2/3 buttons
  /// nahi, sirf ek saaf Hindi | English box. Language select
  /// karo, WATCH NOW dabao, usi language ke server chalte hain
  /// (player ke andar server change phir bhi hai). Hindi
  /// unavailable ho to Hindi segment band + wahi purana
  /// "Sorry, Hindi dubbed not available" popup, English chalta hai.
  Widget _buildLanguageBox() {
    final hindiState = _hindiAvailability;
    final hindiEnabled = hindiState == _HindiAvailability.available;
    final hindiChecking = hindiState == _HindiAvailability.checking;
    final englishLabel = _currentMovie.isSouthIndian
        ? switch (_currentMovie.originalLanguage) {
            'ta' => 'Original (Tamil)',
            'te' => 'Original (Telugu)',
            'kn' => 'Original (Kannada)',
            'ml' => 'Original (Malayalam)',
            _ => 'Original Audio',
          }
        : 'English';
    Widget segment({
      required String label,
      required bool selected,
      required bool enabled,
      required VoidCallback onTap,
    }) {
      return Expanded(
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 11),
            decoration: BoxDecoration(
              color: selected
                  ? const Color(0xFFE50914)
                  : const Color(0xFF1B202B),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: selected
                    ? const Color(0xFFE50914)
                    : const Color(0xFF2B3244),
              ),
            ),
            child: Center(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: selected
                      ? Colors.white
                      : enabled
                          ? const Color(0xFF9EA3AE)
                          : const Color(0xFF5B6270),
                  fontSize: 12.5,
                  fontWeight:
                      selected ? FontWeight.bold : FontWeight.w500,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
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
              Icon(Icons.multitrack_audio_rounded,
                  color: Color(0xFFE50914), size: 18),
              SizedBox(width: 8),
              Text(
                'Audio Language',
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
              segment(
                label: englishLabel,
                selected: !_isHindiAudio,
                enabled: true,
                onTap: () => _setLanguagePreference(false),
              ),
              const SizedBox(width: 8),
              segment(
                label: hindiChecking ? 'Hindi checking...' : 'Hindi Dubbed',
                selected: _isHindiAudio && hindiEnabled,
                enabled: hindiEnabled,
                onTap: () {
                  if (hindiEnabled) {
                    _setLanguagePreference(true);
                  } else if (!hindiChecking) {
                    _hindiUnavailablePopupShown = false;
                    _showHindiUnavailablePopupOnce();
                  }
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _launchPlayer({
    int? season,
    int? episode,
    String? episodeTitle,
    bool? hindiAudio,
    String? preferredConfigId,
    bool useGeneratedServers = false,
  }) async {
    // Double-tap must not stack two players / two resolve passes.
    if (_launchingPlayer) return;
    // Unaired episode (finding 62): never launch dead servers for it.
    // Unknown air_date stays playable (isUnaired is false then).
    if (_currentMovie.mediaType == 'tv') {
      for (final ep in _episodes) {
        if (ep.seasonNumber == (season ?? 1) &&
            ep.episodeNumber == (episode ?? 1) &&
            ep.isUnaired) {
          _showComingSoon(ep.airDate);
          return;
        }
      }
    } else if (_isUpcomingBlocked) {
      _showComingSoon(_currentMovie.releaseDate);
      return;
    }
    _launchingPlayer = true;
    try {
      // Finding 180: early Watch must not resolve on a snapshot
      // without imdbId (HD Hindi would vanish). Wait briefly for
      // the in-flight details fetch, then use the fresh movie.
      if ((_currentMovie.imdbId == null ||
              _currentMovie.imdbId!.isEmpty) &&
          _detailsFuture != null) {
        try {
          await _detailsFuture!
              .timeout(const Duration(seconds: 3));
        } catch (_) {}
        if (!mounted) return;
      }
      await _launchPlayerInner(
        season: season,
        episode: episode,
        episodeTitle: episodeTitle,
        hindiAudio: hindiAudio,
        preferredConfigId: preferredConfigId,
        useGeneratedServers: useGeneratedServers,
      );
    } finally {
      _launchingPlayer = false;
    }
  }

  Future<void> _launchPlayerInner({
    int? season,
    int? episode,
    String? episodeTitle,
    bool? hindiAudio,
    String? preferredConfigId,
    bool useGeneratedServers = false,
  }) async {
    final isTv = _currentMovie.mediaType == 'tv';
    final sNum = season ?? 1;
    final epNum = episode ?? 1;
    var languageHindi = hindiAudio ?? _isHindiAudio;
    if (hindiAudio == null &&
        !_languageChoiceExplicit &&
        _hindiAvailability == _HindiAvailability.available) {
      languageHindi = true;
    }
    if (_hindiAvailability == _HindiAvailability.unavailable) {
      languageHindi = false;
    }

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

    // Episode list for the player must belong to the season
    // being launched (finding 114): Resume on S3 used to pass
    // the already-loaded S1 list, so the player's episode sheet
    // showed (and switched to) the wrong season.
    List<Episode> episodesToPass = List.from(_episodes);
    if (isTv &&
        (episodesToPass.isEmpty ||
            episodesToPass.any((e) => e.seasonNumber != sNum))) {
      try {
        episodesToPass =
            await ApiService.getSeasonEpisodes(_currentMovie.id, sNum);
        // Only adopt it as the on-screen list when the user is
        // actually viewing that season.
        if (mounted && _selectedSeasonNumber == sNum) {
          setState(() => _episodes = episodesToPass);
        }
      } catch (_) {
        episodesToPass = [];
      }
    }

    final List<StreamServer> playerServers;
    final int initialServerIndex;
    // Abdul 2026-12-31: Resume reopens on the server that was
    // actually playing last time (saved in watch history for
    // this exact title/episode), not today's ranked first.
    // Explicit server taps (useGeneratedServers/preferred)
    // always win over the saved server.
    String? resumeServerConfigId;
    String? seriesServerConfigId;
    var resumeAttempt = 1;
    if (!useGeneratedServers && preferredConfigId == null) {
      try {
        final entry = await WatchHistoryService().getEntry(
          _currentMovie.id,
          mediaType: _currentMovie.mediaType,
          season: isTv ? sNum : null,
          episode: isTv ? epNum : null,
        );
        if (entry != null &&
            !entry.isFinished &&
            entry.positionSeconds >= 10 &&
            entry.lastServerConfigId != null &&
            entry.lastServerConfigId!.isNotEmpty &&
            // Saved server belongs to the language it played
            // in; a language toggle since then means a fresh
            // ranked pick in the new language.
            (entry.isHindiAudio == null ||
                entry.isHindiAudio == languageHindi)) {
          resumeServerConfigId = entry.lastServerConfigId;
          resumeAttempt =
              ResumeServerLogic.attemptFromFails(entry.lastServerResumeFails);
        }
      } catch (_) {
        resumeServerConfigId = null;
      }
      if (!mounted) return;
      // Abdul 2026-12-31: episode 2, 3, 4 from details also
      // start on the server last used for this series (same
      // language), not back on Server 1 every time.
      if (isTv && preferredConfigId == null) {
        try {
          final latest = await WatchHistoryService().getLatestForTitle(
            _currentMovie.id,
            mediaType: _currentMovie.mediaType,
          );
          if (latest != null &&
              latest.lastServerConfigId != null &&
              latest.lastServerConfigId!.isNotEmpty &&
              (latest.isHindiAudio == null ||
                  latest.isHindiAudio == languageHindi)) {
            seriesServerConfigId = latest.lastServerConfigId;
          }
        } catch (_) {
          seriesServerConfigId = null;
        }
        if (!mounted) return;
      }
    }
    if (useGeneratedServers) {
      // A details-page Server button must open that exact server
      // first. The rest of the same-language generated pool stays
      // behind it for player fallback.
      final generated = ApiService.generateServers(
        _currentMovie.id,
        isTv: isTv,
        season: sNum,
        episode: epNum,
        isHindiAudio: languageHindi,
        originalLanguage: _currentMovie.originalLanguage,
        imdbId: _currentMovie.imdbId,
        hdHindiAvailable: _play4uHindiConfirmed,
      );
      playerServers = generated;
      initialServerIndex =
          _preferredServerIndex(generated, preferredConfigId);
    } else {
      // ANR fix (2026-12-30): Watch Now/Resume used to await the
      // full resolver here (config + Hindi providers up to 6s +
      // 10 embed probes) while still on the details page, so the
      // tap looked frozen and Android showed "isn't responding"
      // over the details screen. Navigate immediately with the
      // same generated ranked pool the server buttons use; the
      // player memory-filters instantly and probes in the
      // background after load settles, and its watchdog moves
      // off a black/connecting server without a reload.
      final generated = ApiService.generateServers(
        _currentMovie.id,
        isTv: isTv,
        season: sNum,
        episode: epNum,
        isHindiAudio: languageHindi,
        originalLanguage: _currentMovie.originalLanguage,
        imdbId: _currentMovie.imdbId,
        hdHindiAvailable: _play4uHindiConfirmed,
      );
      final defaultConfigId = preferredConfigId ??
          resumeServerConfigId ??
          seriesServerConfigId ??
          _detailServers(hindi: languageHindi).firstOrNull?.configId;
      playerServers = generated;
      initialServerIndex =
          _preferredServerIndex(generated, defaultConfigId);
    }

    // Saved server no longer in today's pool (removed from
    // backend): fall back to ranked first, no resume timing.
    if (resumeServerConfigId != null &&
        !playerServers.any((s) => s.configId == resumeServerConfigId)) {
      resumeServerConfigId = null;
      resumeAttempt = 1;
    }

    if (mounted) {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => PlayerScreen(
            movie: _currentMovie,
            servers: playerServers,
            episodeTitle: episodeTitle ?? (isTv ? 'Season $sNum Episode $epNum' : null),
            seasonNumber: isTv ? sNum : null,
            episodeNumber: isTv ? epNum : null,
            initialHindiAudio: languageHindi,
            initialServerIndex: initialServerIndex,
            resumeServerConfigId: resumeServerConfigId,
            resumeAttempt: resumeAttempt,
            initialServerUserSelected: preferredConfigId != null,
            allEpisodes: isTv ? episodesToPass : null,
          ),
        ),
      );
      if (mounted) _loadResumeEntry();
    }
  }

  void _playEpisode(Episode episode) {
    if (episode.isUnaired) {
      _showComingSoon(episode.airDate);
      return;
    }
    _launchPlayer(
      season: episode.seasonNumber,
      episode: episode.episodeNumber,
      episodeTitle: 'S${episode.seasonNumber} E${episode.episodeNumber}: ${episode.name}',
    );
  }

  /// '2027-01-05' -> '5 Jan 2027'; raw string when unparseable.
  String _formatAirDate(String? airDate) {
    final parsed = DateTime.tryParse(airDate ?? '');
    if (parsed == null) return airDate ?? '';
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return '${parsed.day} ${months[parsed.month - 1]} ${parsed.year}';
  }

  void _showComingSoon(String? airDate) {
    if (!mounted) return;
    final when = _formatAirDate(airDate);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xF0131720),
        margin: const EdgeInsets.symmetric(horizontal: 40, vertical: 20),
        content: Text(
          when.isEmpty ? 'Coming soon' : 'Coming soon \u2022 $when',
          style: const TextStyle(
              color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Season? get _selectedSeason {
    for (final s in _seasons) {
      if (s.seasonNumber == _selectedSeasonNumber) return s;
    }
    return null;
  }

  /// Upcoming title with nothing to resume: Watch/Download become a
  /// release state instead of launching dead servers (finding 62).
  bool get _isUpcomingBlocked =>
      _currentMovie.isUpcoming && _resumeEntry == null;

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
            color: (ok ? const Color(0xFF34C759) : const Color(0xFFE50914))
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

  bool get _isGameOfThrones =>
      _currentMovie.id == 1399 && _currentMovie.mediaType == 'tv';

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
      name: 'Hindi — HDHub4u Watch (Season $season Full)',
      quality: 'Hindi',
      url: 'https://hdplay4u.tv/series/tt0944947/s-$s',
      configId: 'hdhub4u',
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
              isHindiAudio: true,
              // Hindi server already pinned first above; do not repeat
              // HD Hindi at the end of the generated list.
              hdHindiAvailable: false,
            ),
          ],
          episodeTitle: title,
          seasonNumber: season,
          episodeNumber: episode,
          initialHindiAudio: true,
          autoDownloadOnPlay: true,
          // Finding 114: only this season's list, else the
          // player fetches the right one itself.
          allEpisodes: _episodes.isEmpty ||
                  _episodes.any((e) => e.seasonNumber != season)
              ? null
              : List.from(_episodes),
        ),
      ),
    );
  }

  /// HD Hindi (Play4u) server for one episode, when an IMDb id is known.
  StreamServer? _hdHindiEpisodeServer(int season, int episode) {
    if (!ServerConfigService.isVisible('play4u')) return null;
    final imdb = _currentMovie.imdbId;
    if (imdb == null || imdb.isEmpty) return null;
    final s = season.toString().padLeft(2, '0');
    final e = episode.toString().padLeft(2, '0');
    return StreamServer(
      id: 9003,
      name: 'HD Hindi',
      quality: 'Auto',
      url: 'https://play4u.org/series/$imdb/s-$s/ep-$e',
      configId: 'play4u',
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
              isHindiAudio: true,
              // HD Hindi already pinned first above; no duplicate.
              hdHindiAvailable: false,
            ),
          ],
          episodeTitle: title,
          seasonNumber: season,
          episodeNumber: episode,
          initialHindiAudio: true,
          autoDownloadOnPlay: true,
          allEpisodes: _episodes.isEmpty ||
                  _episodes.any((e) => e.seasonNumber != season)
              ? null
              : List.from(_episodes),
        ),
      ),
    );
  }

  Future<void> _downloadEpisode(Episode episode) async {
    // Finding 285: double-tap must not stack two download sheets.
    if (_openingDownloadSheet) return;
    _openingDownloadSheet = true;
    try {
      await _downloadEpisodeInner(episode);
    } finally {
      _openingDownloadSheet = false;
    }
  }

  Future<void> _downloadEpisodeInner(Episode episode) async {
    if (episode.isUnaired) {
      _showComingSoon(episode.airDate);
      return;
    }
    await ServerConfigService.ensureLoaded()
        .timeout(const Duration(seconds: 2), onTimeout: () {})
        .catchError((_) {});
    final hdHindiAvailable = await ApiService.checkHdHindiAvailable(
      imdbId: _currentMovie.imdbId,
      tmdbId: _currentMovie.id,
      isTv: _currentMovie.mediaType == 'tv',
      season: episode.seasonNumber,
      episode: episode.episodeNumber,
    );
    final hindiAudio = _effectiveHindiAudio; // 239 + 284: captured target
    final servers = ApiService.generateServers(
      _currentMovie.id,
      isTv: _currentMovie.mediaType == 'tv',
      season: episode.seasonNumber,
      episode: episode.episodeNumber,
      isHindiAudio: hindiAudio,
      originalLanguage: _currentMovie.originalLanguage,
      imdbId: _currentMovie.imdbId,
      hdHindiAvailable: hdHindiAvailable,
    );
    if (!mounted) return;
    await showDownloadServerSheet(
      context: context,
      servers: servers,
      visibleCap: ServerConfig.visibleCount(hindi: hindiAudio),
      currentServerIndex: -1,
      extraRowTitle:
          _isGameOfThrones ? 'Hindi — All Seasons Full Episodes' : null,
      extraRowSubtitle:
          'HDHub4u se Season 1-8 Hindi download / watch, ek hi jagah',
      onExtraRowTap: _isGameOfThrones ? _openHindiProviders : null,
      // 239: the Hindi watch-only shortcut only exists when the
      // download target IS Hindi; an English target must never
      // silently download the Hindi episode instead.
      onWatchOnlyTap: !hindiAudio
          ? null
          : _isGameOfThrones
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
                isHindiAudio: hindiAudio,
              )
            : await DownloadService().startDownloadFromServer(
                _currentMovie,
                server,
                season: episode.seasonNumber,
                episode: episode.episodeNumber,
                episodeTitle:
                    'S${episode.seasonNumber} E${episode.episodeNumber}: ${episode.name}',
                isHindiAudio: hindiAudio,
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
    // Finding 285: same double-tap sheet guard as episode download.
    if (_openingDownloadSheet) return;
    _openingDownloadSheet = true;
    try {
      await _downloadSeasonInner();
    } finally {
      _openingDownloadSheet = false;
    }
  }

  Future<void> _downloadSeasonInner() async {
    // Finding 74: one season queue at a time (service guard too).
    if (DownloadService().isSeasonQueueRunning) {
      _showEpisodeDownloadSnack(
          'Season download already queueing. Cancel it from My Downloads first.',
          false);
      return;
    }
    final season = _selectedSeasonNumber;
    // Finding 115: capture the Hindi toggle too; everything
    // below uses ONLY the captured season/language, never the
    // mutable fields the user can change during the async gaps
    // (ensureLoaded / availability check / sheet open).
    final hindiAudio = _effectiveHindiAudio; // 284
    var eps = List<Episode>.from(_episodes);
    // Never queue another season's list under this season's name.
    if (eps.isEmpty || eps.any((e) => e.seasonNumber != season)) {
      eps = await ApiService.getSeasonEpisodes(_currentMovie.id, season);
      if (mounted && _selectedSeasonNumber == season) {
        setState(() => _episodes = eps);
      }
    }
    if (eps.isEmpty) {
      _showEpisodeDownloadSnack(
          'No episodes found for Season $season.', false);
      return;
    }
    // Unaired episodes cannot be downloaded (finding 62): queue only
    // aired ones; a fully unaired season says Coming soon instead.
    final airedEps = eps.where((e) => !e.isUnaired).toList();
    if (airedEps.isEmpty) {
      _showComingSoon(
          _seasons
                  .where((s) => s.seasonNumber == season)
                  .firstOrNull
                  ?.airDate ??
              eps.first.airDate);
      return;
    }
    eps = airedEps;
    await ServerConfigService.ensureLoaded()
        .timeout(const Duration(seconds: 2), onTimeout: () {})
        .catchError((_) {});
    final firstEp = eps.first;
    final hdHindiAvailable = await ApiService.checkHdHindiAvailable(
      imdbId: _currentMovie.imdbId,
      tmdbId: _currentMovie.id,
      isTv: _currentMovie.mediaType == 'tv',
      season: season,
      episode: firstEp.episodeNumber,
    );
    final servers = ApiService.generateServers(
      _currentMovie.id,
      isTv: _currentMovie.mediaType == 'tv',
      season: season,
      episode: firstEp.episodeNumber,
      isHindiAudio: hindiAudio,
      originalLanguage: _currentMovie.originalLanguage,
      imdbId: _currentMovie.imdbId,
      hdHindiAvailable: hdHindiAvailable,
    );
    if (!mounted) return;
    await showDownloadServerSheet(
      context: context,
      servers: servers,
      visibleCap: ServerConfig.visibleCount(hindi: hindiAudio),
      currentServerIndex: -1,
      extraRowTitle:
          _isGameOfThrones ? 'Hindi — All Seasons Full Episodes' : null,
      extraRowSubtitle:
          'HDHub4u se Season 1-8 Hindi download / watch, ek hi jagah',
      onExtraRowTap: _isGameOfThrones ? _openHindiProviders : null,
      onWatchOnlyTap: !hindiAudio
          ? null
          : _isGameOfThrones
              ? () => _downloadHindiEpisode(
                    season,
                    1,
                    'S$season E1 Hindi',
                  )
              : () => _downloadHdHindiEpisode(
                    season,
                    1,
                    'S$season E1 Hindi',
                  ),
      onSelectServer: (server, index) async {
        if (!mounted) return;
        if (DownloadService().isSeasonQueueRunning) {
          _showEpisodeDownloadSnack(
              'Season download already queueing. Cancel it from My Downloads first.',
              false);
          return;
        }
        final messenger = ScaffoldMessenger.of(context);
        messenger.showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            backgroundColor: const Color(0xF0131720),
            margin: const EdgeInsets.symmetric(horizontal: 40, vertical: 20),
            content: Text(
              'Queueing Season $season (${eps.length} episodes)...',
              style: const TextStyle(
                  color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
            ),
            duration: const Duration(seconds: 2),
          ),
        );
        final result = await DownloadService().startSeasonDownload(
          _currentMovie,
          seasonNumber: season,
          episodes: eps,
          server: server,
          serverIndex: server == null ? null : index,
          isHindiAudio: hindiAudio,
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
                        imageUrl: tmdbResizedUrl(
                            _currentMovie.backdropUrl ??
                                _currentMovie.posterUrl!,
                            'w780'),
                        memCacheWidth: 780,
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
                                _currentMovie.rating > 0 ? _currentMovie.rating.toStringAsFixed(1) : 'N/A',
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
                          _currentMovie.year.isNotEmpty ? _currentMovie.year : '—',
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
                            isTv ? 'TV SERIES' : 'MOVIE',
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
                              'Coming Soon',
                              style: TextStyle(color: Colors.orange, fontSize: 10.5, fontWeight: FontWeight.bold),
                            ),
                          ),
                        // A12: no 'Stream Ready' badge — availability
                        // is only proven when a server actually plays.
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
                            const Icon(Icons.language_rounded, color: Color(0xFF34C759), size: 18),
                            const SizedBox(width: 8),
                            const Text(
                              'Language: ',
                              style: TextStyle(color: Color(0xFF9EA3AE), fontSize: 13),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: const Color(0xFF34C759).withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: const Color(0xFF34C759)),
                              ),
                              child: const Text(
                                'Urdu (Original Audio)',
                                style: TextStyle(color: Color(0xFF34C759), fontWeight: FontWeight.bold, fontSize: 12),
                              ),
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
                                'Hindi (Original Audio)',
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
                                'Hindi (Original Audio)',
                                style: TextStyle(color: Color(0xFFE50914), fontWeight: FontWeight.bold, fontSize: 12),
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      _buildLanguageBox(),
                    const SizedBox(height: 18),

                    const PublisherAdSlot(placement: 'details'),
                    const SizedBox(height: 12),
                    // Primary CTA Buttons: [WATCH NOW] & [DOWNLOAD]
                    Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: ElevatedButton.icon(
                            icon: Icon(
                                _isUpcomingBlocked
                                    ? Icons.schedule_rounded
                                    : Icons.play_arrow_rounded,
                                color: Colors.white,
                                size: 24),
                            label: Text(
                              _isUpcomingBlocked
                                  ? (_formatAirDate(_currentMovie.releaseDate)
                                          .isEmpty
                                      ? 'COMING SOON'
                                      : 'COMING SOON \u2022 ${_formatAirDate(_currentMovie.releaseDate)}')
                                  : (_resumeEntry != null &&
                                          !(_seasonManuallySelected &&
                                              isTv &&
                                              (_resumeEntry!.season ?? 1) !=
                                                  _selectedSeasonNumber))
                                      ? (isTv
                                          ? 'RESUME ${_resumeEntry!.episodeLabel} • ${_formatPosition(_resumeEntry!.positionSeconds)}'
                                          : 'RESUME • ${_formatPosition(_resumeEntry!.positionSeconds)}')
                                      : (isTv
                                          ? 'WATCH S$_selectedSeasonNumber E1'
                                          : 'WATCH NOW'),
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 1.0,
                                fontSize: 14,
                              ),
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _isUpcomingBlocked
                                  ? const Color(0xFF2B3244)
                                  : const Color(0xFFE50914),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 15),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                              elevation: 4,
                            ),
                            onPressed: _isUpcomingBlocked
                                ? () => _showComingSoon(
                                    _currentMovie.releaseDate)
                                : () {
                              final entry = _resumeEntry;
                              // Finding 283: a manually picked
                              // season wins over the old resume
                              // episode from another season.
                              if (entry != null &&
                                  !(_seasonManuallySelected &&
                                      isTv &&
                                      (entry.season ?? 1) !=
                                          _selectedSeasonNumber)) {
                                _launchPlayer(
                                  season: entry.season ?? 1,
                                  episode: entry.episode ?? 1,
                                  episodeTitle: entry.episodeTitle,
                                );
                              } else {
                                _launchPlayer(
                                    season: isTv
                                        ? _selectedSeasonNumber
                                        : 1,
                                    episode: 1);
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
                              final savedLanguages = downloads
                                  .where((d) =>
                                      d.movie.id == _currentMovie.id &&
                                      d.movie.mediaType ==
                                          _currentMovie.mediaType &&
                                      d.isCompleted &&
                                      !d.isEpisode)
                                  .map((d) => d.isHindiAudio)
                                  .toSet();
                              final isDownloaded =
                                  savedLanguages.contains(true) &&
                                      savedLanguages.contains(false);
                              return OutlinedButton.icon(
                                icon: Icon(
                                  isDownloaded ? Icons.check_circle_rounded : Icons.file_download_outlined,
                                  color: isDownloaded ? const Color(0xFF34C759) : Colors.white,
                                  size: 20,
                                ),
                                label: Text(
                                  _isUpcomingBlocked
                                      ? 'Soon'
                                      : isDownloaded
                                          ? 'Saved'
                                          : 'Download',
                                  style: TextStyle(
                                    color: isDownloaded ? const Color(0xFF34C759) : Colors.white,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13,
                                  ),
                                ),
                                style: OutlinedButton.styleFrom(
                                  side: BorderSide(
                                    color: isDownloaded ? const Color(0xFF1F9D55) : const Color(0xFF2B3244),
                                    width: 1.2,
                                  ),
                                  backgroundColor: const Color(0xFF131720),
                                  padding: const EdgeInsets.symmetric(vertical: 15),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                ),
                                onPressed: () async {
                                  if (_isUpcomingBlocked) {
                                    _showComingSoon(
                                        _currentMovie.releaseDate);
                                    return;
                                  }
                                  // Finding 185: TV main Download is
                                  // an S1E1 episode download, labelled
                                  // as such, not a whole-show save.
                                  if (_currentMovie.mediaType == 'tv' &&
                                      !isDownloaded) {
                                    // Same sheet as episode downloads:
                                    // Hindi row on top, then servers.
                                    await _downloadEpisode(Episode(
                                      id: 0,
                                      name: _isGameOfThrones
                                          ? 'Winter Is Coming'
                                          : 'Episode 1',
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
                                          side: BorderSide(color: const Color(0xFF34C759).withValues(alpha: 0.4), width: 1.0),
                                        ),
                                        margin: const EdgeInsets.symmetric(horizontal: 40, vertical: 20),
                                        backgroundColor: const Color(0xF0131720),
                                        content: const Row(
                                          mainAxisAlignment: MainAxisAlignment.center,
                                          children: [
                                            Icon(Icons.check_circle_outline_rounded, color: Color(0xFF34C759), size: 18),
                                            SizedBox(width: 8),
                                            Text('Saved offline in "My Downloads" tab.', style: TextStyle(color: Colors.white, fontSize: 13)),
                                          ],
                                        ),
                                        duration: const Duration(seconds: 2),
                                      ),
                                    );
                                  } else {
                                    // Finding 285: double-tap must
                                    // not stack two options sheets.
                                    if (_openingDownloadSheet) return;
                                    _openingDownloadSheet = true;
                                    // Abdul 2026-12-30: Download tap
                                    // par pehle language + quality
                                    // choose karo, phir download.
                                    final options =
                                        await showDownloadOptionsSheet(
                                      context: context,
                                      initialHindi: _effectiveHindiAudio,
                                      hindiAvailable: _hindiAvailability !=
                                          _HindiAvailability.unavailable,
                                    );
                                    _openingDownloadSheet = false;
                                    if (options == null || !mounted) return;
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
                                    // Finding 116: main Download
                                    // must honour the Hindi toggle
                                    // like episode downloads do.
                                    final result = await DownloadService().startDownload(
                                      _currentMovie,
                                      isHindiAudio: options.hindi,
                                      preferredQuality: options.quality,
                                    );
                                    if (!mounted) return;
                                    messenger.hideCurrentSnackBar();
                                    messenger.showSnackBar(
                                      SnackBar(
                                        behavior: SnackBarBehavior.floating,
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(10),
                                          side: BorderSide(
                                            color: (result.isOk ? const Color(0xFF34C759) : const Color(0xFFE50914)).withValues(alpha: 0.5),
                                            width: 1.0,
                                          ),
                                        ),
                                        margin: const EdgeInsets.symmetric(horizontal: 32, vertical: 20),
                                        backgroundColor: const Color(0xF0131720),
                                        content: Row(
                                          children: [
                                            Icon(
                                              result.isOk ? Icons.file_download_done_rounded : Icons.error_outline_rounded,
                                              color: result.isOk ? const Color(0xFF34C759) : const Color(0xFFE50914),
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
                                                textColor: const Color(0xFF34C759),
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
                    const SizedBox(height: 18),

                    // Providers entry point — dual-audio listings (MLSBD / HDHub4u).
                    // Opens ProviderSearchScreen pre-filled with this title.
                    // Existing Play / Download buttons and _launchPlayer untouched.
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        icon: const Icon(
                          Icons.storage_rounded,
                          color: Color(0xFF34C759),
                          size: 20,
                        ),
                        label: Text(
                          // Game of Thrones (1399): Hindi streaming via
                          // NetMirror is only a 10-minute video preview
                          // (verified 2026-12-18), so Hindi full episodes
                          // come from Providers dual-audio season packs.
                          _isGameOfThrones
                              ? 'Hindi — All Seasons Full Episodes'
                              : 'Providers — Dual Audio Downloads',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          side: const BorderSide(
                            color: Color(0xFF1F9D55),
                            width: 1.2,
                          ),
                          backgroundColor: const Color(0xFF131720),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        // Finding 286: upcoming title par Providers
                        // bhi Coming Soon — baqi buttons ki tarah.
                        onPressed: _isUpcomingBlocked
                            ? () => _showComingSoon(
                                _currentMovie.releaseDate)
                            : _isGameOfThrones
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
                      // Finding 287: expanded storyline must show
                      // in full, not stop at 20 lines.
                      maxLines: _isOverviewExpanded ? null : 3,
                      overflow: _isOverviewExpanded
                          ? TextOverflow.visible
                          : TextOverflow.ellipsis,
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
                            onPressed: (_selectedSeason?.isUnaired ?? false)
                                ? () => _showComingSoon(
                                    _selectedSeason?.airDate)
                                : _downloadSeason,
                            icon: const Icon(
                              Icons.download_for_offline_outlined,
                              color: Color(0xFF34C759),
                              size: 16,
                            ),
                            label: const Text(
                              'Download season',
                              style: TextStyle(
                                color: Color(0xFF34C759),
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
                                  setState(() {
                                    _selectedSeasonNumber = s.seasonNumber;
                                    // Finding 283
                                    _seasonManuallySelected = true;
                                  });
                                  _loadEpisodes(s.seasonNumber);
                                  _refreshHindiAvailability(
                                      detailsSettled: true);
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
                                      s.isUnaired
                                          ? 'Season ${s.seasonNumber} \u2022 Soon'
                                          : 'Season ${s.seasonNumber}',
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
              else if (_tvDetailsFailed && _seasons.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(24.0),
                    child: Column(
                      children: [
                        const Icon(Icons.cloud_off_rounded,
                            color: Color(0xFF7E8695), size: 36),
                        const SizedBox(height: 10),
                        const Text(
                          "Could not load seasons. Check your connection and try again.",
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Color(0xFF9EA3AE)),
                        ),
                        const SizedBox(height: 14),
                        ElevatedButton.icon(
                          onPressed: _fetchingDetails
                              ? null
                              : () {
                                  setState(() => _tvDetailsFailed = false);
                                  _fetchDetails();
                                },
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Retry'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFE50914),
                            foregroundColor: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else if (_episodes.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Center(
                      child: Column(
                        children: [
                          Text(
                            _episodesLoadFailed
                                ? 'Could not load episodes for this season.'
                                : 'No episodes listed for this season.',
                            style:
                                const TextStyle(color: Color(0xFF7E8695)),
                          ),
                          if (_episodesLoadFailed) ...[
                            const SizedBox(height: 10),
                            ElevatedButton.icon(
                              onPressed: () =>
                                  _loadEpisodes(_selectedSeasonNumber),
                              icon: const Icon(Icons.refresh_rounded,
                                  size: 18),
                              label: const Text('Retry'),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFFE50914),
                                foregroundColor: Colors.white,
                              ),
                            ),
                          ],
                        ],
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
                      final unaired = ep.isUnaired;
                      return InkWell(
                        onTap: unaired
                            ? () => _showComingSoon(ep.airDate)
                            : () => _playEpisode(ep),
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
                                              imageUrl: tmdbResizedUrl(
                                                  ep.stillUrl!, 'w300'),
                                              memCacheWidth: 300,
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
                                      child: Icon(
                                          unaired
                                              ? Icons.schedule_rounded
                                              : Icons.play_arrow_rounded,
                                          color: Colors.white,
                                          size: 18),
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
                                      unaired
                                          ? (_formatAirDate(ep.airDate).isEmpty
                                              ? 'Coming soon'
                                              : 'Coming soon \u2022 ${_formatAirDate(ep.airDate)}')
                                          : ep.overview.isNotEmpty
                                              ? ep.overview
                                              : 'No description available.',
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
                                  // Finding 282: match THIS
                                  // language + media type only —
                                  // the other language saved/active
                                  // must not hide the download
                                  // button (Hindi + English dono
                                  // offline ho sakte hain).
                                  final wantHindi = _effectiveHindiAudio;
                                  bool sameEpisode(DownloadItem d) =>
                                      d.movie.id == _currentMovie.id &&
                                      d.movie.mediaType ==
                                          _currentMovie.mediaType &&
                                      d.seasonNumber ==
                                          ep.seasonNumber &&
                                      d.episodeNumber ==
                                          ep.episodeNumber;
                                  final epDownload = downloads
                                      .where((d) =>
                                          sameEpisode(d) &&
                                          d.isHindiAudio == wantHindi)
                                      .firstOrNull;
                                  final otherLanguageSaved = downloads.any(
                                      (d) =>
                                          sameEpisode(d) &&
                                          d.isHindiAudio != wantHindi &&
                                          d.isCompleted);
                                  if (epDownload != null &&
                                      epDownload.isCompleted) {
                                    return const Icon(
                                      Icons.check_circle_rounded,
                                      color: Color(0xFF34C759),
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
                                  final downloadButton = IconButton(
                                    icon: Icon(
                                      Icons.file_download_outlined,
                                      color: unaired
                                          ? Colors.white24
                                          : Colors.white70,
                                      size: 22,
                                    ),
                                    tooltip: unaired
                                        ? 'Coming soon'
                                        : otherLanguageSaved
                                            ? 'Download episode (other language saved)'
                                            : 'Download episode',
                                    onPressed: unaired
                                        ? () => _showComingSoon(ep.airDate)
                                        : () => _downloadEpisode(ep),
                                  );
                                  if (!otherLanguageSaved) {
                                    return downloadButton;
                                  }
                                  // Small badge: doosri language
                                  // pehle se saved hai, download
                                  // button phir bhi maujood hai.
                                  return Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(
                                        Icons.check_circle_rounded,
                                        color: Color(0xFF34C759),
                                        size: 16,
                                      ),
                                      downloadButton,
                                    ],
                                  );
                                },
                              ),
                              IconButton(
                                icon: Icon(
                                    unaired
                                        ? Icons.schedule_rounded
                                        : Icons.play_circle_fill,
                                    color: unaired
                                        ? Colors.white24
                                        : const Color(0xFFE50914),
                                    size: 30),
                                onPressed: unaired
                                    ? () => _showComingSoon(ep.airDate)
                                    : () => _playEpisode(ep),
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
