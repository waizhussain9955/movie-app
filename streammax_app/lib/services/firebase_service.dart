import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'update_service.dart';

@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  try {
    await Firebase.initializeApp();
    debugPrint('[FCM] Background push notification received: ${message.messageId}');
  } catch (e) {
    debugPrint('[FCM] Background message error: $e');
  }
}

class FirebaseService {
  static final FirebaseService _instance = FirebaseService._internal();
  factory FirebaseService() => _instance;
  FirebaseService._internal();

  bool _isInitialized = false;
  bool get isInitialized => _isInitialized;
  bool _initStarted = false;
  bool _messagingSetupStarted = false;
  bool _initRetryScheduled = false;

  FirebaseMessaging? _messaging;
  String? _fcmToken;
  String? get fcmToken => _fcmToken;

  FirebaseAnalytics? _analytics;
  FirebaseAnalytics? get analytics => _analytics;

  /// Set by main(): receives notification data on tap so the app can
  /// open the title instead of always landing on Home.
  void Function(Map<String, dynamic> data)? onNotificationTap;

  /// Flips true when Analytics is ready, so the app can attach the
  /// observer even if Firebase init outlived the launch timeout.
  final ValueNotifier<bool> analyticsReady = ValueNotifier<bool>(false);

  /// Must be called before runApp so background messages are handled
  /// even when the app was killed.
  static void registerBackgroundHandler() {
    FirebaseMessaging.onBackgroundMessage(
        _firebaseMessagingBackgroundHandler);
  }

  Future<void> init() async {
    // Idempotent: a second call must not register duplicate FCM
    // listeners (double foreground notifications / double tap
    // navigation).
    if (_initStarted) return;
    _initStarted = true;
    try {
      // 1. Initialize Firebase Core
      await Firebase.initializeApp();
      _isInitialized = true;
      debugPrint('[FirebaseService] Firebase initialized successfully');

      // 2. Setup Firebase Analytics immediately (must complete before runApp attaches observer)
      await _setupAnalytics();

      // 3. Setup Cloud Messaging (FCM) in background so notification prompt / topic subscribe never stalls launch
      unawaited(_setupMessaging());
    } catch (e) {
      debugPrint('[FirebaseService] Initialization notice: $e');
      // Finding 255: a transient failure must not disable push/
      // analytics for the whole session. Allow the next init()
      // call (and one delayed retry) to try again.
      _initStarted = false;
      _isInitialized = false;
      if (!_initRetryScheduled) {
        _initRetryScheduled = true;
        Timer(const Duration(seconds: 30), () {
          _initRetryScheduled = false;
          init();
        });
      }
      // Non-blocking: App proceeds even if Firebase is unavailable offline
    }
  }

  Future<void> _setupAnalytics() async {
    try {
      _analytics = FirebaseAnalytics.instance;
      analyticsReady.value = true;
      await _analytics?.setAnalyticsCollectionEnabled(true);

      // Finding 120: NO persistent analytics user ID. The old
      // install-timestamp ID (no randomness, so it also leaked
      // install time and could collide) tied screen, title,
      // search and download events to one device forever, while
      // the in-app Privacy Policy said data stays on the phone.
      // Clear any ID an older build stored/bound.
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove('sm_analytics_user_id');
      } catch (_) {}
      await _analytics?.setUserId(id: null);

      // Set global User Properties
      await _analytics?.setUserProperty(
        name: 'app_version',
        value: UpdateService.currentVersion,
      );
      await _analytics?.setUserProperty(
        name: 'version_code',
        value: UpdateService.currentVersionCode.toString(),
      );
      await _analytics?.setUserProperty(name: 'install_source', value: 'website_apk');

      // Default event parameters: app version only, no user ID.
      await _analytics?.setDefaultEventParameters({
        'app_version': UpdateService.currentVersion,
        'version_code': UpdateService.currentVersionCode,
      });

      await _analytics?.logAppOpen();

      debugPrint('[Analytics] Firebase Analytics active (anonymous, no user ID)');
    } catch (e) {
      debugPrint('[Analytics] Setup notice: $e');
    }
  }

  Future<void> logScreenView(String screenName) async {
    try {
      await _analytics?.logScreenView(screenName: screenName);
    } catch (_) {}
  }

  // Finding 120: title-level and raw-search events are NOT
  // sent. Signatures keep title/id/term parameters so call
  // sites are unchanged, but only anonymous aggregate facts
  // (category, server label, query length) leave the phone.
  Future<void> logMovieView({required String title, required String id, String? category}) async {
    try {
      await _analytics?.logEvent(
        name: 'movie_view',
        parameters: {
          'category': category ?? 'general',
        },
      );
    } catch (_) {}
  }

  Future<void> logStreamStart({required String title, required String server}) async {
    try {
      await _analytics?.logEvent(
        name: 'stream_start',
        parameters: {
          'server_name': server,
        },
      );
    } catch (_) {}
  }

  Future<void> logSearch(String searchTerm) async {
    try {
      // Length only: debounced partial queries must never leave
      // the phone as raw search text.
      await _analytics?.logEvent(
        name: 'search',
        parameters: {
          'term_length': searchTerm.trim().length,
        },
      );
    } catch (_) {}
  }

  Future<void> logDownloadStart({required String title, required String id}) async {
    try {
      await _analytics?.logEvent(name: 'download_start');
    } catch (_) {}
  }

  Future<void> logEvent(String name, {Map<String, Object>? parameters}) async {
    try {
      await _analytics?.logEvent(name: name, parameters: parameters);
    } catch (_) {}
  }

  Future<void> _setupMessaging() async {
    if (_messagingSetupStarted) return;
    _messagingSetupStarted = true;
    // Finding 121: handlers first, every step isolated. One
    // permission/topic/token failure must never stop the rest.
    _messaging = FirebaseMessaging.instance;
    try {
      const MethodChannel('com.waiz.streammax/push')
          .setMethodCallHandler((call) async {
        if (call.method == 'notificationTap' && call.arguments is Map) {
          onNotificationTap?.call(
              Map<String, dynamic>.from(call.arguments as Map));
        }
        return null;
      });
    } catch (_) {}
    try {
      FirebaseMessaging.onMessage.listen((RemoteMessage message) {
        debugPrint('[FCM] Foreground notification received: ${message.notification?.title}');
        final title = message.notification?.title ??
            message.data['title'] as String? ??
            'StreamMax';
        final body = message.notification?.body ??
            message.data['body'] as String? ??
            '';
        // Finding 201: data-only/silent push shows nothing.
        final hasContent = message.notification != null ||
            (message.data['title'] as String?)?.trim().isNotEmpty ==
                true ||
            body.trim().isNotEmpty;
        if (!hasContent) return;
        // Finding 127: routing data rides along so a foreground
        // notification tap opens the title like background taps.
        const MethodChannel('com.waiz.streammax/push').invokeMethod('show', {
          'title': title,
          'body': body,
          'data': message.data.map(
              (k, v) => MapEntry(k, v?.toString() ?? '')),
        }).catchError((_) => null);
      });
    } catch (e) { debugPrint('[FCM] onMessage setup: $e'); }
    try {
      FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
        debugPrint('[FCM] Notification opened: ${message.data}');
        onNotificationTap?.call(message.data);
      });
    } catch (e) { debugPrint('[FCM] onMessageOpenedApp setup: $e'); }
    try {
      _messaging?.onTokenRefresh.listen((token) {
        _fcmToken = token;
        debugPrint('[FCM] Token refreshed');
      });
    } catch (e) { debugPrint('[FCM] token listener setup: $e'); }
    // Finding 243: the tap that cold-started the app is handled
    // BEFORE the permission prompt and topic subscriptions. Those
    // can sit unanswered / slow on the network for a long time,
    // and the user's tap must never wait behind them.
    try {
      final initial = await FirebaseMessaging.instance.getInitialMessage();
      if (initial != null) onNotificationTap?.call(initial.data);
    } catch (e) { debugPrint('[FCM] Initial message: $e'); }
    try {
      final settings = await _messaging?.requestPermission(
        alert: true, badge: true, sound: true, provisional: false,
      );
      debugPrint('[FCM] Permission granted: ${settings?.authorizationStatus}');
    } catch (e) { debugPrint('[FCM] Permission: $e'); }
    for (final topic in const ['all_users', 'updates', 'new_movies']) {
      try {
        await _messaging?.subscribeToTopic(topic);
      } catch (e) { debugPrint('[FCM] Topic $topic: $e'); }
    }
    try {
      // ignore: deprecated_member_use
      _fcmToken = await _messaging?.getToken();
      // Finding 256: never log the token itself.
      debugPrint('[FCM] Registered device token: '
          '${_fcmToken == null ? 'none' : 'received'}');
    } catch (e) { debugPrint('[FCM] Token: $e'); }
  }
}
