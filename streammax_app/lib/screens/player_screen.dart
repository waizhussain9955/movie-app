import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../models/movie.dart';
import '../services/ads_service.dart';
import '../services/api_service.dart';
import '../services/download_service.dart';
import '../services/episode_server_logic.dart';
import '../services/firebase_service.dart';
import '../services/moviebox_service.dart';
import '../services/netmirror_service.dart';
import '../services/resume_server_logic.dart';
import '../services/server_config.dart';
import '../services/server_config_service.dart';
import '../services/server_failure_memory.dart';
import '../services/server_score_logic.dart';
import '../services/server_score_service.dart';
import '../services/watch_history_service.dart';
import '../services/player/ad_blocker_service.dart';
import '../services/player/smart_playback_logic.dart';
import '../services/player/stream_resolver_service.dart';
import '../services/player/title_identity_logic.dart';
import '../services/player/webview_player_service.dart';
import '../utils/player/player_html_templates.dart';
import '../widgets/player/audio_selection_sheet.dart';
import '../widgets/player/download_server_sheet.dart';
import '../widgets/player/episode_selection_sheet.dart';
import '../widgets/player/player_controls.dart';
import '../widgets/player/player_error_view.dart';
import '../widgets/player/player_gestures.dart';
import '../widgets/player/player_loading.dart';
import '../widgets/player/server_selection_sheet.dart';
import '../widgets/player/volume_brightness_sheet.dart';
import 'provider_search_screen.dart';

/// Finding 66: lets [PlayerScreen] pause itself when another
/// screen is pushed over it. Registered in MaterialApp
/// (main.dart); the player subscribes in didChangeDependencies.
final RouteObserver<ModalRoute<void>> playerRouteObserver =
    RouteObserver<ModalRoute<void>>();

class PlayerScreen extends StatefulWidget {
  final Movie movie;
  final List<StreamServer> servers;
  final String? localFilePath;
  final String? episodeTitle;
  final int? seasonNumber;
  final int? episodeNumber;
  final bool initialHindiAudio;
  final List<Episode>? allEpisodes;

  /// Index in [servers] to start on (details-page Server button).
  /// The pool itself stays in ranked order, so the number tapped
  /// on details is the number in the header/sheet (2026-12-29:
  /// moving the tapped server to index 0 renumbered it Server 1
  /// in the sheet while the header kept its ranked name).
  final int initialServerIndex;

  /// Start downloading the playing stream as soon as playback begins
  /// (detail-screen Hindi download button: one tap, direct download).
  final bool autoDownloadOnPlay;

  /// Abdul 2026-12-31: configId of the server that was playing
  /// last time for this title/episode (from watch history),
  /// when this open is a Resume on that same server. Null for
  /// a fresh play or an explicit server tap.
  final String? resumeServerConfigId;

  /// 1 = first resume attempt on [resumeServerConfigId]
  /// (20s to start), 2+ = he already backed out / it failed
  /// once (10s, then auto-change server).
  final int resumeAttempt;

  /// True when the user explicitly tapped this server on the
  /// details page. For a series/drama that selection is kept
  /// for episode 2, 3, 4...; failure still falls to backup.
  final bool initialServerUserSelected;

  const PlayerScreen({
    super.key,
    required this.movie,
    required this.servers,
    this.localFilePath,
    this.episodeTitle,
    this.seasonNumber,
    this.episodeNumber,
    this.initialHindiAudio = false,
    this.allEpisodes,
    this.initialServerIndex = 0,
    this.autoDownloadOnPlay = false,
    this.resumeServerConfigId,
    this.resumeAttempt = 1,
    this.initialServerUserSelected = false,
  });

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen>
    with WidgetsBindingObserver, RouteAware {
  static const MethodChannel _audioChannel =
      MethodChannel('com.waiz.streammax/audio');

  late int _selectedServerIndex;
  bool _autoDownloadDone = false;

  /// Hindi Watch server tapped in the download sheet while another
  /// server was playing: switch to it, then auto-download on playback.
  bool _pendingAutoDownload = false;
  // Finding 182: pending auto-download bound to identity.
  String? _pendingDownloadServerKey;
  int? _pendingDownloadSeason;
  int? _pendingDownloadEpisode;
  int _pendingDownloadToken = -1;
  int _languageSwitchSeq = 0; // Finding 183.
  bool _bridgeAwaitingPageStart = false; // Finding 202
  Timer? _connectingOverlayTimer;
  Timer? _bridgeAwaitTimer;
  int _connectingDismissedToken = -1;
  int _adEscapeHandledToken = -1;
  late List<StreamServer> _currentServers;
  late WebViewController _webController;
  final WebViewPlayerService _webPlayerService = WebViewPlayerService();

  bool _isLoading = true;
  bool _hasLoadedSuccessfully = false;
  bool _playbackStarted = false;
  // Abdul 2027-01-02: chalti hui movie par bhi server switch ho
  // raha tha. Wajah: PLAYBACK_STARTED ek hi baar bheja jata tha;
  // bridge gate mein drop ho jaye ya duration gate slow ho to
  // _playbackStarted false rehta tha aur watchdog / race ka 20s
  // timeout / probe chalti movie ko bhi switch kar deta tha.
  // Ye latch asal progress confirm hote hi lag jata hai aur is
  // load ke liye har auto-switch rok deta hai. Manual switch,
  // definite error (dummy/audio-only/extreme duration) aur
  // episode/language change isay reset karte hain.
  bool _actualPlaybackConfirmed = false;
  int _confirmedPlaybackToken = -1;
  bool get _playingHold =>
      _playbackStarted ||
      _playbackStartInProgress ||
      (_actualPlaybackConfirmed &&
          _confirmedPlaybackToken == _activeLoadToken);
  void _noteActualPlayback() {
    _actualPlaybackConfirmed = true;
    _confirmedPlaybackToken = _activeLoadToken;
    _loadWatchdogTimer?.cancel();
    _changeServerPromptTimer?.cancel();
  }

  // Har nayi load par 30 second ka timer. Movie asal mein chal
  // jaye to timer band. Na chale to sirf popup ayega, server
  // khud change nahi hoga. User 'Change Server' dabaye to
  // Choose Server khulega; 'Wait' dabaye to popup band, movie
  // waisi hi load hoti rahegi.
  void _armChangeServerPrompt() {
    _changeServerPromptTimer?.cancel();
    if (_isOfflineMode || _autoSwitchingEnabled) return;
    final token = _activeLoadToken;
    _changeServerPromptTimer = Timer(const Duration(seconds: 30), () {
      if (!mounted || token != _activeLoadToken) return;
      if (_playingHold || _autoSwitchingEnabled || _isOfflineMode) return;
      if (_allMirrorsExhausted || _showEndScreen) return;
      if (_changeServerPromptShownToken == token) return;
      if (_changeServerPromptOpen) return;
      _changeServerPromptShownToken = token;
      _changeServerPromptOpen = true;
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF131720),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16)),
          title: const Text('Change Server',
              style: TextStyle(color: Colors.white, fontSize: 17)),
          content: const Text(
            'Movie 30 second se nahi chali. Dusra server khud '
            'chuno, ya Choose Server mein Auto Switching dabao.',
            style: TextStyle(color: Color(0xFF9EA3AE), height: 1.4),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Wait',
                  style: TextStyle(color: Color(0xFF9EA3AE))),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                if (mounted) _openServerSheet();
              },
              child: const Text('Change Server',
                  style: TextStyle(
                      color: Color(0xFFE50914),
                      fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ).whenComplete(() => _changeServerPromptOpen = false);
    });
  }
  void _clearActualPlayback() {
    _actualPlaybackConfirmed = false;
    _confirmedPlaybackToken = -1;
  }
  // True while the active server loads through the iframe
  // wrapper (Vidly-type hosts that refuse direct loads): the
  // video then lives in a cross-origin frame the monitor cannot
  // see, so PLAYBACK_STARTED may never fire and the watchdog
  // must stand down once the wrapper page has loaded instead of
  // falling back mid-movie. Manual server switch still works.
  bool _activeUsesIframeWrapper = false;
  // True between the first PLAYBACK_STARTED and the duration gate
  // finishing (Finding 44): the watchdog must not fire on a
  // slow-but-playing server while the gate is still reading
  // duration metadata.
  bool _playbackStartInProgress = false;
  // Dummy-notice guard: one handled playback-start per load, so the
  // repeated PLAYBACK_STARTED bridge messages cannot re-enter.
  String? _playbackStartHandledKey;
  bool _isOfflineMode = false;
  bool _isLandscape = false;
  // Finding 91: last orientation actually built, so a physical
  // rotation (which never touches _isLandscape) can be detected
  // and the flag synced to reality.
  Orientation? _lastBuiltOrientation;
  bool _isHindiAudio = false;
  int _fallbackAttempts = 0;
  // Provider page says the title is still in cinemas / not
  // streaming anywhere yet (Between 2 Families, 2027-01-01).
  // Count distinct loads reporting it: one more server gets a
  // chance to prove the title is online, a second report ends
  // the chain with a clear message instead of trying the whole
  // backup pool against a title that is not online yet.
  int _notStreamingYetCount = 0;
  int _notStreamingYetToken = -1;

  /// Config ids already tried in this auto-fallback chain, so
  /// fallback walks the hidden pool once instead of wrapping
  /// around and retrying a server that just failed.
  final Set<String> _triedConfigIds = <String>{};
  bool _userPinnedServer = false;

  /// Abdul 2026-12-31: server selected for this series/drama.
  /// Episode switches resolve a fresh pool (URLs embed the
  /// episode) but start on this same configId, not Server 1.
  /// Auto-fallback to backup does not overwrite it, so the
  /// next episode tries the selected server first again.
  String? _episodeServerConfigId;
  bool _episodeServerUserSelected = false;
  int _activeLoadToken = 0;

  // Phase 4 local score signals for the current load: when it
  // started (slow-start detection) and how many ad/unsafe
  // navigations the blocker stopped (heavy-ads detection).
  DateTime? _serverLoadStartedAt;
  int _adsBlockedThisLoad = 0;
  int _adsScoreRecordedToken = -1;
  // Provider in-player ad reported by ad-block script. Abdul:
  // sirf apne AdMob ads chalein, provider ke nahi.
  bool _providerAdThisLoad = false;
  Timer? _providerAdTimer;
  // Movie-end / inactivity: end screen + 2-minute no-touch timer
  // that closes the player back to details (no force-kill).
  Timer? _inactivityTimer;
  bool _showEndScreen = false;
  String? _activeStreamCleanUrl;

  String? _netMirrorStreamUrl;
  String? _movieBoxStreamUrl;
  int? _currentEpisodeNumber;
  String? _currentEpisodeTitle;
  List<Episode>? _episodes;

  double _volumeLevel = 1.0;
  // Finding 136: sheet listens to real device volume.
  final ValueNotifier<double> _volumeNotifier = ValueNotifier<double>(1.0);
  bool _showVolumeHud = false;
  Timer? _volumeHudTimer;

  double _movieBrightness = 1.0;
  bool _showBrightnessHud = false;
  Timer? _brightnessHudTimer;

  bool _controlsVisible = true;
  Timer? _hideControlsTimer;
  // Finding 66: covered by a pushed route (e.g. Provider Search).
  bool _coveredByNextRoute = false;
  bool _resumeOnPopNext = false;
  ModalRoute<void>? _subscribedRoute;
  bool _contentNotFound = false;
  // Finding 106: user dismissed the failover banner for the
  // current failure; reset on every server/episode/language
  // switch so a new failure shows it again.
  bool _failoverBannerDismissed = false;
  bool _allMirrorsExhausted = false;
  String? _lastErrorReason;
  Timer? _loadWatchdogTimer;
  bool _streamingSetupDone = false;
  // ANR guard (Wildwood Server 1 English, 2027-01-01): the
  // ad-block script was injected on page-started AND
  // page-finished of the same load, each time re-running the
  // full cleanup scan in the WebView while probes + player load
  // were also running. Remember the last injection per load so
  // the duplicate finished-injection is skipped; the script's
  // own interval/observer keeps cleaning later DOM changes.
  int _lastAdInjectToken = -1;
  DateTime? _lastAdInjectAt;
  // Progress-aware watchdog (Abdul 2026-12-31): a blind clock
  // switched server just as the video was about to play, and
  // a dead server ate the full cap. Now: no progress = early
  // switch, real buffering pushes the deadline to the cap,
  // near-play at expiry gets one short grace (see
  // ResumeServerLogic for the numbers).
  DateTime? _watchdogStartedAt;
  double _watchdogDeadlineSeconds = 0;
  int _watchdogCapSeconds = ResumeServerLogic.normalWatchdogSeconds;
  int _bestLoadProgressLevel = ResumeServerLogic.progressNone;
  bool _nearPlayGraceUsed = false;
  // Visible video element (poster/controls) seen this load:
  // alive evidence even when metadata is not readable yet.
  bool _videoElementReady = false;

  // Smart parallel playback (Abdul spec 2027-01-01): up to 4
  // server attempts race concurrently (visible + hidden muted
  // WebViews); first ACTUAL playback (progress observed) wins,
  // losers are cancelled/disposed. Poster/fetching is alive
  // evidence only, never a win. After 4 automatic attempts
  // fail, Movie Currently Unavailable + manual sheet.
  static const SmartPlaybackConfig _raceConfig = SmartPlaybackConfig();
  final Map<String, PlaybackAttemptState> _attemptStates = {};
  final Set<String> _verifiedHindiKeys = {};
  final List<_RaceAttempt> _raceAttempts = [];
  PlaybackRaceCoordinator<int>? _raceCoordinator;
  int _raceGeneration = 0;
  bool _raceActive = false;
  bool _raceWinnerDeclared = false;
  int _automaticAttempts = 0;

  // Abdul 2027-01-02 (manual server control): app khud server
  // change NAHI karegi. Sirf ads block honge. Auto check sirf
  // tab chalega jab user Choose Server mein sab se neeche
  // 'Auto Switching' button khud dabaye. Manual server tap,
  // episode/language change ya Retry par ye phir band ho jata hai.
  bool _autoSwitchingEnabled = false;
  // Auto Switching ke liye bache hue server (max 10 wali list).
  List<int> _autoSwitchQueue = [];
  // 30 second tak movie na chale to ek dafa 'Change Server'
  // popup. Ek load par ek hi dafa, spam nahi.
  Timer? _changeServerPromptTimer;
  int _changeServerPromptShownToken = -1;
  bool _changeServerPromptOpen = false;

  // ── Resume / watch history (local only, no server changes) ──────────
  Timer? _progressTimer;
  bool _progressPollInFlight = false;
  double _resumePositionSeconds = 0;
  bool _resumeSeekApplied = false;
  bool _resumeSeekInFlight = false;
  bool _resumeSeekFailed = false;
  double _lastKnownPositionSeconds = 0;
  double _lastKnownDurationSeconds = 0;
  double _lastSavedPositionSeconds = -1;
  // Abdul 2026-12-31: last-played-server resume attempt.
  // _resumeFailStreak mirrors the saved streak so progress
  // saves never erase a failure that was just recorded;
  // playback actually starting resets it to 0.
  int _resumeFailStreak = 0;
  bool _resumeAttemptCounted = false;
  int? _progressSeason;
  int? _progressEpisode;
  String? _progressEpisodeTitle;

  @override
  void initState() {
    super.initState();
    AdsService.playerVisible = true;
    _setPortraitSystemUi();
    // Keep the screen on while watching (friend's phone kept going
    // dark mid-movie: nothing held the screen awake).
    _audioChannel
        .invokeMethod('keepScreenOn', {'enabled': true}).catchError((_) {});
    _initSystemVolume();
    _resumeFailStreak =
        widget.resumeAttempt > 1 ? widget.resumeAttempt - 1 : 0;
    _currentServers = List.from(widget.servers);
    _selectedServerIndex = _currentServers.isEmpty
        ? 0
        : widget.initialServerIndex.clamp(0, _currentServers.length - 1).toInt();
    _ensureGotHindiServer(widget.seasonNumber ?? 1);

    // Tapped section is the truth (2026-12-29): an English Server
    // tap must stay English even for titles whose default is Hindi
    // (Endgame). Details/Play already resolved the language and
    // passes it explicitly; re-applying the title default here
    // flipped the header to Hindi Dubbed and re-sorted the English
    // pool with the Hindi band, so both sections showed the same
    // servers.
    _isHindiAudio = widget.initialHindiAudio;

    _currentEpisodeNumber = widget.episodeNumber;
    _currentEpisodeTitle = widget.episodeTitle;
    _progressSeason =
        widget.movie.mediaType == 'tv' ? (widget.seasonNumber ?? 1) : null;
    _progressEpisode = widget.movie.mediaType == 'tv'
        ? (widget.episodeNumber ?? 1)
        : null;
    _progressEpisodeTitle = widget.episodeTitle;
    WidgetsBinding.instance.addObserver(this);
    _loadResumePosition();
    _startProgressPolling();
    _episodes =
        widget.allEpisodes != null ? List.from(widget.allEpisodes!) : null;

    final offlineAtInit = widget.localFilePath != null &&
        widget.localFilePath!.trim().isNotEmpty;
    if (!offlineAtInit &&
        (_episodes == null || _episodes!.isEmpty) &&
        (widget.seasonNumber != null || widget.movie.mediaType == 'tv')) {
      ApiService.getSeasonEpisodes(widget.movie.id, widget.seasonNumber ?? 1)
          .then((eps) {
        if (mounted && eps.isNotEmpty) {
          setState(() => _episodes = eps);
        }
      }).catchError((_) {});
    }

    if (_isHindiAudio && widget.movie.id == 71446) {
      for (var i = 0; i < _currentServers.length; i++) {
        if (_currentServers[i].url.contains('hakunaymatata.com') ||
            _currentServers[i].name.contains('MovieBox')) {
          _movieBoxStreamUrl = _currentServers[i].url;
          _selectedServerIndex = i;
          break;
        }
        if (_currentServers[i].url.contains('.m3u8') ||
            _currentServers[i].name.contains('Hindi')) {
          _netMirrorStreamUrl = _currentServers[i].url;
          if (_movieBoxStreamUrl == null) {
            _selectedServerIndex = i;
          }
        }
      }
    }

    if (_selectedServerIndex >= 0 &&
        _selectedServerIndex < _currentServers.length) {
      _episodeServerConfigId =
          _currentServers[_selectedServerIndex].configId;
    }
    _episodeServerUserSelected = widget.initialServerUserSelected;
    _userPinnedServer = widget.initialServerUserSelected;

    // Finding 85: a localFilePath means the user asked for the
    // downloaded file. If it has been deleted since, that is an
    // offline error to show — never a silent switch to online
    // streaming on the user's data. _startOfflinePlayback turns
    // the missing file into the error view.
    _isOfflineMode = widget.localFilePath != null &&
        widget.localFilePath!.trim().isNotEmpty;

    final initialServerName = _currentServers.isNotEmpty &&
            _selectedServerIndex < _currentServers.length
        ? _currentServers[_selectedServerIndex].name
        : 'Default';

    FirebaseService().logStreamStart(
      title: widget.movie.title,
      server: _isOfflineMode ? 'Offline Local Storage' : initialServerName,
    );

    _initPlayer();
  }


  // ── Resume / watch-history helpers ──────────────────────────────────
  // Position is read from the WebView <video> element and stored locally
  // via WatchHistoryService. Server/stream resolution is untouched.

  /// True while the loading server is the saved last-played
  /// server for this resume open.
  bool get _isResumeServerLoading {
    final id = widget.resumeServerConfigId;
    if (id == null || id.isEmpty || _isOfflineMode) return false;
    if (_selectedServerIndex < 0 ||
        _selectedServerIndex >= _currentServers.length) {
      return false;
    }
    return _currentServers[_selectedServerIndex].configId == id;
  }

  /// This resume attempt never reached playback (timeout,
  /// failure, or backing out): record it once, so the next
  /// open is attempt 2 with the shorter 10s watchdog.
  void _countResumeAttemptFailed({bool force = false}) {
    if (_resumeAttemptCounted || _playbackStarted) return;
    if (!force && !_isResumeServerLoading) return;
    _resumeAttemptCounted = true;
    _resumeFailStreak++;
    final id = widget.resumeServerConfigId;
    if (id == null) return;
    WatchHistoryService().recordLastServerResumeFailure(
      movieId: widget.movie.id,
      mediaType: widget.movie.mediaType,
      season: _progressSeason,
      episode: _progressEpisode,
      serverConfigId: id,
    );
  }

  Future<void> _loadResumePosition() async {
    try {
      final entry = await WatchHistoryService().getEntry(
        widget.movie.id,
        mediaType: widget.movie.mediaType,
        season: _progressSeason,
        episode: _progressEpisode,
      );
      if (entry != null && !entry.isFinished) {
        _resumePositionSeconds = entry.positionSeconds;
        _lastKnownDurationSeconds = entry.durationSeconds;
      } else {
        _resumePositionSeconds = 0;
      }
    } catch (_) {
      _resumePositionSeconds = 0;
    }
  }

  void _startProgressPolling() {
    _progressTimer?.cancel();
    _progressTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _pollAndSaveProgress();
    });
  }

  Future<
      ({
        double position,
        double duration,
        bool paused,
        bool ended,
        int readyState,
        double bufferedAhead
      })?> _readVideoPosition({int timeoutSeconds = 3}) async {
    try {
      final raw = await _webController.runJavaScriptReturningResult(r'''
(function(){
  try {
    var v = (function(){var vs=document.querySelectorAll('video');var best=null,bestScore=-1;for(var i=0;i<vs.length;i++){var cand=vs[i];var r=cand.getBoundingClientRect?cand.getBoundingClientRect():{width:0,height:0};var score=(r.width*r.height)+(isFinite(cand.duration)?cand.duration:0)*1000+(!cand.paused?1e9:0);if(score>bestScore){bestScore=score;best=cand;}}return best;})();
    if (!v) return '';
    var d = isFinite(v.duration) ? v.duration : 0;
    var ahead = 0;
    try {
      for (var bi = 0; bi < v.buffered.length; bi++) {
        if (v.buffered.start(bi) <= v.currentTime + 0.5 &&
            v.buffered.end(bi) > v.currentTime) {
          ahead = v.buffered.end(bi) - v.currentTime;
        }
      }
    } catch(e2) {}
    return v.currentTime + ',' + d + ',' + (v.paused ? '1' : '0') + ',' + (v.ended ? '1' : '0') + ',' + (v.readyState || 0) + ',' + ahead;
  } catch(e) { return ''; }
})()
''').timeout(Duration(seconds: timeoutSeconds), onTimeout: () => '');
      final text = raw.toString().replaceAll('"', '').trim();
      final parts = text.split(',');
      if (parts.length < 2) return null;
      final position = double.tryParse(parts[0]);
      final duration = double.tryParse(parts[1]);
      if (position == null || duration == null) return null;
      return (
        position: position,
        duration: duration,
        paused: parts.length > 2 && parts[2] == '1',
        ended: parts.length > 3 && parts[3] == '1',
        readyState: parts.length > 4 ? (int.tryParse(parts[4]) ?? 0) : 0,
        bufferedAhead:
            parts.length > 5 ? (double.tryParse(parts[5]) ?? 0) : 0.0,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _pollAndSaveProgress() async {
    // Sweep1: a slow WebView JS read must not pile up
    // overlapping polls every 5s (hang / out-of-order saves).
    if (!mounted || _progressPollInFlight) return;
    _progressPollInFlight = true;
    try {
      if (_playbackStarted) {
        await _pollAndSaveProgressNow();
      } else if (!_isOfflineMode && !_playbackStartInProgress) {
        // Independent playing probe: bridge PLAYBACK_STARTED
        // drop ho gaya ho to bhi asal progress dekh kar hold
        // lagao, warna watchdog chalti movie switch kar deta hai.
        final pos = await _readVideoPosition(timeoutSeconds: 1);
        if (!mounted || _playbackStarted) return;
        if (pos != null &&
            !pos.paused &&
            !pos.ended &&
            pos.position > 0.25 &&
            (pos.duration > 300 || pos.duration == 0)) {
          _noteActualPlayback();
          _playbackStartHandledKey = null;
          _onPlaybackStarted();
        }
      }
    } finally {
      _progressPollInFlight = false;
    }
  }

  Future<void> _pollAndSaveProgressNow() async {
    if (!mounted || !_playbackStarted) return;
    final token = _activeLoadToken; // Finding 153
    final seasonAtStart = _progressSeason;
    final episodeAtStart = _progressEpisode;
    final pos = await _readVideoPosition();
    if (pos == null ||
        token != _activeLoadToken ||
        seasonAtStart != _progressSeason ||
        episodeAtStart != _progressEpisode) {
      return;
    }
    // Backstop: duration became known only after playback started
    // and it is the ~23s dummy notice — reject instead of saving
    // history/resume against it.
    if (!_isOfflineMode &&
        MovieBoxService.isDummyDuration(
          durationSeconds: pos.duration,
          expectedRuntimeMinutes: _expectedRuntimeMinutes,
        )) {
      _rejectDummyStream(pos.duration);
      return;
    }
    if (!_isOfflineMode &&
        TitleIdentityLogic.isExtremeDurationMismatch(
          expectedRuntimeMinutes: widget.movie.runtime,
          durationSeconds: pos.duration,
          isTv: widget.movie.mediaType == 'tv',
        )) {
      _rejectWrongMovie(force: true);
      return;
    }
    if (!pos.paused && !pos.ended && pos.position > 0.25) {
      _noteActualPlayback();
    }
    // Movie/episode finished: real title (over 5 min, so a short
    // provider ad never counts) at its end and paused/ended.
    // Sweep1: pausing in the last 2 seconds (credits) is not
    // "ended"; only a real ended flag or the final second is.
    final atEnd = pos.duration > 300 &&
        ((pos.ended && pos.position >= pos.duration - 2) ||
            (pos.paused && pos.position >= pos.duration - 1));
    if (atEnd && !_showEndScreen) {
      _onPlaybackEnded(pos.position, pos.duration);
      return;
    }
    if (!atEnd && _showEndScreen && pos.position < pos.duration - 10) {
      // User seeked/replayed away from the end: stand down.
      _inactivityTimer?.cancel();
      _audioChannel
          .invokeMethod('keepScreenOn', {'enabled': true}).catchError((_) {});
      if (mounted) setState(() => _showEndScreen = false);
    }
    // Don't overwrite a saved resume point with a fresh stream that is
    // still near the start (initial load, server switch, retry) before
    // the resume seek has applied — or after it failed, until playback
    // catches back up to near the saved point.
    if ((!_resumeSeekApplied || _resumeSeekFailed) &&
        _resumePositionSeconds > 10 &&
        pos.position < _resumePositionSeconds - 15) {
      return;
    }
    _lastKnownPositionSeconds = pos.position;
    if (pos.duration > 0) _lastKnownDurationSeconds = pos.duration;
    _saveProgressNow();
  }

  Episode? get _nextEpisode {
    final eps = _episodes;
    final cur = _currentEpisodeNumber;
    if (eps == null || cur == null) return null;
    for (final ep in eps) {
      if (ep.episodeNumber == cur + 1 &&
          ep.seasonNumber == (_progressSeason ?? widget.seasonNumber ?? 1)) {
        return ep;
      }
    }
    return null;
  }

  void _onPlaybackEnded(double position, double duration) {
    _lastKnownPositionSeconds = position;
    _lastKnownDurationSeconds = duration;
    _saveProgressNow(force: true);
    // Nothing is playing any more: release the screen wake lock
    // so the phone can sleep normally.
    _audioChannel
        .invokeMethod('keepScreenOn', {'enabled': false}).catchError((_) {});
    if (mounted) {
      setState(() {
        _showEndScreen = true;
        _controlsVisible = true;
      });
    }
    _armInactivityTimer();
  }

  /// Any touch on the end screen restarts the 2-minute countdown.
  void _noteEndScreenInteraction() {
    if (_showEndScreen) _armInactivityTimer();
  }

  void _armInactivityTimer() {
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer(const Duration(minutes: 2), () {
      if (!mounted || !_showEndScreen || _coveredByNextRoute) return;
      // No movement for 2 minutes after the movie ended: close
      // the player back to details/home. Normal route pop, no
      // force-kill; dispose() releases wakelock/orientation.
      Navigator.of(context).pop();
    });
  }

  /// Sweep1: any new load (server/episode/language/retry)
  /// stands the end screen + close timer down and restores
  /// the wake lock, so the 2-minute timer can never pop the
  /// player in the middle of the next movie/episode.
  void _clearEndScreenForNewPlayback() {
    _inactivityTimer?.cancel();
    if (_showEndScreen) {
      _showEndScreen = false;
      _audioChannel
          .invokeMethod('keepScreenOn', {'enabled': true})
          .catchError((_) {});
    }
  }

  void _replayFromStart() {
    _inactivityTimer?.cancel();
    _audioChannel
        .invokeMethod('keepScreenOn', {'enabled': true}).catchError((_) {});
    setState(() => _showEndScreen = false);
    _resumePositionSeconds = 0;
    _lastKnownPositionSeconds = 0;
    _webController.runJavaScript(
      "document.querySelectorAll('video').forEach(function(v){"
      "try{v.currentTime=0;var p=v.play();if(p&&p.catch)p.catch(function(){});}catch(e){}});",
    ).catchError((_) {});
  }

  /// Persists progress. During playback this only writes when the
  /// position moved at least 4 seconds since the last save, so the
  /// history revision (and Home/Profile rebuilds) don't churn every
  /// poll. [force] is used on dispose / lifecycle pause / server switch.
  void _saveProgressNow({bool force = false}) {
    if (_lastKnownPositionSeconds < 5) return;
    if (!force &&
        (_lastKnownPositionSeconds - _lastSavedPositionSeconds).abs() < 4) {
      return;
    }
    _lastSavedPositionSeconds = _lastKnownPositionSeconds;
    final movie = widget.movie;
    WatchHistoryService().saveProgress(
      WatchEntry(
        movieId: movie.id,
        title: movie.title,
        posterUrl: movie.posterUrl,
        backdropUrl: movie.backdropUrl,
        mediaType: movie.mediaType,
        year: movie.year,
        rating: movie.rating,
        season: _progressSeason,
        episode: _progressEpisode,
        episodeTitle: _progressEpisodeTitle,
        positionSeconds: _lastKnownPositionSeconds,
        durationSeconds: _lastKnownDurationSeconds,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        isHindiDubbed: movie.isHindiDubbed,
        originalLanguage: movie.originalLanguage,
        // Finding 101: save the language actually selected, not
        // just the title's static dubbed flag.
        isHindiAudio: _isHindiAudio,
        // Abdul 2026-12-31: remember which server is actually
        // playing, so Resume reopens on this same server.
        // Offline playback has no server; keep the saved one
        // by passing the resume id back unchanged.
        // Only a server that actually reached playback becomes
        // the last-played server. A save during loading /
        // switching / backing out keeps the previous one.
        lastServerConfigId: (!_isOfflineMode && _playbackStarted)
            ? (_selectedServerIndex >= 0 &&
                    _selectedServerIndex < _currentServers.length
                ? _currentServers[_selectedServerIndex].configId
                : widget.resumeServerConfigId)
            : widget.resumeServerConfigId,
        lastServerResumeFails: _resumeFailStreak,
      ),
    );
  }

  /// Called before a server switch / retry / audio-language reload so
  /// the new stream seeks back to where playback was instead of
  /// restarting from 0 and overwriting the saved history.
  void _prepareResumeForReload() {
    _saveProgressNow(force: true);
    if (_lastKnownPositionSeconds > 10) {
      _resumePositionSeconds = _lastKnownPositionSeconds;
    }
    _resumeSeekApplied = false;
    _resumeSeekFailed = false;
    _resumeSeekInFlight = false;
  }

  /// One-time seek to the saved position after playback first starts
  /// (and again after every server switch / retry). Retries briefly
  /// while metadata loads; gives up silently if the element never
  /// becomes seekable (e.g. cross-origin embed without a reachable
  /// <video>), leaving normal playback untouched.
  Future<void> _maybeApplyResumeSeek() async {
    if (_resumeSeekApplied || _resumeSeekInFlight) return;
    final token = _activeLoadToken; // Finding 153
    // initState load may still be in flight on fast starts; re-read once.
    if (_resumePositionSeconds <= 10) await _loadResumePosition();
    if (_resumePositionSeconds <= 10) {
      _resumeSeekApplied = true;
      return;
    }
    _resumeSeekInFlight = true;
    try {
      for (var attempt = 0; attempt < 8; attempt++) {
        if (!mounted ||
            _resumeSeekApplied ||
            token != _activeLoadToken) {
          return;
        }
        final pos = await _readVideoPosition();
        if (pos != null) {
          // Already past the resume point (user seeked / stream resumed
          // on its own): never fight the user.
          if (pos.position > _resumePositionSeconds - 5 &&
              pos.position > 10) {
            _resumeSeekApplied = true;
            _resumeSeekFailed = false;
            return;
          }
          if (pos.duration > 0 &&
              _resumePositionSeconds < pos.duration - 5) {
            final target = _resumePositionSeconds.toStringAsFixed(1);
            await _webController.runJavaScript(
              "try { var v = (function(){var vs=document.querySelectorAll('video');var best=null,bestScore=-1;for(var i=0;i<vs.length;i++){var cand=vs[i];var r=cand.getBoundingClientRect?cand.getBoundingClientRect():{width:0,height:0};var score=(r.width*r.height)+(isFinite(cand.duration)?cand.duration:0)*1000+(!cand.paused?1e9:0);if(score>bestScore){bestScore=score;best=cand;}}return best;})(); "
              "if (v) { v.currentTime = $target; } } catch(e) {}",
            );
            await Future<void>.delayed(const Duration(milliseconds: 700));
            if (token != _activeLoadToken) return;
            final after = await _readVideoPosition();
            if (after != null &&
                (after.position - _resumePositionSeconds).abs() < 15) {
              _resumeSeekApplied = true;
              _resumeSeekFailed = false;
              _lastKnownPositionSeconds = after.position;
              if (after.duration > 0) {
                _lastKnownDurationSeconds = after.duration;
              }
              return;
            }
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 800));
      }
      // Could not seek on this server. Mark applied so we don't retry
      // mid-playback, but flag failed so polling keeps protecting the
      // saved resume point until playback catches up to it. A server
      // switch resets both flags and tries again.
      _resumeSeekApplied = true;
      _resumeSeekFailed = true;
    } catch (_) {
      _resumeSeekApplied = true;
      _resumeSeekFailed = true;
    } finally {
      if (token == _activeLoadToken) _resumeSeekInFlight = false;
    }
  }

  Future<void> _initSystemVolume() async {
    _audioChannel.setMethodCallHandler((call) async {
      if (call.method == 'onVolumeChanged') {
        final vol = (call.arguments as num?)?.toDouble() ?? 1.0;
        if (mounted) {
          setState(() {
            _volumeLevel = vol.clamp(0.0, 1.0);
            _volumeNotifier.value = _volumeLevel;
            _showVolumeHud = true;
            _showBrightnessHud = false;
          });
          _volumeHudTimer?.cancel();
          _volumeHudTimer = Timer(const Duration(milliseconds: 1600), () {
            if (mounted) setState(() => _showVolumeHud = false);
          });
        }
      }
    });

    try {
      await _audioChannel
          .invokeMethod('setInterceptVolumeKeys', {'enabled': true});
      final currentVol =
          await _audioChannel.invokeMethod<double>('getVolume');
      if (currentVol != null && mounted) {
        setState(() => _volumeLevel = currentVol.clamp(0.0, 1.0));
        _volumeNotifier.value = _volumeLevel;
      }
    } catch (e) {
      debugPrint('Audio channel init notice: $e');
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && route != _subscribedRoute) {
      if (_subscribedRoute != null) {
        playerRouteObserver.unsubscribe(this);
      }
      _subscribedRoute = route;
      playerRouteObserver.subscribe(this, route);
    }
  }

  /// Portrait player must NOT draw behind the phone's
  /// navigation buttons: edge-to-edge put the WebView (and the
  /// provider player's own progress bar/time at its bottom edge)
  /// under the system nav bar (Abdul screenshot 2026-12-31).
  /// Manual overlays reserve the nav area; landscape stays
  /// immersiveSticky for full-screen video.
  void _setPortraitSystemUi() {
    SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.manual,
      overlays: const [SystemUiOverlay.top, SystemUiOverlay.bottom],
    );
  }

  /// Finding 66: another screen (e.g. Provider Search) was pushed
  /// over the player. Pause the video and stand down everything
  /// that only makes sense while the player is visible: progress
  /// polling, keep-screen-on and hardware volume interception.
  /// Orientation returns to portrait so the pushed screen is not
  /// stuck in the player's landscape/immersive mode.
  @override
  void didPushNext() {
    if (_coveredByNextRoute) return;
    AdsService.playerVisible = false;
    _coveredByNextRoute = true;
    _saveProgressNow(force: true);
    _progressTimer?.cancel();
    _hideControlsTimer?.cancel();
    // Sweep1: notifiers stay alive while covered; they are
    // final fields reused by didPopNext/build and disposed
    // only in dispose(). Disposing here crashed on return
    // (used-after-dispose) when volume/server changed.
    _audioChannel
        .invokeMethod('keepScreenOn', {'enabled': false}).catchError((_) {});
    _audioChannel
        .invokeMethod('setInterceptVolumeKeys', {'enabled': false})
        .catchError((_) {});
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    _setPortraitSystemUi();
    // Pause, remembering whether anything was actually playing so
    // didPopNext only resumes playback the user had running.
    _webController.runJavaScriptReturningResult(
      "(function(){var vs=document.querySelectorAll('video');"
      "if(!vs.length)return 'novideo';var was=false;"
      "vs.forEach(function(v){"
      "if(!v.paused&&!v.ended)was=true;try{v.pause();}catch(e){}});"
      "return was?'playing':'paused';})()",
    ).then((raw) {
      final text = raw?.toString() ?? '';
      // Resume only if it was actually playing. Cross-origin
      // embeds expose no <video> here ('novideo'): only then fall
      // back to "playback had started".
      final shouldResume = text.contains('playing') ||
          (text.contains('novideo') && _playbackStarted);
      if (_coveredByNextRoute) {
        _resumeOnPopNext = shouldResume;
      } else if (shouldResume) {
        // Popped again before the pause check returned.
        _resumeVideo();
      }
    }).catchError((_) {
      _resumeOnPopNext = _coveredByNextRoute && _playbackStarted;
    });
  }

  /// Finding 66: the pushed screen was popped; restore the player
  /// exactly as it was (orientation, wakelock, volume keys,
  /// progress polling) and resume only if it was playing before.
  @override
  void didPopNext() {
    if (!_coveredByNextRoute) return;
    AdsService.playerVisible = true;
    _coveredByNextRoute = false;
    // Sweep1: after the movie ended the wake lock stays off,
    // and the 2-minute close timer re-arms (it may have fired
    // while covered and given up).
    _audioChannel
        .invokeMethod('keepScreenOn', {'enabled': !_showEndScreen})
        .catchError((_) {});
    if (_showEndScreen) _armInactivityTimer();
    _audioChannel
        .invokeMethod('setInterceptVolumeKeys', {'enabled': true})
        .catchError((_) {});
    if (_isLandscape) {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
      _setPortraitSystemUi();
    }
    _startProgressPolling();
    if (_resumeOnPopNext) {
      _resumeOnPopNext = false;
      _resumeVideo();
    }
  }

  void _resumeVideo() {
    _webController.runJavaScript(
      "document.querySelectorAll('video').forEach(function(v){"
      "try{var p=v.play();if(p&&p.catch)p.catch(function(){});}catch(e){}});",
    ).catchError((_) {});
  }

  /// Finding 66: portrait + edge-to-edge BEFORE pushing a full
  /// screen over the player, so the pushed screen never inherits
  /// landscape/immersive for its first frames.
  void _prepareForPush() {
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    _setPortraitSystemUi();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _saveProgressNow(force: true);
      _progressTimer?.cancel();
      // Pause the actual media: some WebView builds keep audio/video
      // running in the background, draining data and moving the
      // resume point past what the user watched.
      _webController.runJavaScript(
        "document.querySelectorAll('video').forEach(function(v){try{v.pause();}catch(e){}});",
      ).catchError((_) {});
    } else if (state == AppLifecycleState.resumed) {
      // Finding 66: still covered by a pushed route — didPopNext
      // restarts polling when the player is visible again.
      if (!_coveredByNextRoute) _startProgressPolling();
    }
  }

  @override
  void dispose() {
    AdsService.playerVisible = false;
    playerRouteObserver.unsubscribe(this);
    _subscribedRoute = null;
    _progressTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    // Backing out of a resume that never started counts as a
    // failed attempt: next open gets 10s, not 20s. Counted
    // before the progress save so the save carries the streak.
    _countResumeAttemptFailed();
    _saveProgressNow(force: true);
    try {
      _audioChannel.invokeMethod('setInterceptVolumeKeys', {'enabled': false});
      _audioChannel.invokeMethod('keepScreenOn', {'enabled': false});
      _audioChannel.setMethodCallHandler(null);
    } catch (_) {}
    _hideControlsTimer?.cancel();
    _providerAdTimer?.cancel();
    _inactivityTimer?.cancel();
    _cancelRace();
    _loadWatchdogTimer?.cancel();
    _connectingOverlayTimer?.cancel();
    _changeServerPromptTimer?.cancel();
    _bridgeAwaitTimer?.cancel();
    _volumeHudTimer?.cancel();
    _brightnessHudTimer?.cancel();
    _visibleSelectedNotifier.dispose();
    _volumeNotifier.dispose();
    _webPlayerService.stopOfflineLoopback();
    _webController.loadRequest(Uri.parse('about:blank')).catchError((_) {});
    // Finding 91: restore every orientation; locking the whole app
    // to portrait here left other screens unable to rotate until
    // restart.
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    _setPortraitSystemUi();
    super.dispose();
  }

  // Finding 138: chip/sheet use keeps controls alive.
  void _keepControlsAlive() {
    if (!_controlsVisible) setState(() => _controlsVisible = true);
    _resetControlsTimer();
  }

  void _resetControlsTimer() {
    _hideControlsTimer?.cancel();
    _hideControlsTimer = Timer(const Duration(milliseconds: 3500), () {
      if (mounted && _controlsVisible) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  /// Finding 91: explicit orientation set, never a blind toggle.
  /// After a physical rotation the flag can disagree with the
  /// screen, and toggling then locked landscape when the user
  /// pressed Minimize/Back expecting portrait.
  void _setOrientation(bool landscape) {
    setState(() {
      _isLandscape = landscape;
      _controlsVisible = false;
    });
    if (_isLandscape) {
      _hideControlsTimer?.cancel();
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      _webController.runJavaScript('''
        try {
          var v = (function(){var vs=document.querySelectorAll('video');var best=null,bestScore=-1;for(var i=0;i<vs.length;i++){var cand=vs[i];var r=cand.getBoundingClientRect?cand.getBoundingClientRect():{width:0,height:0};var score=(r.width*r.height)+(isFinite(cand.duration)?cand.duration:0)*1000+(!cand.paused?1e9:0);if(score>bestScore){bestScore=score;best=cand;}}return best;})();
          if (v) { v.style.width = '100vw'; v.style.height = '100vh'; v.style.objectFit = 'contain'; }
          var fsBtn = document.querySelector('.vjs-fullscreen-control, button[title*="Fullscreen"], button[aria-label*="Fullscreen"], .jw-icon-fullscreen');
          if (fsBtn) fsBtn.click();
        } catch(e) {}
      ''').catchError((_) {});
    } else {
      _hideControlsTimer?.cancel();
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
      _setPortraitSystemUi();
      _webController.runJavaScript('''
        try {
          if (document.fullscreenElement || document.webkitFullscreenElement) {
            if (document.exitFullscreen) document.exitFullscreen();
            else if (document.webkitExitFullscreen) document.webkitExitFullscreen();
          }
          var v = (function(){var vs=document.querySelectorAll('video');var best=null,bestScore=-1;for(var i=0;i<vs.length;i++){var cand=vs[i];var r=cand.getBoundingClientRect?cand.getBoundingClientRect():{width:0,height:0};var score=(r.width*r.height)+(isFinite(cand.duration)?cand.duration:0)*1000+(!cand.paused?1e9:0);if(score>bestScore){bestScore=score;best=cand;}}return best;})();
          if (v) { v.style.width = '100%'; v.style.height = '100%'; v.style.objectFit = 'contain'; }
        } catch(e) {}
      ''').catchError((_) {});
    }
  }

  /// Cinema button: flip from the orientation actually on screen,
  /// not from a possibly stale flag (finding 91).
  void _toggleOrientation() {
    final actual = _lastBuiltOrientation == Orientation.landscape;
    _setOrientation(!actual);
  }

  /// Playback-start gate. Before marking playback successful (which
  /// stands down auto-fallback, starts history saving and can trigger
  /// auto-download), verify the stream is not the ~23s MovieBox
  /// legacy-notice dummy: read the real <video> duration and compare
  /// with the title's expected runtime. Unknown duration (cross-origin
  /// embed) is treated as playable — conservative, no false rejects.

  /// Expected runtime for the dummy check: TMDB runtime when known,
  /// otherwise a conservative catalogue minimum (episode 20 min,
  /// movie 40 min). Only streams under 5 minutes can ever reject.
  int get _expectedRuntimeMinutes =>
      widget.movie.runtime ?? (widget.movie.mediaType == 'tv' ? 20 : 40);

  Future<void> _onPlaybackStarted() async {
    if (_playbackStarted) {
      _noteActualPlayback();
      return;
    }
    final serverIndex = _selectedServerIndex;
    final loadKey =
        '$_activeLoadToken|$serverIndex|${_progressSeason ?? 0}|${_progressEpisode ?? 0}';
    if (_playbackStartHandledKey == loadKey) return;
    _playbackStartHandledKey = loadKey;
    // Playback has started: stand the watchdog down now, before
    // the duration gate below (up to ~3s of retries). A dummy /
    // wrong-movie reject goes through auto-fallback, which arms
    // a fresh watchdog for the next server (Finding 44).
    _playbackStartInProgress = true;
    _loadWatchdogTimer?.cancel();

    if (!_isOfflineMode) {
      double? duration;
      for (var attempt = 0; attempt < 6; attempt++) {
        if (!mounted || _playbackStartHandledKey != loadKey) return;
        final pos = await _readVideoPosition();
        if (pos != null && pos.duration > 0) {
          duration = pos.duration;
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      if (!mounted || _playbackStartHandledKey != loadKey) return;
      if (_providerAdThisLoad && duration != null && duration <= 300) {
        // Short stream + provider preroll on screen = the ad,
        // not dummy/wrong movie. Provider-ad timer decides.
        _playbackStartHandledKey = null;
        _playbackStartInProgress = false;
        return;
      }
      if (duration != null &&
          MovieBoxService.isDummyDuration(
            durationSeconds: duration,
            expectedRuntimeMinutes: _expectedRuntimeMinutes,
          )) {
        _rejectDummyStream(duration);
        return;
      }
      if (duration != null &&
          TitleIdentityLogic.isExtremeDurationMismatch(
            expectedRuntimeMinutes: widget.movie.runtime,
            durationSeconds: duration,
            isTv: widget.movie.mediaType == 'tv',
          )) {
        _rejectWrongMovie(force: true);
        return;
      }
    }

    if (!mounted) return;
    _noteActualPlayback();
    _loadWatchdogTimer?.cancel();
    // Wrong-movie fix (2026-12-31): playback starting is NOT
    // proof of the right movie (heading can match while the
    // stream is another film), so it must not erase a per-title
    // failure ban. Bans expire on their own; score success
    // below still rewards a working server.
    // Phase 4: proven success on this phone. A start slower than
    // 8s also records slow, so a laggy-but-working server sinks
    // below a fast one without being treated as failed.
    final startMs = _serverLoadStartedAt == null
        ? null
        : DateTime.now().difference(_serverLoadStartedAt!).inMilliseconds;
    _recordServerScore(ServerScoreEvent.success, startMs: startMs);
    if (startMs != null && startMs > 8000) {
      _recordServerScore(ServerScoreEvent.slow, startMs: startMs);
    }
    if ((widget.autoDownloadOnPlay && !_autoDownloadDone) ||
        _pendingAutoDownload) {
      final currentKey = _selectedServerIndex >= 0 &&
              _selectedServerIndex < _currentServers.length
          ? (_currentServers[_selectedServerIndex].configId ??
              _currentServers[_selectedServerIndex].url)
          : null;
      final identityOk = !_pendingAutoDownload ||
          (_pendingDownloadServerKey == null ||
              _pendingDownloadServerKey == currentKey) &&
              _pendingDownloadSeason == _progressSeason &&
              _pendingDownloadEpisode == _progressEpisode;
      _autoDownloadDone = true;
      _pendingAutoDownload = false;
      if (identityOk) {
        final tokenAtStart = _activeLoadToken;
        final seasonAtStart = _progressSeason;
        final episodeAtStart = _progressEpisode;
        Future.delayed(const Duration(seconds: 2), () {
          if (mounted &&
              _activeLoadToken == tokenAtStart &&
              _progressSeason == seasonAtStart &&
              _progressEpisode == episodeAtStart) {
            _downloadPlayingStream();
          }
        });
      }
    }
    // Playback really started: the resume-fail streak is over,
    // and the next progress save records this server as the
    // last-played one with a clean streak.
    _resumeFailStreak = 0;
    _setAttemptState(serverIndex, PlaybackAttemptState.playing);
    if (_isHindiAudio &&
        serverIndex >= 0 &&
        serverIndex < _currentServers.length) {
      _verifiedHindiKeys.add(_serverKey(_currentServers[serverIndex]));
    }
    for (final attempt in _raceAttempts) {
      if (attempt.isVisible && !attempt.completer.isCompleted) {
        _raceWinnerDeclared = true;
        attempt.settled = true;
        attempt.timer?.cancel();
        attempt.completer.complete(attempt.index);
      }
    }
    _maybeApplyResumeSeek();
    _playbackStartInProgress = false;
    setState(() {
      _playbackStarted = true;
      _hasLoadedSuccessfully = true;
      _contentNotFound = false;
      _allMirrorsExhausted = false;
      _lastErrorReason = null;
      _isLoading = false;
    });
  }

  /// Provider preroll detected. JS already hid chip/clicked
  /// Skip/muted+seeked. Give ~8s: real movie playing = carry on,
  /// else leave this server (even if pinned) for the next one.
  void _onProviderAdDetected() {
    if (_isOfflineMode || _playingHold) return;
    _providerAdThisLoad = true;
    _adsBlockedThisLoad++;
    if (_providerAdTimer != null) return;
    final token = _activeLoadToken;
    _providerAdTimer = Timer(const Duration(seconds: 8), () async {
      _providerAdTimer = null;
      if (!mounted || token != _activeLoadToken) return;
      if (_playingHold || _isOfflineMode) return;
      final pos = await _readVideoPosition();
      if (!mounted || token != _activeLoadToken) return;
      if (_playingHold) return;
      if (pos != null && pos.duration > 300) {
        _playbackStartHandledKey = null;
        _onPlaybackStarted();
        return;
      }
      _recordServerScore(ServerScoreEvent.ads);
      _userPinnedServer = false;
      _handleAutoFallback(
        'Is server par provider ka ad aa raha hai, agla server try kar raha hoon.',
        allowWhenLoaded: true,
        rememberDays: 1,
      );
    });
  }

  /// The current server served the dummy notice instead of the title:
  /// evict it from the MovieBox cache, do not count playback as
  /// started, and fall back exactly like any other server failure
  /// (bounded attempts; a user-pinned server shows the error instead
  /// of auto-switching, same as other failures).
  void _rejectDummyStream(double durationSeconds) {
    if (_selectedServerIndex >= 0 &&
        _selectedServerIndex < _currentServers.length) {
      MovieBoxService.evictCachedStreamUrl(
        _currentServers[_selectedServerIndex].url,
      );
    }
    _playbackStarted = false;
    _playbackStartInProgress = false;
    _clearActualPlayback();
    _hasLoadedSuccessfully = false;
    _handleAutoFallback(
      'Server ne movie ki jagah ${durationSeconds.round()} second ka notice bheja, agla server try kar raha hoon.',
      allowWhenLoaded: true,
    );
  }

  /// The current server is playing a different title than the one
  /// opened (page heading names another movie, or the stream
  /// duration is wildly unlike this title's runtime). Treat it as
  /// a server failure: remembered for this title, auto-fallback to
  /// the next server; a user-pinned server shows the error instead
  /// of auto-switching, same as other failures.
  int _wrongMovieRejectedToken = -1;

  void _rejectWrongMovie({bool force = false}) {
    // Title/heading guess chalti movie ko switch nahi karega;
    // sirf definite saboot (extreme duration) ya user ka apna
    // 'ghalat movie' button (force) switch karega.
    if (!force && _playingHold) return;
    if (_wrongMovieRejectedToken == _activeLoadToken) return;
    _wrongMovieRejectedToken = _activeLoadToken;
    _playbackStarted = false;
    _playbackStartInProgress = false;
    _clearActualPlayback();
    _hasLoadedSuccessfully = false;
    // Wrong movie overrides a user pin: the user pinned a
    // server number, not a different film. Heavy score fail
    // (x3 + the fallback's own fail) sinks it in ranking, and
    // the 14-day per-title ban hides it for this title so it
    // cannot return as Server 1 on the next open.
    _userPinnedServer = false;
    _recordServerScore(ServerScoreEvent.fail);
    _recordServerScore(ServerScoreEvent.fail);
    _recordServerScore(ServerScoreEvent.fail);
    _handleAutoFallback(
      'Is server par ghalat movie chal rahi hai, agla server try kar raha hoon.',
      allowWhenLoaded: true,
      rememberDays: 14,
    );
  }

  /// Provider page itself says this title is still in cinemas
  /// and not streaming anywhere yet (Between 2 Families,
  /// 2027-01-01: Server 1 black, then "In cinemas now... not
  /// streaming anywhere yet", then a long Connecting chain).
  /// No server can play a title that is not online, so do not
  /// blame/ban the server (it should work once the title
  /// releases) and do not walk the whole backup pool: one more
  /// server may prove the title IS online somewhere, a second
  /// report ends the chain with a clear message.
  void _onNotStreamingYet() {
    if (_isOfflineMode || _playingHold) return;
    if (_notStreamingYetToken == _activeLoadToken) return;
    _notStreamingYetToken = _activeLoadToken;
    _notStreamingYetCount++;
    _playbackStartInProgress = false;
    _hasLoadedSuccessfully = false;
    const clearReason =
        'Ye movie abhi cinema mein hai, online streaming par '
        'nahi ayi. Kuch hafton baad dobara check karo.';
    if (!_autoSwitchingEnabled) {
      // Manual mode: dusra server khud nahi lagega, sirf saaf
      // message ayega. User chahe to khud server badal le.
      _loadWatchdogTimer?.cancel();
      if (mounted) {
        setState(() {
          _isLoading = false;
          _contentNotFound = true;
          _allMirrorsExhausted = true;
          _lastErrorReason = clearReason;
        });
      }
      return;
    }
    if (_notStreamingYetCount < 2 &&
        _selectedServerIndex >= 0 &&
        _selectedServerIndex < _currentServers.length) {
      String triedKey(StreamServer srv) => srv.configId ?? srv.url;
      _triedConfigIds.add(triedKey(_currentServers[_selectedServerIndex]));
      if (_automaticAttempts >= _raceConfig.maxParallel) {
      _showMovieUnavailable();
      return;
    }
    var nextIndex = -1;
      for (var step = 1; step <= _currentServers.length; step++) {
        final idx = (_selectedServerIndex + step) % _currentServers.length;
        if (!_triedConfigIds.contains(triedKey(_currentServers[idx]))) {
          nextIndex = idx;
          break;
        }
      }
      if (nextIndex >= 0) {
        _userPinnedServer = false;
        _fallbackAttempts++;
        _switchServer(nextIndex, auto: true);
        return;
      }
    }
    _loadWatchdogTimer?.cancel();
    // Clear the provider cinema page (its Try again / Discord
    // buttons are not StreamMax UI) under the message view.
    _webController.loadRequest(Uri.parse('about:blank')).catchError((_) {});
    if (mounted) {
      setState(() {
        _isLoading = false;
        _contentNotFound = true;
        _allMirrorsExhausted = true;
        _lastErrorReason = clearReason;
      });
    }
  }

  /// First open goes through widget.servers, not the resolver, so
  /// apply the same server-list honesty filter here before loading:
  /// remembered per-title failures and definite not-found embeds are
  /// hidden; numbers stay as ranked. Bounded and fail-open.
  Future<void> _filterInitialServersThenSetup() async {
    // Special initial selections (GOT Hindi, Money Heist Hindi)
    // must survive the re-ranking filter; a plain open should
    // start on the best confirmed server after filtering.
    // Always preserve the server the user actually chose (details
    // Server button / Play default): the honesty filter re-sorts,
    // and keeping index 0 silently played a different server than
    // the number tapped (2026-12-29).
    const preserveSelection = true;
    final selectedKey = _selectedServerIndex >= 0 &&
            _selectedServerIndex < _currentServers.length
        ? (_currentServers[_selectedServerIndex].configId ??
            _currentServers[_selectedServerIndex].url)
        : null;
    final hadGotPin = _currentServers.any(
        (s) => _isHindiWatchServer(s));
    final filterStartToken = _activeLoadToken;
    try {
      // Memory filter first (fast, no probes): if the probe pass
      // below times out, the list shown is this memory-filtered
      // pool (sheet still capped at 5), never the raw list with
      // known-failed servers back in it.
      final memoryFiltered =
          await StreamResolverService.filterServersForTitle(
        movie: widget.movie,
        servers: _currentServers,
        isTv: widget.movie.mediaType == 'tv',
        season: _progressSeason ?? widget.seasonNumber ?? 1,
        episode: _progressEpisode ?? widget.episodeNumber ?? 1,
        probeEmbeds: false,
        isHindiAudio: _isHindiAudio,
        episodeTitle: _progressEpisodeTitle ?? widget.episodeTitle,
      ).timeout(const Duration(seconds: 3),
          onTimeout: () => List<StreamServer>.from(_currentServers));
      // Speed (2026-12-29): do not hold the player hostage to the
      // embed probe pass. Start loading the tapped server from the
      // memory-filtered list now; probes finish in the background
      // and only remove definite-dead servers from the fallback
      // pool (ranked order preserved), so a slow Server 1 reaches
      // the 9s watchdog and
      // auto-switches instead of sitting on a blank loader until
      // the user reloads.
      // Finding 178: user switch/playback during the first await
      // makes this result stale; never overwrite their choice.
      if (_activeLoadToken != filterStartToken ||
          _userPinnedServer ||
          _playbackStarted ||
          _playbackStartInProgress) {
        return;
      }
      if (memoryFiltered.isNotEmpty && mounted) {
        setState(() {
          _currentServers = memoryFiltered;
          if (hadGotPin) {
            _ensureGotHindiServer(widget.seasonNumber ?? 1);
          }
          if (selectedKey != null) {
            final idx = _currentServers.indexWhere(
                (s) => (s.configId ?? s.url) == selectedKey);
            _selectedServerIndex = idx >= 0 ? idx : 0;
            // Resume server already known-failed for this title
            // and filtered out: that attempt is over, count it
            // so it does not get a fresh 20s next open.
            if (idx < 0 && selectedKey == widget.resumeServerConfigId) {
              _countResumeAttemptFailed(force: true);
            }
          }
        });
        _setupStreamingController();
      }
      final setupLoadToken = _activeLoadToken;
      // Abdul speed plan (2027-01-01): parallel availability
      // check jaldi shuru ho taake pehla playable foran mile.
      // Player pehle hi load ho raha hai; probe sirf 1200ms baad
      // background mein chalta hai, screen block nahi karta.
      // ANR guard: 700ms par probes WebView ke pehle load se
      // takra rahe thay (Wildwood hang); 1200ms par player ko
      // pehla frame mil jata hai, speed par farq nahi padta.
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      if (!mounted ||
          _activeLoadToken != setupLoadToken ||
          _playbackStarted ||
          _playbackStartInProgress ||
          // Hang guard (Abdul 2027-01-01): race chal raha ho to
          // availability probes band. Race khud hi asal playback
          // test hai; probes + 4 WebView ek sath TECNO par ANR
          // ka bojh ban sakte hain, faida koi nahi.
          _raceActive) {
        return;
      }
      final filtered = await StreamResolverService.filterServersForTitle(
        movie: widget.movie,
        servers: memoryFiltered,
        isTv: widget.movie.mediaType == 'tv',
        season: _progressSeason ?? widget.seasonNumber ?? 1,
        episode: _progressEpisode ?? widget.episodeNumber ?? 1,
        isHindiAudio: _isHindiAudio,
        episodeTitle: _progressEpisodeTitle ?? widget.episodeTitle,
      ).timeout(const Duration(seconds: 3),
          onTimeout: () => memoryFiltered);
      if (!mounted) return;
      // Playback already started (or its duration gate is running)
      // on the tapped server: never swap the pool under it. Same
      // when the user already switched/pinned a server or a
      // fallback already moved us: the probe result is stale for
      // the server now loading, and applying it would reset the
      // selection/header to a server that is not on screen.
      if (_playbackStarted ||
          _playbackStartInProgress ||
          _raceActive ||
          _allMirrorsExhausted ||
          // Manual mode: background probe selected server ko
          // khud nahi badlegi aur list bhi nahi hilegi.
          !_autoSwitchingEnabled) {
        return;
      }
      final currentKey = _selectedServerIndex >= 0 &&
              _selectedServerIndex < _currentServers.length
          ? (_currentServers[_selectedServerIndex].configId ??
              _currentServers[_selectedServerIndex].url)
          : null;
      if (_activeLoadToken != setupLoadToken ||
          _userPinnedServer ||
          _fallbackAttempts > 0 ||
          (selectedKey != null && currentKey != selectedKey)) {
        return;
      }
      if (filtered.isEmpty && _currentServers.isNotEmpty) {
        // Finding 113: every initial server was rejected/banned
        // for this title. Keeping the raw list here (the old
        // behaviour) auto-played the first rejected server;
        // empty shows the unavailable view instead.
        _loadWatchdogTimer?.cancel();
        setState(() {
          _currentServers = [];
          _selectedServerIndex = 0;
          _isLoading = false;
          _allMirrorsExhausted = true;
          _lastErrorReason =
              'Is title ke liye sab servers fail / wrong-title nikle. '
              'Thodi dair baad dobara try karo ya Providers se dekho.';
        });
      } else if (filtered.isNotEmpty) {
        var tappedRemoved = false;
        setState(() {
          _currentServers = filtered;
          if (hadGotPin) {
            _ensureGotHindiServer(widget.seasonNumber ?? 1);
          }
          if (preserveSelection && selectedKey != null) {
            final idx = _currentServers.indexWhere(
                (s) => (s.configId ?? s.url) == selectedKey);
            tappedRemoved = idx < 0;
            _selectedServerIndex = idx >= 0 ? idx : 0;
          } else if (_selectedServerIndex >= _currentServers.length) {
            _selectedServerIndex = 0;
          }
        });
        // Probe proved the tapped server dead for this title while
        // it is still loading: load the next ranked server NOW.
        // Swapping only the list/header left the dead server on
        // screen until the watchdog/manual reload (Abdul:
        // "Server 2 reload baghair nahi aata", 2026-12-29).
        if (tappedRemoved && _streamingSetupDone) {
          if (selectedKey == widget.resumeServerConfigId) {
            _countResumeAttemptFailed(force: true);
          }
          _switchServer(_selectedServerIndex, auto: true, force: true);
        } else if (_streamingSetupDone &&
            !_userPinnedServer &&
            _fallbackAttempts == 0 &&
            _watchdogCapSeconds < 60 &&
            filtered.isNotEmpty &&
            (filtered.first.configId ?? filtered.first.url) !=
                selectedKey) {
          // Speed plan: parallel check mein movie kisi aur server
          // par confirm mil gayi aur current server abhi fetching/
          // poster par bhi nahi gaya (cap 60 = fetching alive).
          // Loading mein time zaya kiye baghair confirm walay
          // server par foran switch karo.
          _switchServer(0, auto: true, force: true);
        }
      }
    } catch (_) {}
    if (mounted && !_streamingSetupDone) _setupStreamingController();
  }

  // Must match the scope filterServersForTitle checks with
  // (Finding 41): language mode + server-config version.
  String get _failureScope =>
      '${_isHindiAudio ? 'hi' : 'en'}|v${ServerConfigService.current.version}';

  void _rememberCurrentServerFailure({int days = 7}) {
    if (_isOfflineMode) return;
    if (_selectedServerIndex < 0 ||
        _selectedServerIndex >= _currentServers.length) {
      return;
    }
    // Finding 77: a failed NetMirror stream evicts its cache
    // entry immediately, so the next resolve fetches a fresh
    // signed URL instead of replaying the dead one. This runs
    // even when days <= 0 (pinned-server timeout is not
    // remembered as a failure, but the stale URL still goes).
    final current = _currentServers[_selectedServerIndex];
    if (current.configId == 'netmirror' ||
        (_netMirrorStreamUrl != null &&
            current.url == _netMirrorStreamUrl)) {
      NetMirrorService.evictCachedStreamByUrl(current.url);
      NetMirrorService.evictCachedStream(
        title: widget.movie.title,
        isTv: widget.movie.mediaType == 'tv',
        season: _progressSeason ?? widget.seasonNumber ?? 1,
        episode: _progressEpisode ?? widget.episodeNumber ?? 1,
        tmdbId: widget.movie.id,
        year: widget.movie.year,
      );
    }
    // days <= 0 means do not remember at all (a user-pinned
    // server that merely timed out: the network, not the server,
    // may be at fault, and the user chose this server). The local
    // score still notes it as slow, never as a definite fail.
    if (days <= 0) {
      _recordServerScore(ServerScoreEvent.slow);
      return;
    }
    _recordServerScore(ServerScoreEvent.fail);
    ServerFailureMemory.recordFailure(
      mediaType: widget.movie.mediaType == 'tv' ? 'tv' : 'movie',
      tmdbId: widget.movie.id,
      season: _progressSeason ?? widget.seasonNumber ?? 1,
      episode: _progressEpisode ?? widget.episodeNumber ?? 1,
      configId: _currentServers[_selectedServerIndex].configId,
      days: days,
      scope: _failureScope,
    );
  }

  /// Phase 4: record this load's outcome in the phone-local
  /// server score (ranking + anonymous report queue). Heavy ads
  /// (>= 3 blocked ad navigations in one load) record once per
  /// load alongside the success/fail outcome.
  void _recordServerScore(ServerScoreEvent event, {int? startMs}) {
    if (_isOfflineMode) return;
    if (_selectedServerIndex < 0 ||
        _selectedServerIndex >= _currentServers.length) {
      return;
    }
    final configId = _currentServers[_selectedServerIndex].configId;
    ServerScoreService.record(
      configId: configId,
      hindi: _isHindiAudio,
      event: event,
      startMs: startMs,
    );
    if (_adsBlockedThisLoad >= 3 &&
        _adsScoreRecordedToken != _activeLoadToken) {
      _adsScoreRecordedToken = _activeLoadToken;
      ServerScoreService.record(
        configId: configId,
        hindi: _isHindiAudio,
        event: ServerScoreEvent.ads,
      );
    }
  }


  /// Connecting overlay must never become the movie: embed
  /// pages often never fire onPageFinished (ads/analytics keep
  /// loading) while the poster/video is already underneath the
  /// opaque black overlay, so every title sat on "Connecting
  /// to Server..." (Abdul 2026-12-31). Hide the overlay after
  /// 6s for this load; the watchdog/fallback keeps running and
  /// still switches a truly dead server.
  void _armConnectingOverlayTimeout() {
    _connectingOverlayTimer?.cancel();
    final token = _activeLoadToken;
    _connectingOverlayTimer = Timer(const Duration(seconds: 6), () {
      if (!mounted || token != _activeLoadToken) return;
      if (_playbackStarted || _allMirrorsExhausted || !_isLoading) return;
      _connectingDismissedToken = token;
      setState(() => _isLoading = false);
    });
  }

  void _onMainBridgeMessage(String msg) {
      if (!mounted) return;
      // Finding 80: the bridge is reachable from every page and
      // iframe in this WebView, so only the exact messages the
      // player itself sends are honoured, with bounded payloads.
      // Anything else (unknown verb, oversized text) is dropped.
      const knownExact = {
        'PLAYBACK_STARTED',
        'EMBED_CONTAINER_READY',
        'VIDEO_ELEMENT_READY',
        'CONTENT_NOT_FOUND',
        'ENTER_FULLSCREEN',
        'EXIT_FULLSCREEN',
        'PROVIDER_AD',
        'WRONG_MOVIE',
        'NOT_STREAMING_YET',
        'FETCHING_ALIVE',
      };
      final isLoadProgress = msg.startsWith('LOAD_PROGRESS:');
      final isStreamError = msg.startsWith('STREAM_ERROR:');
      final isPageTitle = msg.startsWith('PAGE_TITLE:');
      final isStreamTitle = msg.startsWith('STREAM_TITLE:');
      if (!knownExact.contains(msg) &&
          !isLoadProgress &&
          !isStreamError &&
          !isPageTitle &&
          !isStreamTitle) {
        return;
      }
      // Finding 202: stale old-page messages after a switch are
      // dropped until the new page starts.
      if (_bridgeAwaitingPageStart &&
          msg != 'ENTER_FULLSCREEN' &&
          msg != 'EXIT_FULLSCREEN') {
        return;
      }
      if (isStreamError && msg.length > 300) {
        msg = msg.substring(0, 300);
      }
      if ((isPageTitle || isStreamTitle) && msg.length > 600) {
        msg = msg.substring(0, 600);
      }
      if (isLoadProgress) {
        final level =
            int.tryParse(msg.substring('LOAD_PROGRESS:'.length)) ?? 0;
        _onLoadProgress(level);
      } else if (msg == 'FETCHING_ALIVE') {
        _setAttemptState(_selectedServerIndex, PlaybackAttemptState.fetching);
        _onFetchingAlive();
      } else if (msg == 'PROVIDER_AD') {
        _onProviderAdDetected();
      } else if (msg == 'PLAYBACK_STARTED') {
        _onPlaybackStarted();
      } else if (msg == 'VIDEO_ELEMENT_READY') {
        // Poster/controls on screen = server alive and video
        // loading, even if duration/buffering is invisible
        // (iframe or slow metadata). Earn the alive cap so
        // the watchdog does not switch at the moment the
        // video was about to play (Server 3 screenshot).
        _videoElementReady = true;
        _setAttemptState(
              _selectedServerIndex, PlaybackAttemptState.posterVisible);
        final aliveCap = ResumeServerLogic.capForVideoReady(
          isResumeServer: _isResumeServerLoading,
          resumeAttempt: widget.resumeAttempt,
        );
        if (aliveCap > _watchdogCapSeconds) {
          _watchdogCapSeconds = aliveCap;
        }
        if (_watchdogDeadlineSeconds < _watchdogCapSeconds) {
          _watchdogDeadlineSeconds = _watchdogCapSeconds.toDouble();
          _armWatchdogTimer();
        }
        setState(() {
          _hasLoadedSuccessfully = true;
          _isLoading = false;
        });
      } else if (msg == 'EMBED_CONTAINER_READY') {
        // Container ready is not playback: the watchdog
        // keeps running until PLAYBACK_STARTED, a switch,
        // or dispose. It is weak loading progress, so it
        // may push the deadline a little (capped), never
        // stand the watchdog down.
        _onLoadProgress(ResumeServerLogic.progressLoading);
        if (_watchdogDeadlineSeconds <
            ResumeServerLogic.containerReadyMinSeconds &&
            _watchdogCapSeconds >=
                ResumeServerLogic.containerReadyMinSeconds) {
          _watchdogDeadlineSeconds =
              ResumeServerLogic.containerReadyMinSeconds.toDouble();
          _armWatchdogTimer();
        }
        setState(() {
          _hasLoadedSuccessfully = true;
          _contentNotFound = false;
          _allMirrorsExhausted = false;
          _lastErrorReason = null;
          _isLoading = false;
        });
      } else if (msg == 'CONTENT_NOT_FOUND' || msg.startsWith('STREAM_ERROR:')) {
        final reason = msg.startsWith('STREAM_ERROR:')
            ? msg.substring('STREAM_ERROR:'.length)
            : 'Content not found on server';
        if (_isOfflineMode) {
          // Finding 90: offline has no next server. A decode /
          // HLS failure must show the error view with Retry,
          // even if page-finished already marked playback
          // started; the failover banner is hidden offline, so
          // the old contentNotFound-only branch left a black
          // screen with no explanation.
          _handleAutoFallback(reason, allowWhenLoaded: true);
        } else if (!_playbackStarted) {
          _handleAutoFallback(reason, allowWhenLoaded: true);
        } else if (reason.contains('sirf awaz')) {
          // Audio-only stream: treat as failure and move on, even
          // though playback technically started.
          _rememberCurrentServerFailure();
          _playbackStarted = false;
          _clearActualPlayback();
          _hasLoadedSuccessfully = false;
          _handleAutoFallback(reason, allowWhenLoaded: true);
        } else {
          _rememberCurrentServerFailure();
          setState(() {
            _contentNotFound = true;
            _lastErrorReason = reason;
          });
        }
      } else if (msg == 'NOT_STREAMING_YET') {
        _onNotStreamingYet();
      } else if (msg == 'WRONG_MOVIE') {
        // JS saw a clearly vertical long stream: short-form
        // content under a movie name, not this title.
        if (!_isOfflineMode) _rejectWrongMovie();
      } else if (msg.startsWith('STREAM_TITLE:')) {
        if (!_isOfflineMode) {
          String streamTitle;
          try {
            streamTitle = Uri.decodeComponent(
                msg.substring('STREAM_TITLE:'.length));
          } catch (_) {
            return;
          }
          // Stream's own name alone decides: a matching page
          // heading cannot outvote it (Inherit case).
          final verdict = TitleIdentityLogic.verdictForCandidates(
            widget.movie.title,
            streamTitle.split(' | '),
            alsoExpectedTitles: [
              widget.movie.originalTitle,
              _progressEpisodeTitle,
            ],
          );
          if (verdict == TitleVerdict.mismatch) {
            _rejectWrongMovie();
          }
        }
      } else if (msg.startsWith('PAGE_TITLE:')) {
        if (!_isOfflineMode) {
          // A crafted title can carry malformed % escapes;
          // decodeComponent would throw inside the bridge.
          String pageTitle;
          try {
            pageTitle =
                Uri.decodeComponent(msg.substring('PAGE_TITLE:'.length));
          } catch (_) {
            return;
          }
          final verdict = TitleIdentityLogic.verdictForCandidates(
            widget.movie.title,
            pageTitle.split(' | '),
            // Original/localized title and the episode's own
            // name are the same title, not a wrong movie
            // (Finding 41).
            alsoExpectedTitles: [
              widget.movie.originalTitle,
              _progressEpisodeTitle,
            ],
          );
          if (verdict == TitleVerdict.mismatch) {
            _rejectWrongMovie();
          }
        }
      } else if (msg == 'ENTER_FULLSCREEN' && !_isLandscape) {
          _setOrientation(true);
        } else if (msg == 'EXIT_FULLSCREEN' && _isLandscape) {
          _setOrientation(false);
        }
  }

  void _initPlayer() {
    // Finding 276: do NOT arm the 6s Connecting dismissal here.
    // Player creation can precede the actual stream load by more
    // than 6s on slow setup, which dismissed the overlay for
    // token 0 and left a blank screen when the load finally
    // started. The timer is armed in _loadActiveStream, when a
    // load actually begins; _isLoading starts true, so
    // Connecting still shows during setup.
    _webController = WebViewPlayerService.createController(
      onBridgeMessage: _onMainBridgeMessage,
    );

    if (_isOfflineMode) {
      _startOfflinePlayback();
    } else {
      _filterInitialServersThenSetup();
    }
  }

  Future<void> _startOfflinePlayback() async {
    // Finding 90: a retry after a decode failure must let the
    // next PLAYBACK_STARTED through the handled-key gate again.
    _playbackStarted = false;
    _playbackStartInProgress = false;
    _playbackStartHandledKey = null;
    _contentNotFound = false;
    final localPath = widget.localFilePath;
    if (localPath == null) {
      setState(() {
        _isLoading = false;
        _allMirrorsExhausted = true;
        _lastErrorReason = 'Offline file path missing.';
      });
      return;
    }

    final file = File(localPath);
    if (!file.existsSync()) {
      // Finding 85: downloaded file deleted behind our back.
      if (mounted) {
        setState(() {
          _isLoading = false;
          _allMirrorsExhausted = true;
          _lastErrorReason =
              'Downloaded file missing hai. Dobara download karke dekho.';
        });
      }
      return;
    }
    final isHls = localPath.toLowerCase().endsWith('.m3u8');
    String? streamUrl;
    String html;
    if (isHls) {
      // Downloaded HLS: serve the whole folder (playlist + segments) so
      // the player can fetch the playlist and every segment.
      streamUrl =
          await _webPlayerService.startOfflineHlsLoopback(file.parent);
      if (!mounted) {
        await _webPlayerService.stopOfflineLoopback();
        return;
      }
      if (streamUrl == null) {
        if (mounted) {
          setState(() {
            _isLoading = false;
            _allMirrorsExhausted = true;
            _lastErrorReason =
                'Offline playlist missing or empty. Please redownload.';
          });
        }
        return;
      }
      html = PlayerHtmlTemplates.buildOfflineHlsPlayerHtml(
        title: widget.movie.title,
        streamUrl: streamUrl,
      );
    } else {
      streamUrl = await _webPlayerService.startOfflineLoopback(file);
      if (!mounted) {
        await _webPlayerService.stopOfflineLoopback();
        return;
      }
      if (streamUrl == null) {
        if (mounted) {
          setState(() {
            _isLoading = false;
            _allMirrorsExhausted = true;
            _lastErrorReason =
                'Offline file missing or empty. Please redownload.';
          });
        }
        return;
      }
      html = PlayerHtmlTemplates.buildOfflinePlayerHtml(
        title: widget.movie.title,
        streamUrl: streamUrl,
      );
    }

    _webController.setNavigationDelegate(
      NavigationDelegate(
        // Finding 80: offline playback is loopback HTTP only.
        // Block file:/content: (and every non-http scheme except
        // about:blank/blob:) so a downloaded playlist or segment
        // can never navigate the WebView onto local files.
        onNavigationRequest: (NavigationRequest request) {
          final uri = Uri.tryParse(request.url.trim());
          final scheme = uri?.scheme.toLowerCase() ?? '';
          if (scheme == 'http' ||
              scheme == 'https' ||
              scheme == 'about' ||
              scheme == 'blob' ||
              scheme == 'data') {
            return NavigationDecision.navigate;
          }
          debugPrint(
              '[Player] Blocked offline navigation scheme: ${request.url}');
          return NavigationDecision.prevent;
        },
        onPageStarted: (_) {
          if (mounted) setState(() => _isLoading = false);
        },
        onPageFinished: (_) {
          if (mounted) {
            // Finding 90: page finished is not playback. The
            // offline template sends PLAYBACK_STARTED on the
            // video 'playing' event; marking started here hid
            // decode failures behind a black screen.
            setState(() {
              _isLoading = false;
              _hasLoadedSuccessfully = true;
            });
            _maybeApplyResumeSeek();
          }
        },
        onWebResourceError: (err) {
          if (err.isForMainFrame == true && mounted) {
            setState(() {
              _isLoading = false;
              _allMirrorsExhausted = true;
              _lastErrorReason = 'Offline playback error: ${err.description}';
            });
          }
        },
      ),
    );
    await _webController.loadHtmlString(
      html,
      baseUrl: streamUrl.substring(0, streamUrl.lastIndexOf('/') + 1),
    );
  }

  /// Best-effort capture of the stream URL the WebView is actually playing:
  /// the .m3u8 / .mp4 behind the current embed server. Embed players load
  /// their media inside the page, so the URL is not in the server list.
  /// Returns null when nothing can be read (e.g. the video lives inside a
  /// nested cross-origin iframe) — the caller then falls back to the
  /// server-based resolver.
  Future<String?> _capturePlayingStreamUrl() async {
    try {
      final raw = await _webController.runJavaScriptReturningResult(r'''
(function(){
  var found = [];
  var playerState = [];
  function abs(u){
    // Player state may hold a relative stream path (e.g. /range/.../
    // master.m3u8); Dart-side validation needs an absolute http URL.
    try { return new URL(u, location.href).href; } catch(e) { return u; }
  }
  function add(u){
    if(u && typeof u === 'string' && u.indexOf('blob:') !== 0) {
      u = abs(u);
      if(found.indexOf(u) === -1) found.push(u);
    }
  }
  function addPlayerState(u){
    if(u && typeof u === 'string' && u.indexOf('blob:') !== 0) {
      u = abs(u);
      if(playerState.indexOf(u) === -1) playerState.push(u);
    }
    add(u);
  }
  try {
    var vids = document.querySelectorAll('video');
    for (var j = 0; j < vids.length; j++) { add(vids[j].currentSrc); add(vids[j].src); }
  } catch(e) {}
  // HDPlay4u player state: after unsealing, the live stream URL sits in
  // __PA_PLAY__.streams[0].m3u8_url / item.video_url (verified shape
  // 2026-12-18). This is the exact Hindi stream being watched.
  try {
    var pa = window.__PA_PLAY__;
    if (pa && pa.streams && pa.streams[0]) addPlayerState(pa.streams[0].m3u8_url);
    if (pa && pa.item) addPlayerState(pa.item.video_url);
    var ps = window.__PA_SERIES__;
    if (ps) addPlayerState(ps.hls);
  } catch(e) {}
  try {
    var entries = performance.getEntriesByType('resource') || [];
    for (var i = 0; i < entries.length; i++) {
      var n = entries[i].name || '';
      var ln = n.toLowerCase();
      if (ln.indexOf('.m3u8') !== -1 || ln.indexOf('.mp4') !== -1 ||
          ln.indexOf('playlist') !== -1 || ln.indexOf('/hls/') !== -1 ||
          ln.indexOf('manifest') !== -1) add(n);
    }
  } catch(e) {}
  // Priority: the player-state stream (the master playlist the player
  // itself loaded, carrying the Hindi audio rendition), then any
  // master-named playlist, then the first non-audio playlist. Never
  // simply take the last fetched playlist: hls.js also fetches the
  // video variant and the separate Hindi audio playlist, and either
  // one alone downloads video-only or audio-only.
  // Bare .ts segments are useless alone: they cannot rebuild the playlist.
  function isHls(u){
    return (u.indexOf('.m3u8') !== -1 || u.indexOf('playlist') !== -1 ||
        u.indexOf('/hls/') !== -1 || u.indexOf('manifest') !== -1 ||
        u.indexOf('/range/') !== -1) &&
        u.indexOf('.ts') === -1 && u.indexOf('.vtt') === -1;
  }
  function pathOf(url){ return url.split('#')[0].split('?')[0].toLowerCase(); }
  for (var p = 0; p < playerState.length; p++) {
    if (isHls(pathOf(playerState[p]))) return playerState[p];
  }
  var hls = null, master = null, mp4 = null;
  for (var k = 0; k < found.length; k++) {
    var u = pathOf(found[k]);
    if (isHls(u)) {
      var audioOnly = u.indexOf('audio') !== -1 || u.indexOf('/hin/') !== -1 ||
          u.indexOf('hindi') !== -1 || u.indexOf('.aac') !== -1;
      if (!hls && !audioOnly) hls = found[k];
      if (u.indexOf('master') !== -1) master = found[k];
    }
    else if (u.indexOf('.mp4') !== -1) { if (!mp4) mp4 = found[k]; }
  }
  return master || hls || mp4 || '';
})()
''');
      // Android WebView returns JS string results JSON-encoded, i.e.
      // wrapped in quotes: "\"https://...\"". Strip them (same as
      // _readVideoPosition) or every captured URL looks invalid.
      var url = raw?.toString().trim() ?? '';
      if (url.length >= 2 && url.startsWith('"') && url.endsWith('"')) {
        try {
          url = jsonDecode(url) as String;
        } catch (_) {
          url = url.substring(1, url.length - 1);
        }
      }
      url = url.trim();
      if (url.isEmpty) return null;
      return DownloadService.isValidHttpUrl(url) ? url : null;
    } catch (e) {
      debugPrint('[PlayerScreen] Stream capture failed: $e');
      return null;
    }
  }

  /// The HDPlay4u Hindi stream lives on a /range/<token>.css playlist
  /// URL on a separate host; that host expects the player page as
  /// Referer/Origin, like the browser XHR that plays it. Carry it in
  /// the download URL's #referer= suffix, which DownloadService splits
  /// back out into headers.
  /// Finding 99: shared helper (movie.dart) — configId
  /// hdhub4u/play4u or any Hindi watch host (hdplay4u.tv,
  /// hdplay4u.net, playdrive.vip, hdstream4u.com, play4u.org).
  /// The old two-string URL check missed the current .net host,
  /// so switch+auto-download never ran for it.
  bool _isHindiWatchServer(StreamServer server) =>
      isHindiWatchServer(server);

  bool get _currentIsHindiWatchServer =>
      _selectedServerIndex >= 0 &&
      _selectedServerIndex < _currentServers.length &&
      _isHindiWatchServer(_currentServers[_selectedServerIndex]);

  /// Visible server cap (Abdul fixed lineup 2026-12-31): Hindi
  /// sirf 3, English sirf 2 server sheet/download sheet/banner
  /// mein dikhte hain. Full pool [_currentServers] mein backup
  /// auto-fallback ke liye rehta hai. Active backup server extra
  /// row mein "Backup Server" label ke sath dikhta hai, visible
  /// number kabhi nahi leta.
  int get _visibleServerCap =>
      ServerConfig.visibleCount(hindi: _isHindiAudio);

  List<int> get _visibleServerIndices {
    final indices = <int>[];
    for (var i = 0;
        i < _currentServers.length && indices.length < _visibleServerCap;
        i++) {
      indices.add(i);
    }
    // Finding 240: backup server (pool index 5+) select ho to
    // wo extra slot mein aaye, Server 5 ki jagah na le. Pehle
    // aakhri slot badal jata tha, is liye asal Server 5 sheet
    // se ghayab ho jata tha aur user wapas us par ja hi nahi
    // sakta tha. Normal numbering 1-5 hi hai; extra row sirf tab
    // dikhti hai jab backup/GOT pin select ho, aur us ka label
    // har jagah "Backup Server" hai (serverDisplayName /
    // serverShortLabel) — "Server 6" kabhi nahi.
    void addExtra(int idx) {
      if (idx < 0 || idx >= _currentServers.length) return;
      if (indices.contains(idx)) return;
      indices.add(idx);
    }

    addExtra(_selectedServerIndex);
    if (widget.movie.id == 1399) {
      addExtra(_currentServers.indexWhere(
          (s) => _isHindiWatchServer(s)));
    }
    return indices;
  }

  List<StreamServer> get _visibleServers =>
      [for (final i in _visibleServerIndices) _currentServers[i]];

  int get _visibleSelectedIndex {
    final idx = _visibleServerIndices.indexOf(_selectedServerIndex);
    return idx < 0 ? 0 : idx;
  }

  void _openServerSheet() {
    final indices = _manualServerIndices();
    final selectedPos = indices.indexOf(_selectedServerIndex);
    _visibleSelectedNotifier.value = selectedPos < 0 ? 0 : selectedPos;
    showServerSelectionSheet(
      context: context,
      alreadyCapped: true,
      visibleCap: 10,
      servers: [for (final i in indices) _currentServers[i]],
      selectedIndex: selectedPos < 0 ? 0 : selectedPos,
      selectedListenable: _visibleSelectedNotifier,
      // Sheet keys are row positions in the passed list.
      stateLabels: {
        for (var pos = 0; pos < indices.length; pos++)
          pos: _manualStateLabel(indices[pos]),
      },
      hindiFlagIndices: {
        for (var pos = 0; pos < indices.length; pos++)
          if (_isVerifiedHindiServer(indices[pos])) pos,
      },
      onSelectServer: (visibleIdx) {
        if (visibleIdx >= 0 && visibleIdx < indices.length) {
          _switchServer(indices[visibleIdx]);
        }
      },
      // Sab se neeche wala button. Sirf ye dabane par app khud
      // server check karke chalne wala lagayegi.
      onAutoSwitching: _startAutoSwitching,
    );
  }

  String _withStreamReferer(String url) {
    if (url.contains('/range/') && !url.contains('#referer=')) {
      // Referer is the watch page's own origin (finding 99: the
      // current host may be hdplay4u.net, not only .tv/play4u).
      final watchHost = _currentIsHindiWatchServer
          ? Uri.tryParse(_currentServers[_selectedServerIndex].url)
                  ?.host
                  .toLowerCase() ??
              ''
          : '';
      final host =
          watchHost.isEmpty ? 'https://hdplay4u.tv/' : 'https://$watchHost/';
      return '$url#referer=$host';
    }
    return url;
  }

  /// Downloads the stream that is playing right now (captured live
  /// HLS), with Hindi audio preference for GOT. Used by the detail
  /// screen's one-tap Hindi download.
  Future<void> _downloadPlayingStream() async {
    // Finding 184: identity snapshot; switch during capture cancels.
    final captureToken = _activeLoadToken;
    final captureSeason = _progressSeason;
    final captureEpisode = _progressEpisode;
    final captureServerKey = _selectedServerIndex >= 0 &&
            _selectedServerIndex < _currentServers.length
        ? (_currentServers[_selectedServerIndex].configId ??
            _currentServers[_selectedServerIndex].url)
        : null;
    bool captureStillCurrent() {
      final key = _selectedServerIndex >= 0 &&
              _selectedServerIndex < _currentServers.length
          ? (_currentServers[_selectedServerIndex].configId ??
              _currentServers[_selectedServerIndex].url)
          : null;
      return _activeLoadToken == captureToken &&
          _progressSeason == captureSeason &&
          _progressEpisode == captureEpisode &&
          key == captureServerKey;
    }

    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      const SnackBar(
        content: Text('Hindi episode download shuru ho raha hai...'),
        backgroundColor: Color(0xFF131720),
        duration: Duration(seconds: 3),
      ),
    );
    String? captured;
    for (var attempt = 0; attempt < 4 && captured == null; attempt++) {
      if (!captureStillCurrent()) return;
      captured = await _capturePlayingStreamUrl();
      if (captured == null) {
        await Future.delayed(const Duration(seconds: 2));
      }
    }
    if (!mounted || !captureStillCurrent()) return;
    if (captured == null) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
              'Stream pakad me nahi aayi — episode thoda chalne do, phir download dabao.'),
          backgroundColor: Color(0xFFE50914),
          duration: Duration(seconds: 4),
        ),
      );
      return;
    }
    final isTv = widget.movie.mediaType == 'tv';
    final result = await DownloadService().startDownload(
      widget.movie,
      downloadUrl: _withStreamReferer(captured),
      season: isTv ? (captureSeason ?? widget.seasonNumber ?? 1) : null,
      episode: isTv
          ? (captureEpisode ??
              _currentEpisodeNumber ??
              widget.episodeNumber ??
              1)
          : null,
      episodeTitle: _currentEpisodeTitle ?? widget.episodeTitle,
      isHindiAudio: _isHindiAudio ||
          widget.movie.id == 1399 ||
          _currentIsHindiWatchServer,
    );
    if (!mounted) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(result.isOk
            ? 'Download shuru ho gaya — My Downloads me dekho.'
            : result.message),
        backgroundColor:
            result.isOk ? const Color(0xFF131720) : const Color(0xFFE50914),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  /// Casts the currently playing stream to a Chromecast / Android TV.
  /// Only direct .m3u8/.mp4 streams can be cast; embed/iframe servers
  /// whose video cannot be reached show a clear "nahi play hogi"
  /// message instead of failing silently.
  // Finding 123: shared across player screens.
  static bool _castingActive = false;
  // Finding 133: live selection for an open server sheet.
  final ValueNotifier<int> _visibleSelectedNotifier = ValueNotifier<int>(0);
  bool get _isCasting => _castingActive;
  set _isCasting(bool v) => _castingActive = v;

  Future<void> _castToTv() async {
    final messenger = ScaffoldMessenger.of(context);
    if (_isCasting) {
      try {
        const channel = MethodChannel('com.waiz.streammax/cast');
        await channel.invokeMethod<bool>('stop');
      } catch (_) {}
      if (mounted) setState(() => _isCasting = false);
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Cast band kar diya'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    messenger.showSnackBar(
      const SnackBar(
        content: Text('TV ke liye stream check ho raha hai...'),
        duration: Duration(seconds: 2),
      ),
    );
    final url = await _capturePlayingStreamUrl();
    if (!mounted) return;
    final lower = (url ?? '').split('?').first.toLowerCase();
    final isDirect = lower.endsWith('.m3u8') || lower.endsWith('.mp4');
    if (url == null || !isDirect) {
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF131720),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          icon: const Icon(Icons.cast_rounded,
              color: Color(0xFFE50914), size: 36),
          title: const Text(
            'Ye TV par play nahi hogi',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
          ),
          content: const Text(
            'Is server ki video seedhi cast nahi ho sakti. '
            'Koi doosra server select karke phir cast karo, '
            'ya Profile se screen mirror kar lo.',
            style: TextStyle(color: Color(0xFF9EA3AE), height: 1.4),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Theek hai',
                  style: TextStyle(color: Color(0xFFE50914))),
            ),
          ],
        ),
      );
      return;
    }
    try {
      const channel = MethodChannel('com.waiz.streammax/cast');
      // Timeout backstop (finding 53): even if a native cast
      // callback is ever missed, this call cannot hang forever.
      final result = await channel.invokeMethod<String>('cast', {
        'url': url,
        'title': widget.movie.title,
        'poster': widget.movie.posterUrl ?? '',
        'contentType':
            lower.endsWith('.m3u8') ? 'application/x-mpegURL' : 'video/mp4',
        'positionMs': (_lastKnownPositionSeconds * 1000).round(),
      }).timeout(const Duration(seconds: 120));
      if (!mounted) return;
      if (result == 'playing') {
        setState(() => _isCasting = true);
        _webController.runJavaScript(
          "document.querySelectorAll('video').forEach(function(v){try{v.pause();}catch(e){}});",
        ).catchError((_) {});
        _saveProgressNow(force: true);
      }
      messenger.showSnackBar(
        SnackBar(
          content: Text(result == 'playing'
              ? 'TV par play ho raha hai'
              : result == 'error:cancelled'
                  ? 'Cast cancel kar diya'
                  : 'Cast nahi ho saka. TV aur phone ek hi Wi-Fi par hon, ya doosra server try karo.'),
          duration: const Duration(seconds: 3),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Cast nahi ho saka. TV aur phone ek hi Wi-Fi par hon.'),
          duration: Duration(seconds: 3),
        ),
      );
    }
  }

  /// Game of Thrones (1399): the HDHub4u Hindi Watch page for this
  /// season sits in the Change Server list alongside the English
  /// embeds, so Hindi full episodes are one switch away. Appended,
  /// never the default; skipped when already present (provider entry).
  void _ensureGotHindiServer(int season) {
    if (widget.movie.id != 1399) return;
    if (!ServerConfigService.isVisible('hdhub4u')) return;
    if (_currentServers.any((s) =>
        _isHindiWatchServer(s))) return;
    final s = season.clamp(1, 8).toString().padLeft(2, '0');
    _currentServers = [
      ..._currentServers,
      StreamServer(
        id: 9002,
        name: 'Hindi — HDHub4u Watch (Season $season Full)',
        quality: 'Hindi',
        url: 'https://hdplay4u.tv/series/tt0944947/s-$s',
        configId: 'hdhub4u',
      ),
    ];
  }

  /// Downloads the episode currently playing, from the server it is playing
  /// on. Opens the server picker with the playing server marked; picking it
  /// first tries to capture the live stream URL from the WebView (that is
  /// what the user asked for: download what is playing), then falls back
  /// to the server-based resolver. Picking another server downloads from
  /// that one; Auto keeps the old MovieBox / providers fallback.
  Future<void> _downloadCurrentServer() async {
    if (_isOfflineMode || _currentServers.isEmpty) return;
    final currentIndex = _selectedServerIndex;
    final visibleIndices = _visibleServerIndices;
    await showDownloadServerSheet(
      context: context,
      servers: [for (final i in visibleIndices) _currentServers[i]],
      visibleCap: _visibleServerCap,
      currentServerIndex: _visibleSelectedIndex,
      extraRowTitle: widget.movie.id == 1399
          ? 'Hindi — All Seasons Full Episodes'
          : null,
      extraRowSubtitle:
          'HDHub4u se Season 1-8 Hindi download / watch, ek hi jagah',
      watchOnlyDownloadsDirectly: true,
      onExtraRowTap: widget.movie.id == 1399
          ? () {
              _prepareForPush();
              // VoidCallback: returning the push future is a
              // compile error (build break at 20f4fbd).
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => ProviderSearchScreen(
                    initialQuery: widget.movie.title,
                    movie: widget.movie,
                    initialProvider: 'hdhub4u',
                  ),
                ),
              );
            }
          : null,
      onSelectServer: (server, visibleIndex) async {
        if (!mounted) return;
        // Sheet index is into the capped visible list; map back
        // to the full-pool index (-1 stays Auto).
        final index = visibleIndex < 0
            ? -1
            : (visibleIndex < visibleIndices.length
                ? visibleIndices[visibleIndex]
                : visibleIndex);
        // Hindi Watch server tapped while another server is playing:
        // there is no live Hindi stream to capture yet. Switch to the
        // Hindi server and auto-download once playback starts.
        if (server != null &&
            index != currentIndex &&
            _isHindiWatchServer(server)) {
          _switchServer(index);
          _armPendingAutoDownload();
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                  'Hindi server chal raha hai — download khud shuru ho jayega.'),
              backgroundColor: Color(0xFF131720),
              duration: Duration(seconds: 4),
            ),
          );
          return;
        }
        final messenger = ScaffoldMessenger.of(context);
        final isTv = widget.movie.mediaType == 'tv';
        final season = isTv ? (widget.seasonNumber ?? 1) : null;
        final episode = isTv
            ? (_currentEpisodeNumber ?? widget.episodeNumber ?? 1)
            : null;
        final epTitle = _currentEpisodeTitle ?? widget.episodeTitle;
        messenger.showSnackBar(
          const SnackBar(
            behavior: SnackBarBehavior.floating,
            backgroundColor: Color(0xF0131720),
            margin: EdgeInsets.symmetric(horizontal: 40, vertical: 20),
            content: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Color(0xFFE50914)),
                ),
                SizedBox(width: 10),
                Text(
                  'Resolving download...',
                  style: TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w600),
                ),
              ],
            ),
            duration: Duration(seconds: 2),
          ),
        );
        DownloadResult result;
        if (server == null) {
          result = await DownloadService().startDownload(
            widget.movie,
            season: season,
            episode: episode,
            episodeTitle: epTitle,
          );
        } else if (index == currentIndex) {
          String? captured;
          for (var attempt = 0; attempt < 4 && captured == null; attempt++) {
            captured = await _capturePlayingStreamUrl();
            if (captured == null) {
              await Future.delayed(const Duration(seconds: 2));
            }
          }
          if (captured != null) {
            result = await DownloadService().startDownload(
              widget.movie,
              downloadUrl: _withStreamReferer(captured),
              season: season,
              episode: episode,
              episodeTitle: epTitle,
              // The HDHub4u Watch stream carries Hindi audio; make the
              // HLS downloader pick the Hindi rendition for GOT.
              isHindiAudio: _isHindiAudio ||
          widget.movie.id == 1399 ||
          _currentIsHindiWatchServer,
            );
          } else {
            result = await DownloadService().startDownloadFromServer(
              widget.movie,
              server,
              season: season,
              episode: episode,
              episodeTitle: epTitle,
              isHindiAudio: _isHindiAudio,
            );
          }
        } else {
          result = await DownloadService().startDownloadFromServer(
            widget.movie,
            server,
            season: season,
            episode: episode,
            episodeTitle: epTitle,
            isHindiAudio: _isHindiAudio,
          );
        }
        if (!mounted) return;
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            backgroundColor: result.isOk
                ? const Color(0xFF131720)
                : const Color(0xFFE50914),
            margin: const EdgeInsets.symmetric(horizontal: 32, vertical: 20),
            content: Text(
              result.message,
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600),
            ),
            duration: const Duration(seconds: 4),
          ),
        );
      },
    );
  }

  /// Arm the progress-aware watchdog for a fresh load.
  /// Deadline starts at the no-progress limit (dead server
  /// switches early); _onLoadProgress pushes it toward the
  /// cap as buffering proves the server is alive; at expiry
  /// _onWatchdogFired re-checks the video before switching,
  /// so a video about to play is never cut off by the clock.
  void _startWatchdogTimer() {
    _watchdogStartedAt = DateTime.now();
    _bestLoadProgressLevel = ResumeServerLogic.progressNone;
    _nearPlayGraceUsed = false;
    _videoElementReady = false;
    _watchdogCapSeconds = ResumeServerLogic.watchdogSeconds(
      isResumeServer: _isResumeServerLoading,
      resumeAttempt: widget.resumeAttempt,
    );
    _watchdogDeadlineSeconds = ResumeServerLogic.noProgressSeconds(
      isResumeServer: _isResumeServerLoading,
      resumeAttempt: widget.resumeAttempt,
    ).toDouble();
    _armWatchdogTimer();
  }

  double get _watchdogElapsedSeconds {
    final started = _watchdogStartedAt;
    if (started == null) return 0;
    return DateTime.now().difference(started).inMilliseconds / 1000.0;
  }

  void _armWatchdogTimer() {
    _loadWatchdogTimer?.cancel();
    final loadToken = _activeLoadToken;
    final remaining = _watchdogDeadlineSeconds - _watchdogElapsedSeconds;
    _loadWatchdogTimer = Timer(
      Duration(milliseconds: remaining <= 0 ? 0 : (remaining * 1000).round()),
      () => _onWatchdogFired(loadToken),
    );
  }

  /// Buffering/metadata progress from the page monitor.
  /// Pushes the deadline out (capped); repeated reports from
  /// a growing buffer keep earning time, a stalled one does
  /// not, so total wait stays bounded by the cap + one
  /// near-play grace.
  void _onLoadProgress(int level) {
    if (!mounted || _playbackStarted || _isOfflineMode) return;
    if (_watchdogStartedAt == null) return;
    if (level > _bestLoadProgressLevel) _bestLoadProgressLevel = level;
    final next = ResumeServerLogic.extendedDeadlineSeconds(
      currentDeadlineSeconds: _watchdogDeadlineSeconds,
      elapsedSeconds: _watchdogElapsedSeconds,
      level: level,
      capSeconds: _watchdogCapSeconds,
    );
    if (next > _watchdogDeadlineSeconds) {
      _watchdogDeadlineSeconds = next;
      _armWatchdogTimer();
    }
  }

  /// Abdul 2027-01-01: "FETCHING, ONE MOMENT..." / poster /
  /// loading progress dikh raha hai to server zinda hai, usi
  /// par ruko. Movie chalne wali ho to watchdog server change
  /// na kare. Har fetching report deadline aage badhati hai,
  /// lekin absolute cap 60s hai taake infinite hang na ho.
  /// Black screen / retry-error / wrong movie / provider ad
  /// jaisi definite fail par foran next server (purane raste).
  void _onFetchingAlive() {
    if (!mounted || _playbackStarted || _isOfflineMode) return;
    if (_watchdogStartedAt == null) return;
    const fetchingCapSeconds = 60;
    if (_watchdogCapSeconds < fetchingCapSeconds) {
      _watchdogCapSeconds = fetchingCapSeconds;
    }
    final extended = _watchdogElapsedSeconds + 15;
    final next =
        extended > fetchingCapSeconds ? fetchingCapSeconds.toDouble() : extended;
    if (next > _watchdogDeadlineSeconds) {
      _watchdogDeadlineSeconds = next;
      _armWatchdogTimer();
    }
    if (_isLoading) {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _onWatchdogFired(int loadToken) async {
    if (!mounted || loadToken != _activeLoadToken) return;
    if (_playingHold) return;
    if (_activeUsesIframeWrapper && _hasLoadedSuccessfully) {
      // Iframe-wrapper server: playback inside the cross-origin
      // frame is invisible to the monitor, so no
      // PLAYBACK_STARTED is coming. The wrapper loaded; leave
      // the server alone (user can switch manually).
      return;
    }
    if (_playbackStartInProgress) {
      // Start gate still reading duration: re-check shortly
      // instead of a fresh full watchdog (which doubled the
      // wait) or leaving this load with no watchdog at all.
      _watchdogDeadlineSeconds = _watchdogElapsedSeconds + 2;
      _armWatchdogTimer();
      return;
    }
    // Before switching, look at the video itself: the clock
    // alone must not cut off a video that is playing or
    // about to play (Abdul: "jaisi video chalne wali hoti
    // hai server change ho jata hai").
    final pos = await _readVideoPosition(timeoutSeconds: 1);
    if (!mounted || loadToken != _activeLoadToken) return;
    if (_playingHold) return;
    if (pos != null && !pos.paused && !pos.ended && pos.position > 0.25) {
      _noteActualPlayback();
      // Actually playing; the bridge message was just late.
      _playbackStartHandledKey = null;
      _onPlaybackStarted();
      return;
    }
    final nearPlay = pos != null &&
        (pos.duration > 240 || pos.duration == 0) &&
        (pos.readyState >= 3 || pos.bufferedAhead >= 1.5);
    if (nearPlay && !_nearPlayGraceUsed) {
      // Buffered / canplay: give it one short grace to
      // actually start instead of switching now and making
      // the user wait through the next server's load too.
      _nearPlayGraceUsed = true;
      _watchdogDeadlineSeconds = _watchdogElapsedSeconds +
          ResumeServerLogic.nearPlayGraceSeconds;
      _armWatchdogTimer();
      return;
    }
    final loading = pos != null &&
        (pos.duration > 240 || pos.duration == 0) &&
        (pos.readyState >= 1 || pos.bufferedAhead > 0);
    if (loading && _watchdogElapsedSeconds < _watchdogCapSeconds) {
      // Metadata/buffering arrived after the last progress
      // report: extend to the cap, no further.
      _onLoadProgress(ResumeServerLogic.progressLoading);
      if (_watchdogDeadlineSeconds > _watchdogElapsedSeconds) return;
    }
    if ((_videoElementReady || loading) && !_nearPlayGraceUsed) {
      // Alive video at the deadline (poster/controls/metadata
      // present, just slow to start on this network): one
      // alive grace instead of switching to a fresh load
      // that restarts the whole wait.
      _nearPlayGraceUsed = true;
      _watchdogDeadlineSeconds = _watchdogElapsedSeconds +
          ResumeServerLogic.aliveGraceSeconds;
      _armWatchdogTimer();
      return;
    }
    // Playback-started watchdog: page-finished / container
    // ready do not cancel it, only real playback does. A
    // plain timeout is NOT remembered as a per-title ban at
    // all now: on slow 4G every server timed out in turn,
    // each earned a 1-day ban for that episode, and the
    // Hindi pool emptied episode by episode until Stream
    // Unavailable (FROM S1E1, 2026-12-31). Score still notes
    // it slow; definite failures keep their 7-14d bans.
    _handleAutoFallback(
      'Server jawab nahi de raha, agla server try kar raha hoon.',
      allowWhenLoaded: true,
      rememberDays: 0,
    );
  }

  /// Server-side redirects (HTTP 302) bypass onNavigationRequest
  /// on Android, so a provider can land the main frame on a
  /// WhatsApp/betting ad page even though that host is blocked
  /// for clicks (Between 2 Families, 2027-01-01). Detect the
  /// landed URL itself and fall back at once instead of
  /// marking the ad page loaded and waiting out the watchdog.
  bool _handleAdEscapeUrl(String url) {
    if (_isOfflineMode || _playingHold) return false;
    if (url == 'about:blank' || url.startsWith('blob:')) return false;
    if (!AdBlockerService.isExplicitlyBlockedUrl(url)) return false;
    if (_adEscapeHandledToken == _activeLoadToken) return true;
    _adEscapeHandledToken = _activeLoadToken;
    _adsBlockedThisLoad++;
    // webview_flutter 4.14.1 has no stopLoading(); loading
    // about:blank clears the landed ad page before fallback
    // loads the next server (same pattern as dispose()).
    _webController.loadRequest(Uri.parse('about:blank')).catchError((_) {});
    _handleAutoFallback(
      'Provider ad page aa gaya, agla server try kar raha hoon.',
      allowWhenLoaded: true,
    );
    return true;
  }

  String _serverKey(StreamServer server) => server.configId ?? server.url;

  void _setAttemptState(int index, PlaybackAttemptState state) {
    if (index < 0 || index >= _currentServers.length) return;
    _attemptStates[_serverKey(_currentServers[index])] = state;
  }

  PlaybackAttemptState _attemptStateFor(int index) {
    if (index < 0 || index >= _currentServers.length) {
      return PlaybackAttemptState.idle;
    }
    return _attemptStates[_serverKey(_currentServers[index])] ??
        PlaybackAttemptState.idle;
  }

  String _manualStateLabel(int index) {
    switch (_attemptStateFor(index)) {
      case PlaybackAttemptState.playing:
        return 'Working';
      case PlaybackAttemptState.fetching:
      case PlaybackAttemptState.posterVisible:
      case PlaybackAttemptState.buffering:
        return 'Slow';
      case PlaybackAttemptState.failed:
      case PlaybackAttemptState.timeout:
        return 'Failed';
      case PlaybackAttemptState.idle:
        return _currentServers[index].status == 'slow'
            ? 'Slow'
            : 'Unverified';
    }
  }

  bool _isVerifiedHindiServer(int index) {
    if (index < 0 || index >= _currentServers.length) return false;
    final server = _currentServers[index];
    if (_verifiedHindiKeys.contains(_serverKey(server))) return true;
    // Known Hindi-only sources: availability-gated Hindi
    // providers, never a generic embed that merely loaded.
    return const {'play4u', 'hdhub4u', 'netmirror'}
        .contains(server.configId);
  }

  /// Manual sheet order: Working first, then Slow, then
  /// Unverified, Failed last; ranked order inside each group.
  /// At most 10 rows, selected server always included.
  List<int> _manualServerIndices() {
    final pool = <int>[
      for (var i = 0; i < _currentServers.length && i < 10; i++) i,
    ];
    if (_selectedServerIndex >= 0 &&
        _selectedServerIndex < _currentServers.length &&
        !pool.contains(_selectedServerIndex)) {
      pool.add(_selectedServerIndex);
    }
    int group(int index) {
      switch (_manualStateLabel(index)) {
        case 'Working':
          return 0;
        case 'Slow':
          return 1;
        case 'Unverified':
          return 2;
        default:
          return 3;
      }
    }

    pool.sort((a, b) {
      final byGroup = group(a).compareTo(group(b));
      return byGroup != 0 ? byGroup : a.compareTo(b);
    });
    if (pool.length > 10) {
      final capped = pool.take(10).toList();
      if (!capped.contains(_selectedServerIndex) &&
          pool.contains(_selectedServerIndex)) {
        capped[9] = _selectedServerIndex;
      }
      return capped;
    }
    return pool;
  }

  // User ne khud 'Auto Switching' dabaya: ab app max 10 wali
  // list check karegi (4-4 ke batch mein race) aur pehla asal
  // chalne wala server lagayegi. Chalti movie par ye kuch
  // nahi karega.
  void _startAutoSwitching() {
    if (_isOfflineMode || _currentServers.isEmpty || _playingHold) return;
    _autoSwitchingEnabled = true;
    _changeServerPromptTimer?.cancel();
    _fallbackAttempts = 0;
    _triedConfigIds.clear();
    _notStreamingYetCount = 0;
    _contentNotFound = false;
    _allMirrorsExhausted = false;
    _lastErrorReason = null;
    _playbackStarted = false;
    _playbackStartInProgress = false;
    _playbackStartHandledKey = null;
    _clearActualPlayback();
    _autoSwitchQueue = _manualServerIndices()
        .where((i) => i != _selectedServerIndex)
        .toList();
    if (mounted) setState(() => _isLoading = true);
    _startServerRace(startIndex: _selectedServerIndex);
  }

  void _showMovieUnavailable() {
    _loadWatchdogTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _isLoading = false;
      _contentNotFound = true;
      _allMirrorsExhausted = true;
      _lastErrorReason =
          'This movie is not available on our servers right now. '
          "If it's a newly released movie, please try again later.";
    });
  }

  void _cancelRace({bool keepWinner = false}) {
    _raceGeneration++;
    _raceActive = false;
    _raceCoordinator?.cancelAll();
    _raceCoordinator = null;
    for (final attempt in _raceAttempts) {
      attempt.timer?.cancel();
      if (!keepWinner || attempt.controller != _webController) {
        attempt.controller
            .loadRequest(Uri.parse('about:blank'))
            .catchError((_) {});
      }
    }
    _raceAttempts.clear();
  }

  void _failRaceAttempt(
    _RaceAttempt attempt,
    PlaybackAttemptState state,
    String reason,
  ) {
    if (attempt.settled) return;
    // Visible server asal mein chal raha ho to race timeout /
    // hidden error usay blank/switch nahi karega.
    if (attempt.isVisible && _playingHold) return;
    attempt.settled = true;
    attempt.timer?.cancel();
    attempt.controller
        .loadRequest(Uri.parse('about:blank'))
        .catchError((_) {});
    _setAttemptState(attempt.index, state);
    final server = _currentServers[attempt.index];
    ServerScoreService.record(
      configId: server.configId,
      hindi: _isHindiAudio,
      event: state == PlaybackAttemptState.timeout
          ? ServerScoreEvent.timeout
          : ServerScoreEvent.fail,
    );
    if (!attempt.completer.isCompleted) {
      attempt.completer.completeError(StateError(reason));
    }
    // Hang guard: settled hidden attempt ka 1x1 WebView build
    // se foran hatao taake platform view dispose ho, race ke
    // aakhir tak zinda na rahe.
    if (mounted) setState(() {});
  }

  void _armRaceAttemptTimer(_RaceAttempt attempt, Duration duration) {
    attempt.timer?.cancel();
    final generation = _raceGeneration;
    attempt.timer = Timer(duration, () {
      if (!mounted || generation != _raceGeneration || attempt.settled) {
        return;
      }
      // Fetching/poster/buffering already earned their grace
      // in the deadline that just expired; no actual playback
      // by then is a timeout, not a premature failure.
      _failRaceAttempt(
        attempt,
        PlaybackAttemptState.timeout,
        'Server timeout: ${_attemptStateFor(attempt.index).name}',
      );
    });
  }

  void _onRaceBridge(_RaceAttempt attempt, String msg) {
    if (!mounted || attempt.settled || !_raceActive) return;
    if (msg == 'FETCHING_ALIVE') {
      _setAttemptState(attempt.index, PlaybackAttemptState.fetching);
      _armRaceAttemptTimer(attempt, _raceConfig.fetchingGrace);
    } else if (msg == 'VIDEO_ELEMENT_READY') {
      // Poster/controls: alive, NOT confirmed playable.
      _setAttemptState(attempt.index, PlaybackAttemptState.posterVisible);
      _armRaceAttemptTimer(attempt, _raceConfig.posterGrace);
    } else if (msg.startsWith('LOAD_PROGRESS:')) {
      _setAttemptState(attempt.index, PlaybackAttemptState.buffering);
      _armRaceAttemptTimer(attempt, _raceConfig.bufferingGrace);
    } else if (msg == 'PLAYBACK_STARTED') {
      _confirmRacePlayback(attempt);
    } else if (msg == 'CONTENT_NOT_FOUND' ||
        msg.startsWith('STREAM_ERROR:') ||
        msg == 'WRONG_MOVIE' ||
        msg == 'PROVIDER_AD') {
      _failRaceAttempt(
        attempt,
        PlaybackAttemptState.failed,
        msg,
      );
    } else if (msg == 'NOT_STREAMING_YET') {
      _failRaceAttempt(
        attempt,
        PlaybackAttemptState.failed,
        msg,
      );
    }
  }

  Future<void> _confirmRacePlayback(_RaceAttempt attempt) async {
    // Actual playback only: progress must have advanced.
    // A poster, embed shell or PLAYBACK_STARTED with no
    // progress never wins the race.
    for (var i = 0; i < 4; i++) {
      if (attempt.settled || !_raceActive) return;
      try {
        final raw = await attempt.controller.runJavaScriptReturningResult(
          "(function(){var vs=document.querySelectorAll('video');"
          "for(var i=0;i<vs.length;i++){var v=vs[i];"
          "if(!v.paused&&v.currentTime>0.25&&v.videoWidth>0)"
          "return v.currentTime+'|'+(v.duration||0);}"
          "return '';})()",
        );
        final text = raw.toString().replaceAll('"', '');
        final parts = text.split('|');
        final position = parts.isEmpty ? 0.0 : double.tryParse(parts[0]) ?? 0;
        if (position > 0.25) {
          if (attempt.settled) return;
          attempt.settled = true;
          attempt.timer?.cancel();
          _setAttemptState(attempt.index, PlaybackAttemptState.playing);
          _raceWinnerDeclared = true;
          if (!attempt.completer.isCompleted) {
            attempt.completer.complete(attempt.index);
          }
          return;
        }
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    _setAttemptState(attempt.index, PlaybackAttemptState.buffering);
    _armRaceAttemptTimer(attempt, _raceConfig.bufferingGrace);
  }

  void _attachRaceDelegate(_RaceAttempt attempt) {
    attempt.controller.setNavigationDelegate(
      NavigationDelegate(
        onPageStarted: (url) {
          if (!mounted || url == 'about:blank' || attempt.settled) return;
          if (AdBlockerService.isExplicitlyBlockedUrl(url)) {
            _failRaceAttempt(
                attempt, PlaybackAttemptState.failed, 'Provider ad page');
          }
        },
        onPageFinished: (url) {
          if (!mounted || url == 'about:blank' || attempt.settled) return;
          if (AdBlockerService.isExplicitlyBlockedUrl(url)) {
            _failRaceAttempt(
                attempt, PlaybackAttemptState.failed, 'Provider ad page');
            return;
          }
          // Hang guard: hidden race attempt par poori ad-block
          // script nahi. Us ki cleanup scan + MutationObserver
          // teeno hidden pages par ek sath main thread ko bojh
          // deti thi. Hidden page user ko dikhti hi nahi aur
          // navigation delegate escapes pehle hi rokta hai, is
          // liye sirf popup/dialog lock kaafi hai. Winner bante
          // hi poori ad script lagti hai (swap path).
          attempt.controller
              .runJavaScript(
                "try{window.open=function(){return null};"
                "window.alert=function(){};"
                "window.confirm=function(){return false};"
                "window.prompt=function(){return null};}catch(e){}",
              )
              .catchError((_) {});
          _injectVideoMonitor(controller: attempt.controller, raceMuted: true);
        },
        onWebResourceError: (error) {
          if (error.isForMainFrame == true && !attempt.settled) {
            _failRaceAttempt(attempt, PlaybackAttemptState.failed,
                'Connection error (${error.description})');
          }
        },
        onHttpError: (error) {
          final code = error.response?.statusCode ?? 0;
          if (code >= 400 && !attempt.settled) {
            _failRaceAttempt(attempt, PlaybackAttemptState.failed,
                'Server returned HTTP $code');
          }
        },
        onNavigationRequest: (request) {
          final scheme =
              Uri.tryParse(request.url.trim())?.scheme.toLowerCase() ?? '';
          if (scheme == 'file' || scheme == 'content') {
            return NavigationDecision.prevent;
          }
          final serverUrl = _currentServers[attempt.index].url;
          if (AdBlockerService.isProviderDownloadPageUrl(
                  request.url, serverUrl) ||
              AdBlockerService.isHomepageEscapeUrl(request.url, serverUrl)) {
            return NavigationDecision.prevent;
          }
          if (!request.isMainFrame) {
            return AdBlockerService.isSafeSubframeUrl(request.url)
                ? NavigationDecision.navigate
                : NavigationDecision.prevent;
          }
          return AdBlockerService.isTrustedNavigationUrl(request.url)
              ? NavigationDecision.navigate
              : NavigationDecision.prevent;
        },
      ),
    );
  }

  void _loadRaceAttempt(_RaceAttempt attempt) {
    final url = _currentServers[attempt.index].url;
    final kind = StreamResolverService.detectMediaKind(url);
    if (kind == StreamMediaKind.invalid) {
      _failRaceAttempt(
          attempt, PlaybackAttemptState.failed, 'Invalid stream URL');
      return;
    }
    if (kind == StreamMediaKind.hls) {
      var streamUrl = url;
      var referer = 'https://net52.cc/';
      if (url.contains('#referer=')) {
        final parts = url.split('#referer=');
        streamUrl = parts[0];
        referer = parts[1];
        if (!referer.endsWith('/')) referer = '$referer/';
      }
      attempt.controller.loadHtmlString(
        PlayerHtmlTemplates.buildHlsPlayerHtml(
          m3u8Url: streamUrl,
          preferHindi: _isHindiAudio,
          referer: referer,
        ),
        baseUrl: referer,
      );
    } else if (kind == StreamMediaKind.mp4) {
      var streamUrl = url;
      var referer = 'https://videodownloader.site/';
      if (url.contains('#referer=')) {
        final parts = url.split('#referer=');
        streamUrl = parts[0];
        referer = parts[1];
        if (!referer.endsWith('/')) referer = '$referer/';
      }
      attempt.controller.loadHtmlString(
        PlayerHtmlTemplates.buildDirectMp4PlayerHtml(
          mp4Url: streamUrl,
          label: _isHindiAudio ? 'Direct Hindi HD' : 'Direct HD Stream',
        ),
        baseUrl: referer,
      );
    } else if (AdBlockerService.needsIframeWrapper(url)) {
      attempt.controller.loadHtmlString(
        AdBlockerService.buildIframeWrapperHtml(url),
        baseUrl: AdBlockerService.iframeWrapperBaseUrl,
      );
    } else {
      final uri = Uri.tryParse(url);
      if (uri == null) {
        _failRaceAttempt(
            attempt, PlaybackAttemptState.failed, 'Malformed mirror URL');
        return;
      }
      attempt.controller.loadRequest(uri);
    }
  }

  /// Smart parallel race: first 4 candidates start together.
  /// The selected/resume server is the visible attempt; the
  /// next 3 load muted and hidden. First actual playback
  /// wins and losers are cancelled immediately.
  Future<void> _startServerRace({required int startIndex}) async {
    if (_isOfflineMode || _currentServers.isEmpty) return;
    if (!_autoSwitchingEnabled) {
      // Manual mode (default): sirf chuna hua ek server load
      // hoga. Koi hidden race, koi khud switch nahi. Ads
      // blocking pehle jaisi chalegi.
      _cancelRace();
      _selectedServerIndex =
          startIndex.clamp(0, _currentServers.length - 1).toInt();
      _serverLoadStartedAt = DateTime.now();
      _attachMainDelegate(_webController);
      _startWatchdogTimer();
      _loadActiveStream(_currentServers[_selectedServerIndex].url);
      return;
    }
    _clearActualPlayback();
    _cancelRace();
    final generation = _raceGeneration;
    // Auto Switching sirf max 10 wali list check karega:
    // pehle current server, phir queue walay baqi server.
    final order = <int>[
      if (startIndex >= 0 && startIndex < _currentServers.length) startIndex,
      for (final i in _autoSwitchQueue)
        if (i != startIndex && i >= 0 && i < _currentServers.length) i,
    ];
    final candidates = order.take(_raceConfig.maxParallel).toList();
    _automaticAttempts = candidates.length;
    _raceActive = true;
    _raceWinnerDeclared = false;
    _selectedServerIndex = candidates.first;
    _serverLoadStartedAt = DateTime.now();
    _triedConfigIds
      ..clear()
      ..addAll(candidates.map((i) => _serverKey(_currentServers[i])));

    final attempts = <_RaceAttempt>[];
    for (var slot = 0; slot < candidates.length; slot++) {
      final index = candidates[slot];
      late final _RaceAttempt attempt;
      final controller = slot == 0
          ? _webController
          : WebViewPlayerService.createController(
              onBridgeMessage: (msg) {
                // After a hidden winner is swapped in, its
                // bridge becomes the main player bridge.
                if (!_raceActive && attempt.controller == _webController) {
                  _onMainBridgeMessage(msg);
                } else {
                  _onRaceBridge(attempt, msg);
                }
              },
            );
      attempt = _RaceAttempt(
        index: index,
        controller: controller,
        completer: Completer<int>(),
        startedAt: DateTime.now(),
        isVisible: slot == 0,
        slot: slot,
      );
      attempts.add(attempt);
      _setAttemptState(index, PlaybackAttemptState.fetching);
    }
    _raceAttempts
      ..clear()
      ..addAll(attempts);
    if (mounted) setState(() {});

    final coordinator = PlaybackRaceCoordinator<int>(config: _raceConfig);
    _raceCoordinator = coordinator;
    _startWatchdogTimer();
    final winner = await coordinator.race([
      for (final attempt in attempts)
        (token) {
          token.onCancel(() {
            attempt.timer?.cancel();
            if (!attempt.settled &&
                !_raceWinnerDeclared &&
                generation == _raceGeneration) {
              _failRaceAttempt(
                  attempt, PlaybackAttemptState.timeout, 'Attempt timeout');
            } else if (attempt.controller != _webController) {
              attempt.controller
                  .loadRequest(Uri.parse('about:blank'))
                  .catchError((_) {});
            }
          });
          if (attempt.isVisible) {
            attempt.started = true;
            _loadActiveStream(_currentServers[attempt.index].url);
            return attempt.completer.future;
          }
          // Hang guard (Abdul: app hung nahi honi chahiye):
          // visible server foran, hidden attempts 350ms ke
          // waqfay se. Chaaron WebView ek hi frame mein load
          // hon to TECNO par ANR risk hai; waqfa itna chhota
          // hai ke race ki speed par farq nahi padta, aur koi
          // attempt fail ho jaye to agla hidden waqfa khatam
          // kiye baghair foran shuru ho jata hai.
          return () async {
            final waitUntil = DateTime.now()
                .add(Duration(milliseconds: 350 * attempt.slot));
            while (DateTime.now().isBefore(waitUntil)) {
              if (token.isCancelled ||
                  generation != _raceGeneration ||
                  attempt.settled ||
                  _raceWinnerDeclared) {
                return attempt.completer.future;
              }
              if (attempts.any((a) => a.settled)) break;
              await Future<void>.delayed(
                  const Duration(milliseconds: 100));
            }
            if (token.isCancelled ||
                generation != _raceGeneration ||
                attempt.settled ||
                _raceWinnerDeclared ||
                !mounted) {
              return attempt.completer.future;
            }
            attempt.started = true;
            // Hidden 1x1 WebView abhi build hoga, pehle nahi:
            // platform view creation bhi waqfay se hoti hai.
            setState(() {});
            _attachRaceDelegate(attempt);
            _armRaceAttemptTimer(attempt, _raceConfig.blackScreenTimeout);
            _loadRaceAttempt(attempt);
            return attempt.completer.future;
          }();
        },
    ]);
    if (!mounted || generation != _raceGeneration) return;
    _raceActive = false;
    _raceCoordinator = null;
    if (winner == null) {
      _cancelRace();
      // Pehle 4 na chalein to baqi list ka agla batch check
      // karo, kul max 10 server. Sab fail hon tab unavailable.
      final tried = candidates.toSet();
      _autoSwitchQueue =
          _autoSwitchQueue.where((i) => !tried.contains(i)).toList();
      if (_autoSwitchQueue.isNotEmpty && !_playingHold) {
        final next = _autoSwitchQueue.first;
        _autoSwitchQueue = _autoSwitchQueue.skip(1).toList();
        _startServerRace(startIndex: next);
        return;
      }
      _autoSwitchingEnabled = false;
      _showMovieUnavailable();
      return;
    }
    final winningAttempt =
        attempts.firstWhere((a) => a.index == winner, orElse: () => attempts.first);
    // Cancel/dispose every loser at once: no duplicate audio,
    // no background provider pages eating network.
    for (final attempt in attempts) {
      attempt.timer?.cancel();
      if (attempt != winningAttempt) {
        attempt.controller
            .loadRequest(Uri.parse('about:blank'))
            .catchError((_) {});
      }
    }
    _raceAttempts.clear();
    if (!winningAttempt.isVisible && _playingHold) {
      // Visible movie pehle hi chal rahi hai; hidden winner ke
      // liye chalti movie switch nahi hogi.
      winningAttempt.controller
          .loadRequest(Uri.parse('about:blank'))
          .catchError((_) {});
      if (mounted) setState(() {});
      return;
    }
    if (winningAttempt.isVisible) {
      _autoSwitchingEnabled = false;
      _autoSwitchQueue = [];
      if (mounted) setState(() {});
      return;
    }
    _autoSwitchingEnabled = false;
    _autoSwitchQueue = [];
    // Hidden winner becomes the visible player without a
    // reload, so its proven playback position is preserved.
    final oldController = _webController;
    setState(() {
      _webController = winningAttempt.controller;
      _selectedServerIndex = winningAttempt.index;
      _isLoading = false;
      _allMirrorsExhausted = false;
      _contentNotFound = false;
      _lastErrorReason = null;
    });
    _visibleSelectedNotifier.value = _visibleSelectedIndex;
    _attachMainDelegate(_webController);
    // Winner hidden tha, us par sirf halki script thi. Poori
    // ad script lazmi lage, is liye duplicate-injection guard
    // reset karo warna 3s window mein script skip ho sakti hai.
    _lastAdInjectToken = -1;
    _lastAdInjectAt = null;
    _serverLoadStartedAt = winningAttempt.startedAt;
    _activeStreamCleanUrl =
        _currentServers[winningAttempt.index].url.split('#').first.trim();
    oldController.loadRequest(Uri.parse('about:blank')).catchError((_) {});
    _webController
        .runJavaScript(
          "window.__smRaceMuted=false;"
          "document.querySelectorAll('video').forEach(function(v){"
          "try{v.muted=false;v.volume=1;}catch(e){}});",
        )
        .catchError((_) {});
    _injectAdBlocker();
    _injectVideoMonitor();
    _playbackStartHandledKey = null;
    _onPlaybackStarted();
  }

  void _attachMainDelegate(WebViewController controller) {
    controller.setNavigationDelegate(
      NavigationDelegate(
        onPageStarted: (url) {
          if (!mounted || url == 'about:blank') return;
          if (_handleAdEscapeUrl(url)) return;
          _bridgeAwaitingPageStart = false;
          if (!_playbackStarted &&
              !_hasLoadedSuccessfully &&
              _connectingDismissedToken != _activeLoadToken) {
            setState(() => _isLoading = true);
          }
          _injectAdBlocker();
        },
        onPageFinished: (url) {
          if (!mounted || url == 'about:blank') return;
          if (_handleAdEscapeUrl(url)) return;
          // Page finished is not playback either: watchdog stays
          // armed until PLAYBACK_STARTED / switch / dispose.
          setState(() {
            _isLoading = false;
            _hasLoadedSuccessfully = true;
            _contentNotFound = false;
            _lastErrorReason = null;
          });
          _injectAdBlocker();
          _injectVideoMonitor();
        },
        onHttpError: (HttpResponseError error) {
          if (!mounted) return;
          final code = error.response?.statusCode ?? 0;
          final reqUri = error.request?.uri;
          final activeUri = _activeStreamCleanUrl != null
              ? Uri.tryParse(_activeStreamCleanUrl!)
              : null;
          final isPrimaryRequest = reqUri == null ||
              (activeUri != null &&
                  reqUri.host == activeUri.host &&
                  reqUri.path == activeUri.path);
          if (isPrimaryRequest && code >= 400 && !_playbackStarted) {
            // Page-finished ke baad bhi HTTP error aye to hang
            // nahi: agla server khud lagega (2026-12-31).
            _handleAutoFallback('Server returned HTTP $code',
                allowWhenLoaded: true);
          }
        },
        onWebResourceError: (WebResourceError error) {
          if (!mounted) return;
          if (error.isForMainFrame == true && !_playbackStarted) {
            _handleAutoFallback('Connection error (${error.description})',
                allowWhenLoaded: true);
          }
        },
        onNavigationRequest: (NavigationRequest request) {
          // Finding 80: file:/content: never navigate, main frame
          // or subframe (the ad-blocker scheme checks below also
          // reject them; this guard is explicit and first).
          final navScheme =
              Uri.tryParse(request.url.trim())?.scheme.toLowerCase() ?? '';
          if (navScheme == 'file' || navScheme == 'content') {
            debugPrint(
                '[Player] Blocked local-file navigation: ${request.url}');
            return NavigationDecision.prevent;
          }
          // Provider download button/page (Abdul screenshot
          // 2027-01-01, Ramayana Hindi Server 1 download-arrow
          // -> VENUS/Moon direct download): never leave the
          // movie for it, main frame or subframe. Just prevent;
          // no fallback, the playing/loading movie stays, and
          // StreamMax's own Download feature is unaffected.
          if (AdBlockerService.isProviderDownloadPageUrl(
              request.url, _activeStreamCleanUrl)) {
            debugPrint(
                '[AdBlocker] Blocked provider download page: ${request.url}');
            return NavigationDecision.prevent;
          }
          // Navigation lock (round 4): a provider logo/home link
          // must never replace the embed with its homepage
          // (APIPlayer screenshot 2026-12-29), main frame or iframe.
          if (AdBlockerService.isHomepageEscapeUrl(
              request.url, _activeStreamCleanUrl)) {
            debugPrint(
                '[AdBlocker] Blocked provider homepage escape: ${request.url}');
            _adsBlockedThisLoad++;
            return NavigationDecision.prevent;
          }
          if (!request.isMainFrame) {
            if (!AdBlockerService.isSafeSubframeUrl(request.url)) {
              debugPrint('[AdBlocker] Blocked ad/unsafe subframe: ${request.url}');
              _adsBlockedThisLoad++;
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          }

          if (!AdBlockerService.isTrustedNavigationUrl(request.url)) {
            debugPrint('[AdBlocker] Blocked untrusted redirect: ${request.url}');
            _adsBlockedThisLoad++;
            return NavigationDecision.prevent;
          }

          if (AdBlockerService.isDirectDownloadUrl(request.url)) {
            DownloadService().startDownload(
              widget.movie,
              downloadUrl: request.url,
              season: widget.movie.mediaType == 'tv'
                  ? (widget.seasonNumber ?? 1)
                  : null,
              episode: widget.movie.mediaType == 'tv'
                  ? (widget.episodeNumber ?? 1)
                  : null,
              episodeTitle: widget.episodeTitle,
            );
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    'Download captured for "${widget.movie.title}"! Saving to Downloads tab.',
                  ),
                  backgroundColor: const Color(0xFFE50914),
                  duration: const Duration(seconds: 3),
                ),
              );
            }
            // The download is captured above; do not also navigate
            // the player away to the raw file (an in-page download
            // prompt must never replace the playing movie). Direct
            // MP4/HLS servers load through _loadActiveStream's HTML
            // templates, never through this navigation path.
            return NavigationDecision.prevent;
          }
          return NavigationDecision.navigate;
        },
      ),
    );

  }

  void _setupStreamingController() {
    if (_streamingSetupDone) return;
    _streamingSetupDone = true;
    _serverLoadStartedAt = DateTime.now();
    _adsBlockedThisLoad = 0;
    _providerAdThisLoad = false;
    _contentNotFound = false;
    _allMirrorsExhausted = false;
    _playbackStarted = false;
    _playbackStartInProgress = false;
    _hasLoadedSuccessfully = false;
    _lastErrorReason = null;

    if (_currentServers.isEmpty) {
      setState(() {
        _isLoading = false;
        _allMirrorsExhausted = true;
        _lastErrorReason = 'No playable streaming servers found for this title.';
      });
      return;
    }

    _startWatchdogTimer();

    _attachMainDelegate(_webController);
    _startServerRace(startIndex: _selectedServerIndex);
  }

  void _injectAdBlocker() {
    final now = DateTime.now();
    final last = _lastAdInjectAt;
    if (_lastAdInjectToken == _activeLoadToken &&
        last != null &&
        now.difference(last) < const Duration(seconds: 3)) {
      return;
    }
    _lastAdInjectToken = _activeLoadToken;
    _lastAdInjectAt = now;
    _webController
        .runJavaScript(
          AdBlockerService.buildAdBlockScript(preferHindiAudio: _isHindiAudio),
        )
        .catchError((_) {});
  }

  void _injectVideoMonitor(
      {WebViewController? controller, bool raceMuted = false}) {
    (controller ?? _webController).runJavaScript('''
      window.__smRaceMuted = ${raceMuted ? 'true' : 'false'};
      try {
        (function() {
        // Fresh load: progress memory resets so the new
        // server reports its own buffering from zero.
        window.__smProgressLevel = 0;
        window.__smProgressAhead = 0;
        window.__smVideoReadySent = false;
        if (window.__smMonitor) return;
        window.__smMonitor = true;
        function kickstart() {
          var v = (function(){var vs=document.querySelectorAll('video');var best=null,bestScore=-1;for(var i=0;i<vs.length;i++){var cand=vs[i];var r=cand.getBoundingClientRect?cand.getBoundingClientRect():{width:0,height:0};var score=(r.width*r.height)+(isFinite(cand.duration)?cand.duration:0)*1000+(!cand.paused?1e9:0);if(score>bestScore){bestScore=score;best=cand;}}return best;})();
          if (v && v.paused && v.currentTime === 0) {
            v.muted = !!window.__smRaceMuted;
            v.volume = 1;
            v.play().catch(function() {
              v.muted = true;
              v.play().then(function() {
                // Autoplay needed mute to start; turn sound back on
                // as soon as playback is running.
                setTimeout(function() {
                  if (!window.__smRaceMuted) v.muted = false;
                  v.volume = 1;
                }, 600);
              }).catch(function(){});
            });
          }
          var btn = document.querySelector('.jw-display-icon-container, .vjs-big-play-button, button[aria-label="Play"], .play-icon, svg.lucide-play');
          if (btn) { try { btn.click(); } catch(e) {} }
        }
        setTimeout(kickstart, 1000);
        setTimeout(kickstart, 2200);

        function monitorPlay() {
          // FETCHING / getting-ready page = server alive and
          // working (Abdul 2027-01-01): report it (throttled)
          // so Dart holds this server instead of switching at
          // the moment the movie was about to play.
          try {
            var nowMs = Date.now();
            if (window.StreamMaxBridge &&
                nowMs - (window.__smFetchingSentAt || 0) > 3000 &&
                document.body) {
              var txt = (document.body.textContent || '')
                  .substring(0, ${raceMuted ? 8000 : 20000}).toLowerCase();
              if (txt.indexOf('fetching, one moment') !== -1 ||
                  txt.indexOf('fetching one moment') !== -1 ||
                  txt.indexOf('getting things ready') !== -1 ||
                  txt.indexOf('fetching...') !== -1 ||
                  txt.indexOf('fetching…') !== -1) {
                window.__smFetchingSentAt = nowMs;
                window.StreamMaxBridge.postMessage('FETCHING_ALIVE');
              }
            }
          } catch(e4) {}
          var videos = document.querySelectorAll('video');
          for (var i = 0; i < videos.length; i++) {
            var v = videos[i];
            if (!v._smTracked) {
              v._smTracked = true;
              v.addEventListener('playing', function() {
                // Ek baar wala signal drop ho jaye to app ko
                // playing pata hi nahi chalta tha aur watchdog
                // chalti movie switch kar deta tha. Ab throttled
                // repeat hai; Dart pehle confirm par hold laga
                // kar baaki repeats ignore kar deta hai.
                var nowMs2 = Date.now();
                if (window.StreamMaxBridge &&
                    nowMs2 - (v._smStartedSentAt || 0) > 2000) {
                  v._smStartedSentAt = nowMs2;
                  window.StreamMaxBridge.postMessage('PLAYBACK_STARTED');
                }
              });
            }
            // Audio-only / frozen-picture stream: clock advances but
            // there is no video frame at all (videoWidth 0) for over
            // 12 seconds. Report it as a server failure so the app
            // auto-falls-back instead of leaving a poster + voice.
            if (!v.paused && v.currentTime > 1 && v.videoWidth === 0) {
              if (!v._smAudioOnlySince) v._smAudioOnlySince = Date.now();
              if (Date.now() - v._smAudioOnlySince > 12000 &&
                  !v._smAudioOnlyReported) {
                v._smAudioOnlyReported = true;
                if (window.StreamMaxBridge) {
                  window.StreamMaxBridge.postMessage(
                      'STREAM_ERROR:Is server par sirf awaz aa rahi hai, tasveer nahi. Agla server try kar raha hoon.');
                }
              }
            } else if (v.videoWidth > 0) {
              v._smAudioOnlySince = 0;
            }
            // Wrong-movie: clearly vertical long stream =
            // short-form/reel content under a movie name
            // (Diary of Victoria under Inherit, 2026-12-31).
            // Feature films/episodes are landscape; 4:3 old
            // films are wider than tall and never fire.
            if (!v.paused && v.currentTime > 2 &&
                v.videoWidth > 0 && v.videoHeight > v.videoWidth * 1.2 &&
                (!v.duration || v.duration > 300) &&
                !v._smWrongMovieSent) {
              v._smWrongMovieSent = true;
              if (window.StreamMaxBridge) {
                window.StreamMaxBridge.postMessage('WRONG_MOVIE');
              }
            }
            // Visible video element = alive (poster/controls),
            // even before duration metadata arrives.
            if (!window.__smVideoReadySent && window.StreamMaxBridge) {
              var vr = v.getBoundingClientRect ? v.getBoundingClientRect() : {width:0,height:0};
              if (vr.width >= 200 && vr.height >= 100) {
                window.__smVideoReadySent = true;
                window.StreamMaxBridge.postMessage('VIDEO_ELEMENT_READY');
              }
            }
            // Load progress for the watchdog: metadata known /
            // buffering = level 1, canplay or >=2s buffered
            // ahead = level 2 (near-play). Only a real title
            // counts (duration > 240s), never a short ad.
            // Report on level rise, and again when the buffer
            // grows by >=2s, so a steadily buffering server
            // earns time and a stalled one does not.
            if (v.duration && isFinite(v.duration) && v.duration > 240) {
              var ahead = 0;
              try {
                for (var bi = 0; bi < v.buffered.length; bi++) {
                  if (v.buffered.start(bi) <= v.currentTime + 0.5 &&
                      v.buffered.end(bi) > v.currentTime) {
                    ahead = v.buffered.end(bi) - v.currentTime;
                  }
                }
              } catch(e3) {}
              var lvl = 0;
              if (v.readyState >= 3 || ahead >= 2) lvl = 2;
              else if (v.readyState >= 1 || ahead > 0) lvl = 1;
              if (lvl > 0 && window.StreamMaxBridge &&
                  (lvl > (window.__smProgressLevel || 0) ||
                   ahead >= (window.__smProgressAhead || 0) + 2)) {
                window.__smProgressLevel = Math.max(
                    window.__smProgressLevel || 0, lvl);
                window.__smProgressAhead = ahead;
                window.StreamMaxBridge.postMessage(
                    'LOAD_PROGRESS:' + lvl);
              }
            }
            if (!v.paused && v.currentTime > 0.25 && v.videoWidth > 0) {
              // Finding 152: unmute once for autoplay only; after
              // that the user's mute/volume choice is respected.
              if (window.__smRaceMuted) {
                v.muted = true;
              } else if (!v._smUnmuted) {
                v._smUnmuted = true;
                if (v.muted) v.muted = false;
                if (v.volume === 0) v.volume = 1;
              }
              var nowMs3 = Date.now();
              if (window.StreamMaxBridge &&
                  nowMs3 - (v._smStartedSentAt || 0) > 2000) {
                v._smStartedSentAt = nowMs3;
                window.StreamMaxBridge.postMessage('PLAYBACK_STARTED');
              }
            }
          }
        }
        setInterval(monitorPlay, ${raceMuted ? 1500 : 1000});

        var contentTimer = null;
        window.__smIdentityRounds = 0;
        function checkContent() {
          // Identity checks continue a few rounds AFTER playback
          // starts: stream metadata often appears late, and a
          // wrong movie must still be caught (2026-12-31).
          // Identity titles: 8 rounds. The not-found / cinema
          // text scan keeps going to 25 rounds (~50s): the
          // "In cinemas now" page can arrive late, after a long
          // black screen (Between 2 Families, 2027-01-01), and
          // stopping at 8 left it sitting there undetected.
          window.__smIdentityRounds = (window.__smIdentityRounds || 0) + 1;
          if (window.__smIdentityRounds > 25) {
            if (contentTimer) { clearInterval(contentTimer); contentTimer = null; }
            return;
          }
          var vids = document.querySelectorAll('video');
          var playing = false;
          for (var vi = 0; vi < vids.length; vi++) {
            if (!vids[vi].paused && vids[vi].currentTime > 0.5) playing = true;
          }
          var b = (!playing && document.body) ? (document.body.textContent || '').substring(0, ${raceMuted ? 12000 : 60000}) : '';
          var t = document.title || '';
          var low = (b + ' ' + t).toLowerCase().replace(/’/g, "'");
          try {
            var h1 = document.querySelector('h1');
            var heading = h1 ? (h1.innerText || '') : '';
            if (window.__smIdentityRounds <= 8 &&
                window.StreamMaxBridge && (t || heading)) {
              window.StreamMaxBridge.postMessage(
                  'PAGE_TITLE:' + encodeURIComponent(t + ' | ' + heading));
            }
            // Stream's own name: video attrs + JSON-LD name +
            // twitter:title. Sent separately so Dart can let it
            // outvote a matching page heading.
            var strong = [];
            var vtags = document.querySelectorAll('video');
            for (var vt = 0; vt < vtags.length && vt < 3; vt++) {
              var dt = vtags[vt].getAttribute('data-title') ||
                  vtags[vt].getAttribute('aria-label') ||
                  vtags[vt].getAttribute('title') || '';
              if (dt) strong.push(dt);
            }
            var twm = document.querySelector(
                'meta[property="twitter:title"], meta[name="twitter:title"]');
            if (twm && twm.getAttribute('content')) {
              strong.push(twm.getAttribute('content'));
            }
            var ld = document.querySelectorAll(
                'script[type="application/ld+json"]');
            for (var li = 0; li < ld.length && li < 2; li++) {
              try {
                var parsed = JSON.parse(ld[li].textContent || '{}');
                var items = Array.isArray(parsed) ? parsed : [parsed];
                for (var ii = 0; ii < items.length; ii++) {
                  if (items[ii] && items[ii].name) {
                    strong.push(String(items[ii].name));
                  }
                }
              } catch(e2) {}
            }
            if (window.__smIdentityRounds <= 8 &&
                window.StreamMaxBridge && strong.length) {
              window.StreamMaxBridge.postMessage(
                  'STREAM_TITLE:' + encodeURIComponent(strong.join(' | ')));
            }
          } catch(e) {}
          if (playing) return;
          // Title still in cinemas / not online yet: strong
          // phrases only, so a normal player page mentioning
          // cinemas in a sidebar cannot trigger this.
          var notStreamingYet =
              low.indexOf('not streaming anywhere') !== -1 ||
              low.indexOf('in cinemas now') !== -1 ||
              (low.indexOf('in cinemas since') !== -1 &&
                  low.indexOf('not streaming') !== -1) ||
              low.indexOf('not yet available for streaming') !== -1;
          if (notStreamingYet) {
            if (window.StreamMaxBridge && !window.__smNotStreamingSent) {
              window.__smNotStreamingSent = true;
              window.StreamMaxBridge.postMessage('NOT_STREAMING_YET');
            }
            if (contentTimer) { clearInterval(contentTimer); contentTimer = null; }
            return;
          }
          var hasCaptcha = !!document.querySelector('.captcha-button, .g-recaptcha, .h-captcha');
          var browserBlocked =
              low.indexOf('open in chrome') !== -1 ||
              low.indexOf("browser can't play") !== -1 ||
              low.indexOf('browser cannot play') !== -1 ||
              low.indexOf("can't play in this browser") !== -1 ||
              low.indexOf('cannot play in this browser') !== -1 ||
              low.indexOf('unsupported browser') !== -1 ||
              low.indexOf('your browser is not supported') !== -1 ||
              low.indexOf('use chrome') !== -1 ||
              low.indexOf('switch to chrome') !== -1 ||
              low.indexOf('playback not supported in this browser') !== -1;
          // Provider-internal dead ends and ad gates that survive
          // ad cleanup: only a failure if they persist across
          // 2 checks (~3-4s) with no playing video, so a provider
          // still trying its own mirrors gets its chance first,
          // but an 18+ card does not sit until the 9s watchdog.
          var deadEnd =
              low.indexOf('no server could play this title') !== -1 ||
              (low.indexOf('watch this') !== -1 &&
                  low.indexOf('in your browser') !== -1) ||
              low.indexOf('playback unavailable') !== -1 ||
              low.indexOf('unavailable on every server') !== -1 ||
              low.indexOf('checking the security of connection') !== -1 ||
              low.indexOf("i'm not a robot") !== -1 ||
              (low.indexOf('confirm that you') !== -1 &&
                  low.indexOf('over 18') !== -1) ||
              // 18+ age-gate ad card that survived cleanup
              // (Server 3, Abdul 2026-12-29): persist 2 checks
              // with no playing video, then fall back instead of
              // leaving the card on screen.
              low.indexOf('are you over 18') !== -1 ||
              low.indexOf('age-restricted content') !== -1 ||
              low.indexOf('confirm your age to continue') !== -1 ||
              low.indexOf('verify your age') !== -1 ||
              low.indexOf('you must be 18') !== -1 ||
              low.indexOf('over 18 years') !== -1 ||
              low.indexOf('age verification') !== -1 ||
              low.indexOf('adults only') !== -1 ||
              low.indexOf('click allow if you are not a robot') !== -1;
          if (deadEnd) {
            window.__smDeadEndSeen = (window.__smDeadEndSeen || 0) + 1;
          } else {
            window.__smDeadEndSeen = 0;
          }
          if (hasCaptcha || browserBlocked ||
              window.__smDeadEndSeen >= 2 ||
              low.indexOf("we couldn't find this content") !== -1 ||
              low.indexOf('please check back another time') !== -1 ||
              low.indexOf('video not found') !== -1 ||
              low.indexOf('404 not found') !== -1 ||
              low.indexOf('cannot get /') !== -1 ||
              low.indexOf('episode is not available') !== -1 ||
              low.indexOf('media not found') !== -1) {
            if (window.StreamMaxBridge && !window.__smNotFoundSent) {
              window.__smNotFoundSent = true;
              window.StreamMaxBridge.postMessage("CONTENT_NOT_FOUND");
            }
            if (contentTimer) { clearInterval(contentTimer); contentTimer = null; }
          } else if (document.querySelector('iframe, video, .jwplayer, .video-js, #player')) {
            if (window.StreamMaxBridge && !window.__smContainerReadySent) {
              window.__smContainerReadySent = true;
              window.StreamMaxBridge.postMessage("EMBED_CONTAINER_READY");
            }
          }
        }
        setTimeout(checkContent, 1200);
        setTimeout(checkContent, 2800);
        // Browser-block / not-found pages can appear late; keep
        // checking on the 2s monitor cadence until playback starts
        // (checkContent clears this itself once a video is playing).
        contentTimer = setInterval(checkContent, ${raceMuted ? 3000 : 2000});
        })();
      } catch(e) {}
    ''').catchError((_) {});
  }

  void _loadActiveStream(String url) {
    _armChangeServerPrompt();
    _clearActualPlayback();
    _bridgeAwaitingPageStart = true; // Finding 202
    // Finding 276: a load is actually starting now, so Connecting
    // must show for THIS load even if an earlier timer dismissed
    // it during slow setup. Reset the dismissed token and show
    // the overlay (unless playback already started), then arm
    // the usual 6s dismissal for this load.
    _connectingDismissedToken = -1;
    if (mounted && !_playbackStarted && !_isLoading) {
      setState(() => _isLoading = true);
    }
    _armConnectingOverlayTimeout();
    // loadHtmlString (HLS/MP4/iframe wrapper) can report
    // about:blank on page-started, which never clears the
    // Finding-202 gate, so PLAYBACK_STARTED was dropped and
    // Connecting stuck. Clear the gate after 4s for this load;
    // stale-page protection still covers the switch window.
    _bridgeAwaitTimer?.cancel();
    final bridgeToken = _activeLoadToken;
    _bridgeAwaitTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && bridgeToken == _activeLoadToken) {
        _bridgeAwaitingPageStart = false;
      }
    });
    _activeUsesIframeWrapper = false;
    _activeStreamCleanUrl = url.split('#').first.trim();
    final kind = StreamResolverService.detectMediaKind(url);
    if (kind == StreamMediaKind.invalid) {
      _handleAutoFallback('Invalid stream URL');
      return;
    }

    if (kind == StreamMediaKind.hls) {
      var streamUrl = url;
      var referer = 'https://net52.cc/';
      if (url.contains('#referer=')) {
        final parts = url.split('#referer=');
        streamUrl = parts[0];
        referer = parts[1];
        if (!referer.endsWith('/')) referer = '$referer/';
      }
      _webController.loadHtmlString(
        PlayerHtmlTemplates.buildHlsPlayerHtml(
          m3u8Url: streamUrl,
          preferHindi: _isHindiAudio,
          referer: referer,
        ),
        baseUrl: referer,
      );
    } else if (kind == StreamMediaKind.mp4) {
      var streamUrl = url;
      var referer = 'https://videodownloader.site/';
      if (url.contains('#referer=')) {
        final parts = url.split('#referer=');
        streamUrl = parts[0];
        referer = parts[1];
        if (!referer.endsWith('/')) referer = '$referer/';
      }
      _webController.loadHtmlString(
        PlayerHtmlTemplates.buildDirectMp4PlayerHtml(
          mp4Url: streamUrl,
          label: _isHindiAudio ? 'Direct Hindi HD' : 'Direct HD Stream',
        ),
        baseUrl: referer,
      );
    } else {
      final uri = Uri.tryParse(url);
      if (uri == null) {
        _handleAutoFallback('Malformed mirror URL');
        return;
      }
      if (AdBlockerService.needsIframeWrapper(url)) {
        // Vidly-type host: direct load is refused ("works inside
        // websites"), so embed it in the wrapper page exactly
        // like the Server Test screen does.
        _activeUsesIframeWrapper = true;
        _webController.loadHtmlString(
          AdBlockerService.buildIframeWrapperHtml(url),
          baseUrl: AdBlockerService.iframeWrapperBaseUrl,
        );
      } else {
        _webController.loadRequest(uri);
      }
    }
  }

  void _handleAutoFallback(String reason,
      {bool allowWhenLoaded = false, int rememberDays = 7}) {
    // Offline playback must never fall back to online servers: with
    // Wi-Fi off that only produces a confusing internet error and ad
    // pages instead of the downloaded file.
    if (_isOfflineMode) {
      _loadWatchdogTimer?.cancel();
      _playbackStarted = false;
      _playbackStartInProgress = false;
      _playbackStartHandledKey = null;
      if (mounted) {
        setState(() {
          _isLoading = false;
          _hasLoadedSuccessfully = false;
          _contentNotFound = true;
          _allMirrorsExhausted = true;
          _lastErrorReason =
              'Downloaded file is phone par nahi chal rahi (codec masla ho sakta hai). Dobara download karke dekho.';
        });
      }
      return;
    }
    if (_playingHold) return;
    if (!_autoSwitchingEnabled) {
      // Manual mode: server fail ho jaye to bhi app khud dusra
      // server nahi lagayegi. Sirf banner ayega jahan se user
      // khud Change Server / Auto Switching chun sakta hai.
      // Ghalat movie / notice / ad page screen se hata do taake
      // wo chalti na rahe; naya server user hi chune ga.
      _loadWatchdogTimer?.cancel();
      _countResumeAttemptFailed();
      _playbackStartInProgress = false;
      _rememberCurrentServerFailure(days: rememberDays);
      _setAttemptState(_selectedServerIndex, PlaybackAttemptState.failed);
      final lower = reason.toLowerCase();
      if (lower.contains('ghalat') ||
          lower.contains('notice') ||
          lower.contains('ad page') ||
          lower.contains('provider ka ad')) {
        _webController
            .loadRequest(Uri.parse('about:blank'))
            .catchError((_) {});
      }
      if (mounted) {
        setState(() {
          _isLoading = false;
          _contentNotFound = true;
          _failoverBannerDismissed = false;
          _lastErrorReason =
              'Ye server nahi chal raha. Change Server se dusra '
              'server chuno, ya Auto Switching dabao.';
        });
      }
      return;
    }
    if (_raceActive) {
      final visible = _raceAttempts.where((a) => a.isVisible).toList();
      if (visible.isNotEmpty) {
        _countResumeAttemptFailed();
        _playbackStartInProgress = false;
        if (mounted) setState(() => _isLoading = true);
        _failRaceAttempt(
          visible.first,
          rememberDays == 0
              ? PlaybackAttemptState.timeout
              : PlaybackAttemptState.failed,
          reason,
        );
        return;
      }
    }
    // Leaving the last-played resume server without playback:
    // count the attempt before fallback moves on.
    _countResumeAttemptFailed();
    // Leaving this server: the next server's watchdog must not
    // inherit a stale start-in-progress flag (Finding 44).
    _playbackStartInProgress = false;
    if (_hasLoadedSuccessfully && !allowWhenLoaded) return;
    _rememberCurrentServerFailure(days: rememberDays);

    // Abdul 2026-12-31: Hindi Server 1 select karne par wo
    // hang ho jata tha aur Server 2 khud nahi lagta tha,
    // app/movie dobara on karna parta tha. User ne server
    // chuna tha, hang nahi: selected server ko us ka pura
    // watchdog time milta hai, phir auto-fallback aglay
    // server (Server 2, phir backup) par chala jata hai,
    // movie ho ya series. _episodeServerConfigId waisa hi
    // rehta hai, is liye agli episode par selected server
    // phir pehle try hoga.
    if (_userPinnedServer) {
      _userPinnedServer = false;
    }

    _lastErrorReason = reason;

    // Backup pool must not exhaust early (Between 2 Families,
    // 2027-01-01): the old 8-try cap showed Stream Unavailable
    // while untried backups remained. The chain is still
    // bounded -- _triedConfigIds means each server is tried at
    // most once, and it ends only when the whole pool is tried.

    // Mark the failed server tried and walk to the next untried
    // one (forward first, then wrap to untried earlier entries).
    // No blind % wrap: a server that just failed in this chain is
    // never retried, and the chain ends when the pool is tried.
    String triedKey(StreamServer s) => s.configId ?? s.url;
    if (_selectedServerIndex >= 0 &&
        _selectedServerIndex < _currentServers.length) {
      _triedConfigIds.add(triedKey(_currentServers[_selectedServerIndex]));
    }
    var nextIndex = -1;
    for (var step = 1; step <= _currentServers.length; step++) {
      final idx = (_selectedServerIndex + step) % _currentServers.length;
      if (!_triedConfigIds.contains(triedKey(_currentServers[idx]))) {
        nextIndex = idx;
        break;
      }
    }
    if (nextIndex < 0) {
      _loadWatchdogTimer?.cancel();
      if (mounted) {
        setState(() {
          _isLoading = false;
          _contentNotFound = true;
          _allMirrorsExhausted = true;
          _lastErrorReason =
              'This movie is not available on our servers right now. '
              "If it's a newly released movie, please try again later.";
        });
      }
      return;
    }

    _fallbackAttempts++;
    _automaticAttempts++;
    if (mounted) {
      _switchServer(nextIndex, auto: true);
    }
  }

  void _armPendingAutoDownload() {
    _pendingAutoDownload = true;
    _pendingDownloadServerKey =
        _selectedServerIndex >= 0 &&
                _selectedServerIndex < _currentServers.length
            ? (_currentServers[_selectedServerIndex].configId ??
                _currentServers[_selectedServerIndex].url)
            : null;
    _pendingDownloadSeason = _progressSeason;
    _pendingDownloadEpisode = _progressEpisode;
    _pendingDownloadToken = _activeLoadToken;
  }

  void _cancelPendingAutoDownload() {
    _pendingAutoDownload = false;
    _pendingDownloadServerKey = null;
  }

  void _switchServer(int index, {bool auto = false, bool force = false}) {
    if (index < 0 || index >= _currentServers.length) return;
    // Chalti movie par auto-switch kabhi nahi; manual hamesha chalega.
    if (auto && _playingHold) return;
    // Manual mode mein auto switch bilkul band: sirf user ke
    // 'Auto Switching' dabane par hi auto chalega.
    if (auto && !_autoSwitchingEnabled) return;
    if (!auto) _clearActualPlayback();
    // Finding 107: re-selecting the playing server is a no-op
    // (no reload, no pinning, no fallback reset). Explicit
    // Retry/Reload passes force: true.
    if (!force && !auto && index == _selectedServerIndex) {
      // Tapping the already-playing server still counts as the
      // user's series selection for the next episodes.
      _episodeServerConfigId = _currentServers[index].configId;
      _episodeServerUserSelected = true;
      _userPinnedServer = true;
      return;
    }
    if (!auto) {
      // User ne khud server chuna: auto band, ab sirf yehi
      // server chalega jab tak user khud na badle.
      _autoSwitchingEnabled = false;
      _autoSwitchQueue = [];
      _cancelRace();
      _automaticAttempts = 1;
    }
    _clearEndScreenForNewPlayback();
    _cancelPendingAutoDownload(); // Finding 182
    _prepareResumeForReload();
    _activeLoadToken++;
    _serverLoadStartedAt = DateTime.now();
    _adsBlockedThisLoad = 0;
    _providerAdThisLoad = false;
    _providerAdTimer?.cancel();
    _providerAdTimer = null;
    _loadWatchdogTimer?.cancel();
    setState(() {
      _selectedServerIndex = index;
      _isLoading = true;
      _hasLoadedSuccessfully = false;
      _playbackStarted = false;
      _playbackStartInProgress = false;
      _contentNotFound = false;
      _failoverBannerDismissed = false;
      _allMirrorsExhausted = false;
      _lastErrorReason = null;
      if (!auto) {
        _userPinnedServer = true;
        _episodeServerConfigId = _currentServers[index].configId;
        _episodeServerUserSelected = true;
        _fallbackAttempts = 0;
        _triedConfigIds.clear();
        _notStreamingYetCount = 0;
      }
      final switched = _currentServers[index];
      _triedConfigIds.add(switched.configId ?? switched.url);
    });
    _visibleSelectedNotifier.value = _visibleSelectedIndex;
    _startWatchdogTimer();
    _loadActiveStream(_currentServers[index].url);
    // Finding 98/240: the snackbar uses the visible-list label,
    // the same as the sheet, the landscape chip and the failover
    // banner. Backup (extra row) par label "Backup Server" hai,
    // kabhi "Server 6" nahi; Server 5 apni jagah bacha rehta hai.
    final visibleLabel = serverShortLabel(_visibleSelectedIndex,
        visibleCap: _visibleServerCap);

    if (mounted) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(
              color: const Color(0xFFE50914).withValues(alpha: 0.5),
              width: 1.0,
            ),
          ),
          margin: const EdgeInsets.symmetric(horizontal: 40, vertical: 20),
          backgroundColor: const Color(0xF0131720),
          content: Text(
            auto
                ? (_lastErrorReason != null &&
                        _lastErrorReason!.isNotEmpty
                    ? _lastErrorReason!
                    : 'Auto-connecting: $visibleLabel...')
                : 'Switched to $visibleLabel',
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
          ),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  void _retryCurrentServer() {
    if (_isOfflineMode) {
      setState(() {
        _isLoading = true;
        _allMirrorsExhausted = false;
        _contentNotFound = false;
        _lastErrorReason = null;
      });
      _startOfflinePlayback();
      return;
    }
    _autoSwitchingEnabled = false;
    _autoSwitchQueue = [];
    _fallbackAttempts = 0;
    _triedConfigIds.clear();
    _notStreamingYetCount = 0;
    _attemptStates.clear();
    _playbackStarted = false;
    _playbackStartInProgress = false;
    _playbackStartHandledKey = null;
    _clearActualPlayback();
    if (_currentServers.isEmpty) {
      // Finding 132: Retry with no servers re-resolves instead
      // of silently doing nothing.
      _reResolveServers();
      return;
    }
    _startServerRace(startIndex: _selectedServerIndex);
  }

  Future<void> _reResolveServers() async {
    setState(() {
      _isLoading = true;
      _allMirrorsExhausted = false;
      _contentNotFound = false;
      _lastErrorReason = null;
    });
    final season = _progressSeason ?? widget.seasonNumber ?? 1;
    final episode = _currentEpisodeNumber ?? widget.episodeNumber ?? 1;
    try {
      final resolved = await StreamResolverService.resolveServers(
        widget.movie,
        isTv: widget.movie.mediaType == 'tv',
        season: season,
        episode: episode,
        isHindiAudio: _isHindiAudio,
        episodeTitle: _progressEpisodeTitle ?? widget.episodeTitle,
      ).timeout(const Duration(seconds: 12));
      if (!mounted) return;
      setState(() {
        _currentServers = resolved.servers.isNotEmpty
            ? resolved.servers
            : ApiService.generateServers(
                widget.movie.id,
                isTv: widget.movie.mediaType == 'tv',
                season: season,
                episode: episode,
                isHindiAudio: _isHindiAudio,
                imdbId: widget.movie.imdbId,
                originalLanguage: widget.movie.originalLanguage,
                ignoreSoftFailureMemory: true,
              );
        _ensureGotHindiServer(season);
        _selectedServerIndex = EpisodeServerLogic.startIndex(
          [for (final s in _currentServers) s.configId],
          _episodeServerConfigId,
        );
        _visibleSelectedNotifier.value = _visibleSelectedIndex;
      });
      if (_currentServers.isNotEmpty) {
        _startServerRace(startIndex: _selectedServerIndex);
      } else {
        setState(() {
          _isLoading = false;
          _allMirrorsExhausted = true;
          _lastErrorReason =
              'Abhi koi server nahi mila. Internet check karke Retry dabao.';
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _allMirrorsExhausted = true;
        _lastErrorReason = 'Server load nahi hue. Retry dabao.';
      });
    }
  }

  /// HD Hindi download picked from the episode list: switch to that
  /// episode on the Play4u Hindi server; playback start then triggers
  /// the live-stream download (same path as the download sheet).
  void _downloadHindiEpisodeFromList(Episode ep) {
    if (ep.episodeNumber == _currentEpisodeNumber) {
      final idx =
          _currentServers.indexWhere((s) => _isHindiWatchServer(s));
      if (idx >= 0) {
        if (idx == _selectedServerIndex) {
          _downloadPlayingStream();
        } else {
          _switchServer(idx);
          _armPendingAutoDownload();
        }
        return;
      }
    }
    _switchEpisode(ep, hindiDownload: true);
  }

  int _episodeSwitchSeq = 0;

  Future<void> _switchEpisode(Episode ep,
      {bool hindiDownload = false}) async {
    // Finding 181: offline session never becomes online streaming.
    if (_isOfflineMode) return;
    // Finding 107: switching to the episode already playing is
    // a no-op (the Hindi-download path is handled separately in
    // _downloadHindiEpisodeFromList).
    if (!hindiDownload &&
        ep.episodeNumber == _currentEpisodeNumber &&
        ep.seasonNumber ==
            (_progressSeason ?? widget.seasonNumber ?? 1)) {
      return;
    }
    _clearEndScreenForNewPlayback();
    _cancelPendingAutoDownload(); // Finding 182
    _autoSwitchingEnabled = false;
    _autoSwitchQueue = [];
    final switchSeq = ++_episodeSwitchSeq;
    // Save the outgoing episode's progress before switching identity.
    await _pollAndSaveProgress();
    if (!mounted || switchSeq != _episodeSwitchSeq) return;
    _saveProgressNow(force: true);
    _progressSeason = ep.seasonNumber;
    _progressEpisode = ep.episodeNumber;
    _progressEpisodeTitle =
        'S${ep.seasonNumber} E${ep.episodeNumber}: ${ep.name}';
    _resumePositionSeconds = 0;
    _resumeSeekApplied = false;
    _resumeSeekFailed = false;
    _resumeSeekInFlight = false;
    _lastKnownPositionSeconds = 0;
    _lastKnownDurationSeconds = 0;
    _lastSavedPositionSeconds = -1;
    await _loadResumePosition();
    if (!mounted || switchSeq != _episodeSwitchSeq) return;
    _activeLoadToken++;
    _loadWatchdogTimer?.cancel();
    setState(() {
      _currentEpisodeNumber = ep.episodeNumber;
      _currentEpisodeTitle = 'S${ep.seasonNumber} E${ep.episodeNumber}: ${ep.name}';
      _isLoading = true;
      _hasLoadedSuccessfully = false;
      _playbackStarted = false;
      _playbackStartInProgress = false;
      // Selected series server survives the episode switch;
      // only the per-episode fallback chain resets.
      _userPinnedServer = _episodeServerUserSelected;
      _fallbackAttempts = 0;
      _triedConfigIds.clear();
      _notStreamingYetCount = 0;
      _contentNotFound = false;
      _failoverBannerDismissed = false;
      _allMirrorsExhausted = false;
      _lastErrorReason = null;
    });

    // Bounded + guarded (Abdul 2026-12-31): resolve atakay
    // ya throw kare to episode loading phansi rehti thi.
    // Khali/error par seedha config pool lag jata hai.
    List<StreamServer> episodePool = const [];
    String? episodeNetMirrorUrl;
    String? episodeMovieBoxUrl;
    try {
      final resolved = await StreamResolverService.resolveServers(
        widget.movie,
        isTv: true,
        season: ep.seasonNumber,
        episode: ep.episodeNumber,
        isHindiAudio: _isHindiAudio,
        episodeTitle: ep.name,
      ).timeout(const Duration(seconds: 12));
      episodePool = resolved.servers;
      episodeNetMirrorUrl = resolved.netMirrorUrl;
      episodeMovieBoxUrl = resolved.movieBoxUrl;
    } catch (_) {
      episodePool = const [];
    }
    if (episodePool.isEmpty) {
      episodePool = ApiService.generateServers(
        widget.movie.id,
        isTv: true,
        season: ep.seasonNumber,
        episode: ep.episodeNumber,
        isHindiAudio: _isHindiAudio,
        imdbId: widget.movie.imdbId,
        originalLanguage: widget.movie.originalLanguage,
        ignoreSoftFailureMemory: true,
      )
          .where((s) =>
              StreamResolverService.detectMediaKind(s.url) !=
              StreamMediaKind.invalid)
          .toList();
    }

    // A newer switch superseded this one: never apply its servers
    // under the newer episode's title/progress identity.
    if (!mounted || switchSeq != _episodeSwitchSeq) return;
    var startIndex = EpisodeServerLogic.startIndex(
      [for (final s in episodePool) s.configId],
      _episodeServerConfigId,
    );
    setState(() {
      _currentServers = episodePool;
      _ensureGotHindiServer(ep.seasonNumber);
      // GOT Hindi pin may append a server; recompute on the
      // final pool so the selected server index stays exact.
      startIndex = EpisodeServerLogic.startIndex(
        [for (final s in _currentServers) s.configId],
        _episodeServerConfigId,
      );
      _netMirrorStreamUrl = episodeNetMirrorUrl;
      _movieBoxStreamUrl = episodeMovieBoxUrl;
      if (hindiDownload) {
        final hindiIdx =
            _currentServers.indexWhere((s) => _isHindiWatchServer(s));
        if (hindiIdx >= 0) {
          startIndex = hindiIdx;
          _pendingAutoDownload = true; // armed below
        }
      }
      _selectedServerIndex = startIndex;
    });
    if (_pendingAutoDownload) _armPendingAutoDownload();
    if (hindiDownload && !_pendingAutoDownload && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Is episode ka Hindi server nahi mila.'),
          backgroundColor: Color(0xFF131720),
          duration: Duration(seconds: 3),
        ),
      );
    }

    if (_currentServers.isEmpty) {
      setState(() {
        _isLoading = false;
        _allMirrorsExhausted = true;
        _lastErrorReason = 'No servers returned for S${ep.seasonNumber} E${ep.episodeNumber}.';
      });
      return;
    }

    _startServerRace(startIndex: startIndex);
  }

  void _setVolume(double vol) {
    final clamped = vol.clamp(0.0, 1.0);
    setState(() {
      _volumeLevel = clamped;
      _showVolumeHud = true;
      _showBrightnessHud = false;
    });
    _volumeNotifier.value = clamped;
    // Finding 136: native quantizes to device steps; adopt the
    // actual returned percent.
    _audioChannel
        .invokeMethod<double>('setVolume', {'volume': clamped})
        .then((actual) {
      if (actual != null && mounted) {
        setState(() => _volumeLevel = actual.clamp(0.0, 1.0));
        _volumeNotifier.value = _volumeLevel;
      }
    }).catchError((_) {});
    _volumeHudTimer?.cancel();
    _volumeHudTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _showVolumeHud = false);
    });
  }

  void _setBrightness(double level) {
    final clamped = level.clamp(0.15, 1.0);
    setState(() {
      _movieBrightness = clamped;
      _showBrightnessHud = true;
      _showVolumeHud = false;
    });
    _brightnessHudTimer?.cancel();
    _brightnessHudTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _showBrightnessHud = false);
    });
  }

  Future<void> _selectSpanishAudio() async {
    var ok = false;
    try {
      final raw = await _webController.runJavaScriptReturningResult(
        'window.selectAudioByLang ? window.selectAudioByLang("spa") : false',
      );
      ok = raw == true || raw.toString() == 'true';
    } catch (_) {}
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xF0131720),
        content: Text(
          ok
              ? 'Spanish audio track selected'
              : 'Is server par Spanish track nahi hai',
          style: const TextStyle(
              color: Colors.white, fontWeight: FontWeight.w600),
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _changeAudioLanguage(bool isHindi) async {
    if (_isHindiAudio == isHindi) return;
    // Finding 139: provider titles have negative ids; re-resolving
    // would build broken embed URLs and lose the provider link.
    if (widget.movie.id <= 0) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
                'Provider movie par language switch nahi hota, yehi link chalega'),
            duration: Duration(seconds: 2),
          ),
        );
      }
      return;
    }
    final langSeq = ++_languageSwitchSeq;
    final episodeSeqAtStart = _episodeSwitchSeq;
    setState(() => _isHindiAudio = isHindi);

    final activeUrl = _currentServers.isNotEmpty
        ? _currentServers[_selectedServerIndex].url
        : '';

    if (activeUrl.contains('.m3u8')) {
      final langPrefix = isHindi ? 'hin' : 'eng';
      var ok = false;
      try {
        final raw = await _webController.runJavaScriptReturningResult(
          'window.selectAudioByLang ? window.selectAudioByLang("$langPrefix") : false',
        );
        ok = raw == true || raw.toString() == 'true';
      } catch (_) {}
      if (!mounted || langSeq != _languageSwitchSeq) return;
      if (ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            backgroundColor: const Color(0xF0131720),
            content: Text(
              isHindi
                  ? 'Hindi Dubbed track selected'
                  : 'English Original Audio active',
              style: const TextStyle(
                  color: Colors.white, fontWeight: FontWeight.w600),
            ),
            duration: const Duration(seconds: 2),
          ),
        );
        return;
      }
      // Abdul 2026-12-31: is server par dusri language ka
      // track na mile to wahin ruk kar "track nahi hai" kehna
      // galat hai — user ko English/Hindi server hi nahi
      // milta tha aur movie dobara on karni parti thi. Ab
      // neeche wala full resolve chalega aur dusri language
      // ka server pool lagega.
    }

    _clearEndScreenForNewPlayback();
    _prepareResumeForReload();
    _activeLoadToken++;
    _loadWatchdogTimer?.cancel();
    setState(() {
      _isLoading = true;
      _hasLoadedSuccessfully = false;
      _playbackStarted = false;
      _playbackStartInProgress = false;
      _userPinnedServer = false;
      _autoSwitchingEnabled = false;
      _autoSwitchQueue = [];
      _episodeServerConfigId = null;
      _episodeServerUserSelected = false;
      _fallbackAttempts = 0;
      _triedConfigIds.clear();
      _notStreamingYetCount = 0;
      _contentNotFound = false;
      _allMirrorsExhausted = false;
      _lastErrorReason = null;
    });

    // Current episode identity, not the one the screen opened
    // with: after an episode switch, a language toggle must
    // resolve the episode actually playing (Finding 45).
    final currentSeason = _progressSeason ?? widget.seasonNumber ?? 1;
    final currentEpisode =
        _currentEpisodeNumber ?? widget.episodeNumber ?? 1;
    // Abdul 2026-12-31: resolve atak jaye ya throw kar de to
    // _isLoading hamesha ke liye phans jata tha aur dusri
    // language ka server kabhi nahi milta tha. Ab bounded
    // time hai, aur khali/error par seedha config pool
    // (generateServers) lag jata hai taake English/Hindi
    // server milay hi milay; probes/watchdog baad mein
    // band server ko khud aglay par le jayenge.
    List<StreamServer> pool = const [];
    try {
      final resolved = await StreamResolverService.resolveServers(
        widget.movie,
        isTv: widget.movie.mediaType == 'tv',
        season: currentSeason,
        episode: currentEpisode,
        isHindiAudio: isHindi,
        episodeTitle: _progressEpisodeTitle ?? widget.episodeTitle,
      ).timeout(const Duration(seconds: 12));
      pool = resolved.servers;
      if (mounted && langSeq == _languageSwitchSeq) {
        _netMirrorStreamUrl = resolved.netMirrorUrl ?? _netMirrorStreamUrl;
        _movieBoxStreamUrl = resolved.movieBoxUrl ?? _movieBoxStreamUrl;
      }
    } catch (_) {
      pool = const [];
    }
    if (pool.isEmpty) {
      pool = ApiService.generateServers(
        widget.movie.id,
        isTv: widget.movie.mediaType == 'tv',
        season: currentSeason,
        episode: currentEpisode,
        isHindiAudio: isHindi,
        imdbId: widget.movie.imdbId,
        originalLanguage: widget.movie.originalLanguage,
        ignoreSoftFailureMemory: true,
      )
          .where((s) =>
              StreamResolverService.detectMediaKind(s.url) !=
              StreamMediaKind.invalid)
          .toList();
    }

    // Finding 183: stale language/episode resolve never applies.
    if (!mounted ||
        langSeq != _languageSwitchSeq ||
        episodeSeqAtStart != _episodeSwitchSeq) {
      return;
    }
    setState(() {
      _currentServers = pool;
      _ensureGotHindiServer(currentSeason);
      _selectedServerIndex = 0;
      _episodeServerConfigId =
          _currentServers.isEmpty ? null : _currentServers.first.configId;
      _visibleSelectedNotifier.value = _visibleSelectedIndex;
    });

    if (_currentServers.isNotEmpty) {
      _startServerRace(startIndex: 0);
    } else {
      setState(() {
        _isLoading = false;
        _allMirrorsExhausted = true;
        _lastErrorReason =
            'Is language ka server abhi nahi mila. Retry dabao.';
      });
    }
  }

  void _openProvidersSearch() {
    _prepareForPush();
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ProviderSearchScreen(
          initialQuery: widget.movie.title,
          movie: widget.movie,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = _currentEpisodeTitle ??
        (widget.episodeTitle != null
            ? '${widget.movie.title} - ${widget.episodeTitle}'
            : widget.movie.title);

    // Finding 98/240: display name carries the visible position,
    // not the full-pool number baked into the generated name;
    // backup selected ho to header/label "Backup Server" hai.
    final activeServerName = _currentServers.isNotEmpty &&
            _selectedServerIndex >= 0 &&
            _selectedServerIndex < _currentServers.length
        ? serverDisplayName(
            _currentServers[_selectedServerIndex], _visibleSelectedIndex,
            visibleCap: _visibleServerCap)
        : 'Mirror 1';

    final showTvControls = !_isOfflineMode &&
        (widget.movie.mediaType == 'tv' ||
        widget.seasonNumber != null ||
        (_episodes != null && _episodes!.isNotEmpty));

    final showAudioBtn = !_isOfflineMode &&
        (widget.movie.id == 71446 ||
            widget.movie.isHindi ||
            widget.movie.isHindiDubbed ||
            widget.movie.isSouthIndian ||
            widget.movie.prefersHindiDubByDefault ||
            _isHindiAudio);

    return OrientationBuilder(
      builder: (context, orientation) {
        final isLandscape = orientation == Orientation.landscape;
        final isCompact = !isLandscape && MediaQuery.sizeOf(context).width < 480;
        void openAudioSelection() => showAudioSelectionSheet(
              context: context,
              isHindiAudio: _isHindiAudio,
              isNativeHindiMovie: widget.movie.isHindi,
              onChangeLanguage: _changeAudioLanguage,
              onSelectSpanish: _selectSpanishAudio,
            );
        void openEpisodes() => showEpisodeSelectionSheet(
              context: context,
              movie: widget.movie,
              movieId: widget.movie.id,
              seasonNumber: widget.seasonNumber ?? 1,
              initialEpisodes: _episodes,
              currentEpisodeNumber: _currentEpisodeNumber,
              onEpisodesLoaded: (eps) {
                if (mounted) setState(() => _episodes = eps);
              },
              onSelectEpisode: _switchEpisode,
              servers: _visibleServers,
              currentServerIndex: _visibleSelectedIndex,
              isHindiAudio: _isHindiAudio,
              onHindiDownloadEpisode: _downloadHindiEpisodeFromList,
            );
        // Finding 91: physical rotation changes the built
        // orientation without touching _isLandscape. Sync the flag
        // after this frame (no setState during build) and start
        // the controls auto-hide timer for the rotated screen.
        if (_lastBuiltOrientation != orientation) {
          _lastBuiltOrientation = orientation;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            if (_isLandscape != isLandscape) {
              setState(() => _isLandscape = isLandscape);
            }
            if (isLandscape && _controlsVisible) {
              _resetControlsTimer();
            }
          });
        }

        return PopScope(
          canPop: !isLandscape,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            // Back in landscape always returns to portrait, even
            // when the flag was out of sync (finding 91).
            if (isLandscape) _setOrientation(false);
          },
          child: Scaffold(
            backgroundColor: Colors.black,
            appBar: isLandscape
                ? null
                : AppBar(
                    backgroundColor: const Color(0xFF0A0C10),
                    elevation: 0,
                    scrolledUnderElevation: 0,
                    leadingWidth: 56,
                    leading: Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: IconButton(
                        icon: const Icon(Icons.arrow_back_rounded,
                            color: Colors.white, size: 24),
                        onPressed: () => Navigator.pop(context),
                      ),
                    ),
                    titleSpacing: 4,
                    title: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: isCompact ? 14 : 15,
                            fontWeight: FontWeight.bold,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${activeServerName.split(' (').first} • ${_isHindiAudio ? (widget.movie.isHindi ? "Hindi Audio" : "Hindi Dubbed") : (widget.movie.originalLanguage == "ur" ? "Urdu Audio" : (widget.movie.isSouthIndian ? "Original Audio" : "English Audio"))}',
                          style: const TextStyle(
                            color: Color(0xFF9EA3AE),
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                    actions: [
                      if (isCompact && showAudioBtn)
                        IconButton(
                          icon: const Icon(Icons.multitrack_audio_rounded,
                              color: Color(0xFFE50914), size: 22),
                          tooltip: 'Audio Tracks',
                          onPressed: openAudioSelection,
                        ),
                      if (showTvControls && !isCompact)
                        IconButton(
                          icon: const Icon(Icons.video_library_rounded,
                              color: Colors.white, size: 22),
                          tooltip: 'Episodes',
                          onPressed: openEpisodes,
                        ),
                      IconButton(
                        icon: const Icon(Icons.crop_rotate_rounded,
                            color: Colors.white, size: 22),
                        tooltip: 'Cinema Mode',
                        onPressed: _toggleOrientation,
                      ),
                      if (!_isOfflineMode && !isCompact)
                        IconButton(
                          icon: const Icon(Icons.cast_rounded,
                              color: Colors.white, size: 22),
                          tooltip: 'Cast to TV',
                          onPressed: _castToTv,
                        ),
                      if (!_isOfflineMode && !isCompact)
                        IconButton(
                          icon: const Icon(Icons.file_download_outlined,
                              color: Colors.white, size: 22),
                          tooltip: 'Download from this server',
                          onPressed: _downloadCurrentServer,
                        ),
                      PopupMenuButton<String>(
                        icon: const Icon(Icons.more_vert_rounded,
                            color: Color(0xFF9EA3AE), size: 20),
                        color: const Color(0xFF131720),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: const BorderSide(color: Color(0xFF202634)),
                        ),
                        onSelected: (val) {
                          if (val == 'audio') {
                            openAudioSelection();
                          } else if (val == 'volume') {
                            showVolumeBrightnessSheet(
                              context: context,
                              initialVolume: _volumeLevel,
                              initialBrightness: _movieBrightness,
                              onVolumeChanged: _setVolume,
                              volumeListenable: _volumeNotifier,
                              onBrightnessChanged: _setBrightness,
                            );
                          } else if (val == 'server') {
                            _openServerSheet();
                          } else if (val == 'download') {
                            _openProvidersSearch();
                          } else if (val == 'episodes') {
                            openEpisodes();
                          } else if (val == 'cast') {
                            _castToTv();
                          } else if (val == 'downloadCurrentServer') {
                            _downloadCurrentServer();
                          } else if (val == 'reload') {
                            _retryCurrentServer();
                          } else if (val == 'wrongMovie') {
                            _rejectWrongMovie(force: true);
                          }
                        },
                        itemBuilder: (ctx) => [
                          if (showAudioBtn)
                            PopupMenuItem(
                              value: 'audio',
                              child: Row(
                                children: [
                                  const Icon(Icons.multitrack_audio_rounded,
                                      color: Color(0xFFE50914), size: 18),
                                  const SizedBox(width: 10),
                                  Text(
                                    _isHindiAudio
                                        ? 'Audio: Hindi Dubbed'
                                        : 'Audio: English',
                                    style: const TextStyle(
                                        color: Colors.white, fontSize: 13),
                                  ),
                                ],
                              ),
                            ),
                          PopupMenuItem(
                            value: 'volume',
                            child: Row(
                              children: [
                                const Icon(Icons.tune_rounded,
                                    color: Colors.white, size: 18),
                                const SizedBox(width: 10),
                                Text(
                                  'Volume & Brightness (${(_volumeLevel * 100).round()}%)',
                                  style: const TextStyle(
                                      color: Colors.white, fontSize: 13),
                                ),
                              ],
                            ),
                          ),
                          if (!_isOfflineMode)
                            const PopupMenuItem(
                              value: 'server',
                              child: Row(
                                children: [
                                  Icon(Icons.dns_rounded,
                                      color: Color(0xFFE50914), size: 18),
                                  SizedBox(width: 10),
                                  Text('Change Server',
                                      style: TextStyle(
                                          color: Colors.white, fontSize: 13)),
                                ],
                              ),
                            ),
                          if (isCompact && showTvControls)
                            const PopupMenuItem(
                              value: 'episodes',
                              child: Row(
                                children: [
                                  Icon(Icons.video_library_rounded,
                                      color: Colors.white, size: 18),
                                  SizedBox(width: 10),
                                  Text('Episodes',
                                      style: TextStyle(
                                          color: Colors.white, fontSize: 13)),
                                ],
                              ),
                            ),
                          if (isCompact && !_isOfflineMode)
                            const PopupMenuItem(
                              value: 'cast',
                              child: Row(
                                children: [
                                  Icon(Icons.cast_rounded,
                                      color: Colors.white, size: 18),
                                  SizedBox(width: 10),
                                  Text('Cast to TV',
                                      style: TextStyle(
                                          color: Colors.white, fontSize: 13)),
                                ],
                              ),
                            ),
                          if (isCompact && !_isOfflineMode)
                            const PopupMenuItem(
                              value: 'downloadCurrentServer',
                              child: Row(
                                children: [
                                  Icon(Icons.file_download_outlined,
                                      color: Color(0xFF34C759), size: 18),
                                  SizedBox(width: 10),
                                  Text('Download from this server',
                                      style: TextStyle(
                                          color: Colors.white, fontSize: 13)),
                                ],
                              ),
                            ),
                          if (!_isOfflineMode)
                            const PopupMenuItem(
                              value: 'download',
                              child: Row(
                                children: [
                                  Icon(Icons.file_download_outlined,
                                      color: Color(0xFF34C759), size: 18),
                                  SizedBox(width: 10),
                                  Text('Dual Audio Downloads',
                                      style: TextStyle(
                                          color: Colors.white, fontSize: 13)),
                                ],
                              ),
                            ),
                          if (!_isOfflineMode)
                            const PopupMenuItem(
                              value: 'wrongMovie',
                              child: Row(
                                children: [
                                  Icon(Icons.report_gmailerrorred_rounded,
                                      color: Color(0xFFE50914), size: 18),
                                  SizedBox(width: 10),
                                  Text('Ghalat movie hai — server hatao',
                                      style: TextStyle(
                                          color: Colors.white, fontSize: 13)),
                                ],
                              ),
                            ),
                          const PopupMenuItem(
                            value: 'reload',
                            child: Row(
                              children: [
                                Icon(Icons.refresh_rounded,
                                    color: Colors.white, size: 18),
                                SizedBox(width: 10),
                                Text('Reload Stream',
                                    style: TextStyle(
                                        color: Colors.white, fontSize: 13)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
            // Reserve the system navigation-bar inset in
            // portrait so the WebView bottom (provider progress
            // bar/time) never sits under the phone nav buttons.
            // viewPadding is 0 when manual overlays already
            // reserve the bar, and on forced edge-to-edge
            // (Android 15+) it is the real nav height, so there
            // is no double gap. Landscape is immersiveSticky:
            // no reserve, video stays full-screen; rotation
            // itself already resizes the WebView once.
            body: Padding(
              padding: EdgeInsets.only(
                bottom:
                    isLandscape ? 0 : MediaQuery.viewPaddingOf(context).bottom,
              ),
              child: Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: (_) => _noteEndScreenInteraction(),
                child: Stack(
                children: [
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () {
                        if (isLandscape) {
                          setState(() => _controlsVisible = !_controlsVisible);
                          if (_controlsVisible) {
                            _resetControlsTimer();
                          } else {
                            _hideControlsTimer?.cancel();
                          }
                        }
                      },
                      child: WebViewWidget(controller: _webController),
                    ),
                  ),
                  for (final attempt in _raceAttempts)
                    if (!attempt.isVisible &&
                        attempt.started &&
                        !attempt.settled)
                      Positioned(
                        left: 0,
                        top: 0,
                        width: 1,
                        height: 1,
                        child: IgnorePointer(
                          child: Opacity(
                            opacity: 0.01,
                            child:
                                WebViewWidget(controller: attempt.controller),
                          ),
                        ),
                      ),

                  if (_movieBrightness < 0.99)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: Container(
                          color: Colors.black.withValues(
                            alpha: (1.0 - _movieBrightness).clamp(0.0, 0.85),
                          ),
                        ),
                      ),
                    ),

                  PlayerGestureLayer(
                    volumeLevel: _volumeLevel,
                    movieBrightness: _movieBrightness,
                    showVolumeHud: _showVolumeHud,
                    showBrightnessHud: _showBrightnessHud,
                  ),

                  // Finding 105: loading sits BELOW the landscape
                  // bar and failover banner (it used to be last in
                  // the Stack, covering every control for the
                  // whole load / 9s watchdog).
                  if (_isLoading)
                    Positioned.fill(
                      child: PlayerLoadingView(
                        isOfflineMode: _isOfflineMode,
                        serverName: activeServerName,
                      ),
                    ),

                  if (isLandscape)
                    PlayerLandscapeBar(
                      title: title,
                      serverLabel: activeServerName,
                      // Finding 98: visible position, not pool index.
                      selectedServerIndex: _visibleSelectedIndex,
                      isOfflineMode: _isOfflineMode,
                      showAudioButton: showAudioBtn,
                      isHindiAudio: _isHindiAudio,
                      showEpisodesButton: showTvControls,
                      currentEpisodeNumber: _currentEpisodeNumber,
                      volumeLevel: _volumeLevel,
                      movieBrightness: _movieBrightness,
                      controlsVisible: _controlsVisible,
                      onMinimize: () => _setOrientation(false),
                      onAudioTap: () { _keepControlsAlive(); showAudioSelectionSheet(
                        context: context,
                        isHindiAudio: _isHindiAudio,
                        isNativeHindiMovie: widget.movie.isHindi,
                        onChangeLanguage: _changeAudioLanguage,
                        onSelectSpanish: _selectSpanishAudio,
                      ); },
                      onEpisodesTap: () { _keepControlsAlive(); showEpisodeSelectionSheet(
                        context: context,
                        movie: widget.movie,
                        movieId: widget.movie.id,
                        seasonNumber: widget.seasonNumber ?? 1,
                        initialEpisodes: _episodes,
                        currentEpisodeNumber: _currentEpisodeNumber,
                        onEpisodesLoaded: (eps) {
                          if (mounted) setState(() => _episodes = eps);
                        },
                        onSelectEpisode: _switchEpisode,
                        servers: _visibleServers,
                        currentServerIndex: _visibleSelectedIndex,
                        isHindiAudio: _isHindiAudio,
                        onHindiDownloadEpisode:
                            _downloadHindiEpisodeFromList,
                      ); },
                      onVolumeBrightnessTap: () { _keepControlsAlive(); showVolumeBrightnessSheet(
                        context: context,
                        initialVolume: _volumeLevel,
                        initialBrightness: _movieBrightness,
                        onVolumeChanged: _setVolume,
                              volumeListenable: _volumeNotifier,
                        onBrightnessChanged: _setBrightness,
                      ); },
                      onServerTap: () { _keepControlsAlive(); _openServerSheet(); },
                      onDownloadTap: _isOfflineMode
                          ? null
                          : () { _keepControlsAlive(); _downloadCurrentServer(); },
                    ),

                  if (_contentNotFound &&
                      !_allMirrorsExhausted &&
                      !_isOfflineMode &&
                      !_failoverBannerDismissed)
                    Positioned(
                      // Finding 106: below the landscape bar
                      // (top:0, ~64 high) instead of covering its
                      // title/chips.
                      top: isLandscape ? 76 : 8,
                      left: 16,
                      right: 16,
                      child: PlayerFailoverBanner(
                        currentServerIndex: _visibleSelectedIndex,
                        totalServers: _visibleServers.length,
                        errorReason: _lastErrorReason,
                        onRetry: _retryCurrentServer,
                        onDismiss: () => setState(
                            () => _failoverBannerDismissed = true),
                        onOpenServers: _openServerSheet,
                        onSwitchNext: () {
                          final indices = _visibleServerIndices;
                          if (indices.isEmpty) return;
                          final pos = indices.indexOf(_selectedServerIndex);
                          final nextIdx =
                              indices[(pos + 1) % indices.length];
                          _switchServer(nextIdx);
                        },
                      ),
                    ),

                  if (_allMirrorsExhausted)
                    Positioned.fill(
                      child: PlayerUnavailableView(
                        movieTitle: widget.movie.title,
                        reason: _lastErrorReason ??
                            'None of the streaming mirrors returned a playable source.',
                        hasServers: _currentServers.isNotEmpty && !_isOfflineMode,
                        onRetry: _retryCurrentServer,
                        onChooseServer: _openServerSheet,
                        onOpenProviders: _openProvidersSearch,
                        onBack: () {
                          if (isLandscape) {
                            _setOrientation(false);
                          } else {
                            Navigator.of(context).maybePop();
                          }
                        },
                      ),
                    ),

                  if (_showEndScreen)
                    Positioned.fill(
                      child: Container(
                        color: Colors.black.withValues(alpha: 0.88),
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.check_circle_rounded,
                                    color: Color(0xFFE50914), size: 52),
                                const SizedBox(height: 14),
                                Text(
                                  widget.movie.mediaType == 'tv'
                                      ? 'Episode khatam ho gaya'
                                      : 'Movie khatam ho gayi',
                                  style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 20,
                                      fontWeight: FontWeight.bold),
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 8),
                                const Text(
                                  'Kuch na chuna to 2 minute mein player khud band ho jayega.',
                                  style: TextStyle(
                                      color: Color(0xFF9EA3AE), fontSize: 13),
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 22),
                                if (_nextEpisode != null) ...[
                                  SizedBox(
                                    width: 280,
                                    child: ElevatedButton.icon(
                                      style: ElevatedButton.styleFrom(
                                          backgroundColor:
                                              const Color(0xFFE50914),
                                          foregroundColor: Colors.white,
                                          padding: const EdgeInsets.symmetric(
                                              vertical: 14)),
                                      onPressed: () {
                                        final ep = _nextEpisode!;
                                        _inactivityTimer?.cancel();
                                        setState(() => _showEndScreen = false);
                                        _audioChannel.invokeMethod(
                                            'keepScreenOn',
                                            {'enabled': true}).catchError((_) {});
                                        _switchEpisode(ep);
                                      },
                                      icon: const Icon(Icons.skip_next_rounded),
                                      label: Text(
                                          'Next Episode ${_nextEpisode!.episodeNumber} dekho'),
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                ],
                                SizedBox(
                                  width: 280,
                                  child: OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                        foregroundColor: Colors.white,
                                        side: const BorderSide(
                                            color: Color(0xFF3A4152)),
                                        padding: const EdgeInsets.symmetric(
                                            vertical: 14)),
                                    onPressed: _replayFromStart,
                                    icon: const Icon(Icons.replay_rounded),
                                    label: const Text('Dobara dekho'),
                                  ),
                                ),
                                const SizedBox(height: 12),
                                SizedBox(
                                  width: 280,
                                  child: TextButton(
                                    onPressed: () =>
                                        Navigator.of(context).pop(),
                                    child: const Text('Wapas jao',
                                        style: TextStyle(
                                            color: Color(0xFF9EA3AE))),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),

                  if (widget.movie.isUpcoming)
                    Positioned(
                      bottom: 20,
                      left: 16,
                      right: 16,
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.85),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.amber),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.info_outline,
                                color: Colors.amber, size: 20),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Release Date: ${widget.movie.releaseDate ?? widget.movie.year}. Digital stream unlocks upon official release.',
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 12),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}


class _RaceAttempt {
  final int index;
  final WebViewController controller;
  final Completer<int> completer;
  final DateTime startedAt;
  final bool isVisible;
  final int slot;
  Timer? timer;
  bool settled = false;
  bool started = false;

  _RaceAttempt({
    required this.index,
    required this.controller,
    required this.completer,
    required this.startedAt,
    required this.isVisible,
    required this.slot,
  });
}
