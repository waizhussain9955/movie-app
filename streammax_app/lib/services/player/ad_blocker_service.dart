import '../server_config_service.dart';

/// Strict WebView navigation & ad-blocking guard for [PlayerScreen].
///
/// Validates URLs via [Uri.tryParse] and enforces exact domain/subdomain
/// boundaries rather than naive substring `contains` matching.
class AdBlockerService {
  static const Set<String> trustedDomains = {
    // Primary Stream Mirrors & Player Hosts
    'vidlink.pro',
    'vidfast.vc',
    'nxsha.space',
    // 2026-12-29 Server Test round: these played on Abdul's phone
    // but carried ads. Their own hosts must be trusted or the JS
    // guard blocks their player links and can remove their own
    // player frame as an untrusted modal; the ads they inject
    // come from other hosts and stay blocked below.
    'nxsha.app',
    'vidqueen.st',
    'vidgold.net',
    'catflix.mov',
    'hexa.su',
    'cinemaos.tech',
    'vidmeth.pro',
    // Vidly refuses direct top-level loads ("This player works
    // inside websites, can't be opened on its own", Abdul phone
    // test 2026-12-29) and is loaded through the iframe wrapper
    // below; its own host stays trusted so the wrapper frame and
    // its links are never treated as an ad modal.
    'vidly.pro',
    // Cloudflare Turnstile (VidQueen/VidGold load it): a captcha
    // frame the player waits on, never an ad to remove.
    'challenges.cloudflare.com',
    'vidsrc.sh',
    'videasy.org',
    'vidsrc.buzz',
    // Disabled-but-known hosts stay trusted (Finding 37) so a
    // servers.json re-enable works without an app update.
    'vidzee.wtf',
    'vidsrc.cc',
    'multiembed.mov',
    // 2026-12-28 scorecard additions.
    'bingeapi.st',
    'streamflix.one',
    'xxiku.com',
    'embedmaster.link',
    'viduki.net',
    'vidcore.to',
    'vidup.to',
    'vidsrc.pm',
    'screenscape.me',
    'cloudnestra.com',
    'prorcp.com',
    'videasy.net',
    'streamingnow.mov',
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
    'hdhub4v.cc',
    'hubcdn.club',
    'hubcdn.fit',
    'hubcdn.ink',
    'hubcdn.pro',
    'hubcdn.wiki',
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
    '4khdhub.lol',
    'hdplay4u.tv',
    'hdplay4u.net',
    'play4u.org',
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
    'ad-maven',
    'admaven',
    'unlockr',
    'doubleclick',
    'googlesyndication',
    'googletagmanager',
    'googleadservices',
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
    '92bazi',
    'bazi',
    'whatsapp',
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
    // Popunder / push / native ad networks seen on embed mirrors
    // (Smashy, 2Embed, MultiEmbed style first-click popunders).
    'popunder',
    'popcash',
    'adcash',
    'adskeeper',
    'mgid',
    'taboola',
    'outbrain',
    'revcontent',
    'adnow',
    'galaksion',
    'pushnami',
    'notix',
    'adpush',
    'inpagepush',
    'smartlink',
    'highperformanceformat',
    'effectivegatecpm',
    'profitableratecpm',
    'revenuecpmgate',
    'onclickads',
    'onclck',
    'clksite',
    'go2speed',
    'tsyndicate',
    'adexchangeclear',
    'vignette',
    // More pop/push/native networks used by embed mirrors
    // (2026-12-29 nine-server ad round).
    'juicyads',
    'trafficstars',
    'clickaine',
    'clickadilla',
    'rollerads',
    'pushhouse',
    'popmyads',
    'adpop',
    'bidvertiser',
    'infolinks',
    'yllix',
    'adnxs',
    'criteo',
    'pubmatic',
    'openx',
    'smartadserver',
    'adsrvr',
    'rubiconproject',
    'casalemedia',
    'sovrn',
    'triplelift',
    'zemanta',
    'contentad',
    'dable',
    'plista',
    'adform',
    'amazon-adsystem',
    'adroll',
    'nap5k',
    'onclkds',
    'propu',
    // Betting / casino / adult click-through hosts.
    '22bet',
    '4rabet',
    'betwinner',
    'megapari',
    'betway',
    'dafabet',
    'fun88',
    'roobet',
    'stake.',
    'chaturbate',
    'livejasmin',
    'bongacams',
    'camsoda',
    'myfreecams',
    'streamate',
    'adultfriendfinder',
    'onlyfans',
    // StreamFlix popunder source hosts (Abdul phone test
    // 2026-12-29): the redirects were already stopped at
    // navigation, but the source kept retrying. Blocking the
    // hosts themselves stops the main-frame redirect in the
    // Server Test screen too, where only explicit blocks apply.
    'pyppo',
    'inkvm',
    // Provider in-player video-ad networks (Abdul screenshots
    // 2026-12-30: Hindi Server 3 "Ads-End 9:24", Server 5
    // "Skip Ad" preroll). Sirf Abdul ke apne AdMob ads chalein,
    // provider ke ads nahi. Add-only, purane rules waisay hi.
    'googleads', 'pagead2', 'adservice', 'adserver', 'adsrv',
    'ad-delivery', 'adtraffic', 'gampad', 'pubads', 'ima3',
    'video-ad', 'sealx-ads',
  ];

  /// Exact redirector / link-shortener hosts that only ever appear in
  /// the player as an ad click-through, never as a player or CDN.
  static const Set<String> _blockedDomains = {
    'bit.ly',
    'tinyurl.com',
    'cutt.ly',
    'ouo.io',
    'ouo.press',
    'shrinkme.io',
    'adf.ly',
    'linkvertise.com',
    'lootlinks.co',
    'loot-link.com',
    'exe.io',
    'gplinks.co',
    'za.gl',
    't.co',
    'pyppo.com',
    'inkvm.com',
    // WhatsApp/Telegram channel escapes (Nxsha/ZxcStream
    // screenshots 2026-12-29): https channel links, not only
    // whatsapp:// schemes, must never load in the player.
    'whatsapp.com',
    'whatsapp.net',
    // WhatsApp short link (round 3 verify 2026-12-29): wa.me was
    // the one WhatsApp escape host not yet explicitly blocked, so
    // it could still load in a subframe / Server Test screen where
    // only explicit blocks apply. Add-only; nothing removed.
    'wa.me',
    't.me',
    'telegram.me',
    'telegram.org',
  };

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
  /// Static list plus hosts derived from the current remote
  /// servers.json (Finding 37): a server enabled or rotated by
  /// config alone must be trusted immediately, no APK needed.
  static Set<String> get effectiveTrustedDomains {
    final domains = {...trustedDomains};
    for (final entry in ServerConfigService.current.servers) {
      if (!entry.isVisible) continue;
      for (final template in [entry.movieUrlTemplate, entry.tvUrlTemplate]) {
        if (template == null || template.isEmpty) continue;
        final host = Uri.tryParse(template)?.host.toLowerCase();
        if (host != null && host.isNotEmpty) domains.add(host);
      }
    }
    return domains;
  }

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
    for (final domain in _blockedDomains) {
      if (host == domain || host.endsWith('.$domain')) return true;
    }

    final path = uri.path.toLowerCase();
    // Executable / installer drops must never load, even in a subframe.
    if (path.endsWith('.apk') ||
        path.endsWith('.exe') ||
        path.endsWith('.msi') ||
        path.endsWith('.dmg') ||
        path.endsWith('.bat') ||
        path.endsWith('.scr')) {
      return true;
    }
    // Popunder loader scripts, wherever they are hosted. A real player
    // or stream CDN path never contains these markers.
    if (path.contains('popunder') || path.endsWith('/pop.js')) {
      return true;
    }
    // Popunder / onclick / video-ad loader paths on rotating
    // hosts. A real player or stream path never carries these.
    for (final marker in const [
      '/onclick',
      '/popads',
      '/adsterra',
      '/monetag',
      '/propellerads',
      '/vast',
      '/vpaid',
      '/inpagepush',
      '/social-bar',
      '/socialbar',
      '/e-captcha', '/ecaptcha', '/pagead/', '/gampad/',
      '/pubads', '/ima3', '/adserver', '/video-ad', '/preroll',
      '/pre-roll', '/skip-ad', '/adsense', '/adsbygoogle',
    ]) {
      if (path.contains(marker)) return true;
    }
    return false;
  }

  /// Permits nested player `<iframe>` subframes (whose rotating video CDN domains vary
  /// across mirrors like VidLink, VidFast, EmbedSu) as long as they are valid HTTP(S)/blob
  /// URLs and do not match blocked ad/malware hosts or `.apk` drops.
  static bool isSafeSubframeUrl(String rawUrl) {
    return !isExplicitlyBlockedUrl(rawUrl);
  }

  /// Hosts that refuse a direct top-level load and only play when
  /// embedded in a website iframe (Vidly: "This player works
  /// inside websites, can't be opened on its own"). These load
  /// through [buildIframeWrapperHtml] in both the Server Test
  /// screen and the real player, never via a direct request.
  static const Set<String> _iframeWrapperHosts = {
    'vidly.pro',
    // APIPlayer direct load can land on its marketing homepage
    // instead of the embed player (Abdul screenshot 2026-12-29);
    // the exact test-screen template inside an iframe wrapper
    // is the route that played on his phone.
    'apiplayer.ru',
  };

  /// Base URL for the wrapper page, so the embedded player sees a
  /// real website as its parent/referrer (StreamMax's own site)
  /// instead of an empty WebView origin.
  static const String iframeWrapperBaseUrl = 'https://9771.help/';

  static bool needsIframeWrapper(String rawUrl) {
    final host = Uri.tryParse(rawUrl.trim())?.host.toLowerCase() ?? '';
    if (host.isEmpty) return false;
    for (final domain in _iframeWrapperHosts) {
      if (host == domain || host.endsWith('.$domain')) return true;
    }
    return false;
  }

  /// Minimal website page holding only the player iframe: no
  /// sandbox (embed players refuse it), fullscreen/autoplay
  /// allowed, and deliberately no title or body text — the
  /// player's title-identity monitor reads the main-frame title,
  /// and wrapper text would look like a wrong movie. The sole
  /// iframe is the player frame the ad cleanup already protects.
  static String buildIframeWrapperHtml(String rawUrl) {
    final src = rawUrl
        .trim()
        .replaceAll('&', '&amp;')
        .replaceAll('"', '&quot;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;');
    return '<!DOCTYPE html><html><head>'
        '<meta name="viewport" content="width=device-width, '
        'initial-scale=1, maximum-scale=1, user-scalable=no">'
        '<style>html,body{margin:0;padding:0;background:#000;'
        'height:100%;overflow:hidden}'
        'iframe{position:fixed;inset:0;width:100%;height:100%;'
        'border:0}</style></head><body>'
        '<iframe src="$src" allowfullscreen '
        'allow="autoplay; fullscreen; encrypted-media; '
        'picture-in-picture" referrerpolicy="origin"></iframe>'
        '</body></html>';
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

    for (final domain in effectiveTrustedDomains) {
      if (host == domain || host.endsWith('.$domain')) {
        return true;
      }
    }

    return false;
  }

  /// True when [rawUrl] leaves the active embed for the same
  /// provider's homepage/marketing pages (logo click, home link,
  /// redirect to root). Provider-internal embed/player paths are
  /// allowed; root and known marketing paths are not, once the
  /// active server URL is an embed/movie/tv/player path.
  static bool isHomepageEscapeUrl(String rawUrl, String? activeUrl) {
    if (activeUrl == null || activeUrl.isEmpty) return false;
    final target = Uri.tryParse(rawUrl.trim());
    final active = Uri.tryParse(activeUrl.trim());
    if (target == null || active == null) return false;
    // Same host OR same provider family: embed.vidsrc.pk ->
    // vidsrc.pk/ (Server 5 homepage, 2026-12-29) escaped the
    // exact-host check, and subframe navigation is not
    // trusted-list gated. Parent/subdomain of the active host
    // counts as the same provider; unrelated hosts do not.
    final targetHost = target.host.toLowerCase();
    final activeHost = active.host.toLowerCase();
    final sameProvider = targetHost == activeHost ||
        targetHost.endsWith('.$activeHost') ||
        activeHost.endsWith('.$targetHost');
    if (!sameProvider) return false;
    final activePath = active.path.toLowerCase();
    // Any non-root active path is a player/title page (play4u
    // /tt... and ollyembed /movie/... included); leaving it for
    // the provider root/marketing pages is the escape.
    if (activePath.isEmpty || activePath == '/') return false;
    final path = target.path.toLowerCase();
    if (path == activePath) return false;
    const marketing = {
      '/',
      '',
      '/home',
      '/index.html',
      '/pricing',
      '/docs',
      '/api',
      '/generate',
      '/login',
      '/register',
    };
    return marketing.contains(path) ||
        path.startsWith('/docs/') ||
        path.startsWith('/pricing');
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

  /// Provider player's own download page (Abdul screenshot
  /// 2027-01-01: Ramayana Hindi Server 1 download-arrow opened
  /// "VENUS / Moon direct download"). Only that button/page is
  /// blocked; StreamMax's own Flutter Download feature and every
  /// other player control (play/seek/volume/settings/language/
  /// fullscreen) stay untouched. The active stream URL itself is
  /// never blocked, so a server whose embed path legitimately
  /// contains a download segment still loads.
  static bool isProviderDownloadPageUrl(String rawUrl, String? activeUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return false;
    }
    if (activeUrl != null && rawUrl.trim() == activeUrl.trim()) {
      return false;
    }
    final path = uri.path.toLowerCase();
    final segments = path.split('/').where((e) => e.isNotEmpty).toList();
    const downloadSegments = {
      'download',
      'downloads',
      'direct-download',
      'direct_download',
      'download-page',
      'get-download',
    };
    if (segments.any(downloadSegments.contains)) return true;
    if (path.contains('direct-download') ||
        path.contains('direct_download') ||
        path.contains('/download-') ||
        path.contains('/downloads-')) {
      return true;
    }
    // VENUS / Moon direct-download page shape from the screenshot.
    if ((path.contains('venus') || path.contains('moon')) &&
        (path.contains('download') || path.contains('direct'))) {
      return true;
    }
    final q = uri.query.toLowerCase();
    return q.contains('action=download') ||
        q.contains('download=1') ||
        q.contains('download=true') ||
        q.contains('type=download') ||
        q.contains('mode=download');
  }

  // ANR guard (Wildwood Server 1 English, 2027-01-01): building
  // this large script (trusted-domain interpolation over the whole
  // config) on every page-started/page-finished injection put
  // repeated string work on the UI isolate while the WebView was
  // also loading. Cache per language + config version; the script
  // itself is unchanged between injections of one load.
  static String? _cachedAdBlockScript;
  static String? _cachedAdBlockKey;

  /// JavaScript ad-blocker & fullscreen sync script injected into WebView.
  ///
  /// Runs in the main frame only (cross-origin player iframes cannot be
  /// scripted, and no sandbox/stealth tricks are used because embed
  /// players detect and refuse those). It therefore stops what the
  /// main frame controls: popunders, click-catcher overlays, ad cards
  /// and banners, notification prompts and untrusted link/form exits.
  /// In-iframe pre-roll ads remain the navigation delegate's job.
  static String buildAdBlockScript({required bool preferHindiAudio}) {
    final cacheKey =
        '${preferHindiAudio ? 'hi' : 'en'}|v${ServerConfigService.current.version}';
    final cached = _cachedAdBlockScript;
    if (cached != null && _cachedAdBlockKey == cacheKey) return cached;
    final script = _buildAdBlockScriptUncached(
        preferHindiAudio: preferHindiAudio);
    _cachedAdBlockScript = script;
    _cachedAdBlockKey = cacheKey;
    return script;
  }

  static String _buildAdBlockScriptUncached(
      {required bool preferHindiAudio}) {
    return '''
      (function() {
        // Lock the popup/dialog entry points so a later ad script
        // cannot restore the originals. Re-injection (page-started
        // AND page-finished) hits the non-configurable property and
        // is caught, leaving the first lock in place.
        var lockFn = function(name, fn) {
          try {
            // Accessor with an ignoring setter: an ad script trying
            // to restore the original silently fails instead of
            // throwing inside a strict-mode player bundle.
            Object.defineProperty(window, name, {
              get: function() { return fn; },
              set: function() {},
              configurable: false
            });
          } catch(e) {
            try { window[name] = fn; } catch(_) {}
          }
        };
        lockFn('open', function() {
          console.log('AdBlock: Blocked window.open'); return null;
        });
        lockFn('alert', function() {});
        lockFn('confirm', function() { return false; });
        lockFn('prompt', function() { return null; });

        var smTrusted = ${effectiveTrustedDomains.map((d) => "'$d'").toList()};
        var isUntrustedUrl = function(raw) {
          try {
            var parsed = new URL(raw, window.location.href);
            if (parsed.protocol !== 'http:' &&
                parsed.protocol !== 'https:') return true;
            var h = (parsed.hostname || '').toLowerCase();
            if (!h) return true;
            return !smTrusted.some(function(d) {
              return h === d || h.endsWith('.' + d);
            });
          } catch(e) { return true; }
        };

        // Push-notification style ad cards ("Trending now", "A special
        // offer for you"...) are injected into the page DOM by an outside
        // ad script (seen on hdplay4u.tv, 2026-12-18). They are not
        // navigations, so remove the cards themselves and stub the
        // notification / service-worker APIs they rely on.
        try {
          if (window.Notification) {
            window.Notification.requestPermission = function() {
              return Promise.resolve('denied');
            };
            try {
              Object.defineProperty(window.Notification, 'permission', {
                get: function() { return 'denied'; },
                configurable: true
              });
            } catch(e) {}
          }
        } catch(e) {}
        try {
          if (navigator.serviceWorker) {
            navigator.serviceWorker.register = function() {
              return Promise.reject(new Error('blocked'));
            };
          }
        } catch(e) {}
        try {
          if (window.PushManager && window.PushManager.prototype) {
            window.PushManager.prototype.subscribe = function() {
              return Promise.reject(new Error('blocked'));
            };
          }
        } catch(e) {}

        var adPhrases = [
          'trending now',
          'a special offer for you',
          'see what everyone is checking',
          "tap to see today's best deal",
          'tap to see todays best deal',
          'allow notifications',
          'enable notifications',
          'turn on notifications',
          'click allow to continue',
          'subscribe to notifications',
          'congratulations you won',
          'claim your prize',
          'click here to see your reward',
          'see your reward',
          '(1) congratulations',
          // Age-gate ad cards injected over embed players (Nxsha
          // 18+ popup, Abdul screenshot 2026-12-28). This is the
          // provider's ad, not the app's own parental PIN (Flutter
          // UI, never in this DOM), so removing the card is safe.
          'are you over 18',
          'age-restricted content',
          'confirm your age to continue',
          'verify your age to continue',
          'spin to win',
          // Fake captcha / security-check cards (Nxsha screenshots
          // 2026-12-28): an ad overlay, not a real verification the
          // user must complete to watch.
          'checking the security of connection',
          'needs to check the security',
          "i'm not a robot",
          'im not a robot',
          'confirm that you are over 18',
          "confirm that you're over 18",
          'click "allow" to view',
          'click allow to view the site',
          'you are lucky today',
          'spin and win',
          'huge prize',
          'you won',
          'claim now',
          '18+ only',
          'adults only',
          // Fake player / download / install cards and social-bar
          // copy seen across embed mirrors (2026-12-29 round).
          'your video is ready',
          'video is ready to play',
          'continue to video',
          'watch in hd',
          'download now',
          'install now',
          'download apk',
          'update your player',
          'your player is out of date',
          'flash player is out of date',
          'virus detected',
          'your phone is infected',
          'your device is infected',
          'clean now',
          'free spins',
          'welcome bonus',
          'bet now',
          'hot singles',
          'meet singles',
          'skip ad', 'skip ads', 'ads-end', 'ad ends in',
          'ads end in', 'ad will end', 'you can skip this ad',
          'skip this ad',
          'ad will end in',
          'your ad will end',
          'close ad',
          'get the app',
          'install the app',
          // CinemaOS fake-captcha card (Abdul screenshot
          // 2026-12-29): "Click Allow if you are not a robot /
          // E-CAPTCHA / Continue". An ad card, not a verification
          // the user must pass; a real Turnstile/reCAPTCHA frame
          // inside a container still protects that container via
          // the video/iframe check in the phrase scan below.
          'click allow if you are not a robot',
          'allow if you are not a robot',
          'if you are not a robot',
          'you are not a robot',
          'prove you are not a robot',
          'verify you are not a robot',
          'click allow to prove',
          'e-captcha',
          'ecaptcha',
          // Loan / eligibility ad cards (Abdul screenshot
          // 2026-12-31, Urdu "Loan Desk: 1 new reply, see if you
          // are eligible? Takes 2 minutes" with CLOSE/CONTINUE
          // over the player). The native-dialog host handlers in
          // WebViewPlayerService stop the JS confirm() form; these
          // phrases catch the same card when a provider renders it
          // as in-page HTML instead. Containers holding the video
          // or a player iframe are protected below, so a movie
          // whose title mentions a loan is never removed.
          'loan desk',
          'you are eligible',
          'are you eligible',
          'check your eligibility',
          'new reply',
          'instant loan',
          'loan approved',
          'apply for loan',
          'get a loan',
          'لون ڈیسک',
          'نیا جواب',
          'اہل ہیں',
          'قرض',
          'advertisement',
          'sponsored'
        ];
        var adHostMarks = [
          'adsterra', 'ad-maven', 'admaven', 'unlockr', 'doubleclick',
          'googlesyndication', 'googletagmanager', 'monetag',
          'propellerads', 'popads', 'exoclick', 'hilltopads', 'clickadu',
          'popunder', 'popcash', 'adcash', 'adskeeper', 'mgid',
          'taboola', 'outbrain', 'revcontent', 'galaksion', 'pushnami',
          'notix', 'highperformanceformat', 'effectivegatecpm',
          'profitableratecpm', 'onclickads', 'bit.ly', 'cutt.ly',
          'ouo.io', 'linkvertise', 'lootlinks', 'juicyads',
          'trafficstars', 'clickaine', 'clickadilla', 'rollerads',
          'pushhouse', 'popmyads', 'bidvertiser', 'infolinks',
          'adnxs', 'criteo', 'pubmatic', 'openx', 'smartadserver',
          'adsrvr', 'rubiconproject', 'sovrn', 'zemanta',
          'contentad', 'adform', 'amazon-adsystem', 'nap5k',
          'onclkds', '22bet', '4rabet', 'betwinner', 'megapari',
          'pyppo', 'inkvm', 'e-captcha', 'ecaptcha',
          // WhatsApp/Telegram + betting escapes (round 3 verify
          // 2026-12-29): mirror the Dart blocked list in JS so the
          // VidMeth picker-tap allowance and ad-card scans can
          // never treat a WhatsApp/betting link as a player link.
          'whatsapp', 'wa.me', 't.me', 'telegram',
          '1xbet',
    '92bazi',
    'bazi',
    'whatsapp', 'melbet', 'parimatch', 'bet365', 'mostbet',
          'linebet', '1win', 'casino', 'betway', 'dafabet',
          'fun88', 'roobet',
          'chaturbate', 'livejasmin', 'bongacams', 'camsoda',
          'googleads', 'pagead2', 'adservice', 'adserver',
          'gampad', 'pubads', 'ima3', 'video-ad'
        ];
        var adMarkerRe =
          /(^|[-_ ])(ad|ads|advert|advertisement|banner|popunder|popup|push-notification|interstitial|preroll|pre-roll|midroll|vast|vpaid|social-bar|socialbar|inpage|promo|sponsored)([-_ ]|\$)/i;
        var hasAdMarker = function(el) {
          try {
            if (el.hasAttribute &&
                (el.hasAttribute('data-ad') ||
                 el.hasAttribute('data-ad-slot') ||
                 el.hasAttribute('data-ad-client') ||
                 el.hasAttribute('data-google-query-id') ||
                 el.hasAttribute('data-ad-format'))) return true;
            return adMarkerRe.test(el.id || '') ||
                adMarkerRe.test(
                    (typeof el.className === 'string') ? el.className : '');
          } catch(e) { return false; }
        };
        // Provider player's own download button (Abdul screenshot
        // 2027-01-01: small download-arrow at top of Ramayana
        // Hindi Server 1 opened "VENUS / Moon direct download").
        // Hide + click-disable ONLY that control. Play/pause,
        // seek, volume, settings, language and fullscreen are
        // never matched: a match needs download wording in the
        // label/title/id/class/href, or an exact "download" text,
        // on a small button-like element holding no video/iframe
        // and no other buttons. StreamMax's own Download is
        // Flutter UI, never in this DOM.
        var isProviderDownloadControl = function(el) {
          try {
            if (!el || !el.tagName) return false;
            var tag = el.tagName;
            var role = (el.getAttribute &&
                el.getAttribute('role')) || '';
            var buttonLike = tag === 'BUTTON' || tag === 'A' ||
                tag === 'INPUT' || role === 'button' ||
                (el.hasAttribute && el.hasAttribute('onclick'));
            if (!buttonLike) return false;
            if (el.querySelector &&
                el.querySelector('video, iframe, select, textarea')) {
              return false;
            }
            if (el.querySelectorAll &&
                el.querySelectorAll('button').length > 0 &&
                tag !== 'BUTTON') return false;
            var label = [
              el.getAttribute && el.getAttribute('aria-label'),
              el.getAttribute && el.getAttribute('title'),
              el.getAttribute && el.getAttribute('data-title'),
              el.getAttribute && el.getAttribute('data-tooltip'),
              el.id || '',
              (typeof el.className === 'string') ? el.className : ''
            ].join(' ').toLowerCase();
            var href = ((el.getAttribute &&
                el.getAttribute('href')) || '').toLowerCase();
            var txt = (el.textContent || '').trim().toLowerCase();
            var iconMark = '';
            if (el.querySelector) {
              var icon = el.querySelector(
                  'svg, i, img, [class*="icon"]');
              if (icon) {
                iconMark = [
                  icon.getAttribute && icon.getAttribute('class'),
                  icon.getAttribute && icon.getAttribute('data-icon'),
                  icon.getAttribute && icon.getAttribute('aria-label'),
                  icon.getAttribute && icon.getAttribute('title'),
                  icon.getAttribute && icon.getAttribute('alt')
                ].join(' ').toLowerCase();
              }
            }
            var hasDownloadAttr = !!(el.hasAttribute &&
                el.hasAttribute('download'));
            var labelHit = label.indexOf('download') !== -1 ||
                iconMark.indexOf('download') !== -1;
            var hrefHit = href.indexOf('/download') !== -1 ||
                href.indexOf('download=') !== -1 ||
                href.indexOf('direct-download') !== -1 ||
                href.indexOf('direct_download') !== -1 ||
                ((href.indexOf('venus') !== -1 ||
                  href.indexOf('moon') !== -1) &&
                 href.indexOf('download') !== -1);
            var textHit = txt === 'download' ||
                txt === 'direct download' ||
                txt.indexOf('download ') === 0 && txt.length <= 24;
            if (!hasDownloadAttr && !labelHit && !hrefHit &&
                !textHit) return false;
            // Small control only: never hide a page section or a
            // whole control bar that merely mentions download.
            var r = el.getBoundingClientRect ?
                el.getBoundingClientRect() : null;
            if (r && (r.width > 280 || r.height > 110)) return false;
            return true;
          } catch(e) { return false; }
        };
        var disableProviderDownloadControls = function() {
          try {
            var els = document.querySelectorAll(
                'a, button, input, [role="button"], [onclick]');
            for (var di = 0; di < els.length && di < 600; di++) {
              var del2 = els[di];
              if (!isProviderDownloadControl(del2)) continue;
              del2.setAttribute('data-sm-download-blocked', '1');
              del2.setAttribute('aria-hidden', 'true');
              del2.setAttribute('tabindex', '-1');
              try { del2.disabled = true; } catch(e) {}
              if (del2.style) {
                del2.style.display = 'none';
                del2.style.pointerEvents = 'none';
                del2.style.visibility = 'hidden';
              }
              if (del2.removeAttribute) {
                del2.removeAttribute('href');
                del2.removeAttribute('onclick');
              }
            }
          } catch(e) {}
        };
        // A container holding the video or real player controls is
        // never removed, whatever else it also holds.
        var holdsPlayer = function(el) {
          return !!(el.querySelector &&
              el.querySelector('video, button, select, input, textarea'));
        };
        // VidMeth's own server-picker screen (Pulsar / Hyperion /
        // Vortex list, Abdul phone test 2026-12-29) is provider
        // UI the user must tap, not an ad card: a container
        // naming at least two of those servers is never removed
        // or hidden by the scans below. Inner ad layers beside
        // the list are still scanned on their own.
        var isServerPickerText = function(txtLower) {
          var hits = 0;
          if (txtLower.indexOf('pulsar') !== -1) hits++;
          if (txtLower.indexOf('hyperion') !== -1) hits++;
          if (txtLower.indexOf('vortex') !== -1) hits++;
          return hits >= 2;
        };
        var computedPosZ = function(el) {
          var out = { pos: '', z: 0, opacity: 1, bg: '' };
          try {
            var cs = window.getComputedStyle(el);
            out.pos = cs.position || '';
            out.z = parseInt(cs.zIndex || '0', 10) || 0;
            out.opacity = parseFloat(cs.opacity || '1');
            if (isNaN(out.opacity)) out.opacity = 1;
            out.bg = cs.backgroundColor || '';
          } catch(e) {}
          return out;
        };
        var isTransparentBg = function(bg) {
          return !bg || bg === 'transparent' ||
              bg === 'rgba(0, 0, 0, 0)' || bg === 'rgba(0,0,0,0)';
        };
        // Pure first-click catcher: a fixed/absolute layer over the
        // whole screen with no video, frame, controls, icon or
        // real text of its own. Stylesheet-positioned layers count
        // too (computed style), not only inline-styled ones; a
        // legitimate tap-to-play layer sits inside the player
        // container at a modest z-index, so a high z, an ad marker,
        // an untrusted link or a transparent body-level layer is
        // required before anything is hidden.
        var isPureClickCatcher = function(el) {
          try {
            if (!el || !el.querySelector || el === document.body) {
              return false;
            }
            if (el.querySelector(
                'video, iframe, button, select, input, textarea, svg, img')) {
              return false;
            }
            if ((el.textContent || '').trim().length > 40) return false;
            var vw = window.innerWidth || 0;
            var vh = window.innerHeight || 0;
            if (!vw || !vh) return false;
            var r = el.getBoundingClientRect();
            if (r.width < vw * 0.85 || r.height < vh * 0.85) {
              return false;
            }
            var pz = computedPosZ(el);
            if (pz.pos !== 'fixed' && pz.pos !== 'absolute') {
              return false;
            }
            var anchorBad = el.tagName === 'A' &&
                isUntrustedUrl(el.getAttribute('href') || '');
            var bodyLevel = el.parentElement === document.body;
            return pz.z >= 1000 || hasAdMarker(el) || anchorBad ||
                (bodyLevel && (pz.opacity < 0.1 ||
                    isTransparentBg(pz.bg)));
          } catch(e) { return false; }
        };
        // Fake play / fake continue overlay: fixed, very high z,
        // most of the screen, at most one button, short play-style
        // text, and an ad signal beyond the word play itself (ad
        // marker, untrusted link, or download/continue wording).
        // A real big-play overlay has no such signal and a real
        // control bar has several buttons and a time readout, so
        // both stay untouched. The video/frame itself is never
        // inside a match.
        var fakePlayRe =
          /play|watch|continue|start|download/i;
        var fakePlayAdRe =
          /download|continue to|watch in hd|video is ready|install/i;
        var isFakePlayOverlay = function(el) {
          try {
            if (!el || !el.querySelector || el === document.body) {
              return false;
            }
            if (el.querySelector(
                'video, iframe, select, input, textarea')) {
              return false;
            }
            var buttons = el.querySelectorAll('button');
            if (buttons.length > 1) return false;
            var txt = (el.textContent || '').trim();
            if (txt.length > 80) return false;
            if (/\\d+:\\d+/.test(txt)) return false;
            var vw = window.innerWidth || 0;
            var vh = window.innerHeight || 0;
            if (!vw || !vh) return false;
            var r = el.getBoundingClientRect();
            if (r.width < vw * 0.5 || r.height < vh * 0.4) {
              return false;
            }
            var pz = computedPosZ(el);
            if (pz.pos !== 'fixed' || pz.z < 9999) return false;
            var anchorBad = el.tagName === 'A' &&
                isUntrustedUrl(el.getAttribute('href') || '');
            var innerLink = el.querySelector('a[href]');
            var innerBad = !!(innerLink &&
                isUntrustedUrl(innerLink.getAttribute('href') || ''));
            var adSignal = hasAdMarker(el) || anchorBad || innerBad ||
                fakePlayAdRe.test(txt);
            if (!adSignal) return false;
            return fakePlayRe.test(txt) ||
                !!(el.querySelector('img, svg') &&
                    (anchorBad || innerBad || hasAdMarker(el)));
          } catch(e) { return false; }
        };
        var normalizeViewport = function() {
          try {
            var meta = document.querySelector('meta[name="viewport"]');
            if (!meta) {
              meta = document.createElement('meta');
              meta.setAttribute('name', 'viewport');
              if (document.head) document.head.appendChild(meta);
            }
            var want = 'width=device-width, initial-scale=1, ' +
                'maximum-scale=1, user-scalable=no, viewport-fit=cover';
            if (meta.getAttribute('content') !== want) {
              meta.setAttribute('content', want);
            }
          } catch(e) {}
        };
        var cleanupAds = function() {
          try {
            // Main-frame viewport lock: embed pages shipping a
            // desktop/zoomed viewport made the picture shake and
            // zoom on rotation.
            normalizeViewport();
            disableProviderDownloadControls();
            // ANR guard (Abdul 2026-12-30, English Server 1
            // "StreamMax isn't responding"): cleanup removes/
            // hides nodes, which fired the MutationObserver,
            // which re-ran this full-page scan every 120ms —
            // a self-triggering loop saturating the WebView
            // main thread. Throttle to one scan per 900ms and
            // never overlap scans; the 2s interval still runs.
            var smNow = Date.now();
            if (window.__smCleanupRunning ||
                (window.__smCleanupLast &&
                 smNow - window.__smCleanupLast < 1200)) return;
            window.__smCleanupRunning = true;
            window.__smCleanupLast = smNow;
            // Provider in-player preroll (Abdul 2026-12-30):
            // "Ads-End 9:24" chip / "Skip Ad in 6" inside the
            // player container survived the phrase scan (player
            // protection skips video/iframe containers). Handle
            // only the small chip/skip button: hide countdown,
            // click Skip when enabled, mute+seek short ad video,
            // tell Dart once so it auto-switches if ad persists.
            try {
              var smAdEls = document.querySelectorAll(
                  'button, a, div, span');
              var smAdSeen = false;
              for (var ae = 0; ae < smAdEls.length && ae < 500; ae++) {
                var ael = smAdEls[ae];
                if (!ael.getBoundingClientRect) continue;
                var atxt = (ael.textContent || '').trim().toLowerCase();
                if (!atxt || atxt.length > 40) continue;
                var isSkip = atxt === 'skip ad' || atxt === 'skip ads' ||
                    atxt.indexOf('skip ad in') === 0 ||
                    atxt.indexOf('skip ads in') === 0;
                var isCountdown = atxt.indexOf('ads-end') === 0 ||
                    atxt.indexOf('ad ends in') === 0 ||
                    atxt.indexOf('ads end in') === 0 ||
                    atxt.indexOf('ad will end') === 0;
                if (!isSkip && !isCountdown) continue;
                var ar = ael.getBoundingClientRect();
                if (ar.width <= 0 || ar.height <= 0 ||
                    ar.width > 420 || ar.height > 120) continue;
                smAdSeen = true;
                if (isCountdown) {
                  ael.style.display = 'none';
                  ael.style.pointerEvents = 'none';
                } else if ((atxt === 'skip ad' || atxt === 'skip ads') &&
                    !ael.disabled &&
                    ael.getAttribute('aria-disabled') !== 'true') {
                  try { ael.click(); } catch(e) {}
                }
              }
              if (smAdSeen) {
                var smVids = document.querySelectorAll('video');
                for (var sv = 0; sv < smVids.length; sv++) {
                  var svid = smVids[sv];
                  if (isFinite(svid.duration) && svid.duration > 3 &&
                      svid.duration <= 120) {
                    svid.muted = true;
                    try {
                      if (svid.currentTime < svid.duration - 0.3) {
                        svid.currentTime = svid.duration - 0.2;
                      }
                    } catch(e) {}
                  }
                }
                if (!window.__smProviderAdSent && window.StreamMaxBridge) {
                  window.__smProviderAdSent = true;
                  window.StreamMaxBridge.postMessage('PROVIDER_AD');
                }
              }
            } catch(e) {}
            // One-time cosmetic sheet for known ad-network slots
            // and click-through anchors. Specific network names
            // only; no broad [class*=ad] rule that could hide a
            // player control.
            if (!window.__smAdCss && document.head) {
              window.__smAdCss = true;
              var smStyle = document.createElement('style');
              smStyle.textContent =
                'ins.adsbygoogle, .adsbygoogle,' +
                'div[id^="google_ads"], iframe[id^="google_ads"],' +
                '[id*="taboola"], [class*="taboola"],' +
                '[id*="outbrain"], [class*="outbrain"],' +
                '[id*="mgid"], [class*="mgid"],' +
                '[id*="adskeeper"], [class*="adskeeper"],' +
                'a[href*="adsterra"], a[href*="monetag"],' +
                'a[href*="popads"], a[href*="hilltopads"],' +
                'a[href*="clickadu"], a[href*="exoclick"],' +
                'a[href*="juicyads"], a[href*="trafficjunky"],' +
                'a[href*="trafficstars"], a[href*="propellerads"],' +
                'a[href*="onclickads"], a[href*="effectivegatecpm"],' +
                'a[href*="highperformanceformat"],' +
                'a[href*="profitableratecpm"],' +
                'a[href*="revenuecpmgate"], a[href*="smartlink"],' +
                'a[href*="linkvertise"], a[href*="lootlinks"],' +
                'a[href*="pyppo"], a[href*="inkvm"],' +
                'a[download],' +
                'button[aria-label*="download" i],' +
                'a[aria-label*="download" i],' +
                '[role="button"][aria-label*="download" i],' +
                'button[title*="download" i],' +
                'a[title*="download" i],' +
                'button[class*="download" i],' +
                'a[class*="download" i],' +
                'button[id*="download" i],' +
                'a[id*="download" i],' +
                '.ima-ad-container, [class*="ima-ad"],' +
                '[id*="ima-ad"], .videoAdUi, .ytp-ad-module' +
                '{display:none !important;}';
              document.head.appendChild(smStyle);
            }
            // Meta-refresh redirect to an untrusted host and a
            // base target that forces every link into a new window
            // are ad exits, not player behaviour.
            var metas = document.querySelectorAll(
                'meta[http-equiv="refresh" i]');
            for (var mi = 0; mi < metas.length; mi++) {
              var mcontent =
                  metas[mi].getAttribute('content') || '';
              var murl = mcontent.split(';').slice(1).join(';')
                  .replace(/^\\s*url\\s*=\\s*/i, '')
                  .replace(/^['"]|['"]\\s*\$/g, '');
              if (murl && isUntrustedUrl(murl)) {
                metas[mi].parentElement &&
                    metas[mi].parentElement.removeChild(metas[mi]);
              }
            }
            var bases = document.querySelectorAll('base[target]');
            for (var bi = 0; bi < bases.length; bi++) {
              bases[bi].removeAttribute('target');
            }
            // Ad source scripts/styles themselves (StreamFlix
            // popunder kept retrying from pyppo/inkvm-type hosts,
            // 2026-12-29): remove script/link nodes pointing at
            // known ad hosts so a re-injected loader is dropped
            // on the next scan instead of firing again. Player
            // scripts live on trusted/stream hosts and carry none
            // of these marks.
            var adNodes =
                document.querySelectorAll('script[src], link[href]');
            for (var si = 0; si < adNodes.length; si++) {
              var adNode = adNodes[si];
              var adSrc = (adNode.getAttribute('src') ||
                  adNode.getAttribute('href') || '').toLowerCase();
              if (!adSrc) continue;
              for (var sk = 0; sk < adHostMarks.length; sk++) {
                if (adSrc.indexOf(adHostMarks[sk]) !== -1) {
                  if (adNode.parentElement) {
                    adNode.parentElement.removeChild(adNode);
                  }
                  break;
                }
              }
            }
            var genericPhrases = [
              'you won', 'claim now', '18+ only', 'adults only',
              'advertisement', 'sponsored', 'get the app',
              'install the app', 'download now', 'watch in hd'
            ];
            // In-page dialog-card form of the provider popup
            // (Abdul screenshot 2026-12-31): a centered white card
            // with only CLOSE / CONTINUE-style buttons over the
            // player, carrying loan/eligibility copy or Urdu
            // script. The JS confirm() form is stopped natively
            // by the host handlers; this catches the HTML form.
            // A card holding the video, a player iframe or real
            // form controls is never touched, a plain English
            // resume prompt with no ad copy stays, and the server
            // picker stays.
            try {
              var dlgBtnOk = {
                'close': 1, 'continue': 1, 'cancel': 1, 'ok': 1,
                'allow': 1, 'yes': 1, 'no': 1, 'dismiss': 1,
                'got it': 1, 'بند کریں': 1, 'جاری رکھیں': 1
              };
              var dlgCards = document.querySelectorAll(
                  'dialog, [role="dialog"], [role="alertdialog"], ' +
                  'div, section, aside');
              for (var dc = 0; dc < dlgCards.length && dc < 450; dc++) {
                var del = dlgCards[dc];
                if (!del.parentElement || del === document.body) continue;
                if (del.querySelector &&
                    del.querySelector(
                        'video, iframe, select, input, textarea')) {
                  continue;
                }
                var dtxt = (del.textContent || '').trim();
                if (!dtxt || dtxt.length > 320) continue;
                var dlow = dtxt.toLowerCase();
                if (isServerPickerText(dlow)) continue;
                if (/\\d+:\\d+/.test(dtxt)) continue;
                var dBtns = del.querySelectorAll('button, a');
                if (dBtns.length === 0 || dBtns.length > 3) continue;
                var dBtnAllOk = true;
                var dBtnHasGo = false;
                for (var db = 0; db < dBtns.length; db++) {
                  var dbt = (dBtns[db].textContent || '')
                      .trim().toLowerCase();
                  if (!dlgBtnOk[dbt]) { dBtnAllOk = false; break; }
                  if (dbt === 'continue' || dbt === 'allow' ||
                      dbt === 'ok' || dbt === 'جاری رکھیں') {
                    dBtnHasGo = true;
                  }
                }
                if (!dBtnAllOk || !dBtnHasGo) continue;
                var dAdCopy = /[\\u0600-\\u06FF]/.test(dtxt);
                if (!dAdCopy) {
                  for (var dp = 0; dp < adPhrases.length; dp++) {
                    if (dlow.indexOf(adPhrases[dp]) !== -1) {
                      dAdCopy = true;
                      break;
                    }
                  }
                }
                if (!dAdCopy) continue;
                var dIsDialog = del.tagName === 'DIALOG' ||
                    del.getAttribute('role') === 'dialog' ||
                    del.getAttribute('role') === 'alertdialog';
                if (!dIsDialog) {
                  var dRect = del.getBoundingClientRect();
                  var dVw = window.innerWidth || 0;
                  var dVh = window.innerHeight || 0;
                  if (!dVw || !dVh) continue;
                  if (dRect.width < dVw * 0.4 ||
                      dRect.width > dVw * 0.98 ||
                      dRect.height < 60 ||
                      dRect.height > dVh * 0.7) continue;
                  var dPz = computedPosZ(del);
                  if (dPz.pos !== 'fixed' && dPz.pos !== 'absolute') {
                    continue;
                  }
                  if (dPz.z < 100 &&
                      del.parentElement !== document.body) continue;
                  if (isTransparentBg(dPz.bg)) continue;
                }
                var dParent = del.parentElement;
                dParent.removeChild(del);
                // Dim backdrop that came with the card.
                var dSibs = dParent.children;
                for (var ds = 0; ds < dSibs.length; ds++) {
                  var dSib = dSibs[ds];
                  if (!dSib.querySelector) continue;
                  if (dSib.querySelector(
                      'video, iframe, button, select, input, textarea')) {
                    continue;
                  }
                  if ((dSib.textContent || '').trim().length > 30) {
                    continue;
                  }
                  var dSr = dSib.getBoundingClientRect();
                  if (dSr.width >= (window.innerWidth || 0) * 0.85 &&
                      dSr.height >= (window.innerHeight || 0) * 0.85) {
                    dSib.style.pointerEvents = 'none';
                    dSib.style.display = 'none';
                  }
                }
              }
            } catch(e) {}
            var nodes = document.querySelectorAll('div, section, aside, dialog, [role="dialog"], [role="alertdialog"]');
            for (var i = 0; i < nodes.length && i < 900; i++) {
              var el = nodes[i];
              if (!el.parentElement) continue;
              // Player protection (Finding 42): a container holding
              // the video or a nested player iframe is never
              // removed on a phrase hit — rating/title/server-label
              // text inside a player wrapper can carry a generic
              // phrase. (Buttons alone do not protect the card
              // itself: age-gate/captcha ad cards have buttons.)
              if (el.querySelector &&
                  el.querySelector('video, iframe')) continue;
              // textContent, not innerText: this scan runs on a timer
              // during playback and innerText forces layout each pass.
              var txt = (el.textContent || '').toLowerCase();
              if (isServerPickerText(txt)) continue;
              if (txt.length === 0 || txt.length > 320) continue;
              var hit = false;
              var genericOnly = true;
              for (var j = 0; j < adPhrases.length; j++) {
                if (txt.indexOf(adPhrases[j]) !== -1) {
                  hit = true;
                  if (genericPhrases.indexOf(adPhrases[j]) === -1) {
                    genericOnly = false;
                  }
                }
              }
              // Generic phrases alone ("you won", "18+ only") need a
              // second ad signal — an ad marker or overlay
              // positioning — before anything is removed.
              if (hit && genericOnly && !hasAdMarker(el)) {
                var epos = '';
                try {
                  epos = window.getComputedStyle(el).position || '';
                } catch(e) {}
                if (epos !== 'fixed' && epos !== 'absolute') {
                  hit = false;
                }
              }
              if (!hit && hasAdMarker(el) && !holdsPlayer(el) &&
                  !(el.querySelector && el.querySelector('iframe'))) {
                hit = true;
              }
              if (!hit) continue;
              // Remove the outermost small wrapper (the card), never a
              // container that also holds the player.
              var card = el;
              for (var up = 0; up < 4; up++) {
                var parent = card.parentElement;
                if (!parent || parent === document.body) break;
                // Never climb into a container holding the player
                // or real controls (play/quality buttons etc.).
                if (parent.querySelector &&
                    parent.querySelector(
                        'video, iframe, button, select, input, textarea')) {
                  break;
                }
                var ptxt = (parent.textContent || '');
                if (ptxt.length > 420) break;
                card = parent;
              }
              var cardParent = card.parentElement;
              if (cardParent) {
                cardParent.removeChild(card);
                // Dim backdrop that came with the card: a sibling
                // layer covering the screen with no video, frame or
                // controls of its own. Player wrappers hold at
                // least one of those, so they never match.
                var sibs = cardParent.children;
                for (var sb = 0; sb < sibs.length; sb++) {
                  var sib = sibs[sb];
                  if (!sib.querySelector) continue;
                  if (sib.querySelector(
                      'video, iframe, button, select, input, textarea')) {
                    continue;
                  }
                  if ((sib.textContent || '').trim().length > 30) continue;
                  var sr = sib.getBoundingClientRect();
                  if (sr.width >= (window.innerWidth || 0) * 0.85 &&
                      sr.height >= (window.innerHeight || 0) * 0.85) {
                    sib.style.pointerEvents = 'none';
                    sib.style.display = 'none';
                  }
                }
              }
            }
            var frames = document.querySelectorAll('iframe');
            // Largest-frame protection (Finding 43): real nested
            // players are commonly position:absolute inset:0
            // full-size frames on rotating untrusted hosts, and
            // loading-state players can be 0-height. The biggest
            // iframe on the page (and a sole iframe) is treated
            // as the player and never removed on size/position
            // alone; known ad hosts above still remove it.
            var biggestFrame = null;
            var biggestArea = 0;
            for (var bf = 0; bf < frames.length; bf++) {
              var br = frames[bf].getBoundingClientRect();
              var barea = br.width * br.height;
              if (barea > biggestArea) {
                biggestArea = barea;
                biggestFrame = frames[bf];
              }
            }
            for (var f = 0; f < frames.length; f++) {
              var fr = frames[f];
              var src = (fr.getAttribute('src') || '').toLowerCase();
              var bad = false;
              for (var k = 0; k < adHostMarks.length; k++) {
                if (src.indexOf(adHostMarks[k]) !== -1) { bad = true; break; }
              }
              if (!bad && src) {
                var rect = fr.getBoundingClientRect();
                // Tracking-pixel iframes and standard banner sizes on
                // an untrusted host are ads. A real nested player is
                // neither 1px nor an exact banner size, and a trusted
                // host is never touched here.
                var tiny = rect.width <= 2 || rect.height <= 2;
                // Tiny-frame grace: a loading player iframe can be
                // 0-height for a while. Only a frame that stays
                // tiny across scans for 10+ seconds (or a true
                // tracking pixel, tiny in both dimensions) counts.
                if (tiny &&
                    !(rect.width <= 2 && rect.height <= 2)) {
                  var tinySince = parseInt(
                      fr.getAttribute('data-sm-tiny-since') || '0', 10);
                  if (!tinySince) {
                    fr.setAttribute('data-sm-tiny-since',
                        String(Date.now()));
                    tiny = false;
                  } else if (Date.now() - tinySince < 10000) {
                    tiny = false;
                  }
                } else if (!tiny) {
                  fr.removeAttribute('data-sm-tiny-since');
                }
                var bannerSize =
                    (Math.abs(rect.width - 300) <= 4 &&
                        Math.abs(rect.height - 250) <= 4) ||
                    (Math.abs(rect.width - 728) <= 4 &&
                        Math.abs(rect.height - 90) <= 4) ||
                    (Math.abs(rect.width - 320) <= 4 &&
                        Math.abs(rect.height - 50) <= 4) ||
                    (Math.abs(rect.width - 320) <= 4 &&
                        Math.abs(rect.height - 100) <= 4) ||
                    (Math.abs(rect.width - 300) <= 4 &&
                        Math.abs(rect.height - 100) <= 4) ||
                    (Math.abs(rect.width - 300) <= 4 &&
                        Math.abs(rect.height - 50) <= 4) ||
                    (Math.abs(rect.width - 336) <= 4 &&
                        Math.abs(rect.height - 280) <= 4) ||
                    (Math.abs(rect.width - 250) <= 4 &&
                        Math.abs(rect.height - 250) <= 4) ||
                    (Math.abs(rect.width - 970) <= 4 &&
                        Math.abs(rect.height - 90) <= 4) ||
                    (Math.abs(rect.width - 970) <= 4 &&
                        Math.abs(rect.height - 250) <= 4) ||
                    (Math.abs(rect.width - 468) <= 4 &&
                        Math.abs(rect.height - 60) <= 4) ||
                    (Math.abs(rect.width - 160) <= 4 &&
                        Math.abs(rect.height - 600) <= 4) ||
                    (Math.abs(rect.width - 300) <= 4 &&
                        Math.abs(rect.height - 600) <= 4);
                // Modal ad frame: fixed/absolute, half the screen or
                // wider, untrusted host. A real nested player sits
                // in normal flow (static) or on a trusted host.
                var fpos = '';
                try {
                  fpos = window.getComputedStyle(fr).position || '';
                } catch(e) {}
                // Modal shape alone is not proof of an ad (that is
                // exactly how inset:0 players look): require an
                // ad marker on the frame as a second signal.
                var fz = 0;
                try {
                  fz = parseInt(
                      window.getComputedStyle(fr).zIndex || '0', 10) || 0;
                } catch(e) {}
                var modalAd = (fpos === 'fixed' || fpos === 'absolute') &&
                    rect.width >= (window.innerWidth || 0) * 0.5 &&
                    rect.height >= 150 &&
                    (hasAdMarker(fr) || fz >= 9999);
                // Sticky banner/social bar frame glued to the top
                // or bottom edge. A player frame is tall, so a
                // short wide untrusted frame at an edge is a bar.
                var stickyFrame =
                    rect.width >= (window.innerWidth || 0) * 0.7 &&
                    rect.height >= 30 && rect.height <= 160 &&
                    (rect.top <= 5 ||
                        rect.bottom >= (window.innerHeight || 0) - 5) &&
                    (fpos === 'fixed' || fpos === 'absolute' ||
                        hasAdMarker(fr));
                var isPlayerFrame = fr === biggestFrame ||
                    frames.length === 1;
                if ((bannerSize ||
                        (!isPlayerFrame &&
                            (tiny || modalAd || stickyFrame))) &&
                    isUntrustedUrl(src)) bad = true;
              }
              if (!bad && !src) {
                // srcdoc / about:blank modal frame: no host to
                // trust, so shape plus an ad signal decides. The
                // biggest/sole frame (the player) is exempt.
                var srect = fr.getBoundingClientRect();
                var spz = computedPosZ(fr);
                var sIsPlayer = fr === biggestFrame ||
                    frames.length === 1;
                if (!sIsPlayer &&
                    (spz.pos === 'fixed' || spz.pos === 'absolute') &&
                    srect.width >= (window.innerWidth || 0) * 0.5 &&
                    srect.height >= 150 &&
                    (hasAdMarker(fr) || spz.z >= 9999)) {
                  bad = true;
                }
              }
              if (bad && fr.parentElement) {
                fr.parentElement.removeChild(fr);
              }
            }
            // Basketball / spin-wheel game overlays (VidZee-style
            // ad game over the player). Narrow: fixed/absolute,
            // high-z or ad-marked or untrusted link/frame, holds
            // canvas/iframe/img, game wording, and NO video and no
            // trusted player frame inside.
            var gameRe = /basketball|shoot|score|spin|wheel|slot/i;
            var gameNodes = document.querySelectorAll(
                'div, section, aside, a');
            for (var g = 0; g < gameNodes.length; g++) {
              var gel = gameNodes[g];
              if (!gel.parentElement || gel === document.body) continue;
              if (gel.getAttribute &&
                  gel.getAttribute('data-sm-blocked')) continue;
              if (gel.querySelector && gel.querySelector('video')) continue;
              var gtxt = (gel.textContent || '');
              if (gtxt.length > 500) continue;
              if (!gameRe.test(gtxt) &&
                  !gameRe.test(gel.innerHTML || '')) continue;
              if (!gel.querySelector ||
                  !gel.querySelector('canvas, iframe, img')) continue;
              var gframe = gel.querySelector('iframe');
              // Any trusted player frame inside protects the
              // whole container, even beside an ad frame.
              var gframes = gel.querySelectorAll('iframe');
              var hasTrustedFrame = false;
              for (var gf = 0; gf < gframes.length; gf++) {
                var gsrc = gframes[gf].getAttribute('src') || '';
                if (gsrc && !isUntrustedUrl(gsrc)) {
                  hasTrustedFrame = true;
                  break;
                }
              }
              if (hasTrustedFrame) continue;
              var gpos = gel.style &&
                  (gel.style.position === 'fixed' ||
                   gel.style.position === 'absolute');
              var gz = parseInt(
                  (gel.style && gel.style.zIndex) || '0', 10) || 0;
              if (!gpos || gz === 0) {
                try {
                  var cs = window.getComputedStyle(gel);
                  if (!gpos) {
                    gpos = cs.position === 'fixed' ||
                        cs.position === 'absolute';
                  }
                  if (gz === 0) gz = parseInt(cs.zIndex || '0', 10) || 0;
                } catch(e) {}
              }
              if (!gpos) continue;
              var guntrusted =
                  (gel.tagName === 'A' &&
                      isUntrustedUrl(gel.getAttribute('href') || '')) ||
                  (gframe && isUntrustedUrl(
                      gframe.getAttribute('src') || ''));
              if (gz < 1000 && !hasAdMarker(gel) && !guntrusted) continue;
              gel.setAttribute('data-sm-blocked', '1');
              gel.style.pointerEvents = 'none';
              gel.style.display = 'none';
            }
            // First-click click-catcher overlays, fake play layers
            // and sticky banners/social bars. Inline-positioned,
            // ad-marked, untrusted-link and body-level candidates
            // are measured (body-level catches stylesheet-positioned
            // layers ad scripts append last). Anything holding the
            // video, a nested player iframe or real controls (play,
            // quality, subtitle buttons) is left exactly as it is,
            // except the fake-play shape, which allows one button
            // and demands an ad signal of its own.
            var vw = window.innerWidth || 0;
            var vh = window.innerHeight || 0;
            if (vw > 0 && vh > 0) {
              var cands = document.querySelectorAll('div, a, span, section');
              for (var c = 0; c < cands.length && c < 900; c++) {
                var cand = cands[c];
                if (!cand.parentElement || cand === document.body) continue;
                if (cand.getAttribute &&
                    cand.getAttribute('data-sm-blocked')) continue;
                if (isServerPickerText(
                    (cand.textContent || '').toLowerCase())) continue;
                var inlinePos = cand.style &&
                    (cand.style.position === 'fixed' ||
                     cand.style.position === 'absolute');
                var marked = hasAdMarker(cand);
                var anchorBad = cand.tagName === 'A' &&
                    isUntrustedUrl(cand.getAttribute('href') || '');
                var bodyLevel = cand.parentElement === document.body;
                if (!inlinePos && !marked && !anchorBad && !bodyLevel) {
                  continue;
                }
                if (cand.querySelector &&
                    cand.querySelector(
                        'video, iframe, select, input, textarea')) {
                  continue;
                }
                var candButtons = cand.querySelectorAll
                    ? cand.querySelectorAll('button').length : 0;
                var r = cand.getBoundingClientRect();
                if (r.width <= 0 || r.height <= 0) continue;
                var cpz = computedPosZ(cand);
                var z = cpz.z;
                var coversScreen =
                    r.width >= vw * 0.85 && r.height >= vh * 0.85;
                var stickyBar = r.width >= vw * 0.7 &&
                    r.height >= 30 && r.height <= 280 &&
                    (r.top <= 5 || r.bottom >= vh - 5) &&
                    (cpz.pos === 'fixed' || cpz.pos === 'absolute' ||
                        marked || anchorBad);
                var txtLen = (cand.textContent || '').length;
                if (isPureClickCatcher(cand) ||
                    isFakePlayOverlay(cand)) {
                  // Invisible popunder layer or fake play overlay
                  // over the player: the tap must reach the video,
                  // not the ad.
                  cand.setAttribute('data-sm-blocked', '1');
                  cand.style.pointerEvents = 'none';
                  cand.style.display = 'none';
                } else if (candButtons === 0 && coversScreen &&
                    txtLen <= 120 &&
                    !(cand.querySelector &&
                        cand.querySelector('svg')) &&
                    (z >= 10000 || marked || anchorBad)) {
                  cand.setAttribute('data-sm-blocked', '1');
                  cand.style.pointerEvents = 'none';
                  cand.style.display = 'none';
                } else if (candButtons === 0 && r.width >= 70 && r.width <= 300 &&
                    r.height >= 70 && r.height <= 300 &&
                    Math.abs(r.width - r.height) <= r.width * 0.35 &&
                    r.bottom >= vh - 40 &&
                    cand.querySelector &&
                    cand.querySelector('img, canvas') &&
                    (marked || anchorBad ||
                     /promo|reward|gift|prize|bonus|offer/i.test(
                         cand.innerHTML || ''))) {
                  // Large circular promo orb floating over the player
                  // controls (VidZee screenshot 2026-12-28). Narrow:
                  // fixed/absolute or ad-marked candidates only, no
                  // video/controls inside (checked above), promo
                  // wording or an untrusted link required.
                  cand.setAttribute('data-sm-blocked', '1');
                  cand.style.pointerEvents = 'none';
                  cand.style.display = 'none';
                } else if (candButtons === 0 && stickyBar &&
                    (marked || anchorBad ||
                    (cand.querySelector &&
                     cand.querySelector('a[href]') &&
                     isUntrustedUrl(
                         cand.querySelector('a[href]')
                             .getAttribute('href') || '')))) {
                  // Sticky banner / social bar at an edge. Real
                  // player control bars hold buttons (excluded
                  // above); this shape needs an ad marker or an
                  // untrusted link of its own.
                  cand.setAttribute('data-sm-blocked', '1');
                  cand.style.pointerEvents = 'none';
                  cand.style.display = 'none';
                } else if (candButtons === 0 && anchorBad &&
                    cand.querySelector &&
                    cand.querySelector('img') &&
                    r.width >= vw * 0.5 && r.height >= 60 &&
                    r.height <= 400) {
                  // Wide image ad card linking off-site (native
                  // banner shape). Trusted server links and small
                  // footer links stay.
                  cand.setAttribute('data-sm-blocked', '1');
                  cand.style.pointerEvents = 'none';
                  cand.style.display = 'none';
                }
              }
            }
            // An untrusted link must not open a new window even if a
            // synthetic click slips past the click guard below.
            var links = document.querySelectorAll('a[target]');
            for (var l = 0; l < links.length; l++) {
              var t = (links[l].getAttribute('target') || '').toLowerCase();
              if ((t === '_blank' || t === '_new') &&
                  isUntrustedUrl(links[l].getAttribute('href') || '')) {
                links[l].removeAttribute('target');
              }
            }
          } catch(e) {}
          window.__smCleanupRunning = false;
        };
        cleanupAds();
        // This script is injected on page-started AND page-finished, so
        // register the timer/observer once per document; otherwise each
        // injection stacks another full-page scan during playback. The
        // observer also coalesces bursts (including the removals
        // cleanupAds itself makes) into one scheduled pass.
        if (!window.__smAdCleanup) {
          window.__smAdCleanup = true;
          setInterval(cleanupAds, 4000);
          try {
            var adScheduled = false;
            var adObserver = new MutationObserver(function() {
              if (adScheduled) return;
              adScheduled = true;
              setTimeout(function() {
                adScheduled = false;
                cleanupAds();
              }, 1200);
            });
            var startObserving = function() {
              if (document.body) {
                adObserver.observe(document.body,
                    { childList: true, subtree: true });
              } else {
                setTimeout(startObserving, 300);
              }
            };
            startObserving();
          } catch(e) {}
        }

        if (!window.__smAdClickGuard) {
          window.__smAdClickGuard = true;
          // A catcher injected (or style-flipped visible) between
          // cleanup scans must not take the tap: absorb the press
          // in capture phase, hide the layer, and let the next tap
          // reach the player. Pointer/touch are covered because
          // popunder layers often fire on press, not on click.
          // Only the pure-catcher / fake-play shapes absorb; real
          // controls, links and the video are never touched here.
          var absorbDownloadPress = function(e) {
            try {
              var node = e.target;
              for (var depth = 0; node && depth < 6; depth++) {
                if (node === document.body ||
                    node === document.documentElement) break;
                if (isProviderDownloadControl(node) ||
                    (node.getAttribute &&
                     node.getAttribute('data-sm-download-blocked'))) {
                  disableProviderDownloadControls();
                  e.preventDefault();
                  e.stopPropagation();
                  if (e.stopImmediatePropagation) {
                    e.stopImmediatePropagation();
                  }
                  return true;
                }
                node = node.parentElement;
              }
            } catch(err) {}
            return false;
          };
          var absorbOverlayPress = function(e) {
            try {
              if (absorbDownloadPress(e)) return true;
              var node = e.target;
              for (var depth = 0; node && depth < 6; depth++) {
                if (node === document.body ||
                    node === document.documentElement) break;
                if (isPureClickCatcher(node) ||
                    isFakePlayOverlay(node)) {
                  node.setAttribute('data-sm-blocked', '1');
                  node.style.pointerEvents = 'none';
                  node.style.display = 'none';
                  e.preventDefault();
                  e.stopPropagation();
                  return true;
                }
                node = node.parentElement;
              }
            } catch(err) {}
            return false;
          };
          document.addEventListener('pointerdown',
              absorbOverlayPress, true);
          document.addEventListener('touchstart',
              absorbOverlayPress, true);
          document.addEventListener('click', function(e) {
            if (absorbOverlayPress(e)) return false;
            var target = e.target;
            while (target && target.tagName !== 'A' &&
                   target.tagName !== 'AREA') {
              target = target.parentElement;
            }
            if (target && (target.tagName === 'A' ||
                           target.tagName === 'AREA')) {
              var href = (target.getAttribute('href') || '').trim();
              // VidMeth server-picker taps (Pulsar/Hyperion/
              // Vortex) may link to a mirror host outside the
              // trusted list; blocking the tap left that screen
              // stuck. Allow the named picker link unless its
              // href itself carries an ad-host mark — the Dart
              // navigation delegate still stops explicit ad
              // hosts (pyppo/inkvm etc.) on the way out.
              var pickerTxt =
                  (target.textContent || '').trim().toLowerCase();
              var pickerHref = href.toLowerCase();
              var pickerAdMark = false;
              for (var pk = 0; pk < adHostMarks.length; pk++) {
                if (pickerHref.indexOf(adHostMarks[pk]) !== -1) {
                  pickerAdMark = true;
                  break;
                }
              }
              if ((pickerTxt === 'pulsar' ||
                      pickerTxt === 'hyperion' ||
                      pickerTxt === 'vortex') &&
                  !pickerAdMark) {
                return true;
              }
              if (href && isUntrustedUrl(href)) {
                e.preventDefault();
                e.stopPropagation();
                return false;
              }
            }
            var btn = e.target;
            while (btn && !(btn.getAttribute &&
                   btn.getAttribute('formaction'))) {
              btn = btn.parentElement;
            }
            if (btn && isUntrustedUrl(btn.getAttribute('formaction'))) {
              e.preventDefault();
              e.stopPropagation();
              return false;
            }
          }, true);
          document.addEventListener('submit', function(e) {
            var form = e.target;
            var action = form && form.getAttribute
                ? (form.getAttribute('action') || '') : '';
            if (action && isUntrustedUrl(action)) {
              e.preventDefault();
              e.stopPropagation();
              return false;
            }
          }, true);
        }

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
          var found = false;
          try {
            var vids = document.querySelectorAll('video');
            for (var vi = 0; vi < vids.length; vi++) {
              var v = vids[vi];
              if (v.audioTracks) {
                for (var i = 0; i < v.audioTracks.length; i++) {
                  var track = v.audioTracks[i];
                  var lang = (track.language || '').toLowerCase();
                  var label = (track.label || '').toLowerCase();
                  var isHindiTrack = lang === 'hi' ||
                      lang.indexOf('hi-') === 0 ||
                      label.indexOf('hindi') !== -1;
                  track.enabled = isHindiTrack;
                  if (isHindiTrack) found = true;
                }
              }
            }
            // Player audio menu already open in the main frame:
            // pick the Hindi audio option once. Exact short labels
            // only, and never a subtitle/caption entry, so Hindi
            // subtitles cannot be mistaken for Hindi audio
            // (Server 4 screenshot 2026-12-29).
            if (!window.__smHindiAudioPicked) {
              var opts = document.querySelectorAll(
                  'button, li, [role="menuitem"], [role="option"]');
              for (var oi = 0; oi < opts.length; oi++) {
                var otxt = (opts[oi].textContent || '')
                    .trim().toLowerCase();
                var orect = opts[oi].getBoundingClientRect
                    ? opts[oi].getBoundingClientRect() : null;
                var ovisible = !!orect && orect.width > 0 &&
                    orect.height > 0;
                if (ovisible &&
                    (otxt === 'hindi' || otxt === 'hindi dubbed' ||
                     otxt === 'hindi audio' || otxt === 'hin' ||
                     otxt.indexOf('hindi - ') === 0 ||
                     otxt.indexOf('hindi (') === 0) &&
                    otxt.indexOf('subtitle') === -1 &&
                    otxt.indexOf('caption') === -1) {
                  window.__smHindiAudioPicked = true;
                  found = true;
                  opts[oi].click();
                  break;
                }
              }
            }
          } catch(e) {}
          return found;
        };
        trySelectHindiAudio();
        if (!window.__smHindiAudioTimer) {
          window.__smHindiAudioTimer = setInterval(function() {
            if (trySelectHindiAudio()) {
              clearInterval(window.__smHindiAudioTimer);
              window.__smHindiAudioTimer = null;
            }
          }, 2000);
          setTimeout(function() {
            if (window.__smHindiAudioTimer) {
              clearInterval(window.__smHindiAudioTimer);
              window.__smHindiAudioTimer = null;
            }
          }, 30000);
        }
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
