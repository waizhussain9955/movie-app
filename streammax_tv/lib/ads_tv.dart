import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'server_config.dart';

/// TV ads, controlled from the backend (servers.json `ads.tv`).
///
/// Safety rules so remote focus and current behaviour never break:
/// - Default OFF with no unit ids: nothing initialises, nothing
///   shows, layout is identical to before.
/// - Every ad auto-dismisses in backend-set seconds
///   (autoDismissSeconds / bannerAutoDismissSeconds /
///   schedule.autoDismissSeconds), because on TV the user may not
///   be able to reach a close button. Remote OK/Back also closes
///   the in-app overlay, and focus returns to where it was.
/// - Ads never show while the player is active; a scheduled ad
///   waits until playback closes.
/// - The AdMob App ID must be in AndroidManifest (one build);
///   the backend controls switches and unit ids only.
class TvAds {
  TvAds._();
  static final TvAds instance = TvAds._();

  bool _initialised = false;
  bool _initialising = false;
  InterstitialAd? _interstitial;
  DateTime? _interstitialLoadedAt;
  bool _loadingInterstitial = false;
  bool _showing = false;
  bool _attempting = false;
  int _overlayGeneration = 0;
  Timer? _scheduleRetryTimer;
  bool playerActive = false;
  bool _scheduleStarted = false;
  int _scheduledShown = 0;
  final List<Timer> _scheduleTimers = [];
  Timer? _autoDismissTimer;
  FocusNode? _focusBeforeAd;

  /// In-app full-screen ad overlay state (scheduled/interstitial
  /// when a banner unit is configured). Null = no overlay.
  final ValueNotifier<BannerAd?> overlayAd = ValueNotifier(null);
  final ValueNotifier<int> overlaySecondsLeft = ValueNotifier(0);
  Timer? _overlayTimer;

  TvAdsConfig get _ads => TvServerConfigService.current.ads;

  Future<bool> ensureInitialised() async {
    if (_initialised) return true;
    if (_initialising || !_ads.anyOn) return false;
    _initialising = true;
    try {
      await TvServerConfigService.ensureLoaded();
      if (!_ads.anyOn) return false;
      await MobileAds.instance.initialize();
      _initialised = true;
      return true;
    } catch (_) {
      return false;
    } finally {
      _initialising = false;
    }
  }

  void _rememberFocus() {
    _focusBeforeAd = FocusManager.instance.primaryFocus;
  }

  void _restoreFocus() {
    final node = _focusBeforeAd;
    _focusBeforeAd = null;
    if (node != null && node.canRequestFocus && node.context != null) {
      node.requestFocus();
    }
  }

  void preloadInterstitial() {
    if (!_ads.interstitialOn ||
        _interstitial != null ||
        _loadingInterstitial) {
      return;
    }
    _loadingInterstitial = true;
    ensureInitialised().then((ok) {
      if (!ok) {
        _loadingInterstitial = false;
        return;
      }
      InterstitialAd.load(
        adUnitId: _ads.interstitialUnitId,
        request: const AdRequest(),
        adLoadCallback: InterstitialAdLoadCallback(
          onAdLoaded: (ad) {
            _interstitial = ad;
            _interstitialLoadedAt = DateTime.now();
            _loadingInterstitial = false;
          },
          onAdFailedToLoad: (_) {
            _loadingInterstitial = false;
          },
        ),
      );
    });
  }

  /// Backend schedule (ads.tv.schedule only, separate from mobile):
  /// e.g. 20 and 70 minutes, max 2. Ships disabled.
  void startSchedule() {
    if (_scheduleStarted) return;
    _scheduleStarted = true;
    TvServerConfigService.ensureLoaded().then((_) {
      if (!_ads.scheduleOn) return;
      preloadInterstitial();
      final times = _ads.scheduleAdTimesMinutes
          .take(_ads.scheduleMaxAdsPerSession);
      for (final minutes in times) {
        _scheduleTimers.add(Timer(Duration(minutes: minutes), () {
          if (_scheduledShown < _ads.scheduleMaxAdsPerSession) {
            maybeShowInterstitial(scheduled: true);
          }
        }));
      }
    });
  }

  void closeOverlay() {
    _overlayGeneration++;
    _overlayTimer?.cancel();
    _overlayTimer = null;
    final ad = overlayAd.value;
    overlayAd.value = null;
    overlaySecondsLeft.value = 0;
    _showing = false;
    ad?.dispose();
    _restoreFocus();
    preloadInterstitial();
  }

  Future<void> _showOverlay({required bool scheduled}) async {
    final generation = ++_overlayGeneration;
    final ok = await ensureInitialised();
    if (!ok || playerActive || generation != _overlayGeneration) {
      _showing = false;
      return;
    }
    _rememberFocus();
    late final BannerAd ad;
    ad = BannerAd(
      adUnitId: _ads.bannerUnitId,
      size: AdSize.leaderboard,
      request: const AdRequest(),
      listener: BannerAdListener(
        onAdLoaded: (_) {
          if (playerActive || generation != _overlayGeneration) {
            ad.dispose();
            _showing = false;
            _restoreFocus();
            return;
          }
          overlayAd.value = ad;
          var left = scheduled
              ? _ads.scheduleAutoDismissSeconds
              : _ads.autoDismissSeconds;
          overlaySecondsLeft.value = left;
          if (scheduled) _scheduledShown++;
          SharedPreferences.getInstance()
              .then((prefs) => prefs.setInt(
                    'tv_ad_last_interstitial',
                    DateTime.now().millisecondsSinceEpoch,
                  ))
              .catchError((_) => false);
          _overlayTimer?.cancel();
          _overlayTimer =
              Timer.periodic(const Duration(seconds: 1), (timer) {
            left--;
            overlaySecondsLeft.value = left;
            if (left <= 0) closeOverlay();
          });
        },
        onAdFailedToLoad: (failedAd, _) {
          failedAd.dispose();
          _showing = false;
          _restoreFocus();
        },
      ),
    );
    ad.load();
  }

  /// Fire-and-forget: shows only a ready ad past its cooldown,
  /// never over the player, always auto-dismissing in seconds.
  Future<void> maybeShowInterstitial({bool scheduled = false}) async {
    if (_attempting || _showing || overlayAd.value != null) return;
    _attempting = true;
    try {
      await _maybeShowInterstitial(scheduled: scheduled);
    } finally {
      _attempting = false;
    }
  }

  Future<void> _maybeShowInterstitial({bool scheduled = false}) async {
    if (!scheduled && !_ads.interstitialOn && !_ads.bannerOn) return;
    if (scheduled && !_ads.scheduleOn) return;
    if (playerActive) {
      if (scheduled &&
          _scheduledShown < _ads.scheduleMaxAdsPerSession) {
        _scheduleRetryTimer?.cancel();
        _scheduleRetryTimer = Timer(const Duration(seconds: 60), () {
          if (_ads.scheduleOn &&
              _scheduledShown < _ads.scheduleMaxAdsPerSession) {
            maybeShowInterstitial(scheduled: true);
          }
        });
      }
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final last = prefs.getInt('tv_ad_last_interstitial');
      if (!scheduled && last != null) {
        final gap = DateTime.now().millisecondsSinceEpoch - last;
        if (gap <
            Duration(minutes: _ads.interstitialCooldownMinutes)
                .inMilliseconds) {
          preloadInterstitial();
          return;
        }
      }
    } catch (_) {}
    if (playerActive) return;
    _showing = true;
    // In-app overlay is preferred: it can always auto-dismiss and
    // remote OK/Back can close it, with focus restored after.
    if (_ads.bannerOn) {
      await _showOverlay(scheduled: scheduled);
      return;
    }
    final ad = _interstitial;
    final stale = _interstitialLoadedAt == null ||
        DateTime.now().difference(_interstitialLoadedAt!) >
            const Duration(minutes: 50);
    if (ad == null || stale) {
      ad?.dispose();
      _interstitial = null;
      _interstitialLoadedAt = null;
      _showing = false;
      preloadInterstitial();
      return;
    }
    _interstitial = null;
    _interstitialLoadedAt = null;
    _rememberFocus();
    var done = false;
    void finish() {
      if (done) return;
      done = true;
      _autoDismissTimer?.cancel();
      _autoDismissTimer = null;
      _showing = false;
      ad.dispose();
      _restoreFocus();
      preloadInterstitial();
    }

    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdShowedFullScreenContent: (_) {
        if (scheduled) _scheduledShown++;
        SharedPreferences.getInstance()
            .then((prefs) => prefs.setInt(
                  'tv_ad_last_interstitial',
                  DateTime.now().millisecondsSinceEpoch,
                ))
            .catchError((_) => false);
        // Native full-screen ad: auto-dismiss in backend seconds
        // so it can never stay stuck on the TV.
        _autoDismissTimer?.cancel();
        _autoDismissTimer = Timer(
          Duration(
              seconds: scheduled
                  ? _ads.scheduleAutoDismissSeconds
                  : _ads.autoDismissSeconds),
          finish,
        );
      },
      onAdDismissedFullScreenContent: (_) => finish(),
      onAdFailedToShowFullScreenContent: (_, __) => finish(),
    );
    try {
      await ad.show();
    } catch (_) {
      finish();
    }
  }
}

/// Full-screen in-app ad overlay with countdown. Remote OK or
/// Back closes it early; otherwise it closes itself in seconds.
class TvAdOverlay extends StatelessWidget {
  const TvAdOverlay({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<BannerAd?>(
      valueListenable: TvAds.instance.overlayAd,
      builder: (context, ad, _) {
        if (ad == null) return const SizedBox.shrink();
        return Material(
            color: Colors.black87,
            child: Focus(
              autofocus: true,
              onKeyEvent: (node, event) {
                if (event is KeyDownEvent &&
                    (event.logicalKey == LogicalKeyboardKey.select ||
                        event.logicalKey == LogicalKeyboardKey.enter ||
                        event.logicalKey == LogicalKeyboardKey.escape ||
                        event.logicalKey == LogicalKeyboardKey.goBack)) {
                  TvAds.instance.closeOverlay();
                  return KeyEventResult.handled;
                }
                // Trap focus: arrows/tab must not reach the
                // content behind the ad overlay.
                if (event is KeyDownEvent || event is KeyRepeatEvent) {
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: ad.size.width.toDouble(),
                      height: ad.size.height.toDouble(),
                      child: AdWidget(ad: ad),
                    ),
                    const SizedBox(height: 16),
                    ValueListenableBuilder<int>(
                      valueListenable: TvAds.instance.overlaySecondsLeft,
                      builder: (context, left, _) => Text(
                        'Ad band honay mein $left second — band karne ke liye OK dabao',
                        style: const TextStyle(
                            color: Colors.white, fontSize: 20),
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

/// Bottom banner for the home screen. Collapses while ads are
/// off, auto-hides in backend seconds, returns after the repeat
/// gap, and can be closed from the remote.
class TvBannerAd extends StatefulWidget {
  const TvBannerAd({super.key});

  @override
  State<TvBannerAd> createState() => _TvBannerAdState();
}

class _TvBannerAdState extends State<TvBannerAd> {
  BannerAd? _ad;
  bool _loaded = false;
  bool _visible = false;
  Timer? _retryTimer;
  Timer? _hideTimer;
  final _closeFocus = FocusNode();
  bool _starting = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    final seconds =
        TvServerConfigService.current.ads.bannerAutoDismissSeconds;
    _hideTimer = Timer(Duration(seconds: seconds), () => _hide());
  }

  void _hide() {
    if (!mounted) return;
    _hideTimer?.cancel();
    // Only move focus if the user is actually on the banner close
    // button; auto-hide must never steal focus from browsing.
    if (_closeFocus.hasFocus) {
      FocusScope.of(context).nextFocus();
    }
    setState(() => _visible = false);
    _retryTimer?.cancel();
    final repeat = TvServerConfigService.current.ads.bannerRepeatSeconds;
    _retryTimer = Timer(Duration(seconds: repeat), () {
      if (mounted) _start();
    });
  }

  Future<void> _start() async {
    if (_starting) return;
    _starting = true;
    try {
      await _startBanner();
    } finally {
      _starting = false;
    }
  }

  Future<void> _startBanner() async {
    await TvServerConfigService.ensureLoaded();
    if (!mounted) return;
    TvAds.instance.preloadInterstitial();
    TvAds.instance.startSchedule();
    if (!TvServerConfigService.current.ads.bannerOn) return;
    if (_ad != null && _loaded) {
      setState(() => _visible = true);
      _scheduleHide();
      return;
    }
    final ok = await TvAds.instance.ensureInitialised();
    if (!ok || !mounted || _ad != null) return;
    _ad = BannerAd(
      adUnitId: TvServerConfigService.current.ads.bannerUnitId,
      size: AdSize.leaderboard,
      request: const AdRequest(),
      listener: BannerAdListener(
        onAdLoaded: (_) {
          if (!mounted) return;
          setState(() {
            _loaded = true;
            _visible = true;
          });
          _scheduleHide();
        },
        onAdFailedToLoad: (ad, _) {
          ad.dispose();
          _ad = null;
          _loaded = false;
          _retryTimer?.cancel();
          _retryTimer = Timer(const Duration(seconds: 60), () {
            if (mounted) _start();
          });
        },
      ),
    )..load();
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    _hideTimer?.cancel();
    _closeFocus.dispose();
    _ad?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded || !_visible || _ad == null) {
      return const SizedBox.shrink();
    }
    return Container(
      alignment: Alignment.center,
      margin: const EdgeInsets.only(top: 10),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IgnorePointer(
            child: SizedBox(
              width: _ad!.size.width.toDouble(),
              height: _ad!.size.height.toDouble(),
              child: AdWidget(ad: _ad!),
            ),
          ),
          IconButton(
            focusNode: _closeFocus,
            tooltip: 'Ad band karo',
            icon: const Icon(Icons.close, color: Colors.white),
            onPressed: _hide,
          ),
        ],
      ),
    );
  }
}
