import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../theme/app_motion.dart';

/// 歌曲行的统一尺寸。此前 SongRow / 歌单详情 / NAS 库 / 集合页各写一遍，
/// 封面从 44 到 52、行高从 62 到 68 都有，滚动时看起来像两个 App。
const double trackRowCoverSize = 52;
const double trackRowCoverRadius = 10;
const double trackRowMinHeight = 68;
const double trackRowCoverGap = 10;

/// 歌曲行的配色与字号。选中、正在播放、普通三种状态各页面必须一致，
/// 否则同一首歌在不同页面里颜色不一样，用户会以为点错了。
class TrackRowPalette {
  const TrackRowPalette({
    required this.background,
    required this.title,
    required this.subtitle,
  });

  final Color background;
  final Color title;
  final Color subtitle;

  static TrackRowPalette resolve(
    ColorScheme scheme, {
    required bool selected,
    required bool playing,
    double selectedAlpha = 0.56,
    double playingAlpha = 0.2,
  }) {
    if (selected) {
      return TrackRowPalette(
        background: scheme.primaryContainer.withValues(alpha: selectedAlpha),
        title: scheme.onPrimaryContainer,
        subtitle: scheme.onPrimaryContainer.withValues(alpha: 0.8),
      );
    }
    if (playing) {
      return TrackRowPalette(
        background: scheme.primaryContainer.withValues(alpha: playingAlpha),
        title: scheme.primary,
        subtitle: scheme.primary.withValues(alpha: 0.86),
      );
    }
    return TrackRowPalette(
      background: Colors.transparent,
      title: scheme.onSurface,
      subtitle: scheme.onSurfaceVariant,
    );
  }
}

const TextStyle trackRowTitleStyle = TextStyle(
  fontSize: 14,
  fontWeight: FontWeight.w500,
  height: 1.1,
  letterSpacing: 0,
);

const TextStyle trackRowSubtitleStyle = TextStyle(
  fontSize: 11,
  fontWeight: FontWeight.w500,
  height: 1.08,
);

/// 歌曲行骨架：封面 + 标题/副标题 + 尾部动作。
///
/// 只负责排版、配色与点击语义，不含业务逻辑——封面怎么加载、尾部放什么
/// 按钮都由调用方决定。选中态与播放态的背景、字色在这里统一算，
/// 于是「正在播放」在歌曲库、歌单详情、NAS 库里长得一样。
class TrackRow extends StatelessWidget {
  const TrackRow({
    super.key,
    required this.cover,
    required this.title,
    required this.subtitle,
    this.leading,
    this.leadingIndicator,
    this.titleBadge,
    this.subtitleLeading,
    this.subtitleTrailing,
    this.trailing,
    this.playing = false,
    this.selected = false,
    this.selectedAlpha = 0.56,
    this.playingAlpha = 0.2,
    this.background,
    this.onTap,
    this.onLongPress,
    this.semanticHint,
    this.padding = const EdgeInsets.fromLTRB(4, 8, 2, 8),
    this.minHeight = trackRowMinHeight,
    this.titleStyle = trackRowTitleStyle,
    this.subtitleStyle = trackRowSubtitleStyle,
  });

  final Widget cover;
  final String title;
  final String subtitle;

  /// 封面之前的组件（多选圈的另一种摆法）。
  final Widget? leading;

  /// 标题前的「正在播放」指示，通常是 [PlayingEqualizer]。
  final Widget? leadingIndicator;

  /// 标题后的徽章（音质、来源、暂无音源）。
  final Widget? titleBadge;

  /// 副标题前的徽章（音质、来源）。
  final Widget? subtitleLeading;

  /// 副标题尾部的补充信息（时长）。
  final Widget? subtitleTrailing;

  /// 行尾动作区。需要随多选状态切换时，用 [TrackRowTrailingSwitcher] 包一层。
  final Widget? trailing;

  final bool playing;
  final bool selected;
  final double selectedAlpha;
  final double playingAlpha;

  /// 额外状态底色（已下载、下载失败）。选中态优先，不会被它覆盖。
  final Color? background;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final String? semanticHint;
  final EdgeInsetsGeometry padding;
  final double minHeight;
  final TextStyle titleStyle;
  final TextStyle subtitleStyle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = TrackRowPalette.resolve(
      scheme,
      selected: selected,
      playing: playing,
      selectedAlpha: selectedAlpha,
      playingAlpha: playingAlpha,
    );
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final duration = reduceMotion ? Duration.zero : AppMotion.short;
    final resolvedBackground = selected
        ? palette.background
        : (background ?? palette.background);

    return AnimatedContainer(
      duration: duration,
      curve: AppMotion.emphasized,
      constraints: BoxConstraints(minHeight: minHeight),
      color: resolvedBackground,
      child: Material(
        color: Colors.transparent,
        child: Semantics(
          button: true,
          selected: selected,
          hint: semanticHint ?? '轻触播放',
          child: InkWell(
            onTap: onTap,
            onLongPress: onLongPress,
            child: Padding(
              padding: padding,
              child: Row(
                children: [
                  if (leading != null) leading!,
                  cover,
                  const SizedBox(width: trackRowCoverGap),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            if (leadingIndicator != null) ...[
                              leadingIndicator!,
                              const SizedBox(width: 6),
                            ],
                            Expanded(
                              child: Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: titleStyle.copyWith(
                                  color: palette.title,
                                ),
                              ),
                            ),
                            if (titleBadge != null) ...[
                              const SizedBox(width: 6),
                              titleBadge!,
                            ],
                          ],
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            if (subtitleLeading != null) ...[
                              subtitleLeading!,
                              const SizedBox(width: 6),
                            ],
                            Expanded(
                              child: Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: subtitleStyle.copyWith(
                                  color: palette.subtitle,
                                ),
                              ),
                            ),
                            if (subtitleTrailing != null) ...[
                              const SizedBox(width: 5),
                              subtitleTrailing!,
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (trailing != null) ...[
                    const SizedBox(width: 4),
                    trailing!,
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 行尾动作区在多选态与普通态之间切换时的统一动画：
/// 宽度渐变、内容从右侧滑入。原来只有歌曲库写了这段，其他页面是硬切。
class TrackRowTrailingSwitcher extends StatelessWidget {
  const TrackRowTrailingSwitcher({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final duration = reduceMotion ? Duration.zero : AppMotion.medium;
    return AnimatedSize(
      duration: duration,
      curve: AppMotion.emphasized,
      alignment: Alignment.centerRight,
      child: AnimatedSwitcher(
        duration: duration,
        switchInCurve: AppMotion.emphasizedDecelerate,
        switchOutCurve: AppMotion.emphasizedAccelerate,
        transitionBuilder: (child, animation) {
          final offset = Tween<Offset>(
            begin: const Offset(0.18, 0),
            end: Offset.zero,
          ).animate(animation);
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(position: offset, child: child),
          );
        },
        child: child,
      ),
    );
  }
}

/// 多选态的勾选框，尺寸固定 44 以保证行高不跳。
class TrackRowCheckbox extends StatelessWidget {
  const TrackRowCheckbox({
    super.key,
    required this.selected,
    required this.onChanged,
  });

  final bool selected;
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 44,
      child: Center(
        child: Checkbox(
          value: selected,
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          onChanged: onChanged == null ? null : (_) => onChanged!(),
        ),
      ),
    );
  }
}

/// 圆形浅色动作按钮，用于「下一首播放」这类次要操作。
class TrackRowActionButton extends StatelessWidget {
  const TrackRowActionButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final backgroundColor = scheme.surfaceContainerHighest;
    final foregroundColor = scheme.onSurfaceVariant;
    const visualSize = 32.0;

    return SizedBox.square(
      dimension: 44,
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        padding: const EdgeInsets.all(6),
        style: ButtonStyle(
          fixedSize: const WidgetStatePropertyAll(Size.square(44)),
          shape: const WidgetStatePropertyAll(CircleBorder()),
          overlayColor: WidgetStatePropertyAll(
            foregroundColor.withValues(alpha: 0.08),
          ),
        ),
        icon: Container(
          width: visualSize,
          height: visualSize,
          decoration: BoxDecoration(
            color: backgroundColor,
            shape: BoxShape.circle,
          ),
          child: Icon(icon, color: foregroundColor, size: 18),
        ),
      ),
    );
  }
}

/// 「正在播放」三根跳动的竖条。暂停时停在静止的中间高度，不消失——
/// 消失会让人以为这首歌已经不在播放队列里了。
class PlayingEqualizer extends StatefulWidget {
  const PlayingEqualizer({super.key, required this.active});

  final bool active;

  @override
  State<PlayingEqualizer> createState() => _PlayingEqualizerState();
}

class _PlayingEqualizerState extends State<PlayingEqualizer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 920),
  );
  bool _motionDisabled = false;

  @override
  void initState() {
    super.initState();
    _syncAnimation();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motionDisabled = MediaQuery.disableAnimationsOf(context);
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant PlayingEqualizer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) _syncAnimation();
  }

  void _syncAnimation() {
    if (widget.active && !_motionDisabled) {
      if (!_controller.isAnimating) _controller.repeat();
    } else {
      _controller
        ..stop()
        ..value = 0.32;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return ExcludeSemantics(
      child: SizedBox(
        width: 14,
        height: 16,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final phase = _controller.value * math.pi * 2;
            final heights = _motionDisabled
                ? const [7.0, 13.0, 9.0]
                : [
                    6 + 5 * (0.5 + 0.5 * math.sin(phase)),
                    7 + 7 * (0.5 + 0.5 * math.sin(phase + 2.1)),
                    5 + 6 * (0.5 + 0.5 * math.sin(phase + 4.2)),
                  ];
            return Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final height in heights)
                  Container(
                    width: 2.6,
                    height: height,
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
