import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Controls the native top-level window's fullscreen mode through the runner's
/// `dbooks/webview` method channel. Independent of WebView2, so it works for
/// both the EPUB/MOBI reader and the native PDF reader.
class ReaderFullscreen {
  static const _channel = MethodChannel('dbooks/webview');

  /// True while this reader has requested fullscreen. Kept in sync by the
  /// reader page so the button icon and Esc handling stay correct.
  bool enabled = false;

  Future<void> set(bool enable) async {
    if (enabled == enable) return;
    enabled = enable;
    try {
      await _channel.invokeMethod<void>('fullscreen', {'enable': enable});
    } catch (_) {
      enabled = false;
    }
  }

  Future<void> toggle() => set(!enabled);

  /// Always leave fullscreen when the reader is disposed.
  Future<void> restore() => set(false);

  /// Handles F (toggle) and Esc (exit fullscreen, otherwise return false so
  /// the caller can treat Esc as "back").
  KeyEventResult onKey(KeyEvent event, {required VoidCallback onBack}) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.keyF) {
      unawaited(toggle());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (enabled) {
        unawaited(set(false));
        return KeyEventResult.handled;
      }
      onBack();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }
}
