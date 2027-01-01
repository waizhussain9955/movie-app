import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/movie.dart';
import 'api_service.dart';
import 'server_config_service.dart';
import '../providers/provider.dart';
import 'firebase_service.dart';
import 'moviebox_service.dart';
import 'settings_service.dart';
import 'download_resume_logic.dart';

// Safe scalar parsers for stored download records (finding 89):
// a field with an unexpected type degrades to a default instead
// of throwing and dropping the whole record on restore.
bool _dlSafeBool(Object? value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) return value.trim().toLowerCase() == 'true';
  return false;
}

String? _dlSafeString(Object? value) {
  if (value is String) return value;
  if (value is num || value is bool) return value.toString();
  return null;
}

int? _dlSafeIntOrNull(Object? value) {
  if (value is num) return value.toInt();
  if (value is String) {
    final text = value.trim();
    return int.tryParse(text) ?? double.tryParse(text)?.toInt();
  }
  return null;
}

double _dlSafeDouble(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value.trim()) ?? 0.0;
  return 0.0;
}

enum DownloadStatus {
  resolving,
  queued,
  downloading,
  paused,
  completed,
  failed,
  cancelled,
}

/// Finding 289: whether saved downloads have been restored yet,
/// so My Downloads can tell "still loading" and "restore failed"
/// apart from "genuinely no downloads".
enum DownloadRestoreState { loading, ready, error }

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

  /// Episodes never attempted because the season queue was
  /// cancelled (finding 74).
  final int cancelled;

  /// Another season queue was already running; nothing was queued.
  final bool alreadyRunning;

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
    this.cancelled = 0,
    this.alreadyRunning = false,
  });

  /// One-line summary for a SnackBar: never claims episodes downloaded
  /// when they did not.
  String get message {
    if (alreadyRunning) {
      return 'A season download is already queueing. Cancel it from My Downloads first.';
    }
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
    if (cancelled > 0) parts.add('$cancelled cancelled');
    if (parts.isEmpty) return 'Nothing to download for Season $seasonNumber.';
    return parts.join(' • ');
  }
}

class DownloadItem {
  // Not final: finding 88 backfill replaces it with a copy that
  // carries imdbId for records saved before imdbId was stored.
  Movie movie;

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

  /// Non-failure note shown with a completed download, e.g.
  /// "subtitles nahi aaye" when an HLS subtitle track could not
  /// be saved (finding 76). The download itself still completed.
  String? note;
  int receivedBytes;
  int totalBytes;
  bool isHindiAudio; // Finding 144: persisted preference.
  String? preferredQuality; // Abdul: retry/resume quality bhi wahi rahe.
  int autoRetryCount;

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
    this.note,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.isHindiAudio = false,
    this.preferredQuality,
    this.autoRetryCount = 0,
  }) : status = status ??
            (isCompleted ? DownloadStatus.completed : DownloadStatus.resolving);

  bool get isEpisode => seasonNumber != null && episodeNumber != null;

  /// Identity key used for lookups, active-task tracking and the file name.
  // Finding 185: mediaType in identity. Movie keys keep the
  // legacy form (existing files/items migrate untouched); TV
  // keys are prefixed so same numeric TMDB ids cannot collide.
  static String keyFor(int movieId,
          {int? season,
          int? episode,
          String mediaType = 'movie',
          bool? isHindiAudio}) =>
      '${mediaType == 'tv' ? 'tv_' : ''}$movieId'
      '${season != null && episode != null ? '_s${season}e$episode' : ''}'
      '${isHindiAudio == null ? '' : isHindiAudio ? '_hi' : '_en'}';

  String get key =>
      keyFor(movie.id,
          season: seasonNumber,
          episode: episodeNumber,
          mediaType: movie.mediaType,
          isHindiAudio: isHindiAudio);

  /// Base file name (without extension) for this item.
  static String fileBaseFor(int movieId,
          {int? season,
          int? episode,
          String mediaType = 'movie',
          bool? isHindiAudio}) =>
      'movie_${keyFor(movieId, season: season, episode: episode, mediaType: mediaType, isHindiAudio: isHindiAudio)}';

  String get fileBase =>
      fileBaseFor(movie.id,
          season: seasonNumber,
          episode: episodeNumber,
          mediaType: movie.mediaType,
          isHindiAudio: isHindiAudio);

  /// Title shown in My Downloads. Episodes show the show title plus their
  /// season/episode label so they are distinguishable at a glance. The
  /// stored [movie] keeps the original show title, so MovieBox search on
  /// resume/retry still matches the right title.
  String get displayTitle {
    final language = isHindiAudio ? 'Hindi' : 'English';
    if (!isEpisode) return '${movie.title} • $language';
    final label = episodeTitle != null && episodeTitle!.isNotEmpty
        ? episodeTitle!
        : 'Season $seasonNumber Episode $episodeNumber';
    return '${movie.title} — $label • ${isHindiAudio ? 'Hindi' : 'English'}';
  }

  bool get isResolving => status == DownloadStatus.resolving;
  bool get isFailed => status == DownloadStatus.failed;
  bool get isPaused => status == DownloadStatus.paused;
  bool get isQueued => status == DownloadStatus.queued;
  bool get isActive =>
      status == DownloadStatus.resolving ||
      status == DownloadStatus.queued ||
      status == DownloadStatus.downloading;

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
        'note': note,
        'receivedBytes': receivedBytes,
        'totalBytes': totalBytes,
        'isHindiAudio': isHindiAudio,
        'preferredQuality': preferredQuality,
        'autoRetryCount': autoRetryCount,
      };

  factory DownloadItem.fromJson(Map<String, dynamic> json) {
    final isDone = _dlSafeBool(json['isCompleted']);
    final statusName = _dlSafeString(json['status']);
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
        parsedStatus == DownloadStatus.queued ||
        parsedStatus == DownloadStatus.downloading) {
      parsedStatus = DownloadStatus.paused;
    }

    final rawMovie = json['movie'];
    return DownloadItem(
      movie: Movie.fromJson(rawMovie is Map
          ? rawMovie.map((k, v) => MapEntry(k.toString(), v))
          : <String, dynamic>{}),
      seasonNumber: _dlSafeIntOrNull(json['seasonNumber']),
      episodeNumber: _dlSafeIntOrNull(json['episodeNumber']),
      episodeTitle: _dlSafeString(json['episodeTitle']),
      progress:
          isDone ? 1.0 : _dlSafeDouble(json['progress']).clamp(0.0, 1.0),
      isCompleted: isDone && parsedStatus == DownloadStatus.completed,
      status: parsedStatus,
      speed: _dlSafeString(json['speed']) ?? (isDone ? 'Completed' : 'Paused'),
      size: _dlSafeString(json['size']) ?? 'Unknown',
      localPath: _dlSafeString(json['localPath']),
      sourceUrl: _dlSafeString(json['sourceUrl']),
      errorMessage: _dlSafeString(json['errorMessage']),
      note: _dlSafeString(json['note']),
      receivedBytes: _dlSafeIntOrNull(json['receivedBytes']) ?? 0,
      totalBytes: _dlSafeIntOrNull(json['totalBytes']) ?? 0,
      isHindiAudio: _dlSafeBool(json['isHindiAudio']),
      preferredQuality: _dlSafeString(json['preferredQuality']),
      autoRetryCount: _dlSafeIntOrNull(json['autoRetryCount']) ?? 0,
    );
  }
}

/// Finding 292: My Downloads display order. New downloads were
/// appended to the stored list, so the active download sat at the
/// very bottom and the user had to scroll to see its progress.
/// Display-only ordering (stored order untouched): active first
/// (resolving/queued/downloading), then paused/failed (need the
/// user's attention), completed/cancelled last; newest first
/// inside each group.
List<DownloadItem> orderedDownloadsForDisplay(List<DownloadItem> items) {
  int rank(DownloadItem item) {
    if (item.isActive) return 0;
    if (item.isPaused || item.isFailed) return 1;
    return 2;
  }

  final indexed = <(int, DownloadItem)>[
    for (var i = 0; i < items.length; i++) (i, items[i]),
  ];
  indexed.sort((a, b) {
    final byRank = rank(a.$2).compareTo(rank(b.$2));
    if (byRank != 0) return byRank;
    return b.$1.compareTo(a.$1); // newest first inside the group
  });
  return [for (final entry in indexed) entry.$2];
}

class _ActiveDownloadTask {
  http.Client? client;
  StreamSubscription<List<int>>? subscription;
  IOSink? sink;
  bool cancelRequested = false;
  bool pauseRequested = false;

  /// Finding 73: this task currently holds one of the global
  /// parallel byte-download slots. Released exactly once (the flag
  /// makes release idempotent across pause/cancel/done/error).
  bool slotHeld = false;

  _ActiveDownloadTask([this.client]);
}

/// One download waiting for a byte-download slot (finding 73).
class _ByteSlotWaiter {
  final String key;
  final _ActiveDownloadTask task;
  final Completer<void> completer = Completer<void>();
  _ByteSlotWaiter(this.key, this.task);
}

/// Result of verifying a completed download on disk (finding 75).
enum _CompletedCheck { ok, missing, truncated }

/// One variant stream listed in an HLS master playlist (#EXT-X-STREAM-INF).
class _HlsVariant {
  final String uri; // absolute URL of the variant media playlist
  final int bandwidth;
  final String? resolution;
  final String? codecs;
  final String? audioGroup;
  final String? subtitlesGroup;

  const _HlsVariant({
    required this.uri,
    required this.bandwidth,
    this.resolution,
    this.codecs,
    this.audioGroup,
    this.subtitlesGroup,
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

/// One subtitle rendition from an HLS master playlist
/// (#EXT-X-MEDIA TYPE=SUBTITLES, finding 76).
class _HlsSubtitleRendition {
  final String groupId;
  final String? language;
  final String? name;
  final bool isDefault;
  final bool isForced;
  final String uri; // absolute URL of the subtitle media playlist

  const _HlsSubtitleRendition({
    required this.groupId,
    this.language,
    this.name,
    required this.isDefault,
    required this.isForced,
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
    'vidfast.',
    'nxsha.space',
    'vidzee.wtf',
    'vidsrc.sh',
    'videasy.org',
    'vidsrc.cc',
    'videasy.net',
    'vidsrc.buzz',
    '2embed.',
    'smashystream.',
    'multiembed.mov',
    'embed.su',
    'streamingnow.mov',
  ];

  final ValueNotifier<List<DownloadItem>> downloadsNotifier =
      ValueNotifier<List<DownloadItem>>([]);
  // Finding 289: starts at loading; init() moves it to ready or
  // error. Retry calls init() again after a failure.
  final ValueNotifier<DownloadRestoreState> restoreStateNotifier =
      ValueNotifier<DownloadRestoreState>(DownloadRestoreState.loading);
  List<DownloadItem> get items => downloadsNotifier.value;
  bool _isInitialized = false;
  Future<void>? _initFuture; // A1 single-flight background init

  final Map<String, _ActiveDownloadTask> _activeTasks = {};

  /// Keys currently inside [_prepareDownload] (Finding 38): reserved
  /// synchronously before any await so a double-tap / auto-resume
  /// race can never start the same download twice.
  final Set<String> _preparingKeys = {};

  /// Pause tapped while [_prepareDownload] is still awaiting (Wi-Fi
  /// check / storage save) and no active task exists yet. Without
  /// this the tap was lost and the download started anyway.
  final Set<String> _pauseDuringPrepare = {};

  // ── Finding 73: global byte-download concurrency limit ────────
  // At most this many downloads move bytes at once (direct streams
  // and HLS segment workers alike); the rest wait as Queued.
  static const int maxParallelByteDownloads = 2;
  int _byteSlotsInUse = 0;
  final List<_ByteSlotWaiter> _byteSlotWaiters = [];

  bool _tryAcquireByteSlot(_ActiveDownloadTask task) {
    if (task.slotHeld) return true;
    if (_byteSlotsInUse < maxParallelByteDownloads &&
        _byteSlotWaiters.isEmpty) {
      _byteSlotsInUse++;
      task.slotHeld = true;
      return true;
    }
    return false;
  }

  /// Hands free slots to queued waiters, oldest first. Called on
  /// every release and by the waiter watchdog, so a lost wake-up
  /// can never leave a download Queued while a slot sits free
  /// (screenshot: 'Queued - will start automatically' atki hui).
  void _pumpByteSlotWaiters() {
    while (_byteSlotsInUse < maxParallelByteDownloads &&
        _byteSlotWaiters.isNotEmpty) {
      final waiter = _byteSlotWaiters.removeAt(0);
      if (waiter.task.cancelRequested || waiter.task.pauseRequested) {
        if (!waiter.completer.isCompleted) waiter.completer.complete();
        continue;
      }
      _byteSlotsInUse++;
      waiter.task.slotHeld = true;
      if (!waiter.completer.isCompleted) waiter.completer.complete();
    }
    for (var i = 0; i < _byteSlotWaiters.length; i++) {
      final queuedItem =
          items.where((e) => e.key == _byteSlotWaiters[i].key).firstOrNull;
      if (queuedItem != null &&
          queuedItem.status == DownloadStatus.queued) {
        queuedItem.speed =
            'Queued ${i + 1} - pehle wale ke baad start hoga';
      }
    }
  }

  /// Waits (as Queued) for a byte slot. Returns false when the
  /// download was paused/cancelled/removed while waiting; the slot
  /// is then already released and nothing must start.
  Future<bool> _waitForByteSlot(
      DownloadItem item, _ActiveDownloadTask task) async {
    // Pause/Cancel tapped before the waiter even registered must
    // not acquire a free slot and start anyway / resurrect a
    // removed download.
    if (task.cancelRequested ||
        task.pauseRequested ||
        !items.contains(item)) {
      return false;
    }
    if (_tryAcquireByteSlot(task)) return true;
    item.status = DownloadStatus.queued;
    item.speed = 'Queued - pehle wale ke baad start hoga';
    item.errorMessage = null;
    _notify();
    // Register the waiter BEFORE any await: if a slot freed while
    // _saveToStorage() was in flight, _releaseByteSlot saw an empty
    // waiter list and this download stayed Queued forever even
    // though a slot was free. Same for pause/cancel waking it.
    final waiter = _ByteSlotWaiter(item.key, task);
    _byteSlotWaiters.add(waiter);
    _pumpByteSlotWaiters();
    _notify();
    await _saveToStorage();
    // Watchdog: re-pump every few seconds so the queue moves on
    // its own even if a release/wake-up was ever lost.
    while (!waiter.completer.isCompleted) {
      await waiter.completer.future
          .timeout(const Duration(seconds: 5), onTimeout: () {});
      if (waiter.completer.isCompleted) break;
      if (task.cancelRequested ||
          task.pauseRequested ||
          !items.contains(item)) {
        _byteSlotWaiters.remove(waiter);
        break;
      }
      _pumpByteSlotWaiters();
    }
    if (task.cancelRequested ||
        task.pauseRequested ||
        !items.contains(item)) {
      _releaseByteSlot(task);
      return false;
    }
    item.status = DownloadStatus.resolving;
    item.speed = 'Starting...';
    _notify();
    return true;
  }

  /// Idempotent slot release: frees the slot, then pumps the
  /// queue so the next waiter starts at once.
  void _releaseByteSlot(_ActiveDownloadTask task) {
    if (!task.slotHeld) return;
    task.slotHeld = false;
    _byteSlotsInUse--;
    if (_byteSlotsInUse < 0) _byteSlotsInUse = 0;
    _pumpByteSlotWaiters();
    _notify();
  }

  /// Wakes a queued waiter so pause/cancel takes effect at once
  /// instead of when a slot happens to free up.
  void _cancelByteWaiter(String key) {
    final woken =
        _byteSlotWaiters.where((w) => w.key == key).toList();
    _byteSlotWaiters.removeWhere((w) => w.key == key);
    for (final waiter in woken) {
      if (!waiter.completer.isCompleted) waiter.completer.complete();
    }
  }

  // ── Finding 74: season queue identity + cancellation ──────────
  int _seasonQueueSeq = 0;
  int? _activeSeasonQueueId;
  int? _seasonQueueMovieId;
  int? _seasonQueueSeason;
  String? _seasonQueueMediaType; // 239: exact target identity
  bool? _seasonQueueHindi;
  bool _seasonQueueCancelRequested = false;

  bool get isSeasonQueueRunning => _activeSeasonQueueId != null;

  /// True while a season queue is resolving episodes or its queued
  /// episode downloads are still waiting for a byte slot, so My
  /// Downloads can offer "Cancel season queue".
  bool get hasSeasonQueueToCancel =>
      isSeasonQueueRunning ||
      items.any((i) =>
          i.status == DownloadStatus.queued &&
          i.isEpisode &&
          i.movie.id == _seasonQueueMovieId &&
          i.seasonNumber == _seasonQueueSeason &&
          (_seasonQueueMediaType == null ||
              i.movie.mediaType == _seasonQueueMediaType) &&
          (_seasonQueueHindi == null ||
              i.isHindiAudio == _seasonQueueHindi));

  /// Stops the running season queue before its next episode and
  /// cancels that season's still-queued episode downloads.
  /// Episodes already downloading keep going.
  Future<void> cancelSeasonQueue() async {
    await init();
    if (!isSeasonQueueRunning && _seasonQueueMovieId == null) return;
    _seasonQueueCancelRequested = true;
    // 239: cancel only this queue's exact target (same title +
    // season + media type + language), never the other language's
    // queued episodes of the same season.
    final queued = items
        .where((i) =>
            i.status == DownloadStatus.queued &&
            i.isEpisode &&
            i.movie.id == _seasonQueueMovieId &&
            i.seasonNumber == _seasonQueueSeason &&
            (_seasonQueueMediaType == null ||
                i.movie.mediaType == _seasonQueueMediaType) &&
            (_seasonQueueHindi == null ||
                i.isHindiAudio == _seasonQueueHindi))
        .toList();
    for (final item in queued) {
      await cancelDownload(item.movie.id,
          season: item.seasonNumber,
          episode: item.episodeNumber,
          isHindiAudio: item.isHindiAudio,
          mediaType: item.movie.mediaType);
    }
    _notify();
  }

  /// Cancels every resolving/queued/downloading item and stops
  /// the season queue. Completed and paused items are kept.
  Future<void> cancelAllDownloads() async {
    await init();
    _seasonQueueCancelRequested = true;
    final targets = items.where((i) => i.isActive).toList();
    for (final item in targets) {
      await cancelDownload(item.movie.id,
          season: item.seasonNumber,
          episode: item.episodeNumber,
          isHindiAudio: item.isHindiAudio,
          mediaType: item.movie.mediaType);
    }
    _notify();
  }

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

  static ({
    List<_HlsVariant> variants,
    List<_HlsAudioRendition> audio,
    List<_HlsSubtitleRendition> subtitles,
  }) _parseHlsMaster(String text, String baseUrl) {
    final variants = <_HlsVariant>[];
    final audio = <_HlsAudioRendition>[];
    final subtitles = <_HlsSubtitleRendition>[];
    final lines = text.split('\n').map((l) => l.trim()).toList();
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line.startsWith('#EXT-X-MEDIA:')) {
        final attrs =
            _parseHlsAttributes(line.substring('#EXT-X-MEDIA:'.length));
        final mediaType = (attrs['TYPE'] ?? '').toUpperCase();
        if (mediaType == 'AUDIO') {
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
        } else if (mediaType == 'SUBTITLES') {
          // Finding 76: subtitle renditions were dropped, so the
          // offline copy silently lost every subtitle track.
          final uri = attrs['URI'];
          if (uri != null && uri.isNotEmpty) {
            subtitles.add(_HlsSubtitleRendition(
              groupId: attrs['GROUP-ID'] ?? '',
              language: attrs['LANGUAGE'],
              name: attrs['NAME'],
              isDefault: (attrs['DEFAULT'] ?? 'NO').toUpperCase() == 'YES',
              isForced: (attrs['FORCED'] ?? 'NO').toUpperCase() == 'YES',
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
            subtitlesGroup: attrs['SUBTITLES'],
          ));
        }
      }
    }
    return (variants: variants, audio: audio, subtitles: subtitles);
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

  /// Finding 75: a completed record is only trusted when its file
  /// is really there and whole. Direct files are size-checked
  /// against [DownloadItem.totalBytes]; HLS folders must contain
  /// every segment their local playlists reference, with segment
  /// bytes matching the recorded total.
  Future<_CompletedCheck> _verifyCompletedItem(DownloadItem item) async {
    try {
      final lp = item.localPath;
      if (lp == null || lp.isEmpty) return _CompletedCheck.missing;
      final file = File(lp);
      if (!await file.exists() || await file.length() <= 0) {
        return _CompletedCheck.missing;
      }
      if (lp.toLowerCase().endsWith('.m3u8')) {
        final dir = file.parent;
        if (!await dir.exists()) return _CompletedCheck.missing;
        final masterText = await file.readAsString();
        final playlists = <File>[File('${dir.path}/video.m3u8')];
        // Every local playlist the master references (audio +
        // subtitle tracks, finding 76) must verify too.
        for (final m
            in RegExp(r'URI="([^"]+\.m3u8)"').allMatches(masterText)) {
          final name = m.group(1)!;
          if (name.contains('/') || name.contains('..')) continue;
          final f = File('${dir.path}/$name');
          if (!playlists.any((e) => e.path == f.path)) playlists.add(f);
        }
        var segmentCount = 0;
        var segmentBytes = 0;
        for (final playlist in playlists) {
          if (!await playlist.exists() || await playlist.length() <= 0) {
            return _CompletedCheck.missing;
          }
          for (final line in (await playlist.readAsString()).split('\n')) {
            final name = line.trim();
            if (name.isEmpty || name.startsWith('#')) continue;
            final segment = File('${dir.path}/$name');
            final segLen = await segment.exists() ? await segment.length() : 0;
            if (segLen <= 0) return _CompletedCheck.missing;
            segmentCount++;
            segmentBytes += segLen;
          }
        }
        if (segmentCount == 0) return _CompletedCheck.missing;
        if (item.totalBytes > 0 &&
            segmentBytes < item.totalBytes * 0.90) {
          return _CompletedCheck.truncated;
        }
        return _CompletedCheck.ok;
      }
      if (item.totalBytes > 0 &&
          await file.length() < item.totalBytes * 0.99) {
        return _CompletedCheck.truncated;
      }
      return _CompletedCheck.ok;
    } catch (_) {
      return _CompletedCheck.missing;
    }
  }

  /// Initialize and load saved downloads from local persistent storage.
  Future<void> init() {
    if (_isInitialized) {
      restoreStateNotifier.value = DownloadRestoreState.ready;
      return Future<void>.value();
    }
    return _initFuture ??= _initInner().whenComplete(() {
      if (!_isInitialized) _initFuture = null; // failed: retryable
    });
  }

  Future<void> _initInner() async {
    restoreStateNotifier.value = DownloadRestoreState.loading;
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedList = prefs.getStringList(_storageKey) ?? [];
      final loadedItems = <DownloadItem>[];
      // Downloads that were actively downloading/resolving when the app
      // was closed (swiped away / killed) — as opposed to ones the user
      // paused themselves. These auto-resume below.
      final interrupted = <DownloadItem>[];

      var restoreChanged = false;
      Directory? saveDir;
      try {
        saveDir = await _getSaveDirectory();
      } catch (_) {}
      for (final raw in savedList) {
        try {
          final decoded = json.decode(raw) as Map<String, dynamic>;
          final rawStatus = decoded['status'] as String?;
          final item = DownloadItem.fromJson(decoded);
          if (item.isCompleted) {
            // Finding 75: verify size / HLS segments, not just
            // existence. A missing or truncated file keeps its
            // record as a clear re-download state instead of
            // vanishing, and orphan HLS folders are cleaned up.
            final check = await _verifyCompletedItem(item);
            if (check == _CompletedCheck.ok) {
              loadedItems.add(item);
            } else {
              final missing = check == _CompletedCheck.missing;
              item.isCompleted = false;
              item.status = DownloadStatus.failed;
              item.progress = 0.0;
              item.speed = missing ? 'File missing' : 'File incomplete';
              item.errorMessage = missing
                  ? 'File missing, download again.'
                  : 'File incomplete, download again.';
              loadedItems.add(item);
              restoreChanged = true;
              final lp = item.localPath;
              if (lp != null && lp.toLowerCase().endsWith('.m3u8')) {
                final parent = File(lp).parent;
                if (parent.path.endsWith('_hls')) {
                  await _safeDeleteDir(parent);
                }
              } else if (!missing && lp != null) {
                await _safeDeleteFile(File(lp));
              }
              if (saveDir != null) {
                await _safeDeleteDir(
                    Directory('${saveDir.path}/${item.fileBase}_hls'));
              }
            }
          } else if (item.movie.id == 0) {
            // Legacy Home provider downloads all shared ID 0 and one
            // file; a non-completed record cannot be resumed safely
            // (it may belong to a different title), so drop it. A
            // completed ID-0 file above is kept and still plays.
            continue;
          } else if (item.status == DownloadStatus.paused ||
              item.status == DownloadStatus.failed) {
            loadedItems.add(item);
            if (rawStatus == DownloadStatus.downloading.name ||
                rawStatus == DownloadStatus.queued.name ||
                rawStatus == DownloadStatus.resolving.name) {
              interrupted.add(item);
            }
          }
        } catch (_) {}
      }

      // Duplicate keys in storage (older build / interrupted save)
      // would show two rows for one download and make every
      // pause/resume/remove lookup ambiguous. Keep one per key,
      // preferring a verified completed record.
      final deduped = <DownloadItem>[];
      for (final item in loadedItems) {
        final at = deduped.indexWhere((e) => e.key == item.key);
        if (at < 0) {
          deduped.add(item);
        } else {
          restoreChanged = true;
          if (item.isCompleted && !deduped[at].isCompleted) {
            deduped[at] = item;
          }
        }
      }
      interrupted.removeWhere((i) => !deduped.contains(i));
      downloadsNotifier.value = deduped;
      _isInitialized = true;
      restoreStateNotifier.value = DownloadRestoreState.ready;
      if (restoreChanged) await _saveToStorage();

      // Auto-resume downloads interrupted by the app being closed, so
      // reopening the app picks them straight back up. Downloads the
      // user paused manually stay paused. Fire-and-forget: init() is
      // awaited before runApp and must not block startup. Finding
      // 73: resumes run one at a time through the byte-slot queue
      // instead of all firing at once.
      if (interrupted.isNotEmpty) {
        unawaited(_autoResumeInterrupted(interrupted));
      }
    } catch (e) {
      debugPrint('[DownloadService] Error loading persistent downloads: $e');
      // Finding 289: surface the failure so the tab can offer
      // Retry instead of showing an empty list all session.
      restoreStateNotifier.value = DownloadRestoreState.error;
    }
  }

  Future<void> _autoResumeInterrupted(List<DownloadItem> interrupted) async {
    for (final item in interrupted) {
      debugPrint(
          '[DownloadService] Auto-resuming interrupted download: ${item.movie.title}');
      try {
        await resumeDownload(
          item.movie.id,
          season: item.seasonNumber,
          episode: item.episodeNumber,
          isHindiAudio: item.isHindiAudio,
          mediaType: item.movie.mediaType,
        );
      } catch (e) {
        debugPrint('[DownloadService] Auto-resume failed: $e');
      }
    }
  }

  // Saves are serialized: progress saves from parallel downloads
  // race pause/remove saves, and an older snapshot landing last
  // would resurrect a removed row / roll back a pause on restart.
  // Each queued save snapshots the latest items when it runs.
  Future<void> _saveQueue = Future<void>.value();

  Future<void> _saveToStorage() {
    final run = _saveQueue.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final list = items.map((i) => json.encode(i.toJson())).toList();
        await prefs.setStringList(_storageKey, list);
      } catch (e) {
        debugPrint('[DownloadService] Error saving downloads: $e');
      }
    });
    _saveQueue = run;
    return run;
  }

  // ── Background downloading (Android foreground service) ────────────
  // The service only keeps this process alive + shows a notification;
  // all download/resolver logic is unchanged. Force-stopping the app
  // from Android Settings still kills in-flight downloads.
  static const MethodChannel _downloadChannel =
      MethodChannel('com.waiz.streammax/download_service');

  /// Finding 68: in-app explanation shown BEFORE the system battery
  /// dialog. Set from main.dart (needs a BuildContext). Returns
  /// true = user agreed to open the system setting, false = not
  /// now, null = could not show (ask again next time).
  static Future<bool?> Function()? batteryPromptHandler;
  bool _batteryPromptInFlight = false;
  bool _foregroundServiceRunning = false;
  String _lastNotificationKey = '';
  // Finding 241: notification speed purani atki rehti thi.
  String _lastNotificationBaseKey = '';
  DateTime? _lastNotificationSentAt;
  Timer? _notificationRefreshTimer;
  int _lastNotificationBytes = -1;
  DateTime? _lastNotificationBytesAt;

  DateTime? _lastNotifyAt;
  Timer? _notifyTimer;

  // Hang sweep: progress ticks can fire many times a second and
  // every notify rebuilds the downloads UI + syncs the foreground
  // service. Coalesce bursts to one update per 250ms with a
  // trailing update, so the UI stays smooth during fast downloads.
  void _notify() {
    final now = DateTime.now();
    final last = _lastNotifyAt;
    if (last != null &&
        now.difference(last) < const Duration(milliseconds: 250)) {
      _notifyTimer ??= Timer(const Duration(milliseconds: 250), () {
        _notifyTimer = null;
        _lastNotifyAt = DateTime.now();
        downloadsNotifier.value = List.from(items);
        _syncForegroundService();
      });
      return;
    }
    _lastNotifyAt = now;
    downloadsNotifier.value = List.from(items);
    _syncForegroundService();
  }

  void _syncForegroundService() {
    if (!Platform.isAndroid) return;
    final active = items
        .where((i) =>
            i.status == DownloadStatus.downloading ||
            i.status == DownloadStatus.queued ||
            i.status == DownloadStatus.resolving)
        .toList();
    if (active.isEmpty) {
      _notificationRefreshTimer?.cancel();
      _notificationRefreshTimer = null;
      _lastNotificationBaseKey = '';
      _lastNotificationSentAt = null;
      _lastNotificationBytes = -1;
      _lastNotificationBytesAt = null;
      if (_foregroundServiceRunning) {
        _foregroundServiceRunning = false;
        _lastNotificationKey = '';
        _downloadChannel.invokeMethod('stop').catchError((_) => null);
        // Finding 68: battery exemption is asked only AFTER the
        // download finishes — never stacked on the notification
        // permission dialog at first-download start, and the
        // download itself is never blocked by it.
        unawaited(_maybePromptBatteryExemption());
      }
      return;
    }
    // Finding 241: periodic refresh while anything is active,
    // so a stalled download (no chunks = no _notify) still gets
    // its notification corrected instead of showing the last
    // speed forever.
    _notificationRefreshTimer ??=
        Timer.periodic(const Duration(seconds: 5), (_) {
      // Only refresh a running service; a failed start retries
      // on the next download notify, not every 5s (the native
      // start asks the notification permission).
      if (_foregroundServiceRunning) _syncForegroundService();
    });
    final first = active.first;
    final percent = (first.progress * 100).round().clamp(0, 100);
    final title = active.length == 1
        ? 'Downloading ${first.movie.title}'
        : 'Downloading ${active.length} titles';
    final now = DateTime.now();
    if (first.receivedBytes != _lastNotificationBytes) {
      _lastNotificationBytes = first.receivedBytes;
      _lastNotificationBytesAt = now;
    }
    final stalled = first.status == DownloadStatus.downloading &&
        _lastNotificationBytesAt != null &&
        now.difference(_lastNotificationBytesAt!) >=
            const Duration(seconds: 10);
    final text = first.status == DownloadStatus.resolving
        ? 'Preparing download...'
        : first.status == DownloadStatus.queued
            ? 'Queued — will start automatically'
            : stalled
                ? '$percent% • Waiting for data...'
                : '$percent% • ${first.speed}';
    // Finding 241: key includes the speed text. Keying only on
    // title+percent+status froze the speed at whatever it was
    // when the percent last changed (minutes on a big file).
    // Percent/status/title changes send at once; a speed-only
    // change sends at most every 3s, and the periodic refresh
    // above guarantees the trailing update lands.
    final baseKey = '$title|$percent|${first.status}';
    final key = '$baseKey|$text';
    if (_foregroundServiceRunning && key == _lastNotificationKey) {
      return;
    }
    if (_foregroundServiceRunning &&
        baseKey == _lastNotificationBaseKey &&
        _lastNotificationSentAt != null &&
        now.difference(_lastNotificationSentAt!) <
            const Duration(seconds: 3)) {
      return;
    }
    _lastNotificationKey = key;
    _lastNotificationBaseKey = baseKey;
    _lastNotificationSentAt = now;
    final method = _foregroundServiceRunning ? 'update' : 'start';
    // Finding 68: 'start' asks the notification permission first
    // (MainActivity). The battery-exemption prompt deliberately
    // waits until downloads finish (see above) so the two system
    // dialogs never stack on the first download.
    // Finding 141: flag only after native success; failure
    // clears it so the next sync retries start, not update.
    _downloadChannel.invokeMethod(method, {
      'title': title,
      'text': text,
      'progress':
          first.status == DownloadStatus.resolving ? -1 : percent,
    }).then((_) {
      _foregroundServiceRunning = true;
    }).catchError((_) {
      _foregroundServiceRunning = false;
      _lastNotificationKey = '';
      _lastNotificationBaseKey = '';
      _lastNotificationSentAt = null;
      return null;
    });
  }

  Future<void> _maybePromptBatteryExemption() async {
    if (_batteryPromptInFlight) return;
    _batteryPromptInFlight = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool('battery_exemption_requested') ?? false) return;
      // Already exempt (e.g. user allowed it in Settings): record
      // that and never prompt.
      final exempt = await _downloadChannel
          .invokeMethod<bool>('isBatteryExempt')
          .catchError((_) => false);
      if (exempt == true) {
        await prefs.setBool('battery_exemption_requested', true);
        return;
      }
      final handler = batteryPromptHandler;
      if (handler == null) return; // no UI yet: flag stays unset
      // Explained in-app prompt first; the flag is set only AFTER
      // the user actually answers, so a dismissed/killed prompt is
      // offered again instead of being silently consumed.
      final agreed = await handler();
      if (agreed == null) return;
      if (!agreed) {
        await prefs.setBool('battery_exemption_requested', true);
        return;
      }
      // Finding 168: only record requested when the native dialog
      // actually opened; failure leaves the flag unset for retry.
      final opened = await _downloadChannel
          .invokeMethod<bool>('requestBatteryExemption')
          .catchError((_) => false);
      if (opened == true) {
        await prefs.setBool('battery_exemption_requested', true);
      }
    } catch (_) {
    } finally {
      _batteryPromptInFlight = false;
    }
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
        unawaited(res.stream.listen((_) {}).cancel()); // Finding 142
        if (loc == null || loc.isEmpty) return (directMediaUrl: null, htmlBody: null);
        final nextUri = currentUri.resolve(loc);
        if (_looksLikeDirectMediaUrl(nextUri.toString())) {
          return (directMediaUrl: nextUri.toString(), htmlBody: null);
        }
        currentUri = nextUri;
        continue;
      }

      if (res.statusCode != 200 && res.statusCode != 206) {
        unawaited(res.stream.listen((_) {}).cancel()); // Finding 142
        return (directMediaUrl: null, htmlBody: null);
      }

      final ct = (res.headers['content-type'] ?? '').toLowerCase();
      if (_looksLikeDirectMediaUrl(currentUri.toString()) ||
          ct.startsWith('video/') ||
          ct.contains('application/octet-stream') ||
          ct.contains('binary/octet-stream')) {
        unawaited(res.stream.listen((_) {}).cancel()); // Finding 142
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

      unawaited(res.stream.listen((_) {}).cancel()); // Finding 142
      return (directMediaUrl: null, htmlBody: null);
    }
    return (directMediaUrl: null, htmlBody: null);
  }

  /// Range-probes a resolved direct file before accepting it.
  /// Dead provider files answer 403 (Drive quota exceeded,
  /// cloud-verified 2026-12-30 on Endgame 720p) or 429; without
  /// this check the download started on a dead file and failed
  /// in front of the user instead of trying the next link.
  /// Only a clear HTTP refusal rejects; a timeout/network error
  /// accepts, so slow data never blocks a working source.
  /// Dead-source statuses: 401 (source login/cookie mangta hai,
  /// Abdul 2026-12-30 dono downloads par aya), 403 quota/block,
  /// 404/410 gone, 429 rate-limit, 5xx server dead. In par wahi
  /// link dobara try karna bekar hai; dusra link/route lo.
  static bool _isDeadSourceStatus(int code) =>
      code == 401 ||
      code == 403 ||
      code == 404 ||
      code == 410 ||
      code == 429 ||
      code >= 500;

  static Future<bool> _probeDirectMedia(String url) async {
    // Finding 235: har final source probe ho, referer ke sath
    // (bina referer sahi link 403 par ghalat reject hota tha),
    // aur HTML quota/login page wala 200 bhi dead hai.
    final parts = url.split('#referer=');
    final clean = parts.first.trim();
    final referer =
        parts.length > 1 && parts[1].trim().isNotEmpty ? parts[1].trim() : null;
    final client = http.Client();
    try {
      final req = http.Request('GET', Uri.parse(clean))
        ..followRedirects = true;
      req.headers.addAll(_webHeaders);
      if (referer != null) req.headers['Referer'] = referer;
      req.headers['Range'] = 'bytes=0-0';
      final res =
          await client.send(req).timeout(const Duration(seconds: 8));
      unawaited(res.stream.listen((_) {}).cancel());
      if (_isDeadSourceStatus(res.statusCode)) return false;
      final contentType =
          (res.headers['content-type'] ?? '').toLowerCase();
      if (contentType.contains('text/html')) return false;
      return true;
    } catch (_) {
      return true;
    } finally {
      client.close();
    }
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

      // HubCDN redirect pages carry the real target in JS:
      // var reurl = "https://inventoryidea.com/?r=<base64>"
      // (cloud-verified 2026-12-30, Endgame 480p). The b64Match
      // above needs the literal inventoryidea.com/?r= text, which
      // this page has, but with escaped slashes in a second copy;
      // catch the plain reurl assignment too.
      final reurlMatch = RegExp(
        r'reurl\s*=\s*["\x27](https?://[^"\x27]+)["\x27]',
      ).firstMatch(body);
      if (reurlMatch != null) {
        final r = await resolveDirectMediaUrl(
            reurlMatch.group(1)!.replaceAll(r'\/', '/'),
            depth: depth + 1);
        if (r != null) return r;
      }

      // Generic direct media / HLS fallback inside page (play4u
      // jaise pages par m3u8 aksar HTML mein hota hai).
      for (final pat in [
        RegExp(r'["\x27](https?://[^"\x27\s]+\.m3u8(?:\?[^"\x27\s]*)?)["\x27]', caseSensitive: false),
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
    bool isHindiAudio = false,
    String? preferredQuality,
  }) async {
    final itemKey = DownloadItem.keyFor(movie.id,
        season: season,
        episode: episode,
        mediaType: movie.mediaType,
        isHindiAudio: isHindiAudio);
    // Finding 38: synchronous reservation BEFORE any await. A second
    // call for the same title/episode is blocked immediately, even
    // while the first is still on the Wi-Fi check.
    if (_preparingKeys.contains(itemKey) ||
        _activeTasks.containsKey(itemKey)) {
      return (
        item: null,
        blocked: const DownloadResult(
          outcome: DownloadOutcome.alreadyInProgress,
          message: 'Download is already in progress.',
        ),
      );
    }
    _preparingKeys.add(itemKey);
    try {
      // A1: background launch init must land before the list is
      // read/mutated, or restored items could be overwritten.
      await init();
      return await _prepareDownloadInner(
        movie,
        downloadUrl: downloadUrl,
        customTitle: customTitle,
        customSize: customSize,
        ignoreWifiCheck: ignoreWifiCheck,
        season: season,
        episode: episode,
        episodeTitle: episodeTitle,
        isHindiAudio: isHindiAudio,
        preferredQuality: preferredQuality,
      );
    } finally {
      _preparingKeys.remove(itemKey);
      _pauseDuringPrepare.remove(itemKey);
    }
  }

  Future<({DownloadItem? item, DownloadResult? blocked})>
      _prepareDownloadInner(
    Movie movie, {
    String? downloadUrl,
    String? customTitle,
    String? customSize,
    bool ignoreWifiCheck = false,
    int? season,
    int? episode,
    String? episodeTitle,
    bool isHindiAudio = false,
    String? preferredQuality,
  }) async {
    final isEpisode = season != null && episode != null;
    final itemKey = DownloadItem.keyFor(movie.id,
        season: season,
        episode: episode,
        mediaType: movie.mediaType,
        isHindiAudio: isHindiAudio);

    // 1. Check duplicates / already completed (keyed by full episode identity)
    final existing =
        items.where((item) => item.key == itemKey).firstOrNull;
    if (existing != null) {
      // Finding 75: alreadyCompleted only for a verified file; a
      // missing/truncated one falls through to re-download below.
      if (existing.isCompleted &&
          await _verifyCompletedItem(existing) == _CompletedCheck.ok) {
        return (
          item: null,
          blocked: const DownloadResult(
            outcome: DownloadOutcome.alreadyCompleted,
            message: 'Already saved offline in My Downloads.',
          ),
        );
      }
      if (existing.isActive) {
        return (
          item: null,
          blocked: const DownloadResult(
            outcome: DownloadOutcome.alreadyInProgress,
            message: 'Download is already in progress.',
          ),
        );
      }
    }

    // 2. Enforce Wi-Fi Only setting BEFORE removing any stale /
    // failed record (finding 103): a blocked start must leave the
    // old item and its partial file exactly as they were.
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

    // Pause/Cancel tapped during the Wi-Fi await above: no active
    // task existed yet, so pause recorded its intent and cancel
    // removed the row. Honour both instead of starting anyway
    // (cancel used to resurrect the deleted download + re-download
    // the .part it had just deleted).
    if (existing != null && !items.contains(existing)) {
      return (
        item: null,
        blocked: const DownloadResult(
          outcome: DownloadOutcome.failed,
          message: 'Download cancelled.',
        ),
      );
    }
    if (_pauseDuringPrepare.contains(itemKey)) {
      if (existing != null && !existing.isCompleted) {
        existing.status = DownloadStatus.paused;
        existing.speed = 'Paused';
        _notify();
        await _saveToStorage();
      }
      return (
        item: null,
        blocked: const DownloadResult(
          outcome: DownloadOutcome.started,
          message: 'Download paused.',
        ),
      );
    }

    // 3. Remove stale or failed previous record before restarting
    if (existing != null &&
        (existing.status == DownloadStatus.failed ||
            existing.status == DownloadStatus.cancelled ||
            (existing.isCompleted &&
                await _verifyCompletedItem(existing) != _CompletedCheck.ok))) {
      await removeDownload(movie.id,
          season: season,
          episode: episode,
          isHindiAudio: isHindiAudio,
          mediaType: movie.mediaType);
    }

    // Episodes keep the original show title on the stored Movie (MovieBox
    // searches by it on resume/retry); the episode label is shown via
    // DownloadItem.displayTitle instead.
    final displayMovie =
        !isEpisode && customTitle != null ? movie.copyWith(title: customTitle) : movie;

    // Finding 88: a paused record saved before imdbId was stored
    // adopts it from the incoming movie, so the next save keeps
    // IMDb-based servers (HD Hindi) available after restart.
    if (existing != null &&
        existing.status == DownloadStatus.paused &&
        (existing.movie.imdbId == null || existing.movie.imdbId!.isEmpty) &&
        movie.imdbId != null &&
        movie.imdbId!.isNotEmpty) {
      existing.movie = existing.movie.copyWith(imdbId: movie.imdbId);
    }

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
            isHindiAudio: isHindiAudio,
            preferredQuality: preferredQuality,
          );

    // Finding 40: a fresh URL supplied on retry/resume replaces the
    // saved (possibly expired) one instead of being ignored.
    if (downloadUrl != null && downloadUrl.isNotEmpty) {
      item.sourceUrl = downloadUrl;
    }
    // Language/quality lock: jo user ne choose kiya wahi har
    // retry/resume/auto-try mein rahega, khud nahi badlega.
    if (preferredQuality != null) item.preferredQuality = preferredQuality;
    item.isHindiAudio = isHindiAudio;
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

    // Same pause/cancel race during the storage save above: the
    // row was visible (resolving) but no task existed yet.
    if (!items.contains(item)) {
      return (
        item: null,
        blocked: const DownloadResult(
          outcome: DownloadOutcome.failed,
          message: 'Download cancelled.',
        ),
      );
    }
    if (_pauseDuringPrepare.contains(itemKey)) {
      item.status = DownloadStatus.paused;
      item.speed = 'Paused';
      _notify();
      await _saveToStorage();
      return (
        item: null,
        blocked: const DownloadResult(
          outcome: DownloadOutcome.started,
          message: 'Download paused.',
        ),
      );
    }

    // Register the cancellable task BEFORE resolving starts, so
    // Pause/Cancel during the resolving stage actually stop this
    // download instead of only removing the row while the in-flight
    // start continues in the background as an orphan.
    _activeTasks[item.key] = _ActiveDownloadTask();

    return (item: item, blocked: null);
  }

  /// Returns a terminal result when the user paused/cancelled during
  /// resolving, or null to continue. Checked after every await in the
  /// resolving paths so an in-flight start can never outlive its row.
  Future<DownloadResult?> _abortIfRequested(
      DownloadItem item, _ActiveDownloadTask task) async {
    if (task.cancelRequested) {
      if (identical(_activeTasks[item.key], task)) {
        _activeTasks.remove(item.key);
      }
      return const DownloadResult(
        outcome: DownloadOutcome.failed,
        message: 'Download cancelled.',
      );
    }
    if (task.pauseRequested) {
      if (identical(_activeTasks[item.key], task)) {
        _activeTasks.remove(item.key);
      }
      if (items.contains(item) && !item.isCompleted) {
        item.status = DownloadStatus.paused;
        item.speed = 'Paused';
        _notify();
        await _saveToStorage();
      }
      return const DownloadResult(
        outcome: DownloadOutcome.started,
        message: 'Download paused.',
      );
    }
    return null;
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
    String? preferredQuality,
    String? excludedSourceUrl,
    Set<String>? excludedSourceUrls,
    bool freshRetryUsed = false,
  }) async {
    final excludedSources = <String>{
      if (excludedSourceUrl != null) excludedSourceUrl,
      ...?excludedSourceUrls,
    };
    final prepared = await _prepareDownload(
      movie,
      downloadUrl: downloadUrl,
      customTitle: customTitle,
      customSize: customSize,
      ignoreWifiCheck: ignoreWifiCheck,
      season: season,
      episode: episode,
      episodeTitle: episodeTitle,
      isHindiAudio: isHindiAudio,
      preferredQuality: preferredQuality,
    );
    if (prepared.blocked != null) return prepared.blocked!;
    final item = prepared.item!;
    final task = _activeTasks[item.key] ?? _ActiveDownloadTask();
    _activeTasks[item.key] = task;

    try {
      final saveDir = await _getSaveDirectory();
      final abortedAfterDir = await _abortIfRequested(item, task);
      if (abortedAfterDir != null) return abortedAfterDir;

      String? videoSource = item.sourceUrl ?? downloadUrl;
      if (videoSource != null &&
          excludedSources.contains(videoSource.split('#referer=').first)) {
        videoSource = null;
        item.sourceUrl = null;
      }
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
        final abortedAfterResolve = await _abortIfRequested(item, task);
        if (abortedAfterResolve != null) return abortedAfterResolve;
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

      // Finding 235: diya gaya source bhi probe karo; dead ho to
      // baqi routes try hon, user ke samne fail na ho.
      if (videoSource != null &&
          videoSource.isNotEmpty &&
          !await _hasResumablePart(item, videoSource) &&
          !await _probeDirectMedia(videoSource)) {
        excludedSources.add(videoSource.split('#referer=').first);
        videoSource = null;
        item.sourceUrl = null;
      }

      // Check direct video servers on Movie object if not provided
      if (videoSource == null || videoSource.isEmpty) {
        for (final s in movie.servers) {
          // Language lock: Hindi server English download mein aur
          // English server Hindi download mein khud nahi lagega.
          final serverTag = '${s.name} ${s.configId ?? ''} ${s.url}'
              .toLowerCase();
          final looksHindi = serverTag.contains('hindi') ||
              serverTag.contains('play4u') ||
              serverTag.contains('hdhub');
          if (!isHindiAudio && looksHindi) continue;
          if (isHindiAudio && serverTag.contains('english')) continue;
          final clean = s.url.split('#referer=').first;
          if (isValidHttpUrl(clean) &&
              !excludedSources.contains(clean) &&
              !isIframeEmbedUrl(clean) &&
              (_looksLikeDirectMediaUrl(clean) ||
                  isHlsPlaylistUrl(clean)) &&
              await _probeDirectMedia(s.url)) {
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
            preferHindi: isHindiAudio,
            requireConfirmedHindi: isHindiAudio,
            preferredQuality: preferredQuality ?? item.preferredQuality ?? SettingsService().defaultQuality,
            expectedRuntimeMinutes:
                movie.runtime ?? (movie.mediaType == 'tv' ? 20 : 40),
          ).timeout(const Duration(seconds: 12), onTimeout: () => null);
          final abortedAfterMovieBox = await _abortIfRequested(item, task);
          if (abortedAfterMovieBox != null) return abortedAfterMovieBox;
          if (mbMatch != null &&
              !excludedSources.contains(
                  mbMatch.streamUrl.split('#referer=').first) &&
              isValidHttpUrl(mbMatch.streamUrl.split('#referer=').first) &&
              await _probeDirectMedia(mbMatch.streamUrl)) {
            videoSource = mbMatch.streamUrl;
            if (mbMatch.sizeLabel != null && mbMatch.sizeLabel!.isNotEmpty) {
              item.size = mbMatch.sizeLabel!;
            }
          }
        } catch (e) {
          debugPrint('[DownloadService] MovieBox lookup failed: $e');
        }
      }

      // HDHub4u dual-audio catalogue hai: file mein Hindi +
      // English dono tracks hote hain (cloud-verified Endgame
      // file name 'Hindi.5.1-English.5.1', 2026-12-30), is liye
      // English download mein bhi yehi asal chalne wala route
      // hai. Embed servers ke HTML mein stream nahi hota, wahan
      // se download source kabhi nahi milta. Language lock
      // phir bhi: sirf dual-audio listing, Hindi-only nahi.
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
                .timeout(const Duration(seconds: 45));
            final abortedAfterSearch = await _abortIfRequested(item, task);
            if (abortedAfterSearch != null) return abortedAfterSearch;
            var ranked = _rankListingsForMovie(listings, movie);
            // Findings 231/232: language lock dono taraf.
            // Hindi: sirf dual-audio ya Hindi/Hindi Dubbed listing;
            // English-only listing Hindi ke naam par nahi chalegi.
            // English: sirf dual-audio ya saaf English Audio/Dubbed;
            // 'English Subtitles/ESub' wali Hindi-only listing
            // English ke naam par nahi chalegi.
            ranked = ranked.where((l) {
              final title = l.title.toLowerCase();
              if (isHindiAudio) {
                return l.isDualAudio ||
                    l.audioLabel.toLowerCase().contains('hindi');
              }
              if (l.isDualAudio) return true;
              final subtitleOnly = title.contains('english subtitle') ||
                  title.contains('esub') ||
                  title.contains('e-sub');
              return !subtitleOnly &&
                  (title.contains('english audio') ||
                      title.contains('english dubbed'));
            }).toList();
            final wantQuality =
                (preferredQuality ?? item.preferredQuality ?? '')
                    .toLowerCase();
            int qualityRank(ProviderLink l) {
              final label = l.label.toLowerCase();
              if (wantQuality.isNotEmpty &&
                  wantQuality != 'auto' &&
                  label.contains(wantQuality)) {
                return 0;
              }
              if (label.contains('720p')) return 1;
              if (label.contains('1080p')) return 2;
              if (label.contains('480p')) return 3;
              return 4;
            }

            for (final listing in ranked.take(5)) {
              final links = await hdhub
                  .fetchLinks(listing)
                  .timeout(const Duration(seconds: 15));
              final downloadLinks =
                  links.where((l) => l.kind == 'download').toList()
                    ..sort((a, b) =>
                        qualityRank(a).compareTo(qualityRank(b)));
              final sortedLinks = [
                ...downloadLinks,
                ...links.where((l) => l.kind != 'download'),
              ];
              for (final link in sortedLinks) {
                final resolved = await resolveDirectMediaUrl(link.url);
                final abortedInLinks = await _abortIfRequested(item, task);
                if (abortedInLinks != null) return abortedInLinks;
                if (resolved != null &&
                    !excludedSources.contains(resolved.split('#referer=').first) &&
                    isValidHttpUrl(resolved.split('#referer=').first) &&
                    await _probeDirectMedia(resolved)) {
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

      // Sab routes try karo: backend ke generated servers (HD
      // Hindi / VidLink / backups) pehle try hi nahi hote thay,
      // is liye MovieBox fail = seedha 'no source' aa jata tha
      // halanke wahi title dusre server par mil sakta tha.
      // Language lock yahan bhi: generateServers same-language
      // pool deta hai, tag check extra safety hai.
      if ((videoSource == null || videoSource.isEmpty) && movie.id > 0) {
        item.speed = 'Dusre servers try kar raha hai...';
        _notify();
        try {
          await ServerConfigService.ensureLoaded()
              .timeout(const Duration(seconds: 2), onTimeout: () {})
              .catchError((_) {});
          var hdHindiAvailable = false;
          if (isHindiAudio) {
            hdHindiAvailable = await ApiService.checkHdHindiAvailable(
              imdbId: movie.imdbId,
              tmdbId: movie.id,
              isTv: movie.mediaType == 'tv',
              season: season ?? 1,
              episode: episode ?? 1,
            );
          }
          final abortedBeforeServers =
              await _abortIfRequested(item, task);
          if (abortedBeforeServers != null) return abortedBeforeServers;
          final generated = ApiService.generateServers(
            movie.id,
            isTv: movie.mediaType == 'tv',
            season: season ?? 1,
            episode: episode ?? 1,
            isHindiAudio: isHindiAudio,
            originalLanguage: movie.originalLanguage,
            imdbId: movie.imdbId,
            hdHindiAvailable: hdHindiAvailable,
          );
          final seenUrls = <String>{};
          final candidates = <StreamServer>[];
          for (final srv in [...movie.servers, ...generated]) {
            final clean = srv.url.split('#referer=').first.trim();
            if (!isValidHttpUrl(clean) ||
                excludedSources.contains(clean) ||
                !seenUrls.add(clean)) {
              continue;
            }
            final tag = '${srv.name} ${srv.configId ?? ''} ${srv.url}'
                .toLowerCase();
            final looksHindi = tag.contains('hindi') ||
                tag.contains('play4u') ||
                tag.contains('hdhub');
            if (!isHindiAudio && looksHindi) continue;
            if (isHindiAudio && tag.contains('english')) continue;
            candidates.add(srv);
          }
          for (final srv in candidates) {
            final clean = srv.url.split('#referer=').first.trim();
            if (!isIframeEmbedUrl(clean) &&
                (_looksLikeDirectMediaUrl(clean) ||
                    isHlsPlaylistUrl(clean)) &&
                await _probeDirectMedia(srv.url)) {
              videoSource = srv.url;
              break;
            }
          }
          if (videoSource == null || videoSource.isEmpty) {
            var tried = 0;
            for (final srv in candidates) {
              if (tried >= 6) break;
              final clean = srv.url.split('#referer=').first.trim();
              if (isIframeEmbedUrl(clean)) continue;
              tried++;
              item.speed = 'Server try kar raha hai ($tried)...';
              _notify();
              final extracted = await resolveDirectMediaUrl(srv.url)
                  .timeout(const Duration(seconds: 8),
                      onTimeout: () => null)
                  .catchError((_) => null);
              final abortedInServers =
                  await _abortIfRequested(item, task);
              if (abortedInServers != null) return abortedInServers;
              if (extracted != null &&
                  isValidHttpUrl(extracted.split('#referer=').first) &&
                  !excludedSources
                      .contains(extracted.split('#referer=').first) &&
                  await _probeDirectMedia(extracted)) {
                videoSource = extracted;
                break;
              }
            }
          }
        } catch (e) {
          debugPrint('[DownloadService] Server routes lookup failed: $e');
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
        // Release the active task: leaking it blocked every later
        // retry with 'already in progress' until app restart.
        if (identical(_activeTasks[item.key], task)) {
          _activeTasks.remove(item.key);
        }
        item.status = DownloadStatus.failed;
        item.isCompleted = false;
        item.progress = 0.0;
        item.speed = 'Source nahi mila';
        item.errorMessage =
            'Is ${isHindiAudio ? 'Hindi' : 'English'} download ka source nahi mila. '
            'Thodi der baad Retry karo, ya dusra server choose karo.';
        _notify();
        await _saveToStorage();
        return DownloadResult(
          outcome: DownloadOutcome.noSourceAvailable,
          message: item.errorMessage!,
        );
      }

      final abortedBeforeDispatch = await _abortIfRequested(item, task);
      if (abortedBeforeDispatch != null) return abortedBeforeDispatch;
      item.sourceUrl = videoSource;
      // An HLS playlist is a stream, not a file: download its segments as
      // local files instead of saving the playlist itself as a corrupt .mp4.
      if (isHlsPlaylistUrl(cleanVideoSource)) {
        unawaited(_downloadHls(
          item,
          task,
          saveDir,
          cleanVideoSource,
          refererHeader,
          preferHindi: isHindiAudio,
          preferredQuality: preferredQuality ?? item.preferredQuality,
        ));
        return const DownloadResult(
          outcome: DownloadOutcome.started,
          message: 'Download started.',
        );
      }

      return _downloadDirectFile(
          item, task, saveDir, cleanVideoSource, refererHeader,
          allowFreshRetry: !freshRetryUsed,
          isHindiAudio: isHindiAudio,
          preferredQuality: preferredQuality ?? item.preferredQuality,
          excludedSourceUrls: excludedSources);
    } catch (e) {
      final aborted = await _abortIfRequested(item, task);
      if (aborted != null) return aborted;
      debugPrint('[DownloadService] Download error: $e');
      _activeTasks.remove(item.key);
      item.status = DownloadStatus.failed;
      item.isCompleted = false;
      item.speed = 'Failed';
      item.errorMessage =
            'Download nahi ho saka. Internet check kar ke Retry karo.';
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
  /// Finding 73 gate: at most [maxParallelByteDownloads] direct/HLS
  /// downloads move bytes at once. With a free slot this runs the
  /// existing path unchanged (caller still gets header/storage
  /// results); without one the item waits as Queued in the
  /// background and the caller returns at once. The slot is
  /// released on every exit: early returns below, and stream
  /// done/error/pause/cancel via [_closeTaskHandles].
  Future<DownloadResult> _downloadDirectFile(
    DownloadItem item,
    _ActiveDownloadTask task,
    Directory saveDir,
    String cleanUrl,
    String? refererHeader, {
    bool allowFreshRetry = true,
    bool isHindiAudio = false,
    String? preferredQuality,
    Set<String>? excludedSourceUrls,
  }) async {
    if (_tryAcquireByteSlot(task)) {
      try {
        final result = await _downloadDirectFileInner(
            item, task, saveDir, cleanUrl, refererHeader,
            allowFreshRetry: allowFreshRetry,
            isHindiAudio: isHindiAudio,
            preferredQuality: preferredQuality,
            excludedSourceUrls: excludedSourceUrls);
        // No live stream (early return / fresh-retry recursion):
        // the slot ends here. A running stream releases it in
        // _closeTaskHandles on done/error/pause/cancel.
        if (task.subscription == null) _releaseByteSlot(task);
        return result;
      } catch (_) {
        if (task.subscription == null) _releaseByteSlot(task);
        rethrow;
      }
    }
    item.status = DownloadStatus.queued;
    item.speed = 'Queued';
    item.errorMessage = null;
    _notify();
    await _saveToStorage();
    unawaited(_runQueuedDirect(item, task, saveDir, cleanUrl,
        refererHeader,
        allowFreshRetry: allowFreshRetry,
        isHindiAudio: isHindiAudio,
        preferredQuality: preferredQuality,
        excludedSourceUrls: excludedSourceUrls));
    return const DownloadResult(
      outcome: DownloadOutcome.started,
      message: 'Queue mein hai - pehle wala complete hote hi khud start ho jayega.',
    );
  }

  Future<void> _runQueuedDirect(
    DownloadItem item,
    _ActiveDownloadTask task,
    Directory saveDir,
    String cleanUrl,
    String? refererHeader, {
    bool allowFreshRetry = true,
    bool isHindiAudio = false,
    String? preferredQuality,
    Set<String>? excludedSourceUrls,
  }) async {
    final granted = await _waitForByteSlot(item, task);
    if (!granted) {
      if (task.pauseRequested &&
          items.contains(item) &&
          !item.isCompleted) {
        item.status = DownloadStatus.paused;
        item.speed = 'Paused';
        _notify();
        await _saveToStorage();
      }
      return;
    }
    try {
      await _downloadDirectFileInner(
          item, task, saveDir, cleanUrl, refererHeader,
          allowFreshRetry: allowFreshRetry,
          isHindiAudio: isHindiAudio,
          preferredQuality: preferredQuality,
          excludedSourceUrls: excludedSourceUrls);
      if (task.subscription == null) _releaseByteSlot(task);
    } catch (e) {
      if (task.subscription == null) _releaseByteSlot(task);
      if (items.contains(item) && !item.isCompleted) {
        item.status = DownloadStatus.failed;
        item.speed = 'Failed';
        item.errorMessage =
            'Download nahi ho saka. Internet check kar ke Retry karo.';
        _notify();
        await _saveToStorage();
      }
    }
  }

  Future<DownloadResult> _downloadDirectFileInner(
    DownloadItem item,
    _ActiveDownloadTask task,
    Directory saveDir,
    String cleanUrl,
    String? refererHeader, {
    bool allowFreshRetry = true,
    bool isHindiAudio = false,
    String? preferredQuality,
    Set<String>? excludedSourceUrls,
  }) async {
    final itemKey = item.key;
    try {
      final uri = Uri.parse(cleanUrl);
      final ext = uri.path.toLowerCase().endsWith('.mkv') ? 'mkv' : 'mp4';
      final finalPath = '${saveDir.path}/${item.fileBase}.$ext';
      final partPath = '$finalPath.part';
      final partFile = File(partPath);
      final partMetaFile = File('$partPath.meta');

      // Pre-dual-language English downloads used the unsuffixed
      // file name (movie_<id>.mp4.part); adopt that .part (+meta,
      // so the same-source check below still guards it) instead
      // of restarting a nearly-finished download from zero.
      if (!item.isHindiAudio && !partFile.existsSync()) {
        final legacyBase = DownloadItem.fileBaseFor(item.movie.id,
            season: item.seasonNumber,
            episode: item.episodeNumber,
            mediaType: item.movie.mediaType);
        if (legacyBase != item.fileBase) {
          final legacyPart = File('${saveDir.path}/$legacyBase.$ext.part');
          if (legacyPart.existsSync()) {
            try {
              await legacyPart.rename(partPath);
              final legacyMeta = File('${legacyPart.path}.meta');
              if (legacyMeta.existsSync()) {
                await legacyMeta.rename('$partPath.meta');
              }
            } catch (_) {}
          }
        }
      }

      var resumeOffset = 0;
      var resumeSameUrl = false;
      String? resumeEtag;
      String? resumeLastModified;
      var resumeTotal = 0;
      if (partFile.existsSync()) {
        resumeOffset = partFile.lengthSync();
        // A .part may only resume from the SAME source it started
        // from. If the resolver now returns a different URL/encode,
        // appending would corrupt the file: start fresh instead.
        // D3: URL alone is not identity — the stored ETag /
        // Last-Modified / total are checked against the resume
        // response below (If-Range + explicit validation).
        var hasMeta = false;
        try {
          if (partMetaFile.existsSync()) {
            final meta = json.decode(await partMetaFile.readAsString());
            if (meta is Map) {
              hasMeta = true;
              resumeSameUrl = meta['url'] == cleanUrl;
              resumeEtag = meta['etag']?.toString();
              resumeLastModified = meta['lastModified']?.toString();
              resumeTotal = (meta['totalBytes'] as num?)?.toInt() ?? 0;
            }
          }
        } catch (_) {}
        // Abdul 2026-12-31: signed link expire ho kar fresh URL
        // aye to .part foran delete nahi hoga. Range request par
        // identity (ETag / exact total) verify ho to wahi bytes
        // aage badhenge; verify na ho to tab fresh start hoga.
        // Meta hi na ho to identity ka koi saboot nahi: purana
        // safe behaviour (delete + fresh) barqarar hai.
        if (!hasMeta || (resumeTotal > 0 && resumeOffset > resumeTotal)) {
          await _safeDeleteFile(partFile);
          await _safeDeleteFile(partMetaFile);
          resumeOffset = 0;
          resumeEtag = null;
          resumeLastModified = null;
          resumeTotal = 0;
        }
      }

      final abortedBeforeSend = await _abortIfRequested(item, task);
      if (abortedBeforeSend != null) return abortedBeforeSend;
      final client = http.Client();
      task.client = client;
      _activeTasks[itemKey] = task;

      // Abdul 2026-12-30 HTTP 403: kuch source sirf sahi
      // Referer/Origin par file dete hain, kuch Referer par
      // block karte hain. Pehle browser headers, 403 aye to
      // dusri header soorat try karo, phir fresh source.
      Future<http.StreamedResponse> sendWithHeaders(
          {required bool withReferer}) {
        final request = http.Request('GET', uri);
        request.headers['User-Agent'] = _webHeaders['User-Agent']!;
        request.headers['Accept'] = '*/*';
        if (withReferer && refererHeader != null) {
          request.headers['Referer'] = refererHeader;
          try {
            request.headers['Origin'] = Uri.parse(refererHeader).origin;
          } catch (_) {}
        } else {
          try {
            request.headers['Origin'] = uri.origin;
          } catch (_) {}
        }
        if (resumeOffset > 0) {
          request.headers['Range'] = 'bytes=$resumeOffset-';
          // D3: If-Range — server returns 200 (full file) instead
          // of a splice if the entity changed since the .part.
          final validator = (resumeEtag != null && resumeEtag!.isNotEmpty)
              ? resumeEtag
              : resumeLastModified;
          if (validator != null && validator.isNotEmpty) {
            request.headers['If-Range'] = validator;
          }
        }
        return client.send(request).timeout(const Duration(seconds: 15));
      }

      var response = await sendWithHeaders(withReferer: true);
      if (response.statusCode == 403 || response.statusCode == 401) {
        unawaited(response.stream.listen((_) {}).cancel());
        response = await sendWithHeaders(withReferer: false);
      }
      final abortedAfterSend = await _abortIfRequested(item, task);
      if (abortedAfterSend != null) {
        client.close();
        return abortedAfterSend;
      }

      // Finding 211: complete .part + 416 = finalize, not fail.
      // Abdul 2026-12-31: 416 ke Content-Range total se bhi
      // verify karo (meta total khali ho tab bhi complete file
      // Try Again par nahi jayegi).
      if (response.statusCode == 416 && resumeOffset > 0) {
        var metaTotal = resumeTotal;
        final rangeTotal416 =
            dlRangeNotSatisfiableTotal(response.headers['content-range']);
        if (rangeTotal416 > 0) metaTotal = rangeTotal416;
        client.close();
        if (metaTotal > 0 && resumeOffset == metaTotal) {
          await partFile.rename(finalPath);
          await _safeDeleteFile(partMetaFile);
          if (identical(_activeTasks[itemKey], task)) {
            _activeTasks.remove(itemKey);
          }
          item.status = DownloadStatus.completed;
          item.isCompleted = true;
          item.progress = 1.0;
          item.receivedBytes = resumeOffset;
          item.totalBytes = resumeOffset;
          item.localPath = finalPath;
          item.speed = 'Completed';
          _notify();
          await _saveToStorage();
          return const DownloadResult(
            outcome: DownloadOutcome.alreadyCompleted,
            message: 'Download completed.',
          );
        }
        // 416 magar part total ke barabar nahi: ye source ab
        // dusri file hai. Part splice nahi hoga; fresh same-
        // language/quality source khud try hoga, Try Again nahi.
        await _safeDeleteFile(partFile);
        await _safeDeleteFile(partMetaFile);
        if (item.autoRetryCount < 3 &&
            !task.cancelRequested &&
            !task.pauseRequested) {
          item.autoRetryCount++;
          if (identical(_activeTasks[itemKey], task)) {
            _activeTasks.remove(itemKey);
          }
          item.sourceUrl = null;
          item.status = DownloadStatus.paused;
          item.speed = 'Source badal gaya, khud fresh try...';
          _notify();
          await _saveToStorage();
          return startDownload(item.movie,
              season: item.seasonNumber,
              episode: item.episodeNumber,
              episodeTitle: item.episodeTitle,
              isHindiAudio: item.isHindiAudio,
              preferredQuality: preferredQuality ?? item.preferredQuality,
              excludedSourceUrls: {...?excludedSourceUrls, cleanUrl});
        }
        if (identical(_activeTasks[itemKey], task)) {
          _activeTasks.remove(itemKey);
        }
        item.status = DownloadStatus.failed;
        item.isCompleted = false;
        item.speed = 'Source changed';
        item.errorMessage =
            'Download source changed. Tap retry to start fresh.';
        _notify();
        await _saveToStorage();
        return DownloadResult(
          outcome: DownloadOutcome.failed,
          message: item.errorMessage!,
        );
      }

      final contentType = response.headers['content-type'];
      if (!isValidMediaResponse(response.statusCode, contentType)) {
        client.close();
        // Finding 40: saved signed link expired (403/404/410) —
        // discard it and resolve a fresh source once instead of
        // failing on the same dead link forever.
        // Auto-try: user ko retry dabana na pare. Same language
        // + same quality mein fresh source, zyada se zyada 3 bar.
        if (item.autoRetryCount < 3 &&
            _isDeadSourceStatus(response.statusCode) &&
            !task.cancelRequested &&
            !task.pauseRequested) {
          item.autoRetryCount++;
          if (identical(_activeTasks[itemKey], task)) {
            _activeTasks.remove(itemKey);
          }
          item.sourceUrl = null;
          item.status = DownloadStatus.paused;
          item.speed =
              'Source fail, khud dusra ${isHindiAudio ? 'Hindi' : 'English'} source try kar raha hai (${item.autoRetryCount}/3)...';
          _notify();
          await _saveToStorage();
          return startDownload(
            item.movie,
            season: item.seasonNumber,
            episode: item.episodeNumber,
            episodeTitle: item.episodeTitle,
            isHindiAudio: item.isHindiAudio,
            preferredQuality: preferredQuality ?? item.preferredQuality,
            excludedSourceUrls: {...?excludedSourceUrls, cleanUrl},
          );
        }
        _activeTasks.remove(itemKey);
        item.status = DownloadStatus.failed;
        item.isCompleted = false;
        item.speed = 'Source band';
        // A streaming playlist slipped through as a media URL: report it
        // honestly as "no direct MP4" instead of a generic failure.
        final isHlsContent =
            (contentType ?? '').toLowerCase().contains('mpegurl');
        item.errorMessage = isHlsContent
            ? _noDirectMp4Message(item.isEpisode)
            : response.statusCode >= 400
                ? 'Is ${item.isHindiAudio ? 'Hindi' : 'English'} download ka source band mila. Thodi der baad Retry karo, app dusra source try karegi.'
                : 'Ye file download ke qabil nahi mili. Retry karo, app dusra source try karegi.';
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

      // A 206 must start exactly at our resume offset; anything else
      // would splice two files together.
      if (response.statusCode == 206 && resumeOffset > 0) {
        final range = response.headers['content-range'] ?? '';
        final startMatch = RegExp(r'bytes\s+(\d+)-').firstMatch(range);
        final rangeStart =
            startMatch == null ? null : int.tryParse(startMatch.group(1)!);
        if (rangeStart != resumeOffset) {
          client.close();
          _activeTasks.remove(itemKey);
          await _safeDeleteFile(partFile);
          await _safeDeleteFile(partMetaFile);
          if (item.autoRetryCount < 3 &&
              !task.cancelRequested &&
              !task.pauseRequested) {
            item.autoRetryCount++;
            if (identical(_activeTasks[itemKey], task)) {
              _activeTasks.remove(itemKey);
            }
            item.sourceUrl = null;
            item.status = DownloadStatus.paused;
            item.speed = 'Source badal gaya, khud fresh try...';
            _notify();
            await _saveToStorage();
            return startDownload(item.movie,
                season: item.seasonNumber,
                episode: item.episodeNumber,
                episodeTitle: item.episodeTitle,
                isHindiAudio: item.isHindiAudio,
                preferredQuality: preferredQuality ?? item.preferredQuality,
                excludedSourceUrls: {...?excludedSourceUrls, cleanUrl});
          }
          item.status = DownloadStatus.failed;
          item.isCompleted = false;
          item.speed = 'Source changed';
          item.errorMessage =
              'Download source changed. Tap retry to start fresh.';
          _notify();
          await _saveToStorage();
          return DownloadResult(
            outcome: DownloadOutcome.failed,
            message: item.errorMessage!,
          );
        }
      }

      // D3: resume identity validation. If the entity changed
      // (ETag differs) or the total size differs from the .part
      // meta, appending would splice two encodes: discard the
      // .part and fresh-try another source, same language.
      if (resumeOffset > 0 && response.statusCode == 206) {
        final responseEtag = response.headers['etag'];
        final rangeHeader = response.headers['content-range'] ?? '';
        final totalMatch = RegExp(r'/(\d+)\s*$').firstMatch(rangeHeader);
        final responseTotal =
            totalMatch == null ? 0 : int.tryParse(totalMatch.group(1)!) ?? 0;
        final identityOk = dlResumeIdentityOk(
          sameUrl: resumeSameUrl,
          storedEtag: resumeEtag,
          responseEtag: responseEtag,
          storedTotalBytes: resumeTotal,
          responseTotalBytes: responseTotal,
        );
        if (!identityOk) {
          client.close();
          if (identical(_activeTasks[itemKey], task)) {
            _activeTasks.remove(itemKey);
          }
          await _safeDeleteFile(partFile);
          await _safeDeleteFile(partMetaFile);
          if (item.autoRetryCount < 3 &&
              !task.cancelRequested &&
              !task.pauseRequested) {
            item.autoRetryCount++;
            item.sourceUrl = null;
            item.status = DownloadStatus.paused;
            item.speed = 'Source badal gaya, khud fresh try...';
            _notify();
            await _saveToStorage();
            return startDownload(item.movie,
                season: item.seasonNumber,
                episode: item.episodeNumber,
                episodeTitle: item.episodeTitle,
                isHindiAudio: item.isHindiAudio,
                preferredQuality: preferredQuality ?? item.preferredQuality,
                excludedSourceUrls: {...?excludedSourceUrls, cleanUrl});
          }
          item.status = DownloadStatus.failed;
          item.isCompleted = false;
          item.speed = 'Source changed';
          item.errorMessage =
              'Download source changed. Tap retry to start fresh.';
          _notify();
          await _saveToStorage();
          return DownloadResult(
            outcome: DownloadOutcome.failed,
            message: item.errorMessage!,
          );
        }
      }

      final contentLength = response.contentLength ?? 0;
      // Finding 211: Content-Range total is the real file size;
      // a capped 206 must not redefine the total as its slice.
      final rangeTotal = () {
        final range = response.headers['content-range'] ?? '';
        final m = RegExp(r'/(\d+)\s*$').firstMatch(range);
        return m == null ? 0 : int.tryParse(m.group(1)!) ?? 0;
      }();
      final expectedTotalBytes = rangeTotal > 0
          ? rangeTotal
          : (contentLength > 0 ? (resumeOffset + contentLength) : 0);

      // Record source identity beside the .part for safe resume.
      try {
        await partMetaFile.writeAsString(json.encode({
          'url': cleanUrl,
          'totalBytes': expectedTotalBytes,
          'etag': response.headers['etag'],
          'lastModified': response.headers['last-modified'],
        }));
      } catch (_) {}

      // Check free storage space if expectedTotalBytes is known.
      // Finding 73: count the remaining bytes of other active and
      // queued downloads too, so a queue cannot promise more than
      // the device can hold.
      if (expectedTotalBytes > 0) {
        final otherRemaining = items
            .where((i) =>
                i.key != item.key && i.isActive && i.totalBytes > 0)
            .fold<int>(
                0,
                (sum, i) =>
                    sum +
                    (i.totalBytes - i.receivedBytes)
                        .clamp(0, i.totalBytes));
        final freeBytes = await SettingsService().getAvailableStorageBytes();
        if (freeBytes != null &&
            freeBytes <
                (expectedTotalBytes -
                    resumeOffset +
                    otherRemaining +
                    10 * 1024 * 1024)) {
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
      // Abdul 2026-12-31: jo session asal bytes aage badhaye,
      // us ke baad tootna purani nakamiyon mein nahi gina
      // jayega — download aage badhta rahe to khud resume hota
      // rahega, Try Again par nahi rukega.
      final sessionStartBytes = resumeOffset;
      var progressBudgetReset = false;
      // Fast download: coalesce small network chunks into 256 KB
      // writes so disk/main thread are not hit per tiny chunk.
      final writeBuffer = BytesBuilder(copy: false);
      // D8 backpressure: bytes handed to the sink but not yet
      // flushed. Past 4 MB the network subscription pauses until
      // the disk catches up, so a slow disk cannot balloon RAM.
      var pendingSinkBytes = 0;
      var flushingSink = false;
      var lastUpdate = DateTime.now();
      var bytesSinceLastUpdate = 0;
      var lastWifiCheck = DateTime.now();
      var wifiCheckInFlight = false;

      final completer = Completer<DownloadResult>();
      // Finding 39: file-write errors (storage full) must fail the
      // download, never produce a Completed corrupt file.
      Object? writeError;
      sink.done.then((_) {}, onError: (Object e) {
        writeError = e;
      });

      // Finding 140: 45s idle timeout, stalled stream errors
      // into the existing failure/resume path.
      task.subscription = response.stream
          .timeout(const Duration(seconds: 45))
          .listen(
        (chunk) {
          writeBuffer.add(chunk);
          if (writeBuffer.length >= 256 * 1024) {
            final bytes = writeBuffer.takeBytes();
            pendingSinkBytes += bytes.length;
            sink.add(bytes);
            if (pendingSinkBytes >= 4 * 1024 * 1024 && !flushingSink) {
              flushingSink = true;
              task.subscription?.pause();
              sink.flush().then((_) {
                pendingSinkBytes = 0;
                flushingSink = false;
                if (!task.cancelRequested && !task.pauseRequested) {
                  task.subscription?.resume();
                }
              }).catchError((Object e) {
                writeError = e;
                flushingSink = false;
              });
            }
          }
          receivedBytes += chunk.length;
          bytesSinceLastUpdate += chunk.length;
          if (!progressBudgetReset &&
              dlSessionMadeProgress(receivedBytes - sessionStartBytes)) {
            progressBudgetReset = true;
            if (item.autoRetryCount != 0) item.autoRetryCount = 0;
          }
          item.receivedBytes = receivedBytes;

          final now = DateTime.now();
          // Wi-Fi-only must hold for the whole download, not just the
          // start: if Wi-Fi drops mid-download, pause instead of
          // silently continuing on mobile data.
          if (SettingsService().wifiOnlyDownload &&
              !wifiCheckInFlight &&
              now.difference(lastWifiCheck) > const Duration(seconds: 5)) {
            lastWifiCheck = now;
            wifiCheckInFlight = true;
            SettingsService().isWifiConnected().then((isWifi) {
              wifiCheckInFlight = false;
              if (!isWifi &&
                  !task.cancelRequested &&
                  !task.pauseRequested) {
                pauseDownload(item.movie.id,
                    season: item.seasonNumber,
                    episode: item.episodeNumber,
                    isHindiAudio: item.isHindiAudio,
                    mediaType: item.movie.mediaType);
              }
            }).catchError((_) {
              wifiCheckInFlight = false;
            });
          }
          final diff = now.difference(lastUpdate).inMilliseconds;
          if (diff >= 500) {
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
          if (writeBuffer.length > 0) {
            sink.add(writeBuffer.takeBytes());
          }
          final closeError = await _closeTaskHandles(itemKey, task);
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

          // Integrity validation (Finding 39): compare the ACTUAL
          // bytes on disk, not only the network counter, and treat
          // any write/close error as failure. The .part is kept so
          // the user can resume after freeing storage.
          final actualBytes =
              partFile.existsSync() ? partFile.lengthSync() : 0;
          // Abdul 2026-12-31: server near-complete par stream
          // band kar de to purana code .part DELETE kar ke
          // failed/Try Again bol deta tha. Ab partial verify
          // hota hai: short file wahi source, wahi language,
          // wahi quality se actual bytes se resume hogi.
          final verdict = dlPartVerdict(
            actualBytes: actualBytes,
            expectedTotalBytes: expectedTotalBytes,
            receivedBytes: receivedBytes,
            writeFailed: writeError != null || closeError != null,
          );
          if (verdict == DlPartVerdict.resumeSameSource &&
              items.contains(item)) {
            item.receivedBytes = actualBytes;
            if (expectedTotalBytes > 0) {
              item.totalBytes = expectedTotalBytes;
              item.progress =
                  (actualBytes / expectedTotalBytes).clamp(0.0, 0.99);
            }
            item.errorMessage = null;
            if (item.autoRetryCount < 3) {
              item.autoRetryCount++;
              item.status = DownloadStatus.resolving;
              item.speed =
                  'Download adhoora ruka, wahi se khud resume (${item.autoRetryCount}/3)...';
              _notify();
              await _saveToStorage();
              unawaited(Future<void>.delayed(const Duration(seconds: 2),
                  () async {
                if (!items.contains(item) || item.isCompleted) return;
                if (_activeTasks.containsKey(item.key)) return;
                await resumeDownload(item.movie.id,
                    season: item.seasonNumber,
                    episode: item.episodeNumber,
                    isHindiAudio: item.isHindiAudio,
                    mediaType: item.movie.mediaType);
              }));
              if (!completer.isCompleted) {
                completer.complete(const DownloadResult(
                  outcome: DownloadOutcome.started,
                  message: 'Incomplete download, auto-resuming.',
                ));
              }
              return;
            }
            // Budget khatam: part phir bhi mehfooz, Retry wahi
            // se resume karega (progress zero nahi hogi).
            item.status = DownloadStatus.failed;
            item.isCompleted = false;
            item.speed = 'Adhoora ruka';
            item.errorMessage =
                'Download adhoora ruk gaya. Retry karo, wahi se aage badhega.';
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
          final lengthOk = verdict == DlPartVerdict.complete;
          if (!lengthOk || !partFile.existsSync()) {
            // Sirf write/storage error ya na-qabil-e-bharosa
            // splice par yahan atay hain; part tab bhi delete
            // nahi hota jab tak user khud cancel/remove na kare.
            item.status = DownloadStatus.failed;
            item.isCompleted = false;
            item.receivedBytes = actualBytes;
            item.speed = (writeError != null || closeError != null)
                ? 'Low Storage'
                : 'Corrupted / Incomplete';
            item.errorMessage = (writeError != null || closeError != null)
                ? 'Storage full or write failed. Free space and resume.'
                : 'File integrity check failed. Retry karo, download wahi se aage badhega.';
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
          await _safeDeleteFile(partMetaFile);

          item.progress = 1.0;
          item.isCompleted = true;
          item.status = DownloadStatus.completed;
          item.speed = 'Completed';
          item.size = _formatBytes(receivedBytes, receivedBytes);
          item.localPath = finalPath;
          item.errorMessage = null;
          item.note = null;
          item.autoRetryCount = 0;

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
          // Buffer mein reh gaye bytes bhi disk par likho taake
          // resume bilkul wahi se ho jahan download toota tha.
          if (writeBuffer.length > 0) {
            try {
              sink.add(writeBuffer.takeBytes());
            } catch (_) {}
          }
          await _closeTaskHandles(itemKey, task);
          final onDiskBytes =
              partFile.existsSync() ? partFile.lengthSync() : 0;
          if (onDiskBytes > 0) {
            item.receivedBytes = onDiskBytes;
            if (expectedTotalBytes > 0) {
              item.totalBytes = expectedTotalBytes;
              item.progress =
                  (onDiskBytes / expectedTotalBytes).clamp(0.0, 0.99);
            }
          }
          // Network toot jaye to khud resume try, same language/
          // quality, user ko retry dabana na pare (max 3).
          if (!task.cancelRequested &&
              !task.pauseRequested &&
              item.autoRetryCount < 3 &&
              items.contains(item)) {
            item.autoRetryCount++;
            item.status = DownloadStatus.resolving;
            item.speed =
                'Connection toota, khud dobara try (${item.autoRetryCount}/3)...';
            item.errorMessage = null;
            _notify();
            await _saveToStorage();
            unawaited(Future<void>.delayed(const Duration(seconds: 3),
                () async {
              if (!items.contains(item) || item.isCompleted) return;
              if (_activeTasks.containsKey(item.key)) return;
              await resumeDownload(item.movie.id,
                  season: item.seasonNumber,
                  episode: item.episodeNumber,
                  isHindiAudio: item.isHindiAudio,
                  mediaType: item.movie.mediaType);
            }));
            if (!completer.isCompleted) {
              completer.complete(const DownloadResult(
                outcome: DownloadOutcome.started,
                message: 'Connection lost, auto-retrying.',
              ));
            }
            return;
          }
          item.status = DownloadStatus.failed;
          item.isCompleted = false;
          item.speed = 'Connection Lost';
          item.errorMessage =
              'Internet connection toot gaya. Retry karo, download wahi se aage badhega.';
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
      final aborted = await _abortIfRequested(item, task);
      if (aborted != null) return aborted;
      debugPrint('[DownloadService] Download error: $e');
      if (identical(_activeTasks[itemKey], task)) {
        _activeTasks.remove(itemKey);
      }
      // Abdul 2026-12-31: request/timeout par tootna bhi khud
      // resume hoga (wahi source/language/quality), foran
      // Try Again nahi — khaas kar jab .part ke bytes maujood
      // hon. Budget sirf lagatar bina-progress nakami par
      // khatam hota hai (progress par reset, upar chunk path).
      if (!task.cancelRequested &&
          !task.pauseRequested &&
          item.autoRetryCount < 3 &&
          items.contains(item) &&
          !item.isCompleted) {
        item.autoRetryCount++;
        item.status = DownloadStatus.resolving;
        item.speed =
            'Connection toota, khud dobara try (${item.autoRetryCount}/3)...';
        item.errorMessage = null;
        _notify();
        await _saveToStorage();
        unawaited(Future<void>.delayed(const Duration(seconds: 3),
            () async {
          if (!items.contains(item) || item.isCompleted) return;
          if (_activeTasks.containsKey(item.key)) return;
          await resumeDownload(item.movie.id,
              season: item.seasonNumber,
              episode: item.episodeNumber,
              isHindiAudio: item.isHindiAudio,
              mediaType: item.movie.mediaType);
        }));
        return const DownloadResult(
          outcome: DownloadOutcome.started,
          message: 'Connection lost, auto-retrying.',
        );
      }
      item.status = DownloadStatus.failed;
      item.isCompleted = false;
      item.speed = 'Failed';
      item.errorMessage =
            'Download nahi ho saka. Internet check kar ke Retry karo, download wahi se aage badhega.';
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
  /// Finding 73 gate for HLS: waits as Queued for a byte slot
  /// (callers already run this unawaited), then runs the segment
  /// download; the slot is released in finally on every exit.
  Future<void> _downloadHls(
    DownloadItem item,
    _ActiveDownloadTask task,
    Directory saveDir,
    String m3u8Url,
    String? refererHeader, {
    bool preferHindi = false,
    String? preferredQuality,
  }) async {
    final granted = await _waitForByteSlot(item, task);
    if (!granted) {
      if (task.pauseRequested &&
          items.contains(item) &&
          !item.isCompleted) {
        item.status = DownloadStatus.paused;
        item.speed = 'Paused';
        _notify();
        await _saveToStorage();
      }
      return;
    }
    try {
      await _downloadHlsInner(item, task, saveDir, m3u8Url, refererHeader,
          preferHindi: preferHindi, preferredQuality: preferredQuality);
    } finally {
      _releaseByteSlot(task);
    }
  }

  Future<void> _downloadHlsInner(
    DownloadItem item,
    _ActiveDownloadTask task,
    Directory saveDir,
    String m3u8Url,
    String? refererHeader, {
    bool preferHindi = false,
    String? preferredQuality,
  }) async {
    final itemKey = item.key;
    final client = http.Client();
    task.client = client;
    _activeTasks[itemKey] = task;
    final hlsDir = Directory('${saveDir.path}/${item.fileBase}_hls');

    Future<void> fail(String message,
        {bool autoRetry = true, bool sameSourceResume = false}) async {
      if (task.cancelRequested) {
        if (identical(_activeTasks[itemKey], task)) _activeTasks.remove(itemKey); // Finding 145
        try {
          client.close();
        } catch (_) {}
        if (identical(_activeTasks[itemKey], task)) await _safeDeleteDir(hlsDir);
        return;
      }
      if (task.pauseRequested) {
        if (identical(_activeTasks[itemKey], task)) _activeTasks.remove(itemKey); // Finding 145
        try {
          client.close();
        } catch (_) {}
        if (items.contains(item) && !item.isCompleted) {
          item.status = DownloadStatus.paused;
          item.speed = 'Paused';
          _notify();
          await _saveToStorage();
        }
        return;
      }
      if (identical(_activeTasks[itemKey], task)) _activeTasks.remove(itemKey); // Finding 145
      try {
        client.close();
      } catch (_) {}
      // Abdul 2026-12-31: segment near-complete par fail ho to
      // wahi playlist resume hogi, maujooda segments reuse
      // honge (identity guard), fresh source par segments
      // wipe nahi honge. Language/quality item par locked.
      if (autoRetry && sameSourceResume && item.autoRetryCount < 3) {
        item.autoRetryCount++;
        item.sourceUrl = m3u8Url;
        item.status = DownloadStatus.resolving;
        item.speed =
            'Segment ruka, wahi se khud resume (${item.autoRetryCount}/3)...';
        item.errorMessage = null;
        _notify();
        await _saveToStorage();
        unawaited(Future<void>.delayed(const Duration(seconds: 2),
            () async {
          if (!items.contains(item) || item.isCompleted) return;
          if (_activeTasks.containsKey(item.key)) return;
          await resumeDownload(item.movie.id,
              season: item.seasonNumber,
              episode: item.episodeNumber,
              isHindiAudio: item.isHindiAudio,
              mediaType: item.movie.mediaType);
        }));
        return;
      }
      // Auto fresh source, same language + quality (max 3).
      if (autoRetry && item.autoRetryCount < 3) {
        item.autoRetryCount++;
        item.sourceUrl = null;
        item.status = DownloadStatus.paused;
        item.speed =
            'Source fail, khud dusra ${preferHindi ? 'Hindi' : 'English'} source try (${item.autoRetryCount}/3)...';
        item.errorMessage = null;
        _notify();
        await _saveToStorage();
        unawaited(startDownload(item.movie,
            season: item.seasonNumber,
            episode: item.episodeNumber,
            episodeTitle: item.episodeTitle,
            isHindiAudio: item.isHindiAudio,
            preferredQuality: preferredQuality ?? item.preferredQuality,
            excludedSourceUrls: {m3u8Url}));
        return;
      }
      item.status = DownloadStatus.failed;
      item.isCompleted = false;
      // Segments disk par hain to progress zero nahi dikhegi;
      // Retry wahi playlist se segments reuse karega.
      if (item.receivedBytes <= 0) item.progress = 0.0;
      item.speed = 'Unavailable';
      item.errorMessage = message;
      _notify();
      await _saveToStorage();
    }

    try {
      // Finding 212: keep segments for resume; identity check
      // below clears them only if the playlist changed.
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
        // Finding 196: playlist byte cap (8 MB).
        final builder = BytesBuilder(copy: false);
        await for (final chunk
            in res.stream.timeout(const Duration(seconds: 45))) {
          builder.add(chunk);
          if (builder.length > 8 * 1024 * 1024) return null;
        }
        return utf8.decode(builder.takeBytes(), allowMalformed: true);
      }

      item.speed = 'Fetching playlist...';
      item.note = null;
      _notify();

      final masterText = await fetchText(m3u8Url);
      if (masterText == null || !masterText.contains('#EXTM3U')) {
        await fail(
            'Could not read the HLS playlist for "${item.displayTitle}". Try another server.');
        return;
      }
      if (_hlsLooksEncrypted(masterText)) {
        await fail(
            'This stream is encrypted and cannot be saved offline. Try another server.', autoRetry: false);
        return;
      }

      final parsed = _parseHlsMaster(masterText, m3u8Url);
      _HlsVariant? chosen;
      String? chosenAudioGroup;
      if (parsed.variants.isNotEmpty) {
        // Finding 186: honour selected quality (nearest at/below),
        // Auto keeps highest. Height from RESOLUTION, else
        // bandwidth bands as a proxy.
        final quality = preferredQuality ?? SettingsService().defaultQuality;
        final targetHeight = quality == '480p'
            ? 480
            : quality == '720p'
                ? 720
                : quality == '1080p'
                    ? 1080
                    : 0;
        int heightOf(_HlsVariant v) {
          final m = RegExp(r'x(\d+)').firstMatch(v.resolution ?? '');
          if (m != null) return int.tryParse(m.group(1)!) ?? 0;
          if (v.bandwidth >= 6000000) return 1080;
          if (v.bandwidth >= 2500000) return 720;
          if (v.bandwidth > 0) return 480;
          return 0;
        }

        List<_HlsVariant> rank(List<_HlsVariant> pool) {
          // D9: sort by height first, bandwidth second. Bandwidth
          // alone let a high-bitrate 480p beat the chosen 720p and
          // a low-bitrate 1080p lose to 720p on Auto.
          final sorted = List<_HlsVariant>.from(pool)
            ..sort((a, b) {
              final byHeight = heightOf(b).compareTo(heightOf(a));
              return byHeight != 0
                  ? byHeight
                  : b.bandwidth.compareTo(a.bandwidth);
            });
          if (targetHeight == 0) return sorted;
          // heightOf 0 = unknown (no RESOLUTION, no bandwidth):
          // it must not pass as 'at or below' the chosen quality.
          final atOrBelow = sorted
              .where((v) =>
                  heightOf(v) > 0 && heightOf(v) <= targetHeight)
              .toList();
          if (atOrBelow.isNotEmpty) return atOrBelow;
          // Nothing at/below: smallest height above the target.
          final above = sorted.where((v) => heightOf(v) > 0).toList();
          return above.isNotEmpty ? [above.last] : [sorted.first];
        }

        final sorted = rank(parsed.variants);
        bool groupHasHindi(String? group) =>
            group != null &&
            parsed.audio.any((a) =>
                a.groupId == group &&
                ((a.language ?? '').toLowerCase().contains('hin') ||
                    (a.name ?? '').toLowerCase().contains('hindi')));
        bool groupHasNonHindi(String? group) =>
            group != null &&
            parsed.audio.any((a) =>
                a.groupId == group &&
                !((a.language ?? '').toLowerCase().contains('hin') ||
                    (a.name ?? '').toLowerCase().contains('hindi')));
        if (preferHindi) {
          final withHindi =
              sorted.where((v) => groupHasHindi(v.audioGroup)).toList();
          if (withHindi.isNotEmpty) {
            chosen = withHindi.first;
          } else if (parsed.audio.isNotEmpty) {
            // D7: renditions exist but none is Hindi, and a muxed
            // variant cannot prove Hindi either — never save an
            // English file labelled Hindi. Fresh Hindi source.
            await fail(
                'Is source par Hindi audio nahi hai, dusra Hindi source try ho raha hai.');
            return;
          } else {
            chosen = sorted.first; // muxed, source was Hindi-picked
          }
        } else {
          // D7 mirror: English target must not take a variant
          // whose only audio is Hindi when alternatives exist.
          final englishSafe = sorted
              .where((v) =>
                  v.audioGroup == null || groupHasNonHindi(v.audioGroup))
              .toList();
          if (englishSafe.isNotEmpty) {
            chosen = englishSafe.first;
          } else if (parsed.audio.isNotEmpty) {
            await fail(
                'Is source par English audio nahi hai, dusra English source try ho raha hai.');
            return;
          } else {
            chosen = sorted.first;
          }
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
            'This stream is encrypted and cannot be saved offline. Try another server.', autoRetry: false);
        return;
      }
      // Finding 210: byte-range HLS would download the whole file
      // per segment; reject clearly instead of corrupting.
      if (videoText.contains('#EXT-X-BYTERANGE')) {
        await fail(
            'This server uses byte-range streaming which cannot be '
            'saved offline yet. Try another server.', autoRetry: false);
        return;
      }
      final video = _parseHlsMedia(videoText, videoPlaylistUrl);
      if (video.segmentUris.isEmpty) {
        await fail(
            'The playlist for "${item.displayTitle}" has no video segments. Try another server.');
        return;
      }
      // D10: no ENDLIST = live/partial playlist; saving it would
      // complete a truncated file. Reject, fresh source tries.
      if (!video.endList) {
        await fail(
            'Ye stream abhi complete nahi hai (live/partial), dusra source try ho raha hai.');
        return;
      }
      // Finding 186: estimated size vs free storage pre-check.
      if (chosen != null && chosen.bandwidth > 0) {
        final totalDuration =
            video.segmentDurations.fold<double>(0, (a, b) => a + b);
        if (totalDuration > 0) {
          final estimated =
              (chosen.bandwidth / 8 * totalDuration * 1.1).round();
          final free = await SettingsService()
                  .getAvailableStorageBytes()
                  .catchError((_) => -1) ??
              -1;
          // Same accounting as direct downloads: other active /
          // queued downloads still need their remaining bytes,
          // plus a small safety margin. Segments already on disk
          // from an earlier attempt do not need space again.
          final otherRemaining = items
              .where((i) =>
                  i.key != item.key && i.isActive && i.totalBytes > 0)
              .fold<int>(
                  0,
                  (sum, i) =>
                      sum +
                      (i.totalBytes - i.receivedBytes)
                          .clamp(0, i.totalBytes));
          final stillNeeded = (estimated - item.receivedBytes)
                  .clamp(0, estimated) +
              otherRemaining +
              10 * 1024 * 1024;
          if (free > 0 && stillNeeded > free) {
            await fail(
                'Not enough storage for "${item.displayTitle}" '
                '(needs about ${(estimated / 1048576).round()} MB). '
                'Free space or lower Download Quality.',
                autoRetry: false);
            return;
          }
        }
      }

      // Audio rendition for the chosen variant's group (a separate audio
      // track, e.g. Hindi/Urdu alongside the video).
      _HlsAudioRendition? audioChoice;
      _HlsMediaPlaylist? audio;
      if (chosenAudioGroup != null) {
        final group =
            parsed.audio.where((a) => a.groupId == chosenAudioGroup).toList();
        if (group.isNotEmpty) {
          bool isHindiTrack(_HlsAudioRendition a) =>
              (a.language ?? '').toLowerCase().contains('hin') ||
              (a.name ?? '').toLowerCase().contains('hindi');
          bool isEnglishTrack(_HlsAudioRendition a) {
            final lang = (a.language ?? '').toLowerCase();
            final name = (a.name ?? '').toLowerCase();
            return lang == 'en' ||
                lang.startsWith('en-') ||
                lang.contains('eng') ||
                name.contains('english');
          }

          if (preferHindi) {
            audioChoice = group.where(isHindiTrack).firstOrNull;
            if (audioChoice == null) {
              // Hindi manga tha, English khud nahi lagegi.
              await fail(
                  'Is source par Hindi audio nahi hai, dusra Hindi source try ho raha hai.');
              return;
            }
          } else {
            audioChoice = group.where(isEnglishTrack).firstOrNull ??
                group
                    .where((a) => a.isDefault && !isHindiTrack(a))
                    .firstOrNull ??
                group.where((a) => !isHindiTrack(a)).firstOrNull;
            if (audioChoice == null) {
              await fail(
                  'Is source par English audio nahi hai, dusra English source try ho raha hai.');
              return;
            }
          }
          final audioText = await fetchText(audioChoice.uri);
          if (audioText != null &&
              audioText.contains('#EXTM3U') &&
              !_hlsLooksEncrypted(audioText)) {
            final parsedAudio = _parseHlsMedia(audioText, audioChoice.uri);
            // D10: partial audio playlist is not a complete track.
            if (parsedAudio.segmentUris.isNotEmpty && parsedAudio.endList) {
              audio = parsedAudio;
            }
          }
          if (audio == null) {
            // D6: a separate-audio source whose audio cannot be
            // saved must NOT complete as a silent file. Fail now
            // (before downloading all video) and fresh-try.
            await fail(
                'Is source ki audio nahi mili, dusra ${preferHindi ? 'Hindi' : 'English'} source try ho raha hai.');
            return;
          }
        } else {
          // Variant names an audio group that does not exist:
          // video alone would be silent. Same D6 rule.
          await fail(
              'Audio segment ruk gaya. Retry karo, wahi se aage badhega.',
              sameSourceResume: true);
          return;
        }
      }

      // Finding 76: subtitle renditions for the chosen variant's
      // SUBTITLES group (or every rendition when the variant does
      // not name a group). A subtitle playlist that cannot be
      // read never fails the download — the track is dropped and
      // the completed item carries a note saying subtitles did
      // not come offline.
      final subtitleTracks =
          <({_HlsSubtitleRendition rendition, _HlsMediaPlaylist playlist})>[];
      var subtitlesFailed = false;
      final subtitleGroup = chosen?.subtitlesGroup;
      final subtitleCandidates = subtitleGroup != null
          ? parsed.subtitles
              .where((s) => s.groupId == subtitleGroup)
              .toList()
          : parsed.subtitles;
      final videoDurationSeconds = video.segmentDurations
          .fold<double>(0, (sum, d) => sum + d);
      for (final sub in subtitleCandidates) {
        var added = false;
        try {
          final subText = await fetchText(sub.uri);
          if (subText != null &&
              subText.contains('#EXTM3U') &&
              !_hlsLooksEncrypted(subText)) {
            final parsedSub = _parseHlsMedia(subText, sub.uri);
            if (parsedSub.segmentUris.isNotEmpty && parsedSub.endList) {
              subtitleTracks
                  .add((rendition: sub, playlist: parsedSub));
              added = true;
            }
          } else if (subText != null && subText.trim().isNotEmpty) {
            // Single-file subtitle rendition: the URI itself is
            // one .vtt/.srt file, not a playlist. It downloads as
            // a one-segment track below (relative URIs were
            // already resolved against the master in parsing).
            final subPath =
                Uri.tryParse(sub.uri)?.path.toLowerCase() ?? '';
            if (subPath.endsWith('.vtt') ||
                subPath.endsWith('.srt') ||
                subPath.endsWith('.ttml') ||
                subPath.endsWith('.dfxp')) {
              subtitleTracks.add((
                rendition: sub,
                playlist: _HlsMediaPlaylist(
                  segmentUris: [sub.uri],
                  segmentDurations: [
                    videoDurationSeconds > 0
                        ? videoDurationSeconds
                        : video.targetDuration.toDouble()
                  ],
                  targetDuration: video.targetDuration,
                  mediaSequence: 0,
                  endList: true,
                ),
              ));
              added = true;
            }
          }
        } catch (_) {
          added = false;
        }
        if (!added) {
          subtitlesFailed = true;
          debugPrint(
              '[DownloadService] HLS subtitle playlist unavailable '
              '(${sub.name ?? sub.language ?? sub.uri}), '
              'continuing without that track.');
        }
      }

      var totalSegments = video.segmentUris.length +
          (audio?.segmentUris.length ?? 0) +
          subtitleTracks.fold<int>(
              0, (sum, t) => sum + t.playlist.segmentUris.length) +
          (video.mapUri != null ? 1 : 0) +
          (audio?.mapUri != null ? 1 : 0);
      if (totalSegments <= 0) totalSegments = 1;
      var doneSegments = 0;
      var receivedBytes = 0;
      var sessionNewBytes = 0;

      Future<bool> fetchSegment(String url, File out,
          {bool allowTextMarkup = false}) async {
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
        // D2: write to <segment>.part and rename only after the
        // whole segment validates. An interrupted segment used
        // to sit under its final name and be reused as complete.
        final part = File('${out.path}.part');
        // Finding 196: stream straight to disk (no whole segment
        // in RAM), 64 MB per-segment cap.
        final sink = part.openWrite();
        var count = 0;
        var firstByte = -1;
        var sinceFlush = 0;
        try {
          await for (final chunk
              in res.stream.timeout(const Duration(seconds: 45))) {
            if (chunk.isEmpty) continue;
            if (firstByte < 0) firstByte = chunk[0];
            count += chunk.length;
            if (count > 64 * 1024 * 1024) {
              await sink.close();
              await _safeDeleteFile(part);
              return false;
            }
            sink.add(chunk);
            // D8: flush every 1 MB; awaiting inside await-for
            // pauses the network stream (real backpressure).
            sinceFlush += chunk.length;
            if (sinceFlush >= 1024 * 1024) {
              sinceFlush = 0;
              await sink.flush();
            }
          }
          await sink.flush();
          await sink.close();
        } catch (_) {
          try {
            await sink.close();
          } catch (_) {}
          await _safeDeleteFile(part);
          rethrow;
        }
        if (count == 0 || (firstByte == 0x3C && !allowTextMarkup)) {
          await _safeDeleteFile(part);
          return false;
        }
        try {
          if (await out.exists()) await out.delete();
          await part.rename(out.path);
        } catch (_) {
          await _safeDeleteFile(part);
          return false;
        }
        receivedBytes += count;
        sessionNewBytes += count;
        return true;
      }

      var lastBump = DateTime.fromMillisecondsSinceEpoch(0);
      void bumpProgress() {
        final nowBump = DateTime.now();
        if (doneSegments < totalSegments &&
            nowBump.difference(lastBump).inMilliseconds < 400) {
          return;
        }
        lastBump = nowBump;
        item.progress = (doneSegments / totalSegments).clamp(0.0, 0.99);
        item.receivedBytes = receivedBytes;
        // Asal progress par auto-retry budget fresh (direct
        // download wala hi rule): aage badhta download Try
        // Again par nahi rukega.
        if (dlSessionMadeProgress(sessionNewBytes) &&
            item.autoRetryCount != 0) {
          item.autoRetryCount = 0;
        }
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
        if (!ok) {
          // D6: audio header missing = silent file. Fail, retry.
          await fail(
              'Is source ki audio nahi mili, dusra ${preferHindi ? 'Hindi' : 'English'} source try ho raha hai.');
          return;
        }
        localAudioMapName = 'init-audio.mp4';
        doneSegments++;
      }

      item.status = DownloadStatus.downloading;
      item.totalBytes = 0;
      item.speed = 'Downloading HLS segments...';
      _notify();

      // Segments download 12-at-a-time: one-by-one over a slow CDN took
      // far too long for a full episode (1702 segments). Order on disk
      // is by index, so parallelism does not affect playback.
      var lastHlsWifiCheck = DateTime.fromMillisecondsSinceEpoch(0);
      Future<bool> downloadSegments(
        List<String> uris,
        String prefix, {
        String Function(int i)? nameFor,
        bool allowTextMarkup = false,
      }) async {
        var next = 0;
        var failed = false;
        Future<void> worker() async {
          while (!failed &&
              !task.cancelRequested &&
              !task.pauseRequested) {
            if (SettingsService().wifiOnlyDownload &&
                DateTime.now().difference(lastHlsWifiCheck) >
                    const Duration(seconds: 5)) {
              lastHlsWifiCheck = DateTime.now();
              if (!await SettingsService().isWifiConnected()) {
                task.pauseRequested = true;
                break;
              }
            }
            final i = next++;
            if (i >= uris.length) return;
            final name = nameFor?.call(i) ??
                '${prefix}_${i.toString().padLeft(3, '0')}.ts';
            var ok = false;
            // Finding 212: reuse already-downloaded segment.
            final existingFile = File('${hlsDir.path}/$name');
            if (existingFile.existsSync() &&
                existingFile.lengthSync() > 0) {
              receivedBytes += existingFile.lengthSync();
              ok = true;
            }
            for (var attempt = 0; attempt < 3 && !ok; attempt++) {
              try {
                ok = await fetchSegment(
                    uris[i], File('${hlsDir.path}/$name'),
                    allowTextMarkup: allowTextMarkup);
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

        await Future.wait(List.generate(12, (_) => worker()));
        return !failed;
      }

      // Finding 212: playlist identity guard for reused segments.
      final identityFile = File('${hlsDir.path}/identity.txt');
      // D1: stable FNV-1a hash. Object.hashAll is not stable
      // across runs, so reused segments were wiped (or worse,
      // a collision kept another playlist's segments).
      final identity = () {
        var h = 0x811c9dc5;
        void mix(String s) {
          for (final c in s.codeUnits) {
            h = ((h ^ c) * 0x01000193) & 0xffffffff;
          }
          h = ((h ^ 0x1f) * 0x01000193) & 0xffffffff;
        }

        mix(preferHindi ? 'hi' : 'en');
        mix(preferredQuality ?? '');
        for (final u in video.segmentUris) {
          mix(u);
        }
        for (final u in audio?.segmentUris ?? const <String>[]) {
          mix(u);
        }
        return 'fnv1a:${h.toRadixString(16)}';
      }();
      if (identityFile.existsSync() &&
          identityFile.readAsStringSync() != identity) {
        for (final entity in hlsDir.listSync()) {
          if (entity is File &&
              !entity.path.endsWith('identity.txt')) {
            try {
              entity.deleteSync();
            } catch (_) {}
          }
        }
        doneSegments = 0;
        receivedBytes = 0;
      }
      await identityFile.writeAsString(identity);
      final videoOk = await downloadSegments(video.segmentUris, 'seg');
      if (task.cancelRequested) {
        if (identical(_activeTasks[itemKey], task)) await _safeDeleteDir(hlsDir);
        return;
      }
      if (task.pauseRequested &&
          identical(_activeTasks[itemKey], task)) {
        item.status = DownloadStatus.paused;
        item.isCompleted = false;
        item.speed = 'Paused';
        _notify();
        await _saveToStorage();
        return;
      }
      if (!videoOk) {
        await fail(
            'A video segment failed to download for "${item.displayTitle}". Retry karo, wahi se aage badhega.',
            sameSourceResume: true);
        return;
      }

      final audioPl = audio;
      if (audioPl != null) {
        final audioOk = await downloadSegments(audioPl.segmentUris, 'aud');
        if (task.cancelRequested) {
          if (identical(_activeTasks[itemKey], task)) await _safeDeleteDir(hlsDir);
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
          // D6: never complete without the chosen audio track.
          debugPrint('[DownloadService] HLS audio segment failed.');
          await fail(
              'Audio segment ruk gaya. Retry karo, wahi se aage badhega.',
              sameSourceResume: true);
          return;
        }
      }

      // Finding 76: subtitle segments download with the same
      // 8-worker concurrency and pause/cancel/wifi checks as
      // video/audio (downloadSegments). A failed subtitle track
      // is dropped with a note — it never fails the download.
      String subtitleExt(String url) {
        final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
        if (path.endsWith('.srt')) return 'srt';
        if (path.endsWith('.ttml') ||
            path.endsWith('.dfxp') ||
            path.endsWith('.xml')) {
          return 'ttml';
        }
        return 'vtt';
      }

      final savedSubtitles = <({
        _HlsSubtitleRendition rendition,
        _HlsMediaPlaylist playlist,
        int index,
      })>[];
      for (var t = 0; t < subtitleTracks.length; t++) {
        final track = subtitleTracks[t];
        final subOk = await downloadSegments(
          track.playlist.segmentUris,
          'sub_$t',
          nameFor: (i) =>
              'sub_${t}_${i.toString().padLeft(3, '0')}.'
              '${subtitleExt(track.playlist.segmentUris[i])}',
          allowTextMarkup: true,
        );
        if (task.cancelRequested) {
          if (identical(_activeTasks[itemKey], task)) await _safeDeleteDir(hlsDir);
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
        if (!subOk) {
          subtitlesFailed = true;
          debugPrint(
              '[DownloadService] HLS subtitle segment failed, '
              'dropping that subtitle track.');
          continue;
        }
        savedSubtitles.add((
          rendition: track.rendition,
          playlist: track.playlist,
          index: t,
        ));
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

      // Finding 76: one local playlist per saved subtitle track.
      for (final saved in savedSubtitles) {
        final subLines = <String>[
          '#EXTM3U',
          '#EXT-X-VERSION:3',
          '#EXT-X-TARGETDURATION:${saved.playlist.targetDuration}',
          '#EXT-X-MEDIA-SEQUENCE:0',
        ];
        for (var i = 0; i < saved.playlist.segmentUris.length; i++) {
          subLines.add(
              '#EXTINF:${saved.playlist.segmentDurations[i].toStringAsFixed(3)},');
          subLines.add(
              'sub_${saved.index}_${i.toString().padLeft(3, '0')}.'
              '${subtitleExt(saved.playlist.segmentUris[i])}');
        }
        if (saved.playlist.endList) subLines.add('#EXT-X-ENDLIST');
        await File('${hlsDir.path}/subs_${saved.index}.m3u8')
            .writeAsString(subLines.join('\n'));
      }

      final masterLines = <String>[
        '#EXTM3U',
        '#EXT-X-VERSION:${savedSubtitles.isNotEmpty ? 6 : 3}',
      ];
      if (audio != null) {
        masterLines.add(
            '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="${_escapeHlsAttr(audioName ?? 'Audio')}",DEFAULT=YES,AUTOSELECT=YES,URI="audio.m3u8"');
      }
      for (final saved in savedSubtitles) {
        final r = saved.rendition;
        final subName = _escapeHlsAttr(
            r.name ?? r.language ?? 'Subtitles ${saved.index + 1}');
        final langAttr = (r.language != null && r.language!.isNotEmpty)
            ? ',LANGUAGE="${_escapeHlsAttr(r.language!)}"'
            : '';
        masterLines.add(
            '#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="$subName"'
            '$langAttr,DEFAULT=${r.isDefault ? 'YES' : 'NO'}'
            ',AUTOSELECT=YES,FORCED=${r.isForced ? 'YES' : 'NO'}'
            ',URI="subs_${saved.index}.m3u8"');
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
      if (savedSubtitles.isNotEmpty) {
        streamInf.write(',SUBTITLES="subs"');
      }
      masterLines.add(streamInf.toString());
      masterLines.add('video.m3u8');
      await File('${hlsDir.path}/playlist.m3u8')
          .writeAsString(masterLines.join('\n'));

      item.progress = 1.0;
      item.isCompleted = true;
      item.status = DownloadStatus.completed;
      // Finding 76: say plainly when subtitles did not come
      // offline; the download itself still completed.
      // D6: audio failure fails above; a completed item always
      // carries its chosen audio track.
      item.note = subtitlesFailed
          ? 'Subtitles offline save nahi hue'
          : (savedSubtitles.isNotEmpty ? 'Subtitles ke sath' : null);
      item.speed =
          subtitlesFailed ? 'Completed (subtitles nahi aaye)' : 'Completed';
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
      if (task.pauseRequested &&
          identical(_activeTasks[itemKey], task)) {
        item.status = DownloadStatus.paused;
        item.isCompleted = false;
        item.speed = 'Paused';
        _notify();
        await _saveToStorage();
        return;
      }
      if (task.cancelRequested) {
        if (identical(_activeTasks[itemKey], task)) await _safeDeleteDir(hlsDir);
        return;
      }
      debugPrint('[DownloadService] HLS download error: $e');
      await fail('Download nahi ho saka. Internet check kar ke Retry karo.');
    } finally {
      if (identical(_activeTasks[itemKey], task)) _activeTasks.remove(itemKey); // Finding 145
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
  /// 3. the server is an embed page (VidLink / VidFast...) ->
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
    String? preferredQuality,
  }) async {
    if (server == null) {
      return startDownload(
        movie,
        season: season,
        episode: episode,
        episodeTitle: episodeTitle,
        ignoreWifiCheck: ignoreWifiCheck,
        isHindiAudio: isHindiAudio,
        preferredQuality: preferredQuality,
      );
    }

    final prepared = await _prepareDownload(
      movie,
      downloadUrl: server.url,
      season: season,
      episode: episode,
      episodeTitle: episodeTitle,
      ignoreWifiCheck: ignoreWifiCheck,
      isHindiAudio: isHindiAudio,
      preferredQuality: preferredQuality,
    );
    if (prepared.blocked != null) return prepared.blocked!;
    final item = prepared.item!;
    final task = _activeTasks[item.key] ?? _ActiveDownloadTask();
    _activeTasks[item.key] = task;
    final serverName = server.name;

    try {
      final saveDir = await _getSaveDirectory();
      final abortedAfterDir = await _abortIfRequested(item, task);
      if (abortedAfterDir != null) return abortedAfterDir;
      final hashSplit = server.url.split('#referer=');
      final cleanServerUrl = hashSplit.first.trim();
      final refererHeader =
          hashSplit.length > 1 && hashSplit[1].trim().isNotEmpty
              ? hashSplit[1].trim()
              : null;

      if (!isValidHttpUrl(cleanServerUrl)) {
        // Chosen server bekaar hai to seedha fail nahi: baqi sab
        // routes auto try karo, same language + quality.
        if (identical(_activeTasks[item.key], task)) {
          _activeTasks.remove(item.key);
        }
        item.status = DownloadStatus.paused;
        item.sourceUrl = null;
        item.speed = 'Dusre servers try kar raha hai...';
        _notify();
        await _saveToStorage();
        return startDownload(
          movie,
          season: season,
          episode: episode,
          episodeTitle: episodeTitle,
          isHindiAudio: item.isHindiAudio,
          preferredQuality: preferredQuality ?? item.preferredQuality,
          excludedSourceUrl: cleanServerUrl,
        );
      }

      // 1. Direct file on the server itself (e.g. MovieBox direct MP4).
      if (_looksLikeDirectMediaUrl(cleanServerUrl) &&
          !isIframeEmbedUrl(cleanServerUrl) &&
          await _probeDirectMedia(server.url)) {
        item.sourceUrl = server.url;
        return await _downloadDirectFile(
            item, task, saveDir, cleanServerUrl, refererHeader,
            isHindiAudio: item.isHindiAudio,
            preferredQuality: preferredQuality ?? item.preferredQuality);
      }

      // 2. The server IS an HLS playlist (e.g. NetMirror / VidLink HLS).
      if (isHlsPlaylistUrl(cleanServerUrl) &&
          await _probeDirectMedia(server.url)) {
        item.sourceUrl = server.url;
        item.speed = 'Downloading from $serverName...';
        _notify();
        unawaited(_downloadHls(
          item,
          task,
          saveDir,
          cleanServerUrl,
          refererHeader,
          preferHindi: item.isHindiAudio,
          preferredQuality: preferredQuality ?? item.preferredQuality,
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
      final abortedAfterExtract = await _abortIfRequested(item, task);
      if (abortedAfterExtract != null) return abortedAfterExtract;

      final extractedParts = extracted?.split('#referer=') ?? const <String>[];
      final cleanExtracted =
          extractedParts.isNotEmpty ? extractedParts.first.trim() : null;
      final extractedReferer = extractedParts.length > 1 &&
              extractedParts[1].trim().isNotEmpty
          ? extractedParts[1].trim()
          : refererHeader;

      if (cleanExtracted != null &&
          isValidHttpUrl(cleanExtracted) &&
          await _probeDirectMedia(extracted!)) {
        if (isHlsPlaylistUrl(cleanExtracted)) {
          item.sourceUrl = extracted;
          unawaited(_downloadHls(
            item,
            task,
            saveDir,
            cleanExtracted,
            extractedReferer,
            preferHindi: item.isHindiAudio,
          preferredQuality: preferredQuality ?? item.preferredQuality,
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
              item, task, saveDir, cleanExtracted, extractedReferer,
              isHindiAudio: item.isHindiAudio,
              preferredQuality: preferredQuality ?? item.preferredQuality);
        }
      }

      // Chosen server sirf player mein chalta hai, download file
      // nahi deta: fail karne ke bajaye baqi sab routes auto try
      // karo, same language + quality, ye server exclude kar ke.
      if (identical(_activeTasks[item.key], task)) {
        _activeTasks.remove(item.key);
      }
      item.status = DownloadStatus.paused;
      item.sourceUrl = null;
      item.speed = 'Dusre servers try kar raha hai...';
      _notify();
      await _saveToStorage();
      return startDownload(
        movie,
        season: season,
        episode: episode,
        episodeTitle: episodeTitle,
        isHindiAudio: item.isHindiAudio,
        preferredQuality: preferredQuality ?? item.preferredQuality,
        excludedSourceUrl: cleanServerUrl,
      );
    } catch (e) {
      final aborted = await _abortIfRequested(item, task);
      if (aborted != null) return aborted;
      debugPrint('[DownloadService] Server download error: $e');
      _activeTasks.remove(item.key);
      item.status = DownloadStatus.failed;
      item.isCompleted = false;
      item.speed = 'Failed';
      item.errorMessage =
            'Download nahi ho saka. Internet check kar ke Retry karo.';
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
  /// URL embeds the episode, so the list is regenerated for every episode
  /// (see [ApiService.generateServers]) and the picked server is matched
  /// by its stable configId, never by list position — order and
  /// availability now come from servers.json and can shift indices
  /// between episodes (e.g. HD Hindi first in Hindi mode only when
  /// Play4u carries that episode). [server] names the server in the
  /// summary; pass both together, or neither for Auto.
  Future<SeasonDownloadResult> startSeasonDownload(
    Movie movie, {
    required int seasonNumber,
    required List<Episode> episodes,
    StreamServer? server,
    int? serverIndex,
    bool isHindiAudio = false,
  }) async {
    // Finding 74: one season queue at a time. A second tap while a
    // queue is resolving episodes is blocked here (service guard)
    // and in the detail screen, instead of starting a second queue.
    if (_activeSeasonQueueId != null) {
      return SeasonDownloadResult(
        seasonNumber: seasonNumber,
        total: episodes.length,
        started: 0,
        already: 0,
        alreadyRunning: true,
        serverName: server?.name,
      );
    }
    final queueId = ++_seasonQueueSeq;
    _activeSeasonQueueId = queueId;
    _seasonQueueMovieId = movie.id;
    _seasonQueueSeason = seasonNumber;
    _seasonQueueMediaType = movie.mediaType;
    _seasonQueueHindi = isHindiAudio;
    _seasonQueueCancelRequested = false;
    var started = 0;
    var already = 0;
    var cancelled = 0;
    final unavailable = <String>[];
    final failed = <String>[];
    var blocked = false;
    var stopQueue = false;

    try {
    for (var epIndex = 0; epIndex < episodes.length; epIndex++) {
      final ep = episodes[epIndex];
      if (_seasonQueueCancelRequested) {
        cancelled = episodes.length - epIndex;
        break;
      }
      final label = 'S$seasonNumber E${ep.episodeNumber}';
      final DownloadResult result;
      if (serverIndex != null) {
        await ServerConfigService.ensureLoaded()
            .timeout(const Duration(seconds: 2), onTimeout: () {})
            .catchError((_) {});
        // Checking per episode keeps a picked HD Hindi server honest
        // (an episode Play4u does not carry falls back to Auto below).
        final hdHindiAvailable = await ApiService.checkHdHindiAvailable(
          imdbId: movie.imdbId,
          tmdbId: movie.id,
          isTv: movie.mediaType == 'tv',
          season: seasonNumber,
          episode: ep.episodeNumber,
        );
        final epServers = ApiService.generateServers(
          movie.id,
          isTv: movie.mediaType == 'tv',
          season: seasonNumber,
          episode: ep.episodeNumber,
          isHindiAudio: isHindiAudio,
          originalLanguage: movie.originalLanguage,
          imdbId: movie.imdbId,
          hdHindiAvailable: hdHindiAvailable,
        );
        // Match the picked server by stable configId first (order can
        // shift between episodes), then by label, and only then by
        // the original index for ad-hoc servers without a configId.
        StreamServer? epServer;
        final pickedConfigId = server?.configId;
        if (pickedConfigId != null) {
          for (final candidate in epServers) {
            if (candidate.configId == pickedConfigId) {
              epServer = candidate;
              break;
            }
          }
        }
        if (epServer == null && server != null) {
          final pickedLabel = server.name.replaceFirst(
            RegExp(r'^Server \d+ \('),
            '',
          );
          for (final candidate in epServers) {
            if (candidate.name.endsWith(pickedLabel)) {
              epServer = candidate;
              break;
            }
          }
        }
        if (epServer == null &&
            pickedConfigId == null &&
            serverIndex >= 0 &&
            serverIndex < epServers.length) {
          epServer = epServers[serverIndex];
        }
        if (_seasonQueueCancelRequested) {
          cancelled = episodes.length - epIndex;
          break;
        }
        result = epServer == null
            ? await startDownload(
                movie,
                season: seasonNumber,
                episode: ep.episodeNumber,
                episodeTitle: '$label: ${ep.name}',
                isHindiAudio: isHindiAudio,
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
        if (_seasonQueueCancelRequested) {
          cancelled = episodes.length - epIndex;
          break;
        }
        result = await startDownload(
          movie,
          season: seasonNumber,
          episode: ep.episodeNumber,
          episodeTitle: '$label: ${ep.name}',
          isHindiAudio: isHindiAudio,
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
      if (_seasonQueueCancelRequested) {
        cancelled = episodes.length - epIndex - 1;
        break;
      }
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
      cancelled: cancelled,
    );
    } finally {
      if (_activeSeasonQueueId == queueId) {
        _activeSeasonQueueId = null;
      }
    }
  }

  /// Returns the flush/close error, if any (Finding 39: storage-full
  /// write failures must not be swallowed). Callers that do not care
  /// may ignore the result.
  Future<Object?> _closeTaskHandles(
      String itemKey, _ActiveDownloadTask task) async {
    Object? error;
    try {
      await task.sink?.flush();
      await task.sink?.close();
    } catch (e) {
      error = e;
    }
    task.client?.close();
    if (identical(_activeTasks[itemKey], task)) {
      _activeTasks.remove(itemKey);
    }
    // Finding 73: stream done/error and pause/cancel/remove all
    // pass through here; release the byte slot exactly once.
    _releaseByteSlot(task);
    return error;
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

  // Finding 185: id-only lookups resolve mediaType from the
  // stored item so TV keys match; unknown ids keep legacy key.
  // D5: mediaType is part of the lookup API. Movie and TV share
  // numeric TMDB ids, so an id-only lookup could pause/remove the
  // wrong title when both exist. Null keeps legacy resolution.
  String _lookupKey(int movieId,
      {int? season, int? episode, bool? isHindiAudio, String? mediaType}) {
    for (final item in items) {
      if (item.movie.id == movieId &&
          item.seasonNumber == season &&
          item.episodeNumber == episode &&
          (mediaType == null || item.movie.mediaType == mediaType) &&
          (isHindiAudio == null || item.isHindiAudio == isHindiAudio)) {
        return item.key;
      }
    }
    return DownloadItem.keyFor(movieId,
        season: season,
        episode: episode,
        mediaType: mediaType ?? 'movie',
        isHindiAudio: isHindiAudio);
  }

  Future<void> pauseDownload(int movieId,
      {int? season, int? episode, bool? isHindiAudio, String? mediaType}) async {
    await init(); // A1: never act on a not-yet-restored list
    final key = _lookupKey(movieId,
        season: season,
        episode: episode,
        isHindiAudio: isHindiAudio,
        mediaType: mediaType);
    final task = _activeTasks[key];
    final item = items.where((i) => i.key == key).firstOrNull;
    if (task == null && _preparingKeys.contains(key)) {
      _pauseDuringPrepare.add(key);
    }
    if (task != null) {
      task.pauseRequested = true;
      _cancelByteWaiter(key);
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

  /// Finding 88: records saved before imdbId was persisted load
  /// without it, so IMDb-based servers vanish on resume/retry.
  /// Backfill from the details fetch (bounded, best-effort: any
  /// failure keeps the stored movie exactly as it was).
  Future<Movie> _withImdbBackfill(Movie movie) async {
    if ((movie.imdbId != null && movie.imdbId!.isNotEmpty) ||
        movie.id <= 0) {
      return movie;
    }
    try {
      Movie? fetched;
      if (movie.mediaType == 'tv') {
        final details = await ApiService.getTVDetails(movie.id).timeout(
          const Duration(seconds: 4),
          onTimeout: () => <String, dynamic>{},
        );
        final detailsMovie = details['movie'];
        if (detailsMovie is Movie) fetched = detailsMovie;
      } else {
        fetched = await ApiService.getMovieDetails(movie.id).timeout(
          const Duration(seconds: 4),
          onTimeout: () => null,
        );
      }
      final imdb = fetched?.imdbId;
      if (imdb != null && imdb.isNotEmpty) {
        return movie.copyWith(imdbId: imdb);
      }
    } catch (_) {}
    return movie;
  }

  /// Abdul 2026-12-31: near-complete download tootne par purana
  /// source exclude karne se .part meta mismatch par delete ho
  /// jata tha aur download zero se shuru hota tha. Jab .part
  /// asal bytes ke sath maujood ho aur meta usi source ka ho,
  /// retry/resume PEHLE wahi source resume karega (language +
  /// quality item par locked hain). Source waqai band ho to
  /// direct-download ka dead-status path khud fresh same-
  /// language/quality source try kar leta hai.
  Future<bool> _hasResumablePart(DownloadItem item, String? sourceUrl) async {
    if (sourceUrl == null || sourceUrl.isEmpty) return false;
    try {
      final saveDir = await _getSaveDirectory();
      final clean = sourceUrl.split('#referer=').first;
      for (final ext in const ['mp4', 'mkv']) {
        final part = File('${saveDir.path}/${item.fileBase}.$ext.part');
        if (!part.existsSync() || part.lengthSync() <= 0) continue;
        final metaFile = File('${part.path}.meta');
        if (!metaFile.existsSync()) continue;
        final meta = json.decode(await metaFile.readAsString());
        if (meta is Map && meta['url'] == clean) return true;
      }
      // HLS: downloaded segments on disk are the partial; the
      // same playlist reuses them (finding 212 identity guard).
      final hlsDir = Directory('${saveDir.path}/${item.fileBase}_hls');
      if (isHlsPlaylistUrl(clean) && hlsDir.existsSync()) {
        return hlsDir
            .listSync()
            .whereType<File>()
            .any((f) => f.lengthSync() > 0);
      }
    } catch (_) {}
    return false;
  }

  Future<DownloadResult> resumeDownload(int movieId,
      {int? season, int? episode, bool? isHindiAudio, String? mediaType}) async {
    await init(); // A1: never act on a not-yet-restored list
    final key = _lookupKey(movieId,
        season: season,
        episode: episode,
        isHindiAudio: isHindiAudio,
        mediaType: mediaType);
    final item = items.where((i) => i.key == key).firstOrNull;
    if (item == null) {
      return const DownloadResult(
        outcome: DownloadOutcome.failed,
        message: 'Download item not found.',
      );
    }
    final movie = await _withImdbBackfill(item.movie);
    // Part maujood hai to wahi source resume hoga, failed
    // status par bhi — exclude sirf tab jab resume karne ko
    // kuch bacha hi na ho.
    final resumable = await _hasResumablePart(item, item.sourceUrl);
    final failedSource = (!resumable &&
            item.status == DownloadStatus.failed)
        ? item.sourceUrl?.split('#referer=').first
        : null;
    return startDownload(
      movie,
      downloadUrl: failedSource == null ? item.sourceUrl : null,
      excludedSourceUrl: failedSource,
      season: item.seasonNumber,
      episode: item.episodeNumber,
      episodeTitle: item.episodeTitle,
      isHindiAudio: item.isHindiAudio,
      preferredQuality: item.preferredQuality,
    );
  }

  Future<DownloadResult> retryDownload(int movieId,
      {int? season, int? episode, bool? isHindiAudio, String? mediaType}) async {
    await init(); // A1: never act on a not-yet-restored list
    final key = _lookupKey(movieId,
        season: season,
        episode: episode,
        isHindiAudio: isHindiAudio,
        mediaType: mediaType);
    final item = items.where((i) => i.key == key).firstOrNull;
    if (item == null) {
      return const DownloadResult(
        outcome: DownloadOutcome.failed,
        message: 'Download item not found.',
      );
    }
    // Finding 103: Wi-Fi-only gate BEFORE touching the failed
    // record. Retry used to reset it to paused (error cleared)
    // and only then hit the Wi-Fi block inside startDownload, so
    // the failure silently vanished with no message.
    if (SettingsService().wifiOnlyDownload &&
        !await SettingsService().isWifiConnected()) {
      return const DownloadResult(
        outcome: DownloadOutcome.blockedWifiOnly,
        message:
            'Wi-Fi Only download is enabled. Connect to Wi-Fi or turn it off in Profile Settings.',
      );
    }
    final movie = await _withImdbBackfill(item.movie);
    final src = item.sourceUrl;
    final epSeason = item.seasonNumber;
    final epNumber = item.episodeNumber;
    final epTitle = item.episodeTitle;
    // Abdul 2026-12-30: purani failed entry retry par wahi
    // 403 wala source dobara na uthaye; hamesha fresh source
    // resolve karo aur purana source exclude karo. Ye har
    // movie/episode/language par generic hai, Endgame-specific nahi.
    item.autoRetryCount = 0; // Manual retry: auto-try budget fresh.
    // Abdul 2026-12-31: .part ke bytes maujood hon to Retry
    // wahi source wahi se resume karega, zero se nahi. Fresh
    // source sirf tab jab part na ho; band source par direct
    // path khud fresh same-language/quality try kar lega.
    final resumable = await _hasResumablePart(item, src);
    final excluded = resumable ? null : src?.split('#referer=').first;
    final String? freshUrl = resumable ? src : null;
    if (!resumable) item.sourceUrl = null;
    // Finding 40: retry must NOT delete the .part — reset the record
    // to paused and resume from the downloaded bytes. Deletion is
    // only for Cancel/Remove.
    if (!item.isActive) {
      item.status = DownloadStatus.paused;
      item.errorMessage = null;
      item.speed = 'Paused';
      _notify();
      await _saveToStorage();
    }
    return startDownload(
      movie,
      downloadUrl: freshUrl,
      season: epSeason,
      episode: epNumber,
      episodeTitle: epTitle,
      isHindiAudio: item.isHindiAudio,
      preferredQuality: item.preferredQuality,
      excludedSourceUrl: excluded,
    );
  }

  Future<void> cancelDownload(int movieId,
      {int? season, int? episode, bool? isHindiAudio, String? mediaType}) async {
    await init(); // A1: never act on a not-yet-restored list
    final key = _lookupKey(movieId,
        season: season,
        episode: episode,
        isHindiAudio: isHindiAudio,
        mediaType: mediaType);
    final task = _activeTasks[key];
    if (task != null) {
      task.cancelRequested = true;
      _cancelByteWaiter(key);
      await task.subscription?.cancel();
      await _closeTaskHandles(key, task);
    }
    await removeDownload(movieId,
        season: season,
        episode: episode,
        isHindiAudio: isHindiAudio,
        mediaType: mediaType);
  }

  /// Remove downloaded item and safely clean up final or `.part` files on storage.
  Future<void> removeDownload(int movieId,
      {int? season, int? episode, bool? isHindiAudio, String? mediaType}) async {
    await init(); // A1: never act on a not-yet-restored list
    final key = _lookupKey(movieId,
        season: season,
        episode: episode,
        isHindiAudio: isHindiAudio,
        mediaType: mediaType);
    final task = _activeTasks[key];
    if (task != null) {
      task.cancelRequested = true;
      _cancelByteWaiter(key);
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
      final base = itemToRemove?.fileBase ??
          DownloadItem.fileBaseFor(movieId,
              season: season,
              episode: episode,
              mediaType: mediaType ?? 'movie',
              isHindiAudio: isHindiAudio);
      await _safeDeleteFile(File('${saveDir.path}/$base.mp4.part'));
      await _safeDeleteFile(File('${saveDir.path}/$base.mkv.part'));
      // Finding 213: final files too, not only .part.
      await _safeDeleteFile(File('${saveDir.path}/$base.mp4'));
      await _safeDeleteFile(File('${saveDir.path}/$base.mkv'));
      await _safeDeleteFile(File('${saveDir.path}/$base.mp4.part.meta'));
      await _safeDeleteFile(File('${saveDir.path}/$base.mkv.part.meta'));
      // Failed HLS items have no localPath, but their segments folder
      // still exists: always remove it or storage leaks invisibly.
      await _safeDeleteDir(Directory('${saveDir.path}/${base}_hls'));
      // Pre-dual-language English files (unsuffixed name) belong
      // to this same English identity: clean them too or they
      // leak invisibly after the row is gone.
      if (itemToRemove != null && !itemToRemove.isHindiAudio) {
        final legacyBase = DownloadItem.fileBaseFor(movieId,
            season: season,
            episode: episode,
            mediaType: itemToRemove.movie.mediaType);
        if (legacyBase != base) {
          await _safeDeleteFile(File('${saveDir.path}/$legacyBase.mp4.part'));
          await _safeDeleteFile(File('${saveDir.path}/$legacyBase.mkv.part'));
          await _safeDeleteFile(
              File('${saveDir.path}/$legacyBase.mp4.part.meta'));
          await _safeDeleteFile(
              File('${saveDir.path}/$legacyBase.mkv.part.meta'));
          await _safeDeleteDir(
              Directory('${saveDir.path}/${legacyBase}_hls'));
        }
      }
    } catch (_) {}

    downloadsNotifier.value =
        items.where((item) => item.key != key).toList();
    // _notify syncs the foreground service: removing the last active
    // download must stop its ongoing notification.
    _notify();
    await _saveToStorage();
  }
}
