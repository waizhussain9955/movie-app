import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../../models/movie.dart';
import '../api_service.dart';
import '../moviebox_service.dart';
import '../netmirror_service.dart';

enum StreamMediaKind { hls, mp4, embed, invalid }

/// Resolves authorized streaming servers for Movies & TV Episodes,
/// validates URLs, and distinguishes HLS, MP4, and WebView embed playback.
class StreamResolverService {
  /// Determines playback type safely using [Uri.tryParse].
  static StreamMediaKind detectMediaKind(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return StreamMediaKind.invalid;

    final baseUrl = trimmed.split('#').first;
    final uri = Uri.tryParse(baseUrl);
    if (uri == null) return StreamMediaKind.invalid;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return StreamMediaKind.invalid;
    if (uri.host.isEmpty) return StreamMediaKind.invalid;

    final pathLower = uri.path.toLowerCase();
    final fullLower = baseUrl.toLowerCase();
    if (pathLower.endsWith('.m3u8') || fullLower.contains('.m3u8')) {
      return StreamMediaKind.hls;
    }
    if (pathLower.endsWith('.mp4') ||
        pathLower.endsWith('.mkv') ||
        fullLower.contains('.mp4')) {
      return StreamMediaKind.mp4;
    }
    return StreamMediaKind.embed;
  }

  /// Resolves available servers for [movie] in parallel with bounded timeouts
  /// so launching the player is fast and resilient.
  static Future<({
    List<StreamServer> servers,
    String? movieBoxUrl,
    String? netMirrorUrl,
  })> resolveServers(
    Movie movie, {
    bool isTv = false,
    int season = 1,
    int episode = 1,
    required bool isHindiAudio,
  }) async {
    String? movieBoxUrl;
    String? netMirrorUrl;

    final shouldCheckHindiProviders =
        isHindiAudio || movie.prefersHindiDubByDefault;

    if (shouldCheckHindiProviders) {
      final results = await Future.wait([
        MovieBoxService.getHindiStream(
          tmdbId: movie.id,
          isTv: isTv,
          season: season,
          episode: episode,
          title: movie.title,
          year: movie.year,
        ).timeout(const Duration(seconds: 4), onTimeout: () => null).catchError((_) => null),
        NetMirrorService.resolveStream(
          movie.title,
          isTv: isTv,
          season: season,
          episode: episode,
          tmdbId: movie.id,
        ).timeout(const Duration(seconds: 4), onTimeout: () => null).catchError((_) => null),
      ]);
      movieBoxUrl = results[0];
      netMirrorUrl = results[1];
    } else {
      // Even for English movies, try fast MovieBox direct MP4 resolution (~1-1.5s)
      // so playback starts instantly without ad-heavy third-party iframe delays.
      final match = await MovieBoxService.resolveDownloadStream(
        title: movie.title,
        year: movie.year,
        tmdbId: movie.id > 0 ? movie.id : null,
        isTv: isTv,
        season: season,
        episode: episode,
        preferHindi: false,
      ).timeout(const Duration(seconds: 4), onTimeout: () => null).catchError((_) => null);
      movieBoxUrl = match?.streamUrl;
    }

    final rawServers = ApiService.generateServers(
      movie.id,
      isTv: isTv,
      season: season,
      episode: episode,
      isHindiAudio: isHindiAudio,
      netMirrorStreamUrl: netMirrorUrl,
      movieBoxStreamUrl: movieBoxUrl,
      originalLanguage: movie.originalLanguage,
      imdbId: movie.imdbId,
    );

    // Filter out any malformed/invalid URLs before handing to PlayerScreen
    final validServers = rawServers
        .where((s) => detectMediaKind(s.url) != StreamMediaKind.invalid)
        .toList();

    return (
      servers: validServers,
      movieBoxUrl: movieBoxUrl,
      netMirrorUrl: netMirrorUrl,
    );
  }

  /// Performs a fast HEAD/GET reachability check for a server URL.
  static Future<bool> probeServerReachable(String rawUrl) async {
    final kind = detectMediaKind(rawUrl);
    if (kind == StreamMediaKind.invalid) return false;
    final cleanUrl = rawUrl.split('#').first;
    try {
      final res = await http
          .get(
            Uri.parse(cleanUrl),
            headers: const {
              'User-Agent':
                  'Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 Chrome/124 Mobile Safari/537.36',
            },
          )
          .timeout(const Duration(seconds: 5));
      if (res.statusCode < 200 || res.statusCode >= 400) return false;
      final bodyLower = res.body.toLowerCase();
      if (bodyLower.contains('media not found') ||
          bodyLower.contains("we couldn't find this content") ||
          bodyLower.contains('captcha-button')) {
        return false;
      }
      return true;
    } catch (e) {
      debugPrint('[StreamResolver] Probe failed for $cleanUrl: $e');
      return false;
    }
  }
}
