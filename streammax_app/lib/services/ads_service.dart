import 'package:flutter/foundation.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:shared_preferences/shared_preferences.dart';

bool _appOpenRetried = false;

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
  bool _loading = false;
  DateTime? _lastShown;
  RewardedInterstitialAd? _rewardedInterstitial;
  bool _loadingRI = false;
  DateTime? _lastShownRI;
  AppOpenAd? _appOpen;
  bool _loadingAO = false;
  DateTime? _lastShownAO;

  // Caps survive app restarts: last-shown times are persisted, so the
  // app-open ad does not fire on every cold start.
  Future<void> loadCapState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      DateTime? read(String k) {
        final v = prefs.getInt(k);
        return v == null ? null : DateTime.fromMillisecondsSinceEpoch(v);
      }
      _lastShown = read('ad_last_rewarded');
      _lastShownRI = read('ad_last_rewarded_interstitial');
      _lastShownAO = read('ad_last_app_open');
    } catch (_) {}
  }

  void _saveCap(String key, DateTime when) {
    SharedPreferences.getInstance()
        .then((prefs) => prefs.setInt(key, when.millisecondsSinceEpoch))
        .catchError((_) => false);
  }

  void preloadRewarded() {
    if (_rewarded != null || _loading) return;
    _loading = true;
    RewardedAd.load(
      adUnitId: rewardedUnitId,
      request: const AdRequest(),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (ad) {
          _rewarded = ad;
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
    final now = DateTime.now();
    final capped = _lastShown != null &&
        now.difference(_lastShown!) < const Duration(minutes: 5);
    final ad = _rewarded;
    if (ad == null || capped) {
      preloadRewarded();
      then();
      return;
    }
    _rewarded = null;
    _lastShown = now;
    _saveCap('ad_last_rewarded', now);
    var done = false;
    void finish() {
      if (done) return;
      done = true;
      ad.dispose();
      preloadRewarded();
      then();
    }

    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (_) => finish(),
      onAdFailedToShowFullScreenContent: (_, __) => finish(),
    );
    try {
      await ad.show(onUserEarnedReward: (_, __) {});
    } catch (_) {
      finish();
    }
  }
}


extension AdsServiceFormats on AdsService {
  void preloadAll() {
    preloadRewarded();
    preloadRewardedInterstitial();
    preloadAppOpen();
  }

  void preloadRewardedInterstitial() {
    if (_rewardedInterstitial != null || _loadingRI) return;
    _loadingRI = true;
    RewardedInterstitialAd.load(
      adUnitId: AdsService.rewardedInterstitialUnitId,
      request: const AdRequest(),
      rewardedInterstitialAdLoadCallback:
          RewardedInterstitialAdLoadCallback(
        onAdLoaded: (ad) {
          _rewardedInterstitial = ad;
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
  void maybeShowRewardedInterstitial() {
    final now = DateTime.now();
    if (_lastShownRI != null &&
        now.difference(_lastShownRI!) < const Duration(minutes: 10)) {
      return;
    }
    final ad = _rewardedInterstitial;
    if (ad == null) {
      preloadRewardedInterstitial();
      return;
    }
    _rewardedInterstitial = null;
    _lastShownRI = now;
    _saveCap('ad_last_rewarded_interstitial', now);
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (ad) {
        ad.dispose();
        preloadRewardedInterstitial();
      },
      onAdFailedToShowFullScreenContent: (ad, _) {
        ad.dispose();
        preloadRewardedInterstitial();
      },
    );
    ad.show(onUserEarnedReward: (_, __) {});
  }

  void preloadAppOpen() {
    if (_appOpen != null || _loadingAO) return;
    _loadingAO = true;
    AppOpenAd.load(
      adUnitId: AdsService.appOpenUnitId,
      request: const AdRequest(),
      adLoadCallback: AppOpenAdLoadCallback(
        onAdLoaded: (ad) {
          _appOpen = ad;
          _loadingAO = false;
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
    final now = DateTime.now();
    if (_lastShownAO != null &&
        now.difference(_lastShownAO!) < const Duration(minutes: 30)) {
      return;
    }
    final ad = _appOpen;
    if (ad == null) {
      preloadAppOpen();
      // First load can take longer than the launch delay; retry once.
      if (!_appOpenRetried) {
        _appOpenRetried = true;
        Future.delayed(
            const Duration(seconds: 6), () => maybeShowAppOpen());
      }
      return;
    }
    _appOpen = null;
    _lastShownAO = now;
    _saveCap('ad_last_app_open', now);
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (ad) {
        ad.dispose();
        preloadAppOpen();
      },
      onAdFailedToShowFullScreenContent: (ad, _) {
        ad.dispose();
        preloadAppOpen();
      },
    );
    ad.show();
  }
}
