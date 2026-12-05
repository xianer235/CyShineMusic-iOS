import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../storage/settings_store.dart';

/// 液态玻璃表面。
///
/// 材质交给 `liquid_glass_widgets`：参数用包内 `LiquidGlassSettings.ios26`——
/// 它是对着原生 iOS 26.0 的 `glassEffect(.regular)` 逐项校准来的（体色、磨砂、
/// 折射率、rim 高光），不是随手填的数值；质量档位必须是 `premium`，那是完整
/// 着色器路径（真实折射 + 镜面高光）。`standard` 只是「模糊 + 轻量着色器」，
/// 看起来就是一块磨砂玻璃，也就是之前被认成"马赛克玻璃"的那个效果。
///
/// 为什么不用 Apple 原生 API：`UIGlassEffect` / `glassEffect` 只作用于原生
/// UIKit/SwiftUI 内容。放进 Flutter 只能做成 platform view，而它采样的是
/// Flutter 视图**下面**的原生图层，**不折射 Flutter 画的像素**。所以"官方材质
/// + 我们自己的列表和文字"这条路走不通，能真正折射内容的只有着色器实现。
class LiquidGlassSurface extends ConsumerWidget {
  const LiquidGlassSurface({
    super.key,
    required this.borderRadius,
    required this.child,
    this.settings,
    this.fallbackColor,
    this.elevated = true,
  });

  /// 传 `BorderRadius.circular(999)` 表示「胶囊 / 圆角矩形」：实际圆角按当前
  /// 高度取一半（端部正好是半圆），宽高不等也不会被画成椭圆。
  /// 传具体数值则按连续圆角（squircle）走。
  final BorderRadius borderRadius;
  final Widget child;

  /// 覆盖 iOS 26 预设，一般不用传。
  final LiquidGlassSettings? settings;

  /// 关闭玻璃时用的不透明底色。
  final Color? fallbackColor;

  /// 是否带投影，贴在页面底部时用来把浮层从内容上抬起来。
  final bool elevated;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final enabled =
        ref.watch(settingsProvider.select((s) => s.liquidGlassEnabled)) &&
        !reduceMotion;

    return LayoutBuilder(
      builder: (context, constraints) {
        final radius = _resolveRadius(borderRadius.topLeft.x, constraints);

        if (!enabled) {
          return _SolidSurface(
            borderRadius: BorderRadius.circular(radius),
            color: fallbackColor ?? solidCapsuleColor(scheme),
            elevated: elevated,
            scheme: scheme,
            child: child,
          );
        }

        return AdaptiveGlass(
          // 半高圆角用连续曲率（superellipse），端部是半圆而非椭圆的弧。
          shape: LiquidRoundedSuperellipse(borderRadius: radius),
          settings: settings ?? LiquidGlassSettings.ios26(context),
          quality: GlassQuality.premium,
          allowElevation: elevated,
          child: child,
        );
      },
    );
  }

  /// 999 这类哨兵值换算成「min(宽, 高) / 2」，即胶囊半径。
  /// 高度无界时退回一个安全的默认值，避免除不出结果。
  double _resolveRadius(double requested, BoxConstraints constraints) {
    if (requested < 999) return requested;
    if (!constraints.hasBoundedHeight || !constraints.hasBoundedWidth) {
      return 28;
    }
    return math.min(constraints.maxHeight, constraints.maxWidth) / 2;
  }
}

/// 不启用玻璃时的胶囊底色，也是玻璃底下那层"兜底色"。
Color solidCapsuleColor(ColorScheme scheme) => Color.alphaBlend(
  scheme.primary.withValues(
    alpha: scheme.brightness == Brightness.light ? 0.025 : 0.04,
  ),
  scheme.surfaceContainerHigh.withValues(alpha: 0.90),
);

class _SolidSurface extends StatelessWidget {
  const _SolidSurface({
    required this.borderRadius,
    required this.color,
    required this.elevated,
    required this.scheme,
    required this.child,
  });

  final BorderRadius borderRadius;
  final Color color;
  final bool elevated;
  final ColorScheme scheme;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          color: color,
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: 0.52),
          ),
          boxShadow: elevated
              ? [
                  BoxShadow(
                    color: scheme.shadow.withValues(
                      alpha: scheme.brightness == Brightness.light
                          ? 0.08
                          : 0.18,
                    ),
                    blurRadius: 26,
                    offset: const Offset(0, 10),
                  ),
                ]
              : null,
        ),
        child: ClipRRect(borderRadius: borderRadius, child: child),
      ),
    );
  }
}
