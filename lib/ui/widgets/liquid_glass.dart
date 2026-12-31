import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// 液态玻璃（Liquid Glass）表面：BackdropFilter 模糊 + 饱和度提升 +
/// 半透明填充 + 高光描边，近似 Apple 功能层材质
/// （apple-design liquid-glass.md：只用于浮动功能层——底栏、迷你
/// 播放器、播放页主控制键；内容层列表/卡片不要用）。
///
/// 性能：每个实例是一次离屏模糊，面积克制、数量克制；外层已包
/// [RepaintBoundary]。高对比模式（MediaQuery.highContrast）回退为
/// 不透明表面，保证可读性（Flutter 无「减少透明度」信号，以此为据）。
class LiquidGlass extends StatelessWidget {
  const LiquidGlass({
    super.key,
    required this.child,
    this.borderRadius,
    this.circle = false,
    this.sigma = 20,
    this.tint,
    this.fillOpacity,
    this.shadow = true,
    this.onMedia = false,
  });

  final Widget child;

  /// 圆角；[circle] 为 true 时忽略，按全圆处理。
  final BorderRadius? borderRadius;

  /// 圆形玻璃（播放键、悬浮唱片）。
  final bool circle;

  /// 模糊强度（regular 变体约 18-24）。
  final double sigma;

  /// 可选染色（如主播放键轻染品牌色）；默认无色，取背景色。
  final Color? tint;

  /// 填充不透明度；默认浅色 .55、深色 .45（regular 变体）。
  final double? fillOpacity;

  final bool shadow;

  /// 浮在封面/媒体之上（clear 变体）：更透、白高光描边，
  /// 配合白色图标使用。
  final bool onMedia;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final radius = circle
        ? BorderRadius.circular(999)
        : (borderRadius ?? BorderRadius.circular(24));
    final highContrast = MediaQuery.highContrastOf(context);

    final Color fillBase;
    final double opacity;
    if (onMedia) {
      fillBase = tint ?? Colors.white;
      opacity = fillOpacity ?? (tint != null ? .30 : .16);
    } else if (tint != null) {
      fillBase = tint!;
      opacity = fillOpacity ?? .28;
    } else {
      fillBase = isDark ? const Color(0xFF1E2433) : Colors.white;
      opacity = fillOpacity ?? (isDark ? .45 : .55);
    }
    final borderColor = onMedia
        ? Colors.white.withValues(alpha: .38)
        : isDark
        ? Colors.white.withValues(alpha: .22)
        : Colors.white.withValues(alpha: .65);
    final highlightColor = Colors.white.withValues(
      alpha: onMedia ? .28 : (isDark ? .14 : .45),
    );

    final decoration = BoxDecoration(
      borderRadius: radius,
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color.alphaBlend(highlightColor, fillBase.withValues(alpha: opacity)),
          fillBase.withValues(alpha: opacity),
        ],
      ),
      border: Border.all(color: borderColor, width: 1),
      boxShadow: shadow
          ? [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? .28 : .12),
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
            ]
          : null,
    );

    if (highContrast) {
      // 高对比：不透明回退，不做模糊。
      return RepaintBoundary(
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            color: theme.colorScheme.surfaceContainerHigh,
            border: Border.all(color: borderColor, width: 1),
            boxShadow: decoration.boxShadow,
          ),
          child: child,
        ),
      );
    }

    return RepaintBoundary(
      child: DecoratedBox(
        // 阴影画在裁剪外层，否则会被 ClipRRect 切掉。
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: decoration.boxShadow,
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: BackdropFilter(
            filter: ui.ImageFilter.compose(
              outer: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
              inner: const ColorFilter.matrix(_saturationMatrix),
            ),
            child: DecoratedBox(
              decoration: decoration.copyWith(boxShadow: const []),
              child: child,
            ),
          ),
        ),
      ),
    );
  }

  /// 饱和度约 1.35 倍，让玻璃后的颜色保持鲜活（liquid-glass.md）。
  static const List<double> _saturationMatrix = [
    1.205, -0.145, -0.06, 0, 0, //
    -0.075, 1.135, -0.06, 0, 0, //
    -0.075, -0.145, 1.22, 0, 0, //
    0, 0, 0, 1, 0,
  ];
}
