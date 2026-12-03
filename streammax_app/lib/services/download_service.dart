import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/movie.dart';
import '../providers/provider.dart';
import 'firebase_service.dart';
import 'moviebox_service.dart';
import 'settings_service.dart';

enum DownloadStatus {
  resolving,
  downloading,
  paused,
  completed,
  failed,
  cancelled,
}

enum DownloadOutcome {
  started,
  alreadyCompleted,
  alreadyInProgress,
  blockedWifiOnly,
  insufficientStorage,
  noSourceAvailable,
  failed,
}

class DownloadResult {
  final DownloadOutcome outcome;
  final String message;

  const DownloadResult({required this.outcome, required this.message});

  bool get isOk =>
      outcome == DownloadOutcome.started ||
      outcome == DownloadOutcome.alreadyCompleted ||
      outcome == DownloadOutcome.alreadyInProgress;
}

class DownloadItem {
  final Movie movie;
  double progress; // 0.0 to 1.0
  bool isCompleted;
  DownloadStatus status;
  String speed;
  String size;
  String? localPath;
  String? sourceUrl;
  String? errorMessage;
  int receivedBytes;
  int totalBytes;

  DownloadItem({
    required this.movie,
    this.progress = 0.0,
    this.isCompleted = false,
    DownloadStatus? status,
    this.speed = 'Preparing...',
    this.size = 'Checking size...',
    this.localPath,
    this.sourceUrl,
    this.errorMessage,
    this.receivedBytes = 0,
    this.totalBytes = 0,
  }) : status = status ??
            (isCompleted ? DownloadStatus.completed : DownloadStatus.resolving);

  bool get isFailed => status == DownloadStatus.failed;
  bool get isPaused => status == DownloadStatus.paused;
  bool get isActive =>
      status == DownloadStatus.resolving || status == DownloadStatus.downloading;

  Map<String, dynamic> toJson() => {
        'movie': movie.toJson(),
        'progress': progress,
        'isCompleted': isCompleted,
        'status': status.name,
        'speed': speed,
        'size': size,
        'localPath': localPath,
        'sourceUrl': sourceUrl,
        'errorMessage': errorMessage,
        'receivedBytes': receivedBytes,
        'totalBytes': totalBytes,
      };

  factory DownloadItem.fromJson(Map<String, dynamic> json) {
    final isDone = json['isCompleted'] as bool? ?? false;
    final statusName = json['status'] as String?;
    DownloadStatus parsedStatus;
    if (statusName != null) {
      parsedStatus = DownloadStatus.values.firstWhere(
        (s) => s.name == statusName,
        orElse: () =>
            isDone ? DownloadStatus.completed : DownloadStatus.failed,
      );
    } else {
      parsedStatus = isDone ? DownloadStatus.completed : DownloadStatus.failed;
    }

    // If app restarted while a download was active, transition to paused/failed safely
    if (parsedStatus == DownloadStatus.resolving ||
        parsedStatus == DownloadStatus.downloading) {
      parsedStatus = DownloadStatus.paused;
    }

    return DownloadItem(
      movie: Movie.fromJson(json['movie'] as Map<String, dynamic>),
      progress: isDone
          ? 1.0
          : ((json['progress'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
      isCompleted: isDone && parsedStatus == DownloadStatus.completed,
      status: parsedStatus,
      speed: json['speed'] ?? (isDone ? 'Completed' : 'Paused'),
      size: json['size'] ?? 'Unknown',
      localPath: json['localPath'],
      sourceUrl: json['sourceUrl'],
      errorMessage: json['errorMessage'],
      receivedBytes: (json['receivedBytes'] as num?)?.toInt() ?? 0,
      totalBytes: (json['totalBytes'] as num?)?.toInt() ?? 0,
    );
  }
}

class _ActiveDownloadTask {
  final http.Client client;
  StreamSubscription<List<int>>? subscription;
  IOSink? sink;
  bool cancelRequested = false;
  bool pauseRequested = false;

  _ActiveDownloadTask(this.client);
}

class DownloadService {
  static final DownloadService _instance = DownloadService._internal();
  factory DownloadService() => _instance;
  DownloadService._internal();

  static const String _storageKey = 'streammax_offline_downloads';
  static const List<String> _embedHosts = [
    'vidlink.pro',
    'videasy.net',
    'vidsrc.',
    'autoembed.',
    '2embed.',
    'smashystream.',
    'multiembed.mov',
    'embed.su',
    'streamingnow.mov',
  ];

  final ValueNotifier<List<DownloadItem>> downloadsNotifier =
      ValueNotifier<List<DownloadItem>>([]);
  List<DownloadItem> get items => downloadsNotifier.value;
  bool _isInitialized = false;

  final Map<int, _ActiveDownloadTask> _activeTasks = {};

  /// Optional directory override for deterministic unit testing without path_provider platform channel.
  Directory? testDownloadDirectory;

  Future<Directory> _getSaveDirectory() async {
    if (testDownloadDirectory != null) {
      if (!testDownloadDirectory!.existsSync()) {
        await testDownloadDirectory!.create(recursive: true);
      }
      return testDownloadDirectory!;
    }
    final docsDir = await getApplicationDocumentsDirectory();
    final saveDir = Directory('${docsDir.path}/streammax_downloads');
    if (!saveDir.existsSync()) {
      await saveDir.create(recursive: true);
    }
    return saveDir;
  }

  /// Validates whether [rawUrl] is a well-formed HTTP/HTTPS URL suitable for direct download checks.
  static bool isValidHttpUrl(String? rawUrl) {
    if (rawUrl == null) return false;
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    return (scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty;
  }

  /// Returns true if [rawUrl] points to a known HTML embed iframe instead of a direct media file.
  static bool isIframeEmbedUrl(String rawUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    return _embedHosts.any((h) => host.contains(h));
  }

  /// Checks whether the HTTP status code and Content-Type indicate downloadable media (not an HTML error/redirect page).
  static bool isValidMediaResponse(int statusCode, String? contentType) {
    if (statusCode != 200 && statusCode != 206) return false;
    if (contentType == null || contentType.trim().isEmpty) return true;
    final ct = contentType.toLowerCase();
    if (ct.contains('text/html') ||
        ct.contains('application/xhtml') ||
        ct.contains('application/json') ||
        ct.contains('text/plain') ||
        ct.contains('application/xml')) {
      return false;
    }
    return true;
  }

  /// Initialize and load saved downloads from local persistent storage.
  Future<void> init() async {
    if (_isInitialized) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedList = prefs.getStringList(_storageKey) ?? [];
      final loadedItems = <DownloadItem>[];

      for (final raw in savedList) {
        try {
          final item = DownloadItem.fromJson(json.decode(raw));
          if (item.isCompleted) {
            // Verify completed file actually exists on disk with non-zero bytes
            if (item.localPath != null &&
                File(item.localPath!).existsSync() &&
                File(item.localPath!).lengthSync() > 0) {
              loadedItems.add(item);
            }
          } else if (item.status == DownloadStatus.paused ||
              item.status == DownloadStatus.failed) {
            loadedItems.add(item);
          }
        } catch (_) {}
      }

      downloadsNotifier.value = loadedItems;
      _isInitialized = true;
    } catch (e) {
      debugPrint('[DownloadService] Error loading persistent downloads: $e');
    }
  }

  Future<void> _saveToStorage() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = items.map((i) => json.encode(i.toJson())).toList();
      await prefs.setStringList(_storageKey, list);
    } catch (e) {
      debugPrint('[DownloadService] Error saving downloads: $e');
    }
  }

  void _notify() {
    downloadsNotifier.value = List.from(items);
  }

  static final Map<String, String> _webHeaders = {
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
  };

  static bool _looksLikeDirectMediaUrl(String rawUrl) {
    final clean = rawUrl.split('#').first.trim();
    final uri = Uri.tryParse(clean);
    if (uri == null) return false;
    final pathLower = uri.path.toLowerCase();
    final hostLower = uri.host.toLowerCase();
    return pathLower.endsWith('.mp4') ||
        pathLower.endsWith('.mkv') ||
        pathLower.contains('/api/file/') ||
        ((hostLower.endsWith('.r2.dev') || hostLower.endsWith('.workers.dev')) &&
            !pathLower.endsWith('.html'));
  }

  static Future<({String? directMediaUrl, String? htmlBody})>
      _fetchHtmlOrMediaRedirect(
    http.Client client,
    Uri initialUri, {
    String? referer,
  }) async {
    var currentUri = initialUri;
    for (var hop = 0; hop < 6; hop++) {
      final req = http.Request('GET', currentUri)..followRedirects = false;
      req.headers.addAll(_webHeaders);
      if (referer != null && referer.isNotEmpty) {
        req.headers['Referer'] = referer;
      }

      final res = await client.send(req).timeout(const Duration(seconds: 12));
      if (res.statusCode >= 300 && res.statusCode < 400) {
        final loc = res.headers['location'];
        await res.stream.drain<void>().catchError((_) {});
        if (loc == null || loc.isEmpty) return (directMediaUrl: null, htmlBody: null);
        final nextUri = currentUri.resolve(loc);
        if (_looksLikeDirectMediaUrl(nextUri.toString())) {
          return (directMediaUrl: nextUri.toString(), htmlBody: null);
        }
        currentUri = nextUri;
        continue;
      }

      if (res.statusCode != 200 && res.statusCode != 206) {
        await res.stream.drain<void>().catchError((_) {});
        return (directMediaUrl: null, htmlBody: null);
      }

      final ct = (res.headers['content-type'] ?? '').toLowerCase();
      if (_looksLikeDirectMediaUrl(currentUri.toString()) ||
          ct.startsWith('video/') ||
          ct.contains('application/octet-stream') ||
          ct.contains('binary/octet-stream')) {
        await res.stream.drain<void>().catchError((_) {});
        return (directMediaUrl: currentUri.toString(), htmlBody: null);
      }

      if (ct.contains('text/html') ||
          ct.contains('application/xhtml') ||
          ct.isEmpty) {
        final chunks = <int>[];
        await for (final chunk in res.stream) {
          chunks.addAll(chunk);
          if (chunks.length >= 2 * 1024 * 1024) break;
        }
        final html = utf8.decode(chunks, allowMalformed: true);
        return (directMediaUrl: null, htmlBody: html);
      }

      await res.stream.drain<void>().catchError((_) {});
      return (directMediaUrl: null, htmlBody: null);
    }
    return (directMediaUrl: null, htmlBody: null);
  }

  /// Resolves intermediate host pages (hblinks, hubcdn, hubdrive, hubcloud, pixeldrain)
  /// into direct downloadable media URLs when authorized and available.
  static Future<String?> resolveDirectMediaUrl(
    String pageUrl, {
    int depth = 0,
  }) async {
    if (depth > 5) return null;
    final hashSplit = pageUrl.split('#referer=');
    final cleanUrl = hashSplit.first.trim();
    final refererSuffix =
        hashSplit.length > 1 && hashSplit[1].trim().isNotEmpty
            ? '#referer=${hashSplit[1].trim()}'
            : '';
    final refererHeader =
        hashSplit.length > 1 && hashSplit[1].trim().isNotEmpty
            ? hashSplit[1].trim()
            : null;

    if (!isValidHttpUrl(cleanUrl)) return null;
    if (isIframeEmbedUrl(cleanUrl)) return null;

    final uri = Uri.parse(cleanUrl);
    final pathLower = uri.path.toLowerCase();
    final hostLower = uri.host.toLowerCase();

    if (_looksLikeDirectMediaUrl(cleanUrl)) {
      return pageUrl.trim();
    }

    // Pixeldrain share pages (/u/<id> or /file/<id>) map directly to their API file endpoint
    if (hostLower.contains('pixeldrain.')) {
      final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
      if (segments.length >= 2 &&
          (segments[0] == 'u' || segments[0] == 'file')) {
        return 'https://pixeldrain.com/api/file/${segments[1]}';
      }
    }

    // Direct dl / query redirect params
    if (cleanUrl.contains('/dl/?link=') || uri.queryParameters.containsKey('link')) {
      final link = uri.queryParameters['link'];
      if (isValidHttpUrl(link)) {
        return resolveDirectMediaUrl(link!, depth: depth + 1);
      }
    }

    // inventoryidea.com/?r=<base64>
    if (hostLower.contains('inventoryidea.') &&
        uri.queryParameters.containsKey('r')) {
      try {
        final rawR = uri.queryParameters['r']!;
        final decoded = utf8.decode(base64.decode(rawR));
        final innerLink = Uri.tryParse(decoded)?.queryParameters['link'];
        final candidate = isValidHttpUrl(innerLink) ? innerLink! : decoded;
        if (isValidHttpUrl(candidate)) {
          return resolveDirectMediaUrl(candidate, depth: depth + 1);
        }
      } catch (_) {}
    }

    final client = http.Client();
    try {
      final fetched = await _fetchHtmlOrMediaRedirect(
        client,
        uri,
        referer: refererHeader,
      );
      if (fetched.directMediaUrl != null) {
        return '${fetched.directMediaUrl}$refererSuffix';
      }
      final body = fetched.htmlBody;
      if (body == null || body.isEmpty) return null;

      // Helper to test matched URLs recursively
      Future<String?> tryMatches(RegExp re) async {
        for (final m in re.allMatches(body)) {
          final raw = m.group(1)?.trim();
          if (raw == null || raw.isEmpty) continue;
          final resolvedUri = raw.startsWith('http')
              ? raw
              : uri.resolve(raw).toString();
          if (resolvedUri == cleanUrl) continue;
          final resolved =
              await resolveDirectMediaUrl(resolvedUri, depth: depth + 1);
          if (resolved != null) return resolved;
        }
        return null;
      }

      // Check <meta http-equiv="refresh" content="...;url=...">
      final metaRefresh = await tryMatches(
        RegExp(
          r'<meta[^>]+http-equiv=["\x27]refresh["\x27][^>]+url=([^"\x27>\s]+)',
          caseSensitive: false,
        ),
      );
      if (metaRefresh != null) return metaRefresh;

      // Check base64 redirect link inside page
      final b64Match = RegExp(r'inventoryidea\.com/\?r=([A-Za-z0-9+/=]+)')
          .firstMatch(body);
      if (b64Match != null) {
        try {
          final decoded = utf8.decode(base64.decode(b64Match.group(1)!));
          final link = Uri.tryParse(decoded)?.queryParameters['link'];
          final target = isValidHttpUrl(link) ? link! : decoded;
          if (isValidHttpUrl(target)) {
            final r = await resolveDirectMediaUrl(target, depth: depth + 1);
            if (r != null) return r;
          }
        } catch (_) {}
      }

      // Step 1: hblinks / hubdrive / hubcdn / hubcloud chains
      if (hostLower.contains('hblinks.')) {
        for (final pat in [
          RegExp(r'href=["\x27](https?://hubcdn\.[^"\x27]+)["\x27]', caseSensitive: false),
          RegExp(r'href=["\x27](https?://hubdrive\.[^"\x27]+)["\x27]', caseSensitive: false),
          RegExp(r'href=["\x27](https?://hubcloud\.[^"\x27]+)["\x27]', caseSensitive: false),
          RegExp(r'href=["\x27](https?://pixeldrain\.[^"\x27]+)["\x27]', caseSensitive: false),
          RegExp(r'href=["\x27]([^"\x27]+\.(?:mp4|mkv)(?:\?[^"\x27]*)?)["\x27]', caseSensitive: false),
        ]) {
          final r = await tryMatches(pat);
          if (r != null) return r;
        }
      }

      if (hostLower.contains('hubcdn.') && pathLower.contains('/file/')) {
        for (final pat in [
          RegExp(r'href=["\x27](https?://[^"\x27]+\.r2\.dev/[^"\x27]+)["\x27]', caseSensitive: false),
          RegExp(r'href=["\x27](https?://[^"\x27]+/dl/\?link=[^"\x27]+)["\x27]', caseSensitive: false),
          RegExp(r'href=["\x27](https?://[^"\x27]+\.(?:mp4|mkv)(?:\?[^"\x27]*)?)["\x27]', caseSensitive: false),
          RegExp(r'id=["\x27]vd["\x27][^>]+href=["\x27](https?://[^"\x27]+)["\x27]', caseSensitive: false),
          RegExp(r'href=["\x27](https?://pixeldrain\.[^"\x27]+)["\x27]', caseSensitive: false),
        ]) {
          final r = await tryMatches(pat);
          if (r != null) return r;
        }
      }

      if (hostLower.contains('hubdrive.')) {
        for (final pat in [
          RegExp(r'href=["\x27](https?://hubcloud\.[^"\x27]+)["\x27]', caseSensitive: false),
          RegExp(r'href=["\x27](https?://hubcdn\.[^"\x27]+)["\x27]', caseSensitive: false),
          RegExp(r'href=["\x27](https?://pixeldrain\.[^"\x27]+)["\x27]', caseSensitive: false),
          RegExp(r'href=["\x27](https?://[^"\x27]+\.r2\.dev/[^"\x27]+)["\x27]', caseSensitive: false),
        ]) {
          final r = await tryMatches(pat);
          if (r != null) return r;
        }
      }

      if (hostLower.contains('hubcloud.') || hostLower.contains('gamerxyt.')) {
        for (final pat in [
          RegExp(r'href=["\x27](https?://[^"\x27]+\.r2\.dev/[^"\x27]+)["\x27]', caseSensitive: false),
          RegExp(r'href=["\x27](https?://[^"\x27]+\.workers\.dev/[^"\x27]+)["\x27]', caseSensitive: false),
          RegExp(r'href=["\x27](https?://pixeldrain\.[^"\x27]+)["\x27]', caseSensitive: false),
          RegExp(r'href=["\x27](https?://gamerxyt\.com/hubcloud\.php[^"\x27]+)["\x27]', caseSensitive: false),
          RegExp(r'href=["\x27](https?://[^"\x27]+\.(?:mp4|mkv)(?:\?[^"\x27]*)?)["\x27]', caseSensitive: false),
        ]) {
          final r = await tryMatches(pat);
          if (r != null) return r;
        }
      }

      // Generic direct media anchor fallback inside intermediate page
      for (final pat in [
        RegExp(r'href=["\x27](https?://[^"\x27]+\.r2\.dev/[^"\x27]+)["\x27]', caseSensitive: false),
        RegExp(r'href=["\x27](https?://[^"\x27]+\.(?:mp4|mkv)(?:\?[^"\x27]*)?)["\x27]', caseSensitive: false),
      ]) {
        final r = await tryMatches(pat);
        if (r != null) return r;
      }
    } catch (e) {
      debugPrint('[DownloadService] URL resolution error ($pageUrl): $e');
    } finally {
      client.close();
    }
    return null;
  }

  static List<ProviderListing> _rankListingsForMovie(
    List<ProviderListing> listings,
    Movie movie,
  ) {
    final targetTitle = movie.title
        .toLowerCase()
        .replaceAll(RegExp(r'[^\w\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final targetYear = movie.year.trim();

    int score(ProviderListing l) {
      final lt = l.title.toLowerCase();
      var s = 0;
      if (targetYear.isNotEmpty && l.year == targetYear) s += 50;
      if (lt.startsWith(targetTitle)) s += 30;
      // Avoid picking sequel "Title 2" ahead of original "Title"
      if (lt.contains('$targetTitle 2') && !targetTitle.endsWith('2')) s -= 25;
      if (l.isDualAudio) s += 10;
      return s;
    }

    final ranked = List<ProviderListing>.from(listings);
    ranked.sort((a, b) => score(b).compareTo(score(a)));
    return ranked;
  }

  /// Starts or resumes a real persistent download. Returns an accurate [DownloadResult].
  Future<DownloadResult> startDownload(
    Movie movie, {
    String? downloadUrl,
    String? customTitle,
    String? customSize,
    bool ignoreWifiCheck = false,
  }) async {
    // 1. Check duplicates / already completed
    final existing =
        items.where((item) => item.movie.id == movie.id).firstOrNull;
    if (existing != null) {
      if (existing.isCompleted &&
          existing.localPath != null &&
          File(existing.localPath!).existsSync() &&
          File(existing.localPath!).lengthSync() > 0) {
        return const DownloadResult(
          outcome: DownloadOutcome.alreadyCompleted,
          message: 'Already saved offline in My Downloads.',
        );
      }
      if (existing.isActive && _activeTasks.containsKey(movie.id)) {
        return const DownloadResult(
          outcome: DownloadOutcome.alreadyInProgress,
          message: 'Download is already in progress.',
        );
      }
      // Remove stale or failed previous record before restarting
      if (existing.status == DownloadStatus.failed ||
          existing.status == DownloadStatus.cancelled ||
          (existing.isCompleted &&
              (existing.localPath == null ||
                  !File(existing.localPath!).existsSync()))) {
        await removeDownload(movie.id);
      }
    }

    // 2. Enforce Wi-Fi Only setting
    if (!ignoreWifiCheck && SettingsService().wifiOnlyDownload) {
      final isWifi = await SettingsService().isWifiConnected();
      if (!isWifi) {
        return const DownloadResult(
          outcome: DownloadOutcome.blockedWifiOnly,
          message:
              'Wi-Fi Only download is enabled. Connect to Wi-Fi or turn it off in Profile Settings.',
        );
      }
    }

    final displayMovie =
        customTitle != null ? movie.copyWith(title: customTitle) : movie;

    final item = existing != null && existing.status == DownloadStatus.paused
        ? existing
        : DownloadItem(
            movie: displayMovie,
            status: DownloadStatus.resolving,
            speed: 'Resolving source...',
            size: customSize ?? 'Checking...',
            sourceUrl: downloadUrl,
          );

    if (!items.contains(item)) {
      downloadsNotifier.value = [...items, item];
    } else {
      item.status = DownloadStatus.resolving;
      item.errorMessage = null;
      item.speed = 'Resolving source...';
      _notify();
    }
    await _saveToStorage();

    FirebaseService().logDownloadStart(
      title: displayMovie.title,
      id: displayMovie.id.toString(),
    );

    try {
      final saveDir = await _getSaveDirectory();

      String? videoSource = item.sourceUrl ?? downloadUrl;
      if (videoSource != null && isIframeEmbedUrl(videoSource)) {
        videoSource = null;
      }

      // Resolve intermediate link if needed
      if (videoSource != null && videoSource.isNotEmpty) {
        item.speed = 'Validating mirror...';
        _notify();
        final resolved = await resolveDirectMediaUrl(videoSource);
        if (resolved != null &&
            isValidHttpUrl(resolved.split('#referer=').first)) {
          videoSource = resolved;
        } else {
          final clean = videoSource.split('#referer=').first;
          if (!_looksLikeDirectMediaUrl(clean) || !isValidHttpUrl(clean)) {
            videoSource = null;
          }
        }
      }

      // Check direct video servers on Movie object if not provided
      if (videoSource == null || videoSource.isEmpty) {
        for (final s in movie.servers) {
          final clean = s.url.split('#referer=').first;
          if (isValidHttpUrl(clean) &&
              !isIframeEmbedUrl(clean) &&
              _looksLikeDirectMediaUrl(clean)) {
            videoSource = s.url;
            break;
          }
        }
      }

      // Check MovieBox direct MP4 source via dynamic live search & dub mapping
      if (videoSource == null || videoSource.isEmpty) {
        item.speed = 'Searching fast MP4 mirrors...';
        _notify();
        try {
          final mbMatch = await MovieBoxService.resolveDownloadStream(
            title: movie.title,
            year: movie.year,
            tmdbId: movie.id > 0 ? movie.id : null,
            isTv: movie.mediaType == 'tv',
            preferHindi: movie.prefersHindiDubByDefault,
            preferredQuality: SettingsService().defaultQuality,
          ).timeout(const Duration(seconds: 12), onTimeout: () => null);
          if (mbMatch != null &&
              isValidHttpUrl(mbMatch.streamUrl.split('#referer=').first)) {
            videoSource = mbMatch.streamUrl;
            if (mbMatch.sizeLabel != null && mbMatch.sizeLabel!.isNotEmpty) {
              item.size = mbMatch.sizeLabel!;
            }
          }
        } catch (e) {
          debugPrint('[DownloadService] MovieBox lookup failed: $e');
        }
      }

      // Try HDHub4u provider lookup if still empty (rank best title+year match)
      if (videoSource == null || videoSource.isEmpty) {
        item.speed = 'Checking dual-audio providers...';
        _notify();
        try {
          final cleanTitle =
              movie.title.replaceAll(RegExp(r'[^\w\s]'), ' ').trim();
          final hdhub = ProviderRegistry.byId('hdhub4u');
          if (hdhub != null && cleanTitle.isNotEmpty) {
            final listings = await hdhub
                .search(cleanTitle)
                .timeout(const Duration(seconds: 12));
            final ranked = _rankListingsForMovie(listings, movie);
            for (final listing in ranked.take(3)) {
              final links = await hdhub
                  .fetchLinks(listing)
                  .timeout(const Duration(seconds: 10));
              final sortedLinks = [
                ...links.where((l) => l.kind == 'download'),
                ...links.where((l) => l.kind != 'download'),
              ];
              for (final link in sortedLinks) {
                final resolved = await resolveDirectMediaUrl(link.url);
                if (resolved != null &&
                    isValidHttpUrl(resolved.split('#referer=').first)) {
                  videoSource = resolved;
                  item.size = link.label;
                  break;
                }
              }
              if (videoSource != null) break;
            }
          }
        } catch (e) {
          debugPrint('[DownloadService] Provider lookup failed: $e');
        }
      }

      final hashSplit = videoSource?.split('#referer=') ?? const <String>[];
      final cleanVideoSource =
          hashSplit.isNotEmpty ? hashSplit.first.trim() : null;
      final refererHeader =
          hashSplit.length > 1 && hashSplit[1].trim().isNotEmpty
              ? hashSplit[1].trim()
              : null;

      if (cleanVideoSource == null || !isValidHttpUrl(cleanVideoSource)) {
        item.status = DownloadStatus.failed;
        item.isCompleted = false;
        item.progress = 0.0;
        item.speed = 'Unavailable';
        item.errorMessage =
            'No authorized direct download source found for "${displayMovie.title}".';
        _notify();
        await _saveToStorage();
        return DownloadResult(
          outcome: DownloadOutcome.noSourceAvailable,
          message: item.errorMessage!,
        );
      }

      item.sourceUrl = videoSource;
      final uri = Uri.parse(cleanVideoSource);
      final ext = uri.path.toLowerCase().endsWith('.mkv') ? 'mkv' : 'mp4';
      final finalPath = '${saveDir.path}/movie_${movie.id}.$ext';
      final partPath = '$finalPath.part';
      final partFile = File(partPath);

      var resumeOffset = 0;
      if (item.status == DownloadStatus.paused || partFile.existsSync()) {
        if (partFile.existsSync()) {
          resumeOffset = partFile.lengthSync();
        }
      }

      final client = http.Client();
      final task = _ActiveDownloadTask(client);
      _activeTasks[movie.id] = task;

      final request = http.Request('GET', uri);
      request.headers['User-Agent'] = _webHeaders['User-Agent']!;
      if (refererHeader != null) {
        request.headers['Referer'] = refererHeader;
      }
      if (resumeOffset > 0) {
        request.headers['Range'] = 'bytes=$resumeOffset-';
      }

      final response =
          await client.send(request).timeout(const Duration(seconds: 15));

      final contentType = response.headers['content-type'];
      if (!isValidMediaResponse(response.statusCode, contentType)) {
        client.close();
        _activeTasks.remove(movie.id);
        item.status = DownloadStatus.failed;
        item.isCompleted = false;
        item.speed = 'HTTP ${response.statusCode}';
        item.errorMessage = response.statusCode >= 400
            ? 'Server returned HTTP ${response.statusCode}.'
            : 'Invalid media content-type ($contentType).';
        _notify();
        await _saveToStorage();
        return DownloadResult(
          outcome: DownloadOutcome.failed,
          message: item.errorMessage!,
        );
      }

      // If server ignored Range and returned 200, restart from 0 cleanly
      if (response.statusCode == 200 && resumeOffset > 0) {
        resumeOffset = 0;
        if (partFile.existsSync()) await partFile.delete();
      }

      final contentLength = response.contentLength ?? 0;
      final expectedTotalBytes =
          contentLength > 0 ? (resumeOffset + contentLength) : 0;

      // Check free storage space if expectedTotalBytes is known
      if (expectedTotalBytes > 0) {
        final freeBytes = await SettingsService().getAvailableStorageBytes();
        if (freeBytes != null &&
            freeBytes < (expectedTotalBytes - resumeOffset + 10 * 1024 * 1024)) {
          client.close();
          _activeTasks.remove(movie.id);
          item.status = DownloadStatus.failed;
          item.isCompleted = false;
          item.speed = 'Low Storage';
          item.errorMessage = 'Not enough free storage space on device.';
          _notify();
          await _saveToStorage();
          return DownloadResult(
            outcome: DownloadOutcome.insufficientStorage,
            message: item.errorMessage!,
          );
        }
      }

      item.status = DownloadStatus.downloading;
      item.totalBytes = expectedTotalBytes;
      item.receivedBytes = resumeOffset;
      item.speed = 'Starting...';
      _notify();

      final sink = partFile.openWrite(
        mode: resumeOffset > 0 ? FileMode.append : FileMode.write,
      );
      task.sink = sink;

      var receivedBytes = resumeOffset;
      var lastUpdate = DateTime.now();
      var bytesSinceLastUpdate = 0;

      final completer = Completer<DownloadResult>();

      task.subscription = response.stream.listen(
        (chunk) {
          sink.add(chunk);
          receivedBytes += chunk.length;
          bytesSinceLastUpdate += chunk.length;
          item.receivedBytes = receivedBytes;

          final now = DateTime.now();
          final diff = now.difference(lastUpdate).inMilliseconds;
          if (diff >= 350) {
            if (expectedTotalBytes > 0) {
              item.progress =
                  (receivedBytes / expectedTotalBytes).clamp(0.0, 0.99);
            }
            final speedKb = (bytesSinceLastUpdate / (diff / 1000)) / 1024;
            item.speed = speedKb > 1024
                ? '${(speedKb / 1024).toStringAsFixed(1)} MB/s'
                : '${speedKb.toStringAsFixed(0)} KB/s';
            item.size = _formatBytes(receivedBytes, expectedTotalBytes);
            _notify();
            lastUpdate = now;
            bytesSinceLastUpdate = 0;
          }
        },
        onDone: () async {
          await _closeTaskHandles(movie.id, task);
          if (task.cancelRequested) {
            await _safeDeleteFile(partFile);
            if (!completer.isCompleted) {
              completer.complete(const DownloadResult(
                outcome: DownloadOutcome.failed,
                message: 'Download cancelled.',
              ));
            }
            return;
          }
          if (task.pauseRequested) {
            item.status = DownloadStatus.paused;
            item.isCompleted = false;
            item.speed = 'Paused';
            _notify();
            await _saveToStorage();
            if (!completer.isCompleted) {
              completer.complete(const DownloadResult(
                outcome: DownloadOutcome.started,
                message: 'Download paused.',
              ));
            }
            return;
          }

          // Integrity validation: verify non-empty and exact byte length if server provided Content-Length
          final lengthOk = receivedBytes > 0 &&
              (expectedTotalBytes <= 0 || receivedBytes == expectedTotalBytes);

          if (!lengthOk || !partFile.existsSync()) {
            await _safeDeleteFile(partFile);
            item.status = DownloadStatus.failed;
            item.isCompleted = false;
            item.progress = 0.0;
            item.speed = 'Corrupted / Incomplete';
            item.errorMessage = 'File integrity check failed.';
            _notify();
            await _saveToStorage();
            if (!completer.isCompleted) {
              completer.complete(DownloadResult(
                outcome: DownloadOutcome.failed,
                message: item.errorMessage!,
              ));
            }
            return;
          }

          final finalFile = File(finalPath);
          if (finalFile.existsSync()) {
            await finalFile.delete();
          }
          await partFile.rename(finalPath);

          item.progress = 1.0;
          item.isCompleted = true;
          item.status = DownloadStatus.completed;
          item.speed = 'Completed';
          item.size = _formatBytes(receivedBytes, receivedBytes);
          item.localPath = finalPath;
          item.errorMessage = null;

          _notify();
          await _saveToStorage();
          if (!completer.isCompleted) {
            completer.complete(const DownloadResult(
              outcome: DownloadOutcome.started,
              message: 'Download completed.',
            ));
          }
        },
        onError: (e) async {
          await _closeTaskHandles(movie.id, task);
          item.status = DownloadStatus.failed;
          item.isCompleted = false;
          item.speed = 'Connection Lost';
          item.errorMessage = 'Network error during download: $e';
          _notify();
          await _saveToStorage();
          if (!completer.isCompleted) {
            completer.complete(DownloadResult(
              outcome: DownloadOutcome.failed,
              message: item.errorMessage!,
            ));
          }
        },
        cancelOnError: true,
      );

      // Return immediately as started for UI responsiveness, while background stream completes
      return const DownloadResult(
        outcome: DownloadOutcome.started,
        message: 'Download started.',
      );
    } catch (e) {
      debugPrint('[DownloadService] Download error: $e');
      _activeTasks.remove(movie.id);
      item.status = DownloadStatus.failed;
      item.isCompleted = false;
      item.speed = 'Failed';
      item.errorMessage = 'Download failed: $e';
      _notify();
      await _saveToStorage();
      return DownloadResult(
        outcome: DownloadOutcome.failed,
        message: item.errorMessage!,
      );
    }
  }

  Future<void> _closeTaskHandles(int movieId, _ActiveDownloadTask task) async {
    try {
      await task.sink?.flush();
      await task.sink?.close();
    } catch (_) {}
    task.client.close();
    _activeTasks.remove(movieId);
  }

  static Future<void> _safeDeleteFile(File f) async {
    try {
      if (f.existsSync()) await f.delete();
    } catch (_) {}
  }

  static String _formatBytes(int received, int total) {
    String fmt(int b) {
      if (b >= 1024 * 1024 * 1024) {
        return '${(b / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
      }
      if (b >= 1024 * 1024) {
        return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
      }
      return '${(b / 1024).toStringAsFixed(0)} KB';
    }

    if (total > 0 && received < total) {
      return '${fmt(received)} / ${fmt(total)}';
    }
    return fmt(received);
  }

  Future<void> pauseDownload(int movieId) async {
    final task = _activeTasks[movieId];
    final item = items.where((i) => i.movie.id == movieId).firstOrNull;
    if (task != null) {
      task.pauseRequested = true;
      await task.subscription?.cancel();
      await _closeTaskHandles(movieId, task);
    }
    if (item != null && !item.isCompleted) {
      item.status = DownloadStatus.paused;
      item.speed = 'Paused';
      _notify();
      await _saveToStorage();
    }
  }

  Future<DownloadResult> resumeDownload(int movieId) async {
    final item = items.where((i) => i.movie.id == movieId).firstOrNull;
    if (item == null) {
      return const DownloadResult(
        outcome: DownloadOutcome.failed,
        message: 'Download item not found.',
      );
    }
    return startDownload(
      item.movie,
      downloadUrl: item.sourceUrl,
    );
  }

  Future<DownloadResult> retryDownload(int movieId) async {
    final item = items.where((i) => i.movie.id == movieId).firstOrNull;
    if (item == null) {
      return const DownloadResult(
        outcome: DownloadOutcome.failed,
        message: 'Download item not found.',
      );
    }
    final movie = item.movie;
    final src = item.sourceUrl;
    final freshUrl =
        (src != null && src.contains('hakunaymatata.com')) ? null : src;
    await removeDownload(movieId);
    return startDownload(movie, downloadUrl: freshUrl);
  }

  Future<void> cancelDownload(int movieId) async {
    final task = _activeTasks[movieId];
    if (task != null) {
      task.cancelRequested = true;
      await task.subscription?.cancel();
      await _closeTaskHandles(movieId, task);
    }
    await removeDownload(movieId);
  }

  /// Remove downloaded item and safely clean up final or `.part` files on storage.
  Future<void> removeDownload(int movieId) async {
    final task = _activeTasks[movieId];
    if (task != null) {
      task.cancelRequested = true;
      await task.subscription?.cancel();
      await _closeTaskHandles(movieId, task);
    }

    final itemToRemove =
        items.where((item) => item.movie.id == movieId).firstOrNull;
    if (itemToRemove?.localPath != null) {
      await _safeDeleteFile(File(itemToRemove!.localPath!));
      await _safeDeleteFile(File('${itemToRemove.localPath!}.part'));
    }

    try {
      final saveDir = await _getSaveDirectory();
      await _safeDeleteFile(File('${saveDir.path}/movie_$movieId.mp4.part'));
      await _safeDeleteFile(File('${saveDir.path}/movie_$movieId.mkv.part'));
    } catch (_) {}

    downloadsNotifier.value =
        items.where((item) => item.movie.id != movieId).toList();
    await _saveToStorage();
  }
}
