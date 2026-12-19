import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persisted user settings for playback quality, Wi-Fi-only downloads,
/// and salted-SHA256 parental control PIN protection.
class SettingsService {
  static final SettingsService _instance = SettingsService._internal();
  factory SettingsService() => _instance;
  SettingsService._internal();

  static const String _kVideoQualityKey = 'sm_default_video_quality';
  static const String _kWifiOnlyKey = 'sm_wifi_only_download';
  static const String _kPinHashKey = 'sm_parental_pin_hash';
  static const String _kPinSaltKey = 'sm_parental_pin_salt';
  static const String _kParentalEnabledKey = 'sm_parental_enabled';
  static const String _kProfileNameKey = 'sm_profile_name';
  static const String _kProfileColorKey = 'sm_profile_color';

  static const MethodChannel _networkChannel =
      MethodChannel('com.waiz.streammax/network');
  static const MethodChannel _storageChannel =
      MethodChannel('com.waiz.streammax/storage');

  static const List<String> qualityOptions = ['Auto', '1080p', '720p', '480p'];

  final ValueNotifier<String> defaultQualityNotifier = ValueNotifier('1080p');
  final ValueNotifier<bool> wifiOnlyNotifier = ValueNotifier(false);
  final ValueNotifier<bool> parentalEnabledNotifier = ValueNotifier(false);
  final ValueNotifier<String> profileNameNotifier = ValueNotifier('');
  final ValueNotifier<int> profileColorNotifier =
      ValueNotifier(0xFFE50914);

  String get defaultQuality => defaultQualityNotifier.value;
  bool get wifiOnlyDownload => wifiOnlyNotifier.value;
  bool get isParentalEnabled => parentalEnabledNotifier.value;

  bool _initialized = false;

  Future<void> init() async {
    if (_initialized) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedQuality = prefs.getString(_kVideoQualityKey);
      if (savedQuality != null && qualityOptions.contains(savedQuality)) {
        defaultQualityNotifier.value = savedQuality;
      }
      wifiOnlyNotifier.value = prefs.getBool(_kWifiOnlyKey) ?? false;
      final pinHash = prefs.getString(_kPinHashKey);
      parentalEnabledNotifier.value =
          (prefs.getBool(_kParentalEnabledKey) ?? false) &&
              pinHash != null &&
              pinHash.isNotEmpty;
      profileNameNotifier.value = prefs.getString(_kProfileNameKey) ?? '';
      profileColorNotifier.value =
          prefs.getInt(_kProfileColorKey) ?? 0xFFE50914;
      _initialized = true;
    } catch (e) {
      debugPrint('[SettingsService] Init error: $e');
    }
  }

  Future<void> setDefaultQuality(String quality) async {
    if (!qualityOptions.contains(quality)) return;
    defaultQualityNotifier.value = quality;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kVideoQualityKey, quality);
    } catch (_) {}
  }

  Future<void> setWifiOnlyDownload(bool enabled) async {
    wifiOnlyNotifier.value = enabled;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kWifiOnlyKey, enabled);
    } catch (_) {}
  }

  /// Sets a new salted SHA-256 hashed 4-6 digit parental PIN (never stored in plain text).
  Future<bool> setParentalPin(String pin) async {
    final trimmed = pin.trim();
    if (trimmed.length < 4 || trimmed.length > 6 || int.tryParse(trimmed) == null) {
      return false;
    }
    final salt = _generateSalt();
    final hash = _hashPin(trimmed, salt);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kPinSaltKey, salt);
      await prefs.setString(_kPinHashKey, hash);
      await prefs.setBool(_kParentalEnabledKey, true);
      parentalEnabledNotifier.value = true;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Verifies an entered PIN against the stored salted SHA-256 hash.
  Future<bool> verifyParentalPin(String pin) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final salt = prefs.getString(_kPinSaltKey);
      final storedHash = prefs.getString(_kPinHashKey);
      if (salt == null || storedHash == null || storedHash.isEmpty) {
        return false;
      }
      final candidateHash = _hashPin(pin.trim(), salt);
      return _constantTimeEquals(candidateHash, storedHash);
    } catch (_) {
      return false;
    }
  }

  /// Disables parental control after PIN verification (or forced reset).
  Future<bool> disableParentalControl(String currentPin) async {
    final ok = await verifyParentalPin(currentPin);
    if (!ok) return false;
    await resetParentalPin();
    return true;
  }

  /// Clears stored parental PIN hash & salt safely.
  Future<void> resetParentalPin() async {
    parentalEnabledNotifier.value = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kPinHashKey);
      await prefs.remove(_kPinSaltKey);
      await prefs.setBool(_kParentalEnabledKey, false);
    } catch (_) {}
  }

  /// Queries native Android ConnectivityManager; returns true if on Wi-Fi/Ethernet
  /// or if platform channel is unavailable (e.g. desktop/unit test).
  Future<bool> isWifiConnected() async {
    try {
      final res = await _networkChannel.invokeMethod<bool>('isWifiConnected');
      return res ?? true;
    } on MissingPluginException {
      return true;
    } catch (_) {
      return true;
    }
  }

  /// Queries available internal storage bytes on Android via StatFs.
  Future<int?> getAvailableStorageBytes() async {
    try {
      return await _storageChannel.invokeMethod<int>('getAvailableBytes');
    } on MissingPluginException {
      return null;
    } catch (_) {
      return null;
    }
  }

  static String _generateSalt() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    return base64UrlEncode(bytes);
  }

  static String _hashPin(String pin, String salt) {
    // Stretched salted SHA-256 (1,000 rounds)
    List<int> data = utf8.encode('$salt:$pin:streammax_parental_v1');
    for (var i = 0; i < 1000; i++) {
      data = _sha256Bytes(data);
    }
    return data.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  /// Pure-Dart FIPS 180-4 SHA-256 implementation (avoids external package dependency).
  static List<int> _sha256Bytes(List<int> input) {
    const k = <int>[
      0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
      0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
      0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
      0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
      0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
      0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
      0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
      0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ];
    final h = <int>[
      0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
      0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ];

    final bitLen = input.length * 8;
    final padded = List<int>.from(input)..add(0x80);
    while ((padded.length % 64) != 56) {
      padded.add(0);
    }
    for (var shift = 56; shift >= 0; shift -= 8) {
      padded.add((bitLen >> shift) & 0xff);
    }

    int rotr(int x, int n) => ((x & 0xffffffff) >> n) | ((x << (32 - n)) & 0xffffffff);

    for (var offset = 0; offset < padded.length; offset += 64) {
      final w = List<int>.filled(64, 0);
      for (var i = 0; i < 16; i++) {
        final j = offset + i * 4;
        w[i] = ((padded[j] << 24) |
                (padded[j + 1] << 16) |
                (padded[j + 2] << 8) |
                padded[j + 3]) &
            0xffffffff;
      }
      for (var i = 16; i < 64; i++) {
        final s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ ((w[i - 15] & 0xffffffff) >> 3);
        final s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ ((w[i - 2] & 0xffffffff) >> 10);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
      }

      var a = h[0], b = h[1], c = h[2], d = h[3];
      var e = h[4], f = h[5], g = h[6], hh = h[7];

      for (var i = 0; i < 64; i++) {
        final s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
        final ch = (e & f) ^ ((~e) & g);
        final temp1 = (hh + s1 + ch + k[i] + w[i]) & 0xffffffff;
        final s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final temp2 = (s0 + maj) & 0xffffffff;

        hh = g;
        g = f;
        f = e;
        e = (d + temp1) & 0xffffffff;
        d = c;
        c = b;
        b = a;
        a = (temp1 + temp2) & 0xffffffff;
      }

      h[0] = (h[0] + a) & 0xffffffff;
      h[1] = (h[1] + b) & 0xffffffff;
      h[2] = (h[2] + c) & 0xffffffff;
      h[3] = (h[3] + d) & 0xffffffff;
      h[4] = (h[4] + e) & 0xffffffff;
      h[5] = (h[5] + f) & 0xffffffff;
      h[6] = (h[6] + g) & 0xffffffff;
      h[7] = (h[7] + hh) & 0xffffffff;
    }

    final out = <int>[];
    for (final word in h) {
      out.add((word >> 24) & 0xff);
      out.add((word >> 16) & 0xff);
      out.add((word >> 8) & 0xff);
      out.add(word & 0xff);
    }
    return out;
  }
}

extension SettingsServiceProfile on SettingsService {
  String get profileName => profileNameNotifier.value;
  int get profileColor => profileColorNotifier.value;

  Future<void> setProfile(String name, int color) async {
    profileNameNotifier.value = name.trim();
    profileColorNotifier.value = color;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          SettingsService._kProfileNameKey, name.trim());
      await prefs.setInt(SettingsService._kProfileColorKey, color);
    } catch (e) {
      debugPrint('[SettingsService] Profile save error: $e');
    }
  }
}
