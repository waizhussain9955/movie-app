import 'package:flutter_test/flutter_test.dart';
import 'package:streammax_app/services/watch_history_service.dart';

void main() {
  group('WatchEntry', () {
    WatchEntry entry({
      int movieId = 550,
      String mediaType = 'movie',
      int? season,
      int? episode,
      double position = 2530,
      double duration = 5400,
      bool isHindiDubbed = false,
      String originalLanguage = 'en',
    }) {
      return WatchEntry(
        movieId: movieId,
        title: 'Test Title',
        posterUrl: 'https://image.tmdb.org/t/p/w500/p.jpg',
        backdropUrl: 'https://image.tmdb.org/t/p/original/b.jpg',
        mediaType: mediaType,
        year: '2024',
        rating: 8.1,
        season: season,
        episode: episode,
        positionSeconds: position,
        durationSeconds: duration,
        updatedAt: 1700000000000,
        isHindiDubbed: isHindiDubbed,
        originalLanguage: originalLanguage,
      );
    }

    test('progress is position/duration clamped to 0..1', () {
      expect(entry(position: 2700, duration: 5400).progress, 0.5);
      expect(entry(position: 0, duration: 5400).progress, 0.0);
      expect(entry(position: 9999, duration: 5400).progress, 1.0);
      expect(entry(position: 100, duration: 0).progress, 0.0);
    });

    test('isFinished only past 95% with a known duration', () {
      expect(entry(position: 5300, duration: 5400).isFinished, isTrue);
      expect(entry(position: 5000, duration: 5400).isFinished, isFalse);
      expect(entry(position: 5300, duration: 0).isFinished, isFalse);
    });

    test('remainingSeconds never goes negative', () {
      expect(entry(position: 2530, duration: 5400).remainingSeconds, 2870);
      expect(entry(position: 6000, duration: 5400).remainingSeconds, 0.0);
    });

    test('episodeLabel is empty for movies, S/E for episodes', () {
      expect(entry().episodeLabel, '');
      expect(
        entry(mediaType: 'tv', season: 1, episode: 2).episodeLabel,
        'S1 E2',
      );
      expect(entry(mediaType: 'tv', episode: 3).episodeLabel, 'S1 E3');
    });

    test('key is one per movie, one per season+episode', () {
      expect(entry().key, 'm_550');
      expect(entry(mediaType: 'tv', season: 2, episode: 5).key, 'm_550_s2_e5');
      expect(WatchHistoryService.entryKey(550), 'm_550');
      expect(
        WatchHistoryService.entryKey(550, season: 1, episode: 1),
        'm_550_s1_e1',
      );
    });

    test('JSON round-trip preserves every field incl. Hindi-dub flags', () {
      final original = entry(
        mediaType: 'tv',
        season: 1,
        episode: 2,
        isHindiDubbed: true,
        originalLanguage: 'en',
      );
      final restored = WatchEntry.fromJson(original.toJson());

      expect(restored.movieId, original.movieId);
      expect(restored.title, original.title);
      expect(restored.posterUrl, original.posterUrl);
      expect(restored.backdropUrl, original.backdropUrl);
      expect(restored.mediaType, 'tv');
      expect(restored.season, 1);
      expect(restored.episode, 2);
      expect(restored.positionSeconds, original.positionSeconds);
      expect(restored.durationSeconds, original.durationSeconds);
      expect(restored.updatedAt, original.updatedAt);
      expect(restored.isHindiDubbed, isTrue);
      expect(restored.originalLanguage, 'en');
      expect(restored.key, original.key);
    });

    test('fromJson tolerates old entries without Hindi-dub fields', () {
      final restored = WatchEntry.fromJson({
        'movieId': 1,
        'title': 'Old Entry',
        'positionSeconds': 100,
        'durationSeconds': 1000,
        'updatedAt': 1,
      });
      expect(restored.isHindiDubbed, isFalse);
      expect(restored.originalLanguage, 'en');
    });

    test('toMovie passes Hindi-dubbed and original language through', () {
      final movie = entry(isHindiDubbed: true, originalLanguage: 'ta')
          .toMovie();
      expect(movie.id, 550);
      expect(movie.isHindiDubbed, isTrue);
      expect(movie.originalLanguage, 'ta');
      expect(movie.servers, isEmpty);
    });
  });
}
