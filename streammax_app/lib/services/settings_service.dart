import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'pin_lockout_logic.dart';
import 'profile_sync_service.dart';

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
  // Atomic PIN record (finding 58): salt + hash + enabled in ONE
  // JSON string, so a failed/partial write can never leave half a
  // PIN state behind. The three legacy keys above are read only for
  // migration and removed once the record exists.
  static const String _kPinRecordKey = 'sm_parental_pin_record_v2';
  // Finding 82: brute-force lockout state, persisted so closing
  // the dialog (or the app) never resets the guess budget.
  static const String _kPinFailedAttemptsKey =
      'sm_parental_pin_failed_attempts';
  static const String _kPinLockoutUntilKey =
      'sm_parental_pin_lockout_until_ms';
  // Finding 265: last failed attempt time, so old mistypes expire.
  static const String _kPinLastFailureKey =
      'sm_parental_pin_last_failure_ms';
  static const String _kProfileNameKey = 'sm_profile_name';
  static const String _kProfileColorKey = 'sm_profile_color';
  // Atomic profile record (finding 247): name + color in ONE
  // JSON string, like the PIN record. The two legacy keys above
  // are read only for migration; writing them separately could
  // persist half a profile (new name, old color) when the
  // second write failed.
  static const String _kProfileRecordKey = 'sm_profile_record_v2';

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
  Future<void>? _initFuture;

  // Finding 240: every PIN operation serializes through one
  // queue. Parallel verify calls used to race the failed-attempt
  // counter (lost increments = extra guesses), and set/reset
  // could interleave with verify.
  Future<void> _pinQueue = Future<void>.value();
  final Map<String, Future<bool>> _verifyInFlight = {};

  Future<T> _runPin<T>(Future<T> Function() op) {
    final result = _pinQueue.then((_) => op());
    _pinQueue = result.then((_) {}, onError: (_) {});
    return result;
  }

  // Finding 72: soft, type-checked reads. SharedPreferences typed
  // getters throw when a stored value has the wrong type (corrupt /
  // older-build data); one bad key must never abort the whole load
  // and silently turn the parental PIN off.
  static String? _softString(SharedPreferences prefs, String key) {
    try {
      final v = prefs.get(key);
      return v is String ? v : null;
    } catch (_) {
      return null;
    }
  }

  static bool? _softBool(SharedPreferences prefs, String key) {
    try {
      final v = prefs.get(key);
      return v is bool ? v : null;
    } catch (_) {
      return null;
    }
  }

  static int? _softInt(SharedPreferences prefs, String key) {
    try {
      final v = prefs.get(key);
      if (v is int) return v;
      if (v is num) return v.toInt();
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<void> init() {
    if (_initialized) return Future<void>.value();
    return _initFuture ??= _initInner().whenComplete(() {
      if (!_initialized) _initFuture = null;
    });
  }

  Future<void> _initInner() async {
    if (_initialized) return;
    SharedPreferences prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (e) {
      debugPrint('[SettingsService] Init error: $e');
      return; // not initialized: a later init() retries
    }
    // Parental PIN first and independently: no other setting, bad
    // or otherwise, may block or reset it.
    try {
      parentalEnabledNotifier.value = await _loadParentalEnabled(prefs);
    } catch (e) {
      debugPrint('[SettingsService] Parental load error, re-reading: $e');
      try {
        parentalEnabledNotifier.value = await _loadParentalEnabled(prefs);
      } catch (_) {
        // Keep the current notifier value; never silently OFF.
      }
    }
    try {
      final savedQuality = _softString(prefs, _kVideoQualityKey);
      if (savedQuality != null && qualityOptions.contains(savedQuality)) {
        defaultQualityNotifier.value = savedQuality;
      }
    } catch (_) {}
    try {
      wifiOnlyNotifier.value = _softBool(prefs, _kWifiOnlyKey) ?? false;
    } catch (_) {}
    try {
      // Finding 247: the atomic record wins when present; the
      // legacy two keys are only a pre-record migration source.
      final record = _readProfileRecord(prefs);
      if (record != null) {
        profileNameNotifier.value = record.$1;
        profileColorNotifier.value = record.$2;
      } else {
        profileNameNotifier.value =
            _softString(prefs, _kProfileNameKey) ?? '';
        profileColorNotifier.value =
            _softInt(prefs, _kProfileColorKey) ?? 0xFFE50914;
      }
    } catch (_) {}
    _initialized = true;
  }

  // Finding 173: write result checked; failure rolls the
  // notifier back and returns false so UI can say so.
  Future<bool> setDefaultQuality(String quality) async {
    if (!qualityOptions.contains(quality)) return false;
    final previous = defaultQualityNotifier.value;
    defaultQualityNotifier.value = quality;
    try {
      final prefs = await SharedPreferences.getInstance();
      final ok = await prefs.setString(_kVideoQualityKey, quality);
      // Finding 257: roll back only if no newer change landed.
      if (!ok && defaultQualityNotifier.value == quality) {
        defaultQualityNotifier.value = previous;
      }
      return ok;
    } catch (_) {
      if (defaultQualityNotifier.value == quality) {
        defaultQualityNotifier.value = previous;
      }
      return false;
    }
  }

  Future<bool> setWifiOnlyDownload(bool enabled) async {
    final previous = wifiOnlyNotifier.value;
    wifiOnlyNotifier.value = enabled;
    try {
      final prefs = await SharedPreferences.getInstance();
      final ok = await prefs.setBool(_kWifiOnlyKey, enabled);
      if (!ok && wifiOnlyNotifier.value == enabled) {
        wifiOnlyNotifier.value = previous;
      }
      return ok;
    } catch (_) {
      if (wifiOnlyNotifier.value == enabled) {
        wifiOnlyNotifier.value = previous;
      }
      return false;
    }
  }

  /// Reads the atomic PIN record, migrating the legacy three-key
  /// state into it on first read. Returns the enabled state only
  /// when a complete salt+hash record exists.
  Future<bool> _loadParentalEnabled(SharedPreferences prefs) async {
    final record = _readPinRecord(prefs);
    if (record != null) return record['enabled'] == true;
    // Finding 72: a PIN record key exists but does not parse (wrong
    // type / corrupt JSON). Fail closed: protection stays ON rather
    // than silently turning OFF.
    try {
      if (prefs.get(_kPinRecordKey) != null) return true;
    } catch (_) {
      return true;
    }
    // Legacy state (pre-finding-58 builds): three separate keys.
    final legacyHash = _softString(prefs, _kPinHashKey);
    final legacySalt = _softString(prefs, _kPinSaltKey);
    final legacyEnabled = _softBool(prefs, _kParentalEnabledKey) ?? false;
    if (legacyHash == null ||
        legacyHash.isEmpty ||
        legacySalt == null ||
        legacySalt.isEmpty) {
      // Enabled flag set but hash/salt missing/corrupt: fail closed.
      return legacyEnabled;
    }
    if (!legacyEnabled) return false;
    // Migrate to the atomic record; only drop the legacy keys once
    // the record write is confirmed, otherwise keep using legacy.
    final migrated = await _writePinRecord(prefs, legacySalt, legacyHash);
    if (migrated) {
      await prefs.remove(_kPinHashKey);
      await prefs.remove(_kPinSaltKey);
      await prefs.remove(_kParentalEnabledKey);
    }
    return true;
  }

  /// Reads the atomic profile record (finding 247). Returns
  /// null when absent/corrupt, so init falls back to the
  /// legacy name/color keys instead of half a profile.
  static (String, int)? _readProfileRecord(SharedPreferences prefs) {
    try {
      final raw = _softString(prefs, _kProfileRecordKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = json.decode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final name = decoded['name'];
      final color = decoded['color'];
      if (name is! String) return null;
      if (color is int) return (name, color);
      if (color is num) return (name, color.toInt());
      return null;
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic>? _readPinRecord(SharedPreferences prefs) {
    try {
      final raw = _softString(prefs, _kPinRecordKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = json.decode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final salt = decoded['salt'];
      final hash = decoded['hash'];
      if (salt is! String || salt.isEmpty) return null;
      if (hash is! String || hash.isEmpty) return null;
      return decoded;
    } catch (_) {
      return null;
    }
  }

  /// Single-key write with the result checked and read back
  /// (finding 58): success is reported only when the platform
  /// confirms the write and the stored value matches.
  Future<bool> _writePinRecord(
    SharedPreferences prefs,
    String salt,
    String hash,
  ) async {
    final encoded = json.encode({
      'salt': salt,
      'hash': hash,
      'enabled': true,
    });
    final ok = await prefs.setString(_kPinRecordKey, encoded);
    if (!ok) return false;
    return _softString(prefs, _kPinRecordKey) == encoded;
  }

  /// Sets a new salted SHA-256 hashed 4-6 digit parental PIN (never stored in plain text).
  /// Returns false when the save is not confirmed; the previous PIN
  /// state (if any) is left untouched in that case.
  /// Finding 109: a parental PIN is 4-6 DIGITS only. The old
  /// int.tryParse check accepted signed values ('+123', '-123'),
  /// i.e. a weaker 3-digit PIN that the numeric verify keyboard
  /// cannot even type back.
  static bool isValidParentalPin(String pin) =>
      RegExp(r'^\d{4,6}$').hasMatch(pin.trim());

  Future<bool> setParentalPin(String pin) =>
      _runPin(() => _setParentalPinInner(pin));

  Future<bool> _setParentalPinInner(String pin) async {
    final trimmed = pin.trim();
    if (!isValidParentalPin(trimmed)) {
      return false;
    }
    final salt = _generateSalt();
    final hash = _hashPin(trimmed, salt);
    try {
      final prefs = await SharedPreferences.getInstance();
      final ok = await _writePinRecord(prefs, salt, hash);
      if (!ok) return false;
      // Record is authoritative now; legacy keys must not resurrect
      // an old PIN if the record is later removed.
      await prefs.remove(_kPinHashKey);
      await prefs.remove(_kPinSaltKey);
      await prefs.remove(_kParentalEnabledKey);
      await _clearPinLockout(prefs);
      parentalEnabledNotifier.value = true;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// How long PIN entry is currently locked out for (finding 82).
  /// Zero when guesses are allowed. The dialog shows this so the
  /// owner knows to wait instead of guessing into the lockout.
  Future<Duration> pinLockoutRemaining() =>
      _runPin(_pinLockoutRemainingInner);

  // Finding 264: in-session monotonic anchor. Wall clock alone
  // lets a clock change clear (or stretch) the lockout; once a
  // remaining wait is observed, elapsed real time also counts
  // down from it and the smaller wait wins.
  static final Stopwatch _lockoutClock = Stopwatch()..start();
  int? _lockoutAnchorDeadlineMs;
  Duration? _lockoutAnchorRemaining;
  int _lockoutAnchorElapsedMs = 0;

  Duration _anchoredRemaining(int? deadlineMs, int nowMs) {
    final wall = pinLockoutRemainingMs(deadlineMs, nowMs);
    if (wall <= Duration.zero) {
      _lockoutAnchorDeadlineMs = null;
      _lockoutAnchorRemaining = null;
      return Duration.zero;
    }
    if (_lockoutAnchorDeadlineMs != deadlineMs ||
        _lockoutAnchorRemaining == null) {
      _lockoutAnchorDeadlineMs = deadlineMs;
      _lockoutAnchorRemaining = wall;
      _lockoutAnchorElapsedMs = _lockoutClock.elapsedMilliseconds;
      return wall;
    }
    final elapsed = _lockoutClock.elapsedMilliseconds -
        _lockoutAnchorElapsedMs;
    final mono = _lockoutAnchorRemaining! -
        Duration(milliseconds: elapsed < 0 ? 0 : elapsed);
    if (mono <= Duration.zero) return Duration.zero;
    return mono < wall ? mono : wall;
  }

  // Finding 280: in-memory lockout mirror. If a lockout write
  // fails (storage full etc.) the count/deadline still engage
  // for this session instead of every guess recounting from the
  // same stored value; if a clear fails, the cleared state
  // still wins in-session so the owner is not locked out by a
  // stale stored deadline after a correct PIN.
  int? _memFailedAttempts;
  int? _memLastFailureMs;
  int? _memLockoutUntilMs;
  bool _memLockoutCleared = false;

  int? _effectiveLockoutUntil(SharedPreferences prefs) {
    if (_memLockoutCleared) return _memLockoutUntilMs;
    final stored = _softInt(prefs, _kPinLockoutUntilKey);
    final mem = _memLockoutUntilMs;
    if (stored == null) return mem;
    if (mem == null) return stored;
    return mem > stored ? mem : stored;
  }

  Future<Duration> _pinLockoutRemainingInner() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return _anchoredRemaining(
        _effectiveLockoutUntil(prefs),
        DateTime.now().millisecondsSinceEpoch,
      );
    } catch (_) {
      // Even with prefs unreadable, an in-memory deadline from
      // a failed write must still hold for this session.
      return _anchoredRemaining(
        _memLockoutUntilMs,
        DateTime.now().millisecondsSinceEpoch,
      );
    }
  }

  Future<void> _clearPinLockout(SharedPreferences prefs) async {
    var ok = true;
    for (final key in [
      _kPinFailedAttemptsKey,
      _kPinLockoutUntilKey,
      _kPinLastFailureKey,
    ]) {
      try {
        if (!await prefs.remove(key)) ok = false;
      } catch (_) {
        ok = false;
      }
    }
    _lockoutAnchorDeadlineMs = null;
    _lockoutAnchorRemaining = null;
    _memFailedAttempts = null;
    _memLastFailureMs = null;
    _memLockoutUntilMs = null;
    // Finding 280: only a confirmed clear may trust storage
    // again; a failed clear keeps the cleared state in memory.
    _memLockoutCleared = !ok;
  }

  /// Verifies an entered PIN against the stored salted SHA-256 hash.
  /// Finding 82: consecutive failures are counted in prefs and earn
  /// an escalating lockout (see pin_lockout_logic.dart); while
  /// locked out even the correct PIN is refused, and a success
  /// clears the count. Without this a 4-digit PIN (10,000 combos)
  /// could simply be guessed through the open dialog.
  Future<bool> verifyParentalPin(String pin) {
    // Empty/short input is not a guess and must not count toward
    // the lockout. Legacy signed PINs are >= 4 chars incl. sign.
    if (pin.trim().length < 4) return Future<bool>.value(false);
    // 240 single-flight: concurrent verifies of the same PIN
    // share one attempt (one counter increment, one result);
    // different PINs serialize through the queue in order.
    final key = _hashPin(pin.trim(), 'inflight');
    final existing = _verifyInFlight[key];
    if (existing != null) return existing;
    final future = _runPin(() => _verifyParentalPinInner(pin));
    _verifyInFlight[key] = future;
    future.whenComplete(() {
      if (identical(_verifyInFlight[key], future)) {
        _verifyInFlight.remove(key);
      }
    }).ignore();
    return future;
  }

  Future<bool> _verifyParentalPinInner(String pin) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (_anchoredRemaining(_effectiveLockoutUntil(prefs), nowMs) >
          Duration.zero) {
        return false;
      }
      final record = _readPinRecord(prefs);
      final salt =
          record?['salt'] as String? ?? _softString(prefs, _kPinSaltKey);
      final storedHash =
          record?['hash'] as String? ?? _softString(prefs, _kPinHashKey);
      if (salt == null || storedHash == null || storedHash.isEmpty) {
        return false;
      }
      // Deliberately no format gate here (finding 109): a PIN
      // set by an older build in signed form must still verify
      // (e.g. pasted) so the owner can remove it instead of
      // being locked out until app data is cleared. New PINs
      // cannot be signed (setParentalPin + digits formatter).
      final candidateHash = _hashPin(pin.trim(), salt);
      if (_constantTimeEquals(candidateHash, storedHash)) {
        await _clearPinLockout(prefs);
        return true;
      }
      // Finding 265: failures older than 24h no longer count
      // as consecutive. Finding 280: read the effective
      // (stored + in-memory) state, and check every write.
      final storedLast = _softInt(prefs, _kPinLastFailureKey);
      final lastFailure = _memLockoutCleared
          ? _memLastFailureMs
          : (_memLastFailureMs != null &&
                  (storedLast == null ||
                      _memLastFailureMs! > storedLast)
              ? _memLastFailureMs
              : storedLast);
      final stale = lastFailure == null ||
          nowMs - lastFailure > const Duration(hours: 24).inMilliseconds;
      final storedAttempts =
          _softInt(prefs, _kPinFailedAttemptsKey) ?? 0;
      final baseAttempts = _memLockoutCleared
          ? (_memFailedAttempts ?? 0)
          : ((_memFailedAttempts ?? 0) > storedAttempts
              ? _memFailedAttempts!
              : storedAttempts);
      final attempts = (stale ? 0 : baseAttempts) + 1;
      final wait = pinLockoutForAttempts(attempts);
      final deadlineMs =
          wait > Duration.zero ? nowMs + wait.inMilliseconds : null;
      var writesOk = true;
      Future<void> writeInt(String key, int value) async {
        try {
          if (!await prefs.setInt(key, value)) writesOk = false;
        } catch (_) {
          writesOk = false;
        }
      }

      await writeInt(_kPinFailedAttemptsKey, attempts);
      await writeInt(_kPinLastFailureKey, nowMs);
      if (deadlineMs != null) {
        await writeInt(_kPinLockoutUntilKey, deadlineMs);
      }
      if (!writesOk) {
        // Finding 280: lockout must engage even when storage
        // refuses the writes; keep it in memory this session.
        _memFailedAttempts = attempts;
        _memLastFailureMs = nowMs;
        _memLockoutUntilMs = deadlineMs;
        _memLockoutCleared = false;
      } else {
        _memFailedAttempts = null;
        _memLastFailureMs = null;
        _memLockoutUntilMs = null;
        _memLockoutCleared = false;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Disables parental control after PIN verification (or forced reset).
  Future<bool> disableParentalControl(String currentPin) =>
      _runPin(() async {
        final ok = await _verifyParentalPinInner(currentPin);
        if (!ok) return false;
        return _resetParentalPinInner();
      });

  /// Clears stored parental PIN hash & salt safely. Returns true
  /// only when every removal is confirmed and read back empty
  /// (finding 58); on failure the notifier keeps its previous value
  /// so the UI never claims protection is off while the PIN is
  /// still stored (or vice versa after restart).
  Future<bool> resetParentalPin() => _runPin(_resetParentalPinInner);

  Future<bool> _resetParentalPinInner() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final results = <bool>[
        await prefs.remove(_kPinRecordKey),
        await prefs.remove(_kPinHashKey),
        await prefs.remove(_kPinSaltKey),
        await prefs.setBool(_kParentalEnabledKey, false),
      ];
      final cleared =
          results.every((r) => r) &&
          _softString(prefs, _kPinRecordKey) == null &&
          _softString(prefs, _kPinHashKey) == null &&
          _softString(prefs, _kPinSaltKey) == null &&
          (_softBool(prefs, _kParentalEnabledKey) ?? false) == false;
      if (!cleared) return false;
      await _clearPinLockout(prefs);
      parentalEnabledNotifier.value = false;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Queries native Android ConnectivityManager. Fail-closed: when the
  /// check itself fails we answer false, so a Wi-Fi-only download never
  /// silently starts/continues on mobile data.
  Future<bool> isWifiConnected() async {
    try {
      final res = await _networkChannel.invokeMethod<bool>('isWifiConnected');
      return res ?? false;
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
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

  Future<bool> setProfile(String name, int color) async {
    final trimmed = name.trim();
    try {
      final prefs = await SharedPreferences.getInstance();
      // Finding 247: ONE atomic write for name + color. The old
      // two-key write could persist the new name and then fail
      // on color (or vice versa), so after a restart half the
      // profile had changed even though the save reported
      // failure and the UI rolled back. Success is reported
      // only when the write is confirmed and read back equal;
      // notifiers move only then, so UI and disk never split.
      final encoded = json.encode({'name': trimmed, 'color': color});
      final ok = await prefs.setString(
          SettingsService._kProfileRecordKey, encoded);
      if (!ok ||
          SettingsService._softString(
                  prefs, SettingsService._kProfileRecordKey) !=
              encoded) {
        return false;
      }
      final previousName = profileNameNotifier.value;
      profileNameNotifier.value = trimmed;
      profileColorNotifier.value = color;
      // Abdul 2027-01-02: naam badle to Firebase mein mobile
      // model ke sath save ho, purana naam history mein rahe.
      // Sirf rang badle to history mein kuch nahi jayega.
      // Background mein hai, save kabhi is par nahi rukta.
      if (trimmed.isNotEmpty && trimmed != previousName) {
        ProfileSyncService.syncName(trimmed);
      }
      return true;
    } catch (e) {
      debugPrint('[SettingsService] Profile save error: $e');
      return false;
    }
  }
}
