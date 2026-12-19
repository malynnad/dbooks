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

/// A compact floating control cluster for the reader's bottom-right corner:
/// back, optional extra actions, and the fullscreen toggle.
class ReaderFloatControls extends StatelessWidget {
  const ReaderFloatControls({
    super.key,
    required this.fullscreen,
    required this.onBack,
    this.extra = const [],
    this.visible = true,
  });

  final ReaderFullscreen fullscreen;
  final VoidCallback onBack;
  final List<Widget> extra;

  /// Fades the cluster out while the reader chrome is idle so it never covers
  /// the page content.
  final bool visible;

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.paddingOf(context).bottom + 12;
    return Positioned(
      right: 16,
      bottom: bottom,
      child: IgnorePointer(
        ignoring: !visible,
        child: AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: const Duration(milliseconds: 200),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final action in extra) ...[
                action,
                const SizedBox(width: 10),
              ],
              _FloatButton(
                icon: Icons.chevron_left,
                label: '返回',
                onTap: onBack,
              ),
              const SizedBox(width: 10),
              _FloatButton(
                icon: fullscreen.enabled
                    ? Icons.fullscreen_exit
                    : Icons.fullscreen,
                label: fullscreen.enabled ? '退出全屏' : '全屏阅读',
                onTap: () => unawaited(fullscreen.toggle()),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FloatButton extends StatelessWidget {
  const _FloatButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: Colors.black.withValues(alpha: .42),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          hoverColor: Colors.white.withValues(alpha: .08),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Icon(icon, size: 18, color: Colors.white.withValues(alpha: .94)),
          ),
        ),
      ),
    );
  }
}
