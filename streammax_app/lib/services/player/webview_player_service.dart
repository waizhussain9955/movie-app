import 'dart:async';
import 'dart:io';
import 'dart:ui' show Color;
import 'package:flutter/foundation.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

/// Helper service managing offline loopback HTTP video streaming and WebView platform configuration.
class WebViewPlayerService {
  HttpServer? _offlineServer;

  static WebViewController createController({
    required void Function(String message) onBridgeMessage,
  }) {
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(
        'Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36',
      )
      ..setBackgroundColor(const Color(0xFF000000))
      ..addJavaScriptChannel(
        'StreamMaxBridge',
        onMessageReceived: (JavaScriptMessage msg) =>
            onBridgeMessage(msg.message),
      );

    if (Platform.isAndroid && controller.platform is AndroidWebViewController) {
      final androidCtrl = controller.platform as AndroidWebViewController;
      androidCtrl.setMediaPlaybackRequiresUserGesture(false);
      androidCtrl.setAllowFileAccess(true);
      androidCtrl.setAllowContentAccess(true);
    }

    return controller;
  }

  /// Starts a local byte-range HTTP server for smooth seeking of downloaded `.mp4`/`.mkv` files.
  Future<String?> startOfflineLoopback(File localFile) async {
    if (!localFile.existsSync() || localFile.lengthSync() <= 0) {
      return null;
    }

    await stopOfflineLoopback();

    _offlineServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _offlineServer!.listen((HttpRequest request) async {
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

    return 'http://127.0.0.1:${_offlineServer!.port}/video.mp4';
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

    final basePath = dir.absolute.path;
    _offlineServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _offlineServer!.listen((HttpRequest request) async {
      try {
        final rel = request.uri.pathSegments.join('/');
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

    return 'http://127.0.0.1:${_offlineServer!.port}/$playlistFile';
  }

  Future<void> stopOfflineLoopback() async {
    try {
      await _offlineServer?.close(force: true);
    } catch (_) {}
    _offlineServer = null;
  }
}
