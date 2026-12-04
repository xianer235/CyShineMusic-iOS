import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/storage/settings_store.dart';
import '../../theme/app_motion.dart';
import 'page_dismiss_controller.dart';
import 'page_dismiss_scope.dart';
import 'shell_back_target.dart';
import 'shell_bottom_area.dart';
import 'shell_route_utils.dart';
import 'widgets/shell_back_button.dart';
import 'widgets/shell_header.dart';

/// Each retained route owns its header, so changing tabs cannot resize another
/// tab's scroll viewport and clamp its saved position.
///
/// 二级页在这里统一获得三种退出方式：左上角返回箭头、顶部小横条、下拉收起。
/// 顶层 tab 页（发现 / 歌曲 / 设置）没有「上一页」，不提供收起。
class ShellPageFrame extends StatefulWidget {
  const ShellPageFrame({
    super.key,
    required this.location,
    required this.playlistBackLocation,
    required this.child,
  });

  final String location;
  final String playlistBackLocation;
  final Widget child;

  @override
  State<ShellPageFrame> createState() => _ShellPageFrameState();
}

class _ShellPageFrameState extends State<ShellPageFrame>
    with SingleTickerProviderStateMixin {
  late final PageDismissController _controller;
  late String? _backLocation;
  bool _scrolledPastHeader = false;

  @override
  void initState() {
    super.initState();
    _backLocation = _resolveBack();
    _controller = PageDismissController(vsync: this, onDismiss: _dismiss);
  }

  String? _resolveBack() => shellBackLocationFor(
    widget.location,
    playlistBackLocation: widget.playlistBackLocation,
  );

  @override
  void didUpdateWidget(covariant ShellPageFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.location != widget.location ||
        oldWidget.playlistBackLocation != widget.playlistBackLocation) {
      _backLocation = _resolveBack();
      _scrolledPastHeader = false;
      _controller.reset();
    }
  }

  Future<void> _dismiss({required bool fromDrag}) async {
    if (!mounted) return;
    shellDismissPage(
      context,
      location: widget.location,
      playlistBackLocation: widget.playlistBackLocation,
      fromDrag: fromDrag,
    );
  }

  bool get _immersive =>
      isImmersivePlaylistDetailLocation(widget.location) &&
      _backLocation != null;

  bool _handleScroll(ScrollNotification notification) {
    if (!_immersive) return false;
    final viewport = MediaQuery.sizeOf(context).height;
    final headerHeight = (viewport * 0.4).clamp(320.0, 460.0);
    final threshold =
        headerHeight - MediaQuery.viewPaddingOf(context).top - 56;
    final scrolled = notification.metrics.pixels > threshold;
    if (scrolled != _scrolledPastHeader) {
      setState(() => _scrolledPastHeader = scrolled);
    }
    return false;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final area = ShellBottomArea.maybeOf(context);
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final bottomPadding = area?.navigationMode == AppNavigationMode.native
        ? area!.extent > 0
              ? area.extent - area.floatingExtent
              : MediaQuery.paddingOf(context).bottom
        : math.max(bottomInset, 12.0);
    final hidesHeader =
        isDiscoveryLocation(widget.location) ||
        isImmersivePlaylistDetailLocation(widget.location);

    final body = Padding(
      padding: EdgeInsets.only(bottom: bottomPadding),
      child: Column(
        children: [
          if (!hidesHeader)
            ShellHeader(
              location: widget.location,
              playlistBackLocation: widget.playlistBackLocation,
            ),
          Expanded(
            child: Stack(
              children: [
                NotificationListener<ScrollNotification>(
                  onNotification: _handleScroll,
                  child: widget.child,
                ),
                if (_immersive) _buildScrolledChrome(context),
              ],
            ),
          ),
        ],
      ),
    );

    if (_backLocation == null) return body;

    _controller.prepare(MediaQuery.sizeOf(context).height);

    return PageDismissScope(
      controller: _controller,
      child: AnimatedBuilder(
        animation: _controller,
        child: body,
        builder: (context, child) => _DismissSurface(
          controller: _controller,
          child: child ?? const SizedBox.shrink(),
        ),
      ),
    );
  }

  /// 沉浸式头图滚出屏幕后，顶栏跟着消失，返回箭头和小横条也就没了。
  /// 这里在状态栏区域常驻一条窄横条 + 返回箭头，滚过头图后淡入，保证任何
  /// 滚动位置都能退出。没用 `Opacity(0)` 常驻，是为了不让隐藏的按钮被
  /// 无障碍与测试当成「页面上有两个返回」。
  Widget _buildScrolledChrome(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final top = MediaQuery.viewPaddingOf(context).top;
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: AnimatedSwitcher(
        duration: AppMotion.short,
        switchInCurve: AppMotion.emphasized,
        switchOutCurve: AppMotion.emphasized,
        child: _scrolledPastHeader
            ? PageDismissDragArea(
                key: const ValueKey('shell-scrolled-chrome'),
                child: Container(
                  padding: EdgeInsets.only(top: top, bottom: 6),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        scheme.surface.withValues(alpha: 0.96),
                        scheme.surface.withValues(alpha: 0),
                      ],
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(height: 4),
                      PageDragHandle(
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
                      ),
                      const SizedBox(height: 2),
                      SizedBox(
                        height: 40,
                        child: Row(
                          children: [
                            const SizedBox(width: 6),
                            ShellBackButton(
                              onPressed: () => shellDismissPage(
                                context,
                                location: widget.location,
                                playlistBackLocation:
                                    widget.playlistBackLocation,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              )
            : const SizedBox.shrink(key: ValueKey('shell-scrolled-chrome-empty')),
      ),
    );
  }
}

class _DismissSurface extends StatelessWidget {
  const _DismissSurface({required this.controller, required this.child});

  final PageDismissController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final progress = controller.progress;
    final offset = controller.offset;
    return Stack(
      children: [
        if (progress > 0)
          Positioned.fill(
            child: IgnorePointer(
              child: ColoredBox(
                color: Colors.black.withValues(alpha: 0.30 * progress),
              ),
            ),
          ),
        Transform.translate(
          offset: Offset(0, offset),
          child: Transform.scale(
            scale: 1 - 0.04 * progress,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(28 * progress),
              clipBehavior: progress > 0 ? Clip.antiAlias : Clip.none,
              child: child,
            ),
          ),
        ),
      ],
    );
  }
}
