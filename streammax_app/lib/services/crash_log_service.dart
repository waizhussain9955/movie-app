import 'dart:io';
import 'dart:ui' show PlatformDispatcher;
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Saves the last crash/error to a file so a close-while-watching can
/// be diagnosed afterwards from My Profile > Last Crash Log.
class CrashLogService {
  static Future<File?> _file() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      return File('${dir.path}/crash_log.txt');
    } catch (_) {
      return null;
    }
  }

  static Future<void> record(Object error, StackTrace? stack) async {
    try {
      final f = await _file();
      if (f == null) return;
      await f.writeAsString(
        '${DateTime.now()}\n$error\n${stack ?? ''}\n',
        mode: FileMode.append,
      );
    } catch (_) {}
  }

  static Future<String> read() async {
    try {
      final f = await _file();
      if (f == null || !await f.exists()) return '';
      final text = await f.readAsString();
      return text.length > 4000
          ? text.substring(text.length - 4000)
          : text;
    } catch (_) {
      return '';
    }
  }

  static void install() {
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      record(details.exception, details.stack);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      record(error, stack);
      return true;
    };
  }
}
