import 'dart:async';
import 'dart:convert';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'ads_tv.dart';
import 'server_config.dart';

const _apiKey = '15d2ea6d0dc1d476efbca3eba2b9bbfb';
const _base = 'https://api.themoviedb.org/3';
const _img = 'https://image.tmdb.org/t/p/w342';
const _backdrop = 'https://image.tmdb.org/t/p/w780';
const _red = Color(0xFFF00012);
// Keep in sync with pubspec.yaml version (1.0.3+4) and tv_version.json.
// A mismatch here is what makes the update popup loop.
const _tvVersionCode = 4;
const _tvVersionName = '1.0.3';
const _bg = Color(0xFF050505);

void logTv(String name, [Map<String, Object>? params]) {
  try { FirebaseAnalytics.instance.logEvent(name: name, parameters: params).catchError((_) {}); } catch (_) {}
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Launch must never hang on Firebase/prefs: if init stalls, the
  // app still opens and analytics simply stays off for this run.
  try {
    await _initServices().timeout(const Duration(seconds: 4));
  } catch (_) {}
  unawaited(TvServerConfigService.ensureLoaded());
  SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  runApp(const StreamMaxTvApp());
}

Future<void> _initServices() async {
  try {
    await Firebase.initializeApp();
    await FirebaseAnalytics.instance.logAppOpen();
    try {
      const remote = MethodChannel('streammax_tv/remote');
      final device = await remote.invokeMethod<String>('deviceName');
      if (device != null && device.isNotEmpty) {
        await FirebaseAnalytics.instance.setUserProperty(name: 'device_name', value: device);
      }
    } catch (_) {}
    final prefs = await SharedPreferences.getInstance();
    final savedName = prefs.getString('tv_user_name');
    if (savedName != null && savedName.isNotEmpty) {
      await FirebaseAnalytics.instance.setUserProperty(name: 'user_name', value: savedName);
    }
  } catch (_) {}
}

class StreamMaxTvApp extends StatelessWidget {
  const StreamMaxTvApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'StreamMax TV',
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(useMaterial3: true).copyWith(
          scaffoldBackgroundColor: _bg,
          snackBarTheme: SnackBarThemeData(
            backgroundColor: const Color(0xFF1A1C22),
            contentTextStyle: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700),
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: const BorderSide(color: _red, width: 2)),
            width: 560,
            insetPadding: const EdgeInsets.only(bottom: 48),
            elevation: 12,
          ),
        ),
        builder: (context, child) {
          final w = MediaQuery.sizeOf(context).width;
          final scale = (w / 1600).clamp(0.42, 1.0);
          return MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
            child: Stack(children: [child!, const Positioned.fill(child: TvAdOverlay())]),
          );
        },
        home: const SplashScreen(),
      );
}

class TitleItem {
  final int id; final String name; final String? poster; final String? backdrop;
  final String overview; final String year; final double rating; final bool isTv;
  TitleItem.fromJson(Map<String, dynamic> j, this.isTv)
      : id = (j['id'] as num?)?.toInt() ?? 0,
        name = (j['title'] ?? j['name'] ?? '').toString(),
        poster = j['poster_path'] is String ? '$_img${j['poster_path']}' : null,
        backdrop = j['backdrop_path'] is String ? '$_backdrop${j['backdrop_path']}' : null,
        overview = (j['overview'] ?? '').toString(),
        year = (j['release_date'] ?? j['first_air_date'] ?? '').toString().split('-').first,
        rating = (j['vote_average'] as num?)?.toDouble() ?? 0;
  TitleItem.manual({required this.id, required this.name, this.poster, this.backdrop,
    this.overview = '', this.year = '', this.rating = 0, required this.isTv});
  String encode() => json.encode({'id': id, 'name': name, 'poster': poster,
    'backdrop': backdrop, 'overview': overview, 'year': year, 'rating': rating, 'isTv': isTv});
  static TitleItem? decode(String e) {
    try {
      final j = json.decode(e) as Map<String, dynamic>;
      return TitleItem.manual(id: (j['id'] as num?)?.toInt() ?? 0,
        name: (j['name'] ?? '').toString(),
        poster: j['poster'] is String ? j['poster'] as String : null,
        backdrop: j['backdrop'] is String ? j['backdrop'] as String : null,
        overview: (j['overview'] ?? '').toString(),
        year: (j['year'] ?? '').toString(),
        rating: (j['rating'] as num?)?.toDouble() ?? 0,
        isTv: j['isTv'] == true);
    } catch (_) { return null; }
  }
}

Future<List<TitleItem>> _fetch(String path, bool isTv) async {
  try {
    final r = await http.get(Uri.parse('$_base$path${path.contains('?') ? '&' : '?'}api_key=$_apiKey&page=1')).timeout(const Duration(seconds: 12));
    if (r.statusCode != 200) return [];
    final results = (json.decode(r.body)['results'] as List?) ?? [];
    return results.whereType<Map<String, dynamic>>().map((e) => TitleItem.fromJson(e, isTv)).where((t) => t.poster != null).toList();
  } catch (_) { return []; }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late Future<List<(String, List<TitleItem>)>> _rows = _load();
  final _pageController = PageController();
  Timer? _sliderTimer;
  Timer? _clockTimer;
  int _sliderIndex = 0;
  int _heroCount = 5;
  final _sidebarFocus = FocusNode();
  final _heroFocusNodes = List.generate(5, (_) => FocusNode());
  String _selected = 'Home';
  @override
  void initState() {
    super.initState();
    _startupDialogs();
    _clockTimer = Timer.periodic(const Duration(seconds: 30), (_) { if (mounted) setState(() {}); });
    _sliderTimer = Timer.periodic(const Duration(seconds: 6), (_) {
      if (!mounted || !_pageController.hasClients) return;
      if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
      final current = _pageController.page?.round() ?? _sliderIndex;
      if (_heroCount <= 1) return;
      _sliderIndex = (current + 1) % _heroCount;
      _pageController.animateToPage(_sliderIndex, duration: const Duration(milliseconds: 600), curve: Curves.easeInOut);
    });
  }
  @override
  void dispose() { _clockTimer?.cancel(); _sliderTimer?.cancel(); _pageController.dispose(); _sidebarFocus.dispose(); for (final n in _heroFocusNodes) { n.dispose(); } super.dispose(); }
  Future<void> _startupDialogs() async { await _namePrompt(); if (mounted) await _checkUpdate(); }
  Future<void> _namePrompt() async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.getString('tv_user_name') ?? '';
    if (name.isNotEmpty) return;
    final count = (prefs.getInt('tv_launch_count') ?? 0) + 1;
    await prefs.setInt('tv_launch_count', count);
    if (count < 4 || !mounted) return;
    if (prefs.getBool('tv_name_prompt_shown') == true) return;
    await prefs.setBool('tv_name_prompt_shown', true);
    if (!mounted) return;
    final ctrl = TextEditingController();
    final textNode = FocusNode();
    final laterNode = FocusNode();
    final saveNode = FocusNode();
    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _RemoteDialog(
        nodes: [textNode, laterNode, saveNode],
        textFieldFirst: true,
        onBack: () => Navigator.pop(ctx),
        child: AlertDialog(
        backgroundColor: const Color(0xFF14161C),
        title: const Text('Welcome to StreamMax TV'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Please enter your name to continue.'),
          const SizedBox(height: 16),
          TextField(controller: ctrl, focusNode: textNode, autofocus: true,
            style: const TextStyle(fontSize: 22),
            decoration: InputDecoration(hintText: 'Your name', filled: true, fillColor: Colors.white10,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: Colors.white, width: 3)))),
        ]),
        actions: [
          _FocusButton(label: 'Later', filled: false, focusNode: laterNode, scrollIntoView: false, onPressed: () => Navigator.pop(ctx)),
          _FocusButton(label: 'Save', focusNode: saveNode, scrollIntoView: false, onPressed: () async {
            final entered = ctrl.text.trim();
            if (entered.isEmpty) return;
            await prefs.setString('tv_user_name', entered);
            try { await FirebaseAnalytics.instance.setUserProperty(name: 'user_name', value: entered); } catch (_) {}
            logTv('set_name', {'user_name': entered});
            if (ctx.mounted) Navigator.pop(ctx);
          }),
        ],
        ),
      ),
    );
    ctrl.dispose();
    textNode.dispose();
    laterNode.dispose();
    saveNode.dispose();
  }
  Future<void> _checkUpdate() async {
    // 9771.help first (future home), then testing, then legacy.
    // A bad/mismatched file must never loop the popup: code must
    // be newer, name must differ from installed, APK link must be
    // https on a trusted host.
    const urls = [
      'https://9771.help/tv_version.json',
      'https://raw.githubusercontent.com/waizhussain9955/testing-app/main/tv_version.json',
      'https://raw.githubusercontent.com/waizhussain9955/movie-app/main/tv_version.json',
    ];
    for (final url in urls) {
      try {
        final r = await http.get(Uri.parse(url))
            .timeout(const Duration(seconds: 6));
        if (r.statusCode != 200 || !mounted) continue;
        final decoded = json.decode(r.body);
        if (decoded is! Map<String, dynamic>) continue;
        final rawCode = decoded['version_code'];
        if (rawCode is! num || !rawCode.isFinite) continue;
        final code = rawCode.toInt();
        final name = (decoded['version_name'] ?? '').toString().trim();
        final apkUrl = (decoded['apk_url'] ?? '').toString().trim();
        final apkUri = Uri.tryParse(apkUrl);
        const trusted = {
          '9771.help', 'www.9771.help', 'github.com',
          'release-assets.githubusercontent.com',
        };
        if (code <= _tvVersionCode || code > _tvVersionCode + 100) continue;
        if (name.isEmpty || name == _tvVersionName) continue;
        if (apkUri == null || apkUri.scheme != 'https' ||
            !trusted.contains(apkUri.host)) continue;
        if (!mounted) return;
        await showDialog(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => _UpdateDialog(
            title: (decoded['update_title'] ?? 'New update available').toString(),
            versionName: name,
            changelog: (decoded['changelog'] ?? '').toString(),
            apkUrl: apkUrl,
          ),
        );
        return;
      } catch (_) {
        continue;
      }
    }
  }
  Future<List<(String, List<TitleItem>)>> _load() async {
    final data = await Future.wait([
      _fetch('/trending/movie/week', false),
      _fetch('/trending/tv/week', true),
      _fetch('/movie/now_playing', false),
      _fetch('/discover/movie?with_original_language=hi&sort_by=popularity.desc', false),
      _fetch('/movie/top_rated', false),
      _fetch('/discover/movie?with_genres=28,53&sort_by=popularity.desc', false),
      _fetch('/discover/tv?with_original_language=ur&with_origin_country=PK&with_genres=18&sort_by=popularity.desc', true),
      _fetch('/discover/tv?with_genres=16&with_original_language=ja&sort_by=popularity.desc', true),
      _fetch('/tv/top_rated', true),
      _fetch('/discover/tv?with_genres=16&sort_by=vote_average.desc&vote_count.gte=200', true),
      _fetch('/discover/tv?with_original_language=ko&with_genres=18&sort_by=vote_average.desc&vote_count.gte=100', true),
    ]);
    const names = ['Trending Now', 'Trending Series', 'Recently Added', 'Popular Movies', 'Top Rated Movies', 'Action & Thriller', 'Pakistani Dramas', 'Cartoon', 'Top Rated Series', 'Top Cartoon', 'Korean Drama'];
    return [for (var i = 0; i < names.length; i++) if (data[i].isNotEmpty) (names[i], data[i])];
  }
  void _open(String label) {
    logTv('select_section', {'section': label});
    if (['Home','Movies','Series','Cartoon','Korean Drama'].contains(label)) setState(() => _selected = label);
    if (label == 'Favorites') Navigator.push(context, MaterialPageRoute(builder: (_) => const MyListScreen()));
    if (label == 'Settings') Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen()));
    if (label == 'About') Navigator.push(context, MaterialPageRoute(builder: (_) => const AboutScreen()));
    if (label == 'Watch History') Navigator.push(context, MaterialPageRoute(builder: (_) => const HistoryScreen()));
  }
  @override
  Widget build(BuildContext context) {
    final now = TimeOfDay.now();
    final time = '${now.hourOfPeriod == 0 ? 12 : now.hourOfPeriod}:${now.minute.toString().padLeft(2, '0')} ${now.period == DayPeriod.am ? 'AM' : 'PM'}';
    final nav = <(IconData, String)>[
      (Icons.home, 'Home'), (Icons.movie, 'Movies'),
      (Icons.tv, 'Series'), (Icons.child_care, 'Cartoon'), (Icons.favorite_border, 'Korean Drama'),
      (Icons.favorite, 'Favorites'), (Icons.history, 'Watch History'),
      (Icons.settings, 'Settings'), (Icons.info, 'About'),
    ];
    final cats = <(IconData, String, Color)>[
      (Icons.movie, 'Movies', const Color(0xFFF00012)),
      (Icons.tv, 'Series', const Color(0xFF23262D)),
      (Icons.child_care, 'Cartoon', const Color(0xFF6D28D9)),
      (Icons.favorite, 'Favorites', const Color(0xFFB45309)),
      (Icons.history, 'Watch History', const Color(0xFF15803D)),
    ];
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final cancelNode = FocusNode();
        final exitNode = FocusNode();
        final exit = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => _RemoteDialog(
            nodes: [cancelNode, exitNode],
            onBack: () => Navigator.pop(ctx, false),
            child: AlertDialog(
              backgroundColor: const Color(0xFF14161C),
              title: const Text('Exit StreamMax TV?'),
              content: const Text('Do you want to close the app?'),
              actions: [
                _FocusButton(label: 'Cancel', filled: false, autofocus: true, focusNode: cancelNode, scrollIntoView: false,
                  onPressed: () => Navigator.pop(ctx, false)),
                _FocusButton(label: 'Exit', focusNode: exitNode, scrollIntoView: false, onPressed: () => Navigator.pop(ctx, true)),
              ],
            ),
          ),
        );
        cancelNode.dispose();
        exitNode.dispose();
        if (exit == true) SystemNavigator.pop();
      },
      child: Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(28, 14, 28, 14),
          child: Column(children: [
            Row(children: [
              Container(width: 46, height: 46, padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(10)),
                child: Image.network('https://raw.githubusercontent.com/waizhussain9955/testing-app/main/streammax_icon_512.png', errorBuilder: (_, __, ___) => const Center(child: Text('S', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w900, color: _red))))),
              const SizedBox(width: 12),
              const Text('STREAMMAX', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w900, letterSpacing: 2, color: _red)),
              const Spacer(),
              _IconBtn(icon: Icons.search, onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SearchScreen()))),
              const SizedBox(width: 10),
              _IconBtn(icon: Icons.notifications, onPressed: () => ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No new notifications')))),
              Container(width: 1, height: 34, margin: const EdgeInsets.symmetric(horizontal: 16), color: Colors.white24),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text(time, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
                Text('${['Mon','Tue','Wed','Thu','Fri','Sat','Sun'][DateTime.now().weekday - 1]}, ${['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'][DateTime.now().month - 1]} ${DateTime.now().day}',
                  style: const TextStyle(fontSize: 14, color: Colors.white70)),
              ]),
            ]),
            const SizedBox(height: 14),
            Expanded(child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 196, child: ListView(children: [
                for (var i = 0; i < nav.length; i++) _NavItem(icon: nav[i].$1, label: nav[i].$2, selected: _selected == nav[i].$2, focusNode: i == 0 ? _sidebarFocus : null, onPressed: () => _open(nav[i].$2)),
              ])),
              const SizedBox(width: 22),
              Expanded(child: FutureBuilder<List<(String, List<TitleItem>)>>(
                future: _rows,
                builder: (context, snap) {
                  if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator(color: _red));
                  final rows = snap.data ?? [];
                  if (rows.isEmpty) {
                    return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Text('No internet connection. Check your Wi-Fi and try again.',
                          style: TextStyle(fontSize: 24)),
                      const SizedBox(height: 24),
                      _FocusButton(label: 'Retry', autofocus: true,
                          onPressed: () => setState(() => _rows = _load())),
                    ]));
                  }
                  final heroes = rows.first.$2.take(5).toList();
                  _heroCount = heroes.length;
                  return ListView(physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.only(bottom: 36), children: [
                    SizedBox(height: 340, child: PageView.builder(
                      controller: _pageController, itemCount: heroes.length,
                      onPageChanged: (i) {
                        final heroHadFocus =
                            _heroFocusNodes.any((n) => n.hasFocus);
                        setState(() => _sliderIndex = i);
                        if (heroHadFocus && i < _heroFocusNodes.length) {
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (mounted) _heroFocusNodes[i].requestFocus();
                          });
                        }
                      },
                      itemBuilder: (context, idx) {
                        final hero = heroes[idx];
                        return Focus(
                          onKeyEvent: (node, event) {
                            if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.arrowRight) {
                              final n = (_sliderIndex + 1) % heroes.length;
                              _pageController.animateToPage(n, duration: const Duration(milliseconds: 500), curve: Curves.easeInOut);
                              return KeyEventResult.handled;
                            }
                            if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                              if (_sliderIndex == 0) { _sidebarFocus.requestFocus(); return KeyEventResult.handled; }
                              final n = (_sliderIndex - 1 + heroes.length) % heroes.length;
                              _pageController.animateToPage(n, duration: const Duration(milliseconds: 500), curve: Curves.easeInOut);
                              return KeyEventResult.handled;
                            }
                            return KeyEventResult.ignored;
                          },
                          child: Container(
                          decoration: BoxDecoration(borderRadius: BorderRadius.circular(22),
                            border: Border.all(color: const Color(0x66F00012)),
                            boxShadow: const [BoxShadow(color: Color(0x33F00012), blurRadius: 10)]),
                          clipBehavior: Clip.antiAlias,
                          child: Stack(fit: StackFit.expand, children: [
                            if (hero.backdrop != null) CachedNetworkImage(imageUrl: hero.backdrop!, fit: BoxFit.cover),
                            const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(
                              colors: [Color(0xF2050505), Color(0x99050505), Colors.transparent],
                              begin: Alignment.centerLeft, end: Alignment.centerRight))),
                            Padding(padding: const EdgeInsets.all(34), child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.end, children: [
                              Row(children: [
                                Container(width: 38, height: 38, padding: const EdgeInsets.all(4),
                                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8)),
                                  child: Image.network('https://raw.githubusercontent.com/waizhussain9955/testing-app/main/streammax_icon_512.png', errorBuilder: (_, __, ___) => const Center(child: Text('S', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w900, color: _red))))),
                                const SizedBox(width: 10),
                                const Text('StreamMax', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w900)),
                              ]),
                              const SizedBox(height: 10),
                              SizedBox(width: 640, child: Text(hero.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 48, height: 1.05, fontWeight: FontWeight.w900, fontStyle: FontStyle.italic, color: Colors.white))),
                              const SizedBox(height: 4),
                              Text('${hero.year}  ★ ${hero.rating.toStringAsFixed(1)}  •  Movies • Series • Cartoon • More', style: const TextStyle(fontSize: 17, color: Colors.white70)),
                              const SizedBox(height: 16),
                              Row(children: [
                                _FocusButton(label: '▶ Watch Now', autofocus: idx == 0, scrollIntoView: false,
                                  focusNode: idx < _heroFocusNodes.length ? _heroFocusNodes[idx] : null,
                                  onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => DetailsScreen(item: hero)))),

                                const Spacer(),
                                for (var d = 0; d < heroes.length; d++)
                                  Container(width: d == _sliderIndex ? 22 : 8, height: 8,
                                    margin: const EdgeInsets.only(left: 6),
                                    decoration: BoxDecoration(color: d == _sliderIndex ? _red : Colors.white38,
                                      borderRadius: BorderRadius.circular(99))),
                              ]),
                            ])),
                          ]),
                          ),
                        );
                      },
                    )),
                    const SizedBox(height: 18),
                    Row(children: [
                      for (final c in cats) Expanded(child: Padding(
                        padding: const EdgeInsets.only(right: 12),
                        child: _CategoryCard(icon: c.$1, label: c.$2, color: c.$3, onPressed: () => _open(c.$2)),
                      )),
                    ]),
                    for (final r in rows.where((r) =>
                      _selected == 'Home' ||
                      (_selected == 'Movies' && (r.$1.contains('Movies') || r.$1 == 'Action & Thriller' || r.$1 == 'Trending Now')) ||
                      (_selected == 'Series' && (r.$1.contains('Series') || r.$1 == 'Pakistani Dramas')) ||
                      (_selected == 'Cartoon' && r.$1.contains('Cartoon')) || (_selected == 'Korean Drama' && r.$1 == 'Korean Drama')))
                      _Row(title: r.$1, items: r.$2),
                  ]);
                },
              )),
            ])),
            const TvBannerAd(),
          ]),
        ),
      ),
      ),
    );
  }
}

class _IconBtn extends StatefulWidget {
  final IconData icon; final VoidCallback onPressed;
  const _IconBtn({required this.icon, required this.onPressed});
  @override State<_IconBtn> createState() => _IconBtnState();
}
class _IconBtnState extends State<_IconBtn> {
  bool _f = false;
  @override
  Widget build(BuildContext context) => Focus(
    onFocusChange: (f) { if (mounted) setState(() => _f = f); },
    onKeyEvent: (n, e) {
      if (e is KeyDownEvent && (e.logicalKey == LogicalKeyboardKey.select || e.logicalKey == LogicalKeyboardKey.enter)) {
        widget.onPressed(); return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
    child: GestureDetector(onTap: widget.onPressed, child: Container(
      width: 48, height: 48,
      decoration: BoxDecoration(color: _f ? _red : Colors.white10, borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _f ? Colors.white : Colors.white24, width: _f ? 3 : 1)),
      child: Icon(widget.icon, color: Colors.white, size: 26),
    )),
  );
}

class _NavItem extends StatefulWidget {
  final IconData icon; final String label; final bool selected; final VoidCallback onPressed; final FocusNode? focusNode;
  const _NavItem({required this.icon, required this.label, required this.selected, required this.onPressed, this.focusNode});
  @override State<_NavItem> createState() => _NavItemState();
}
class _NavItemState extends State<_NavItem> {
  bool _f = false;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Focus(
      focusNode: widget.focusNode,
      onFocusChange: (f) { if (mounted) setState(() => _f = f); },
      onKeyEvent: (n, e) {
        if (e is KeyDownEvent && (e.logicalKey == LogicalKeyboardKey.select || e.logicalKey == LogicalKeyboardKey.enter)) {
          widget.onPressed(); return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: GestureDetector(onTap: widget.onPressed, child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        decoration: BoxDecoration(
          gradient: widget.selected || _f ? const LinearGradient(colors: [Color(0xFFF00012), Color(0xFF8F000B)]) : null,
          color: widget.selected || _f ? null : Colors.black,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: _f ? Colors.white : Colors.transparent, width: 2),
          boxShadow: _f ? const [BoxShadow(color: Color(0x66F00012), blurRadius: 18)] : null,
        ),
        child: Row(children: [
          Icon(widget.icon, color: Colors.white, size: 24),
          const SizedBox(width: 12),
          Text(widget.label, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: Colors.white)),
        ]),
      )),
    ),
  );
}

class _CategoryCard extends StatefulWidget {
  final IconData icon; final String label; final Color color; final VoidCallback onPressed;
  const _CategoryCard({required this.icon, required this.label, required this.color, required this.onPressed});
  @override State<_CategoryCard> createState() => _CategoryCardState();
}
class _CategoryCardState extends State<_CategoryCard> {
  bool _f = false;
  @override
  Widget build(BuildContext context) => Focus(
    onFocusChange: (f) {
      if (!mounted) return;
      setState(() => _f = f);
      if (f) Scrollable.ensureVisible(context, duration: const Duration(milliseconds: 300), alignment: 0.2);
    },
    onKeyEvent: (n, e) {
      if (e is KeyDownEvent && (e.logicalKey == LogicalKeyboardKey.select || e.logicalKey == LogicalKeyboardKey.enter)) {
        widget.onPressed(); return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
    child: GestureDetector(onTap: widget.onPressed, child: AnimatedScale(
      scale: _f ? 1.04 : 1.0, duration: const Duration(milliseconds: 150),
      child: Container(height: 104,
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: [widget.color, const Color(0xFF101216)],
            begin: Alignment.topLeft, end: Alignment.bottomRight),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: _f ? _red : Colors.white24, width: _f ? 3 : 1),
          boxShadow: _f ? const [BoxShadow(color: Color(0x66F00012), blurRadius: 20)] : null,
        ),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(widget.icon, color: Colors.white, size: 36),
          const SizedBox(height: 8),
          Text(widget.label, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
        ]),
      ),
    )),
  );
}

class _Row extends StatelessWidget {
  final String title; final List<TitleItem> items; final bool autofocus;
  const _Row({required this.title, required this.items, this.autofocus = false});
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 24, 4, 12),
          child: Row(children: [Text(title, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800))]),
        ),
        SizedBox(
          height: MediaQuery.sizeOf(context).width < 1100 ? 150 : 230,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 4),
            itemCount: items.length,
            itemBuilder: (context, i) => _Card(item: items[i], autofocus: autofocus && i == 0),
          ),
        ),
      ]);
}

class _Card extends StatefulWidget {
  final TitleItem item; final bool autofocus;
  const _Card({required this.item, this.autofocus = false});
  @override State<_Card> createState() => _CardState();
}

class _CardState extends State<_Card> {
  bool _focused = false;
  @override
  Widget build(BuildContext context) {
    final t = widget.item;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Focus(
        autofocus: widget.autofocus,
        onFocusChange: (f) {
          if (!mounted) return;
          setState(() => _focused = f);
          if (f) Scrollable.ensureVisible(context, duration: const Duration(milliseconds: 300), alignment: 0.2);
        },
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.select || event.logicalKey == LogicalKeyboardKey.enter)) {
            logTv('open_details', {'title': t.name});
            Navigator.push(context, MaterialPageRoute(builder: (_) => DetailsScreen(item: t)));
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: GestureDetector(
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => DetailsScreen(item: t))),
          child: AnimatedScale(
            scale: _focused ? 1.03 : 1.0,
            duration: const Duration(milliseconds: 150),
            child: SizedBox(
              width: MediaQuery.sizeOf(context).width < 1100 ? 150 : 260,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Container(
                  height: MediaQuery.sizeOf(context).width < 1100 ? 95 : 160,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: _focused ? Colors.white : Colors.transparent, width: 5),
                    boxShadow: _focused ? const [BoxShadow(color: _red, blurRadius: 8, spreadRadius: 1)] : null,
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(9),
                    child: CachedNetworkImage(imageUrl: t.backdrop ?? t.poster ?? '', fit: BoxFit.cover, memCacheWidth: 520, width: MediaQuery.sizeOf(context).width < 1100 ? 150 : 260, height: MediaQuery.sizeOf(context).width < 1100 ? 95 : 160),
                  ),
                ),
                const SizedBox(height: 8),
                Text(t.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 17, fontWeight: _focused ? FontWeight.w800 : FontWeight.w500)),
                Text('${t.year}  ★ ${t.rating.toStringAsFixed(1)}  ${t.isTv ? 'Series' : 'Movie'}',
                    style: const TextStyle(fontSize: 14, color: Colors.white60)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class DetailsScreen extends StatefulWidget {
  final TitleItem item;
  const DetailsScreen({super.key, required this.item});
  @override State<DetailsScreen> createState() => _DetailsScreenState();
}

class _DetailsScreenState extends State<DetailsScreen> {
  String? _imdbId;
  int _season = 1;
  int _episode = 1;
  bool _detailsFailed = false;
  int _detailsTries = 0;
  int _episodeCount = 1;
  String _genres = '';
  String _runtime = '';
  String _cast = '';
  List<TitleItem> _similar = [];
  List<(int, int)> _seasons = [];
  List<(int, String)> _episodes = [];
  int _resumeSeason = 0;
  int _resumeEpisode = 0;
  int _resumeAt = 0;

  @override
  void initState() {
    super.initState();
    // Backend ads: interstitial at most once per cooldown, only
    // if already loaded; never blocks opening details.
    Future<void>.delayed(const Duration(milliseconds: 900), () {
      if (mounted) TvAds.instance.maybeShowInterstitial();
    });
    _loadDetails();
    _loadResume();
    // Refresh the server buttons if the shared config lands
    // after this screen is already open. Focus stays where it
    // is: the same _FocusButton row is rebuilt in place.
    TvServerConfigService.ensureLoaded().then((_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _loadDetails() async {
    final t = widget.item;
    try {
      final path = t.isTv ? '/tv/${t.id}?append_to_response=external_ids,credits,similar' : '/movie/${t.id}?append_to_response=credits,similar';
      final r = await http.get(Uri.parse('$_base$path&api_key=$_apiKey')).timeout(const Duration(seconds: 12));
      if (!mounted) return;
      if (r.statusCode != 200) {
        if (_detailsTries++ < 2) {
          await Future.delayed(const Duration(seconds: 2));
          if (mounted) _loadDetails();
        } else {
          setState(() => _detailsFailed = true);
        }
        return;
      }
      final d = json.decode(r.body) as Map<String, dynamic>;
      if (!mounted) return;
      _loadEpisodes();
      setState(() {
        final rawImdb = t.isTv ? ((d['external_ids'] as Map?)?['imdb_id'] as String?) : (d['imdb_id'] as String?);
        _imdbId = (rawImdb == null || rawImdb.trim().isEmpty) ? null : rawImdb.trim();
        _detailsFailed = _imdbId == null;
        _genres = ((d['genres'] as List?) ?? [])
            .whereType<Map>()
            .map((g) => (g['name'] ?? '').toString())
            .where((g) => g.isNotEmpty)
            .join('  •  ');
        final rt = (d['runtime'] as num?)?.toInt();
        _runtime = rt != null && rt > 0 ? '${rt ~/ 60}h ${rt % 60}m' : '';
        _cast = (((d['credits'] as Map?)?['cast'] as List?) ?? [])
            .whereType<Map>()
            .take(6)
            .map((c) => (c['name'] ?? '').toString())
            .where((c) => c.isNotEmpty)
            .join(', ');
        _similar = (((d['similar'] as Map?)?['results'] as List?) ?? [])
            .whereType<Map<String, dynamic>>()
            .map((e) => TitleItem.fromJson(e, t.isTv))
            .where((e) => e.poster != null).take(12).toList();
        final seasons = (d['seasons'] as List?) ?? [];
        _seasons = [
          for (final x in seasons.whereType<Map>())
            if (((x['season_number'] as num?)?.toInt() ?? 0) > 0)
              (
                (x['season_number'] as num).toInt(),
                ((x['episode_count'] as num?)?.toInt() ?? 1).clamp(1, 999),
              )
        ];
        if (_seasons.isNotEmpty) {
          _episodeCount = _seasons.firstWhere((x) => x.$1 == _season, orElse: () => _seasons.first).$2;
        }
      });
    } catch (_) {
      if (_detailsTries++ < 2) { await Future.delayed(const Duration(seconds: 2)); if (mounted) _loadDetails(); }
      else if (mounted) setState(() => _detailsFailed = true);
    }
  }

  Future<void> _loadResume() async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getString('resume_${widget.item.isTv ? 'tv' : 'movie'}_${widget.item.id}');
    if (v == null || !mounted) return;
    final parts = v.split(':');
    if (parts.length < 3) return;
    setState(() {
      _resumeSeason = int.tryParse(parts[0]) ?? 0;
      _resumeEpisode = int.tryParse(parts[1]) ?? 0;
      _resumeAt = int.tryParse(parts[2]) ?? 0;
      if (_resumeSeason > 0) { _season = _resumeSeason; _episode = _resumeEpisode; }
    });
    _loadEpisodes();
  }
  Future<void> _loadEpisodes() async {
    if (!widget.item.isTv) return;
    final seasonAtStart = _season;
    try {
      final r = await http.get(Uri.parse('$_base/tv/${widget.item.id}/season/$_season?api_key=$_apiKey')).timeout(const Duration(seconds: 12));
      if (r.statusCode != 200 || !mounted || seasonAtStart != _season) return;
      final d = json.decode(r.body) as Map<String, dynamic>;
      final eps = (d['episodes'] as List?) ?? [];
      setState(() {
        _episodes = [
          for (final e in eps.whereType<Map>())
            if (((e['episode_number'] as num?)?.toInt() ?? 0) > 0)
              ((e['episode_number'] as num).toInt(), (e['name'] ?? '').toString())
        ];
        if (_episodes.isNotEmpty) _episodeCount = _episodes.length;
      });
    } catch (_) {}
  }
  void _play(int i, {bool resume = false}) {
    final t = widget.item;
    final servers = _servers;
    if (i < 0 || i >= servers.length || servers[i].$2.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('HD Hindi is not available for this title yet')));
      return;
    }
    final playSeason = (resume ? _resumeSeason : _season).clamp(1, 999);
    final playEpisode = (resume ? _resumeEpisode : _episode).clamp(1, 9999);
    logTv('play_title', {'title': t.name, 'type': t.isTv ? 'series' : 'movie', 'season': playSeason, 'episode': playEpisode, 'server': servers[i].$1});
    saveHistory('tv_watch_history', t.encode());
    final baseUrl = servers[i].$2;
    // VidLink accepts a startAt query value; other config servers
    // resume through the player screen's own seek instead.
    final isVidLink = Uri.tryParse(baseUrl)?.host == 'vidlink.pro';
    final playUrl = (resume && _resumeAt > 30 && isVidLink)
        ? '$baseUrl${baseUrl.contains('?') ? '&' : '?'}startAt=$_resumeAt'
        : baseUrl;
    Navigator.push(context, MaterialPageRoute(builder: (_) => PlayerScreen(
      url: playUrl, title: t.name,
      resumeKey: 'resume_${t.isTv ? 'tv' : 'movie'}_${t.id}', season: playSeason, episode: playEpisode,
      startAt: resume ? _resumeAt : 0)));
  }

  /// Backend Phase 5: English Server 1-5, then HD Hindi Server
  /// 1-5, both from the shared servers.json ranking (built-in
  /// defaults until the fetch lands). Real names stay hidden.
  /// Buttons, focus order and direct autoplay on OK are unchanged:
  /// the same _tvButton/_FocusButton row, first button autofocus.
  List<(String, String)> get _servers {
    final t = widget.item;
    final config = TvServerConfigService.current;
    final list = config.topServers(
      hindi: false,
      tmdbId: t.id,
      imdbId: _imdbId,
      isTv: t.isTv,
      season: _season,
      episode: _episode,
    );
    // Hindi list is not gated on IMDb: TMDB-based Hindi servers
    // and backend slots can build without it; IMDb templates
    // skip themselves in buildUrl when the id is missing.
    final hindi = config.topServers(
      hindi: true,
      tmdbId: t.id,
      imdbId: _imdbId,
      isTv: t.isTv,
      season: _season,
      episode: _episode,
    );
    if (hindi.isNotEmpty) {
      list.addAll(hindi);
    } else {
      list.add((_detailsFailed ? 'HD Hindi (not available)' : 'HD Hindi (loading…)', ''));
    }
    return list;
  }

  Widget _tvButton(String label, VoidCallback onPressed, {bool autofocus = false}) => Padding(
        padding: const EdgeInsets.only(right: 16, bottom: 12),
        child: _FocusButton(label: label, onPressed: onPressed, autofocus: autofocus),
      );

  @override
  Widget build(BuildContext context) {
    final t = widget.item;
    final servers = _servers;
    return Scaffold(
      body: Stack(children: [
        if (t.backdrop != null)
          Positioned.fill(child: CachedNetworkImage(imageUrl: t.backdrop!, fit: BoxFit.cover)),
        const Positioned.fill(child: DecoratedBox(decoration: BoxDecoration(
          gradient: LinearGradient(colors: [Color(0xCC0B0D12), Color(0x330B0D12)], begin: Alignment.bottomLeft, end: Alignment.topRight),
        ))),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(56),
            child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const SizedBox(height: 60),
              Text(t.name, style: const TextStyle(fontSize: 52, fontWeight: FontWeight.w800)),
              const SizedBox(height: 10),
              Text('${t.year}   ★ ${t.rating.toStringAsFixed(1)}   ${t.isTv ? 'Series' : 'Movie'}',
                  style: const TextStyle(fontSize: 22, color: Colors.white70)),
              const SizedBox(height: 16),
              Container(
                width: 860,
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: Colors.white24),
                ),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(t.overview, maxLines: 3, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 21, height: 1.45)),
                  if (_genres.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12),
                      child: Text(_genres, style: const TextStyle(fontSize: 19, color: Colors.white70))),
                  if (_runtime.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6),
                      child: Text('Time: $_runtime', style: const TextStyle(fontSize: 19, color: Colors.white70))),
                  if (_cast.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6),
                      child: Text('Cast: $_cast', style: const TextStyle(fontSize: 19, color: Colors.white70))),
                ]),
              ),
              const SizedBox(height: 28),
              if (t.isTv) ...[
                const Text('Seasons', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800)),
                const SizedBox(height: 12),
                Wrap(children: [
                  for (final sn in (_seasons.isEmpty ? [(1, _episodeCount)] : _seasons))
                    _tvButton('${sn.$1 == _season ? '● ' : ''}Season ${sn.$1}', () {
                      setState(() { _season = sn.$1; _episode = 1; _episodeCount = sn.$2; _episodes = []; });
                      _loadEpisodes();
                    }),
                ]),
                const SizedBox(height: 10),
                Text('Season $_season Episodes', style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800)),
                const SizedBox(height: 12),
                Wrap(children: [
                  for (final ep in (_episodes.isEmpty
                      ? [for (var i = 1; i <= _episodeCount; i++) (i, '')] : _episodes))
                    _tvButton('${ep.$1 == _episode ? '● ' : ''}E${ep.$1}${ep.$2.isEmpty ? '' : ' ${ep.$2}'}',
                      () => setState(() => _episode = ep.$1)),
                ]),
                const SizedBox(height: 10),
              ],
              Wrap(children: [
                if (_resumeAt > 30)
                  _tvButton(widget.item.isTv ? '▶ Resume S$_resumeSeason E$_resumeEpisode (${_resumeAt ~/ 60}m)' : '▶ Resume (${_resumeAt ~/ 60}m)', () { setState(() { _season = _resumeSeason; _episode = _resumeEpisode; }); _play(0, resume: true); }, autofocus: true),
                _tvButton('My List', () async {
                  final added = await toggleMyList(t);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                      content: Text(added ? 'Added to Favorites' : 'Removed from Favorites'),
                      duration: const Duration(seconds: 2)));
                  }
                }),
                for (var i = 0; i < servers.length; i++)
                  _tvButton('▶ ${servers[i].$1}', servers[i].$2.isEmpty ? () => ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('HD Hindi is not available for this title yet'))) : () => _play(i),
                      autofocus: i == 0 && _resumeAt <= 30),
              ]),
              if (_similar.isNotEmpty) _Row(title: 'Similar', items: _similar),
            ])),
          ),
        ),
      ]),
    );
  }
}

class PlayerScreen extends StatefulWidget {
  final String url; final String title;
  final String? resumeKey; final int season; final int episode; final int startAt;
  const PlayerScreen({super.key, required this.url, required this.title,
    this.resumeKey, this.season = 1, this.episode = 1, this.startAt = 0});
  @override State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  bool _pageLoaded = false;
  bool _loadFailed = false;
  Timer? _slowTimer;
  int _lastSavedPos = 0;
  DateTime? _lastSavedAt;
  double _menuX = 0.56;
  double _menuY = 0.92;
  bool _menuMode = false;
  static const _trusted = [
    'vidlink.pro', 'vidsrc.to', 'vidsrc.buzz', 'vidsrc.net', 'play4u.org', 'hdplay4u.tv',
    'cloudnestra.com', 'prorcp.com', 'jwplayer.com', 'jwplatform.com', 'cdn.jsdelivr.net',
    'gstatic.com', 'cloudfront.net', 'akamaized.net',
  ];

  /// Existing player/CDN hosts plus every visible server host from
  /// the shared servers.json, so a config-added server can load in
  /// the player without an app update. Ad hosts stay blocked.
  Set<String> get _allowedHosts =>
      {..._trusted, ...TvServerConfigService.current.visibleHosts};
  late final WebViewController _controller = WebViewController()
    ..setJavaScriptMode(JavaScriptMode.unrestricted)
    ..setUserAgent('Mozilla/5.0 (Linux; Android 14; Android TV) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36')
    ..setBackgroundColor(Colors.black)
    ..setNavigationDelegate(NavigationDelegate(
      onPageStarted: (_) {
        if (mounted && !_pageLoaded) setState(() => _loadFailed = false);
      },
      onWebResourceError: (error) {
        // Main-frame failure only: show a manual-choice hint.
        // Never auto-switch: the user picks another server.
        if (error.isForMainFrame == true && mounted) {
          setState(() { _loadFailed = true; _pageLoaded = true; });
        }
      },
      onNavigationRequest: (req) {
        final host = Uri.tryParse(req.url)?.host ?? '';
        // Exact host or subdomain only. Generic words like
        // player/embed/stream/cdn must never allow a host, or a
        // provider ad page with such a name could enter.
        final ok = host.isNotEmpty &&
            _allowedHosts.any((d) => host == d || host.endsWith('.$d'));
        return ok ? NavigationDecision.navigate : NavigationDecision.prevent;
      },
      onPageFinished: (_) {
        if (mounted) setState(() { _pageLoaded = true; _loadFailed = false; });
        _runJs(r'''
        var STARTAT = STARTATVALUE;
        (function(){
          try { window.open = function(){ return null; }; } catch(e) {}
          if (!window.__smMsg) { window.__smMsg = true;
            window.addEventListener('message', function(ev){
              try { var d = ev.data; var cur = null;
                if (d && d.data && d.data.currentTime != null) cur = d.data.currentTime;
                else if (d && d.currentTime != null) cur = d.currentTime;
                if (cur != null && cur > 10) Resume.postMessage(String(cur));
              } catch(e) {}
            });
          }
          try { Object.defineProperty(window, 'Notification', {value: undefined}); } catch(e) {}
          var kill = function(){
            var goodHosts = GOODHOSTSVALUE;
            document.querySelectorAll('iframe').forEach(function(f){
              var src = (f.src || '').toLowerCase();
              var host = '';
              try { host = new URL(src, location.href).hostname; } catch(e) {}
              var good = host && goodHosts.some(function(h){
                return host === h || host.endsWith('.' + h);
              });
              if (!good) f.remove();
            });
            document.querySelectorAll('a[target="_blank"], a[href^="http"]').forEach(function(a){
              a.removeAttribute('target');
              a.addEventListener('click', function(e){ e.preventDefault(); e.stopPropagation(); }, true);
            });
            document.querySelectorAll('div, section, aside').forEach(function(d){
              var t = (d.innerText || '').toLowerCase();
              var st = window.getComputedStyle(d);
              var bad = t.includes('casino') || t.includes('khelne') || t.includes('trending now') ||
                        t.includes('special offer') || t.includes('18+') || t.includes('not a robot') ||
                        t.includes('confirm you') || t.includes('you won') || t.includes('gift');
              if (bad && !d.querySelector('video')) d.remove();
              else if ((st.position === 'fixed') && !d.querySelector('video') && d.id !== 'player') d.style.display = 'none';
            });
            document.querySelectorAll('img').forEach(function(im){
              var st = window.getComputedStyle(im);
              if (st.position === 'fixed' || st.position === 'absolute') im.remove();
            });
          };
          var boost = function(){
            document.querySelectorAll('video').forEach(function(v){
              v.preload = 'auto'; if (!v.__smUnmuted) { v.__smUnmuted = true; v.muted = false; }
              if (!window.__smSeek && STARTAT > 30 && v.duration && v.duration > STARTAT + 60) {
                window.__smSeek = true; try { v.currentTime = STARTAT; } catch(e) {}
              }
              if (window.Resume && v.currentTime > 10) { try { Resume.postMessage(String(v.currentTime)); } catch(e) {} }
              try { if (window.hls && window.hls.levels && !window.__smQ) { var lv = window.hls.levels; var pick = 0; for (var i=0;i<lv.length;i++) { if ((lv[i].height||0) <= 720) pick = i; } window.hls.currentLevel = pick; } } catch(e) {}
            });
          };
          kill(); boost(); if (!window.__smTimer) { window.__smTimer = true; setInterval(function(){ kill(); boost(); }, 1000); }
          if (!window.__smLowQ) {
            window.__smLowQ = true;
            setTimeout(function(){
              var els = document.querySelectorAll('button, div, span, a');
              for (var i=0;i<els.length;i++) {
                var tx = (els[i].innerText || '');
                if (tx.indexOf('1080p') >= 0 && tx.length < 40) { els[i].click(); break; }
              }
              setTimeout(function(){
                var els2 = document.querySelectorAll('button, div, span, a, li');
                var pick = null;
                for (var j=0;j<els2.length;j++) {
                  var t2 = (els2[j].innerText || '').trim();
                  if ((t2.indexOf('720p') >= 0 || t2 === '720') && t2.indexOf('HEVC') < 0 && t2.length < 40) { pick = els2[j]; break; }
                }
                if (!pick) for (var k=0;k<els2.length;k++) {
                  var t3 = (els2[k].innerText || '').trim();
                  if (t3.indexOf('480p') >= 0 && t3.length < 40) { pick = els2[k]; break; }
                }
                if (pick) pick.click();
              }, 800);
            }, 2500);
          }
        })();
      '''.replaceAll('STARTATVALUE', '${widget.startAt}')
          .replaceAll('GOODHOSTSVALUE',
              json.encode(_allowedHosts.toList())));
      },
    ))
    ..addJavaScriptChannel('Resume', onMessageReceived: (msg) async {
      final key = widget.resumeKey;
      if (key == null) return;
      final pos = double.tryParse(msg.message)?.round() ?? 0;
      if (pos < 10) return;
      // JS reports every second; writing prefs that often is waste.
      final now = DateTime.now();
      if (_lastSavedAt != null &&
          now.difference(_lastSavedAt!) < const Duration(seconds: 5) &&
          (pos - _lastSavedPos).abs() < 30) {
        return;
      }
      _lastSavedAt = now;
      _lastSavedPos = pos;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, '${widget.season}:${widget.episode}:$pos');
    })
    ..loadRequest(Uri.parse(widget.url));

  static const _remote = MethodChannel('streammax_tv/remote');

  void _runJs(String js) {
    _controller.runJavaScript(js).catchError((_) {});
  }

  @override
  void initState() {
    super.initState();
    TvAds.instance.playerActive = true;
    _remote.invokeMethod('playerActive', true);
    // Slow server hint only; playback is never switched by itself.
    _slowTimer = Timer(const Duration(seconds: 30), () {
      if (mounted && !_pageLoaded) setState(() => _loadFailed = true);
    });
    _remote.setMethodCallHandler((call) async {
      final cmd = call.method;
      if (cmd == 'menuPos') {
        final raw = call.arguments;
        if (raw is! List || raw.length < 3) return;
        final a = raw.whereType<num>().toList();
        if (a.length < 3) return;
        if (mounted) setState(() { _menuX = a[0].toDouble(); _menuY = a[1].toDouble(); _menuMode = a[2] > 0; });
        return;
      }
      if (cmd == 'caption' || cmd == 'language' || cmd == 'quality') {
        _runJs(r'''
          (function(){
            var v = document.querySelector('video'); if (!v) return;
            var cmd = 'CMD';
            if (cmd === 'caption') {
              var tracks = v.textTracks;
              if (!tracks || tracks.length === 0) return;
              var cur = -1;
              for (var i=0;i<tracks.length;i++) if (tracks[i].mode === 'showing') cur = i;
              var next = cur + 1;
              for (var j=0;j<tracks.length;j++) tracks[j].mode = 'disabled';
              if (next < tracks.length) tracks[next].mode = 'showing';
            } else if (cmd === 'language') {
              var at = v.audioTracks;
              if (at && at.length > 1) {
                var cur2 = 0;
                for (var i=0;i<at.length;i++) if (at[i].enabled) cur2 = i;
                var next2 = (cur2 + 1) % at.length;
                for (var j=0;j<at.length;j++) at[j].enabled = (j === next2);
              } else if (window.hls && window.hls.audioTracks && window.hls.audioTracks.length > 1) {
                window.hls.audioTrack = (window.hls.audioTrack + 1) % window.hls.audioTracks.length;
              }
            } else if (cmd === 'quality') {
              if (window.hls && window.hls.levels && window.hls.levels.length > 1) {
                window.__smQ = true;
                window.hls.currentLevel = (window.hls.currentLevel + 1) % window.hls.levels.length;
              }
            }
          })();
        '''.replaceAll('CMD', cmd));
        return;
      }
      _runJs(
        "(function(){var v=document.querySelector('video'); if(!v) return;"
        " if('$cmd'==='pause') v.pause();"
        " else if('$cmd'==='play'){v.muted=false;v.play().catch(function(){});}"
        " else if('$cmd'==='forward') v.currentTime+=10;"
        " else if('$cmd'==='back') v.currentTime-=10;"
        " else if('$cmd'==='volup'){v.muted=false;v.volume=Math.min(1,v.volume+0.1);}"
        " else if('$cmd'==='voldown') v.volume=Math.max(0,v.volume-0.1);"
        " else { if(v.paused){v.muted=false;v.play().catch(function(){});} else v.pause(); }})();");
    });
  }

  @override
  void dispose() {
    _slowTimer?.cancel();
    TvAds.instance.playerActive = false;
    _remote.invokeMethod('playerActive', false);
    _remote.setMethodCallHandler(null);
    // Stop audio/video immediately on Back instead of letting the
    // WebView keep playing while the route animates away.
    _runJs("document.querySelectorAll('video').forEach(function(v){try{v.pause();}catch(e){}});");
    _controller.loadRequest(Uri.parse('about:blank')).catchError((_) {});
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.black,
        body: Stack(children: [
            WebViewWidget(controller: _controller),
            if (!_pageLoaded && !_loadFailed)
              const Center(child: CircularProgressIndicator(color: _red)),
            if (_loadFailed)
              Positioned(
                left: 48,
                right: 48,
                top: 40,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                  decoration: BoxDecoration(
                    color: const Color(0xE614161C),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: _red, width: 2),
                  ),
                  child: const Text(
                    'Server slow hai ya nahi chala. Back dabakar dusra server khud choose karen.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            if (_menuMode)
              Positioned(
                left: MediaQuery.sizeOf(context).width * _menuX - 18,
                top: MediaQuery.sizeOf(context).height * _menuY - 18,
                child: Container(width: 36, height: 36,
                  decoration: BoxDecoration(shape: BoxShape.circle,
                    color: _red.withValues(alpha: 0.55),
                    border: Border.all(color: Colors.white, width: 3))),
              ),
        ]),
      );
}


class _FocusButton extends StatefulWidget {
  final String label;
  final VoidCallback onPressed;
  final bool autofocus;
  final bool filled; final bool scrollIntoView;
  final FocusNode? focusNode;
  const _FocusButton({required this.label, required this.onPressed, this.autofocus = false, this.filled = true, this.scrollIntoView = true, this.focusNode});
  @override State<_FocusButton> createState() => _FocusButtonState();
}

class _FocusButtonState extends State<_FocusButton> {
  bool _focused = false;
  @override
  Widget build(BuildContext context) => Focus(
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        onFocusChange: (f) {
          if (!mounted) return;
          setState(() => _focused = f);
          if (f && widget.scrollIntoView) Scrollable.ensureVisible(context, duration: const Duration(milliseconds: 300), alignment: 0.2);
        },
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.select || event.logicalKey == LogicalKeyboardKey.enter)) {
            widget.onPressed();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: GestureDetector(
          onTap: widget.onPressed,
          child: AnimatedScale(
            scale: 1.0,
            duration: const Duration(milliseconds: 120),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 16),
              decoration: BoxDecoration(
                color: widget.filled ? _red : Colors.white10,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: _focused ? Colors.white : Colors.white24, width: _focused ? 4 : 1),
                boxShadow: _focused ? const [BoxShadow(color: _red, blurRadius: 8, spreadRadius: 1)] : null,
              ),
              child: Text(widget.label,
                  style: TextStyle(fontSize: 20, fontWeight: _focused ? FontWeight.w800 : FontWeight.w600, color: Colors.white)),
            ),
          ),
        ),
      );
}



// Keeps remote/D-pad focus inside a dialog. Arrow keys are consumed here and
// moved only between the dialog's own focus nodes, so focus can never escape
// to the slider or content behind the popup. Back runs [onBack] (Later).
class _RemoteDialog extends StatefulWidget {
  final Widget child;
  final List<FocusNode> nodes;
  final int initialIndex;
  final VoidCallback? onBack;
  final bool textFieldFirst;
  const _RemoteDialog({required this.child, required this.nodes, this.initialIndex = 0, this.onBack, this.textFieldFirst = false});
  @override State<_RemoteDialog> createState() => _RemoteDialogState();
}

class _RemoteDialogState extends State<_RemoteDialog> {
  FocusNode? _previousFocus;

  @override
  void initState() {
    super.initState();
    _previousFocus = FocusManager.instance.primaryFocus;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.nodes.isEmpty) return;
      widget.nodes[widget.initialIndex.clamp(0, widget.nodes.length - 1)].requestFocus();
    });
  }

  @override
  void dispose() {
    // Return remote focus to the button that opened the dialog,
    // instead of leaving it nowhere behind the closed popup.
    final previous = _previousFocus;
    if (previous != null &&
        !widget.nodes.contains(previous) &&
        previous.canRequestFocus &&
        previous.context != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (previous.canRequestFocus && previous.context != null) {
          previous.requestFocus();
        }
      });
    }
    super.dispose();
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.goBack || key == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent) widget.onBack?.call();
      return KeyEventResult.handled;
    }
    final isArrow = key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown;
    if (!isArrow && key != LogicalKeyboardKey.tab) return KeyEventResult.ignored;
    // Consume repeats so a held key cannot traverse out of the dialog, but
    // only move focus once per physical press.
    if (event is KeyRepeatEvent) return KeyEventResult.handled;
    final current = widget.nodes.indexWhere((n) => n.hasFocus);
    if (widget.textFieldFirst && current == 0 &&
        (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight)) {
      return KeyEventResult.ignored;
    }
    if (current < 0) {
      widget.nodes[widget.initialIndex.clamp(0, widget.nodes.length - 1)].requestFocus();
      return KeyEventResult.handled;
    }
    final delta = (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.tab) ? 1 : -1;
    final next = (current + delta) % widget.nodes.length;
    widget.nodes[next].requestFocus();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) { if (!didPop) widget.onBack?.call(); },
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _handleKey,
          child: widget.child,
        ),
      );
}

// Update popup with trapped focus and real download progress polled from the
// native DownloadManager (see MainActivity updateProgress). The dialog stays
// open while downloading; Hide/Back closes it and the download continues in
// the background, with the install screen opening when it finishes.
class _UpdateDialog extends StatefulWidget {
  final String title;
  final String versionName;
  final String changelog;
  final String apkUrl;
  const _UpdateDialog({required this.title, required this.versionName, required this.changelog, required this.apkUrl});
  @override State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  static const _channel = MethodChannel('streammax_tv/remote');
  final _nodeA = FocusNode();
  final _nodeB = FocusNode();
  String _phase = 'prompt'; // prompt | downloading | opening | failed
  String _status = '';
  String _error = '';
  int _downloaded = 0;
  int _total = -1;
  Timer? _timer;
  bool _installRequested = false;
  bool _starting = false;
  bool _polling = false;
  int _idlePolls = 0;

  @override
  void dispose() {
    _timer?.cancel();
    _nodeA.dispose();
    _nodeB.dispose();
    super.dispose();
  }

  void _focus(FocusNode node) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) node.requestFocus();
    });
  }

  String _mb(int bytes) => (bytes / 1048576).toStringAsFixed(1);

  String _reasonText(int reason) {
    if (reason >= 400 && reason < 600) return 'Download failed. Server error (HTTP $reason). Please try again.';
    switch (reason) {
      case 1006:
        return 'Download failed. Not enough storage space on this TV.';
      case 1001:
      case 1007:
      case 1009:
        return 'Download failed. The update file could not be saved on this TV.';
      case 1004:
      case 1008:
        return 'Download failed. Internet connection problem. Please try again.';
      default:
        return 'Download failed. Please check your internet connection and try again.';
    }
  }

  void _fail(String message) {
    _starting = false;
    _timer?.cancel();
    if (!mounted) return;
    setState(() { _phase = 'failed'; _error = message; });
    _focus(_nodeB);
  }

  Future<void> _startUpdate() async {
    if (_starting || _phase == 'downloading' || _phase == 'opening') return;
    _starting = true;
    _idlePolls = 0;
    if (widget.apkUrl.isEmpty) {
      _starting = false;
      _fail('Update link is missing.');
      return;
    }
    setState(() {
      _phase = 'downloading';
      _status = 'starting';
      _error = '';
      _downloaded = 0;
      _total = -1;
      _installRequested = false;
    });
    _focus(_nodeA);
    try {
      final ok = await _channel.invokeMethod<bool>('openUpdate', widget.apkUrl);
      if (!mounted) return;
      if (ok != true) {
        _fail('Update could not be opened on this TV.');
        return;
      }
    } catch (_) {
      _fail('Update could not be opened on this TV.');
      return;
    }
    _starting = false;
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) => _poll());
    _poll();
  }

  Future<void> _poll() async {
    if (_polling) return;
    _polling = true;
    try {
      final m = await _channel.invokeMethod<Map<dynamic, dynamic>>('updateProgress');
      if (m == null || !mounted) return;
      final status = (m['status'] ?? '').toString();
      final downloaded = (m['downloaded'] as num?)?.toInt() ?? 0;
      final total = (m['total'] as num?)?.toInt() ?? -1;
      final reason = (m['reason'] as num?)?.toInt() ?? 0;
      if (status == 'successful') {
        _timer?.cancel();
        setState(() {
          _phase = 'opening';
          _status = status;
          _total = total;
          _downloaded = total > 0 ? total : downloaded;
        });
        _focus(_nodeA);
        if (!_installRequested) {
          _installRequested = true;
          try {
            final ok = await _channel.invokeMethod<bool>('installUpdate');
            if (ok != true && mounted) {
              _fail('Download complete, but the install screen could not be opened on this TV.');
            }
          } catch (_) {
            if (mounted) _fail('Download complete, but the install screen could not be opened on this TV.');
          }
        }
      } else if (status == 'failed') {
        _fail(_reasonText(reason));
      } else if (status == 'idle') {
        // DownloadManager can take a moment to register; only a
        // repeated idle means the download really is gone.
        if (++_idlePolls >= 6) {
          _fail('Download stopped. Please try again.');
        }
      } else {
        _idlePolls = 0;
        setState(() {
          _status = status;
          _downloaded = downloaded;
          _total = total;
        });
      }
    } catch (_) {
      // Transient channel error: keep polling, the next tick retries.
    } finally {
      _polling = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final percent = _total > 0 ? (_downloaded / _total).clamp(0.0, 1.0) : null;
    final List<FocusNode> nodes;
    final String title;
    final Widget content;
    final List<Widget> actions;
    if (_phase == 'downloading') {
      nodes = [_nodeA];
      title = 'Downloading update';
      content = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        LinearProgressIndicator(value: percent, minHeight: 12, color: _red, backgroundColor: Colors.white10),
        const SizedBox(height: 16),
        Text(
          _status == 'paused'
              ? 'Download paused. Check your internet connection.'
              : percent != null
                  ? 'Downloading… ${(percent * 100).round()}%'
                  : 'Downloading…',
          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        Text(
          _total > 0 ? '${_mb(_downloaded)} MB of ${_mb(_total)} MB' : '${_mb(_downloaded)} MB downloaded',
          style: const TextStyle(fontSize: 20, color: Colors.white70),
        ),
        const SizedBox(height: 12),
        const Text('Please wait. The install screen will open automatically when the download finishes.',
            style: TextStyle(fontSize: 18, color: Colors.white60)),
      ]);
      actions = [
        _FocusButton(label: 'Hide', filled: false, focusNode: _nodeA, scrollIntoView: false,
            onPressed: () => Navigator.pop(context)),
      ];
    } else if (_phase == 'opening') {
      nodes = [_nodeA];
      title = 'Download complete';
      content = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        const LinearProgressIndicator(value: 1, minHeight: 12, color: _red, backgroundColor: Colors.white10),
        const SizedBox(height: 16),
        Text(
          _total > 0 ? '${_mb(_downloaded)} MB of ${_mb(_total)} MB' : 'Download finished.',
          style: const TextStyle(fontSize: 20, color: Colors.white70),
        ),
        const SizedBox(height: 8),
        const Text('Opening install…', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
      ]);
      actions = [
        _FocusButton(label: 'Close', filled: false, focusNode: _nodeA, scrollIntoView: false,
            onPressed: () => Navigator.pop(context)),
      ];
    } else if (_phase == 'failed') {
      nodes = [_nodeA, _nodeB];
      title = 'Update failed';
      content = Text(_error, style: const TextStyle(fontSize: 20));
      actions = [
        _FocusButton(label: 'Later', filled: false, focusNode: _nodeA, scrollIntoView: false,
            onPressed: () => Navigator.pop(context)),
        _FocusButton(label: 'Retry', focusNode: _nodeB, scrollIntoView: false, onPressed: _startUpdate),
      ];
    } else {
      nodes = [_nodeA, _nodeB];
      title = widget.title;
      content = Text('Version ${widget.versionName}\n${widget.changelog}',
          style: const TextStyle(fontSize: 20));
      actions = [
        _FocusButton(label: 'Later', filled: false, autofocus: true, focusNode: _nodeA, scrollIntoView: false,
            onPressed: () => Navigator.pop(context)),
        _FocusButton(label: 'Update', focusNode: _nodeB, scrollIntoView: false, onPressed: _startUpdate),
      ];
    }
    return _RemoteDialog(
      nodes: nodes,
      onBack: () => Navigator.pop(context),
      child: AlertDialog(
        backgroundColor: const Color(0xFF14161C),
        title: Text(title),
        content: SizedBox(width: 520, child: content),
        actions: actions,
      ),
    );
  }
}

Future<bool> toggleMyList(TitleItem t) async {
  final prefs = await SharedPreferences.getInstance();
  final list = prefs.getStringList('tv_my_list') ?? [];
  final key = '${t.isTv ? 'tv' : 'movie'}:${t.id}:';
  bool same(String e) { final d = TitleItem.decode(e); return e.startsWith(key) || (d != null && d.id == t.id && d.isTv == t.isTv); }
  final exists = list.any(same);
  list.removeWhere(same);
  if (!exists) list.add(t.encode());
  await prefs.setStringList('tv_my_list', list);
  logTv(exists ? 'favorite_remove' : 'favorite_add', {'title': t.name});
  return !exists;
}

Future<void> saveHistory(String prefKey, String value) async {
  final prefs = await SharedPreferences.getInstance();
  final list = prefs.getStringList(prefKey) ?? [];
  list.remove(value);
  list.insert(0, value);
  await prefs.setStringList(prefKey, list.take(30).toList());
}

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});
  @override State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  List<TitleItem> _results = [];
  List<String> _history = [];
  Timer? _debounce;
  int _searchToken = 0;
  @override void initState() { super.initState(); _loadHistory(); }
  Future<void> _loadHistory() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) setState(() => _history = prefs.getStringList('tv_search_history') ?? []);
  }
  Future<void> _deleteHistory(String v) async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList('tv_search_history') ?? [];
    list.remove(v);
    await prefs.setStringList('tv_search_history', list);
    _loadHistory();
  }
  Future<void> _clearHistory() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('tv_search_history');
    _loadHistory();
  }
  @override void dispose() { _debounce?.cancel(); super.dispose(); }
  Future<void> _search(String q, {bool record = true}) async {
    if (q.trim().isEmpty) return;
    final token = ++_searchToken;
    if (record) { await saveHistory('tv_search_history', q.trim()); logTv('search', {'query': q.trim()}); _loadHistory(); }
    try {
      final r = await http.get(Uri.parse('$_base/search/multi?api_key=$_apiKey&query=${Uri.encodeComponent(q)}&include_adult=false'))
          .timeout(const Duration(seconds: 12));
      if (!mounted || token != _searchToken) return;
      if (r.statusCode != 200) { setState(() => _results = []); return; }
      final results = (json.decode(r.body)['results'] as List?) ?? [];
      if (!mounted || token != _searchToken) return;
      setState(() => _results = results
          .whereType<Map<String, dynamic>>()
          .where((e) => e['media_type'] == 'movie' || e['media_type'] == 'tv')
          .map((e) => TitleItem.fromJson(e, e['media_type'] == 'tv'))
          .where((t) => t.poster != null).toList());
    } catch (_) { if (mounted && token == _searchToken) setState(() => _results = []); }
  }
  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(child: Padding(
          padding: const EdgeInsets.all(48),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Search Movies & Series', style: TextStyle(fontSize: 40, fontWeight: FontWeight.w800)),
            const SizedBox(height: 20),
            Focus(
              onKeyEvent: (node, event) {
                if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.arrowDown) {
                  FocusScope.of(context).nextFocus();
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: TextField(
              autofocus: true,
              style: const TextStyle(fontSize: 24),
              decoration: InputDecoration(hintText: 'Search movies and series…', filled: true, fillColor: Colors.white10, prefixIcon: const Icon(Icons.search, color: Colors.white70), border: OutlineInputBorder(borderRadius: BorderRadius.circular(999), borderSide: BorderSide.none), focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(999), borderSide: const BorderSide(color: Colors.white, width: 3))),
              onSubmitted: (v) { _debounce?.cancel(); _search(v); },
              onChanged: (v) { _debounce?.cancel(); if (v.trim().length < 2) { _searchToken++; setState(() => _results = []); } else _debounce = Timer(const Duration(milliseconds: 600), () => _search(v, record: false)); },
              ),
            ),
            if (_history.isNotEmpty) ...[
              const SizedBox(height: 20),
              Row(children: [
                const Text('Search History', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
                const SizedBox(width: 16),
                _FocusButton(label: 'Clear All', filled: false, onPressed: _clearHistory),
              ]),
              const SizedBox(height: 12),
              Wrap(spacing: 12, runSpacing: 12, children: [
                for (final h in _history.take(10)) Row(mainAxisSize: MainAxisSize.min, children: [
                  _FocusButton(label: h, filled: false, onPressed: () { _debounce?.cancel(); _search(h); }),
                  const SizedBox(width: 6),
                  _FocusButton(label: '✕', filled: false, onPressed: () => _deleteHistory(h)),
                ]),
              ]),
            ],
            const SizedBox(height: 24),
            Expanded(child: _results.isEmpty
                ? const Text('Type a name and press Enter. Results will appear here.', style: TextStyle(fontSize: 20, color: Colors.white60))
                : ListView(children: [for (final t in _results) _PosterRow(item: t)])),
          ]),
        )),
      );
}

class MyListScreen extends StatefulWidget {
  const MyListScreen({super.key});
  @override State<MyListScreen> createState() => _MyListScreenState();
}

class _MyListScreenState extends State<MyListScreen> {
  List<TitleItem> _items = [];
  @override
  void initState() { super.initState(); _load(); }
  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList('tv_my_list') ?? [];
    if (!mounted) return;
    setState(() => _items = list.map((e) {
          final decoded = TitleItem.decode(e);
          if (decoded != null) return decoded;
          final parts = e.split(':');
          return TitleItem.manual(id: parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0,
            name: parts.length > 2 ? parts[2] : e, isTv: parts[0] == 'tv');
        }).toList());
    // Purani entries jin ka poster save nahi tha, un ka poster la kar lagao
    var changed = false;
    for (var i = 0; i < _items.length; i++) {
      final t = _items[i];
      if (t.poster != null || t.id == 0) continue;
      try {
        final r = await http.get(Uri.parse('$_base/${t.isTv ? 'tv' : 'movie'}/${t.id}?api_key=$_apiKey'))
            .timeout(const Duration(seconds: 10));
        if (r.statusCode != 200) continue;
        final j = json.decode(r.body) as Map<String, dynamic>;
        _items[i] = TitleItem.fromJson(j, t.isTv);
        changed = true;
      } catch (_) {}
    }
    if (changed && mounted) {
      final prefs2 = await SharedPreferences.getInstance();
      final current = prefs2.getStringList('tv_my_list') ?? [];
      final merged = current.map((e) { final d = TitleItem.decode(e); if (d == null) return e;
        final fresh = _items.where((x) => x.id == d.id && x.isTv == d.isTv);
        return fresh.isEmpty ? e : fresh.first.encode(); }).toList();
      await prefs2.setStringList('tv_my_list', merged);
      if (mounted) setState(() => _items.removeWhere((x) => !merged.any((e) { final d = TitleItem.decode(e); return d != null && d.id == x.id && d.isTv == x.isTv; })));
    }
  }
  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(child: Padding(
          padding: const EdgeInsets.all(48),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Favorites', style: TextStyle(fontSize: 36, fontWeight: FontWeight.w800)),
            const SizedBox(height: 24),
            Expanded(child: _items.isEmpty
                ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('Your list is empty. Open a movie and add it to Favorites.', style: TextStyle(fontSize: 20, color: Colors.white60)),
                    const SizedBox(height: 24),
                    _FocusButton(label: 'Back', autofocus: true, onPressed: () => Navigator.pop(context)),
                  ])
                : ListView(children: [for (final t in _items) _PosterRow(item: t, onDelete: () async { final prefs = await SharedPreferences.getInstance(); final list = prefs.getStringList('tv_my_list') ?? []; list.removeWhere((e) { final d = TitleItem.decode(e); if (d != null) return d.id == t.id && d.isTv == t.isTv; final parts = e.split(':'); return parts.length > 1 && parts[0] == (t.isTv ? 'tv' : 'movie') && int.tryParse(parts[1]) == t.id; }); await prefs.setStringList('tv_my_list', list); if (mounted) setState(() => _items.removeWhere((x) => x.id == t.id && x.isTv == t.isTv)); })])),
          ]),
        )),
      );
}


class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});
  @override State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800))..forward();
  Timer? _timer;
  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(milliseconds: 2200), () {
      if (mounted) Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const HomeScreen()));
    });
  }
  @override
  void dispose() { _timer?.cancel(); _c.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: _bg,
        body: Center(child: ScaleTransition(
          scale: Tween<double>(begin: 0.4, end: 1.0).animate(CurvedAnimation(parent: _c, curve: Curves.easeOutBack)),
          child: FadeTransition(
            opacity: _c,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(width: 180, height: 180, padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(32)),
                child: Image.network('https://raw.githubusercontent.com/waizhussain9955/testing-app/main/streammax_icon_512.png', errorBuilder: (_, __, ___) => const Center(child: Text('S', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w900, color: _red))))),
              const SizedBox(height: 24),
              const Text('STREAMMAX', style: TextStyle(fontSize: 52, fontWeight: FontWeight.w900, letterSpacing: 4, color: _red)),
              const SizedBox(height: 8),
              const Text('TV', style: TextStyle(fontSize: 22, color: Colors.white70, letterSpacing: 6)),
            ]),
          ),
        )),
      );
}




class _PosterRow extends StatelessWidget {
  final TitleItem item; final VoidCallback? onPlay; final VoidCallback? onDelete; final String? subtitle;
  const _PosterRow({required this.item, this.onPlay, this.onDelete, this.subtitle});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Row(children: [
      ClipRRect(borderRadius: BorderRadius.circular(12),
        child: (item.backdrop ?? item.poster) != null
            ? CachedNetworkImage(imageUrl: item.backdrop ?? item.poster!, width: 220, height: 124, fit: BoxFit.cover)
            : Container(width: 220, height: 124, color: Colors.white10,
                child: const Icon(Icons.movie, size: 48, color: Colors.white54))),
      const SizedBox(width: 20),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(item.name, maxLines: 2, overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800)),
        const SizedBox(height: 6),
        Text('${item.year}  ★ ${item.rating.toStringAsFixed(1)}  ${item.isTv ? 'Series' : 'Movie'}',
          style: const TextStyle(fontSize: 18, color: Colors.white60)),
        if (subtitle != null) ...[const SizedBox(height: 4),
          Text(subtitle!, style: const TextStyle(fontSize: 18, color: Color(0xFFF00012), fontWeight: FontWeight.w700))],
      ])),
      if (onPlay != null) _FocusButton(label: '▶ Play', onPressed: onPlay!),
      if (onPlay == null)
        _FocusButton(label: 'Open', onPressed: () =>
          Navigator.push(context, MaterialPageRoute(builder: (_) => DetailsScreen(item: item)))),
      if (onDelete != null) ...[
        const SizedBox(width: 12),
        _FocusButton(label: 'Delete', filled: false, onPressed: onDelete!),
      ],
    ]),
  );
}

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});
  @override State<HistoryScreen> createState() => _HistoryScreenState();
}
class _HistoryScreenState extends State<HistoryScreen> {
  List<String> _list = [];
  Map<String, int> _pos = {};
  @override void initState() { super.initState(); _load(); }
  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList('tv_watch_history') ?? [];
    final pos = <String, int>{};
    for (final e in list) { final item = TitleItem.decode(e); if (item == null) continue;
      final v = prefs.getString('resume_${item.isTv ? 'tv' : 'movie'}_${item.id}')?.split(':') ?? [];
      if (v.length > 2) pos['${item.isTv}:${item.id}'] = int.tryParse(v[2]) ?? 0; }
    if (mounted) setState(() { _list = list; _pos = pos; });
  }
  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('tv_watch_history', _list);
  }
  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(child: Padding(padding: const EdgeInsets.all(48), child: Column(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Watch History', style: TextStyle(fontSize: 40, fontWeight: FontWeight.w900)),
        const SizedBox(height: 24),
        if (_list.isEmpty) ...[
          const Text('You have not watched anything yet.', style: TextStyle(fontSize: 22, color: Colors.white70)),
          const SizedBox(height: 24),
          _FocusButton(label: 'Back', autofocus: true, onPressed: () => Navigator.pop(context)),
        ],
        Expanded(child: ListView(children: [
          for (var i = 0; i < _list.length; i++)
            _PosterRow(
              item: TitleItem.decode(_list[i]) ?? TitleItem.manual(id: 0, name: _list[i], isTv: false),
              subtitle: () { final it = TitleItem.decode(_list[i]); final sec = it == null ? 0 : (_pos['${it.isTv}:${it.id}'] ?? 0);
                return sec > 30 ? 'Resume from ${sec ~/ 60}m ${sec % 60}s' : null; }(),
              onPlay: () async {
                final item = TitleItem.decode(_list[i]);
                if (item == null || item.id == 0) return;
                final prefs = await SharedPreferences.getInstance();
                final v = prefs.getString('resume_${item.isTv ? 'tv' : 'movie'}_${item.id}')?.split(':') ?? [];
                final season = (v.isNotEmpty ? int.tryParse(v[0]) ?? 1 : 1).clamp(1, 999);
                final episode = (v.length > 1 ? int.tryParse(v[1]) ?? 1 : 1).clamp(1, 9999);
                final startAt = v.length > 2 ? int.tryParse(v[2]) ?? 0 : 0;
                // English Server 1 from the shared servers.json;
                // built-in defaults if the config hides them all.
                var english = TvServerConfigService.current.topServers(
                    hindi: false,
                    tmdbId: item.id,
                    isTv: item.isTv,
                    season: season,
                    episode: episode,
                    count: 1);
                if (english.isEmpty) {
                  english = TvServerConfig.defaults.topServers(
                      hindi: false,
                      tmdbId: item.id,
                      isTv: item.isTv,
                      season: season,
                      episode: episode,
                      count: 1);
                }
                if (english.isEmpty) return;
                final base = english.first.$2;
                final isVidLink =
                    Uri.tryParse(base)?.host == 'vidlink.pro';
                final url = (startAt > 30 && isVidLink)
                    ? '$base${base.contains('?') ? '&' : '?'}startAt=$startAt'
                    : base;
                if (context.mounted) {
                  Navigator.push(context, MaterialPageRoute(builder: (_) => PlayerScreen(
                    url: url, title: item.name, resumeKey: 'resume_${item.isTv ? 'tv' : 'movie'}_${item.id}',
                    season: season, episode: episode, startAt: startAt)));
                }
              },
              onDelete: () { setState(() => _list.removeAt(i)); _save(); },
            ),
        ])),
        if (_list.isNotEmpty) _FocusButton(label: 'Clear All', onPressed: () { setState(() => _list = []); _save(); }),
      ]))),
  );
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _nameCtrl = TextEditingController();
  @override void dispose() { _nameCtrl.dispose(); super.dispose(); }
  @override
  void initState() { super.initState(); _load(); }
  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) setState(() { _nameCtrl.text = prefs.getString('tv_user_name') ?? ''; });
  }
  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(child: Padding(
          padding: const EdgeInsets.all(56),
          child: ListView(children: [
            Row(children: [
              Container(width: 64, height: 64, padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
                child: Image.network('https://raw.githubusercontent.com/waizhussain9955/testing-app/main/streammax_icon_512.png', errorBuilder: (_, __, ___) => const Center(child: Text('S', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w900, color: _red))))),
              const SizedBox(width: 18),
              const Text('Settings', style: TextStyle(fontSize: 40, fontWeight: FontWeight.w800)),
            ]),
            const SizedBox(height: 36),
            const Text('Your Name', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            Row(children: [
              SizedBox(width: 520, child: Focus(
                onKeyEvent: (node, event) {
                  if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.arrowDown) {
                    FocusScope.of(context).nextFocus();
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: TextField(
                autofocus: true,
                controller: _nameCtrl,
                style: const TextStyle(fontSize: 22),
                decoration: InputDecoration(hintText: 'Enter your name', filled: true, fillColor: Colors.white10,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
                  focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(color: Colors.white, width: 3))),
              ))),
              const SizedBox(width: 16),
              _FocusButton(label: 'Save Name', onPressed: () async {
                final name = _nameCtrl.text.trim();
                if (name.isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Please enter your name first')));
                  return;
                }
                final prefs = await SharedPreferences.getInstance();
                await prefs.setString('tv_user_name', name);
                try { await FirebaseAnalytics.instance.setUserProperty(name: 'user_name', value: name); } catch (_) {}
                logTv('set_name', {'user_name': name});
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Name saved')));
                }
              }),
            ]),
            const SizedBox(height: 36),
            const Text('About StreamMax TV', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700)),
            const SizedBox(height: 10),
            const Text('Movies and series in HD, with Hindi dubbed audio. Watch on Android TV and Google TV with your remote.',
                style: TextStyle(fontSize: 20, color: Colors.white70, height: 1.5)),
            const SizedBox(height: 24),
            const Text('Version  v1.0.3', style: TextStyle(fontSize: 22)),
            const SizedBox(height: 36),
          ]),
        )),
      );
}

class AboutScreen extends StatefulWidget {
  const AboutScreen({super.key});
  @override State<AboutScreen> createState() => _AboutScreenState();
}
class _AboutScreenState extends State<AboutScreen> {
  final _scroll = ScrollController();
  @override void dispose() { _scroll.dispose(); super.dispose(); }
  Widget _section(String title, String body) => Padding(
    padding: const EdgeInsets.only(bottom: 28),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800)),
      const SizedBox(height: 10),
      Text(body, style: const TextStyle(fontSize: 20, color: Colors.white70, height: 1.55)),
    ]),
  );
  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(child: Padding(padding: const EdgeInsets.all(56), child: Focus(autofocus: true, onKeyEvent: (node, event) { if ((event is KeyDownEvent || event is KeyRepeatEvent) && _scroll.hasClients && (event.logicalKey == LogicalKeyboardKey.arrowDown || event.logicalKey == LogicalKeyboardKey.arrowUp)) { final d = event.logicalKey == LogicalKeyboardKey.arrowDown ? 260.0 : -260.0; _scroll.animateTo((_scroll.offset + d).clamp(0.0, _scroll.position.maxScrollExtent), duration: const Duration(milliseconds: 300), curve: Curves.easeOut); return KeyEventResult.handled; } return KeyEventResult.ignored; }, child: ListView(controller: _scroll, children: [
      Row(children: [
        Container(width: 72, height: 72, padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
          child: Image.network('https://raw.githubusercontent.com/waizhussain9955/testing-app/main/streammax_icon_512.png', errorBuilder: (_, __, ___) => const Center(child: Text('S', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w900, color: _red))))),
        const SizedBox(width: 18),
        const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('StreamMax TV', style: TextStyle(fontSize: 42, fontWeight: FontWeight.w900)),
          Text('Version 1.0.3', style: TextStyle(fontSize: 20, color: Colors.white60)),
        ]),
      ]),
      const SizedBox(height: 36),
      _section('About', 'Watch movies, series and cartoons in HD on StreamMax TV, with Hindi dubbed audio. Use your remote, save favorites, and resume from where you left off.'),
      _section('Features', 'Movies, Series and Cartoon sections. Top rated and trending rows. Search, Favorites and Watch History with posters. Pick a season and episode, then play. Captions, language and quality from the player menu.'),
      _section('Terms & Conditions', 'StreamMax TV is for personal entertainment only. Content shown in the app comes from third-party servers, and StreamMax does not own that content. An internet connection is required, and quality depends on your internet and TV. Misuse of the app is not allowed. Features may change or be removed at any time.'),
      _section('Privacy Policy', 'Your Favorites, Watch History and resume position are saved only on your TV. We do not sell your personal data. Analytics may collect app usage, device name and the name you enter, to improve the app. Third-party services are used for search and movie data.'),
      _section('Contact', 'If something does not work, reopen the app and check your internet connection. The StreamMax team keeps improving the app for you.'),
    ])))),
  );
}
