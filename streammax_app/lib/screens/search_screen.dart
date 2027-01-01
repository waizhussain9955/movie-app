import 'dart:async';
import 'package:flutter/material.dart';
import '../widgets/ads/publisher_ad_slot.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/movie.dart';
import '../services/api_service.dart';
import '../services/firebase_service.dart';
import '../services/search_query_logic.dart';
import '../utils/nav_guard.dart';
import 'movie_detail_screen.dart';

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  List<Movie> _results = [];
  bool _isSearching = false;
  // Finding 118: no sticky Hindi flag field; Hindi mode is
  // derived from the visible chip or the current query text.
  String _selectedCategory = 'All'; // 'All', 'In Hindi', 'Movies', 'TV Series'
  String _sortBy = 'Relevance'; // 'Relevance', 'Top Rated', 'Newest', 'A-Z'
  Timer? _debounceTimer;
  int _searchSeq = 0;
  // Finding 69: search pagination state.
  String _activeQuery = '';
  int _searchPage = 1;
  int _searchTotalPages = 1;
  bool _isLoadingMore = false;
  // Finding 119: last search failed (offline/server), as
  // opposed to a genuine zero-result answer.
  bool _searchFailed = false;

  // ── Search history (saved on device, most recent first) ──────────
  static const _historyKey = 'search_history';
  List<String> _history = [];
  Future<void> _historyQueue = Future<void>.value(); // Finding 197

  // Finding 242: one failed history op must not poison the
  // queue — every later save/remove/clear used to be skipped
  // forever because the chained future stayed in error.
  Future<void> _enqueueHistory(Future<void> Function() op) {
    final result = _historyQueue.then((_) => op());
    _historyQueue = result.then((_) {}, onError: (_) {});
    return _historyQueue;
  }

  @override
  void initState() {
    super.initState();
    _loadHistory();
    // Finding 69: auto load-more near the bottom of the grid.
    _scrollController.addListener(() {
      if (!_scrollController.hasClients) return;
      final pos = _scrollController.position;
      if (pos.pixels >= pos.maxScrollExtent - 400) {
        _loadMoreSearch();
      }
    });
  }

  Future<void> _loadMoreSearch() async {
    if (_isSearching ||
        _isLoadingMore ||
        _activeQuery.isEmpty ||
        _searchPage >= _searchTotalPages) {
      return;
    }
    final seq = _searchSeq;
    final nextPage = _searchPage + 1;
    setState(() => _isLoadingMore = true);
    // 242: a throw must not leave _isLoadingMore stuck true.
    final res = await ApiService.searchPage(_activeQuery, page: nextPage)
        .catchError((_) => (
              results: <Movie>[],
              page: nextPage,
              totalPages: _searchTotalPages,
              failed: true,
            ));
    if (!mounted) return;
    if (seq != _searchSeq) {
      // A newer search superseded this page load. Do not touch
      // _isLoadingMore: the newer search / its own load-more owns
      // the flag now, clearing it here could allow a duplicate
      // page fetch.
      return;
    }
    if (res.failed && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('More results load nahi hue. Internet check karo.'),
          backgroundColor: Color(0xFFE50914),
          duration: Duration(seconds: 3),
        ),
      );
    }
    setState(() {
      _isLoadingMore = false;
      if (res.results.isEmpty) {
        // Genuine empty page ends pagination; a transient failure
        // keeps Load More available so the user can retry.
        if (!res.failed) _searchTotalPages = _searchPage;
      } else {
        _results = ApiService.dedupeMovies([..._results, ...res.results]);
        _searchPage = nextPage;
        _searchTotalPages = res.totalPages;
      }
    });
  }

  /// Finding 279: soft read. getStringList throws when the
  /// stored value has the wrong type, which used to kill recent
  /// searches forever with no way to clear the bad key. A
  /// wrong-typed value is removed and history starts empty;
  /// null means no stored history yet.
  Future<List<String>?> _readStoredHistory(
      SharedPreferences prefs) async {
    final raw = prefs.get(_historyKey);
    if (raw == null) return null;
    if (raw is List && raw.every((e) => e is String)) {
      return List<String>.from(raw);
    }
    try {
      await prefs.remove(_historyKey);
    } catch (_) {}
    return <String>[];
  }

  Future<void> _loadHistory() {
    return _enqueueHistory(() async {
      final prefs = await SharedPreferences.getInstance();
      final stored = await _readStoredHistory(prefs);
      if (!mounted) return;
      setState(() => _history = stored ?? []);
    });
  }

  Future<void> _saveToHistory(String query) {
    final q = query.trim();
    if (q.length < 2) return Future<void>.value();
    return _enqueueHistory(() async {
      final prefs = await SharedPreferences.getInstance();
      // Fresh stored list, not a stale snapshot.
      final list = List<String>.from(
          (await _readStoredHistory(prefs)) ?? _history)
        ..removeWhere((e) => e.toLowerCase() == q.toLowerCase());
      list.insert(0, q);
      if (list.length > 15) list.removeRange(15, list.length);
      final ok = await prefs.setStringList(_historyKey, list);
      if (ok && mounted) setState(() => _history = list);
    });
  }

  Future<void> _removeFromHistory(String query) {
    return _enqueueHistory(() async {
      final prefs = await SharedPreferences.getInstance();
      final list = List<String>.from(
          (await _readStoredHistory(prefs)) ?? _history)
        ..remove(query);
      final ok = await prefs.setStringList(_historyKey, list);
      if (ok && mounted) setState(() => _history = list);
    });
  }

  Future<void> _clearHistory() {
    return _enqueueHistory(() async {
      final prefs = await SharedPreferences.getInstance();
      final ok = await prefs.remove(_historyKey);
      if (ok && mounted) setState(() => _history = []);
    });
  }

  final List<String> _quickSearches = [
    'Money Heist in Hindi',
    'Game of Thrones in Hindi',
    'Tum Bin',
    'Avengers in Hindi',
    'Breaking Bad in Hindi',
    'Squid Game in Hindi',
    'Fight Club',
    'The Dark Knight',
  ];

  void _onQueryChanged(String query) {
    // Finding 223: pending state immediately, no No-results flash.
    if (query.trim().isNotEmpty && mounted) {
      setState(() => _isSearching = true);
    }
    if (_debounceTimer?.isActive ?? false) _debounceTimer!.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 350), () {
      _executeSearch(query);
    });
  }

  void _executeSearch(String query, {bool saveHistory = false}) async {
    // Finding 117: any explicit search (quick chip, history,
    // submit) cancels a pending typing debounce, so the stale
    // typed query cannot fire afterwards and overwrite these
    // results. (The debounce's own call cancelling its already
    // fired timer is harmless.)
    _debounceTimer?.cancel();
    final seq = ++_searchSeq;
    final raw = query.trim();
    if (raw.isEmpty) {
      setState(() {
        _results = [];
        _isSearching = false;
        _searchFailed = false;
        _activeQuery = '';
        _searchPage = 1;
        _searchTotalPages = 1;
      });
      return;
    }
    if (saveHistory) _saveToHistory(raw);
    FirebaseService().logSearch(raw);

    // 1. SMART QUERY CLEANER FOR "IN HINDI" / "DUBBED"
    // Strips only a TRAILING language phrase ("Money Heist in
    // Hindi") so TMDB finds the actual title. The same word inside
    // a real title ("Hindi Medium") is kept and does not switch
    // the Hindi filter on (finding 60).
    final cleaned = cleanSearchQuery(raw);
    final cleanTitle = cleaned.cleanTitle;
    // Finding 118: query-derived Hindi applies to THIS search
    // only (detail tap re-derives it from the current query
    // text). The persistent flag follows the visible chip
    // alone, so a plain search after a Hindi one no longer
    // silently opens in Hindi mode with no visual cue.
    setState(() {
      _isSearching = true;
      _searchFailed = false;
    });

    var pageRes = await ApiService.searchPage(cleanTitle).catchError(
        (_) => (results: <Movie>[], page: 1, totalPages: 1, failed: true));
    var res = pageRes.results;
    var effectiveQuery = cleanTitle;
    // A newer query (or Clear) superseded this one while it was in
    // flight: never let a slow older result overwrite newer results.
    if (!mounted || seq != _searchSeq) return;
    // Stripped query found nothing: the "language phrase" may have
    // been part of the real title, so retry with the exact query
    // the user typed (finding 60).
    if (res.isEmpty && cleaned.stripped && !pageRes.failed) {
      final rawPage = await ApiService.searchPage(raw).catchError(
          (_) => (results: <Movie>[], page: 1, totalPages: 1, failed: true));
      if (!mounted || seq != _searchSeq) return;
      if (rawPage.results.isNotEmpty) {
        pageRes = rawPage;
        res = rawPage.results;
        effectiveQuery = raw;
      }
    }
    if (mounted) {
      setState(() {
        _results = ApiService.dedupeMovies(res);
        _isSearching = false;
        _searchFailed = pageRes.failed;
        _activeQuery = effectiveQuery;
        _searchPage = 1;
        _searchTotalPages = pageRes.totalPages;
        _isLoadingMore = false;
      });
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
    }
  }

  void _triggerQuickSearch(String term) {
    _controller.text = term;
    _executeSearch(term, saveHistory: true);
  }

  void _selectCategory(String cat) {
    // Filtering is local and instant — no need to re-run the search.
    // Only the Hindi chip changes how the query is interpreted, and
    // even that applies on the next search.
    setState(() {
      _selectedCategory = cat;
    });
  }

  List<Movie> _getFilteredResults() {
    var list = _results;
    if (_selectedCategory == 'In Hindi') {
      list = list
          .where((m) =>
              m.isHindi || m.isHindiDubbed || m.prefersHindiDubByDefault)
          .toList();
    } else if (_selectedCategory == 'Movies') {
      list = list.where((m) => m.mediaType == 'movie').toList();
    } else if (_selectedCategory == 'TV Series') {
      list = list.where((m) => m.mediaType == 'tv').toList();
    } else {
      list = List<Movie>.from(list);
    }
    switch (_sortBy) {
      case 'Top Rated':
        list.sort((a, b) => b.rating.compareTo(a.rating));
        break;
      case 'Newest':
        list.sort((a, b) => b.year.compareTo(a.year));
        break;
      case 'A-Z':
        list.sort((a, b) =>
            a.title.toLowerCase().compareTo(b.title.toLowerCase()));
        break;
    }
    return list;
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final displayResults = _getFilteredResults();

    return Scaffold(
      backgroundColor: const Color(0xFF0A0C10),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0A0C10),
        elevation: 0,
        scrolledUnderElevation: 0,
        titleSpacing: 14,
        title: Container(
          height: 44,
          decoration: BoxDecoration(
            color: const Color(0xFF131720),
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: const Color(0xFF202634), width: 1),
          ),
          child: TextField(
            controller: _controller,
            autofocus: false,
            style: const TextStyle(color: Colors.white, fontSize: 13.5),
            decoration: InputDecoration(
              hintText: 'Search movies, series (e.g. Money Heist in Hindi)...',
              hintStyle: const TextStyle(color: Color(0xFF7E8695), fontSize: 13),
              border: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(vertical: 10),
              prefixIcon: const Icon(Icons.search_rounded, color: Color(0xFFE50914), size: 20),
              suffixIcon: _controller.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.close_rounded, color: Color(0xFF9EA3AE), size: 18),
                      onPressed: () {
                        _searchSeq++;
                        _debounceTimer?.cancel();
                        _controller.clear();
                        setState(() {
                          _results = [];
                          _isSearching = false;
                          _searchFailed = false;
                          _activeQuery = '';
                          _searchPage = 1;
                          _searchTotalPages = 1;
                          _isLoadingMore = false;
                        });
                      },
                    )
                  : null,
            ),
            onChanged: (val) {
              setState(() {});
              _onQueryChanged(val);
            },
            onSubmitted: (val) => _executeSearch(val, saveHistory: true),
          ),
        ),
      ),
      body: Column(
        children: [
          const PublisherAdSlot(placement: 'search'),
          // Filter Chips Row (All, In Hindi / Dubbed, Movies, TV Series)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xFF0A0C10),
              border: Border(bottom: BorderSide(color: Colors.white.withValues(alpha: 0.05))),
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                children: [
                  _buildFilterChip('All', Icons.apps_rounded,
                      count: _results.length),
                  const SizedBox(width: 8),
                  _buildFilterChip('In Hindi', Icons.translate_rounded, isHindiTag: true),
                  const SizedBox(width: 8),
                  _buildFilterChip('Movies', Icons.movie_outlined,
                      count: _results.where((m) => m.mediaType == 'movie').length),
                  const SizedBox(width: 8),
                  _buildFilterChip('TV Series', Icons.tv_rounded,
                      count: _results.where((m) => m.mediaType == 'tv').length),
                ],
              ),
            ),
          ),

          // Sort row + result count (only when there are results)
          if (_results.isNotEmpty && !_isSearching)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: Row(
                children: [
                  Text(
                    '${displayResults.length} results',
                    style: const TextStyle(
                        color: Color(0xFF9EA3AE),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      reverse: true,
                      child: Row(
                        children: [
                          const Icon(Icons.sort_rounded,
                              color: Color(0xFF7E8695), size: 14),
                          const SizedBox(width: 4),
                          ...['Relevance', 'Top Rated', 'Newest', 'A-Z']
                              .map((s) {
                    final selected = _sortBy == s;
                    return Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: GestureDetector(
                        onTap: () => setState(() => _sortBy = s),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 9, vertical: 4),
                          decoration: BoxDecoration(
                            color: selected
                                ? const Color(0xFFE50914)
                                : const Color(0xFF131720),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                                color: selected
                                    ? const Color(0xFFE50914)
                                    : const Color(0xFF202634)),
                          ),
                          child: Text(
                            s,
                            style: TextStyle(
                              color: selected
                                  ? Colors.white
                                  : const Color(0xFF9EA3AE),
                              fontSize: 10.5,
                              fontWeight: selected
                                  ? FontWeight.bold
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    );
                              }),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),

          // Quick Search Suggestions
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                children: _quickSearches.map((term) {
                  return Padding(
                    padding: const EdgeInsets.only(right: 6.0),
                    child: GestureDetector(
                      onTap: () => _triggerQuickSearch(term),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: const Color(0xFF131720),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: const Color(0xFF202634)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.trending_up_rounded, color: Color(0xFFE50914), size: 13),
                            const SizedBox(width: 4),
                            Text(
                              term,
                              style: const TextStyle(color: Color(0xFFC5CAD4), fontSize: 11, fontWeight: FontWeight.w500),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),

          // Search Results Grid
          Expanded(
            child: _isSearching
                ? const Center(child: CircularProgressIndicator(color: Color(0xFFE50914), strokeWidth: 3))
                : displayResults.isEmpty
                    ? (_controller.text.isEmpty && _history.isNotEmpty)
                        ? _buildHistory()
                        : Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(16),
                              decoration: const BoxDecoration(
                                color: Color(0xFF131720),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                  _searchFailed
                                      ? Icons.wifi_off_rounded
                                      : Icons.search_rounded,
                                  size: 48,
                                  color: const Color(0xFF7E8695)),
                            ),
                            const SizedBox(height: 14),
                            Text(
                              // Finding 119: offline/failure is
                              // not "No results found".
                              _searchFailed
                                  ? 'Search nahi ho saka. Internet check karke dobara try karo.'
                                  : _controller.text.isEmpty
                                      ? 'Type to search over 50,000+ movies & TV shows'
                                      : (_selectedCategory != 'All' &&
                                              _results.isNotEmpty)
                                          ? '$_selectedCategory mein result nahi, lekin All mein ${_results.length} results hain'
                                          : 'No results found for "${_controller.text}"',
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 13.5, fontWeight: FontWeight.w500),
                            ),
                            if (!_searchFailed &&
                                _selectedCategory != 'All' &&
                                _results.isNotEmpty) ...[
                              const SizedBox(height: 14),
                              ElevatedButton(
                                onPressed: () => setState(
                                    () => _selectedCategory = 'All'),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFFE50914),
                                  foregroundColor: Colors.white,
                                ),
                                child: const Text('Show All'),
                              ),
                            ],
                            if (_searchFailed) ...[
                              const SizedBox(height: 14),
                              ElevatedButton.icon(
                                onPressed: () =>
                                    _executeSearch(_controller.text),
                                icon: const Icon(Icons.refresh_rounded,
                                    size: 18),
                                label: const Text('Retry'),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFFE50914),
                                  foregroundColor: Colors.white,
                                  shape: RoundedRectangleBorder(
                                      borderRadius:
                                          BorderRadius.circular(10)),
                                ),
                              ),
                            ],
                          ],
                        ),
                      )
                    : GridView.builder(
                        controller: _scrollController,
                        physics: const BouncingScrollPhysics(),
                        padding: const EdgeInsets.all(12),
                        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          childAspectRatio: 0.58,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 10,
                        ),
                        itemCount: displayResults.length,
                        itemBuilder: (context, idx) {
                          final movie = displayResults[idx];
                          final isTv = movie.mediaType == 'tv';
                          final showHindiTag = movie.isHindi || movie.isHindiDubbed;

                          return GestureDetector(
                            onTap: () {
                              _saveToHistory(_controller.text);
                              NavGuard.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => MovieDetailScreen(
                                    movie: movie,
                                    // Finding 118: Hindi mode
                                    // from the chip or THIS
                                    // query's trailing phrase,
                                    // never a sticky flag.
                                    initialHindiAudio:
                                        _selectedCategory == 'In Hindi' ||
                                            cleanSearchQuery(
                                                    _controller.text)
                                                .targetedHindi ||
                                            movie.isHindi ||
                                            movie.isHindiDubbed,
                                  ),
                                ),
                              );
                            },
                            child: Container(
                              decoration: BoxDecoration(
                                color: const Color(0xFF131720),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: const Color(0xFF202634), width: 1),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.35),
                                    blurRadius: 4,
                                    offset: const Offset(0, 2),
                                  ),
                                ],
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  if (movie.posterUrl != null)
                                    CachedNetworkImage(
                                      imageUrl: tmdbResizedUrl(
                                          movie.posterUrl!, 'w342'),
                                      memCacheWidth: 342,
                                      fit: BoxFit.cover,
                                      placeholder: (_, _) => Container(color: const Color(0xFF131720)),
                                      errorWidget: (_, _, _) => Container(
                                        color: const Color(0xFF131720),
                                        child: Center(
                                          child: Text(
                                            movie.title,
                                            textAlign: TextAlign.center,
                                            style: const TextStyle(fontSize: 10, color: Color(0xFF9EA3AE)),
                                          ),
                                        ),
                                      ),
                                    )
                                  else
                                    Container(
                                      color: const Color(0xFF131720),
                                      padding: const EdgeInsets.all(4),
                                      child: Center(
                                        child: Text(
                                          movie.title,
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(fontSize: 11, color: Colors.white),
                                        ),
                                      ),
                                    ),
                                  // Type badge (TV vs Movie)
                                  Positioned(
                                    top: 5,
                                    left: 5,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFE50914),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        isTv ? 'SERIES' : 'MOVIE',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 8,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  ),
                                  // Rating badge
                                  Positioned(
                                    top: 5,
                                    right: 5,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: Colors.black.withValues(alpha: 0.82),
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(color: Colors.white12, width: 0.5),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(Icons.star_rounded, color: Color(0xFFFFB800), size: 10),
                                          const SizedBox(width: 2),
                                          Text(
                                            movie.rating > 0 ? movie.rating.toStringAsFixed(1) : 'N/A',
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 9,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  // Bottom Title Gradient
                                  Positioned(
                                    bottom: 0,
                                    left: 0,
                                    right: 0,
                                    child: Container(
                                      padding: const EdgeInsets.fromLTRB(6, 16, 6, 6),
                                      decoration: BoxDecoration(
                                        gradient: LinearGradient(
                                          begin: Alignment.topCenter,
                                          end: Alignment.bottomCenter,
                                          colors: [
                                            Colors.transparent,
                                            Colors.black.withValues(alpha: 0.75),
                                            Colors.black.withValues(alpha: 0.98),
                                          ],
                                        ),
                                      ),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          if (showHindiTag) ...[
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                                              margin: const EdgeInsets.only(bottom: 2),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFF1F9D55).withValues(alpha: 0.25),
                                                borderRadius: BorderRadius.circular(3),
                                                border: Border.all(color: const Color(0xFF1F9D55), width: 0.5),
                                              ),
                                              child: const Text(
                                                'HINDI',
                                                style: TextStyle(
                                                  color: Color(0xFF34C759),
                                                  fontSize: 7.5,
                                                  fontWeight: FontWeight.w900,
                                                ),
                                              ),
                                            ),
                                          ],
                                          Text(
                                            movie.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                          const SizedBox(height: 1),
                                          Text(
                                            movie.year.isNotEmpty ? movie.year : '—',
                                            style: const TextStyle(
                                              color: Color(0xFF9EA3AE),
                                              fontSize: 9,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
          ),
          // Finding 69: explicit load-more (scrolling near the
          // bottom also triggers it) while more pages exist.
          if (_results.isNotEmpty && _searchPage < _searchTotalPages)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
              child: OutlinedButton(
                onPressed: _isLoadingMore ? null : _loadMoreSearch,
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Color(0xFF202634)),
                  backgroundColor: const Color(0xFF131720),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                child: _isLoadingMore
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Color(0xFFE50914)),
                      )
                    : const Text('Load more results'),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildHistory() {
    return ListView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 20),
      children: [
        Row(
          children: [
            const Icon(Icons.history_rounded,
                color: Color(0xFFE50914), size: 16),
            const SizedBox(width: 6),
            const Text(
              'Recent Searches',
              style: TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.bold),
            ),
            const Spacer(),
            GestureDetector(
              onTap: _clearHistory,
              child: const Text(
                'Clear all',
                style: TextStyle(
                    color: Color(0xFFE50914),
                    fontSize: 12,
                    fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ..._history.map((term) => Container(
              margin: const EdgeInsets.only(bottom: 6),
              decoration: BoxDecoration(
                color: const Color(0xFF131720),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFF202634)),
              ),
              child: ListTile(
                dense: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
                leading: const Icon(Icons.history_rounded,
                    color: Color(0xFF7E8695), size: 18),
                title: Text(
                  term,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: Color(0xFFC5CAD4),
                      fontSize: 13,
                      fontWeight: FontWeight.w500),
                ),
                trailing: IconButton(
                  icon: const Icon(Icons.close_rounded,
                      color: Color(0xFF7E8695), size: 16),
                  onPressed: () => _removeFromHistory(term),
                ),
                onTap: () => _triggerQuickSearch(term),
              ),
            )),
      ],
    );
  }

  Widget _buildFilterChip(String label, IconData icon,
      {bool isHindiTag = false, int? count}) {
    final isSelected = _selectedCategory == label;
    return GestureDetector(
      onTap: () => _selectCategory(label),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFFE50914) : const Color(0xFF131720),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: isSelected
                ? const Color(0xFFE50914)
                : (isHindiTag ? const Color(0xFF1F9D55).withValues(alpha: 0.5) : const Color(0xFF202634)),
            width: 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 13,
              color: isSelected
                  ? Colors.white
                  : (isHindiTag ? const Color(0xFF34C759) : const Color(0xFF9EA3AE)),
            ),
            const SizedBox(width: 5),
            Text(
              isHindiTag
                  ? 'In Hindi'
                  : (count != null && _results.isNotEmpty
                      ? '$label ($count)'
                      : label),
              style: TextStyle(
                color: isSelected ? Colors.white : const Color(0xFF9EA3AE),
                fontSize: 11.5,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
