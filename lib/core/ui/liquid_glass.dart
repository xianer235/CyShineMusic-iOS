import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../storage/settings_store.dart';

/// 液态玻璃表面。
///
/// 材质本身交给 `liquid_glass_widgets`（按 Apple iOS 26/27 光学规范实现的
/// 着色器，Impeller 上是真实折射与色散，Skia/测试环境自动降级），本仓只负责
/// 「用不用、圆角多大、要不要兜底色」这三件事——不再自己拼模糊和描边。
///
/// 为什么不用 Apple 原生 API：`UIGlassEffect` / `glassEffect` 确实有官方标准，
/// 但只作用于原生 UIKit/SwiftUI 内容。放进 Flutter 只能做成 platform view，
/// 而它采样的是 Flutter 视图**下面**的原生图层，**不会折射 Flutter 画的像素**
/// （官方实现方在文档里明确写了这条限制）。结论：原生材质做不出"透过玻璃看到
/// 下面的列表"的效果，能真正折射内容的只有着色器实现。
class LiquidGlassSurface extends ConsumerWidget {
  const LiquidGlassSurface({
    super.key,
    required this.borderRadius,
    required this.child,
    this.blur = 10,
    this.thickness = 22,
    this.tint,
    this.fallbackColor,
    this.intensity = 1.0,
    this.elevated = true,
  });

  /// 胶囊用 `BorderRadius.circular(999)`；卡片式用实际圆角。
  final BorderRadius borderRadius;
  final Widget child;

  /// 玻璃厚度感与背景虚化强度，取值参考包内 iOS 26 预设（blur 5～14）。
  final double blur;
  final double thickness;

  /// 玻璃自身的染色，一般给主色或页面底色的低透明度。
  final Color? tint;

  /// 关闭玻璃时用的不透明底色。
  final Color? fallbackColor;

  /// 0～1，整体强度；过渡动画里可以让玻璃淡入。
  final double intensity;

  /// 是否带投影，贴在页面底部时用来把浮层从内容上抬起来。
  final bool elevated;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final enabled =
        ref.watch(settingsProvider.select((s) => s.liquidGlassEnabled)) &&
        !reduceMotion;

    if (!enabled || intensity <= 0.01) {
      return _SolidSurface(
        borderRadius: borderRadius,
        color: fallbackColor ?? solidCapsuleColor(scheme),
        elevated: elevated,
        scheme: scheme,
        child: child,
      );
    }

    final radius = borderRadius.topLeft.x;
    return Opacity(
      opacity: intensity.clamp(0.0, 1.0),
      child: AdaptiveGlass(
        // 999 表示胶囊；其余按实际圆角走超椭圆（Apple 的连续圆角）。
        shape: radius >= 999
            ? const LiquidOval()
            : LiquidRoundedSuperellipse(borderRadius: radius),
        settings: LiquidGlassSettings(
          blur: blur,
          thickness: thickness,
          glassColor: (tint ?? scheme.surface).withValues(alpha: 0.14),
          saturation: 1.5,
          lightIntensity: 0.5,
          shadowElevation: elevated ? 1.0 : 0.0,
        ),
        quality: GlassQuality.standard,
        allowElevation: elevated,
        child: child,
      ),
    );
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
