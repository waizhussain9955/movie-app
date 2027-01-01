import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import '../../services/server_config_service.dart';

/// AdMob ad unit IDs (StreamMax Android app).
class AdIds {
  static const String nativeHome = 'ca-app-pub-9248835307778817/3914961054';
  static const String bannerHome = 'ca-app-pub-9248835307778817/8520741274';
}

/// Native advanced ad shown between home-screen movie rows.
/// Collapses to nothing until (and unless) an ad actually loads.
class NativeAdWidget extends StatefulWidget {
  const NativeAdWidget({super.key});

  @override
  State<NativeAdWidget> createState() => _NativeAdWidgetState();
}

class _NativeAdWidgetState extends State<NativeAdWidget> {
  NativeAd? _ad;
  bool _loaded = false;
  int _retries = 0;
  Timer? _retryTimer;
  // A3: reserve the slot while the first load is pending so the
  // rows below do not jump when the ad lands; collapse on fail.
  bool _slotReserved = true;

  @override
  void initState() {
    super.initState();
    // Finding 238: react to backend ads switch in-session.
    ServerConfigService.configRevision.addListener(_onConfigChanged);
    _loadWhenConfigSettled();
  }

  void _onConfigChanged() {
    if (!mounted) return;
    // Finding 238: cached-config bump is not a switch; the
    // settled wait in _loadWhenConfigSettled owns first load.
    if (!ServerConfigService.settled.value) return;
    if (!ServerConfigService.current.ads.nativeOn) {
      _retryTimer?.cancel();
      _ad?.dispose();
      _ad = null;
      _loaded = false;
      _slotReserved = false;
      setState(() {});
    } else if (_ad == null && !_loaded) {
      _retries = 0;
      _slotReserved = true;
      setState(() {});
      _load();
    } else {
      setState(() {});
    }
  }

  // Finding 226: defaults have ads ON; loading before the backend
  // config lands could show an ad after Abdul switched ads OFF.
  // Finding 238: wait for the whole config chain (up to 16s),
  // not a flat 10s that expired before the mirror answered.
  Future<void> _loadWhenConfigSettled() async {
    await ServerConfigService.waitForSettled();
    if (mounted) _load();
  }

  void _load() {
    final ads = ServerConfigService.current.ads;
    if (!ads.nativeOn) {
      if (mounted && _slotReserved) setState(() => _slotReserved = false);
      return;
    }
    if (_ad != null) return;
    _ad = NativeAd(
      adUnitId: ads.unitId('native', AdIds.nativeHome),
      request: const AdRequest(),
      nativeTemplateStyle: NativeTemplateStyle(
        templateType: TemplateType.medium,
        mainBackgroundColor: const Color(0xFF131720),
        cornerRadius: 14,
        callToActionTextStyle: NativeTemplateTextStyle(
          textColor: Colors.white,
          backgroundColor: const Color(0xFFE50914),
          style: NativeTemplateFontStyle.bold,
          size: 14,
        ),
        primaryTextStyle: NativeTemplateTextStyle(
          textColor: Colors.white,
          style: NativeTemplateFontStyle.bold,
          size: 15,
        ),
        secondaryTextStyle: NativeTemplateTextStyle(
          textColor: const Color(0xFF9EA3AE),
          size: 12,
        ),
        tertiaryTextStyle: NativeTemplateTextStyle(
          textColor: const Color(0xFF9EA3AE),
          size: 12,
        ),
      ),
      listener: NativeAdListener(
        onAdLoaded: (_) {
          if (mounted) setState(() => _loaded = true);
        },
        onAdFailedToLoad: (ad, error) {
          debugPrint('[Ads] Native failed: $error');
          ad.dispose();
          _ad = null;
          if (mounted) setState(() => _slotReserved = false);
          if (mounted && _retries < 3) {
            _retries++;
            _retryTimer =
                Timer(const Duration(seconds: 30), () {
              if (mounted) _load();
            });
          }
        },
      ),
    )..load();
  }

  @override
  void dispose() {
    ServerConfigService.configRevision.removeListener(_onConfigChanged);
    _retryTimer?.cancel();
    _ad?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!ServerConfigService.current.ads.nativeOn) {
      return const SizedBox.shrink();
    }
    if (!_loaded || _ad == null) {
      // A3 reserved slot (same box the loaded ad will occupy).
      return _slotReserved
          ? Container(
              margin: const EdgeInsets.fromLTRB(16, 4, 16, 14),
              height: 320,
              decoration: BoxDecoration(
                color: const Color(0xFF10141C),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFF202634)),
              ),
            )
          : const SizedBox.shrink();
    }
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 14),
      height: 320,
      decoration: BoxDecoration(
        color: const Color(0xFF131720),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF202634)),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: AdWidget(ad: _ad!),
      ),
    );
  }
}

/// Anchored banner ad. Collapses until an ad loads.
class BannerAdWidget extends StatefulWidget {
  const BannerAdWidget({super.key});

  @override
  State<BannerAdWidget> createState() => _BannerAdWidgetState();
}

class _BannerAdWidgetState extends State<BannerAdWidget> {
  BannerAd? _ad;
  bool _loaded = false;
  int _retries = 0;
  Timer? _retryTimer;
  bool _slotReserved = true; // A3

  @override
  void initState() {
    super.initState();
    ServerConfigService.configRevision.addListener(_onConfigChanged);
    _loadWhenConfigSettled();
  }

  void _onConfigChanged() {
    if (!mounted) return;
    if (!ServerConfigService.settled.value) return;
    if (!ServerConfigService.current.ads.bannerOn) {
      _retryTimer?.cancel();
      _ad?.dispose();
      _ad = null;
      _loaded = false;
      _slotReserved = false;
      setState(() {});
    } else if (_ad == null && !_loaded) {
      _retries = 0;
      _slotReserved = true;
      setState(() {});
      _load();
    } else {
      setState(() {});
    }
  }

  Future<void> _loadWhenConfigSettled() async {
    // Finding 238: whole config chain wait, same as native above.
    await ServerConfigService.waitForSettled();
    if (mounted) _load();
  }

  void _load() {
    final ads = ServerConfigService.current.ads;
    if (!ads.bannerOn) {
      if (mounted && _slotReserved) setState(() => _slotReserved = false);
      return;
    }
    if (_ad != null) return;
    _ad = BannerAd(
      adUnitId: ads.unitId('banner', AdIds.bannerHome),
      size: AdSize.banner,
      request: const AdRequest(),
      listener: BannerAdListener(
        onAdLoaded: (_) {
          if (mounted) setState(() => _loaded = true);
        },
        onAdFailedToLoad: (ad, error) {
          debugPrint('[Ads] Banner failed: $error');
          ad.dispose();
          _ad = null;
          if (mounted) setState(() => _slotReserved = false);
          if (mounted && _retries < 3) {
            _retries++;
            _retryTimer =
                Timer(const Duration(seconds: 30), () {
              if (mounted) _load();
            });
          }
        },
      ),
    )..load();
  }

  @override
  void dispose() {
    ServerConfigService.configRevision.removeListener(_onConfigChanged);
    _retryTimer?.cancel();
    _ad?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!ServerConfigService.current.ads.bannerOn) {
      return const SizedBox.shrink();
    }
    if (!_loaded || _ad == null) {
      return _slotReserved
          ? const SizedBox(height: 60) // 50 banner + 10 margin (A3)
          : const SizedBox.shrink();
    }
    return Container(
      alignment: Alignment.center,
      margin: const EdgeInsets.only(bottom: 10),
      width: _ad!.size.width.toDouble(),
      height: _ad!.size.height.toDouble(),
      child: AdWidget(ad: _ad!),
    );
  }
}
