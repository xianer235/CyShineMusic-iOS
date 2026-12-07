import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../player/player_controller.dart';

/// 迷你播放条（浮在菜单上方的悬浮播放控件）上的进度线。
///
/// 与播放页的 Slider 是两套东西，不要合并：
/// · 播放页有整块空间，用标准 Slider（大滑块 + 拖动气泡 + 起止时间）；
/// · 迷你条只有贴着胶囊底边的一条 3pt 细线，放不下滑块，所以这里自己画。
///
/// 关键设计是**热区与视觉分离**：线仍然只有 3pt 高，但可拖动的区域是
/// 16pt 高的一条 —— 手指按不准 3pt 的线，按 16pt 的带子才拖得住。
///
/// 手势分工（迷你条本身还要「点一下打开播放页」和「左右滑切歌」）：
/// 这里**只**注册横向拖动，不注册点击和竖向拖动。
/// · 轻点：拖动识别器不会赢，冒泡给父级 → 仍然打开播放页；
/// · 横向拖动：子级识别器先进手势竞技场，落在进度线上的拖动用来跳转，
///   落在其它位置的拖动仍然是切歌；
/// · 竖向拖动：这里不参与，上下拉打开播放页的手势不受影响。
///
/// 拖动过程中只改本地预览值（`_dragFraction`），松手才真正 seek ——
/// 与播放页 `TransportBar` 的 `_dragMs` 同一套做法，避免每帧都发跳转请求。
///
/// 收起成小胶囊时要传 [scrubEnabled] = false：胶囊只有 42% 宽、又紧贴菜单行，
/// 底部这 16pt 热区正好在拇指去点菜单的必经位置，轻擦一下就把歌跳走了。
/// 关闭后这条线只当进度指示，横向滑动交还给父级「左右滑切歌」，轻点照旧
/// 打开播放页 —— 三个动作里只有最不该误触的那个被拿掉。
class MiniPlayerProgressBar extends ConsumerStatefulWidget {
  const MiniPlayerProgressBar({
    super.key,
    this.hitHeight = 16,
    this.trackHeight = 3,
    this.horizontalInset = 0,
    this.bottomInset = 2,
    this.scrubEnabled = true,
  });

  /// 可拖动热区的高度（视觉上只有 [trackHeight] 那么粗的线）。
  final double hitHeight;

  /// 进度线本身的高度。
  final double trackHeight;

  /// 进度线左右各留出的内缩，避免被胶囊的圆角裁掉两端。
  final double horizontalInset;

  /// 进度线距热区底边的高度，用来把线贴到胶囊底边上。
  final double bottomInset;

  /// 是否允许横向拖动跳转。false 时这条线只显示进度，不接收任何手势
  /// （轻点与横向滑动都会落到父级播放条上）。
  final bool scrubEnabled;

  @override
  ConsumerState<MiniPlayerProgressBar> createState() =>
      _MiniPlayerProgressBarState();
}

class _MiniPlayerProgressBarState
    extends ConsumerState<MiniPlayerProgressBar> {
  /// 拖动中的预览进度（0..1）。null = 没在拖动，按真实播放位置画。
  double? _dragFraction;

  /// 与本次拖动绑定的令牌：上一次 seek 结束时如果已经换了曲目或又拖了一次，
  /// 就不能清掉新一轮的状态（否则滑块会弹回原位）。
  Object? _interactionToken;
  String? _trackId;

  void _resetDrag() {
    _dragFraction = null;
    _interactionToken = null;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final vm = ref.watch(
      playerControllerProvider.select(
        (s) => (
          trackId: s.track?.id,
          positionMs: s.position.inMilliseconds,
          durationMs: s.duration.inMilliseconds,
          loading: s.loading,
        ),
      ),
    );
    if (_trackId != vm.trackId) {
      _trackId = vm.trackId;
      _resetDrag();
    }

    final durationMs = vm.durationMs;
    final canScrub =
        widget.scrubEnabled &&
        vm.trackId != null &&
        durationMs > 0 &&
        !vm.loading;
    // 手势中途被关掉（胶囊正收进菜单行）时，GestureDetector 是直接丢识别器
    // 的，不会走 onHorizontalDragCancel，预览值会一直卡在手指最后的位置。
    // 这里在重建时兜底清一次——只改字段不 setState，因为本来就在 build 里。
    if (!canScrub) {
      _dragFraction = null;
      _interactionToken = null;
    }
    final live = durationMs > 0
        ? (vm.positionMs / durationMs).clamp(0.0, 1.0).toDouble()
        : 0.0;
    final shown = (_dragFraction ?? live).clamp(0.0, 1.0).toDouble();

    final railColor = scheme.onSurfaceVariant.withValues(alpha: 0.16);
    final fillColor = scheme.primary.withValues(
      alpha: scheme.brightness == Brightness.light ? 0.78 : 0.9,
    );

    return SizedBox(
      height: widget.hitHeight,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final inset = widget.horizontalInset;
          final trackWidth = math.max(
            1.0,
            constraints.maxWidth - inset * 2,
          );
          final controller = ref.read(playerControllerProvider.notifier);

          void preview(Offset local) {
            final fraction = ((local.dx - inset) / trackWidth)
                .clamp(0.0, 1.0)
                .toDouble();
            setState(() => _dragFraction = fraction);
          }

          Future<void> commit() async {
            final fraction = _dragFraction;
            if (fraction == null) return;
            final token = _interactionToken;
            final target = Duration(
              milliseconds: (fraction * durationMs).round(),
            );
            try {
              await controller.seek(target);
            } finally {
              // 上一次 seek 结束时如果已经换了曲目、或用户又拖了一次，
              // 就不能把新一轮的预览值清掉（滑块会弹回原位）。
              if (mounted && identical(_interactionToken, token)) {
                setState(_resetDrag);
              }
            }
          }

          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            // 四个回调要么全给、要么全为 null，否则短拖动会停在预览态。
            onHorizontalDragStart: canScrub
                ? (details) {
                    _interactionToken = Object();
                    unawaited(HapticFeedback.selectionClick());
                    preview(details.localPosition);
                  }
                : null,
            onHorizontalDragUpdate: canScrub
                ? (details) => preview(details.localPosition)
                : null,
            onHorizontalDragEnd: canScrub ? (_) => unawaited(commit()) : null,
            onHorizontalDragCancel: canScrub
                ? () => setState(_resetDrag)
                : null,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  left: inset,
                  bottom: widget.bottomInset,
                  child: _Track(
                    key: const ValueKey('progress-rail'),
                    width: trackWidth,
                    height: widget.trackHeight,
                    color: railColor,
                  ),
                ),
                if (shown > 0)
                  Positioned(
                    left: inset,
                    bottom: widget.bottomInset,
                    child: _Track(
                      key: const ValueKey('progress-fill'),
                      width: trackWidth * shown,
                      height: widget.trackHeight,
                      color: fillColor,
                    ),
                  ),
                // 拖动时给一颗小圆点：细线本身看不出"抓着哪儿"。
                if (_dragFraction != null && canScrub)
                  Positioned(
                    left: inset +
                        trackWidth * shown -
                        widget.trackHeight -
                        2,
                    bottom: widget.bottomInset +
                        widget.trackHeight / 2 -
                        (widget.trackHeight + 4) / 2,
                    child: Container(
                      width: widget.trackHeight + 4,
                      height: widget.trackHeight + 4,
                      decoration: BoxDecoration(
                        color: fillColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Track extends StatelessWidget {
  const _Track({
    super.key,
    required this.width,
    required this.height,
    required this.color,
  });

  final double width;
  final double height;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(height / 2),
      ),
    );
  }
}
