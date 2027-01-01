import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../services/player/ad_blocker_service.dart';

/// TEMPORARY phone-test screen (2026-12-29).
///
/// Abdul tests the shortlisted candidate servers on his phone:
/// Hindi 11 + English best 15 + cloud-blocked 4 from the cloud test.
/// Each row opens Avengers: Endgame (TMDB 299534 / IMDb tt4154796)
/// on that server inside a WebView with the app ad-blocker, then he
/// marks the result. Results are saved locally and can be copied.
///
/// Remove later: delete this file and the "Server Test (TEST)" tile
/// in profile_screen.dart. Nothing else depends on it.
///
/// Note: this deliberately does NOT use PlayerScreen, because the
/// player's trusted-domain list would block most of these new
/// candidate domains before they could be tested. The same
/// AdBlockerService script and blocked-host rules are reused here.
class ServerTestScreen extends StatefulWidget {
  const ServerTestScreen({super.key});

  /// Finding 244: this is a developer test screen, not a user
  /// feature. It stays hidden and locked for every user: the
  /// profile tile only appears after a long-press on the
  /// "App Version" text (session-only, never persisted), and
  /// this screen itself refuses to show the server list while
  /// locked, so no navigation path can open it by accident.
  /// Debug builds start unlocked for development.
  static final ValueNotifier<bool> unlocked =
      ValueNotifier<bool>(kDebugMode);

  @override
  State<ServerTestScreen> createState() => _ServerTestScreenState();
}

class _TestServer {
  final String id;
  final String name;
  final String domain;
  final String pattern;
  final String cloudStatus; // PASS / SHELL / BLOCKED
  final String section;

  const _TestServer(
    this.id,
    this.name,
    this.domain,
    this.pattern,
    this.cloudStatus,
    this.section,
  );

  String get endgameUrl => pattern
      .replaceAll('{tmdb}', '299534')
      .replaceAll('{imdb}', 'tt4154796');
}

const List<_TestServer> _servers = [
  // ── Hindi Dubbed (11) ──────────────────────────────────────────
  _TestServer('play4u', 'Play4u (HD Hindi)', 'play4u.org',
      'https://play4u.org/{imdb}', 'PASS', 'Hindi Dubbed'),
  _TestServer('vumeto', 'VUMETO', 'player.vumeto.live',
      'https://player.vumeto.live/embed/movie/{tmdb}', 'PASS',
      'Hindi Dubbed'),
  _TestServer('nxsha-web', 'Nxsha', 'web.nxsha.app',
      'https://web.nxsha.app/embed/movie/{tmdb}', 'PASS', 'Hindi Dubbed'),
  _TestServer('vidrift', 'Vidrift', 'embed.vidrift.net',
      'https://embed.vidrift.net/embed/movie/{tmdb}', 'PASS',
      'Hindi Dubbed'),
  _TestServer('ollyembed', 'OllyEmbed', 'ollyembed.pages.dev',
      'https://ollyembed.pages.dev/movie/{tmdb}?server=06', 'SHELL',
      'Hindi Dubbed'),
  _TestServer('tgvid', 'TGVID', 'tgvidx.lovable.app',
      'https://tgvidx.lovable.app/embed/movie/{tmdb}?lang=hi', 'SHELL',
      'Hindi Dubbed'),
  _TestServer('apiplayer', 'APIPlayer.ru', 'apiplayer.ru',
      'https://apiplayer.ru/embed/movie/{tmdb}', 'SHELL', 'Hindi Dubbed'),
  _TestServer('videoply', 'VideoPly / Vidout', 'videoply.pages.dev',
      'https://videoply.pages.dev/index2/movie/{tmdb}', 'SHELL',
      'Hindi Dubbed'),
  _TestServer('zxcstream', 'ZxcStream', 'zxcstream.cc',
      'https://zxcstream.cc/player/movie/{tmdb}', 'SHELL', 'Hindi Dubbed'),
  _TestServer('vidqueen', 'VidQueen', 'player.vidqueen.st',
      'https://player.vidqueen.st/embed/movie/{tmdb}', 'SHELL',
      'Hindi Dubbed'),
  _TestServer('vidgold', 'VidGold', 'player.vidgold.net',
      'https://player.vidgold.net/embed/movie/{tmdb}', 'SHELL',
      'Hindi Dubbed'),

  // ── English Best (15) ──────────────────────────────────────────
  _TestServer('bingeapi', 'BingeAPI', 'bingeapi.st',
      'https://bingeapi.st/embed/movie/{tmdb}', 'PASS', 'English Best'),
  _TestServer('vidlink', 'VidLink', 'vidlink.pro',
      'https://vidlink.pro/movie/{tmdb}', 'PASS', 'English Best'),
  _TestServer('vidfast', 'VidFast', 'player.vidfast.vc',
      'https://player.vidfast.vc/movie/{tmdb}', 'PASS', 'English Best'),
  // Vidly refuses direct loads; it opens through the iframe
  // wrapper page (AdBlockerService.needsIframeWrapper).
  _TestServer('vidly', 'Vidly', 'vidly.pro',
      'https://vidly.pro/movie/{tmdb}', 'PASS', 'English Best'),
  _TestServer('2embed', '2Embed', 'www.2embed.cc',
      'https://www.2embed.cc/embed/{tmdb}', 'PASS', 'English Best'),
  _TestServer('streamflix', 'StreamFlix Embed', 'embed.streamflix.one',
      'https://embed.streamflix.one/embed/movie/{tmdb}', 'PASS',
      'English Best'),
  _TestServer('vidsrc-pk', 'VidSrc.pk', 'embed.vidsrc.pk',
      'https://embed.vidsrc.pk/movies/{tmdb}', 'PASS', 'English Best'),
  _TestServer('xpass', 'XPass', 'play.xpass.top',
      'https://play.xpass.top/e/movie/{tmdb}', 'PASS', 'English Best'),
  _TestServer('flaxmovies', 'FlaxMovies', 'flaxmovies.xyz',
      'https://flaxmovies.xyz/embed/movie/{tmdb}', 'PASS', 'English Best'),
  _TestServer('beamcube', 'BeamCube', 'embed.beamcube.top',
      'https://embed.beamcube.top/embed/movie/{tmdb}', 'PASS',
      'English Best'),
  _TestServer('catflix', 'CatFlix', 'catflix.mov',
      'https://catflix.mov/media/tmdb-movie-{tmdb}', 'PASS',
      'English Best'),
  _TestServer('hexa', 'Hexa', 'hexa.su',
      'https://hexa.su/watch/movie/{tmdb}', 'PASS', 'English Best'),
  _TestServer('cinemaos', 'CinemaOS', 'cinemaos.tech',
      'https://cinemaos.tech/player/{tmdb}', 'PASS', 'English Best'),
  _TestServer('vidsrc-buzz', 'VidSrc.buzz', 'vidsrc.buzz',
      'https://vidsrc.buzz/embed/movie/{tmdb}', 'PASS', 'English Best'),
  _TestServer('vidcore-net', 'VidCore.net', 'vidcore.net',
      'https://vidcore.net/movie/{tmdb}', 'PASS', 'English Best'),

  // ── Cloud Blocked — phone check (4) ────────────────────────────
  _TestServer('embedwave', 'EmbedWave', 'embedwave.cc',
      'https://embedwave.cc/embed/movie/{tmdb}', 'BLOCKED',
      'Cloud Blocked (phone check)'),
  _TestServer('xxiku', 'XXIKU', 'player.xxiku.com',
      'https://player.xxiku.com/embed/movie/{tmdb}', 'BLOCKED',
      'Cloud Blocked (phone check)'),
  _TestServer('vidmeth', 'VidMeth', 'vidmeth.pro',
      'https://vidmeth.pro/embed/movie/{tmdb}', 'BLOCKED',
      'Cloud Blocked (phone check)'),
  _TestServer('vixsrc', 'VixSrc', 'vixsrc.to',
      'https://vixsrc.to/movie/{tmdb}?autoPlay=true&lang=en', 'BLOCKED',
      'Cloud Blocked (phone check)'),
];

const List<String> _resultOptions = [
  'Sahi chala',
  'Hindi awaz ayi',
  'Ghalat movie',
  'Ads aye',
  'Nahi chala',
];

class _ServerTestScreenState extends State<ServerTestScreen> {
  static const String _prefsKey = 'server_test_results_v1';

  Map<String, String> _results = {};
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    // Finding 244: locked = nothing loads, nothing to test.
    if (ServerTestScreen.unlocked.value) _loadResults();
  }

  Future<void> _loadResults() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        _results = decoded.map((k, v) => MapEntry(k, v.toString()));
      } catch (_) {
        _results = {};
      }
    }
    if (mounted) {
      setState(() => _loaded = true);
    }
  }

  Future<void> _saveResult(String id, String result) async {
    setState(() => _results[id] = result);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, jsonEncode(_results));
  }

  Future<void> _testServer(_TestServer server) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _ServerTestPlayerPage(
          title: server.name,
          url: server.endgameUrl,
          preferHindiAudio: server.section == 'Hindi Dubbed',
        ),
      ),
    );
    if (!mounted) return;
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: const Color(0xFF131720),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${server.name} — result kya raha?',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: _resultOptions
                    .map(
                      (option) => ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFFE50914),
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () => Navigator.pop(ctx, option),
                        child: Text(option),
                      ),
                    )
                    .toList(),
              ),
            ],
          ),
        ),
      ),
    );
    if (picked != null) {
      await _saveResult(server.id, picked);
    }
  }

  Future<void> _copySummary() async {
    final buffer = StringBuffer()
      ..writeln('StreamMax Server Test results')
      ..writeln(
          'Tested: ${_results.length}/${_servers.length} (Avengers: Endgame)');
    String? currentSection;
    for (final server in _servers) {
      if (server.section != currentSection) {
        currentSection = server.section;
        buffer.writeln('\n$currentSection:');
      }
      final result = _results[server.id] ?? 'test nahi hua';
      buffer.writeln('- ${server.name} (${server.domain}): $result');
    }
    await Clipboard.setData(ClipboardData(text: buffer.toString()));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Results copy ho gaye — chat mein paste kar do'),
        backgroundColor: Color(0xFFE50914),
      ),
    );
  }

  Color _chipColor(String status) {
    switch (status) {
      case 'PASS':
        return const Color(0xFF34C759);
      case 'SHELL':
        return const Color(0xFFFFC107);
      default:
        return const Color(0xFFFF5252);
    }
  }

  IconData _resultIcon(String? result) {
    if (result == null) return Icons.radio_button_unchecked_rounded;
    if (result == 'Sahi chala' || result == 'Hindi awaz ayi') {
      return Icons.check_circle_rounded;
    }
    return Icons.cancel_rounded;
  }

  Color _resultColor(String? result) {
    if (result == null) return const Color(0xFF9EA3AE);
    if (result == 'Sahi chala' || result == 'Hindi awaz ayi') {
      return const Color(0xFF34C759);
    }
    return const Color(0xFFFF5252);
  }

  @override
  Widget build(BuildContext context) {
    // Finding 244: gate the screen itself, not just its tile.
    if (!ServerTestScreen.unlocked.value) {
      return Scaffold(
        backgroundColor: const Color(0xFF0B0E14),
        appBar: AppBar(
          backgroundColor: const Color(0xFF0B0E14),
          title: const Text('Server Test (TEST)'),
        ),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(32),
            child: Text(
              'This test screen is locked.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFF9EA3AE), fontSize: 13),
            ),
          ),
        ),
      );
    }
    final sections = <String>[];
    for (final server in _servers) {
      if (!sections.contains(server.section)) sections.add(server.section);
    }
    return Scaffold(
      backgroundColor: const Color(0xFF0B0E14),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0B0E14),
        title: const Text('Server Test (TEST)'),
        actions: [
          IconButton(
            icon: const Icon(Icons.copy_rounded),
            tooltip: 'Results copy karo',
            onPressed: _copySummary,
          ),
        ],
      ),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  'Test hue: ${_results.length}/${_servers.length}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Har server par Avengers: Endgame chalega. '
                  'Test dabao, video dekho, wapas aa kar result chuno. '
                  'Aakhir mein upar copy wala button daba kar result bhej do.',
                  style: TextStyle(color: Color(0xFFB0B7C3), fontSize: 13),
                ),
                const SizedBox(height: 16),
                for (final section in sections) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 10, bottom: 8),
                    child: Text(
                      section,
                      style: const TextStyle(
                        color: Color(0xFFE50914),
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  for (final server
                      in _servers.where((s) => s.section == section))
                    Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF131720),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFF202634)),
                      ),
                      child: ListTile(
                        leading: Icon(
                          _resultIcon(_results[server.id]),
                          color: _resultColor(_results[server.id]),
                        ),
                        title: Text(
                          server.name,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          _results[server.id] == null
                              ? server.domain
                              : '${server.domain} — ${_results[server.id]}',
                          style: const TextStyle(
                            color: Color(0xFF9EA3AE),
                            fontSize: 12,
                          ),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Chip(
                              label: Text(
                                server.cloudStatus,
                                style: const TextStyle(
                                  color: Colors.black,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              backgroundColor: _chipColor(server.cloudStatus),
                              visualDensity: VisualDensity.compact,
                            ),
                            const SizedBox(width: 8),
                            ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFFE50914),
                                foregroundColor: Colors.white,
                              ),
                              onPressed: () => _testServer(server),
                              child: const Text('Test'),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ],
            ),
    );
  }
}

/// Simple WebView player for one candidate server, reusing the app
/// ad-blocker script and blocked-host rules.
class _ServerTestPlayerPage extends StatefulWidget {
  final String title;
  final String url;
  final bool preferHindiAudio;

  const _ServerTestPlayerPage({
    required this.title,
    required this.url,
    required this.preferHindiAudio,
  });

  @override
  State<_ServerTestPlayerPage> createState() => _ServerTestPlayerPageState();
}

class _ServerTestPlayerPageState extends State<_ServerTestPlayerPage> {
  late final WebViewController _controller;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      // Same provider-dialog block as the real player: no native
      // JS alert/confirm/prompt popup from any frame.
      ..setOnJavaScriptAlertDialog((request) async {})
      ..setOnJavaScriptConfirmDialog((request) async => false)
      ..setOnJavaScriptTextInputDialog((request) async => '')
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (mounted) setState(() => _loading = true);
          },
          onPageFinished: (_) async {
            if (mounted) setState(() => _loading = false);
            try {
              await _controller.runJavaScript(
                AdBlockerService.buildAdBlockScript(
                  preferHindiAudio: widget.preferHindiAudio,
                ),
              );
            } catch (_) {}
          },
          onNavigationRequest: (request) {
            if (AdBlockerService.isExplicitlyBlockedUrl(request.url)) {
              return NavigationDecision.prevent;
            }
            if (!request.isMainFrame &&
                !AdBlockerService.isSafeSubframeUrl(request.url)) {
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
        ),
      );
    if (AdBlockerService.needsIframeWrapper(widget.url)) {
      // Vidly-type server: direct load shows "This player works
      // inside websites, can't be opened on its own", so embed
      // it in a wrapper page iframe like a real website would.
      _controller.loadHtmlString(
        AdBlockerService.buildIframeWrapperHtml(widget.url),
        baseUrl: AdBlockerService.iframeWrapperBaseUrl,
      );
    } else {
      _controller.loadRequest(Uri.parse(widget.url));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: const Color(0xFF0B0E14),
        title: Text('${widget.title} — Endgame test'),
      ),
      body: Stack(
        children: [
          WebViewWidget(controller: _controller),
          if (_loading)
            const Center(child: CircularProgressIndicator()),
        ],
      ),
    );
  }
}
