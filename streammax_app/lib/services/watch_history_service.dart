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
  });

  /// Identity of an entry: one per movie, or one per season+episode.
  String get key => WatchHistoryService.entryKey(movieId,
      season: season, episode: episode);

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
      mediaType: mediaType,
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
        'mediaType': mediaType,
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
      };

  factory WatchEntry.fromJson(Map<String, dynamic> json) {
    return WatchEntry(
      movieId: (json['movieId'] as num?)?.toInt() ?? 0,
      title: json['title']?.toString() ?? 'Untitled',
      posterUrl: json['posterUrl']?.toString(),
      backdropUrl: json['backdropUrl']?.toString(),
      mediaType: json['mediaType']?.toString() ?? 'movie',
      year: json['year']?.toString() ?? '',
      rating: (json['rating'] as num?)?.toDouble() ?? 0.0,
      season: (json['season'] as num?)?.toInt(),
      episode: (json['episode'] as num?)?.toInt(),
      episodeTitle: json['episodeTitle']?.toString(),
      positionSeconds:
          (json['positionSeconds'] as num?)?.toDouble() ?? 0.0,
      durationSeconds:
          (json['durationSeconds'] as num?)?.toDouble() ?? 0.0,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
      isHindiDubbed: json['isHindiDubbed'] == true,
      originalLanguage: json['originalLanguage']?.toString() ?? 'en',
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

  static String entryKey(int movieId, {int? season, int? episode}) {
    if (season == null && episode == null) return 'm_$movieId';
    return 'm_${movieId}_s${season ?? 1}_e${episode ?? 1}';
  }

  Future<List<WatchEntry>> getAll() async {
    if (_cache != null) return List.of(_cache!);
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw == null || raw.isEmpty) return [];
      final decoded = json.decode(raw);
      if (decoded is! List) return [];
      final entries = <WatchEntry>[];
      for (final item in decoded) {
        if (item is Map) {
          entries.add(
              WatchEntry.fromJson(Map<String, dynamic>.from(item)));
        }
      }
      entries.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      _cache = entries;
      return List.of(entries);
    } catch (e) {
      debugPrint('[WatchHistory] load failed: $e');
      return [];
    }
  }

  Future<WatchEntry?> getEntry(int movieId,
      {int? season, int? episode}) async {
    final key = entryKey(movieId, season: season, episode: episode);
    final all = await getAll();
    for (final entry in all) {
      if (entry.key == key) return entry;
    }
    return null;
  }

  /// Most recent entry for a title, whatever episode it was. Used by the
  /// detail screen's Resume button (TV: resume the last-watched episode).
  Future<WatchEntry?> getLatestForTitle(int movieId) async {
    final all = await getAll();
    for (final entry in all) {
      if (entry.movieId == movieId) return entry;
    }
    return null;
  }

  /// Saves (or updates) progress for [entry]. Finished entries (>95%) and
  /// near-zero positions (<5s, likely accidental opens) are removed
  /// instead of stored.
  Future<void> saveProgress(WatchEntry entry) async {
    try {
      final all = await getAll();
      all.removeWhere((e) => e.key == entry.key);
      if (!entry.isFinished && entry.positionSeconds >= 5) {
        all.insert(0, entry);
      }
      final trimmed =
          all.length > maxEntries ? all.sublist(0, maxEntries) : all;
      await _persist(trimmed);
    } catch (e) {
      debugPrint('[WatchHistory] save failed: $e');
    }
  }

  Future<void> remove(String key) async {
    try {
      if (_cache != null) {
        // Synchronous UI update first, storage write after.
        _cache = _cache!.where((e) => e.key != key).toList();
        revision.value++;
        await _persist(_cache!, notify: false);
        return;
      }
      final all = await getAll();
      all.removeWhere((e) => e.key == key);
      await _persist(all);
    } catch (e) {
      debugPrint('[WatchHistory] remove failed: $e');
    }
  }

  Future<void> clearAll() async {
    _cache = [];
    revision.value++;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_storageKey);
    } catch (e) {
      debugPrint('[WatchHistory] clear failed: $e');
    }
  }

  Future<void> _persist(List<WatchEntry> entries,
      {bool notify = true}) async {
    _cache = List.of(entries);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _storageKey,
      json.encode(entries.map((e) => e.toJson()).toList()),
    );
    if (notify) revision.value++;
  }
}
