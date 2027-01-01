import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:firebase_analytics/firebase_analytics.dart';
import 'screens/home_screen.dart';
import 'screens/search_screen.dart';
import 'screens/player_screen.dart';
import 'screens/profile_screen.dart';
import 'screens/movie_detail_screen.dart';
import 'models/movie.dart';
import 'services/download_service.dart';
import 'services/update_service.dart';
import 'services/firebase_service.dart';
import 'services/settings_service.dart';
import 'services/server_config_service.dart';
import 'services/server_failure_memory.dart';
import 'services/server_score_service.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'services/ads_service.dart';
import 'services/crash_log_service.dart';

final GlobalKey<NavigatorState> rootNavigatorKey =
    GlobalKey<NavigatorState>();

int? _lastNotificationId;
String? _lastNotificationType;
DateTime? _lastNotificationAt;

void _openNotificationTitle(Map<String, dynamic> data) {
  final id = int.tryParse(
      (data['movie_id'] ?? data['tmdb_id'] ?? data['id'] ?? '').toString());
  if (id == null || id <= 0) return;
  // The same tap can arrive via both the native push channel and
  // FCM opened-app/initial-message: open the title once.
  final typeKey =
      (data['media_type'] ?? data['mediaType'] ?? 'movie').toString();
  final now = DateTime.now();
  if (_lastNotificationId == id &&
      _lastNotificationType == typeKey &&
      _lastNotificationAt != null &&
      now.difference(_lastNotificationAt!) <
          const Duration(seconds: 3)) {
    return;
  }
  _lastNotificationId = id;
  _lastNotificationType = typeKey;
  _lastNotificationAt = now;
  final mediaType =
      (data['media_type'] ?? data['mediaType'] ?? 'movie').toString();
  final title = (data['movie_title'] ?? data['title'] ?? 'StreamMax')
      .toString();
  final movie = Movie(
    id: id,
    title: title,
    rating: 0,
    year: (data['year'] ?? '').toString(),
    mediaType: mediaType == 'tv' ? 'tv' : 'movie',
    posterUrl: data['poster']?.toString(),
    isHindiDubbed: data['hindi']?.toString() == 'true',
  );
  // Navigator may not be mounted yet on cold start: retry briefly.
  void tryPush(int attempt) {
    final nav = rootNavigatorKey.currentState;
    if (nav != null) {
      nav.push(MaterialPageRoute(
          builder: (_) => MovieDetailScreen(movie: movie)));
    } else if (attempt < 20) {
      Future.delayed(const Duration(milliseconds: 500),
          () => tryPush(attempt + 1));
    }
  }

  tryPush(0);
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // A6: a build error shows a quiet branded fallback, never the
  // red/grey framework error screen in front of the user.
  ErrorWidget.builder = (details) => const Material(
        color: Color(0xFF0A0C10),
        child: Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.movie_outlined,
                    color: Color(0xFFE50914), size: 36),
                SizedBox(height: 12),
                Text('Something went wrong',
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w700)),
                SizedBox(height: 6),
                Text('Go back and try again.',
                    style:
                        TextStyle(color: Color(0xFF9EA3AE), fontSize: 13)),
              ],
            ),
          ),
        ),
      );
  FirebaseService.registerBackgroundHandler();
  FirebaseService().onNotificationTap = _openNotificationTitle;
  CrashLogService.install();
  await SettingsService().init();
  // Server list config from GitHub (servers.json). Fire-and-forget:
  // built-in defaults apply until it lands, launch never waits on it.
  ServerConfigService.ensureLoaded();
  // Phone-local server score (Phase 4). Fire-and-forget; ranking
  // uses it once loaded, defaults apply until then.
  ServerScoreService.ensureLoaded();
  ServerFailureMemory.ensureLoaded();
  // AdMob (native + banner on home). Never blocks launch.
  // Finding 135: init/cap failure retries once; app-open only
  // after a successful init.
  Future<void> initAds(int attempt) async {
    try {
      // Finding 195: UMP consent before MobileAds init. Form
      // shows only where required (EEA/UK/CH); elsewhere this
      // resolves immediately. Failure never blocks ads init.
      try {
        final consentDone = Completer<void>();
        ConsentInformation.instance.requestConsentInfoUpdate(
          ConsentRequestParameters(),
          () async {
            try {
              ConsentForm.loadAndShowConsentFormIfRequired((_) {
                if (!consentDone.isCompleted) consentDone.complete();
              });
            } catch (_) {
              if (!consentDone.isCompleted) consentDone.complete();
            }
          },
          (_) {
            if (!consentDone.isCompleted) consentDone.complete();
          },
        );
        await consentDone.future
            .timeout(const Duration(seconds: 10));
      } catch (_) {}
      await MobileAds.instance.initialize();
      // Finding 226: backend ads switch must land before preload.
      // Finding 238: wait for the whole config chain (2 sources
      // x 8s = 16s), not a flat 10s that expired mid-chain.
      await ServerConfigService.waitForSettled();
      await AdsService.instance.loadCapState();
      AdsService.instance.preloadAll();
      Future.delayed(const Duration(seconds: 4),
          () => AdsService.instance.maybeShowAppOpen());
    } catch (e) {
      debugPrint('[Ads] init failed (attempt $attempt): $e');
      if (attempt < 2) {
        Future.delayed(const Duration(seconds: 20),
            () => initAds(attempt + 1));
      }
    }
  }
  initAds(1);
  // A1: download restore/verify runs in the background with a
  // timeout log; launch never waits on disk verification. The
  // downloads notifier updates when it lands, and startDownload
  // awaits the same single-flight init before touching the list.
  unawaited(DownloadService()
      .init()
      .timeout(const Duration(seconds: 10), onTimeout: () {
        debugPrint('[DownloadService] init still running in background');
      })
      .catchError((Object e) {
        debugPrint('[DownloadService] init error: $e');
      }));
  
  // Await Firebase init with a safe 3-second timeout so it never blocks offline launch
  try {
    await FirebaseService().init().timeout(const Duration(seconds: 3));
  } catch (e) {
    debugPrint('[Firebase] offline launch notice: $e');
  }

  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Color(0xFF0F0F0F),
      systemNavigationBarIconBrightness: Brightness.light,
      systemNavigationBarDividerColor: Colors.transparent,
    ),
  );
  // Finding 68: explained in-app prompt before the system battery
  // dialog (asked after a download finishes, never stacked on the
  // notification-permission dialog). Null = could not show.
  DownloadService.batteryPromptHandler = () async {
    final ctx = rootNavigatorKey.currentContext;
    if (ctx == null || !ctx.mounted) return null;
    return showDialog<bool>(
      context: ctx,
      builder: (dCtx) => AlertDialog(
        backgroundColor: const Color(0xFF131720),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Background downloads',
            style: TextStyle(color: Colors.white, fontSize: 17)),
        content: const Text(
          'Some phones stop downloads when the screen is off to save '
          'battery. Allow StreamMax to run in the background so your '
          'downloads finish without stopping?',
          style: TextStyle(color: Color(0xFF9EA3AE), fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dCtx, false),
            child: const Text('Not now',
                style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFE50914)),
            onPressed: () => Navigator.pop(dCtx, true),
            child:
                const Text('Allow', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  };
  runApp(const StreamMaxApp());
}

class StreamMaxApp extends StatelessWidget {
  const StreamMaxApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: FirebaseService().analyticsReady,
      builder: (context, ready, _) {
        final analytics = FirebaseService().analytics;
        return MaterialApp(
          navigatorKey: rootNavigatorKey,
          title: 'StreamMax',
          debugShowCheckedModeBanner: false,
          // A13: clamp system text scaling so huge accessibility
          // fonts cannot break fixed-height rows/cards, while
          // still honouring moderate scaling.
          builder: (context, child) {
            final media = MediaQuery.of(context);
            return MediaQuery(
              data: media.copyWith(
                textScaler: media.textScaler
                    .clamp(minScaleFactor: 0.85, maxScaleFactor: 1.3),
              ),
              child: child ?? const SizedBox.shrink(),
            );
          },
          navigatorObservers: [
            // Finding 66: player pauses when covered by a push.
            playerRouteObserver,
            if (ready && analytics != null)
              FirebaseAnalyticsObserver(analytics: analytics),
          ],
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF0A0C10),
        primaryColor: const Color(0xFFE50914),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFE50914),
          secondary: Color(0xFFE50914),
          surface: Color(0xFF131720),
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF0A0C10),
          elevation: 0,
          scrolledUnderElevation: 0,
        ),
        cardTheme: CardThemeData(
          color: const Color(0xFF131720),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Color(0xFF202634)),
          ),
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFFE50914),
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
        ),
        progressIndicatorTheme: const ProgressIndicatorThemeData(
          color: Color(0xFFE50914),
          linearTrackColor: Color(0xFF202634),
        ),
        dividerTheme: const DividerThemeData(color: Color(0xFF202634)),
        // Professional polish: quieter surfaces, consistent type
        // scale and touch feedback across dialogs/sheets/inputs.
        splashColor: const Color(0x14E50914),
        highlightColor: Colors.transparent,
        textTheme: const TextTheme(
          headlineSmall: TextStyle(
              fontSize: 22, fontWeight: FontWeight.w700, height: 1.2),
          titleLarge: TextStyle(
              fontSize: 19, fontWeight: FontWeight.w700, height: 1.25),
          titleMedium: TextStyle(
              fontSize: 16, fontWeight: FontWeight.w600, height: 1.3),
          bodyMedium: TextStyle(fontSize: 14, height: 1.45),
          bodySmall: TextStyle(
              fontSize: 12.5, height: 1.4, color: Color(0xFF9EA3AE)),
          labelLarge:
              TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        dialogTheme: DialogThemeData(
          backgroundColor: const Color(0xFF131720),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: Color(0xFF202634)),
          ),
        ),
        bottomSheetTheme: const BottomSheetThemeData(
          backgroundColor: Color(0xFF10141C),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: const Color(0xFF131720),
          hintStyle: const TextStyle(color: Color(0xFF7E8695)),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xFF202634)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xFF202634)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xFFE50914)),
          ),
        ),
        chipTheme: ChipThemeData(
          backgroundColor: const Color(0xFF131720),
          side: const BorderSide(color: Color(0xFF202634)),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10)),
        ),
        snackBarTheme: SnackBarThemeData(
          backgroundColor: const Color(0xFF161B26),
          contentTextStyle:
              const TextStyle(color: Colors.white, fontSize: 13.5),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10)),
        ),
        useMaterial3: true,
      ),
          home: const MainNavigationShell(),
        );
      },
    );
  }
}

class MainNavigationShell extends StatefulWidget {
  const MainNavigationShell({super.key});

  static void switchTab(BuildContext context, int index) {
    final state = context.findAncestorStateOfType<_MainNavigationShellState>();
    state?.setIndex(index);
  }

  @override
  State<MainNavigationShell> createState() => _MainNavigationShellState();
}

class _MainNavigationShellState extends State<MainNavigationShell> {
  int _currentIndex = 0;
  DateTime? _lastBackPressTime;

  static const List<String> _tabNames = [
    'HomeScreen',
    'SearchScreen',
    'DownloadsScreen',
    'ProfileScreen',
  ];

  void _onTabChanged(int index) {
    if (_currentIndex == index) return;
    _lastBackPressTime = null; // Finding 134
    setState(() => _currentIndex = index);
    if (index >= 0 && index < _tabNames.length) {
      FirebaseService().logScreenView(_tabNames[index]);
    }
  }

  void setIndex(int index) {
    _onTabChanged(index);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      UpdateService().checkUpdate(context, silent: true);
    });
  }

  final List<Widget> _tabs = [
    const HomeScreen(),
    const SearchScreen(),
    const RealDownloadsTab(),
    const ProfileTab(),
  ];

  @override
  Widget build(BuildContext context) {
    // Prevent accidental app close on back button
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;

        // If not on Home tab, go to Home tab first
        if (_currentIndex != 0) {
          _lastBackPressTime = null; // Finding 134
          setState(() => _currentIndex = 0);
          return;
        }

        // Double tap back to exit
        final now = DateTime.now();
        if (_lastBackPressTime == null || now.difference(_lastBackPressTime!) > const Duration(seconds: 2)) {
          _lastBackPressTime = now;
          ScaffoldMessenger.of(context).removeCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.arrow_back_rounded, size: 16, color: Colors.white),
                  SizedBox(width: 8),
                  Text(
                    'Press back again to exit',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              behavior: SnackBarBehavior.floating,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
                side: BorderSide(color: const Color(0xFFE50914).withValues(alpha: 0.5), width: 1.0),
              ),
              backgroundColor: const Color(0xF0161B26),
              duration: const Duration(seconds: 2),
              margin: const EdgeInsets.only(bottom: 24, left: 56, right: 56),
              elevation: 8,
            ),
          );
          return;
        }

        SystemNavigator.pop();
      },
      child: Scaffold(
        body: IndexedStack(
          index: _currentIndex,
          // Finding 65: hidden tabs keep state but their tickers
          // (animations) stop instead of running off-screen.
          children: [
            for (var i = 0; i < _tabs.length; i++)
              TickerMode(enabled: i == _currentIndex, child: _tabs[i]),
          ],
        ),
        bottomNavigationBar: Container(
          color: const Color(0xFF0A0C10),
          child: SafeArea(
            top: false,
            bottom: true,
            maintainBottomViewPadding: true,
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0xFF0F1218),
                border: Border(top: BorderSide(color: Colors.white.withValues(alpha: 0.06), width: 1)),
              ),
              child: Theme(
                data: Theme.of(context).copyWith(
                  splashColor: Colors.transparent,
                  highlightColor: Colors.transparent,
                ),
                child: BottomNavigationBar(
                  currentIndex: _currentIndex,
                  backgroundColor: const Color(0xFF0F1218),
                  selectedItemColor: const Color(0xFFE50914),
                  unselectedItemColor: const Color(0xFF7E8695),
                  type: BottomNavigationBarType.fixed,
                  elevation: 0,
                  selectedFontSize: 11,
                  unselectedFontSize: 11,
                  selectedLabelStyle: const TextStyle(fontWeight: FontWeight.bold, height: 1.4),
                  unselectedLabelStyle: const TextStyle(height: 1.4),
                  onTap: _onTabChanged,
                  items: const [
                    BottomNavigationBarItem(
                      icon: Padding(
                        padding: EdgeInsets.only(bottom: 2),
                        child: Icon(Icons.home_outlined),
                      ),
                      activeIcon: Padding(
                        padding: EdgeInsets.only(bottom: 2),
                        child: Icon(Icons.home_filled),
                      ),
                      label: 'Home',
                    ),
                    BottomNavigationBarItem(
                      icon: Padding(
                        padding: EdgeInsets.only(bottom: 2),
                        child: Icon(Icons.search_outlined),
                      ),
                      activeIcon: Padding(
                        padding: EdgeInsets.only(bottom: 2),
                        child: Icon(Icons.search),
                      ),
                      label: 'Search',
                    ),
                    BottomNavigationBarItem(
                      icon: Padding(
                        padding: EdgeInsets.only(bottom: 2),
                        child: Icon(Icons.file_download_outlined),
                      ),
                      activeIcon: Padding(
                        padding: EdgeInsets.only(bottom: 2),
                        child: Icon(Icons.file_download),
                      ),
                      label: 'Downloads',
                    ),
                    BottomNavigationBarItem(
                      icon: Padding(
                        padding: EdgeInsets.only(bottom: 2),
                        child: Icon(Icons.person_outline),
                      ),
                      activeIcon: Padding(
                        padding: EdgeInsets.only(bottom: 2),
                        child: Icon(Icons.person),
                      ),
                      label: 'Me',
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Fully Functional Real Persistent Downloads Tab
class RealDownloadsTab extends StatelessWidget {
  /// Finding 292: display order only — active downloads first so
  /// progress/pause is visible without scrolling past old completed
  /// items. Storage order is untouched (queue order stays intact):
  /// downloading/resolving, then queued (original order), then
  /// paused/failed/cancelled newest first, completed last newest
  /// first. Dart's sort is not stable, so the original index is the
  /// tie-breaker.
  static int _downloadRank(DownloadItem item) {
    if (item.isCompleted ||
        item.status == DownloadStatus.completed) {
      return 4;
    }
    if (item.status == DownloadStatus.downloading ||
        item.status == DownloadStatus.resolving) {
      return 0;
    }
    if (item.status == DownloadStatus.queued) return 1;
    // Paused / failed / cancelled.
    return 2;
  }

  static List<DownloadItem> _sortedDownloads(
      List<DownloadItem> downloads) {
    final indexed = <(int, DownloadItem)>[
      for (var i = 0; i < downloads.length; i++) (i, downloads[i]),
    ];
    indexed.sort((a, b) {
      final rankA = _downloadRank(a.$2);
      final rankB = _downloadRank(b.$2);
      if (rankA != rankB) return rankA.compareTo(rankB);
      // Active/queued keep their original (queue) order; the rest
      // show newest first.
      return rankA <= 1
          ? a.$1.compareTo(b.$1)
          : b.$1.compareTo(a.$1);
    });
    return [for (final entry in indexed) entry.$2];
  }

  /// Finding 103: Retry/Resume results were ignored, so a
  /// Wi-Fi-only block (or any failure) happened silently.
  Future<void> _retryOrResume(
      BuildContext context, Future<DownloadResult> Function() action) async {
    final messenger = ScaffoldMessenger.of(context);
    final result = await action();
    messenger.showSnackBar(
      SnackBar(
        content: Text(result.message),
        backgroundColor:
            result.isOk ? const Color(0xFF131720) : const Color(0xFFE50914),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  /// Finding 110: deleting a download removes the file from
  /// disk, so confirm first — the delete icon sits right next
  /// to Play and one wrong tap cost a whole re-download.
  Future<void> _confirmDeleteDownload(
      BuildContext context, DownloadItem item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF131720),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Delete download?',
            style: TextStyle(color: Colors.white, fontSize: 17)),
        content: Text(
          '"${item.displayTitle}" will be removed from this phone. '
          'You can download it again later.',
          style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFE50914)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await DownloadService().removeDownload(item.movie.id,
        season: item.seasonNumber, episode: item.episodeNumber, isHindiAudio: item.isHindiAudio, mediaType: item.movie.mediaType);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Download removed.'),
        backgroundColor: Color(0xFF131720),
        duration: Duration(seconds: 2),
      ),
    );
  }

  /// Finding 288: cancelling deletes the partial file (.part /
  /// .meta / HLS segments), so confirm first like delete does.
  /// The X sits right next to Resume/Pause.
  Future<void> _confirmCancelDownload(
      BuildContext context, DownloadItem item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF131720),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Cancel download?',
            style: TextStyle(color: Colors.white, fontSize: 17)),
        content: Text(
          '"${item.displayTitle}" will stop and its downloaded '
          'progress (${(item.progress * 100).toInt()}%) will be '
          'deleted. Downloading again will start from zero.',
          style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep downloading',
                style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFE50914)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Cancel download',
                style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await DownloadService().cancelDownload(item.movie.id,
        season: item.seasonNumber,
        episode: item.episodeNumber,
        isHindiAudio: item.isHindiAudio,
        mediaType: item.movie.mediaType);
  }

  /// Finding 288: Cancel all deletes every active partial file,
  /// so it needs the same confirmation.
  Future<void> _confirmCancelAll(
      BuildContext context, List<DownloadItem> downloads) async {
    final activeCount = downloads.where((d) => d.isActive).length;
    if (activeCount == 0) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF131720),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Cancel all downloads?',
            style: TextStyle(color: Colors.white, fontSize: 17)),
        content: Text(
          '$activeCount active download${activeCount == 1 ? '' : 's'} '
          'will stop and all downloaded progress will be deleted. '
          'Completed and paused downloads stay.',
          style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep downloading',
                style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFE50914)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Cancel all',
                style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await DownloadService().cancelAllDownloads();
  }

  /// Finding 290: only queued episodes are cancelled; the episode
  /// already downloading keeps going. Say so after the tap.
  Future<void> _cancelQueuedEpisodes(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    await DownloadService().cancelSeasonQueue();
    messenger.showSnackBar(
      const SnackBar(
        content: Text(
            'Queued episodes cancelled. The episode already '
            'downloading will keep going.'),
        backgroundColor: Color(0xFF131720),
        duration: Duration(seconds: 4),
      ),
    );
  }

  const RealDownloadsTab({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F0F0F),
      appBar: AppBar(
        title: const Text('My Downloads', style: TextStyle(fontWeight: FontWeight.bold)),
      ),
      body: ValueListenableBuilder<DownloadRestoreState>(
        valueListenable: DownloadService().restoreStateNotifier,
        builder: (context, restoreState, _) =>
            ValueListenableBuilder<List<DownloadItem>>(
          valueListenable: DownloadService().downloadsNotifier,
          builder: (context, downloads, _) {
          // Finding 289: empty list while restoring (or after a
          // restore failure) is not "No Downloads Yet".
          if (downloads.isEmpty &&
              restoreState == DownloadRestoreState.loading) {
            return const Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  CircularProgressIndicator(color: Color(0xFFE50914)),
                  SizedBox(height: 16),
                  Text(
                    'Loading downloads...',
                    style: TextStyle(color: Colors.white, fontSize: 15),
                  ),
                ],
              ),
            );
          }
          if (downloads.isEmpty &&
              restoreState == DownloadRestoreState.error) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.error_outline_rounded,
                      size: 56, color: Colors.grey[700]),
                  const SizedBox(height: 16),
                  const Text(
                    'Downloads could not be loaded',
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Your saved downloads are still on this phone. '
                    'Try loading them again.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.grey[500], fontSize: 13),
                  ),
                  const SizedBox(height: 16),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFE50914)),
                    onPressed: () => DownloadService().init(),
                    child: const Text('Retry',
                        style: TextStyle(color: Colors.white)),
                  ),
                ],
              ),
            );
          }
          if (downloads.isEmpty) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.download_for_offline_outlined, size: 72, color: Colors.grey[700]),
                  const SizedBox(height: 16),
                  const Text(
                    'No Downloads Yet',
                    style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Movies and shows you download will appear here for offline viewing.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.grey[500], fontSize: 13),
                  ),
                ],
              ),
            );
          }

          final sortedDownloads = _sortedDownloads(downloads);
          return Column(
              children: [
                // Finding 74: stop a running season queue / cancel
                // everything in progress, right from My Downloads.
                if (DownloadService().hasSeasonQueueToCancel ||
                    downloads.any((d) => d.isActive))
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                    child: Row(
                      children: [
                        if (DownloadService().hasSeasonQueueToCancel)
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () =>
                                  _cancelQueuedEpisodes(context),
                              icon: const Icon(Icons.queue_outlined,
                                  size: 18, color: Color(0xFFE50914)),
                              label: const Text('Cancel queued episodes',
                                  style: TextStyle(
                                      color: Colors.white, fontSize: 12)),
                            ),
                          ),
                        if (DownloadService().hasSeasonQueueToCancel &&
                            downloads.any((d) => d.isActive))
                          const SizedBox(width: 8),
                        if (downloads.any((d) => d.isActive))
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () =>
                                  _confirmCancelAll(context, downloads),
                              icon: const Icon(Icons.cancel_outlined,
                                  size: 18, color: Color(0xFFE50914)),
                              label: const Text('Cancel all',
                                  style: TextStyle(
                                      color: Colors.white, fontSize: 12)),
                            ),
                          ),
                      ],
                    ),
                  ),
                Expanded(
                  child: ListView.builder(
              padding: const EdgeInsets.all(12),
            itemCount: sortedDownloads.length,
            itemBuilder: (context, idx) {
              final item = sortedDownloads[idx];
              final movie = item.movie;

              return Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFF131720),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFF202634)),
                ),
                child: Row(
                  children: [
                    // Movie Thumbnail
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: SizedBox(
                        width: 60,
                        height: 85,
                        child: movie.posterUrl != null
                            ? CachedNetworkImage(
                                imageUrl:
                                    tmdbResizedUrl(movie.posterUrl!, 'w185'),
                                memCacheWidth: 150,
                                fit: BoxFit.cover,
                                placeholder: (_, _) => Container(color: Colors.black26),
                                errorWidget: (_, _, _) => Container(color: Colors.black26),
                              )
                            : Container(color: Colors.black26),
                      ),
                    ),
                    const SizedBox(width: 12),

                    // Details & Progress Bar
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.displayTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            item.isCompleted
                                ? 'Ready offline • ${item.size}'
                                    '${item.note != null ? ' • ${item.note}' : ''}'
                                : item.isFailed
                                    ? (item.errorMessage ?? 'Download failed')
                                    : item.isPaused
                                        ? 'Paused • ${(item.progress * 100).toInt()}% (${item.size})'
                                        : item.isQueued
                                            ? item.speed
                                            : item.isResolving
                                                ? (item.progress > 0
                                                    ? 'Finding source... • ${(item.progress * 100).toInt()}% saved'
                                                    : 'Finding source...')
                                                : 'Downloading • ${(item.progress * 100).toInt()}% (${item.speed})',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: item.isCompleted
                                  ? const Color(0xFF34C759)
                                  : item.isFailed
                                      ? const Color(0xFFE50914)
                                      : Colors.grey[400],
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 8),
                          if (item.isActive || item.isPaused)
                            LinearProgressIndicator(
                              value: item.isQueued
                                  ? 0
                                  : item.progress > 0
                                      ? item.progress
                                      : null,
                              backgroundColor: Colors.white12,
                              color: item.isPaused
                                  ? Colors.amber
                                  : const Color(0xFFE50914),
                              minHeight: 4,
                            ),
                        ],
                      ),
                    ),

                    // Action Icons
                    if (item.isCompleted)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.play_circle_fill, color: Color(0xFFE50914), size: 36),
                            tooltip: 'Watch Offline',
                            onPressed: () {
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => PlayerScreen(
                                    movie: movie,
                                    servers: movie.servers,
                                    localFilePath: item.localPath,
                                    // Finding 85: without the episode
                                    // identity the player assumed S1E1,
                                    // so resume/history for an offline
                                    // S3E7 landed on S1E1.
                                    seasonNumber: item.seasonNumber,
                                    episodeNumber: item.episodeNumber,
                                    episodeTitle: item.episodeTitle,
                                  ),
                                ),
                              );
                            },
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_outline_rounded, color: Color(0xFF7E8695), size: 22),
                            tooltip: 'Delete Download',
                            onPressed: () =>
                                _confirmDeleteDownload(context, item),
                          ),
                        ],
                      )
                    else if (item.isFailed)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.refresh_rounded, color: Colors.amber, size: 24),
                            tooltip: 'Retry Download',
                            onPressed: () => _retryOrResume(context, () => DownloadService().retryDownload(movie.id, season: item.seasonNumber, episode: item.episodeNumber, isHindiAudio: item.isHindiAudio, mediaType: movie.mediaType)),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close, color: Colors.grey, size: 20),
                            tooltip: 'Remove',
                            onPressed: () =>
                                _confirmDeleteDownload(context, item),
                          ),
                        ],
                      )
                    else if (item.isPaused)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.play_arrow_rounded, color: Color(0xFF34C759), size: 26),
                            tooltip: 'Resume Download',
                            onPressed: () => _retryOrResume(context, () => DownloadService().resumeDownload(movie.id, season: item.seasonNumber, episode: item.episodeNumber, isHindiAudio: item.isHindiAudio, mediaType: movie.mediaType)),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close, color: Colors.grey, size: 20),
                            tooltip: 'Cancel Download',
                            onPressed: () =>
                                _confirmCancelDownload(context, item),
                          ),
                        ],
                      )
                    else
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.pause_rounded, color: Colors.white70, size: 22),
                            tooltip: 'Pause Download',
                            onPressed: () => DownloadService().pauseDownload(movie.id, season: item.seasonNumber, episode: item.episodeNumber, isHindiAudio: item.isHindiAudio, mediaType: movie.mediaType),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close, color: Colors.grey, size: 20),
                            tooltip: 'Cancel Download',
                            onPressed: () =>
                                _confirmCancelDownload(context, item),
                          ),
                        ],
                      ),
                  ],
                ),
              );
            },
                  ),
                ),
              ],
            );
          },
            ),
      ),
    );
  }
}
