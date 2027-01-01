import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../services/server_config.dart';
import '../../services/server_config_service.dart';

/// Backend-controlled publisher ad slot (Adsterra / AdX /
/// Admaven / Galaksion). Renders nothing until Abdul enables a
/// publisher + this placement in servers.json and fills an
/// https scriptUrl or directLink. Placement names: homeTop,
/// homeMiddle, homeBottom, details, search, downloads, profile,
/// sideBanner, stickyBottom. Script formats (popunder / push /
/// interstitial) load hidden via [PublisherScriptLoader].
class PublisherAdSlot extends StatefulWidget {
  final String placement;
  const PublisherAdSlot({super.key, required this.placement});

  @override
  State<PublisherAdSlot> createState() => _PublisherAdSlotState();
}

class _PublisherAdSlotState extends State<PublisherAdSlot> {
  WebViewController? _controller;
  String _loadedKey = '';

  @override
  void initState() {
    super.initState();
    ServerConfigService.configRevision.addListener(_onConfig);
  }

  @override
  void dispose() {
    ServerConfigService.configRevision.removeListener(_onConfig);
    super.dispose();
  }

  void _onConfig() {
    if (mounted) setState(() {});
  }

  WebViewController _controllerFor(PublisherPlacement p) {
    final key = '${p.scriptUrl}|${p.directLink}|${p.zoneId}';
    if (_controller == null || _loadedKey != key) {
      _loadedKey = key;
      final controller = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(Colors.transparent)
        ..setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (request) {
              final uri = Uri.tryParse(request.url);
              // Only https ad clicks may navigate; never file/data/js.
              return (uri != null && uri.scheme == 'https')
                  ? NavigationDecision.navigate
                  : NavigationDecision.prevent;
            },
          ),
        );
      if (p.scriptUrl.isNotEmpty) {
        final zone = p.zoneId.isEmpty
            ? ''
            : ' data-zone="${p.zoneId}"';
        controller.loadHtmlString(
          '<!doctype html><html><head>'
          '<meta name="viewport" content="width=device-width,initial-scale=1">'
          '<style>html,body{margin:0;padding:0;background:transparent;'
          'overflow:hidden;text-align:center}</style></head><body>'
          '<script async src="${p.scriptUrl}"$zone></script>'
          '</body></html>',
        );
      } else {
        controller.loadRequest(Uri.parse(p.directLink));
      }
      _controller = controller;
    }
    return _controller!;
  }

  @override
  Widget build(BuildContext context) {
    final p =
        ServerConfigService.current.ads.publisherPlacement(widget.placement);
    if (p == null) return const SizedBox.shrink();
    final width = p.width.toDouble();
    final height = p.height.toDouble();
    return Center(
      child: SizedBox(
        width: width,
        height: height,
        child: WebViewWidget(controller: _controllerFor(p)),
      ),
    );
  }
}

/// Hidden loader for script-only formats (popunder / push /
/// interstitial). Loads the enabled script once per config;
/// renders 1x1 so layout never shifts. Web-push itself needs a
/// browser service worker and will not deliver in-app pushes;
/// the script slot is here for networks that use it in-page.
class PublisherScriptLoader extends StatefulWidget {
  const PublisherScriptLoader({super.key});

  @override
  State<PublisherScriptLoader> createState() =>
      _PublisherScriptLoaderState();
}

class _PublisherScriptLoaderState extends State<PublisherScriptLoader> {
  @override
  void initState() {
    super.initState();
    ServerConfigService.configRevision.addListener(_onConfig);
  }

  @override
  void dispose() {
    ServerConfigService.configRevision.removeListener(_onConfig);
    super.dispose();
  }

  void _onConfig() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final ads = ServerConfigService.current.ads;
    final active = <String>[
      for (final name in const ['popunder', 'push', 'interstitial'])
        if (ads.publisherPlacement(name) != null) name,
    ];
    if (active.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      width: 1,
      height: 1,
      child: Stack(
        children: [
          for (final name in active)
            PublisherAdSlot(placement: name),
        ],
      ),
    );
  }
}
