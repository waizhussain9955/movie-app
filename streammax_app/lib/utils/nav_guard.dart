import 'package:flutter/material.dart';

/// Finding 221: one card push at a time. A double-tap must not
/// stack two Detail/Player screens.
class NavGuard {
  static DateTime? _lastPush;

  static bool tryAcquire() {
    final now = DateTime.now();
    if (_lastPush != null &&
        now.difference(_lastPush!) < const Duration(milliseconds: 700)) {
      return false;
    }
    _lastPush = now;
    return true;
  }

  static Future<T?> push<T>(BuildContext context, Route<T> route) {
    if (!tryAcquire()) return Future<T?>.value(null);
    return Navigator.push<T>(context, route);
  }
}
