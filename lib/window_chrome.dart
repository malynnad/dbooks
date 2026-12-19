import 'package:flutter/services.dart';

/// Native window helpers shared by the readers: hide the system title bar
/// while reading, drag the window from the reader toolbar, and toggle
/// maximize. Uses the same runner channel as fullscreen.
class WindowChrome {
  static const _channel = MethodChannel('dbooks/webview');

  /// `true` removes the native caption (keeping resize borders); `false`
  /// restores the standard window frame.
  static Future<void> setReaderMode(bool enable) async {
    try {
      await _channel.invokeMethod<void>('readerChrome', {'enable': enable});
    } catch (_) {
      // Older runners or a closing window: keep the system frame.
    }
  }

  /// Starts a native move loop for the current mouse drag.
  static Future<void> drag() async {
    try {
      await _channel.invokeMethod<void>('drag');
    } catch (_) {
      // Ignore: dragging is a convenience only.
    }
  }

  static Future<void> toggleMaximize() async {
    try {
      await _channel.invokeMethod<void>('toggleMaximize');
    } catch (_) {
      // Ignore: maximizing is a convenience only.
    }
  }

  /// Minimizes the top-level window (custom title-bar button).
  static Future<void> minimize() async {
    try {
      await _channel.invokeMethod<void>('minimize');
    } catch (_) {
      // Ignore: window controls are best-effort.
    }
  }

  /// Closes the top-level window (custom title-bar button).
  static Future<void> close() async {
    try {
      await _channel.invokeMethod<void>('close');
    } catch (_) {
      // Ignore: window controls are best-effort.
    }
  }
}
