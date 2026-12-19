import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/movie.dart';
import 'api_service.dart';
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

/// Honest summary of a full-season download queue: episodes with no direct
/// MP4 source are listed by label, never silently skipped or faked.
class SeasonDownloadResult {
  final int seasonNumber;
  final int total;
  final int started;
  final int already;
  final List<String> unavailable;
  final List<String> failed;
  final bool blockedWifiOnly;

  /// When the queue was requested from one specific server, its name so the
  /// summary says which server could not provide a file.
  final String? serverName;

  const SeasonDownloadResult({
    required this.seasonNumber,
    required this.total,
    required this.started,
    required this.already,
    this.unavailable = const [],
    this.failed = const [],
    this.blockedWifiOnly = false,
    this.serverName,
  });

  /// One-line summary for a SnackBar: never claims episodes downloaded
  /// when they did not.
  String get message {
    if (blockedWifiOnly) {
      return 'Wi-Fi Only download is enabled. Connect to Wi-Fi or turn it off in Profile Settings.';
    }
    final parts = <String>[];
    if (started > 0) {
      parts.add(
          '$started episode${started == 1 ? '' : 's'} queued for Season $seasonNumber');
    }
    if (already > 0) parts.add('$already already saved');
    if (unavailable.isNotEmpty) {
      final reason = serverName != null
          ? 'no downloadable file from $serverName'
          : 'no direct MP4';
      parts.add(
          '${unavailable.length} unavailable ($reason): ${unavailable.join(', ')}');
    }
    if (failed.isNotEmpty) {
      parts.add('${failed.length} failed: ${failed.join(', ')}');
    }
    if (parts.isEmpty) return 'Nothing to download for Season $seasonNumber.';
    return parts.join(' • ');
  }
}

class DownloadItem {
  final Movie movie;

  /// Season/episode identity. Null for whole-movie downloads: an episode
  /// download is a separate item from the movie itself and from every other
  /// episode of the same series. Previously everything was keyed by movie.id
  /// alone, so two episodes of one series collided on the same id and the
  /// same `movie_<id>.mp4` file.
  final int? seasonNumber;
  final int? episodeNumber;

  /// Full episode label as shown to the user, e.g. 'S1 E2: Episode Name'.
  final String? episodeTitle;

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
    this.seasonNumber,
    this.episodeNumber,
    this.episodeTitle,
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

  bool get isEpisode => seasonNumber != null && episodeNumber != null;

  /// Identity key used for lookups, active-task tracking and the file name.
  static String keyFor(int movieId, {int? season, int? episode}) =>
      (season != null && episode != null)
          ? '${movieId}_s${season}e$episode'
          : '$movieId';

  String get key =>
      keyFor(movie.id, season: seasonNumber, episode: episodeNumber);

  /// Base file name (without extension) for this item.
  static String fileBaseFor(int movieId, {int? season, int? episode}) =>
      'movie_${keyFor(movieId, season: season, episode: episode)}';

  String get fileBase =>
      fileBaseFor(movie.id, season: seasonNumber, episode: episodeNumber);

  /// Title shown in My Downloads. Episodes show the show title plus their
  /// season/episode label so they are distinguishable at a glance. The
  /// stored [movie] keeps the original show title, so MovieBox search on
  /// resume/retry still matches the right title.
  String get displayTitle {
    if (!isEpisode) return movie.title;
    final label = episodeTitle != null && episodeTitle!.isNotEmpty
        ? episodeTitle!
        : 'Season $seasonNumber Episode $episodeNumber';
    return '${movie.title} — $label';
  }

  bool get isFailed => status == DownloadStatus.failed;
  bool get isPaused => status == DownloadStatus.paused;
  bool get isActive =>
      status == DownloadStatus.resolving || status == DownloadStatus.downloading;

  Map<String, dynamic> toJson() => {
        'movie': movie.toJson(),
        'seasonNumber': seasonNumber,
        'episodeNumber': episodeNumber,
        'episodeTitle': episodeTitle,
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
      seasonNumber: (json['seasonNumber'] as num?)?.toInt(),
      episodeNumber: (json['episodeNumber'] as num?)?.toInt(),
      episodeTitle: json['episodeTitle'] as String?,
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

/// One variant stream listed in an HLS master playlist (#EXT-X-STREAM-INF).
class _HlsVariant {
  final String uri; // absolute URL of the variant media playlist
  final int bandwidth;
  final String? resolution;
  final String? codecs;
  final String? audioGroup;

  const _HlsVariant({
    required this.uri,
    required this.bandwidth,
    this.resolution,
    this.codecs,
    this.audioGroup,
  });
}

/// One audio rendition from an HLS master playlist (#EXT-X-MEDIA TYPE=AUDIO).
class _HlsAudioRendition {
  final String groupId;
  final String? language;
  final String? name;
  final bool isDefault;
  final String uri; // absolute URL of the audio media playlist

  const _HlsAudioRendition({
    required this.groupId,
    this.language,
    this.name,
    required this.isDefault,
    required this.uri,
  });
}

/// A parsed HLS media playlist: its segment URLs plus the init segment
/// (#EXT-X-MAP) when the stream uses fragmented MP4.
class _HlsMediaPlaylist {
  final List<String> segmentUris; // absolute
  final List<double> segmentDurations;
  final String? mapUri; // absolute init-segment URL, if any
  final int targetDuration;
  final int mediaSequence;
  final bool endList;

  const _HlsMediaPlaylist({
    required this.segmentUris,
    required this.segmentDurations,
    this.mapUri,
    required this.targetDuration,
    required this.mediaSequence,
    required this.endList,
  });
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

  final Map<String, _ActiveDownloadTask> _activeTasks = {};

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
    // HLS playlists (application/vnd.apple.mpegurl / application/x-mpegURL)
    // are streaming playlists, not downloadable media: saving one as .mp4
    // produces a corrupt file, so reject them here too.
    if (ct.contains('mpegurl')) {
      return false;
    }
    return true;
  }

  /// True when [rawUrl] points at an HLS playlist. Playlists are not
  /// downloadable media files, so they go through the segment downloader
  /// instead of being saved as a .mp4 file. Besides .m3u8/.m3u, some
  /// players disguise the master playlist under a /range/<token>.css
  /// path (HDPlay4u Hindi stream, verified live 2026-12-18: the captured
  /// URL ends in .css, so an extension-only check discarded it and the
  /// download dead-ended). Keep this in step with the capture script's
  /// isHls() in player_screen.dart.
  static bool isHlsPlaylistUrl(String? rawUrl) {
    if (rawUrl == null) return false;
    final clean =
        rawUrl.split('#referer=').first.split('?').first.trim().toLowerCase();
    if (clean.endsWith('.m3u8') || clean.endsWith('.m3u')) return true;
    final path = Uri.tryParse(clean)?.path ?? clean;
    return path.contains('/range/') ||
        path.contains('/hls/') ||
        path.contains('playlist') ||
        path.contains('manifest');
  }

  static String _noDirectMp4Message(bool isEpisode) => isEpisode
      ? 'No direct MP4 source for this episode (only a streaming playlist was found).'
      : 'No direct MP4 source for this title (only a streaming playlist was found).';

  // ---------------------------------------------------------------------------
  // HLS playlist parsing (pure string work, no new dependencies).
  // ---------------------------------------------------------------------------

  /// Parses `KEY=VALUE,KEY="quoted value"` attribute lists from
  /// #EXT-X-STREAM-INF / #EXT-X-MEDIA / #EXT-X-MAP lines. Quoted values may
  /// contain commas, so a plain split(',') would corrupt them.
  static Map<String, String> _parseHlsAttributes(String attrText) {
    final out = <String, String>{};
    final re = RegExp(r'([A-Z0-9-]+)=("[^"]*"|[^,]*)');
    for (final m in re.allMatches(attrText)) {
      var v = m.group(2) ?? '';
      if (v.length >= 2 && v.startsWith('"') && v.endsWith('"')) {
        v = v.substring(1, v.length - 1);
      }
      out[m.group(1)!] = v;
    }
    return out;
  }

  static String _resolveHlsUri(String baseUrl, String ref) {
    final trimmed = ref.trim();
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    return Uri.parse(baseUrl).resolve(trimmed).toString();
  }

  /// True when a playlist uses an encryption key (#EXT-X-KEY with a METHOD
  /// other than NONE). Pure Dart has no AES here, so encrypted segments
  /// cannot be saved offline — callers fail honestly instead of writing
  /// undecryptable bytes.
  static bool _hlsLooksEncrypted(String playlistText) {
    for (final m in RegExp(r'#EXT-X-KEY:([^\n\r]*)').allMatches(playlistText)) {
      final attrs = _parseHlsAttributes(m.group(1) ?? '');
      final method = (attrs['METHOD'] ?? 'NONE').toUpperCase();
      if (method != 'NONE') return true;
    }
    return false;
  }

  static ({List<_HlsVariant> variants, List<_HlsAudioRendition> audio})
      _parseHlsMaster(String text, String baseUrl) {
    final variants = <_HlsVariant>[];
    final audio = <_HlsAudioRendition>[];
    final lines = text.split('\n').map((l) => l.trim()).toList();
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line.startsWith('#EXT-X-MEDIA:')) {
        final attrs =
            _parseHlsAttributes(line.substring('#EXT-X-MEDIA:'.length));
        if ((attrs['TYPE'] ?? '').toUpperCase() == 'AUDIO') {
          final uri = attrs['URI'];
          if (uri != null && uri.isNotEmpty) {
            audio.add(_HlsAudioRendition(
              groupId: attrs['GROUP-ID'] ?? '',
              language: attrs['LANGUAGE'],
              name: attrs['NAME'],
              isDefault: (attrs['DEFAULT'] ?? 'NO').toUpperCase() == 'YES',
              uri: _resolveHlsUri(baseUrl, uri),
            ));
          }
        }
      } else if (line.startsWith('#EXT-X-STREAM-INF:')) {
        final attrs =
            _parseHlsAttributes(line.substring('#EXT-X-STREAM-INF:'.length));
        // The next non-empty, non-comment line is the variant playlist URI.
        var j = i + 1;
        while (j < lines.length &&
            (lines[j].isEmpty || lines[j].startsWith('#'))) {
          j++;
        }
        if (j < lines.length) {
          variants.add(_HlsVariant(
            uri: _resolveHlsUri(baseUrl, lines[j]),
            bandwidth: int.tryParse(attrs['BANDWIDTH'] ?? '') ?? 0,
            resolution: attrs['RESOLUTION'],
            codecs: attrs['CODECS'],
            audioGroup: attrs['AUDIO'],
          ));
        }
      }
    }
    return (variants: variants, audio: audio);
  }

  static _HlsMediaPlaylist _parseHlsMedia(String text, String baseUrl) {
    final segments = <String>[];
    final durations = <double>[];
    String? mapUri;
    var targetDuration = 10;
    var mediaSequence = 0;
    var endList = false;
    final lines = text.split('\n').map((l) => l.trim()).toList();
    var pendingDuration = 0.0;
    for (final line in lines) {
      if (line.startsWith('#EXT-X-TARGETDURATION:')) {
        targetDuration =
            int.tryParse(line.substring('#EXT-X-TARGETDURATION:'.length)) ??
                targetDuration;
      } else if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        mediaSequence =
            int.tryParse(line.substring('#EXT-X-MEDIA-SEQUENCE:'.length)) ?? 0;
      } else if (line.startsWith('#EXT-X-MAP:')) {
        final attrs = _parseHlsAttributes(line.substring('#EXT-X-MAP:'.length));
        final uri = attrs['URI'];
        if (uri != null && uri.isNotEmpty) {
          mapUri = _resolveHlsUri(baseUrl, uri);
        }
      } else if (line.startsWith('#EXTINF:')) {
        final rest = line.substring('#EXTINF:'.length).split(',').first;
        pendingDuration = double.tryParse(rest.trim()) ?? 0.0;
      } else if (line == '#EXT-X-ENDLIST') {
        endList = true;
      } else if (line.isNotEmpty && !line.startsWith('#')) {
        segments.add(_resolveHlsUri(baseUrl, line));
        durations.add(pendingDuration);
        pendingDuration = 0.0;
      }
    }
    return _HlsMediaPlaylist(
      segmentUris: segments,
      segmentDurations: durations,
      mapUri: mapUri,
      targetDuration: targetDuration,
      mediaSequence: mediaSequence,
      endList: endList,
    );
  }

  /// Attribute-safe value for a generated #EXT-X-MEDIA line: quotes and
  /// commas would corrupt the playlist, so they are stripped.
  static String _escapeHlsAttr(String value) =>
      value.replaceAll('"', '').replaceAll(',', ' ').trim();

  static Future<void> _safeDeleteDir(Directory d) async {
    try {
      if (d.existsSync()) await d.delete(recursive: true);
    } catch (_) {}
  }

  /// Initialize and load saved downloads from local persistent storage.
  Future<void> init() async {
    if (_isInitialized) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedList = prefs.getStringList(_storageKey) ?? [];
      final loadedItems = <DownloadItem>[];
      // Downloads that were actively downloading/resolving when the app
      // was closed (swiped away / killed) — as opposed to ones the user
      // paused themselves. These auto-resume below.
      final interrupted = <DownloadItem>[];

      for (final raw in savedList) {
        try {
          final decoded = json.decode(raw) as Map<String, dynamic>;
          final rawStatus = decoded['status'] as String?;
          final item = DownloadItem.fromJson(decoded);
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
            if (rawStatus == DownloadStatus.downloading.name ||
                rawStatus == DownloadStatus.resolving.name) {
              interrupted.add(item);
            }
          }
        } catch (_) {}
      }

      downloadsNotifier.value = loadedItems;
      _isInitialized = true;

      // Auto-resume downloads interrupted by the app being closed, so
      // reopening the app picks them straight back up. Downloads the
      // user paused manually stay paused. Fire-and-forget: init() is
      // awaited before runApp and must not block startup.
      for (final item in interrupted) {
        debugPrint(
            '[DownloadService] Auto-resuming interrupted download: ${item.movie.title}');
        unawaited(resumeDownload(
          item.movie.id,
          season: item.seasonNumber,
          episode: item.episodeNumber,
        ).catchError((Object e) {
          debugPrint('[DownloadService] Auto-resume failed: $e');
          return const DownloadResult(
            outcome: DownloadOutcome.failed,
            message: 'Auto-resume failed.',
          );
        }));
      }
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

  // ── Background downloading (Android foreground service) ────────────
  // The service only keeps this process alive + shows a notification;
  // all download/resolver logic is unchanged. Force-stopping the app
  // from Android Settings still kills in-flight downloads.
  static const MethodChannel _downloadChannel =
      MethodChannel('com.waiz.streammax/download_service');
  bool _foregroundServiceRunning = false;
  String _lastNotificationKey = '';

  void _notify() {
    downloadsNotifier.value = List.from(items);
    _syncForegroundService();
  }

  void _syncForegroundService() {
    if (!Platform.isAndroid) return;
    final active = items
        .where((i) =>
            i.status == DownloadStatus.downloading ||
            i.status == DownloadStatus.resolving)
        .toList();
    if (active.isEmpty) {
      if (_foregroundServiceRunning) {
        _foregroundServiceRunning = false;
        _lastNotificationKey = '';
        _downloadChannel.invokeMethod('stop').catchError((_) => null);
      }
      return;
    }
    final first = active.first;
    final percent = (first.progress * 100).round().clamp(0, 100);
    final title = active.length == 1
        ? 'Downloading ${first.movie.title}'
        : 'Downloading ${active.length} titles';
    final text = first.status == DownloadStatus.resolving
        ? 'Preparing download...'
        : '$percent% • ${first.speed}';
    // Throttle: key on title + integer percent + status only, NOT on the
    // speed text (which changes on every chunk). At most ~100 updates
    // per download reach Android.
    final key = '$title|$percent|${first.status}';
    if (_foregroundServiceRunning && key == _lastNotificationKey) return;
    _lastNotificationKey = key;
    final method = _foregroundServiceRunning ? 'update' : 'start';
    if (!_foregroundServiceRunning) {
      // First active download: ask Android to exempt StreamMax from
      // battery optimization (once), so OEM battery savers (Tecno/HiOS
      // etc.) are less likely to kill the download in the background.
      unawaited(_requestBatteryExemptionOnce());
    }
    _foregroundServiceRunning = true;
    _downloadChannel.invokeMethod(method, {
      'title': title,
      'text': text,
      'progress':
          first.status == DownloadStatus.resolving ? -1 : percent,
    }).catchError((_) => null);
  }

  Future<void> _requestBatteryExemptionOnce() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool('battery_exemption_requested') ?? false) return;
      await prefs.setBool('battery_exemption_requested', true);
      await _downloadChannel.invokeMethod('requestBatteryExemption');
    } catch (_) {}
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
        ((hostLower.endsWith('.r2.dev') ||
                hostLower.endsWith('.r2.cloudflarestorage.com') ||
                hostLower.endsWith('.workers.dev')) &&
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
        // HubCloud/HubDrive first: the HubCDN "Instant" files behind
        // these pages are dead (Googleusercontent 404, verified
        // 2026-12-18 on GOT S1/S2), HubCloud resolves to a live file.
        for (final pat in [
          RegExp(r'href=["\x27](https?://hubcloud\.[^"\x27]+)["\x27]', caseSensitive: false),
          RegExp(r'href=["\x27](https?://hubdrive\.[^"\x27]+)["\x27]', caseSensitive: false),
          RegExp(r'href=["\x27](https?://hubcdn\.[^"\x27]+)["\x27]', caseSensitive: false),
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
          // The live file sits on r2.cloudflarestorage.com (206 range
          // verified 2026-12-18); the workers.dev mirror on the same
          // page returns 403, so it must come last.
          RegExp(r'href=["\x27](https?://[^"\x27]+\.r2\.cloudflarestorage\.com/[^"\x27]+)["\x27]', caseSensitive: false),
          RegExp(r'href=["\x27](https?://[^"\x27]+\.r2\.dev/[^"\x27]+)["\x27]', caseSensitive: false),
          RegExp(r'href=["\x27](https?://[^"\x27]+\.(?:mp4|mkv)(?:\?[^"\x27]*)?)["\x27]', caseSensitive: false),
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
        RegExp(r'href=["\x27](https?://[^"\x27]+\.r2\.cloudflarestorage\.com/[^"\x27]+)["\x27]', caseSensitive: false),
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

  /// Shared head of every download start: duplicate / already-saved
  /// checks, the Wi-Fi Only gate, item creation and Firebase logging.
  /// Returns the ready item, or a [DownloadResult] the caller must return
  /// as-is when the download is blocked.
  Future<({DownloadItem? item, DownloadResult? blocked})> _prepareDownload(
    Movie movie, {
    String? downloadUrl,
    String? customTitle,
    String? customSize,
    bool ignoreWifiCheck = false,
    int? season,
    int? episode,
    String? episodeTitle,
  }) async {
    final isEpisode = season != null && episode != null;
    final itemKey =
        DownloadItem.keyFor(movie.id, season: season, episode: episode);

    // 1. Check duplicates / already completed (keyed by full episode identity)
    final existing =
        items.where((item) => item.key == itemKey).firstOrNull;
    if (existing != null) {
      if (existing.isCompleted &&
          existing.localPath != null &&
          File(existing.localPath!).existsSync() &&
          File(existing.localPath!).lengthSync() > 0) {
        return (
          item: null,
          blocked: const DownloadResult(
            outcome: DownloadOutcome.alreadyCompleted,
            message: 'Already saved offline in My Downloads.',
          ),
        );
      }
      if (existing.isActive && _activeTasks.containsKey(itemKey)) {
        return (
          item: null,
          blocked: const DownloadResult(
            outcome: DownloadOutcome.alreadyInProgress,
            message: 'Download is already in progress.',
          ),
        );
      }
      // Remove stale or failed previous record before restarting
      if (existing.status == DownloadStatus.failed ||
          existing.status == DownloadStatus.cancelled ||
          (existing.isCompleted &&
              (existing.localPath == null ||
                  !File(existing.localPath!).existsSync()))) {
        await removeDownload(movie.id, season: season, episode: episode);
      }
    }

    // 2. Enforce Wi-Fi Only setting
    if (!ignoreWifiCheck && SettingsService().wifiOnlyDownload) {
      final isWifi = await SettingsService().isWifiConnected();
      if (!isWifi) {
        return (
          item: null,
          blocked: const DownloadResult(
            outcome: DownloadOutcome.blockedWifiOnly,
            message:
                'Wi-Fi Only download is enabled. Connect to Wi-Fi or turn it off in Profile Settings.',
          ),
        );
      }
    }

    // Episodes keep the original show title on the stored Movie (MovieBox
    // searches by it on resume/retry); the episode label is shown via
    // DownloadItem.displayTitle instead.
    final displayMovie =
        !isEpisode && customTitle != null ? movie.copyWith(title: customTitle) : movie;

    final item = existing != null && existing.status == DownloadStatus.paused
        ? existing
        : DownloadItem(
            movie: displayMovie,
            seasonNumber: season,
            episodeNumber: episode,
            episodeTitle: episodeTitle,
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
      title: item.displayTitle,
      id: displayMovie.id.toString(),
    );

    return (item: item, blocked: null);
  }

  /// Starts or resumes a real persistent download. Returns an accurate [DownloadResult].
  /// Pass [season]/[episode] (+ [episodeTitle] label, e.g. 'S1 E2: Name')
  /// to download one episode of a series: it becomes a separate item with
  /// its own file (`movie_<id>_s<season>e<episode>.mp4`) and MovieBox is
  /// asked for that exact episode instead of always resolving S1E1.
  /// An HLS (.m3u8) source is downloaded as local segments (see
  /// [_downloadHls]), never saved as a bare playlist file.
  Future<DownloadResult> startDownload(
    Movie movie, {
    String? downloadUrl,
    String? customTitle,
    String? customSize,
    bool ignoreWifiCheck = false,
    int? season,
    int? episode,
    String? episodeTitle,
    bool isHindiAudio = false,
  }) async {
    final prepared = await _prepareDownload(
      movie,
      downloadUrl: downloadUrl,
      customTitle: customTitle,
      customSize: customSize,
      ignoreWifiCheck: ignoreWifiCheck,
      season: season,
      episode: episode,
      episodeTitle: episodeTitle,
    );
    if (prepared.blocked != null) return prepared.blocked!;
    final item = prepared.item!;

    try {
      final saveDir = await _getSaveDirectory();

      String? videoSource = item.sourceUrl ?? downloadUrl;
      if (videoSource != null && isIframeEmbedUrl(videoSource)) {
        videoSource = null;
      }

      // Resolve intermediate link if needed. An HLS playlist URL is already
      // the stream: do NOT run it through the HTML resolver (it would come
      // back empty and the source would be wrongly discarded).
      if (videoSource != null &&
          videoSource.isNotEmpty &&
          !isHlsPlaylistUrl(videoSource.split('#referer=').first)) {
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
            season: season ?? 1,
            episode: episode ?? 1,
            preferHindi: isHindiAudio || movie.prefersHindiDubByDefault,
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
            'No authorized direct download source found for "${item.displayTitle}".';
        _notify();
        await _saveToStorage();
        return DownloadResult(
          outcome: DownloadOutcome.noSourceAvailable,
          message: item.errorMessage!,
        );
      }

      item.sourceUrl = videoSource;
      // An HLS playlist is a stream, not a file: download its segments as
      // local files instead of saving the playlist itself as a corrupt .mp4.
      if (isHlsPlaylistUrl(cleanVideoSource)) {
        unawaited(_downloadHls(
          item,
          saveDir,
          cleanVideoSource,
          refererHeader,
          preferHindi: isHindiAudio || movie.prefersHindiDubByDefault,
        ));
        return const DownloadResult(
          outcome: DownloadOutcome.started,
          message: 'Download started.',
        );
      }

      return _downloadDirectFile(item, saveDir, cleanVideoSource, refererHeader);
    } catch (e) {
      debugPrint('[DownloadService] Download error: $e');
      _activeTasks.remove(item.key);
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

  /// Downloads one direct media file (MP4/MKV) with resume, progress,
  /// storage checks and integrity validation. Runs the byte stream in the
  /// background and returns "started" immediately, like before.
  Future<DownloadResult> _downloadDirectFile(
    DownloadItem item,
    Directory saveDir,
    String cleanUrl,
    String? refererHeader,
  ) async {
    final itemKey = item.key;
    try {
      final uri = Uri.parse(cleanUrl);
      final ext = uri.path.toLowerCase().endsWith('.mkv') ? 'mkv' : 'mp4';
      final finalPath = '${saveDir.path}/${item.fileBase}.$ext';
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
      _activeTasks[itemKey] = task;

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
        _activeTasks.remove(itemKey);
        item.status = DownloadStatus.failed;
        item.isCompleted = false;
        item.speed = 'HTTP ${response.statusCode}';
        // A streaming playlist slipped through as a media URL: report it
        // honestly as "no direct MP4" instead of a generic failure.
        final isHlsContent =
            (contentType ?? '').toLowerCase().contains('mpegurl');
        item.errorMessage = isHlsContent
            ? _noDirectMp4Message(item.isEpisode)
            : response.statusCode >= 400
                ? 'Server returned HTTP ${response.statusCode}.'
                : 'Invalid media content-type ($contentType).';
        _notify();
        await _saveToStorage();
        return DownloadResult(
          outcome: isHlsContent
              ? DownloadOutcome.noSourceAvailable
              : DownloadOutcome.failed,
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
          _activeTasks.remove(itemKey);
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
          await _closeTaskHandles(itemKey, task);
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
          await _closeTaskHandles(itemKey, task);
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
      _activeTasks.remove(itemKey);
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

  /// Downloads an HLS (.m3u8) stream as local files: the chosen variant's
  /// segments plus the matching audio rendition's segments, with a local
  /// playlist written so the offline player can play it. Runs in the
  /// background: callers return "started" immediately and the item is
  /// updated through the notifier. NEVER saves the bare playlist as a
  /// video file (that was the old corrupt-.mp4 bug).
  ///
  /// A paused HLS download restarts its segments from scratch on resume
  /// (the partial folder is deleted and re-downloaded); byte downloads
  /// keep their .part resume behaviour.
  Future<void> _downloadHls(
    DownloadItem item,
    Directory saveDir,
    String m3u8Url,
    String? refererHeader, {
    bool preferHindi = false,
  }) async {
    final itemKey = item.key;
    final client = http.Client();
    final task = _ActiveDownloadTask(client);
    _activeTasks[itemKey] = task;
    final hlsDir = Directory('${saveDir.path}/${item.fileBase}_hls');

    Future<void> fail(String message) async {
      _activeTasks.remove(itemKey);
      try {
        client.close();
      } catch (_) {}
      item.status = DownloadStatus.failed;
      item.isCompleted = false;
      item.progress = 0.0;
      item.speed = 'Unavailable';
      item.errorMessage = message;
      _notify();
      await _saveToStorage();
    }

    try {
      // A fresh attempt always starts from a clean folder.
      if (hlsDir.existsSync()) await hlsDir.delete(recursive: true);
      await hlsDir.create(recursive: true);

      Future<String?> fetchText(String url) async {
        final req = http.Request('GET', Uri.parse(url));
        req.headers['User-Agent'] = _webHeaders['User-Agent']!;
        if (refererHeader != null) {
          req.headers['Referer'] = refererHeader;
          // Browser XHR from the player page also sends Origin; some
          // stream hosts check it before serving the playlist.
          try {
            req.headers['Origin'] = Uri.parse(refererHeader).origin;
          } catch (_) {}
        }
        final res =
            await client.send(req).timeout(const Duration(seconds: 20));
        if (res.statusCode != 200) {
          debugPrint(
              '[DownloadService] HLS playlist HTTP ${res.statusCode}: $url');
          return null;
        }
        final bytes = await res.stream.toBytes();
        return utf8.decode(bytes, allowMalformed: true);
      }

      item.speed = 'Fetching playlist...';
      _notify();

      final masterText = await fetchText(m3u8Url);
      if (masterText == null || !masterText.contains('#EXTM3U')) {
        await fail(
            'Could not read the HLS playlist for "${item.displayTitle}". Try another server.');
        return;
      }
      if (_hlsLooksEncrypted(masterText)) {
        await fail(
            'This stream is encrypted and cannot be saved offline. Try another server.');
        return;
      }

      final parsed = _parseHlsMaster(masterText, m3u8Url);
      _HlsVariant? chosen;
      String? chosenAudioGroup;
      if (parsed.variants.isNotEmpty) {
        final sorted = List<_HlsVariant>.from(parsed.variants)
          ..sort((a, b) => b.bandwidth.compareTo(a.bandwidth));
        if (preferHindi) {
          final withHindi = sorted.where((v) =>
              v.audioGroup != null &&
              parsed.audio.any((a) =>
                  a.groupId == v.audioGroup &&
                  ((a.language ?? '').toLowerCase().contains('hin') ||
                      (a.name ?? '').toLowerCase().contains('hindi'))));
          chosen = withHindi.isNotEmpty ? withHindi.first : sorted.first;
        } else {
          chosen = sorted.first;
        }
        chosenAudioGroup = chosen.audioGroup;
      }

      final videoPlaylistUrl = chosen?.uri ?? m3u8Url;
      final videoText =
          chosen == null ? masterText : await fetchText(videoPlaylistUrl);
      if (videoText == null || !videoText.contains('#EXTM3U')) {
        await fail(
            'Could not read the video playlist for "${item.displayTitle}". Try another server.');
        return;
      }
      if (_hlsLooksEncrypted(videoText)) {
        await fail(
            'This stream is encrypted and cannot be saved offline. Try another server.');
        return;
      }
      final video = _parseHlsMedia(videoText, videoPlaylistUrl);
      if (video.segmentUris.isEmpty) {
        await fail(
            'The playlist for "${item.displayTitle}" has no video segments. Try another server.');
        return;
      }

      // Audio rendition for the chosen variant's group (a separate audio
      // track, e.g. Hindi/Urdu alongside the video).
      _HlsAudioRendition? audioChoice;
      _HlsMediaPlaylist? audio;
      if (chosenAudioGroup != null) {
        final group =
            parsed.audio.where((a) => a.groupId == chosenAudioGroup).toList();
        if (group.isNotEmpty) {
          if (preferHindi) {
            audioChoice = group
                    .where((a) =>
                        (a.language ?? '').toLowerCase().contains('hin') ||
                        (a.name ?? '').toLowerCase().contains('hindi'))
                    .firstOrNull ??
                group.where((a) => a.isDefault).firstOrNull ??
                group.first;
          } else {
            audioChoice =
                group.where((a) => a.isDefault).firstOrNull ?? group.first;
          }
          final audioText = await fetchText(audioChoice.uri);
          if (audioText != null &&
              audioText.contains('#EXTM3U') &&
              !_hlsLooksEncrypted(audioText)) {
            final parsedAudio = _parseHlsMedia(audioText, audioChoice.uri);
            if (parsedAudio.segmentUris.isNotEmpty) audio = parsedAudio;
          } else {
            debugPrint(
                '[DownloadService] HLS audio playlist unavailable, continuing video-only.');
          }
        }
      }

      var totalSegments = video.segmentUris.length +
          (audio?.segmentUris.length ?? 0) +
          (video.mapUri != null ? 1 : 0) +
          (audio?.mapUri != null ? 1 : 0);
      if (totalSegments <= 0) totalSegments = 1;
      var doneSegments = 0;
      var receivedBytes = 0;

      Future<bool> fetchSegment(String url, File out) async {
        final req = http.Request('GET', Uri.parse(url));
        req.headers['User-Agent'] = _webHeaders['User-Agent']!;
        if (refererHeader != null) {
          req.headers['Referer'] = refererHeader;
          try {
            req.headers['Origin'] = Uri.parse(refererHeader).origin;
          } catch (_) {}
        }
        final res =
            await client.send(req).timeout(const Duration(seconds: 25));
        if (res.statusCode != 200 && res.statusCode != 206) return false;
        final bytes = await res.stream.toBytes();
        if (bytes.isEmpty) return false;
        // A CDN error page is HTML (first byte '<'); a real segment never
        // starts that way (.ts starts with 0x47, fMP4 with a box size).
        if (bytes[0] == 0x3C) return false;
        await out.writeAsBytes(bytes);
        receivedBytes += bytes.length;
        return true;
      }

      void bumpProgress() {
        item.progress = (doneSegments / totalSegments).clamp(0.0, 0.99);
        item.receivedBytes = receivedBytes;
        item.speed = 'Segment $doneSegments/$totalSegments';
        item.size = _formatBytes(receivedBytes, 0);
        _notify();
      }

      String? localMapName;
      if (video.mapUri != null) {
        final ok = await fetchSegment(
            video.mapUri!, File('${hlsDir.path}/init.mp4'));
        if (!ok) {
          await fail(
              'Could not download the video header for "${item.displayTitle}". Try another server.');
          return;
        }
        localMapName = 'init.mp4';
        doneSegments++;
      }
      String? localAudioMapName;
      if (audio?.mapUri != null) {
        final ok = await fetchSegment(
            audio!.mapUri!, File('${hlsDir.path}/init-audio.mp4'));
        if (ok) {
          localAudioMapName = 'init-audio.mp4';
          doneSegments++;
        }
      }

      item.status = DownloadStatus.downloading;
      item.totalBytes = 0;
      item.speed = 'Downloading HLS segments...';
      _notify();

      // Segments download 8-at-a-time: one-by-one over a slow CDN took
      // far too long for a full episode (1702 segments). Order on disk
      // is by index, so parallelism does not affect playback.
      Future<bool> downloadSegments(
          List<String> uris, String prefix) async {
        var next = 0;
        var failed = false;
        Future<void> worker() async {
          while (!failed &&
              !task.cancelRequested &&
              !task.pauseRequested) {
            final i = next++;
            if (i >= uris.length) return;
            final name = '${prefix}_${i.toString().padLeft(3, '0')}.ts';
            var ok = false;
            for (var attempt = 0; attempt < 3 && !ok; attempt++) {
              try {
                ok = await fetchSegment(
                    uris[i], File('${hlsDir.path}/$name'));
              } catch (_) {
                ok = false;
              }
              if (!ok && attempt < 2) {
                await Future.delayed(
                    Duration(milliseconds: 500 * (attempt + 1)));
              }
            }
            if (!ok) {
              failed = true;
              return;
            }
            doneSegments++;
            bumpProgress();
          }
        }

        await Future.wait(List.generate(8, (_) => worker()));
        return !failed;
      }

      final videoOk = await downloadSegments(video.segmentUris, 'seg');
      if (task.cancelRequested) {
        await _safeDeleteDir(hlsDir);
        return;
      }
      if (task.pauseRequested) {
        item.status = DownloadStatus.paused;
        item.isCompleted = false;
        item.speed = 'Paused';
        _notify();
        await _saveToStorage();
        return;
      }
      if (!videoOk) {
        await fail(
            'A video segment failed to download for "${item.displayTitle}". Try another server.');
        return;
      }

      final audioPl = audio;
      if (audioPl != null) {
        final audioOk = await downloadSegments(audioPl.segmentUris, 'aud');
        if (task.cancelRequested) {
          await _safeDeleteDir(hlsDir);
          return;
        }
        if (task.pauseRequested) {
          item.status = DownloadStatus.paused;
          item.isCompleted = false;
          item.speed = 'Paused';
          _notify();
          await _saveToStorage();
          return;
        }
        if (!audioOk) {
          // A failed audio segment must not kill a good video download:
          // keep the video and drop the audio track.
          debugPrint(
              '[DownloadService] HLS audio segment failed, dropping audio track.');
          audio = null;
        }
      }

      // Local playlists pointing at the downloaded segments.
      final videoLines = <String>[
        '#EXTM3U',
        '#EXT-X-VERSION:3',
        '#EXT-X-TARGETDURATION:${video.targetDuration}',
        '#EXT-X-MEDIA-SEQUENCE:0',
        if (localMapName != null) '#EXT-X-MAP:URI="$localMapName"',
      ];
      for (var i = 0; i < video.segmentUris.length; i++) {
        videoLines.add(
            '#EXTINF:${video.segmentDurations[i].toStringAsFixed(3)},');
        videoLines.add('seg_${i.toString().padLeft(3, '0')}.ts');
      }
      if (video.endList) videoLines.add('#EXT-X-ENDLIST');
      await File('${hlsDir.path}/video.m3u8')
          .writeAsString(videoLines.join('\n'));

      String? audioName;
      if (audio != null) {
        final audioLines = <String>[
          '#EXTM3U',
          '#EXT-X-VERSION:3',
          '#EXT-X-TARGETDURATION:${audio.targetDuration}',
          '#EXT-X-MEDIA-SEQUENCE:0',
          if (localAudioMapName != null)
            '#EXT-X-MAP:URI="$localAudioMapName"',
        ];
        for (var i = 0; i < audio.segmentUris.length; i++) {
          audioLines.add(
              '#EXTINF:${audio.segmentDurations[i].toStringAsFixed(3)},');
          audioLines.add('aud_${i.toString().padLeft(3, '0')}.ts');
        }
        if (audio.endList) audioLines.add('#EXT-X-ENDLIST');
        await File('${hlsDir.path}/audio.m3u8')
            .writeAsString(audioLines.join('\n'));
        audioName = audioChoice?.name ?? audioChoice?.language ?? 'Audio';
      }

      final masterLines = <String>['#EXTM3U', '#EXT-X-VERSION:3'];
      if (audio != null) {
        masterLines.add(
            '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="${_escapeHlsAttr(audioName ?? 'Audio')}",DEFAULT=YES,AUTOSELECT=YES,URI="audio.m3u8"');
      }
      final streamInf = StringBuffer(
          '#EXT-X-STREAM-INF:BANDWIDTH=${chosen?.bandwidth ?? 0}');
      if (chosen?.resolution != null) {
        streamInf.write(',RESOLUTION=${chosen!.resolution}');
      }
      if (chosen?.codecs != null) {
        streamInf.write(',CODECS="${chosen!.codecs}"');
      }
      if (audio != null) streamInf.write(',AUDIO="audio"');
      masterLines.add(streamInf.toString());
      masterLines.add('video.m3u8');
      await File('${hlsDir.path}/playlist.m3u8')
          .writeAsString(masterLines.join('\n'));

      item.progress = 1.0;
      item.isCompleted = true;
      item.status = DownloadStatus.completed;
      item.speed = 'Completed';
      item.size = _formatBytes(receivedBytes, receivedBytes);
      item.totalBytes = receivedBytes;
      item.localPath = '${hlsDir.path}/playlist.m3u8';
      item.sourceUrl = m3u8Url;
      item.errorMessage = null;
      _notify();
      await _saveToStorage();
    } catch (e) {
      // pauseDownload closes the client mid-fetch: that is a pause, not a
      // failure. Cancel is handled by the flag checks above / removeDownload.
      if (task.pauseRequested) {
        item.status = DownloadStatus.paused;
        item.isCompleted = false;
        item.speed = 'Paused';
        _notify();
        await _saveToStorage();
        return;
      }
      if (task.cancelRequested) {
        await _safeDeleteDir(hlsDir);
        return;
      }
      debugPrint('[DownloadService] HLS download error: $e');
      await fail('Download failed: $e');
    } finally {
      _activeTasks.remove(itemKey);
    }
  }

  /// Downloads from ONE specific server the user picked (e.g. the server
  /// currently playing in the player). [server] == null means "Auto": the
  /// existing MovieBox / providers fallback in [startDownload].
  ///
  /// Resolution for the chosen server, in order:
  /// 1. the server URL itself is a direct file (.mp4/.mkv) -> download it;
  /// 2. the server URL itself is an HLS playlist (.m3u8) -> download its
  ///    segments ([_downloadHls]);
  /// 3. the server is an embed page (VidLink / VidSrc / AutoEmbed...) ->
  ///    try the existing [resolveDirectMediaUrl] extraction; a direct file
  ///    found that way is downloaded, otherwise the download fails with an
  ///    honest per-server message naming that server and suggesting
  ///    another one. Embed players usually have no extractable file.
  Future<DownloadResult> startDownloadFromServer(
    Movie movie,
    StreamServer? server, {
    int? season,
    int? episode,
    String? episodeTitle,
    bool isHindiAudio = false,
    bool ignoreWifiCheck = false,
  }) async {
    if (server == null) {
      return startDownload(
        movie,
        season: season,
        episode: episode,
        episodeTitle: episodeTitle,
        ignoreWifiCheck: ignoreWifiCheck,
      );
    }

    final prepared = await _prepareDownload(
      movie,
      downloadUrl: server.url,
      season: season,
      episode: episode,
      episodeTitle: episodeTitle,
      ignoreWifiCheck: ignoreWifiCheck,
    );
    if (prepared.blocked != null) return prepared.blocked!;
    final item = prepared.item!;
    final serverName = server.name;

    try {
      final saveDir = await _getSaveDirectory();
      final hashSplit = server.url.split('#referer=');
      final cleanServerUrl = hashSplit.first.trim();
      final refererHeader =
          hashSplit.length > 1 && hashSplit[1].trim().isNotEmpty
              ? hashSplit[1].trim()
              : null;

      if (!isValidHttpUrl(cleanServerUrl)) {
        item.status = DownloadStatus.failed;
        item.isCompleted = false;
        item.progress = 0.0;
        item.speed = 'Unavailable';
        item.errorMessage =
            '"$serverName" has no usable stream URL. Try another server.';
        _notify();
        await _saveToStorage();
        return DownloadResult(
          outcome: DownloadOutcome.noSourceAvailable,
          message: item.errorMessage!,
        );
      }

      // 1. Direct file on the server itself (e.g. MovieBox direct MP4).
      if (_looksLikeDirectMediaUrl(cleanServerUrl) &&
          !isIframeEmbedUrl(cleanServerUrl)) {
        item.sourceUrl = server.url;
        return await _downloadDirectFile(item, saveDir, cleanServerUrl, refererHeader);
      }

      // 2. The server IS an HLS playlist (e.g. NetMirror / VidLink HLS).
      if (isHlsPlaylistUrl(cleanServerUrl)) {
        item.sourceUrl = server.url;
        item.speed = 'Downloading from $serverName...';
        _notify();
        unawaited(_downloadHls(
          item,
          saveDir,
          cleanServerUrl,
          refererHeader,
          preferHindi: isHindiAudio || movie.prefersHindiDubByDefault,
        ));
        return DownloadResult(
          outcome: DownloadOutcome.started,
          message: 'Download started from $serverName.',
        );
      }

      // 3. Embed page: try to extract a direct file from it.
      item.speed = 'Checking $serverName for a direct file...';
      _notify();
      String? extracted;
      try {
        extracted = await resolveDirectMediaUrl(server.url)
            .timeout(const Duration(seconds: 20), onTimeout: () => null);
      } catch (e) {
        debugPrint('[DownloadService] Server extraction failed: $e');
        extracted = null;
      }

      final extractedParts = extracted?.split('#referer=') ?? const <String>[];
      final cleanExtracted =
          extractedParts.isNotEmpty ? extractedParts.first.trim() : null;
      final extractedReferer = extractedParts.length > 1 &&
              extractedParts[1].trim().isNotEmpty
          ? extractedParts[1].trim()
          : refererHeader;

      if (cleanExtracted != null && isValidHttpUrl(cleanExtracted)) {
        if (isHlsPlaylistUrl(cleanExtracted)) {
          item.sourceUrl = extracted;
          unawaited(_downloadHls(
            item,
            saveDir,
            cleanExtracted,
            extractedReferer,
            preferHindi: isHindiAudio || movie.prefersHindiDubByDefault,
          ));
          return DownloadResult(
            outcome: DownloadOutcome.started,
            message: 'Download started from $serverName.',
          );
        }
        if (_looksLikeDirectMediaUrl(cleanExtracted) ||
            !isIframeEmbedUrl(cleanExtracted)) {
          item.sourceUrl = extracted;
          return await _downloadDirectFile(
              item, saveDir, cleanExtracted, extractedReferer);
        }
      }

      // Nothing downloadable from this server — say so honestly, naming
      // the server, instead of the old generic "no source" line.
      item.status = DownloadStatus.failed;
      item.isCompleted = false;
      item.progress = 0.0;
      item.speed = 'Unavailable';
      item.errorMessage =
          '"$serverName" has no direct download file — it only streams in the player. Try another server.';
      _notify();
      await _saveToStorage();
      return DownloadResult(
        outcome: DownloadOutcome.noSourceAvailable,
        message: item.errorMessage!,
      );
    } catch (e) {
      debugPrint('[DownloadService] Server download error: $e');
      _activeTasks.remove(item.key);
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

  /// Queues every episode of one season for download, one at a time: each
  /// episode's source is resolved (MovieBox with the right season/episode,
  /// then providers) before the next one starts. The byte downloads then
  /// run concurrently as independent items in My Downloads, like any other
  /// download. Returns an honest per-episode summary — episodes with no
  /// direct MP4 source are listed, never silently skipped or faked.
  /// [serverIndex] downloads the whole season from one server: the server
  /// URL embeds the episode, so the same list position is regenerated for
  /// every episode (see [ApiService.generateServers]). [server] only names
  /// the server in the summary; pass both together, or neither for Auto.
  Future<SeasonDownloadResult> startSeasonDownload(
    Movie movie, {
    required int seasonNumber,
    required List<Episode> episodes,
    StreamServer? server,
    int? serverIndex,
    bool isHindiAudio = false,
  }) async {
    var started = 0;
    var already = 0;
    final unavailable = <String>[];
    final failed = <String>[];
    var blocked = false;
    var stopQueue = false;

    for (final ep in episodes) {
      final label = 'S$seasonNumber E${ep.episodeNumber}';
      final DownloadResult result;
      if (serverIndex != null) {
        final epServers = ApiService.generateServers(
          movie.id,
          isTv: movie.mediaType == 'tv',
          season: seasonNumber,
          episode: ep.episodeNumber,
          isHindiAudio: isHindiAudio,
          originalLanguage: movie.originalLanguage,
          imdbId: movie.imdbId,
        );
        final epServer = (serverIndex >= 0 && serverIndex < epServers.length)
            ? epServers[serverIndex]
            : null;
        result = epServer == null
            ? await startDownload(
                movie,
                season: seasonNumber,
                episode: ep.episodeNumber,
                episodeTitle: '$label: ${ep.name}',
              )
            : await startDownloadFromServer(
                movie,
                epServer,
                season: seasonNumber,
                episode: ep.episodeNumber,
                episodeTitle: '$label: ${ep.name}',
                isHindiAudio: isHindiAudio,
              );
      } else {
        result = await startDownload(
          movie,
          season: seasonNumber,
          episode: ep.episodeNumber,
          episodeTitle: '$label: ${ep.name}',
        );
      }
      switch (result.outcome) {
        case DownloadOutcome.started:
          started++;
        case DownloadOutcome.alreadyCompleted:
        case DownloadOutcome.alreadyInProgress:
          already++;
        case DownloadOutcome.noSourceAvailable:
          unavailable.add(label);
        case DownloadOutcome.blockedWifiOnly:
          blocked = true;
        case DownloadOutcome.insufficientStorage:
          failed.add('$label (low storage)');
          stopQueue = true;
        case DownloadOutcome.failed:
          failed.add(label);
      }
      if (blocked || stopQueue) break;
    }

    return SeasonDownloadResult(
      seasonNumber: seasonNumber,
      total: episodes.length,
      started: started,
      already: already,
      unavailable: unavailable,
      failed: failed,
      blockedWifiOnly: blocked,
      serverName: server?.name,
    );
  }

  Future<void> _closeTaskHandles(String itemKey, _ActiveDownloadTask task) async {
    try {
      await task.sink?.flush();
      await task.sink?.close();
    } catch (_) {}
    task.client.close();
    _activeTasks.remove(itemKey);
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

  Future<void> pauseDownload(int movieId, {int? season, int? episode}) async {
    final key = DownloadItem.keyFor(movieId, season: season, episode: episode);
    final task = _activeTasks[key];
    final item = items.where((i) => i.key == key).firstOrNull;
    if (task != null) {
      task.pauseRequested = true;
      await task.subscription?.cancel();
      await _closeTaskHandles(key, task);
    }
    if (item != null && !item.isCompleted) {
      item.status = DownloadStatus.paused;
      item.speed = 'Paused';
      _notify();
      await _saveToStorage();
    }
  }

  Future<DownloadResult> resumeDownload(int movieId,
      {int? season, int? episode}) async {
    final key = DownloadItem.keyFor(movieId, season: season, episode: episode);
    final item = items.where((i) => i.key == key).firstOrNull;
    if (item == null) {
      return const DownloadResult(
        outcome: DownloadOutcome.failed,
        message: 'Download item not found.',
      );
    }
    return startDownload(
      item.movie,
      downloadUrl: item.sourceUrl,
      season: item.seasonNumber,
      episode: item.episodeNumber,
      episodeTitle: item.episodeTitle,
    );
  }

  Future<DownloadResult> retryDownload(int movieId,
      {int? season, int? episode}) async {
    final key = DownloadItem.keyFor(movieId, season: season, episode: episode);
    final item = items.where((i) => i.key == key).firstOrNull;
    if (item == null) {
      return const DownloadResult(
        outcome: DownloadOutcome.failed,
        message: 'Download item not found.',
      );
    }
    final movie = item.movie;
    final src = item.sourceUrl;
    final epSeason = item.seasonNumber;
    final epNumber = item.episodeNumber;
    final epTitle = item.episodeTitle;
    final freshUrl =
        (src != null && src.contains('hakunaymatata.com')) ? null : src;
    await removeDownload(movieId, season: epSeason, episode: epNumber);
    return startDownload(
      movie,
      downloadUrl: freshUrl,
      season: epSeason,
      episode: epNumber,
      episodeTitle: epTitle,
    );
  }

  Future<void> cancelDownload(int movieId, {int? season, int? episode}) async {
    final key = DownloadItem.keyFor(movieId, season: season, episode: episode);
    final task = _activeTasks[key];
    if (task != null) {
      task.cancelRequested = true;
      await task.subscription?.cancel();
      await _closeTaskHandles(key, task);
    }
    await removeDownload(movieId, season: season, episode: episode);
  }

  /// Remove downloaded item and safely clean up final or `.part` files on storage.
  Future<void> removeDownload(int movieId, {int? season, int? episode}) async {
    final key = DownloadItem.keyFor(movieId, season: season, episode: episode);
    final task = _activeTasks[key];
    if (task != null) {
      task.cancelRequested = true;
      await task.subscription?.cancel();
      await _closeTaskHandles(key, task);
    }

    final itemToRemove =
        items.where((item) => item.key == key).firstOrNull;
    if (itemToRemove?.localPath != null) {
      final lp = itemToRemove!.localPath!;
      await _safeDeleteFile(File(lp));
      await _safeDeleteFile(File('$lp.part'));
      // HLS downloads live in a folder (<fileBase>_hls/playlist.m3u8 +
      // segments): remove the whole folder, never just the playlist.
      if (lp.toLowerCase().endsWith('.m3u8')) {
        final parent = File(lp).parent;
        if (parent.path.endsWith('_hls')) {
          await _safeDeleteDir(parent);
        }
      }
    }

    try {
      final saveDir = await _getSaveDirectory();
      final base =
          DownloadItem.fileBaseFor(movieId, season: season, episode: episode);
      await _safeDeleteFile(File('${saveDir.path}/$base.mp4.part'));
      await _safeDeleteFile(File('${saveDir.path}/$base.mkv.part'));
    } catch (_) {}

    downloadsNotifier.value =
        items.where((item) => item.key != key).toList();
    await _saveToStorage();
  }
}
