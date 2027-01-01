import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' show Color;
import 'package:flutter/foundation.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

/// Helper service managing offline loopback HTTP video streaming and WebView platform configuration.
class WebViewPlayerService {
  HttpServer? _offlineServer;
  String? _offlineToken;

  String _newToken() {
    final rng = Random.secure();
    return List<int>.generate(24, (_) => rng.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  static WebViewController createController({
    required void Function(String message) onBridgeMessage,
  }) {
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      // No pinch/double-tap zoom: embed pages were zooming and
      // shaking the picture on rotation and stray touches.
      ..enableZoom(false)
      ..setUserAgent(
        'Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36',
      )
      ..setBackgroundColor(const Color(0xFF000000))
      // Provider JS dialogs (Abdul screenshot 2026-12-31): an Urdu
      // loan-ad confirm() from inside a cross-origin embed iframe
      // showed as a native white CLOSE/CONTINUE popup over the
      // player. The injected script can only lock alert/confirm/
      // prompt in the main frame; a cross-origin iframe keeps its
      // own. These host handlers cover every frame: the dialog is
      // swallowed, confirm answers false and prompt answers empty,
      // so no provider popup can ever appear. Only Abdul's own
      // AdMob ads may show in the app; Flutter UI dialogs (PIN,
      // update, server sheet) are not WebView JS dialogs and are
      // unaffected.
      ..setOnJavaScriptAlertDialog((request) async {
        debugPrint('[AdBlocker] Blocked JS alert dialog');
      })
      ..setOnJavaScriptConfirmDialog((request) async {
        debugPrint('[AdBlocker] Blocked JS confirm dialog');
        return false;
      })
      ..setOnJavaScriptTextInputDialog((request) async {
        debugPrint('[AdBlocker] Blocked JS prompt dialog');
        return '';
      })
      ..addJavaScriptChannel(
        'StreamMaxBridge',
        onMessageReceived: (JavaScriptMessage msg) =>
            onBridgeMessage(msg.message),
      );

    if (Platform.isAndroid && controller.platform is AndroidWebViewController) {
      final androidCtrl = controller.platform as AndroidWebViewController;
      androidCtrl.setMediaPlaybackRequiresUserGesture(false);
      // Finding 80: no file:// or content:// access from any page
      // in this WebView. Offline playback does not need it — the
      // downloaded file / HLS folder is served over the loopback
      // HTTP servers below (127.0.0.1 + per-session token), and no
      // file:// URL is ever loaded. Embed/ad pages therefore
      // cannot reach local files through the player WebView.
      androidCtrl.setAllowFileAccess(false);
      androidCtrl.setAllowContentAccess(false);
      // Fixed text zoom + wide viewport so embed pages lay out at
      // device width instead of a zoomed desktop width.
      androidCtrl.setTextZoom(100);
      androidCtrl.setUseWideViewPort(true);
    }

    return controller;
  }

  /// Starts a local byte-range HTTP server for smooth seeking of downloaded `.mp4`/`.mkv` files.
  Future<String?> startOfflineLoopback(File localFile) async {
    if (!localFile.existsSync() || localFile.lengthSync() <= 0) {
      return null;
    }

    await stopOfflineLoopback();
    final token = _newToken();
    _offlineToken = token;

    _offlineServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _offlineServer!.listen((HttpRequest request) async {
      // Per-session token in the path: another app on the phone that
      // finds the port cannot fetch the file without it.
      if (request.uri.pathSegments.isEmpty ||
          request.uri.pathSegments.first != token) {
        request.response.statusCode = HttpStatus.forbidden;
        await request.response.close();
        return;
      }
      if (!localFile.existsSync()) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }

      try {
        final totalBytes = localFile.lengthSync();
        final ext = localFile.path.toLowerCase().endsWith('.mkv')
            ? 'x-matroska'
            : 'mp4';
        request.response.headers.contentType = ContentType('video', ext);
        request.response.headers.set('Accept-Ranges', 'bytes');
        request.response.headers.set('Access-Control-Allow-Origin', '*');

        final rangeHeader = request.headers.value('range');
        if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
          final parts = rangeHeader.substring(6).split('-');
          final start = (int.tryParse(parts[0]) ?? 0).clamp(0, totalBytes - 1);
          final end = parts.length > 1 && parts[1].isNotEmpty
              ? (int.tryParse(parts[1]) ?? (totalBytes - 1))
                  .clamp(start, totalBytes - 1)
              : (totalBytes - 1);
          final contentLength = (end - start + 1).clamp(0, totalBytes);

          request.response.statusCode = HttpStatus.partialContent;
          request.response.headers
              .set('Content-Range', 'bytes $start-$end/$totalBytes');
          request.response.contentLength = contentLength;
          await localFile.openRead(start, end + 1).pipe(request.response);
        } else {
          request.response.contentLength = totalBytes;
          await localFile.openRead().pipe(request.response);
        }
      } catch (e) {
        debugPrint('[WebViewPlayerService] Loopback stream pipe error: $e');
        try {
          await request.response.close();
        } catch (_) {}
      }
    });

    return 'http://127.0.0.1:${_offlineServer!.port}/$token/video.mp4';
  }

  /// Starts a local loopback server for a downloaded HLS folder
  /// (playlist.m3u8 + segments). Serves every file inside [dir] by its
  /// relative path with the right content type, so hls.js / the native
  /// player can fetch the playlist and its segments.
  Future<String?> startOfflineHlsLoopback(
    Directory dir, {
    String playlistFile = 'playlist.m3u8',
  }) async {
    final playlist = File('${dir.path}/$playlistFile');
    if (!playlist.existsSync() || playlist.lengthSync() <= 0) {
      return null;
    }

    await stopOfflineLoopback();
    final token = _newToken();
    _offlineToken = token;

    final basePath = dir.absolute.path;
    _offlineServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _offlineServer!.listen((HttpRequest request) async {
      try {
        final segments = request.uri.pathSegments;
        if (segments.isEmpty || segments.first != token) {
          request.response.statusCode = HttpStatus.forbidden;
          await request.response.close();
          return;
        }
        final rel = segments.skip(1).join('/');
        if (rel.isEmpty || rel.contains('..')) {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          return;
        }
        final file = File('$basePath/$rel');
        if (!file.existsSync()) {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          return;
        }

        final lower = rel.toLowerCase();
        final ContentType contentType;
        if (lower.endsWith('.m3u8') || lower.endsWith('.m3u')) {
          contentType = ContentType('application', 'vnd.apple.mpegurl');
        } else if (lower.endsWith('.ts')) {
          contentType = ContentType('video', 'mp2t');
        } else if (lower.endsWith('.mp4')) {
          contentType = ContentType('video', 'mp4');
        } else if (lower.endsWith('.aac')) {
          contentType = ContentType('audio', 'aac');
        } else if (lower.endsWith('.vtt')) {
          // Downloaded subtitle segments (finding 76).
          contentType = ContentType('text', 'vtt');
        } else if (lower.endsWith('.srt')) {
          contentType = ContentType('text', 'plain');
        } else {
          contentType = ContentType.binary;
        }

        final totalBytes = file.lengthSync();
        request.response.headers.contentType = contentType;
        request.response.headers.set('Accept-Ranges', 'bytes');
        request.response.headers.set('Access-Control-Allow-Origin', '*');

        final rangeHeader = request.headers.value('range');
        if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
          final parts = rangeHeader.substring(6).split('-');
          final start = (int.tryParse(parts[0]) ?? 0).clamp(0, totalBytes - 1);
          final end = parts.length > 1 && parts[1].isNotEmpty
              ? (int.tryParse(parts[1]) ?? (totalBytes - 1))
                  .clamp(start, totalBytes - 1)
              : (totalBytes - 1);
          final contentLength = (end - start + 1).clamp(0, totalBytes);

          request.response.statusCode = HttpStatus.partialContent;
          request.response.headers
              .set('Content-Range', 'bytes $start-$end/$totalBytes');
          request.response.contentLength = contentLength;
          await file.openRead(start, end + 1).pipe(request.response);
        } else {
          request.response.contentLength = totalBytes;
          await file.openRead().pipe(request.response);
        }
      } catch (e) {
        debugPrint('[WebViewPlayerService] HLS loopback error: $e');
        try {
          await request.response.close();
        } catch (_) {}
      }
    });

    return 'http://127.0.0.1:${_offlineServer!.port}/$token/$playlistFile';
  }

  Future<void> stopOfflineLoopback() async {
    try {
      await _offlineServer?.close(force: true);
    } catch (_) {}
    _offlineServer = null;
    _offlineToken = null;
  }
}
