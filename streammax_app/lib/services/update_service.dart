

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'update_integrity_logic.dart';

class AppUpdateInfo {
  final int versionCode;
  final String versionName;
  final String apkUrl;
  final String title;
  final List<String> changelog;
  final bool forceUpdate;
  final double? fileSizeMb;

  /// Exact APK size in bytes (version.json `file_size_bytes`) when
  /// published; verified exactly after download. Optional so older
  /// version.json files without it keep working.
  final int? fileSizeBytes;

  AppUpdateInfo({
    required this.versionCode,
    required this.versionName,
    required this.apkUrl,
    required this.title,
    required this.changelog,
    this.forceUpdate = false,
    this.fileSizeMb,
    this.fileSizeBytes,
  });

  factory AppUpdateInfo.fromJson(Map<String, dynamic> json) {
    // Soft parses throughout (finding 52): one mistyped value in
    // the hand-edited version.json (version_code as "9" or 9.0,
    // force_update as a string, ...) must not throw and silently
    // kill the whole update check.
    return AppUpdateInfo(
      versionCode: parseUpdateInt(json['version_code']) ?? 1,
      versionName: json['version_name']?.toString() ?? '1.0.0',
      apkUrl: json['apk_url']?.toString().trim() ?? '',
      title: json['title']?.toString() ?? 'New Update Available',
      // Finding 242: changelog as a plain string (hand-edited
      // version.json) must not throw and kill the update check.
      changelog: parseUpdateChangelog(json['changelog']),
      forceUpdate: parseUpdateBool(json['force_update']),
      fileSizeMb: parseUpdateDouble(json['file_size_mb']),
      fileSizeBytes: parseUpdateInt(json['file_size_bytes']),
    );
  }

  /// Download URL is usable: non-empty https on a trusted host.
  bool get hasValidApkUrl => isValidUpdateApkUrl(apkUrl);

  /// Force only ever applies with a working download URL. With a
  /// missing/wrong apk_url the dialog stays dismissible, so a bad
  /// version.json edit can never lock users inside the app
  /// (finding 52).
  bool get effectiveForceUpdate => forceUpdate && hasValidApkUrl;
}

class UpdateService {
  static final UpdateService _instance = UpdateService._internal();
  factory UpdateService() => _instance;
  UpdateService._internal();

  static const String currentVersion = '1.0.8';
  static const int currentVersionCode = 9;

  static const MethodChannel _channel = MethodChannel('com.waiz.streammax/updater');

  // Primary update URL hosted on GitHub raw repository
  static const String updateConfigUrl =
      'https://raw.githubusercontent.com/waizhussain9955/movie-app/main/version.json';

  Future<AppUpdateInfo?> fetchLatestVersion() async {
    try {
      final cacheBusterUrl = '$updateConfigUrl?t=${DateTime.now().millisecondsSinceEpoch}';
      final response = await http
          .get(Uri.parse(cacheBusterUrl))
          .timeout(const Duration(seconds: 8));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        return AppUpdateInfo.fromJson(data);
      }
    } catch (e) {
      debugPrint('[UpdateService] Failed to check for update: $e');
    }
    return null;
  }

  /// Deletes downloaded update APKs from the cache updates folder
  /// (finding 84): the fixed-name file and any old
  /// `StreamMax_v<version>.apk` left by earlier updates. Best
  /// effort only — a file that cannot be deleted (e.g. the
  /// installer still holds it) is skipped, never an error.
  /// [keepPath] spares one file (the APK about to be installed).
  Future<void> cleanupOldUpdateApks({String? keepPath}) async {
    try {
      final tempDir = await getTemporaryDirectory();
      final updatesDir = Directory('${tempDir.path}/updates');
      if (!updatesDir.existsSync()) return;
      for (final entity in updatesDir.listSync()) {
        if (entity is! File) continue;
        if (keepPath != null && entity.path == keepPath) continue;
        final name = entity.path.split('/').last;
        if (!isStaleUpdateApkName(name)) continue;
        try {
          entity.deleteSync();
        } catch (_) {}
      }
    } catch (_) {}
  }

  bool _checkInFlight = false;
  bool _inFlightSilent = false;
  bool _dialogShowing = false;
  // Finding 246: a manual check that arrives while the silent
  // launch check is still running must not vanish silently.
  bool _manualCheckPending = false;

  void _manualCheckSnack(BuildContext context, String text) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: const Color(0xFF1B2230),
        behavior: SnackBarBehavior.floating,
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  Future<void> checkUpdate(BuildContext context, {bool silent = false}) async {
    // Finding 191: one check / one dialog at a time.
    if (_dialogShowing) {
      // Finding 246: a manual tap always gets an answer.
      if (!silent) {
        _manualCheckSnack(context, 'Update dialog pehle se khula hai.');
      }
      return;
    }
    if (_checkInFlight) {
      if (!silent) {
        // Queue it only behind a silent check: when that check
        // finishes, a manual check runs and reports its result
        // out loud, instead of the tap being swallowed
        // (finding 246). Behind a manual check the running
        // check already reports, so just say it is running.
        if (_inFlightSilent) _manualCheckPending = true;
        _manualCheckSnack(context, 'Checking for updates...');
      }
      return;
    }
    _checkInFlight = true;
    _inFlightSilent = silent;
    try {
      await _checkUpdateInner(context, silent: silent);
    } catch (e) {
      // Finding 246: no failure path may end in silence for a
      // manual check.
      debugPrint('[UpdateService] Update check error: $e');
      if (!silent) {
        _manualCheckSnack(context,
            'Update check failed. Internet check karke dobara try karein.');
      }
    } finally {
      _checkInFlight = false;
    }
    if (_manualCheckPending) {
      _manualCheckPending = false;
      // The silent check may already have opened the dialog;
      // only re-check when it did not, and the screen is alive.
      if (!_dialogShowing && context.mounted) {
        await checkUpdate(context, silent: false);
      }
    }
  }

  Future<void> _checkUpdateInner(BuildContext context,
      {bool silent = false}) async {
    // Finding 84: a previous update's APK (possibly the one that
    // installed this very build) must not sit in cache forever.
    // Cleaning here — the next launch's check — is safe: the
    // installer has long finished with the file by then, unlike
    // deleting right after launching it.
    await cleanupOldUpdateApks();
    final info = await fetchLatestVersion();

    if (!context.mounted) return;

    if (info != null &&
        info.versionCode > currentVersionCode &&
        !info.hasValidApkUrl) {
      // Newer version published but its download link is missing
      // or wrong: never show the (possibly forced) dialog, the
      // user would be trapped with an Update button that can only
      // fail (finding 52).
      debugPrint(
          '[UpdateService] Ignoring update v${info.versionName}: invalid apk_url');
      if (!silent) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
                'Update available hai lekin download link ghalat hai. Baad mein dobara try karein.'),
            backgroundColor: Color(0xFF1B2230),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } else if (info != null && info.versionCode > currentVersionCode) {
      _showUpdateDialog(context, info);
    } else if (info == null && !silent) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Row(
            children: [
              Icon(Icons.wifi_off_rounded, color: Colors.amber, size: 20),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Update check failed. Internet check karke dobara try karein.',
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          backgroundColor: const Color(0xFF1B2230),
          behavior: SnackBarBehavior.floating,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      );
    } else if (!silent) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const Icon(Icons.check_circle_rounded, color: Color(0xFF34C759), size: 20),
              const SizedBox(width: 10),
              Text(
                'StreamMax is up to date (v$currentVersion)',
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          backgroundColor: const Color(0xFF1B2230),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      );
    }
  }

  Future<bool> installApk(String filePath) async {
    try {
      final result = await _channel.invokeMethod<bool>('installApk', {'filePath': filePath});
      return result ?? false;
    } on PlatformException catch (e) {
      debugPrint('[UpdateService] Install error: ${e.message}');
      return false;
    }
  }

  void _showUpdateDialog(BuildContext context, AppUpdateInfo info) {
    if (_dialogShowing) return;
    _dialogShowing = true;
    showDialog(
      context: context,
      barrierDismissible: !info.effectiveForceUpdate,
      builder: (ctx) => UpdateDialogWidget(info: info),
    ).whenComplete(() => _dialogShowing = false);
  }
}

class UpdateDialogWidget extends StatefulWidget {
  final AppUpdateInfo info;
  const UpdateDialogWidget({super.key, required this.info});

  @override
  State<UpdateDialogWidget> createState() => _UpdateDialogWidgetState();
}

class _UpdateDialogWidgetState extends State<UpdateDialogWidget> {
  bool _isDownloading = false;
  double _progress = 0.0;
  String _downloadSpeed = '';
  String _downloadStatus = '';
  String? _downloadedFilePath;
  StreamSubscription<List<int>>? _downloadSub;
  Completer<void>? _downloadDone;
  http.Client? _downloadClient;
  bool _cancelRequested = false;

  void _abortDownload() {
    _cancelRequested = true;
    _downloadSub?.cancel();
    _downloadClient?.close();
    final done = _downloadDone;
    if (done != null && !done.isCompleted) {
      done.completeError(StateError('cancelled'));
    }
  }

  @override
  void dispose() {
    _abortDownload();
    super.dispose();
  }

  Future<void> _startDownload() async {
    if (_isDownloading) return;
    if (_downloadedFilePath != null && File(_downloadedFilePath!).existsSync()) {
      // Already downloaded, install directly
      final ok =
          await UpdateService().installApk(_downloadedFilePath!);
      if (!ok && mounted) {
        setState(() => _downloadStatus =
            'Install start nahi hua. Dobara Update dabao ya app restart karo.');
      }
      return;
    }

    setState(() {
      _isDownloading = true;
      _cancelRequested = false;
      _downloadedFilePath = null;
      _progress = 0.0;
      _downloadSpeed = '';
      _downloadStatus = 'Downloading update...';
    });

    IOSink? sink;
    File? targetFile;
    var completed = false;
    try {
      final tempDir = await getTemporaryDirectory();
      if (_cancelRequested) throw StateError('cancelled');
      // Finding 67: update APKs live in their own cache subfolder —
      // the only path FileProvider (file_paths.xml) exposes.
      final updatesDir = Directory('${tempDir.path}/updates');
      await updatesDir.create(recursive: true);
      // Finding 84: fixed file name (remote version_name never
      // touches the path) and old versioned APKs removed first,
      // so updates never pile up ~56 MB at a time.
      final file = File('${updatesDir.path}/$kUpdateApkFileName');
      targetFile = file;
      // Finding 194: reuse a complete APK from an earlier
      // Later/restart instead of re-downloading ~56 MB.
      if (file.existsSync()) {
        final length = file.lengthSync();
        var reusable = updateSizeAcceptable(
          receivedBytes: length,
          totalBytes: 0,
          expectedBytes: widget.info.fileSizeBytes,
          fileSizeMb: widget.info.fileSizeMb,
        );
        if (reusable) {
          final raf = await file.open();
          try {
            final head = await raf.read(4);
            final tailLength = length < 65557 ? length : 65557;
            await raf.setPosition(length - tailLength);
            final tail = await raf.read(tailLength);
            reusable = hasApkZipStructure(
                headBytes: head, tailBytes: tail, fileLength: length);
          } finally {
            await raf.close();
          }
        }
        if (reusable) {
          completed = true;
          if (!mounted) return;
          // Finding 245: Cancel tapped while the cached file was
          // being verified must stop the installer from opening.
          // The file stays, so "Install Now" can still be used.
          if (_cancelRequested) {
            setState(() {
              _isDownloading = false;
              _progress = 1.0;
              _downloadedFilePath = file.path;
              _downloadStatus =
                  'Download complete — install cancelled. '
                  'Jab ready ho, Install Now dabao.';
            });
            return;
          }
          setState(() {
            _isDownloading = false;
            _progress = 1.0;
            _downloadedFilePath = file.path;
            _downloadStatus = 'Download Complete!';
          });
          final ok = await UpdateService().installApk(file.path);
          if (!ok && mounted) {
            setState(() => _downloadStatus =
                'Install start nahi hua. Dobara Update dabao.');
          }
          return;
        }
        file.deleteSync();
      }
      await UpdateService().cleanupOldUpdateApks();

      final client = http.Client();
      _downloadClient = client;
      final request = http.Request('GET', Uri.parse(widget.info.apkUrl));
      final response =
          await client.send(request).timeout(const Duration(seconds: 25));
      if (_cancelRequested) throw StateError('cancelled');

      // No Range header is sent, so 206 Partial Content would be a
      // truncated package, never a complete APK: reject it.
      if (!isAcceptableUpdateStatus(response.statusCode)) {
        throw Exception('Server error: ${response.statusCode}');
      }

      final totalBytes = response.contentLength ?? 0;
      var receivedBytes = 0;
      sink = file.openWrite();
      final activeSink = sink;

      var lastTime = DateTime.now();
      var bytesSinceLast = 0;

      final done = Completer<void>();
      _downloadDone = done;
      _downloadSub = response.stream
          .timeout(const Duration(seconds: 30), onTimeout: (eventSink) {
            eventSink.addError(
                TimeoutException('Update download timed out'));
            eventSink.close();
          })
          .listen((chunk) {
        activeSink.add(chunk);
        receivedBytes += chunk.length;
        bytesSinceLast += chunk.length;

        final now = DateTime.now();
        final diff = now.difference(lastTime).inMilliseconds;
        if (diff > 500 && mounted) {
          final speedMb = (bytesSinceLast / (diff / 1000)) / (1024 * 1024);
          setState(() {
            _progress = totalBytes > 0 ? (receivedBytes / totalBytes) : 0.0;
            _downloadSpeed = '${speedMb.toStringAsFixed(1)} MB/s';
            if (totalBytes > 0) {
              final recMb = (receivedBytes / (1024 * 1024)).toStringAsFixed(1);
              final totMb = (totalBytes / (1024 * 1024)).toStringAsFixed(1);
              _downloadStatus = '$recMb MB / $totMb MB';
            }
          });
          lastTime = now;
          bytesSinceLast = 0;
        }
          },
              onError: (Object e, StackTrace st) {
                if (!done.isCompleted) done.completeError(e, st);
              },
              onDone: () {
                if (!done.isCompleted) done.complete();
              },
              cancelOnError: true);
      await done.future;

      await sink.flush();
      await sink.close();
      sink = null;

      if (!updateSizeAcceptable(
        receivedBytes: receivedBytes,
        totalBytes: totalBytes,
        expectedBytes: widget.info.fileSizeBytes,
        fileSizeMb: widget.info.fileSizeMb,
      )) {
        throw Exception('Incomplete update package downloaded.');
      }
      // APK is a ZIP: a stream cut short (e.g. chunked reply with no
      // Content-Length) loses the end-of-central-directory record.
      // Verify head + tail before handing the file to the installer;
      // on mismatch the finally block deletes the partial file.
      final raf = await file.open();
      try {
        final length = await raf.length();
        final head = await raf.read(4);
        final tailLength = length < 65557 ? length : 65557;
        await raf.setPosition(length - tailLength);
        final tail = await raf.read(tailLength);
        if (!hasApkZipStructure(
            headBytes: head, tailBytes: tail, fileLength: length)) {
          throw Exception('Incomplete update package downloaded.');
        }
      } finally {
        await raf.close();
      }
      completed = true;

      if (!mounted) return;
      // Finding 245: Cancel can be tapped after the last byte
      // arrives but while the file is flushing/verifying (the
      // button is still showing then). _abortDownload cannot
      // un-complete the finished stream, so re-check here:
      // a cancelled install must never open the installer.
      // The verified file stays for a later "Install Now".
      if (_cancelRequested) {
        setState(() {
          _isDownloading = false;
          _progress = 1.0;
          _downloadedFilePath = file.path;
          _downloadStatus =
              'Download complete — install cancelled. '
              'Jab ready ho, Install Now dabao.';
        });
        return;
      }
      setState(() {
        _isDownloading = false;
        _progress = 1.0;
        _downloadedFilePath = file.path;
        _downloadStatus = 'Download Complete!';
      });

      // Launch native package installer
      final installOk = await UpdateService().installApk(file.path);
      if (!installOk && mounted) {
        setState(() => _downloadStatus =
            'Download ho gaya lekin install start nahi hua. Dobara Update dabao.');
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isDownloading = false;
          _downloadStatus = _cancelRequested
              ? 'Download cancelled.'
              : e is TimeoutException
                  ? 'Download timed out. Check your connection and try again.'
                  : 'Download failed. Please try again.';
        });
        if (!_cancelRequested) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Update download failed: $e'),
              backgroundColor: Colors.redAccent,
            ),
          );
        }
      }
    } finally {
      await _downloadSub?.cancel();
      _downloadSub = null;
      _downloadDone = null;
      try {
        await sink?.close();
      } catch (_) {}
      _downloadClient?.close();
      _downloadClient = null;
      if (!completed && targetFile != null && targetFile.existsSync()) {
        try {
          targetFile.deleteSync();
        } catch (_) {}
      }
      if (mounted) {
        setState(() {
          _isDownloading = false;
          if (!completed) {
            _progress = 0.0;
            _downloadSpeed = '';
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = widget.info;

    return PopScope(
      canPop: !info.effectiveForceUpdate && !_isDownloading,
      child: Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20),
        child: Container(
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            color: const Color(0xFF131720),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: const Color(0xFF262E3E), width: 1.5),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFFE50914).withValues(alpha: 0.15),
                blurRadius: 30,
                spreadRadius: 2,
              ),
            ],
          ),
          child: SingleChildScrollView(
            child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header with Icon & Version Badges
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [Color(0xFFE50914), Color(0xFFB81D24)],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(16),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFFE50914).withValues(alpha: 0.4),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: const Icon(Icons.rocket_launch_rounded, color: Colors.white, size: 28),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'New Update Available',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.grey[800],
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                'v${UpdateService.currentVersion}',
                                style: const TextStyle(color: Colors.grey, fontSize: 11),
                              ),
                            ),
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 6),
                              child: Icon(Icons.arrow_forward_rounded, color: Colors.grey, size: 12),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: const Color(0xFFE50914).withValues(alpha: 0.25),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: const Color(0xFFE50914), width: 0.8),
                              ),
                              child: Text(
                                'v${info.versionName}',
                                style: const TextStyle(
                                  color: Color(0xFFFF5B5B),
                                  fontWeight: FontWeight.bold,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 18),

              // Title
              if (info.title.isNotEmpty)
                Text(
                  info.title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),

              const SizedBox(height: 10),

              // Changelog Section
              if (info.changelog.isNotEmpty) ...[
                const Text(
                  "What's New:",
                  style: TextStyle(
                    color: Color(0xFF9EA3AE),
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  constraints: const BoxConstraints(maxHeight: 140),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0A0C10),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFF1E2430)),
                  ),
                  child: ListView.separated(
                    shrinkWrap: true,
                    physics: const BouncingScrollPhysics(),
                    itemCount: info.changelog.length,
                    separatorBuilder: (_, index) => const SizedBox(height: 6),
                    itemBuilder: (ctx, i) {
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Padding(
                            padding: EdgeInsets.only(top: 2),
                            child: Icon(Icons.check_circle_rounded,
                                color: Color(0xFF34C759), size: 14),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              info.changelog[i],
                              style: const TextStyle(
                                color: Color(0xFFD0D5DD),
                                fontSize: 13,
                                height: 1.3,
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ],

              const SizedBox(height: 18),

              // Progress Bar if downloading
              if (_isDownloading ||
                  _downloadedFilePath != null ||
                  _downloadStatus.isNotEmpty) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: LinearProgressIndicator(
                    value: (_isDownloading && _progress == 0) ? null : _progress,
                    minHeight: 8,
                    backgroundColor: const Color(0xFF1F2633),
                    valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFFE50914)),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      _downloadStatus,
                      style: const TextStyle(color: Color(0xFF9EA3AE), fontSize: 11),
                    ),
                    if (_downloadSpeed.isNotEmpty && _isDownloading)
                      Text(
                        _downloadSpeed,
                        style: const TextStyle(
                          color: Color(0xFF34C759),
                          fontWeight: FontWeight.bold,
                          fontSize: 11,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
              ],

              // Action Buttons
              Row(
                children: [
                  if (_isDownloading)
                    Expanded(
                      flex: 1,
                      child: TextButton(
                        onPressed: _cancelRequested
                            ? null
                            : () {
                                setState(
                                    () => _downloadStatus = 'Cancelling...');
                                _abortDownload();
                              },
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: const Text(
                          'Cancel',
                          style: TextStyle(color: Colors.grey, fontSize: 14),
                        ),
                      ),
                    ),
                  if (!info.effectiveForceUpdate && !_isDownloading)
                    Expanded(
                      flex: 1,
                      child: TextButton(
                        onPressed: () => Navigator.of(context).pop(),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: const Text(
                          'Later',
                          style: TextStyle(color: Colors.grey, fontSize: 14),
                        ),
                      ),
                    ),
                  if (_isDownloading || !info.effectiveForceUpdate)
                    const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: ElevatedButton(
                      onPressed: _isDownloading ? null : _startDownload,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFE50914),
                        foregroundColor: Colors.white,
                        disabledBackgroundColor: const Color(0xFF7A1519),
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            _downloadedFilePath != null
                                ? Icons.install_mobile_rounded
                                : Icons.download_rounded,
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            _isDownloading
                                ? 'Downloading (${(_progress * 100).toInt()}%)'
                                : _downloadedFilePath != null
                                    ? 'Install Now'
                                    : 'Update Now',
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ],
            ),
          ),
        ),
      ),
    );
  }
}
