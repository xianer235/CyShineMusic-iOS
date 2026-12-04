import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'page_dismiss_controller.dart';

/// 把「下拉收起」的进度传给页面内的拖拽区与手柄。
///
/// 只有可收起的二级页才会被页面壳提供；顶层 tab 页没有这个作用域，
/// 因此 `PageDismissScope.maybeOf(context) == null` 就代表「这页不能收起」。
class PageDismissScope extends InheritedNotifier<PageDismissController> {
  const PageDismissScope({
    super.key,
    required PageDismissController controller,
    required super.child,
  }) : super(notifier: controller);

  static PageDismissController? maybeOf(BuildContext context) {
    // 不注册依赖：拖拽时控制器每帧通知，顶栏只需要知道「这页能不能收起」，
    // 不该跟着每帧重建。路由切换时整棵子树本来就会重建。
    return context
        .getInheritedWidgetOfExactType<PageDismissScope>()
        ?.notifier;
  }

  /// 收起当前页（返回箭头用）：不播位移，直接把关闭交给路由。
  static void dismiss(BuildContext context) {
    final controller = maybeOf(context);
    if (controller == null) return;
    unawaited(controller.dismissNow());
  }
}

/// 一条可见的抓取横条，提示这页可以往下拖。
class PageDragHandle extends StatelessWidget {
  const PageDragHandle({super.key, this.color, this.width = 36});

  final Color? color;
  final double width;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final resolved = color ?? scheme.onSurfaceVariant.withValues(alpha: 0.5);
    return Semantics(
      label: '下拉关闭页面',
      button: false,
      child: Center(
        child: Container(
          width: width,
          height: 4,
          decoration: BoxDecoration(
            color: resolved,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ),
    );
  }
}

/// 把子树的垂直拖拽接到收起进度上。
///
/// 布点原则：只包顶栏或头图，**不要**包整页。列表自己要有滚动和下拉刷新，
/// 整页包一层必然和它们抢手势。头图在滚动视图内部时，本组件也必须放在
/// 头图内部（内层识别器才会先于滚动视图赢得竞技场）。
class PageDismissDragArea extends StatelessWidget {
  const PageDismissDragArea({
    super.key,
    required this.child,
    this.enabled = true,
  });

  final Widget child;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final controller = PageDismissScope.maybeOf(context);
    if (controller == null || !enabled) return child;
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: <Type, GestureRecognizerFactory>{
        _DownwardDragRecognizer:
            GestureRecognizerFactoryWithHandlers<_DownwardDragRecognizer>(
              () => _DownwardDragRecognizer(debugOwner: this),
              (recognizer) {
                recognizer
                  ..onStart = ((_) {
                    controller.start();
                  })
                  ..onUpdate = ((details) {
                    controller.drag(details.delta.dy);
                  })
                  ..onEnd = ((details) {
                    controller.end(details.velocity.pixelsPerSecond.dy);
                  })
                  ..onCancel = (() {
                    controller.cancel();
                  });
              },
            ),
      },
      child: child,
    );
  }
}

/// 只在手指往下走时才参与竞技场的垂直拖拽。
///
/// 这样头图上的「向上滑」会老老实实交给列表滚动，不会出现「想滚列表却把
/// 页面拖下去」；向下滑才进入收起流程。
class _DownwardDragRecognizer extends VerticalDragGestureRecognizer {
  _DownwardDragRecognizer({super.debugOwner});

  double _vertical = 0;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _vertical = 0;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent) {
      _vertical += event.delta.dy;
    }
    super.handleEvent(event);
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) {
    if (_vertical <= 0) return false;
    return super.hasSufficientGlobalDistanceToAccept(
      pointerDeviceKind,
      deviceTouchSlop,
    );
  }
}
