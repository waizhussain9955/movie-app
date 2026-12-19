import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:firebase_analytics/firebase_analytics.dart';
import 'screens/home_screen.dart';
import 'screens/search_screen.dart';
import 'screens/player_screen.dart';
import 'screens/profile_screen.dart';
import 'services/download_service.dart';
import 'services/update_service.dart';
import 'services/firebase_service.dart';
import 'services/settings_service.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'services/ads_service.dart';
import 'services/crash_log_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  CrashLogService.install();
  await SettingsService().init();
  // AdMob (native + banner on home). Never blocks launch.
  MobileAds.instance.initialize().then((_) async {
    await AdsService.instance.loadCapState();
    AdsService.instance.preloadAll();
  });
  // App-open ad shortly after launch (capped inside AdsService).
  Future.delayed(const Duration(seconds: 4),
      () => AdsService.instance.maybeShowAppOpen());
  await DownloadService().init();
  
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
  runApp(const StreamMaxApp());
}

class StreamMaxApp extends StatelessWidget {
  const StreamMaxApp({super.key});

  @override
  Widget build(BuildContext context) {
    final analytics = FirebaseService().analytics;
    return MaterialApp(
      title: 'StreamMax',
      debugShowCheckedModeBanner: false,
      navigatorObservers: [
        if (analytics != null) FirebaseAnalyticsObserver(analytics: analytics),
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
        useMaterial3: true,
      ),
      home: const MainNavigationShell(),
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
          children: _tabs,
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
  const RealDownloadsTab({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F0F0F),
      appBar: AppBar(
        title: const Text('My Downloads', style: TextStyle(fontWeight: FontWeight.bold)),
      ),
      body: ValueListenableBuilder<List<DownloadItem>>(
        valueListenable: DownloadService().downloadsNotifier,
        builder: (context, downloads, _) {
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

          return ListView.builder(
            padding: const EdgeInsets.all(12),
            itemCount: downloads.length,
            itemBuilder: (context, idx) {
              final item = downloads[idx];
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
                                imageUrl: movie.posterUrl!,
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
                                : item.isFailed
                                    ? (item.errorMessage ?? 'Download failed')
                                    : item.isPaused
                                        ? 'Paused • ${(item.progress * 100).toInt()}% (${item.size})'
                                        : 'Downloading • ${(item.progress * 100).toInt()}% (${item.speed})',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: item.isCompleted
                                  ? const Color(0xFF00E676)
                                  : item.isFailed
                                      ? const Color(0xFFE50914)
                                      : Colors.grey[400],
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 8),
                          if (item.isActive || item.isPaused)
                            LinearProgressIndicator(
                              value: item.progress > 0 ? item.progress : null,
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
                                  ),
                                ),
                              );
                            },
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_outline_rounded, color: Color(0xFF7E8695), size: 22),
                            tooltip: 'Delete Download',
                            onPressed: () {
                              DownloadService().removeDownload(movie.id, season: item.seasonNumber, episode: item.episodeNumber);
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('Download removed.'),
                                  backgroundColor: Color(0xFF131720),
                                  duration: Duration(seconds: 2),
                                ),
                              );
                            },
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
                            onPressed: () => DownloadService().retryDownload(movie.id, season: item.seasonNumber, episode: item.episodeNumber),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close, color: Colors.grey, size: 20),
                            tooltip: 'Remove',
                            onPressed: () => DownloadService().removeDownload(movie.id, season: item.seasonNumber, episode: item.episodeNumber),
                          ),
                        ],
                      )
                    else if (item.isPaused)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.play_arrow_rounded, color: Color(0xFF00E676), size: 26),
                            tooltip: 'Resume Download',
                            onPressed: () => DownloadService().resumeDownload(movie.id, season: item.seasonNumber, episode: item.episodeNumber),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close, color: Colors.grey, size: 20),
                            tooltip: 'Cancel Download',
                            onPressed: () => DownloadService().cancelDownload(movie.id, season: item.seasonNumber, episode: item.episodeNumber),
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
                            onPressed: () => DownloadService().pauseDownload(movie.id, season: item.seasonNumber, episode: item.episodeNumber),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close, color: Colors.grey, size: 20),
                            tooltip: 'Cancel Download',
                            onPressed: () => DownloadService().cancelDownload(movie.id, season: item.seasonNumber, episode: item.episodeNumber),
                          ),
                        ],
                      ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}
