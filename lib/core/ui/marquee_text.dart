import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 单行文字，放不下时自动横向滚动（跑马灯）。
///
/// 只做「一行、超宽才滚、换文字回起点」这一种行为，所以没引第三方包：
/// 引包要先读它的节奏和生命周期，还得处理它的默认行为，不如自己控制。
///
/// 节奏：
/// - 放得下就完全静止，和普通 Text 一样（**不滚动**，避免整页都在动）；
/// - 放不下就匀速左移，走完一段停 [pause]，然后无缝接上第二份文本 ——
///   终点画面和起点画面一致，循环那一下看不出来；
/// - [text] 变化（换到下一句歌词）时立刻停住、回到起点重新判断长短。
class MarqueeText extends StatefulWidget {
  const MarqueeText({
    super.key,
    required this.text,
    required this.style,
    this.velocity = 32,
    this.gap = 56,
    this.pause = const Duration(milliseconds: 1400),
    this.deadline,
  });

  final String text;
  final TextStyle style;

  /// 每秒移动多少逻辑像素。太快看不清，太慢像卡住。
  final double velocity;

  /// 两遍文本之间的空隙。
  final double gap;

  /// 每滚完一段，在终点停多久再回到起点。
  final Duration pause;

  /// 这一轮最多用多久滚完（可选）。
  ///
  /// 给歌词用时传「这一句唱多久」：句子长、时间短就自动加快，
  /// 保证字在唱完之前走完；时间够就按 [velocity] 慢慢滚，不会突然加速。
  /// deadline 不满一个来回时，停顿也会相应压缩。
  final Duration? deadline;

  @override
  State<MarqueeText> createState() => _MarqueeTextState();
}

class _MarqueeTextState extends State<MarqueeText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  );

  double _distance = 0;

  /// 移动占整轮时长的比例；剩下的是终点停顿，所以这一轮看着是「走完停一下」。
  double _travelFraction = 1;

  /// 下一帧要启动动画（build 里直接 repeat 会在构建期触发重建）。
  bool _startScheduled = false;

  @override
  void didUpdateWidget(covariant MarqueeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        oldWidget.style != widget.style ||
        oldWidget.gap != widget.gap ||
        oldWidget.velocity != widget.velocity ||
        oldWidget.deadline != widget.deadline) {
      _controller.stop();
      _controller.value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  TextPainter _measure(BuildContext context) {
    return TextPainter(
      text: TextSpan(text: widget.text, style: widget.style),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
  }

  void _syncAnimation({required double textWidth, required bool overflow}) {
    if (!overflow) {
      if (_controller.isAnimating) {
        _controller.stop();
        _controller.value = 0;
      }
      return;
    }
    final distance = textWidth + widget.gap;
    var travelMs = (distance / widget.velocity * 1000).round().clamp(
      800,
      90000,
    );
    var pauseMs = widget.pause.inMilliseconds;
    final budget = widget.deadline?.inMilliseconds;
    if (budget != null && budget > 0) {
      // 按「这一句唱多久」反推节奏：留一成余量给换句的瞬间，剩下全给滚动，
      // 还富余才停顿。就这样也不会滚得比平时更慢 —— 时间多就照原速。
      final available = (budget * 0.9).round();
      if (travelMs + pauseMs > available) {
        if (travelMs > available) {
          travelMs = math.max(500, available);
          pauseMs = 0;
        } else {
          pauseMs = math.max(0, available - travelMs);
        }
      }
    }
    final totalMs = math.max(1, travelMs + pauseMs);
    _distance = distance;
    _travelFraction = travelMs / totalMs;
    if (_controller.duration?.inMilliseconds != totalMs) {
      _controller.duration = Duration(milliseconds: totalMs);
    }
    if (!_controller.isAnimating) {
      _startScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_startScheduled || _controller.isAnimating) return;
        _startScheduled = false;
        _controller.repeat();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = _measure(context);
        final overflow = painter.width > constraints.maxWidth + 0.5;
        _syncAnimation(textWidth: painter.width, overflow: overflow);

        if (!overflow) {
          return Text(
            widget.text,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: widget.style,
          );
        }

        // 两份文本头尾相接：移动 (宽 + 空隙) 后，第二份正好落在第一份的起点，
        // 所以循环回到 0 的那一帧两幅画面是重合的。
        final row = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.text,
              maxLines: 1,
              softWrap: false,
              style: widget.style,
            ),
            SizedBox(width: widget.gap),
            // 第二份只负责接缝，读屏不该读两遍。
            ExcludeSemantics(
              child: Text(
                widget.text,
                maxLines: 1,
                softWrap: false,
                style: widget.style,
              ),
            ),
          ],
        );

        // 高度必须定死：Column 里高度无约束时 OverflowBox 会往外撑。
        return SizedBox(
          height: painter.height,
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.centerLeft,
              maxWidth: double.infinity,
              child: AnimatedBuilder(
                animation: _controller,
                builder: (context, child) {
                  final t = (_controller.value / _travelFraction).clamp(
                    0.0,
                    1.0,
                  );
                  return Transform.translate(
                    offset: Offset(-t * _distance, 0),
                    child: child,
                  );
                },
                child: row,
              ),
            ),
          ),
        );
      },
    );
  }
}
