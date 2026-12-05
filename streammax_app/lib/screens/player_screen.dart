import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../models/movie.dart';
import '../services/api_service.dart';
import '../services/download_service.dart';
import '../services/firebase_service.dart';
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
  });

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  static const MethodChannel _audioChannel =
      MethodChannel('com.waiz.streammax/audio');

  late int _selectedServerIndex;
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

  @override
  void initState() {
    super.initState();
    _initSystemVolume();
    _selectedServerIndex = 0;
    _currentServers = List.from(widget.servers);

    _isHindiAudio =
        widget.initialHindiAudio || widget.movie.prefersHindiDubByDefault;

    _currentEpisodeNumber = widget.episodeNumber;
    _currentEpisodeTitle = widget.episodeTitle;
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
  void dispose() {
    try {
      _audioChannel.invokeMethod('setInterceptVolumeKeys', {'enabled': false});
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
            });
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
  function add(u){ if(u && typeof u === 'string' && found.indexOf(u) === -1) found.push(u); }
  try {
    var vids = document.querySelectorAll('video');
    for (var j = 0; j < vids.length; j++) { add(vids[j].currentSrc); add(vids[j].src); }
  } catch(e) {}
  try {
    var entries = performance.getEntriesByType('resource') || [];
    for (var i = 0; i < entries.length; i++) {
      var n = entries[i].name || '';
      if (n.indexOf('.m3u8') !== -1 || n.indexOf('.mp4') !== -1) add(n);
    }
  } catch(e) {}
  // The playing <video> element's own source is the strongest signal;
  // otherwise take the most recently fetched HLS playlist, then an MP4.
  // Bare .ts segments are useless alone: they cannot rebuild the playlist.
  var hls = null, mp4 = null;
  for (var k = 0; k < found.length; k++) {
    var u = found[k].split('#')[0].split('?')[0].toLowerCase();
    if (u.indexOf('.m3u8') !== -1) { hls = found[k]; }
    else if (u.indexOf('.mp4') !== -1) { if (!mp4) mp4 = found[k]; }
  }
  return hls || mp4 || '';
})()
''');
      final url = (raw as String?)?.trim() ?? '';
      if (url.isEmpty) return null;
      return DownloadService.isValidHttpUrl(url) ? url : null;
    } catch (e) {
      debugPrint('[PlayerScreen] Stream capture failed: $e');
      return null;
    }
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
      onSelectServer: (server, index) async {
        if (!mounted) return;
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
          final captured = await _capturePlayingStreamUrl();
          if (captured != null) {
            result = await DownloadService().startDownload(
              widget.movie,
              downloadUrl: captured,
              season: season,
              episode: episode,
              episodeTitle: epTitle,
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
            v.play().catch(function() {
              v.muted = true;
              v.play().catch(function(){});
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
            if (!v.paused && v.currentTime > 0 && window.StreamMaxBridge) {
              window.StreamMaxBridge.postMessage('PLAYBACK_STARTED');
            }
          }
        }
        setInterval(monitorPlay, 800);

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

  Future<void> _switchEpisode(Episode ep) async {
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
    setState(() {
      _currentServers = resolved.servers;
      _netMirrorStreamUrl = resolved.netMirrorUrl;
      _movieBoxStreamUrl = resolved.movieBoxUrl;
      _selectedServerIndex = 0;
    });

    if (resolved.servers.isEmpty) {
      setState(() {
        _isLoading = false;
        _allMirrorsExhausted = true;
        _lastErrorReason = 'No servers returned for S${ep.seasonNumber} E${ep.episodeNumber}.';
      });
      return;
    }

    _startWatchdogTimer();
    _loadActiveStream(resolved.servers.first.url);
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
                                  Text('Change Mirror',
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
