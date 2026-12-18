import 'dart:math' as math;

import 'package:flutter/painting.dart';

/// The loaded solids and their static placeholders use one set of dimensions.
abstract final class ArchiveShelfGeometry {
  // A physical bank, not a full-window banner. Keep the same projection and
  // book proportions on phones, tablets and retained browsing panes.
  static const maxViewportWidth = 520.0;

  /// 手机上的成品视口宽度。更宽的面板以它为基准整体等比放大书库，
  /// 书脊、间距和封面共用同一系数，构图比例保持不变。
  static const referenceWidth = 465.0;

  static double _growth(double width) => math.max(1.0, width / referenceWidth);

  /// 紧凑布局的视口宽度：手机维持固定的书库宽度，平板按面板宽度放大，
  /// 上限约为基准的两倍，避免超大窗口里的书堆失控。
  static double compactViewportWidth(double available) =>
      math.min(available, maxViewportWidth * 1.75);

  static const depthX = .66, depthY = -.30, rowStep = 2.5;
  static double spineFor(double width) =>
      (width * .043).clamp(14.0, 18.0 * _growth(width));
  static double pitchFor(double width) =>
      spineFor(width) + 11 * _growth(width);
  static double coverFor(double width) =>
      (width * .32).clamp(100.0, 128.0 * _growth(width));
  static double bodyHeight(double cover) => (cover - 20) * 166 / 118 + 54;
  static double footprint(double spine, double cover) => spine + cover * depthX;
  static double pullDistance(double cover) => cover * .84;
  static double baseY(double cover, double height) =>
      -cover * depthY + height * .60 + 12;
  static double rowHeight(double cover, double height) =>
      baseY(cover, height) + height + 60;
  static double railY(double distance) {
    final d = distance.clamp(-7.0, 7.0);
    return d * rowStep + d * d * .45;
  }

  static Offset origin(double cover, double height, double weight) {
    final pull = pullDistance(cover) * weight * (1.24 - .24 * weight);
    final lift = weight * weight * (3 - 2 * weight);
    return Offset(
      -pull * depthX,
      baseY(cover, height) - pull * depthY - height * .60 * lift,
    );
  }
}
