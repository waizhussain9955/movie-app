import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/movie.dart';

/// One saved watch-progress entry (a movie, or one episode of a series).
///
/// Stored locally only (SharedPreferences) — no server/account involved, so
/// resume + history work offline and survive the app being closed.
class WatchEntry {
  final int movieId;
  final String title;
  final String? posterUrl;
  final String? backdropUrl;
  final String mediaType; // 'movie' or 'tv'
  final String year;
  final double rating;
  final int? season;
  final int? episode;
  final String? episodeTitle;
  final double positionSeconds;
  final double durationSeconds;
  final int updatedAt; // epoch milliseconds

  /// Preserved so reopening from Continue Watching / Watch History keeps
  /// the Hindi-audio default for dubbed titles (see Movie.isHindiDubbed).
  final bool isHindiDubbed;
  final String originalLanguage;

  /// Finding 101: the audio language the user actually selected in
  /// the player (true = Hindi, false = English/original). Null on
  /// entries saved before this field existed, so the detail screen
  /// can fall back to the title default instead of guessing.
  final bool? isHindiAudio;

  /// Abdul 2026-12-31: server (servers.json configId) that was
  /// actually playing last time, so Resume reopens on that same
  /// server instead of whatever ranks first today. Null on
  /// entries saved before this field existed.
  final String? lastServerConfigId;

  /// Consecutive resume attempts on [lastServerConfigId] that
  /// never reached playback (timed out, failed, or the user
  /// backed out). First resume gets 20s, the next one 10s,
  /// then the player auto-changes server. Reset to 0 whenever
  /// playback actually starts and progress is saved.
  final int lastServerResumeFails;

  const WatchEntry({
    required this.movieId,
    required this.title,
    this.posterUrl,
    this.backdropUrl,
    this.mediaType = 'movie',
    this.year = '',
    this.rating = 0.0,
    this.season,
    this.episode,
    this.episodeTitle,
    required this.positionSeconds,
    required this.durationSeconds,
    required this.updatedAt,
    this.isHindiDubbed = false,
    this.originalLanguage = 'en',
    this.isHindiAudio,
    this.lastServerConfigId,
    this.lastServerResumeFails = 0,
  });

  /// Identity of an entry: one per movie, or one per season+episode.
  String get key => WatchHistoryService.entryKey(movieId,
      mediaType: mediaType, season: season, episode: episode);

  /// 0.0–1.0 watched fraction (0 when duration is unknown).
  double get progress {
    if (durationSeconds <= 0) return 0.0;
    return (positionSeconds / durationSeconds).clamp(0.0, 1.0);
  }

  bool get isFinished => durationSeconds > 0 && progress > 0.95;

  double get remainingSeconds {
    final left = durationSeconds - positionSeconds;
    return left > 0 ? left : 0.0;
  }

  /// Short label like "S1 E2" for episodes, empty for movies.
  String get episodeLabel {
    if (season == null && episode == null) return '';
    final s = season ?? 1;
    final e = episode ?? 1;
    return 'S$s E$e';
  }

  WatchEntry copyWith({
    double? positionSeconds,
    double? durationSeconds,
    int? updatedAt,
    String? episodeTitle,
    bool? isHindiDubbed,
    String? originalLanguage,
    bool? isHindiAudio,
    String? lastServerConfigId,
    int? lastServerResumeFails,
  }) {
    return WatchEntry(
      movieId: movieId,
      title: title,
      posterUrl: posterUrl,
      backdropUrl: backdropUrl,
      mediaType: mediaType,
      year: year,
      rating: rating,
      season: season,
      episode: episode,
      episodeTitle: episodeTitle ?? this.episodeTitle,
      positionSeconds: positionSeconds ?? this.positionSeconds,
      durationSeconds: durationSeconds ?? this.durationSeconds,
      updatedAt: updatedAt ?? this.updatedAt,
      isHindiDubbed: isHindiDubbed ?? this.isHindiDubbed,
      originalLanguage: originalLanguage ?? this.originalLanguage,
      isHindiAudio: isHindiAudio ?? this.isHindiAudio,
      lastServerConfigId: lastServerConfigId ?? this.lastServerConfigId,
      lastServerResumeFails:
          lastServerResumeFails ?? this.lastServerResumeFails,
    );
  }

  /// Rebuilds a [Movie] for navigation. Servers are intentionally empty:
  /// MovieDetailScreen resolves servers itself, exactly like opening the
  /// title from Home/Search. Hindi-dubbed / original-language flags are
  /// carried through so the Hindi-audio default survives the round trip.
  Movie toMovie() {
    return Movie(
      id: movieId,
      title: title,
      posterUrl: posterUrl,
      backdropUrl: backdropUrl,
      rating: rating,
      year: year,
      mediaType: WatchHistoryService.normalizeMediaType(mediaType),
      servers: const [],
      originalLanguage: originalLanguage,
      isHindiDubbed: isHindiDubbed,
    );
  }

  Map<String, dynamic> toJson() => {
        'movieId': movieId,
        'title': title,
        'posterUrl': posterUrl,
        'backdropUrl': backdropUrl,
        'mediaType': WatchHistoryService.normalizeMediaType(mediaType),
        'year': year,
        'rating': rating,
        'season': season,
        'episode': episode,
        'episodeTitle': episodeTitle,
        'positionSeconds': positionSeconds,
        'durationSeconds': durationSeconds,
        'updatedAt': updatedAt,
        'isHindiDubbed': isHindiDubbed,
        'originalLanguage': originalLanguage,
        'isHindiAudio': isHindiAudio,
        'lastServerConfigId': lastServerConfigId,
        'lastServerResumeFails': lastServerResumeFails,
      };

  static double _softDouble(Object? v) =>
      v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '') ?? 0.0;
  static int _softInt(Object? v) =>
      v is num ? v.toInt() : int.tryParse(v?.toString() ?? '') ?? 0;
  static int? _softIntOrNull(Object? v) =>
      v == null ? null : (v is num ? v.toInt() : int.tryParse(v.toString()));

  factory WatchEntry.fromJson(Map<String, dynamic> json) {
    return WatchEntry(
      movieId: _softInt(json['movieId']),
      title: json['title']?.toString() ?? 'Untitled',
      posterUrl: json['posterUrl']?.toString(),
      backdropUrl: json['backdropUrl']?.toString(),
      mediaType: WatchHistoryService.normalizeMediaType(
          json['mediaType']?.toString()),
      year: json['year']?.toString() ?? '',
      // 241: clamp stored values; corrupt numbers must not
      // produce NaN progress or impossible resume points.
      rating: _softDouble(json['rating']).isFinite
          ? _softDouble(json['rating']).clamp(0.0, 10.0)
          : 0.0,
      season: () {
        final s = _softIntOrNull(json['season']);
        return (s != null && s > 0) ? s : null;
      }(),
      episode: () {
        final e = _softIntOrNull(json['episode']);
        return (e != null && e > 0) ? e : null;
      }(),
      episodeTitle: json['episodeTitle']?.toString(),
      positionSeconds: _softDouble(json['positionSeconds']).isFinite
          ? _softDouble(json['positionSeconds']).clamp(0.0, 86400.0)
          : 0.0,
      durationSeconds: _softDouble(json['durationSeconds']).isFinite
          ? _softDouble(json['durationSeconds']).clamp(0.0, 86400.0)
          : 0.0,
      updatedAt: _softInt(json['updatedAt']).clamp(0, 4102444800000),
      isHindiDubbed: json['isHindiDubbed'] == true,
      originalLanguage: json['originalLanguage']?.toString() ?? 'en',
      isHindiAudio:
          json['isHindiAudio'] is bool ? json['isHindiAudio'] as bool : null,
      lastServerConfigId: () {
        final v = json['lastServerConfigId']?.toString().trim();
        return (v == null || v.isEmpty) ? null : v;
      }(),
      lastServerResumeFails:
          _softInt(json['lastServerResumeFails']).clamp(0, 99),
    );
  }
}

/// Local watch history + resume positions.
///
/// Entries are kept most-recent-first, capped at [maxEntries]. An entry
/// watched past 95% is treated as finished and dropped, so it disappears
/// from Continue Watching instead of resuming at the credits.
class WatchHistoryService {
  static final WatchHistoryService _instance =
      WatchHistoryService._internal();
  factory WatchHistoryService() => _instance;
  WatchHistoryService._internal();

  static const String _storageKey = 'watch_history_v1';
  static const int maxEntries = 50;

  /// Increments whenever history changes; UI listens to refresh itself.
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// In-memory copy, loaded on first [getAll]. Lets [remove]/[clearAll]
  /// update the UI synchronously (e.g. Dismissible in Profile) instead
  /// of after an async storage round-trip.
  List<WatchEntry>? _cache;
  Future<List<WatchEntry>>? _loadFuture; // 241 single-flight load
  int _loadGeneration = 0; // bumped by clearAll vs in-flight load

  // Finding 172: a load failure is not an empty history.
  bool _loadFailed = false;

  /// Finding 278: UI must be able to tell corrupt/unreadable
  /// history apart from a genuinely empty one, so it can offer
  /// a reset instead of "Nothing watched yet" forever.
  bool get loadFailed => _loadFailed && _cache == null;

  /// Cached [getAll] future for FutureBuilders (finding 65): creating
  /// a fresh future in build() restarted the builder on every rebuild
  /// of Home/Profile. Refreshed only when [revision] moves.
  Future<List<WatchEntry>>? _allFuture;
  int _allFutureRevision = -1;

  Future<List<WatchEntry>> getAllFuture() {
    if (_allFuture == null || _allFutureRevision != revision.value) {
      _allFutureRevision = revision.value;
      final future = getAll();
      _allFuture = future;
      // A failed load (cache still null) must not stick as an empty
      // history until the next revision bump: drop the cached future
      // so the next build retries.
      future.then((_) {
        if (_cache == null && identical(_allFuture, future)) {
          _allFuture = null;
          _allFutureRevision = -1;
        }
      });
    }
    return _allFuture!;
  }

  /// Serializes every history mutation. Without this, a fire-and-forget
  /// progress save started before Clear All could land afterwards and
  /// resurrect cleared history (or overwrite a newer position).
  Future<void> _mutationQueue = Future<void>.value();

  /// Finding 128: keys removed optimistically; a progress save
  /// queued before the removal must not resurrect the entry.
  final Set<String> _removedKeys = {};

  Future<T> _serialized<T>(Future<T> Function() op) {
    final result = _mutationQueue.then((_) => op());
    _mutationQueue = result.then((_) {}, onError: (_) {});
    return result;
  }

  /// Identity includes mediaType: TMDB movie and TV IDs are separate
  /// namespaces, so the same numeric ID can be two different titles.
  // Finding 176: one normalization for every identity path.
  static String normalizeMediaType(String? raw) {
    final v = (raw ?? '').trim().toLowerCase();
    return (v == 'tv' || v == 'series' || v == 'show') ? 'tv' : 'movie';
  }

  static String entryKey(int movieId,
      {String mediaType = 'movie', int? season, int? episode}) {
    final type = normalizeMediaType(mediaType);
    if (season == null && episode == null) return '${type}_$movieId';
    return '${type}_${movieId}_s${season ?? 1}_e${episode ?? 1}';
  }

  Future<List<WatchEntry>> getAll() {
    if (_cache != null) return Future.value(List.of(_cache!));
    return _loadFuture ??= _loadAll().whenComplete(() {
      _loadFuture = null;
    });
  }

  Future<List<WatchEntry>> _loadAll() async {
    final generation = _loadGeneration;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw == null || raw.isEmpty) {
        if (generation == _loadGeneration) {
          _cache = [];
          _loadFailed = false;
        }
        return _cache == null ? [] : List.of(_cache!);
      }
      final decoded = json.decode(raw);
      if (decoded is! List) {
        // Quarantine corrupt top-level data instead of overwriting.
        try {
          await prefs.setString('${_storageKey}_corrupt_backup', raw);
        } catch (_) {}
        _loadFailed = true;
        return [];
      }
      final entries = <WatchEntry>[];
      for (final item in decoded) {
        if (item is Map) {
          // One corrupt/legacy entry must not wipe the whole history.
          try {
            entries.add(
                WatchEntry.fromJson(Map<String, dynamic>.from(item)));
          } catch (_) {}
        }
      }
      entries.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      // Finding 177: duplicate keys crash Dismissible lists.
      final seenKeys = <String>{};
      entries.retainWhere((e) => seenKeys.add(e.key));
      // 241: a clearAll during this load wins; stale disk state
      // must not resurrect cleared history into the cache.
      if (generation != _loadGeneration) {
        return _cache == null ? [] : List.of(_cache!);
      }
      _cache = entries;
      _loadFailed = false;
      return List.of(entries);
    } catch (e) {
      debugPrint('[WatchHistory] load failed: $e');
      _loadFailed = true;
      return [];
    }
  }

  Future<WatchEntry?> getEntry(int movieId,
      {String? mediaType, int? season, int? episode}) async {
    final key = entryKey(movieId,
        mediaType: mediaType ?? 'movie', season: season, episode: episode);
    final all = await getAll();
    for (final entry in all) {
      if (entry.key == key) return entry;
    }
    return null;
  }

  /// Most recent entry for a title, whatever episode it was. Used by the
  /// detail screen's Resume button (TV: resume the last-watched episode).
  Future<WatchEntry?> getLatestForTitle(int movieId,
      {String? mediaType}) async {
    final all = await getAll();
    for (final entry in all) {
      if (entry.movieId == movieId &&
          (mediaType == null ||
              normalizeMediaType(entry.mediaType) ==
                  normalizeMediaType(mediaType))) {
        return entry;
      }
    }
    return null;
  }

  /// Saves (or updates) progress for [entry]. Finished entries (>95%) and
  /// near-zero positions (<5s, likely accidental opens) are removed
  /// instead of stored.
  /// Finding 172: true when storage state is known-good enough
  /// to overwrite. Retries one load after a failure.
  Future<bool> _ensureLoaded() async {
    if (_cache != null) return true;
    await getAll();
    return !_loadFailed;
  }

  Future<void> saveProgress(WatchEntry entry) {
    return _serialized(() async {
    try {
      // A corrupt progress report (NaN/infinite/negative, bad id)
      // must never delete the existing resume entry.
      if (entry.movieId <= 0 ||
          !entry.positionSeconds.isFinite ||
          !entry.durationSeconds.isFinite ||
          entry.positionSeconds < 0 ||
          entry.durationSeconds < 0) {
        return;
      }
      if (!await _ensureLoaded()) return;
      if (_removedKeys.contains(entry.key)) return;
      final all = await getAll();
      // 241: a stale progress report (older updatedAt than the
      // stored entry) must not rewind the resume point.
      final existing =
          all.where((e) => e.key == entry.key).firstOrNull;
      if (existing != null && entry.updatedAt < existing.updatedAt) {
        return;
      }
      all.removeWhere((e) => e.key == entry.key);
      if (entry.isFinished && entry.mediaType == 'tv') {
        // Finding 102: finishing an episode must not resurrect an
        // older unfinished episode as the Resume point. Drop this
        // title's entries at or before the finished episode; a
        // later episode the user already started stays resumable.
        final finishedSeason = entry.season ?? 1;
        final finishedEpisode = entry.episode ?? 1;
        all.removeWhere((e) {
          if (e.movieId != entry.movieId || e.mediaType != 'tv') {
            return false;
          }
          final s = e.season ?? 1;
          final ep = e.episode ?? 1;
          return s < finishedSeason ||
              (s == finishedSeason && ep <= finishedEpisode);
        });
      }
      if (!entry.isFinished && entry.positionSeconds >= 5) {
        all.insert(0, entry);
      }
      all.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      final trimmed =
          all.length > maxEntries ? all.sublist(0, maxEntries) : all;
      await _persist(trimmed);
    } catch (e) {
      debugPrint('[WatchHistory] save failed: $e');
    }
    });
  }

  /// Abdul 2026-12-31: a resume attempt on the last-played
  /// server never reached playback (timeout/failure, or the
  /// user backed out). Bump its fail streak in place; position
  /// and updatedAt stay exactly as they were, so Continue
  /// Watching order does not jump. No-op when the entry is
  /// gone or its last server has already changed.
  Future<void> recordLastServerResumeFailure({
    required int movieId,
    required String mediaType,
    int? season,
    int? episode,
    required String serverConfigId,
  }) {
    return _serialized(() async {
      try {
        if (!await _ensureLoaded()) return;
        final key = entryKey(movieId,
            mediaType: mediaType, season: season, episode: episode);
        if (_removedKeys.contains(key)) return;
        final all = await getAll();
        final idx = all.indexWhere((e) => e.key == key);
        if (idx < 0) return;
        final entry = all[idx];
        if (entry.lastServerConfigId != serverConfigId) return;
        all[idx] = entry.copyWith(
          lastServerResumeFails:
              (entry.lastServerResumeFails + 1).clamp(0, 99),
        );
        await _persist(all);
      } catch (e) {
        debugPrint('[WatchHistory] resume-fail save failed: $e');
      }
    });
  }

  Future<void> remove(String key) {
    // Finding 128: optimistic synchronous removal (Dismissible
    // needs the item gone this frame) even when a progress save
    // is queued ahead of persistence.
    _removedKeys.add(key);
    if (_cache != null && _cache!.any((e) => e.key == key)) {
      _cache = _cache!.where((e) => e.key != key).toList();
      revision.value++;
    }
    return _serialized(() async {
    try {
      if (!await _ensureLoaded()) return;
      final all = await getAll();
      final kept = all.where((e) => e.key != key).toList();
      if (kept.length != all.length) {
        await _persist(kept, notify: false);
      } else if (_cache != null) {
        await _persist(_cache!, notify: false);
      }
    } catch (e) {
      debugPrint('[WatchHistory] remove failed: $e');
    } finally {
      _removedKeys.remove(key);
    }
    });
  }

  /// Finding 102: removes every entry for one title (all
  /// episodes). Start Over uses this so an older episode entry
  /// can never come back as Resume after S1E1 is restarted or
  /// finished.
  Future<void> removeAllForTitle(int movieId, {String? mediaType}) {
    return _serialized(() async {
      try {
        if (!await _ensureLoaded()) return; // 241 corrupt != empty
        final all = await getAll();
        final kept = all
            .where((e) =>
                e.movieId != movieId ||
                (mediaType != null &&
                    normalizeMediaType(e.mediaType) !=
                        normalizeMediaType(mediaType)))
            .toList();
        if (kept.length == all.length) return; // nothing changed
        await _persist(kept);
      } catch (e) {
        debugPrint('[WatchHistory] removeAllForTitle failed: $e');
      }
    });
  }

  /// Finding 110: puts a removed entry back (Undo). No-op when
  /// an entry with the same key already exists (e.g. the title
  /// was watched again in the meantime).
  Future<void> restore(WatchEntry entry) {
    return _serialized(() async {
      try {
        // 241: restoring into an unloadable history would persist
        // a one-entry list over the real stored history.
        if (!await _ensureLoaded()) return;
        if (entry.movieId <= 0 ||
            !entry.positionSeconds.isFinite ||
            !entry.durationSeconds.isFinite) {
          return;
        }
        final all = await getAll();
        if (all.any((e) => e.key == entry.key)) return;
        all.add(entry);
        all.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        final trimmed =
            all.length > maxEntries ? all.sublist(0, maxEntries) : all;
        await _persist(trimmed);
      } catch (e) {
        debugPrint('[WatchHistory] restore failed: $e');
      }
    });
  }

  /// Finding 278: recovery from corrupt stored history.
  /// Removes the unreadable value AND its quarantine backup,
  /// then starts from a known-empty history. Returns false
  /// (and stays load-failed) when storage refuses, so the UI
  /// never claims recovery that did not happen.
  Future<bool> resetCorruptHistory() {
    return _serialized(() async {
      _loadGeneration++;
      try {
        final prefs = await SharedPreferences.getInstance();
        final removedMain = await prefs.remove(_storageKey);
        final removedBackup =
            await prefs.remove('${_storageKey}_corrupt_backup');
        if (!removedMain || !removedBackup) return false;
      } catch (e) {
        debugPrint('[WatchHistory] reset failed: $e');
        return false;
      }
      _cache = [];
      _loadFailed = false;
      _removedKeys.clear();
      revision.value++;
      return true;
    });
  }

  Future<void> clearAll() {
    return _serialized(() async {
      _loadGeneration++; // 241 invalidate any in-flight load
      final previous = _cache;
      final wasEmpty = previous != null && previous.isEmpty;
      _cache = [];
      if (!wasEmpty) revision.value++;
      var ok = false;
      try {
        final prefs = await SharedPreferences.getInstance();
        ok = await prefs.remove(_storageKey);
        // Finding 278: the quarantine backup must not outlive
        // a clear, and a successful clear also ends load-failed.
        final backupOk =
            await prefs.remove('${_storageKey}_corrupt_backup');
        ok = ok && backupOk;
      } catch (e) {
        debugPrint('[WatchHistory] clear failed: $e');
      }
      if (ok) _loadFailed = false;
      if (!ok) {
        // Storage still holds the history: roll the cache back so
        // UI and disk do not diverge (cleared items would silently
        // resurrect on next launch).
        _cache = previous;
        revision.value++;
      }
    });
  }

  /// Visible-state signature (updatedAt excluded): a force-save at the
  /// same position changes only the timestamp and must not rebuild
  /// Home/Profile (finding 65).
  String _visibleSignature(List<WatchEntry> entries) => json.encode(entries
      .map((e) => e.toJson()..remove('updatedAt'))
      .toList());

  Future<void> _persist(List<WatchEntry> entries,
      {bool notify = true}) async {
    final previous = _cache;
    if (previous != null &&
        _visibleSignature(previous) == _visibleSignature(entries)) {
      _cache = List.of(entries);
      return; // no real change: no storage churn, no revision bump
    }
    _cache = List.of(entries);
    final encoded =
        json.encode(entries.map((e) => e.toJson()).toList());
    bool ok;
    try {
      final prefs = await SharedPreferences.getInstance();
      ok = await prefs.setString(_storageKey, encoded);
      if (!ok) {
        // Finding 174: one retry, then roll cache back so UI and
        // storage do not silently diverge.
        ok = await prefs.setString(_storageKey, encoded);
      }
    } catch (_) {
      ok = false;
    }
    if (!ok) {
      // 241: roll cache back on any persist failure/exception.
      _cache = previous;
      revision.value++;
      return;
    }
    if (notify) revision.value++;
  }
}
