import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../models/movie.dart';
import '../services/api_service.dart';
import '../services/download_service.dart';
import '../services/firebase_service.dart';
import '../services/watch_history_service.dart';
import '../services/player/ad_blocker_service.dart';
import '../services/player/stream_resolver_service.dart';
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

class PlayerScreen extends StatefulWidget {
  final Movie movie;
  final List<StreamServer> servers;
  final String? localFilePath;
  final String? episodeTitle;
  final int? seasonNumber;
  final int? episodeNumber;
  final bool initialHindiAudio;
  final List<Episode>? allEpisodes;

  /// Start downloading the playing stream as soon as playback begins
  /// (detail-screen Hindi download button: one tap, direct download).
  final bool autoDownloadOnPlay;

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
    this.autoDownloadOnPlay = false,
  });

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen>
    with WidgetsBindingObserver {
  static const MethodChannel _audioChannel =
      MethodChannel('com.waiz.streammax/audio');

  late int _selectedServerIndex;
  bool _autoDownloadDone = false;

  /// Hindi Watch server tapped in the download sheet while another
  /// server was playing: switch to it, then auto-download on playback.
  bool _pendingAutoDownload = false;
  late List<StreamServer> _currentServers;
  late final WebViewController _webController;
  final WebViewPlayerService _webPlayerService = WebViewPlayerService();

  bool _isLoading = true;
  bool _hasLoadedSuccessfully = false;
  bool _playbackStarted = false;
  bool _isOfflineMode = false;
  bool _isLandscape = false;
  bool _isHindiAudio = false;
  int _fallbackAttempts = 0;
  bool _userPinnedServer = false;
  int _activeLoadToken = 0;
  String? _activeStreamCleanUrl;

  String? _netMirrorStreamUrl;
  String? _movieBoxStreamUrl;
  int? _currentEpisodeNumber;
  String? _currentEpisodeTitle;
  List<Episode>? _episodes;

  double _volumeLevel = 1.0;
  bool _showVolumeHud = false;
  Timer? _volumeHudTimer;

  double _movieBrightness = 1.0;
  bool _showBrightnessHud = false;
  Timer? _brightnessHudTimer;

  bool _controlsVisible = true;
  Timer? _hideControlsTimer;
  bool _contentNotFound = false;
  bool _allMirrorsExhausted = false;
  String? _lastErrorReason;
  Timer? _loadWatchdogTimer;

  // ── Resume / watch history (local only, no server changes) ──────────
  Timer? _progressTimer;
  double _resumePositionSeconds = 0;
  bool _resumeSeekApplied = false;
  bool _resumeSeekInFlight = false;
  bool _resumeSeekFailed = false;
  double _lastKnownPositionSeconds = 0;
  double _lastKnownDurationSeconds = 0;
  double _lastSavedPositionSeconds = -1;
  int? _progressSeason;
  int? _progressEpisode;
  String? _progressEpisodeTitle;

  @override
  void initState() {
    super.initState();
    // Keep the screen on while watching (friend's phone kept going
    // dark mid-movie: nothing held the screen awake).
    _audioChannel
        .invokeMethod('keepScreenOn', {'enabled': true}).catchError((_) {});
    _initSystemVolume();
    _selectedServerIndex = 0;
    _currentServers = List.from(widget.servers);
    _ensureGotHindiServer(widget.seasonNumber ?? 1);

    _isHindiAudio =
        widget.initialHindiAudio || widget.movie.prefersHindiDubByDefault;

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

    if ((_episodes == null || _episodes!.isEmpty) &&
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

    _isOfflineMode =
        widget.localFilePath != null && File(widget.localFilePath!).existsSync();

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

  Future<void> _loadResumePosition() async {
    try {
      final entry = await WatchHistoryService().getEntry(
        widget.movie.id,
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

  Future<({double position, double duration})?> _readVideoPosition() async {
    try {
      final raw = await _webController.runJavaScriptReturningResult(r'''
(function(){
  try {
    var v = document.querySelector('video');
    if (!v) return '';
    var d = isFinite(v.duration) ? v.duration : 0;
    return v.currentTime + ',' + d;
  } catch(e) { return ''; }
})()
''');
      final text = raw?.toString().replaceAll('"', '').trim() ?? '';
      final parts = text.split(',');
      if (parts.length != 2) return null;
      final position = double.tryParse(parts[0]);
      final duration = double.tryParse(parts[1]);
      if (position == null || duration == null) return null;
      return (position: position, duration: duration);
    } catch (_) {
      return null;
    }
  }

  Future<void> _pollAndSaveProgress() async {
    if (!mounted || !_playbackStarted) return;
    final pos = await _readVideoPosition();
    if (pos == null) return;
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
    // initState load may still be in flight on fast starts; re-read once.
    if (_resumePositionSeconds <= 10) await _loadResumePosition();
    if (_resumePositionSeconds <= 10) {
      _resumeSeekApplied = true;
      return;
    }
    _resumeSeekInFlight = true;
    try {
      for (var attempt = 0; attempt < 8; attempt++) {
        if (!mounted || _resumeSeekApplied) return;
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
              "try { var v = document.querySelector('video'); "
              "if (v) { v.currentTime = $target; } } catch(e) {}",
            );
            await Future<void>.delayed(const Duration(milliseconds: 700));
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
      _resumeSeekInFlight = false;
    }
  }

  Future<void> _initSystemVolume() async {
    _audioChannel.setMethodCallHandler((call) async {
      if (call.method == 'onVolumeChanged') {
        final vol = (call.arguments as num?)?.toDouble() ?? 1.0;
        if (mounted) {
          setState(() {
            _volumeLevel = vol.clamp(0.0, 1.0);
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
      }
    } catch (e) {
      debugPrint('Audio channel init notice: $e');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _saveProgressNow(force: true);
    }
  }

  @override
  void dispose() {
    _progressTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _saveProgressNow(force: true);
    try {
      _audioChannel.invokeMethod('setInterceptVolumeKeys', {'enabled': false});
      _audioChannel.invokeMethod('keepScreenOn', {'enabled': false});
      _audioChannel.setMethodCallHandler(null);
    } catch (_) {}
    _hideControlsTimer?.cancel();
    _loadWatchdogTimer?.cancel();
    _volumeHudTimer?.cancel();
    _brightnessHudTimer?.cancel();
    _webPlayerService.stopOfflineLoopback();
    _webController.loadRequest(Uri.parse('about:blank')).catchError((_) {});
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _resetControlsTimer() {
    _hideControlsTimer?.cancel();
    _hideControlsTimer = Timer(const Duration(milliseconds: 3500), () {
      if (mounted && _controlsVisible) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _toggleOrientation() {
    setState(() {
      _isLandscape = !_isLandscape;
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
          var v = document.querySelector('video');
          if (v) { v.style.width = '100vw'; v.style.height = '100vh'; v.style.objectFit = 'contain'; }
          var fsBtn = document.querySelector('.vjs-fullscreen-control, button[title*="Fullscreen"], button[aria-label*="Fullscreen"], .jw-icon-fullscreen');
          if (fsBtn) fsBtn.click();
        } catch(e) {}
      ''').catchError((_) {});
    } else {
      _hideControlsTimer?.cancel();
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      _webController.runJavaScript('''
        try {
          if (document.fullscreenElement || document.webkitFullscreenElement) {
            if (document.exitFullscreen) document.exitFullscreen();
            else if (document.webkitExitFullscreen) document.webkitExitFullscreen();
          }
          var v = document.querySelector('video');
          if (v) { v.style.width = '100%'; v.style.height = '100%'; v.style.objectFit = 'contain'; }
        } catch(e) {}
      ''').catchError((_) {});
    }
  }

  void _initPlayer() {
    _webController = WebViewPlayerService.createController(
      onBridgeMessage: (msg) {
        if (!mounted) return;
        if (msg == 'PLAYBACK_STARTED') {
          _loadWatchdogTimer?.cancel();
          if ((widget.autoDownloadOnPlay && !_autoDownloadDone) ||
              _pendingAutoDownload) {
            _autoDownloadDone = true;
            _pendingAutoDownload = false;
            Future.delayed(const Duration(seconds: 2), () {
              if (mounted) _downloadPlayingStream();
            });
          }
          _maybeApplyResumeSeek();
          setState(() {
            _playbackStarted = true;
            _hasLoadedSuccessfully = true;
            _contentNotFound = false;
            _allMirrorsExhausted = false;
            _lastErrorReason = null;
            _isLoading = false;
          });
        } else if (msg == 'EMBED_CONTAINER_READY') {
          _loadWatchdogTimer?.cancel();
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
          if (!_playbackStarted) {
            _handleAutoFallback(reason, allowWhenLoaded: true);
          } else {
            setState(() {
              _contentNotFound = true;
              _lastErrorReason = reason;
            });
          }
        } else if (msg == 'ENTER_FULLSCREEN' && !_isLandscape) {
          _toggleOrientation();
        } else if (msg == 'EXIT_FULLSCREEN' && _isLandscape) {
          _toggleOrientation();
        }
      },
    );

    if (_isOfflineMode) {
      _startOfflinePlayback();
    } else {
      _setupStreamingController();
    }
  }

  Future<void> _startOfflinePlayback() async {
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
    final isHls = localPath.toLowerCase().endsWith('.m3u8');
    String? streamUrl;
    String html;
    if (isHls) {
      // Downloaded HLS: serve the whole folder (playlist + segments) so
      // the player can fetch the playlist and every segment.
      streamUrl =
          await _webPlayerService.startOfflineHlsLoopback(file.parent);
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
        onPageStarted: (_) {
          if (mounted) setState(() => _isLoading = false);
        },
        onPageFinished: (_) {
          if (mounted) {
            setState(() {
              _isLoading = false;
              _hasLoadedSuccessfully = true;
              _playbackStarted = true;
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
  bool _isHindiWatchServer(String url) {
    final u = url.toLowerCase();
    return u.contains('hdplay4u.tv') || u.contains('play4u.org');
  }

  bool get _currentIsHindiWatchServer =>
      _selectedServerIndex >= 0 &&
      _selectedServerIndex < _currentServers.length &&
      _isHindiWatchServer(_currentServers[_selectedServerIndex].url);

  String _withStreamReferer(String url) {
    if (url.contains('/range/') && !url.contains('#referer=')) {
      final host = _currentIsHindiWatchServer &&
              _currentServers[_selectedServerIndex]
                  .url
                  .toLowerCase()
                  .contains('play4u.org')
          ? 'https://play4u.org/'
          : 'https://hdplay4u.tv/';
      return '$url#referer=$host';
    }
    return url;
  }

  /// Downloads the stream that is playing right now (captured live
  /// HLS), with Hindi audio preference for GOT. Used by the detail
  /// screen's one-tap Hindi download.
  Future<void> _downloadPlayingStream() async {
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
      captured = await _capturePlayingStreamUrl();
      if (captured == null) {
        await Future.delayed(const Duration(seconds: 2));
      }
    }
    if (!mounted) return;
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
      season: isTv ? (widget.seasonNumber ?? 1) : null,
      episode: isTv
          ? (_currentEpisodeNumber ?? widget.episodeNumber ?? 1)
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
  Future<void> _castToTv() async {
    final messenger = ScaffoldMessenger.of(context);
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
      final result = await channel.invokeMethod<String>('cast', {
        'url': url,
        'title': widget.movie.title,
        'poster': widget.movie.posterUrl ?? '',
        'contentType':
            lower.endsWith('.m3u8') ? 'application/x-mpegURL' : 'video/mp4',
        'positionMs': (_lastKnownPositionSeconds * 1000).round(),
      });
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(result == 'playing'
              ? 'TV par play ho raha hai'
              : 'TV select karo, video wahan chalegi'),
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
    if (_currentServers.any((s) => _isHindiWatchServer(s.url))) return;
    final s = season.clamp(1, 8).toString().padLeft(2, '0');
    _currentServers = [
      ..._currentServers,
      StreamServer(
        id: 9002,
        name: '🇮🇳 Hindi — HDHub4u Watch (Season $season Full)',
        quality: 'Hindi',
        url: 'https://hdplay4u.tv/series/tt0944947/s-$s',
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
    await showDownloadServerSheet(
      context: context,
      servers: _currentServers,
      currentServerIndex: currentIndex,
      extraRowTitle: widget.movie.id == 1399
          ? '🇮🇳 Hindi — All Seasons Full Episodes'
          : null,
      extraRowSubtitle:
          'HDHub4u se Season 1-8 Hindi download / watch, ek hi jagah',
      watchOnlyDownloadsDirectly: true,
      onExtraRowTap: widget.movie.id == 1399
          ? () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => ProviderSearchScreen(
                    initialQuery: widget.movie.title,
                    movie: widget.movie,
                    initialProvider: 'hdhub4u',
                  ),
                ),
              )
          : null,
      onSelectServer: (server, index) async {
        if (!mounted) return;
        // Hindi Watch server tapped while another server is playing:
        // there is no live Hindi stream to capture yet. Switch to the
        // Hindi server and auto-download once playback starts.
        if (server != null &&
            index != currentIndex &&
            _isHindiWatchServer(server.url)) {
          _pendingAutoDownload = true;
          _switchServer(index);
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

  void _startWatchdogTimer() {
    _loadWatchdogTimer?.cancel();
    final loadToken = _activeLoadToken;
    _loadWatchdogTimer = Timer(const Duration(seconds: 22), () {
      if (mounted &&
          loadToken == _activeLoadToken &&
          !_playbackStarted &&
          !_hasLoadedSuccessfully) {
        setState(() {
          _isLoading = false;
          _contentNotFound = true;
          _lastErrorReason ??= 'Server timed out responding';
        });
      }
    });
  }

  void _setupStreamingController() {
    _contentNotFound = false;
    _allMirrorsExhausted = false;
    _playbackStarted = false;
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

    _webController.setNavigationDelegate(
      NavigationDelegate(
        onPageStarted: (url) {
          if (!mounted || url == 'about:blank') return;
          if (!_playbackStarted && !_hasLoadedSuccessfully) {
            setState(() => _isLoading = true);
          }
          _injectAdBlocker();
        },
        onPageFinished: (url) {
          if (!mounted || url == 'about:blank') return;
          _loadWatchdogTimer?.cancel();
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
          if (isPrimaryRequest &&
              code >= 400 &&
              !_playbackStarted &&
              !_hasLoadedSuccessfully) {
            _handleAutoFallback('Server returned HTTP $code');
          }
        },
        onWebResourceError: (WebResourceError error) {
          if (!mounted) return;
          if (error.isForMainFrame == true &&
              !_playbackStarted &&
              !_hasLoadedSuccessfully) {
            _handleAutoFallback('Connection error (${error.description})');
          }
        },
        onNavigationRequest: (NavigationRequest request) {
          if (!request.isMainFrame) {
            if (!AdBlockerService.isSafeSubframeUrl(request.url)) {
              debugPrint('[AdBlocker] Blocked ad/unsafe subframe: ${request.url}');
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          }

          if (!AdBlockerService.isTrustedNavigationUrl(request.url)) {
            debugPrint('[AdBlocker] Blocked untrusted redirect: ${request.url}');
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
          }
          return NavigationDecision.navigate;
        },
      ),
    );

    final activeUrl = _currentServers[_selectedServerIndex].url;
    _loadActiveStream(activeUrl);
  }

  void _injectAdBlocker() {
    _webController
        .runJavaScript(
          AdBlockerService.buildAdBlockScript(preferHindiAudio: _isHindiAudio),
        )
        .catchError((_) {});
  }

  void _injectVideoMonitor() {
    _webController.runJavaScript('''
      try {
        function kickstart() {
          var v = document.querySelector('video');
          if (v && v.paused && v.currentTime === 0) {
            v.muted = false;
            v.volume = 1;
            v.play().catch(function() {
              v.muted = true;
              v.play().then(function() {
                // Autoplay needed mute to start; turn sound back on
                // as soon as playback is running.
                setTimeout(function() {
                  v.muted = false;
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
          var videos = document.querySelectorAll('video');
          for (var i = 0; i < videos.length; i++) {
            var v = videos[i];
            if (!v._smTracked) {
              v._smTracked = true;
              v.addEventListener('playing', function() {
                if (window.StreamMaxBridge) window.StreamMaxBridge.postMessage('PLAYBACK_STARTED');
              });
              v.addEventListener('timeupdate', function() {
                if (v.currentTime > 0.5 && window.StreamMaxBridge) {
                  window.StreamMaxBridge.postMessage('PLAYBACK_STARTED');
                }
              });
            }
            if (!v.paused && v.currentTime > 0) {
              // Sound must stay ON on every server: players often start
              // muted for autoplay and never unmute themselves.
              if (v.muted) v.muted = false;
              if (v.volume === 0) v.volume = 1;
              if (window.StreamMaxBridge) {
                window.StreamMaxBridge.postMessage('PLAYBACK_STARTED');
              }
            }
          }
        }
        setInterval(monitorPlay, 2000);

        function checkContent() {
          var b = document.body ? (document.body.innerText || '') : '';
          var t = document.title || '';
          var hasCaptcha = !!document.querySelector('.captcha-button, .g-recaptcha, .h-captcha');
          if (hasCaptcha ||
              b.includes("We Couldn't Find This Content") ||
              b.includes("Please check back another time") ||
              b.includes("Video not found") ||
              b.includes("404 Not Found") ||
              b.includes("Cannot GET /") ||
              b.includes("Episode Is Not Available") ||
              b.includes("Media not found") ||
              t.includes("Media not found")) {
            if (window.StreamMaxBridge) {
              window.StreamMaxBridge.postMessage("CONTENT_NOT_FOUND");
            }
          } else if (document.querySelector('iframe, video, .jwplayer, .video-js, #player')) {
            if (window.StreamMaxBridge) {
              window.StreamMaxBridge.postMessage("EMBED_CONTAINER_READY");
            }
          }
        }
        setTimeout(checkContent, 1200);
        setTimeout(checkContent, 2800);
      } catch(e) {}
    ''').catchError((_) {});
  }

  void _loadActiveStream(String url) {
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
      _webController.loadRequest(uri);
    }
  }

  void _handleAutoFallback(String reason, {bool allowWhenLoaded = false}) {
    // Offline playback must never fall back to online servers: with
    // Wi-Fi off that only produces a confusing internet error and ad
    // pages instead of the downloaded file.
    if (_isOfflineMode) {
      _loadWatchdogTimer?.cancel();
      if (mounted) {
        setState(() {
          _isLoading = false;
          _allMirrorsExhausted = true;
          _lastErrorReason =
              'Downloaded file is phone par nahi chal rahi (codec masla ho sakta hai). Dobara download karke dekho.';
        });
      }
      return;
    }
    if (_playbackStarted) return;
    if (_hasLoadedSuccessfully && !allowWhenLoaded) return;

    // Never auto-override a server the user explicitly selected.
    if (_userPinnedServer) {
      _loadWatchdogTimer?.cancel();
      if (mounted) {
        setState(() {
          _isLoading = false;
          _contentNotFound = true;
          _lastErrorReason = reason;
        });
      }
      return;
    }

    _lastErrorReason = reason;

    if (_fallbackAttempts >= _currentServers.length - 1) {
      _loadWatchdogTimer?.cancel();
      if (mounted) {
        setState(() {
          _isLoading = false;
          _contentNotFound = true;
          _allMirrorsExhausted = true;
        });
      }
      return;
    }

    _fallbackAttempts++;
    final nextIndex = (_selectedServerIndex + 1) % _currentServers.length;
    if (nextIndex != _selectedServerIndex && mounted) {
      _switchServer(nextIndex, auto: true);
    }
  }

  void _switchServer(int index, {bool auto = false}) {
    if (index < 0 || index >= _currentServers.length) return;
    _prepareResumeForReload();
    _activeLoadToken++;
    _loadWatchdogTimer?.cancel();
    setState(() {
      _selectedServerIndex = index;
      _isLoading = true;
      _hasLoadedSuccessfully = false;
      _playbackStarted = false;
      _contentNotFound = false;
      _allMirrorsExhausted = false;
      _lastErrorReason = null;
      if (!auto) {
        _userPinnedServer = true;
        _fallbackAttempts = 0;
      }
    });
    _startWatchdogTimer();
    _loadActiveStream(_currentServers[index].url);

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
                ? 'Auto-connecting: Server ${index + 1}...'
                : 'Switched to Server ${index + 1}',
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
      });
      _startOfflinePlayback();
      return;
    }
    _fallbackAttempts = 0;
    _switchServer(_selectedServerIndex, auto: false);
  }

  /// HD Hindi download picked from the episode list: switch to that
  /// episode on the Play4u Hindi server; playback start then triggers
  /// the live-stream download (same path as the download sheet).
  void _downloadHindiEpisodeFromList(Episode ep) {
    if (ep.episodeNumber == _currentEpisodeNumber) {
      final idx =
          _currentServers.indexWhere((s) => _isHindiWatchServer(s.url));
      if (idx >= 0) {
        if (idx == _selectedServerIndex) {
          _downloadPlayingStream();
        } else {
          _pendingAutoDownload = true;
          _switchServer(idx);
        }
        return;
      }
    }
    _switchEpisode(ep, hindiDownload: true);
  }

  Future<void> _switchEpisode(Episode ep,
      {bool hindiDownload = false}) async {
    // Save the outgoing episode's progress before switching identity.
    await _pollAndSaveProgress();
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
    _activeLoadToken++;
    _loadWatchdogTimer?.cancel();
    setState(() {
      _currentEpisodeNumber = ep.episodeNumber;
      _currentEpisodeTitle = 'S${ep.seasonNumber} E${ep.episodeNumber}: ${ep.name}';
      _isLoading = true;
      _hasLoadedSuccessfully = false;
      _playbackStarted = false;
      _userPinnedServer = false;
      _fallbackAttempts = 0;
      _contentNotFound = false;
      _allMirrorsExhausted = false;
      _lastErrorReason = null;
    });

    final resolved = await StreamResolverService.resolveServers(
      widget.movie,
      isTv: true,
      season: ep.seasonNumber,
      episode: ep.episodeNumber,
      isHindiAudio: _isHindiAudio,
    );

    if (!mounted) return;
    var startIndex = 0;
    setState(() {
      _currentServers = resolved.servers;
      _ensureGotHindiServer(ep.seasonNumber);
      _netMirrorStreamUrl = resolved.netMirrorUrl;
      _movieBoxStreamUrl = resolved.movieBoxUrl;
      if (hindiDownload) {
        final hindiIdx =
            _currentServers.indexWhere((s) => _isHindiWatchServer(s.url));
        if (hindiIdx >= 0) {
          startIndex = hindiIdx;
          _pendingAutoDownload = true;
        }
      }
      _selectedServerIndex = startIndex;
    });
    if (hindiDownload && !_pendingAutoDownload && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Is episode ka Hindi server nahi mila.'),
          backgroundColor: Color(0xFF131720),
          duration: Duration(seconds: 3),
        ),
      );
    }

    if (resolved.servers.isEmpty) {
      setState(() {
        _isLoading = false;
        _allMirrorsExhausted = true;
        _lastErrorReason = 'No servers returned for S${ep.seasonNumber} E${ep.episodeNumber}.';
      });
      return;
    }

    _startWatchdogTimer();
    _loadActiveStream(_currentServers[startIndex].url);
  }

  void _setVolume(double vol) {
    final clamped = vol.clamp(0.0, 1.0);
    setState(() {
      _volumeLevel = clamped;
      _showVolumeHud = true;
      _showBrightnessHud = false;
    });
    _audioChannel.invokeMethod('setVolume', {'volume': clamped}).catchError((_) {});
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

  Future<void> _changeAudioLanguage(bool isHindi) async {
    if (_isHindiAudio == isHindi) return;
    setState(() => _isHindiAudio = isHindi);

    final activeUrl = _currentServers.isNotEmpty
        ? _currentServers[_selectedServerIndex].url
        : '';

    if (activeUrl.contains('.m3u8')) {
      final langPrefix = isHindi ? 'hin' : 'eng';
      _webController
          .runJavaScript(
            'if(window.selectAudioByLang) window.selectAudioByLang("$langPrefix");',
          )
          .catchError((_) {});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            backgroundColor: const Color(0xF0131720),
            content: Text(
              isHindi ? 'Hindi Dubbed track requested' : 'English Original Audio active',
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      }
      return;
    }

    _prepareResumeForReload();
    _activeLoadToken++;
    _loadWatchdogTimer?.cancel();
    setState(() {
      _isLoading = true;
      _hasLoadedSuccessfully = false;
      _playbackStarted = false;
      _userPinnedServer = false;
      _fallbackAttempts = 0;
      _contentNotFound = false;
      _allMirrorsExhausted = false;
      _lastErrorReason = null;
    });

    final resolved = await StreamResolverService.resolveServers(
      widget.movie,
      isTv: widget.movie.mediaType == 'tv',
      season: widget.seasonNumber ?? 1,
      episode: widget.episodeNumber ?? 1,
      isHindiAudio: isHindi,
    );

    if (!mounted) return;
    setState(() {
      _netMirrorStreamUrl = resolved.netMirrorUrl ?? _netMirrorStreamUrl;
      _movieBoxStreamUrl = resolved.movieBoxUrl ?? _movieBoxStreamUrl;
      _currentServers = resolved.servers;
      _ensureGotHindiServer(widget.seasonNumber ?? 1);
      _selectedServerIndex = 0;
    });

    if (_currentServers.isNotEmpty) {
      _startWatchdogTimer();
      _loadActiveStream(_currentServers.first.url);
    } else {
      setState(() {
        _isLoading = false;
        _allMirrorsExhausted = true;
        _lastErrorReason = 'No streams resolved for selected language.';
      });
    }
  }

  void _openProvidersSearch() {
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

    final activeServerName = _currentServers.isNotEmpty &&
            _selectedServerIndex < _currentServers.length
        ? _currentServers[_selectedServerIndex].name
        : 'Mirror 1';

    final showTvControls = widget.movie.mediaType == 'tv' ||
        widget.seasonNumber != null ||
        (_episodes != null && _episodes!.isNotEmpty);

    final showAudioBtn = !_isOfflineMode &&
        (widget.movie.id == 71446 ||
            widget.movie.isHindi ||
            widget.movie.isHindiDubbed ||
            widget.movie.isSouthIndian ||
            _isHindiAudio);

    return OrientationBuilder(
      builder: (context, orientation) {
        final isLandscape = orientation == Orientation.landscape;

        return PopScope(
          canPop: !isLandscape,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (isLandscape) _toggleOrientation();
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
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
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
                      if (showTvControls)
                        IconButton(
                          icon: const Icon(Icons.video_library_rounded,
                              color: Colors.white, size: 22),
                          tooltip: 'Episodes',
                          onPressed: () => showEpisodeSelectionSheet(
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
                            servers: _currentServers,
                            currentServerIndex: _selectedServerIndex,
                            isHindiAudio: _isHindiAudio,
                            onHindiDownloadEpisode:
                                _downloadHindiEpisodeFromList,
                          ),
                        ),
                      IconButton(
                        icon: const Icon(Icons.crop_rotate_rounded,
                            color: Colors.white, size: 22),
                        tooltip: 'Cinema Mode',
                        onPressed: _toggleOrientation,
                      ),
                      if (!_isOfflineMode)
                        IconButton(
                          icon: const Icon(Icons.cast_rounded,
                              color: Colors.white, size: 22),
                          tooltip: 'Cast to TV',
                          onPressed: _castToTv,
                        ),
                      if (!_isOfflineMode)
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
                            showAudioSelectionSheet(
                              context: context,
                              isHindiAudio: _isHindiAudio,
                              isNativeHindiMovie: widget.movie.isHindi,
                              onChangeLanguage: _changeAudioLanguage,
                              onSelectSpanish: () => _webController
                                  .runJavaScript(
                                    'if(window.selectAudioByLang) window.selectAudioByLang("spa");',
                                  )
                                  .catchError((_) {}),
                            );
                          } else if (val == 'volume') {
                            showVolumeBrightnessSheet(
                              context: context,
                              initialVolume: _volumeLevel,
                              initialBrightness: _movieBrightness,
                              onVolumeChanged: _setVolume,
                              onBrightnessChanged: _setBrightness,
                            );
                          } else if (val == 'server') {
                            showServerSelectionSheet(
                              context: context,
                              servers: _currentServers,
                              selectedIndex: _selectedServerIndex,
                              onSelectServer: _switchServer,
                            );
                          } else if (val == 'download') {
                            _openProvidersSearch();
                          } else if (val == 'reload') {
                            _retryCurrentServer();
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
                          if (!_isOfflineMode)
                            const PopupMenuItem(
                              value: 'download',
                              child: Row(
                                children: [
                                  Icon(Icons.file_download_outlined,
                                      color: Color(0xFF00E676), size: 18),
                                  SizedBox(width: 10),
                                  Text('Dual Audio Downloads',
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
            body: SafeArea(
              top: false,
              bottom: !isLandscape,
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
                    onBrightnessDelta: (d) =>
                        _setBrightness(_movieBrightness + d),
                    onVolumeDelta: (d) => _setVolume(_volumeLevel + d),
                  ),

                  if (isLandscape)
                    PlayerLandscapeBar(
                      title: title,
                      serverLabel: activeServerName,
                      selectedServerIndex: _selectedServerIndex,
                      isOfflineMode: _isOfflineMode,
                      showAudioButton: showAudioBtn,
                      isHindiAudio: _isHindiAudio,
                      showEpisodesButton: showTvControls,
                      currentEpisodeNumber: _currentEpisodeNumber,
                      volumeLevel: _volumeLevel,
                      movieBrightness: _movieBrightness,
                      controlsVisible: _controlsVisible,
                      onMinimize: _toggleOrientation,
                      onAudioTap: () => showAudioSelectionSheet(
                        context: context,
                        isHindiAudio: _isHindiAudio,
                        isNativeHindiMovie: widget.movie.isHindi,
                        onChangeLanguage: _changeAudioLanguage,
                        onSelectSpanish: () => _webController
                            .runJavaScript(
                              'if(window.selectAudioByLang) window.selectAudioByLang("spa");',
                            )
                            .catchError((_) {}),
                      ),
                      onEpisodesTap: () => showEpisodeSelectionSheet(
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
                        servers: _currentServers,
                        currentServerIndex: _selectedServerIndex,
                        isHindiAudio: _isHindiAudio,
                        onHindiDownloadEpisode:
                            _downloadHindiEpisodeFromList,
                      ),
                      onVolumeBrightnessTap: () => showVolumeBrightnessSheet(
                        context: context,
                        initialVolume: _volumeLevel,
                        initialBrightness: _movieBrightness,
                        onVolumeChanged: _setVolume,
                        onBrightnessChanged: _setBrightness,
                      ),
                      onServerTap: () => showServerSelectionSheet(
                        context: context,
                        servers: _currentServers,
                        selectedIndex: _selectedServerIndex,
                        onSelectServer: _switchServer,
                      ),
                      onDownloadTap:
                          _isOfflineMode ? null : _downloadCurrentServer,
                    ),

                  if (_contentNotFound && !_allMirrorsExhausted && !_isOfflineMode)
                    Positioned(
                      top: isLandscape ? 12 : 8,
                      left: 16,
                      right: 16,
                      child: PlayerFailoverBanner(
                        currentServerIndex: _selectedServerIndex,
                        totalServers: _currentServers.length,
                        errorReason: _lastErrorReason,
                        onRetry: _retryCurrentServer,
                        onOpenServers: () => showServerSelectionSheet(
                          context: context,
                          servers: _currentServers,
                          selectedIndex: _selectedServerIndex,
                          onSelectServer: _switchServer,
                        ),
                        onSwitchNext: () {
                          final nextIdx =
                              (_selectedServerIndex + 1) % _currentServers.length;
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
                        onChooseServer: () => showServerSelectionSheet(
                          context: context,
                          servers: _currentServers,
                          selectedIndex: _selectedServerIndex,
                          onSelectServer: _switchServer,
                        ),
                        onOpenProviders: _openProvidersSearch,
                      ),
                    ),

                  if (_isLoading)
                    Positioned.fill(
                      child: PlayerLoadingView(
                        isOfflineMode: _isOfflineMode,
                        serverName: activeServerName,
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
        );
      },
    );
  }
}
