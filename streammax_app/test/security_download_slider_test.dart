import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:streammax_app/models/movie.dart';
import 'package:streammax_app/services/api_service.dart';
import 'package:streammax_app/services/download_service.dart';
import 'package:streammax_app/services/moviebox_service.dart';
import 'package:streammax_app/services/player/ad_blocker_service.dart';
import 'package:streammax_app/services/player/stream_resolver_service.dart';
import 'package:streammax_app/services/settings_service.dart';
import 'package:streammax_app/services/update_service.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('WebView Security & Whitelist', () {
    test('allows exact trusted domains and legitimate subdomains', () {
      expect(AdBlockerService.isTrustedNavigationUrl('https://vidlink.pro/movie/550'), isTrue);
      expect(AdBlockerService.isTrustedNavigationUrl('https://cdn.vidsrc.net/embed/movie?tmdb=550'), isTrue);
      expect(AdBlockerService.isTrustedNavigationUrl('https://vidsrc.sh/embed/movie?tmdb=64880'), isTrue);
      expect(AdBlockerService.isTrustedNavigationUrl('https://www.2embed.cc/embed/64880'), isTrue);
      expect(AdBlockerService.isTrustedNavigationUrl('http://127.0.0.1:8080/video.mp4'), isTrue);
    });

    test('blocks malicious URLs containing .mp4, .m3u8, or trusted keywords in path/query', () {
      expect(AdBlockerService.isTrustedNavigationUrl('https://fake-ad.example/track?file=video.mp4'), isFalse);
      expect(AdBlockerService.isTrustedNavigationUrl('https://evil-ad.com/vidlink.pro/fake.html'), isFalse);
      expect(AdBlockerService.isTrustedNavigationUrl('https://tracking.example/cloudflare/stream.m3u8'), isFalse);
      expect(AdBlockerService.isTrustedNavigationUrl('https://notvidlink.pro/movie/550'), isFalse);
      expect(AdBlockerService.isTrustedNavigationUrl('https://popads.net/click'), isFalse);
      expect(AdBlockerService.isTrustedNavigationUrl('whatsapp://send?text=spam'), isFalse);
      expect(AdBlockerService.isTrustedNavigationUrl('javascript:alert(1)'), isFalse);
      expect(AdBlockerService.isTrustedNavigationUrl(''), isFalse);
    });

    test('permits rotating player subframes while blocking ad/betting/apk subframes', () {
      expect(AdBlockerService.isSafeSubframeUrl('https://cloudnestra.com/rcp/abc123'), isTrue);
      expect(AdBlockerService.isSafeSubframeUrl('https://rotating-cdn.example/iframe/1'), isTrue);
      expect(AdBlockerService.isSafeSubframeUrl('https://popads.net/banner'), isFalse);
      expect(AdBlockerService.isSafeSubframeUrl('https://1xbet.com/promo'), isFalse);
      expect(AdBlockerService.isSafeSubframeUrl('https://cdn.example/drop.apk'), isFalse);
      expect(AdBlockerService.isSafeSubframeUrl('intent://open'), isFalse);
    });
  });

  group('StreamResolverService Media Type Detection', () {
    test('distinguishes HLS, MP4, Embed, and Invalid URLs cleanly', () {
      expect(StreamResolverService.detectMediaKind('https://tv.imgcdn.kim/newtv/hls/nf/123.m3u8#referer=https://net52.cc'), StreamMediaKind.hls);
      expect(StreamResolverService.detectMediaKind('https://cdn.r2.dev/movie.mp4'), StreamMediaKind.mp4);
      expect(StreamResolverService.detectMediaKind('https://vidlink.pro/movie/550'), StreamMediaKind.embed);
      expect(StreamResolverService.detectMediaKind('not a valid url'), StreamMediaKind.invalid);
      expect(StreamResolverService.detectMediaKind('ftp://example.com/movie.mp4'), StreamMediaKind.invalid);
    });
  });

  group('Top 5 Latest Movies Selection', () {
    test('filters out upcoming movies and sorts newest verified dates first', () {
      final futureDate = DateTime.now().add(const Duration(days: 30)).toIso8601String().split('T').first;
      final candidates = [
        Movie(id: 1, title: 'Future Film', rating: 9.0, year: '2028', releaseDate: futureDate, backdropUrl: 'https://img/1.jpg'),
        Movie(id: 2, title: 'Old Film', rating: 8.5, year: '2020', releaseDate: '2020-05-01', backdropUrl: 'https://img/2.jpg'),
        Movie(id: 3, title: 'Newest 1', rating: 7.5, year: '2026', releaseDate: '2026-11-18', backdropUrl: 'https://img/3.jpg'),
        Movie(id: 4, title: 'Newest 2', rating: 7.8, year: '2026', releaseDate: '2026-10-16', backdropUrl: 'https://img/4.jpg'),
        Movie(id: 5, title: 'Newest 3', rating: 6.9, year: '2026', releaseDate: '2026-10-07', backdropUrl: 'https://img/5.jpg'),
        Movie(id: 6, title: 'Newest 4', rating: 7.7, year: '2026', releaseDate: '2026-09-23', backdropUrl: 'https://img/6.jpg'),
        Movie(id: 7, title: 'Newest 5', rating: 6.8, year: '2026', releaseDate: '2026-07-15', backdropUrl: 'https://img/7.jpg'),
      ];

      final top5 = ApiService.selectTop5LatestMovies(candidates);
      expect(top5.length, 5);
      expect(top5.any((m) => m.id == 1), isFalse); // Upcoming excluded
      expect(top5.any((m) => m.id == 2), isFalse); // Older film pushed out by 5 newer films
      expect(top5.first.title, 'Newest 1');
      expect(top5.last.title, 'Newest 5');
    });
  });

  group('DownloadService Validation & Local HTTP Verification', () {
    test('validates URLs, rejects embed iframes, and rejects HTML/error responses', () {
      expect(DownloadService.isValidHttpUrl('https://cdn.example.com/movie.mp4'), isTrue);
      expect(DownloadService.isValidHttpUrl('invalid-url'), isFalse);
      expect(DownloadService.isIframeEmbedUrl('https://vidlink.pro/movie/550'), isTrue);
      expect(DownloadService.isIframeEmbedUrl('https://cdn.example.com/movie.mp4'), isFalse);

      expect(DownloadService.isValidMediaResponse(200, 'video/mp4'), isTrue);
      expect(DownloadService.isValidMediaResponse(206, 'application/octet-stream'), isTrue);
      expect(DownloadService.isValidMediaResponse(404, 'video/mp4'), isFalse);
      expect(DownloadService.isValidMediaResponse(200, 'text/html; charset=utf-8'), isFalse);
    });

    test('downloads valid MP4 from authorized local test server and rejects HTTP 404 failure cleanly', () async {
      final tempDir = await Directory.systemTemp.createTemp('streammax_dl_test_');
      final dlService = DownloadService()..testDownloadDirectory = tempDir;

      final payload = List<int>.filled(4096, 0x42);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        if (req.uri.path == '/valid.mp4') {
          req.response.statusCode = 200;
          req.response.headers.set('content-type', 'video/mp4');
          req.response.contentLength = payload.length;
          req.response.add(payload);
        } else {
          req.response.statusCode = 404;
          req.response.headers.set('content-type', 'text/html');
          req.response.write('<html>Not Found</html>');
        }
        await req.response.close();
      });

      try {
        // 1. Valid authorized MP4 download
        final goodMovie = Movie(id: 90001, title: 'Authorized Test Video', rating: 8.0, year: '2026');
        final resOk = await dlService.startDownload(
          goodMovie,
          downloadUrl: 'http://127.0.0.1:${server.port}/valid.mp4',
          ignoreWifiCheck: true,
        );
        expect(resOk.outcome, DownloadOutcome.started);

        // Wait briefly for stream listener to finish writing & renaming
        await Future.delayed(const Duration(milliseconds: 500));
        final savedItem = dlService.items.firstWhere((i) => i.movie.id == 90001);
        expect(savedItem.isCompleted, isTrue);
        expect(savedItem.status, DownloadStatus.completed);
        expect(File(savedItem.localPath!).existsSync(), isTrue);
        expect(File(savedItem.localPath!).lengthSync(), payload.length);

        // 2. Failed HTTP 404 download must NOT mark completed or leave corrupted MP4
        final badMovie = Movie(id: 90002, title: 'Missing 404 Video', rating: 7.0, year: '2026');
        final resFail = await dlService.startDownload(
          badMovie,
          downloadUrl: 'http://127.0.0.1:${server.port}/missing.mp4',
          ignoreWifiCheck: true,
        );
        expect(resFail.outcome, DownloadOutcome.failed);
        final failedItem = dlService.items.firstWhere((i) => i.movie.id == 90002);
        expect(failedItem.isCompleted, isFalse);
        expect(failedItem.status, DownloadStatus.failed);
        expect(File('${tempDir.path}/movie_90002.mp4').existsSync(), isFalse);

        // Cleanup records
        await dlService.removeDownload(90001);
        await dlService.removeDownload(90002);
      } finally {
        dlService.testDownloadDirectory = null;
        await server.close(force: true);
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      }
    });

    test('resolves pixeldrain and HTTP 302 redirect to direct media with referer', () async {
      expect(
        await DownloadService.resolveDirectMediaUrl('https://pixeldrain.com/u/abc123'),
        'https://pixeldrain.com/api/file/abc123',
      );

      final tempDir = await Directory.systemTemp.createTemp('streammax_dl_redir_');
      final dlService = DownloadService()..testDownloadDirectory = tempDir;
      final payload = List<int>.filled(2048, 0x55);
      String? seenReferer;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        if (req.uri.path == '/go') {
          req.response.statusCode = 302;
          req.response.headers.set('location', '/stream/movie.mp4');
        } else if (req.uri.path == '/stream/movie.mp4') {
          seenReferer = req.headers.value('referer');
          req.response.statusCode = 200;
          req.response.headers.set('content-type', 'video/mp4');
          req.response.contentLength = payload.length;
          req.response.add(payload);
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });

      try {
        final movie = Movie(id: 90003, title: 'Redirect Video', rating: 7.5, year: '2026');
        final res = await dlService.startDownload(
          movie,
          downloadUrl: 'http://127.0.0.1:${server.port}/go#referer=https://videodownloader.site/',
          ignoreWifiCheck: true,
        );
        expect(res.outcome, DownloadOutcome.started);
        await Future.delayed(const Duration(milliseconds: 500));
        final saved = dlService.items.firstWhere((i) => i.movie.id == 90003);
        expect(saved.isCompleted, isTrue);
        expect(seenReferer, 'https://videodownloader.site/');
        expect(File(saved.localPath!).lengthSync(), payload.length);
        await dlService.removeDownload(90003);
      } finally {
        dlService.testDownloadDirectory = null;
        await server.close(force: true);
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      }
    });
  });

  group('SettingsService & Salted PIN Hash', () {
    test('stores salted SHA-256 hash instead of plaintext PIN and validates correctly', () async {
      final settings = SettingsService();
      await settings.setDefaultQuality('720p');
      expect(settings.defaultQuality, '720p');

      await settings.setWifiOnlyDownload(true);
      expect(settings.wifiOnlyDownload, isTrue);

      final created = await settings.setParentalPin('2468');
      expect(created, isTrue);
      expect(settings.isParentalEnabled, isTrue);

      final prefs = await SharedPreferences.getInstance();
      final storedHash = prefs.getString('sm_parental_pin_hash');
      expect(storedHash, isNotNull);
      expect(storedHash, isNot('2468'));
      expect(storedHash!.length, 64);

      expect(await settings.verifyParentalPin('2468'), isTrue);
      expect(await settings.verifyParentalPin('0000'), isFalse);

      await settings.resetParentalPin();
      expect(settings.isParentalEnabled, isFalse);
    });
  });

  group('MovieBoxService Search Ranking & Stream Selection', () {
    test('ranks exact title + release year above unrelated movies and picks MP4 stream', () {
      final rawItems = [
        {
          'subjectId': '111',
          'title': 'Chacha 420',
          'releaseDate': '2022-01-01',
          'subjectType': 1,
        },
        {
          'subjectId': '222',
          'title': 'Tum Bin 2',
          'releaseDate': '2016-11-18',
          'subjectType': 1,
        },
        {
          'subjectId': '333',
          'title': 'Tum Bin...: Love Will Find a Way',
          'releaseDate': '2001-07-13',
          'subjectType': 1,
        },
      ];

      final ranked = MovieBoxService.rankSearchItems(
        rawItems,
        title: 'Tum Bin',
        year: '2001',
        isTv: false,
      );
      expect(ranked.length, 2);
      expect(ranked.first['subjectId'], '333');

      final streams = [
        {'resolutions': '360', 'format': 'M', 'url': 'https://cdn.example/video.m', 'vipLocked': false},
        {'resolutions': '720', 'format': 'MP4', 'url': 'https://cdn.example/720.mp4', 'vipLocked': false},
        {'resolutions': '1080', 'format': 'MP4', 'url': 'https://cdn.example/1080.mp4', 'vipLocked': true},
      ];
      final picked = MovieBoxService.pickBestMp4Stream(streams, preferredQuality: '1080p');
      expect(picked?['url'], 'https://cdn.example/720.mp4');
    });

    test('prioritizes Hindi dubbed South Indian items and filters out lyric/song clips', () {
      final rawItems = [
        {
          'subjectId': '1',
          'title': 'JAILER - Hukum Lyric Video | Superstar Rajinikanth',
          'releaseDate': '2023-07-17',
          'subjectType': 1,
        },
        {
          'subjectId': '2',
          'title': 'Jailer',
          'releaseDate': '2023-08-18',
          'subjectType': 1,
        },
        {
          'subjectId': '3',
          'title': 'Jailer [Hindi]',
          'releaseDate': '2023-08-10',
          'subjectType': 1,
        },
      ];

      final ranked = MovieBoxService.rankSearchItems(
        rawItems,
        title: 'Jailer',
        year: '2023',
        isTv: false,
        preferHindi: true,
      );
      expect(ranked.length, 2);
      expect(ranked.first['subjectId'], '3');

      final tamilFilm = Movie(
        id: 1001831,
        title: 'Jailer',
        rating: 7.4,
        year: '2023',
        originalLanguage: 'ta',
      );
      expect(tamilFilm.isSouthIndian, isTrue);
      expect(tamilFilm.prefersHindiDubByDefault, isTrue);
      final restored = Movie.fromJson(tamilFilm.toJson());
      expect(restored.originalLanguage, 'ta');
      expect(restored.isSouthIndian, isTrue);
    });
  });

  group('OTA UpdateService v1.0.6 Versioning', () {
    test('targets v1.0.6 (code 7) and only prompts when remote versionCode is strictly newer', () {
      expect(UpdateService.currentVersion, '1.0.6');
      expect(UpdateService.currentVersionCode, 7);

      final v106 = AppUpdateInfo.fromJson({
        'version_code': 7,
        'version_name': '1.0.6',
        'apk_url': 'https://github.com/waizhussain9955/movie-app/releases/latest/download/StreamMax.apk',
      });
      final v107 = AppUpdateInfo.fromJson({
        'version_code': 8,
        'version_name': '1.0.7',
        'apk_url': 'https://github.com/waizhussain9955/movie-app/releases/latest/download/StreamMax.apk',
      });

      // Earlier versions (v1.0.0..v1.0.5 have versionCode <= 6) see 7 > code => prompt shown
      for (final oldCode in [1, 2, 3, 4, 5, 6]) {
        expect(v106.versionCode > oldCode, isTrue);
      }
      // v1.0.6 (code 7) does NOT prompt on 7 > 7, only when v1.0.7 (code 8) releases
      expect(v106.versionCode > UpdateService.currentVersionCode, isFalse);
      expect(v107.versionCode > UpdateService.currentVersionCode, isTrue);
    });
  });
}
