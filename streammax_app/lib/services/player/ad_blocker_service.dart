/// Strict WebView navigation & ad-blocking guard for [PlayerScreen].
///
/// Validates URLs via [Uri.tryParse] and enforces exact domain/subdomain
/// boundaries rather than naive substring `contains` matching.
class AdBlockerService {
  static const Set<String> trustedDomains = {
    // Primary Stream Mirrors & Player Hosts
    'vidlink.pro',
    'vidsrc.net',
    'vidsrc.me',
    'vidsrc.to',
    'vidsrc.rip',
    'vidsrc.sh',
    'vidsrc.buzz',
    'vidsrc.xyz',
    'vidsrc.icu',
    'vidsrc.cc',
    'vidsrc.in',
    'vidsrc.pm',
    'vidsrc.pro',
    'vidsrc.nl',
    'vidsrc.stream',
    'vidsrc.vip',
    'vidsrc.ws',
    'vidsrc.dev',
    'vidsrc.co',
    'vidsrc2.to',
    'cloudnestra.com',
    'prorcp.com',
    'videasy.net',
    'streamingnow.mov',
    'autoembed.to',
    'autoembed.me',
    'autoembed.co',
    'autoembed.cc',
    'multiembed.mov',
    '2embed.cc',
    '2embed.org',
    '2embed.skin',
    'smashystream.com',
    'smashystream.xyz',
    'anyembed.xyz',
    'cinesrc.st',
    'superembed.stream',
    'embed.su',
    'jwplayer.com',
    'jwplatform.com',
    'cdn.jsdelivr.net',
    // NetMirror & CDN Hosts
    'net52.cc',
    'net77.cc',
    'imgcdn.kim',
    'freecdn4.top',
    'freecdn51.top',
    'subscdn.top',
    // Provider Hosts (MLSBD + HDHub4u)
    'mlsbd.co',
    'savelinks.me',
    'hdhubinfo.com',
    'hubcdn.club',
    'hubcdn.fit',
    'hubcdn.ink',
    'hubcdn.pro',
    'hubdrive.blog',
    'hubdrive.me',
    'hblinks.lol',
    'hblinks.pro',
    'hubcloud.ink',
    'hubcloud.dad',
    'hubcloud.fit',
    'hubcloud.club',
    'hubcloud.lol',
    '4khdhub.one',
    'playdrive.vip',
    'hdstream4u.com',
    'inventoryidea.com',
    'r2.dev',
    'workers.dev',
    'drive.google.com',
    'googleusercontent.com',
    'pixeldrain.com',
    'pixeldrain.dev',
    'fastdl.icu',
    'gdflix.cfd',
    'gamerxyt.com',
    // MovieBox / Hakuna Matata CDN
    'hakunaymatata.com',
    'movie-box.co',
    'aoneroom.com',
    'videodownloader.site',
  };

  static const List<String> _blockedHostKeywords = [
    'adsterra',
    'popads',
    'monetag',
    'propellerads',
    'exoclick',
    'trafficjunky',
    'hilltopads',
    'clickadu',
    'richpush',
    'linkvertise',
    'lootlinks',
    '1xbet',
    'melbet',
    'parimatch',
    'bet365',
    'mostbet',
    'linebet',
    '1win',
    'casino',
    'stripchat',
    'xvideos',
    'xnxx',
    'redtube',
    'youporn',
    'brazzers',
    'playboy',
    'porn',
  ];

  static const List<String> _blockedSchemes = [
    'whatsapp',
    'tg',
    'intent',
    'market',
    'tel',
    'mailto',
    'sms',
  ];

  /// Returns true when [rawUrl] matches a known malicious scheme, ad network keyword,
  /// or executable `.apk` drop and must never load even inside an iframe.
  static bool isExplicitlyBlockedUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return true;

    final lower = trimmed.toLowerCase();
    if (lower == 'about:blank' || lower.startsWith('blob:')) {
      return false;
    }

    final uri = Uri.tryParse(trimmed);
    if (uri == null) return true;

    final scheme = uri.scheme.toLowerCase();
    if (_blockedSchemes.contains(scheme)) return true;
    if (scheme != 'http' && scheme != 'https') return true;

    final host = uri.host.toLowerCase();
    if (host.isEmpty) return true;

    for (final bad in _blockedHostKeywords) {
      if (host.contains(bad)) return true;
    }

    if (uri.path.toLowerCase().endsWith('.apk')) return true;
    return false;
  }

  /// Permits nested player `<iframe>` subframes (whose rotating video CDN domains vary
  /// across mirrors like VidSrc, AutoEmbed, EmbedSu) as long as they are valid HTTP(S)/blob
  /// URLs and do not match blocked ad/malware hosts or `.apk` drops.
  static bool isSafeSubframeUrl(String rawUrl) {
    return !isExplicitlyBlockedUrl(rawUrl);
  }

  /// Returns true only when [rawUrl] is a syntactically valid URL with an
  /// expected scheme and a hostname matching [trustedDomains] on exact domain
  /// or subdomain boundaries (never via arbitrary path/query substrings).
  static bool isTrustedNavigationUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return false;

    final lower = trimmed.toLowerCase();
    if (lower == 'about:blank' || lower.startsWith('blob:')) {
      return true;
    }

    if (isExplicitlyBlockedUrl(trimmed)) return false;

    final uri = Uri.tryParse(trimmed);
    if (uri == null) return false;

    final host = uri.host.toLowerCase();
    if (host == '127.0.0.1' || host == 'localhost') {
      return true;
    }

    for (final domain in trustedDomains) {
      if (host == domain || host.endsWith('.$domain')) {
        return true;
      }
    }

    return false;
  }

  /// Checks whether a URL looks like a direct downloadable media asset.
  static bool isDirectDownloadUrl(String rawUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return false;
    }
    if (!isTrustedNavigationUrl(rawUrl)) return false;
    final pathLower = uri.path.toLowerCase();
    final hostLower = uri.host.toLowerCase();
    return pathLower.endsWith('.mp4') ||
        pathLower.endsWith('.mkv') ||
        pathLower.contains('/api/file/') ||
        (pathLower.contains('/dl/') && uri.queryParameters.containsKey('link')) ||
        ((hostLower.endsWith('.r2.dev') || hostLower.endsWith('.workers.dev')) &&
            !pathLower.endsWith('.html'));
  }

  /// JavaScript ad-blocker & fullscreen sync script injected into WebView.
  static String buildAdBlockScript({required bool preferHindiAudio}) {
    return '''
      (function() {
        window.open = function() { console.log('AdBlock: Blocked window.open'); return null; };
        window.alert = function() {};
        window.confirm = function() { return false; };
        window.prompt = function() { return null; };

        document.addEventListener('click', function(e) {
          var target = e.target;
          while (target && target.tagName !== 'A') {
            target = target.parentElement;
          }
          if (target && target.tagName === 'A') {
            var href = (target.getAttribute('href') || '').trim();
            if (!href) return;
            try {
              var parsed = new URL(href, window.location.href);
              var h = (parsed.hostname || '').toLowerCase();
              var trusted = ${trustedDomains.map((d) => "'$d'").toList()};
              var ok = trusted.some(function(d) { return h === d || h.endsWith('.' + d); });
              if ((parsed.protocol === 'http:' || parsed.protocol === 'https:') && !ok) {
                e.preventDefault();
                e.stopPropagation();
                return false;
              }
            } catch(_) {}
          }
        }, true);

        var unmuteAllMedia = function() {
          try {
            var media = document.querySelectorAll('video, audio');
            for (var i = 0; i < media.length; i++) {
              media[i].muted = false;
              media[i].defaultMuted = false;
            }
          } catch(e) {}
        };
        window.addEventListener('click', unmuteAllMedia, { once: true });
        window.addEventListener('touchstart', unmuteAllMedia, { once: true });

        ${preferHindiAudio ? '''
        var trySelectHindiAudio = function() {
          var v = document.querySelector('video');
          if (v && v.audioTracks) {
            for (var i = 0; i < v.audioTracks.length; i++) {
              var track = v.audioTracks[i];
              var lang = (track.language || '').toLowerCase();
              var label = (track.label || '').toLowerCase();
              if (lang.includes('hi') || label.includes('hindi')) {
                track.enabled = true;
              }
            }
          }
        };
        setInterval(trySelectHindiAudio, 2000);
        ''' : ''}

        var handleFsChange = function() {
          try {
            var isFs = !!(document.fullscreenElement || document.webkitFullscreenElement || document.mozFullScreenElement);
            if (window.StreamMaxBridge) {
              window.StreamMaxBridge.postMessage(isFs ? 'ENTER_FULLSCREEN' : 'EXIT_FULLSCREEN');
            }
          } catch(e) {}
        };
        document.addEventListener('fullscreenchange', handleFsChange);
        document.addEventListener('webkitfullscreenchange', handleFsChange);
      })();
    ''';
  }
}
