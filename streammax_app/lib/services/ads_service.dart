import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding, AppLifecycleState;
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ads_schedule_logic.dart';
import 'server_config.dart';
import 'server_config_service.dart';

int _appOpenRetries = 0; // Finding 199
DateTime? _appOpenWindowStart; // Sweep1: launch window only

/// Rewarded ads: shown before a download starts (user watches a short
/// ad, then the download begins). If no ad is ready, the download
/// proceeds immediately — ads never block the user.
class AdsService {
  AdsService._();
  static final AdsService instance = AdsService._();

  static const String rewardedUnitId =
      'ca-app-pub-9248835307778817/7628488121';
  static const String rewardedInterstitialUnitId =
      'ca-app-pub-9248835307778817/6129226709';
  static const String appOpenUnitId =
      'ca-app-pub-9248835307778817/1528470867';

  RewardedAd? _rewarded;
  DateTime? _rewardedLoadedAt;
  bool _loading = false;
  DateTime? _lastShown;
  RewardedInterstitialAd? _rewardedInterstitial;
  DateTime? _rewardedInterstitialLoadedAt;
  bool _loadingRI = false;
  DateTime? _lastShownRI;
  /// One full-screen ad at a time across all formats.
  bool _fullScreenAdShowing = false;
  AppOpenAd? _appOpen;
  DateTime? _appOpenLoadedAt;
  bool _loadingAO = false;
  DateTime? _lastShownAO;
  // Abdul schedule (2027-01-01): session clock starts when ads
  // init first runs; cold reopen = new session, timer resets.
  DateTime? _sessionStartedAt;
  int _scheduledShown = 0;
  Timer? _scheduleTimer;
  static bool playerVisible = false;

  bool get _scheduleDue {
    final start = _sessionStartedAt;
    if (start == null) return false;
    return AdsScheduleLogic.isDue(
      enabled: _ads.scheduleEnabled,
      adTimesMinutes: _ads.scheduleAdTimesMinutes,
      maxAdsPerSession: _ads.scheduleMaxAdsPerSession,
      shownThisSession: _scheduledShown,
      elapsed: DateTime.now().difference(start),
    );
  }

  void _startSchedule() {
    _sessionStartedAt ??= DateTime.now();
    // Light 30s tick: no hang, pending ad waits out the player.
    _scheduleTimer ??= Timer.periodic(const Duration(seconds: 30), (_) {
      if (!_scheduleDue || playerVisible || _fullScreenAdShowing) return;
      if (WidgetsBinding.instance.lifecycleState !=
          AppLifecycleState.resumed) {
        return;
      }
      maybeShowRewardedInterstitial(scheduled: true);
    });
  }

  // Caps survive app restarts: last-shown times are persisted, so the
  // app-open ad does not fire on every cold start.
  Future<void> loadCapState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      DateTime? read(String k) {
        final v = prefs.getInt(k);
        if (v == null) return null;
        final dt = DateTime.fromMillisecondsSinceEpoch(v);
        // Finding 200: future cap timestamp (clock change /
        // restore) must not disable ads until that date.
        return dt.isAfter(DateTime.now()) ? null : dt;
      }
      _lastShown = read('ad_last_rewarded');
      _lastShownRI = read('ad_last_rewarded_interstitial');
      _lastShownAO = read('ad_last_app_open');
    } catch (_) {}
  }

  /// Preloaded full-screen ads expire (~1 hour); showing a stale one
  /// fails and must not consume the cap.
  static bool _isStale(DateTime? loadedAt) =>
      loadedAt == null ||
      DateTime.now().difference(loadedAt) > const Duration(minutes: 50);

  void _saveCap(String key, DateTime when) {
    SharedPreferences.getInstance()
        .then((prefs) => prefs.setInt(key, when.millisecondsSinceEpoch))
        .catchError((_) => false);
  }

  AdsConfig get _ads => ServerConfigService.current.ads;

  void preloadRewarded() {
    if (!_ads.rewardedOn || _rewarded != null || _loading) return;
    _loading = true;
    RewardedAd.load(
      adUnitId: _ads.unitId('rewarded', rewardedUnitId),
      request: const AdRequest(),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (ad) {
          _rewarded = ad;
          _rewardedLoadedAt = DateTime.now();
          _loading = false;
        },
        onAdFailedToLoad: (error) {
          debugPrint('[Ads] Rewarded failed: $error');
          _loading = false;
        },
      ),
    );
  }

  /// Shows the rewarded ad if one is ready and at least 5 minutes have
  /// passed since the last one, then runs [then] either way.
  Future<void> showRewardedThen(void Function() then) async {
    if (!_ads.rewardedOn) {
      then();
      return;
    }
    final now = DateTime.now();
    final capped = _lastShown != null &&
        now.difference(_lastShown!) < const Duration(minutes: 5);
    final ad = _rewarded;
    if (_fullScreenAdShowing) {
      then();
      return;
    }
    if (ad == null || capped || _isStale(_rewardedLoadedAt)) {
      if (ad != null && _isStale(_rewardedLoadedAt)) {
        ad.dispose();
        _rewarded = null;
        _rewardedLoadedAt = null;
      }
      preloadRewarded();
      then();
      return;
    }
    _rewarded = null;
    _rewardedLoadedAt = null;
    _fullScreenAdShowing = true;
    var done = false;
    var shown = false;
    Timer? safetyTimer;
    void finish() {
      if (done) return;
      done = true;
      safetyTimer?.cancel();
      _fullScreenAdShowing = false;
      ad.dispose();
      preloadRewarded();
      then();
    }

    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdShowedFullScreenContent: (_) {
        shown = true;
        _lastShown = DateTime.now();
        _saveCap('ad_last_rewarded', _lastShown!);
      },
      onAdDismissedFullScreenContent: (_) => finish(),
      onAdFailedToShowFullScreenContent: (_, __) {
        // Show failed: cap was never stamped, nothing to roll back.
        finish();
      },
    );
    // Sweep1: same stuck-flag guard as the other formats. If
    // the ad never actually appears and no callback arrives,
    // the download must still start instead of hanging.
    safetyTimer = Timer(const Duration(seconds: 30), () {
      if (!shown) finish();
    });
    try {
      await ad.show(onUserEarnedReward: (_, __) {
        // Abdul condition: reward complete honay par ad khud
        // khatam ho jaye. AdMob full-screen ad ko code se band
        // karne nahi deta (close user ko hi dabana parta hai),
        // is liye reward milte hi 2 second mein flow khud aage
        // barh jata hai: ad dispose ho jata hai aur download
        // shuru ho jata hai, user close dabaye ya na dabaye.
        // Reward na mile to kuch nahi hota, user close karke
        // aage barh sakta hai jaisa pehle tha.
        Timer(const Duration(seconds: 2), finish);
      });
    } catch (_) {
      finish();
    }
  }
}


extension AdsServiceFormats on AdsService {
  // Extensions cannot hold instance fields; static is fine here
  // because AdsService is a singleton.
  static Timer? _refreshTimer;

  static bool _configListenerOn = false;

  void preloadAll() {
    _startSchedule();
    // Finding 238: backend ads switch/unit change applies in
    // this session: drop preloaded ads for formats now off (or
    // with a new unit) and preload what is now on.
    if (!_configListenerOn) {
      _configListenerOn = true;
      ServerConfigService.configRevision.addListener(() {
        // Finding 238: the cached-config bump at load start is
        // not a backend switch; preloading on it bypassed the
        // settled wait. Only react once the round has settled.
        if (!ServerConfigService.settled.value) return;
        if (!_ads.rewardedOn) {
          _rewarded?.dispose();
          _rewarded = null;
          _rewardedLoadedAt = null;
        }
        if (!_ads.rewardedInterstitialOn) {
          _rewardedInterstitial?.dispose();
          _rewardedInterstitial = null;
          _rewardedInterstitialLoadedAt = null;
        }
        if (!_ads.appOpenOn) {
          _appOpen?.dispose();
          _appOpen = null;
          _appOpenLoadedAt = null;
        }
        preloadRewarded();
        preloadRewardedInterstitial();
        preloadAppOpen();
      });
    }
    preloadRewarded();
    preloadRewardedInterstitial();
    preloadAppOpen();
    // Finding 224: refresh before the 50-min stale point.
    _refreshTimer ??= Timer.periodic(const Duration(minutes: 45), (_) {
      if (AdsService._isStale(_rewardedLoadedAt)) {
        _rewarded?.dispose();
        _rewarded = null;
        preloadRewarded();
      }
      if (AdsService._isStale(_rewardedInterstitialLoadedAt)) {
        _rewardedInterstitial?.dispose();
        _rewardedInterstitial = null;
        preloadRewardedInterstitial();
      }
      if (AdsService._isStale(_appOpenLoadedAt)) {
        _appOpen?.dispose();
        _appOpen = null;
        preloadAppOpen();
      }
    });
  }

  void preloadRewardedInterstitial() {
    if (!_ads.rewardedInterstitialOn ||
        _rewardedInterstitial != null ||
        _loadingRI) {
      return;
    }
    _loadingRI = true;
    RewardedInterstitialAd.load(
      adUnitId: _ads.unitId(
          'rewardedInterstitial', AdsService.rewardedInterstitialUnitId),
      request: const AdRequest(),
      rewardedInterstitialAdLoadCallback:
          RewardedInterstitialAdLoadCallback(
        onAdLoaded: (ad) {
          _rewardedInterstitial = ad;
          _rewardedInterstitialLoadedAt = DateTime.now();
          _loadingRI = false;
        },
        onAdFailedToLoad: (error) {
          debugPrint('[Ads] Rewarded interstitial failed: $error');
          _loadingRI = false;
        },
      ),
    );
  }

  /// Full-screen rewarded interstitial, at most once per 10 minutes.
  /// Fire-and-forget: never blocks navigation.
  void maybeShowRewardedInterstitial({bool scheduled = false}) {
    if (!_ads.rewardedInterstitialOn) return;
    // Schedule on: automatic full-screen ads only at due times.
    if (_ads.scheduleEnabled && !_scheduleDue) return;
    if (AdsService.playerVisible) return;
    final now = DateTime.now();
    if (!scheduled &&
        _lastShownRI != null &&
        now.difference(_lastShownRI!) < const Duration(minutes: 10)) {
      return;
    }
    if (_fullScreenAdShowing) return;
    final ad = _rewardedInterstitial;
    if (ad == null || AdsService._isStale(_rewardedInterstitialLoadedAt)) {
      if (ad != null) {
        ad.dispose();
        _rewardedInterstitial = null;
        _rewardedInterstitialLoadedAt = null;
      }
      preloadRewardedInterstitial();
      return;
    }
    _rewardedInterstitial = null;
    _rewardedInterstitialLoadedAt = null;
    _fullScreenAdShowing = true;
    var done = false;
    var shown = false;
    Timer? safetyTimer;
    void finish() {
      if (done) return;
      done = true;
      safetyTimer?.cancel();
      _fullScreenAdShowing = false;
      ad.dispose();
      preloadRewardedInterstitial();
    }

    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdShowedFullScreenContent: (_) {
        shown = true;
        if (_ads.scheduleEnabled) _scheduledShown++;
        _lastShownRI = DateTime.now();
        _saveCap('ad_last_rewarded_interstitial', _lastShownRI!);
      },
      onAdDismissedFullScreenContent: (_) => finish(),
      onAdFailedToShowFullScreenContent: (_, __) => finish(),
    );
    // If show() throws/errors, or no callback ever arrives and the ad
    // never actually appeared, release the full-screen flag instead
    // of blocking every full-screen format for the whole session.
    safetyTimer = Timer(const Duration(seconds: 30), () {
      if (!shown) finish();
    });
    try {
      ad.show(onUserEarnedReward: (_, __) {
        // Reward complete: 2 second mein khud khatam (upar wali
        // wajah), close dabana lazmi nahi.
        Timer(const Duration(seconds: 2), finish);
      }).catchError((_) async {
        finish();
      });
    } catch (_) {
      finish();
    }
  }

  void preloadAppOpen() {
    if (!_ads.appOpenOn || _appOpen != null || _loadingAO) return;
    _loadingAO = true;
    AppOpenAd.load(
      adUnitId: _ads.unitId('appOpen', AdsService.appOpenUnitId),
      request: const AdRequest(),
      adLoadCallback: AppOpenAdLoadCallback(
        onAdLoaded: (ad) {
          _appOpen = ad;
          _appOpenLoadedAt = DateTime.now();
          _loadingAO = false;
          // Finding 199: slow load still shows in launch window.
          if (_appOpenRetries > 0 && _appOpenRetries < 5) {
            maybeShowAppOpen();
          }
        },
        onAdFailedToLoad: (error) {
          debugPrint('[Ads] App open failed: $error');
          _loadingAO = false;
        },
      ),
    );
  }

  /// App-open ad, at most once per 30 minutes.
  void maybeShowAppOpen() {
    if (!_ads.appOpenOn) return;
    // Schedule on: no launch ad before the first due time.
    if (_ads.scheduleEnabled && !_scheduleDue) return;
    if (AdsService.playerVisible) return;
    // Sweep1: app-open is a launch ad. Retries/load callbacks
    // landing minutes later must not pop it over the player
    // or a movie the user already opened.
    _appOpenWindowStart ??= DateTime.now();
    if (DateTime.now().difference(_appOpenWindowStart!) >
        const Duration(seconds: 90)) {
      return;
    }
    if (_fullScreenAdShowing) return;
    if (WidgetsBinding.instance.lifecycleState !=
        AppLifecycleState.resumed) {
      return;
    }
    final now = DateTime.now();
    if (_lastShownAO != null &&
        now.difference(_lastShownAO!) < const Duration(minutes: 30)) {
      return;
    }
    final ad = _appOpen;
    if (ad != null && AdsService._isStale(_appOpenLoadedAt)) {
      ad.dispose();
      _appOpen = null;
      _appOpenLoadedAt = null;
      preloadAppOpen();
      return;
    }
    if (ad == null) {
      preloadAppOpen();
      // Finding 199: backoff retries, not one-and-done.
      if (_appOpenRetries < 5) {
        _appOpenRetries++;
        Future.delayed(Duration(seconds: 6 * _appOpenRetries),
            () => maybeShowAppOpen());
      }
      return;
    }
    _appOpen = null;
    _appOpenLoadedAt = null;
    _fullScreenAdShowing = true;
    var done = false;
    var shown = false;
    Timer? safetyTimer;
    void finish() {
      if (done) return;
      done = true;
      safetyTimer?.cancel();
      _fullScreenAdShowing = false;
      ad.dispose();
      preloadAppOpen();
    }

    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdShowedFullScreenContent: (_) {
        shown = true;
        _lastShownAO = DateTime.now();
        _saveCap('ad_last_app_open', _lastShownAO!);
      },
      onAdDismissedFullScreenContent: (_) => finish(),
      onAdFailedToShowFullScreenContent: (_, __) => finish(),
    );
    // Same stuck-flag guard as rewarded interstitial above.
    safetyTimer = Timer(const Duration(seconds: 30), () {
      if (!shown) finish();
    });
    try {
      ad.show().catchError((_) async {
        finish();
      });
    } catch (_) {
      finish();
    }
  }
}
