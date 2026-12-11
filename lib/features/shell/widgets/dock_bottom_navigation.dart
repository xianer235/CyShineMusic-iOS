import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ui/liquid_glass.dart';
import '../../../core/ui/marquee_text.dart';
import '../../../theme/app_motion.dart';
import '../../player/active_lyric_line.dart';
import '../../player/player_controller.dart';
import '../../player/widgets/spinning_cover_art.dart';
import '../player_pull_scope.dart';
import '../player_transition.dart';
import '../shell_navigation.dart';
import '../shell_route_utils.dart';
import 'mini_player_progress.dart';
import 'toolbar_action.dart';
import 'toolbar_metrics.dart';

/// 底部 Dock：播放条在上、菜单在下；内容向下滚动时播放条缩进菜单那一行。
///
/// 参照 iOS 26 的 Apple Music：标签栏浮在内容上方，浏览时收成一行，往上滚再
/// 展开。区别是我们没有系统级 tab bar，所以两条胶囊都由这里画。
///
/// 为什么放弃原来的「左右滑动切换播放/菜单」：两件事挤在同一个位置，切过去
/// 就看不到另一件，得来回划；而播放状态本来就该一直看得见。
const double dockGap = 8;
const double dockPlayerExpandedHeight = 58;
const double dockHorizontalInset = 14;

double dockNavigationHeight(BuildContext context) => toolbarHeightFor(context);

/// 内容需要在底部留出的高度：只按「收起后的菜单行」算。
/// 展开的播放条是浮在内容上方的，跟 Apple Music 一样不占列表空间。
double dockContentExtent(BuildContext context) =>
    dockNavigationHeight(context) +
    math.max(MediaQuery.paddingOf(context).bottom, 10);

/// 展开时整块底栏的总高度，用于滚动位移量的换算。
double dockExpandedExtent(BuildContext context) =>
    dockContentExtent(context) + dockPlayerExpandedHeight + dockGap;

class DockBottomNavigation extends ConsumerWidget {
  const DockBottomNavigation({
    super.key,
    required this.location,
    required this.routeLocation,
    required this.showPlayer,
    required this.visible,
    required this.reveal,
    this.isPlayer = false,
  });

  final String location;
  final String routeLocation;
  final bool showPlayer;
  final bool visible;

  /// 1 = 完全展开（播放条在菜单上方），0 = 完全并入菜单行。
  final Animation<double> reveal;
  final bool isPlayer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final transition = PlayerTransitionScope.maybeOf(context);
    final fadeByPull = transition == null
        ? const AlwaysStoppedAnimation<double>(1)
        : ReverseAnimation(
            transition.progress.drive(const PlayerPhase(0, 0.2)),
          );

    return ExcludeSemantics(
      excluding: !visible,
      child: IgnorePointer(
        ignoring: !visible,
        child: AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: AppMotion.short,
          child: FadeTransition(
            opacity: fadeByPull,
            child: AnimatedBuilder(
              animation: reveal,
              builder: (context, _) => _DockBody(
                location: location,
                routeLocation: routeLocation,
                routeForPlayer: routeLocation,
                showPlayer: showPlayer,
                reveal: reveal.value.clamp(0.0, 1.0).toDouble(),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DockBody extends StatelessWidget {
  const _DockBody({
    required this.location,
    required this.routeLocation,
    required this.routeForPlayer,
    required this.showPlayer,
    required this.reveal,
  });

  final String location;
  final String routeLocation;
  final String routeForPlayer;
  final bool showPlayer;

  /// 1 = 展开，0 = 并入。
  final double reveal;

  @override
  Widget build(BuildContext context) {
    final viewport = MediaQuery.sizeOf(context);
    final tabHeight = dockNavigationHeight(context);

    // 缓入缓出，避免滚动时两条胶囊的尺寸线性变化得像机械缩放。
    final t = Curves.easeOutCubic.transform((1 - reveal).clamp(0.0, 1.0));

    final bottomInset = math
        .max(MediaQuery.paddingOf(context).bottom, 10.0)
        .toDouble();
    final maxWidth = math
        .min(viewport.width - dockHorizontalInset * 2, 460.0)
        .toDouble();
    // 收起后两条胶囊**并排**：播放条在左、菜单在右，中间留一个 dockGap。
    // 以前是菜单占满整行、播放条压在上面，玻璃互相叠着，看起来像画歪了。
    final mergedPlayerWidth = (maxWidth * 0.42).clamp(128.0, 156.0).toDouble();
    final playerWidth = showPlayer
        ? _lerpDouble(maxWidth, mergedPlayerWidth, t)
        : maxWidth;
    // 收起后与菜单胶囊同高，两条底部对齐 —— 高度不同会显得播放条「飘」着。
    final playerHeight = _lerpDouble(dockPlayerExpandedHeight, tabHeight, t);
    final tabWidth = showPlayer
        ? _lerpDouble(maxWidth, maxWidth - mergedPlayerWidth - dockGap, t)
        : maxWidth;
    // 播放条 + 间距 + 菜单行的内容高度（不含底部安全区）。
    final contentHeight = showPlayer
        ? _lerpDouble(
            dockPlayerExpandedHeight + dockGap + tabHeight,
            tabHeight,
            t,
          )
        : tabHeight;

    return SizedBox(
      // 一定要把底部安全区算进盒子高度：播放条和菜单行都是相对盒子底边
      // 定位的，盒子少算这一截，它们就会画到盒子外面。露在盒子外的像素
      // 照样能看见，但收不到触摸——点上去会穿到下面的列表（表现为「播放条
      // 点不动、菜单图标点不准、还误触了后面的内容」）。
      height: contentHeight + bottomInset,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          dockHorizontalInset,
          0,
          dockHorizontalInset,
          bottomInset,
        ),
        child: _DockPullSurface(
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // 菜单行永远贴底；收起时让出左侧，与播放条并排。
              Positioned(
                right: 0,
                bottom: 0,
                width: tabWidth,
                height: tabHeight,
                child: _DockTabBar(
                  location: location,
                  routeLocation: routeLocation,
                  height: tabHeight,
                  width: tabWidth,
                ),
              ),
              if (showPlayer)
                Positioned(
                  left: 0,
                  bottom: _lerpDouble(tabHeight + dockGap, 0, t),
                  width: playerWidth,
                  height: playerHeight,
                  child: _DockPlayerStrip(
                    routeLocation: routeForPlayer,
                    width: playerWidth,
                    height: playerHeight,
                    merged: t,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 从底栏往上拖打开播放页、往下拖关回去。换成 Dock 之后这条手势必须显式
/// 接上——原来它藏在那套左右滑动的翻页组件里，跟着一起被删掉了。
class _DockPullSurface extends StatelessWidget {
  const _DockPullSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final pull = PlayerPullScope.maybeOf(context);
    if (pull == null) return child;
    return Listener(
      // 指针一按下就预热播放层，等拖动越过阈值时它已经挂好、可以直接渲染。
      onPointerDown: (_) => pull.onWarm(),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onVerticalDragStart: (_) => pull.onStart(),
        onVerticalDragUpdate: (details) => pull.onUpdate(details.delta.dy),
        onVerticalDragEnd: (details) =>
            pull.onEnd(details.velocity.pixelsPerSecond.dy),
        onVerticalDragCancel: pull.onCancel,
        child: child,
      ),
    );
  }
}

double _lerpDouble(double a, double b, double t) => a + (b - a) * t;

/// 菜单行：三个入口 + 滑动指示块。
class _DockTabBar extends ConsumerWidget {
  const _DockTabBar({
    required this.location,
    required this.routeLocation,
    required this.height,
    required this.width,
  });

  final String location;
  final String routeLocation;
  final double height;
  final double width;

  int _indexFor(String loc) => switch (shellSectionFor(loc)) {
    ShellSection.library => 1,
    ShellSection.playlists => 2,
    ShellSection.settings => 3,
    // 播放页没有独立 tab，高亮沿用「发现」；胶囊在播放页本来就淡出了。
    _ => 0,
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final selectedIndex = _indexFor(location);
    const actionCount = 4;

    return Center(
      child: SizedBox(
        width: width,
        height: height,
        child: LiquidGlassSurface(
          borderRadius: BorderRadius.circular(999),
          fallbackColor: solidCapsuleColor(scheme),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final actionWidth = constraints.maxWidth / actionCount;
                final actionHeight = constraints.maxHeight - 8;
                return Stack(
                  alignment: Alignment.centerLeft,
                  clipBehavior: Clip.none,
                  children: [
                    AnimatedPositioned(
                      left: selectedIndex * actionWidth,
                      top: (constraints.maxHeight - actionHeight) / 2,
                      duration: AppMotion.medium,
                      curve: AppMotion.emphasized,
                      child: ToolbarSlidingIndicator(
                        width: actionWidth,
                        height: actionHeight,
                      ),
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: ToolbarAction(
                            tooltip: '发现',
                            label: '发现',
                            icon: Icons.explore_rounded,
                            selected: selectedIndex == 0,
                            width: actionWidth,
                            height: actionHeight,
                            onPressed: () => navigateToShellTab(
                              context,
                              ref,
                              location,
                              routeLocation,
                              '/',
                            ),
                          ),
                        ),
                        Expanded(
                          child: ToolbarAction(
                            tooltip: '音乐库',
                            label: '音乐库',
                            icon: Icons.library_music_rounded,
                            selected: selectedIndex == 1,
                            width: actionWidth,
                            height: actionHeight,
                            onPressed: () => navigateToShellTab(
                              context,
                              ref,
                              location,
                              routeLocation,
                              '/songs',
                            ),
                          ),
                        ),
                        Expanded(
                          child: ToolbarAction(
                            tooltip: '歌单',
                            label: '歌单',
                            icon: Icons.queue_music_rounded,
                            selected: selectedIndex == 2,
                            width: actionWidth,
                            height: actionHeight,
                            onPressed: () => navigateToShellTab(
                              context,
                              ref,
                              location,
                              routeLocation,
                              '/playlists',
                            ),
                          ),
                        ),
                        Expanded(
                          child: ToolbarAction(
                            tooltip: '设置',
                            label: '设置',
                            icon: Icons.tune_rounded,
                            selected: selectedIndex == 3,
                            width: actionWidth,
                            height: actionHeight,
                            onPressed: () => navigateToShellTab(
                              context,
                              ref,
                              location,
                              routeLocation,
                              '/settings',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// 播放条上的那一行歌词。
///
/// 三件事都靠歌词自带的时间码：
/// - **换句淡入**：硬切会让一行字突然跳出来，淡入 150ms 才不会显得闪；
/// - **按句长定速**：一句两秒四十个字，还按平时那点速度慢慢挪，歌都唱完了
///   字还没走完；这里把这一句的时长当作滚动预算交给 [MarqueeText]；
/// - **唱完压暗**：尾奏、间奏里这一句已经不唱了，压到 45% 表示「过去了」，
///   而不是继续亮着让人以为还在唱。
class _DockLyricRow extends StatelessWidget {
  const _DockLyricRow({required this.line});

  final DockLyricLine line;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedOpacity(
      opacity: line.ended ? 0.45 : 1,
      duration: AppMotion.short,
      curve: Curves.easeOut,
      child: TweenAnimationBuilder<double>(
        key: ValueKey(line.text),
        tween: Tween<double>(begin: 0, end: 1),
        duration: AppMotion.short,
        curve: Curves.easeOut,
        builder: (context, value, child) =>
            Opacity(opacity: value, child: child),
        child: MarqueeText(
          key: const ValueKey('dock-lyric-line'),
          text: line.text,
          velocity: 26,
          deadline: line.lineMs > 0
              ? Duration(milliseconds: line.lineMs)
              : null,
          style: TextStyle(
            color: scheme.primary.withValues(alpha: 0.92),
            fontSize: 10.5,
            fontWeight: FontWeight.w500,
            height: 1.2,
          ),
        ),
      ),
    );
  }
}

/// 播放条：展开时信息完整并带上一首/下一首，并入后只剩封面、单行标题和播放键。
/// 底部一条进度线始终在，这样收起时也能看出播到哪儿。
class _DockPlayerStrip extends ConsumerStatefulWidget {
  const _DockPlayerStrip({
    required this.routeLocation,
    required this.width,
    required this.height,
    required this.merged,
  });

  final String routeLocation;
  final double width;
  final double height;
  final double merged;

  @override
  ConsumerState<_DockPlayerStrip> createState() => _DockPlayerStripState();
}

class _DockPlayerStripState extends ConsumerState<_DockPlayerStrip> {
  static const double _swipeCommit = 42;

  double _drag = 0;

  void _endDrag(DragEndDetails details) {
    final velocity = details.velocity.pixelsPerSecond.dx;
    final delta = _drag;
    _drag = 0;
    final direction = delta.abs() > velocity.abs() ? delta : velocity;
    if (direction.abs() < _swipeCommit) {
      setState(() {});
      return;
    }
    final controller = ref.read(playerControllerProvider.notifier);
    final state = ref.read(playerControllerProvider);
    if (state.loading) {
      setState(() {});
      return;
    }
    if (direction < 0) {
      if (state.canPlayNext) controller.playNext();
    } else if (state.canPlayPrevious) {
      controller.playPrevious();
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final vm = ref.watch(
      playerControllerProvider.select(
        (s) => (
          track: s.track,
          playing: s.playing,
          loading: s.loading,
          buffering: s.buffering,
          ended: s.processingState == PlayerProcessingState.completed,
          canPrev: s.canPlayPrevious,
          canNext: s.canPlayNext,
        ),
      ),
    );
    final controller = ref.read(playerControllerProvider.notifier);
    final merge = widget.merged.clamp(0.0, 1.0);
    final compactOnly = Curves.easeIn.transform(
      ((merge - 0.35) / 0.4).clamp(0.0, 1.0),
    );
    final coverSize = _lerpDouble(40, 26, merge);
    final playSize = _lerpDouble(34, 30, merge);

    final leading = SizedBox.square(
      dimension: coverSize,
      child: Center(
        child: PlayerCoverAnchor(
          expanded: false,
          child: SizedBox.square(
            dimension: coverSize,
            child: vm.track == null
                ? DecoratedBox(
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(coverSize * 0.26),
                    ),
                    child: Icon(
                      Icons.album_rounded,
                      size: coverSize * 0.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  )
                : SpinningCoverArt(
                    track: vm.track!,
                    size: coverSize,
                    placeholder: ColoredBox(
                      color: scheme.surfaceContainerHighest,
                    ),
                  ),
          ),
        ),
      ),
    );

    final title = vm.track?.title ?? '暂无播放';
    final artist = vm.track?.artist.trim() ?? '';
    final lyric = ref.watch(dockLyricLineProvider);
    // 歌词只在**完全展开**时出现：展开↔收起的过渡里胶囊高度正在往 44 收，
    // 多一行就会挤成溢出。收起成胶囊后按用户要求不显示歌词。
    final showLyricLine = lyric != null && merge < 0.05;

    Widget labels({required bool showArtist}) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: vm.track == null
                ? scheme.onSurfaceVariant.withValues(alpha: 0.72)
                : scheme.onSurface,
            fontSize: showArtist ? 13.5 : 13,
            fontWeight: FontWeight.w600,
            height: 1.2,
          ),
        ),
        if (showArtist && artist.isNotEmpty) ...[
          const SizedBox(height: 1),
          Text(
            artist,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: scheme.onSurfaceVariant,
              fontSize: 10.5,
              fontWeight: FontWeight.w500,
              height: 1.2,
            ),
          ),
        ],
        // 一行歌词，随当前播放位置换句。放不下就横向滚动——歌词常常比
        // 「标题 + 歌手」那一列的宽度长，省略号会把后半句直接吃掉。
        // 滚动节奏按这一句自己的时长算，换句时淡入（见 _DockLyricRow）。
        if (showArtist && showLyricLine) ...[
          const SizedBox(height: 1),
          _DockLyricRow(line: lyric),
        ],
      ],
    );

    final canControl = vm.track != null && !vm.loading;
    final playButton = _DockIconButton(
      tooltip: vm.ended ? '重播' : (vm.playing ? '暂停' : '播放'),
      size: playSize,
      onPressed: canControl
          ? (vm.ended ? controller.replay : controller.toggle)
          : null,
      child: vm.loading || vm.buffering
          ? SizedBox.square(
              dimension: 15,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: scheme.onSurfaceVariant,
              ),
            )
          : Icon(
              vm.ended
                  ? Icons.replay_rounded
                  : vm.playing
                  ? Icons.pause_rounded
                  : Icons.play_arrow_rounded,
              size: playSize * 0.72,
              color: scheme.onSurfaceVariant.withValues(
                alpha: canControl ? 1 : 0.35,
              ),
            ),
    );

    // 进度条只在**完全展开**时可拖。收起后胶囊只剩 42% 宽、又贴着菜单行，
    // 底部 16pt 的拖动热区正好落在拇指去点菜单的必经位置，擦一下就会把歌
    // 跳走。收起态保留轻点（打开播放页）与左右滑（切歌），只关掉最不该误
    // 触的拖进度；用 0.2 而不是 0，避免滚动刚开始的抖动反复开关手势。
    final scrubProgress = widget.merged < 0.2;

    // 播放页展开/收起时，那一层圆角表面要「从这条胶囊长出来、再收回这条
    // 胶囊」。转场靠 PlayerTransition.surfaceKey 找起点/终点矩形，以前只有
    // 悬浮播放条（native / dualCapsule 两模式）挂了它，Dock 模式没有，于是
    // 退化成 PlayerTransition.sourceSurface 里那个兜底矩形——位置正好压在
    // 菜单行上，收起动画看起来就是在和 tab 打架。这里把锚点挂到真身。
    final transition = PlayerTransitionScope.maybeOf(context);
    return Tooltip(
      message: '打开播放页',
      child: GestureDetector(
        key: const ValueKey('dock-player-strip'),
        behavior: HitTestBehavior.opaque,
        onTap: () => navigateShellTo(context, widget.routeLocation, '/player'),
        onHorizontalDragUpdate: (details) {
          _drag += details.delta.dx;
        },
        onHorizontalDragEnd: _endDrag,
        onHorizontalDragCancel: () => setState(() => _drag = 0),
        child: RepaintBoundary(
          key: transition?.surfaceKey,
          child: LiquidGlassSurface(
            borderRadius: BorderRadius.circular(999),
            fallbackColor: solidCapsuleColor(scheme),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 8, 3),
              child: Stack(
                children: [
                  // 顶部留出进度条的高度，内容区不压线。
                  Positioned.fill(
                    bottom: 6,
                    child: Row(
                      children: [
                        leading,
                        const SizedBox(width: 9),
                        Expanded(
                          child: Stack(
                            alignment: Alignment.centerLeft,
                            children: [
                              // 展开态：标题 + 歌手 + 上一首/下一首。
                              //
                              // 这两层是叠在同一个 Stack 里交叉淡入的，而
                              // Opacity 只改绘制、不改命中测试：收起后这一层
                              // 虽然看不见，「下一首」按钮仍占着最右那一格，
                              // 正好压在收起态的播放键上面——点下去就变成
                              // 播放/暂停。谁淡出谁交出点击，别让透明控件
                              // 继续抢手势。
                              IgnorePointer(
                                key: const ValueKey('dock-controls-expanded'),
                                ignoring: compactOnly >= 0.5,
                                child: Opacity(
                                  opacity: 1 - compactOnly,
                                  child: Row(
                                    children: [
                                      Expanded(child: labels(showArtist: true)),
                                      _DockIconButton(
                                        tooltip: '上一首',
                                        size: 32,
                                        onPressed: canControl && vm.canPrev
                                            ? controller.playPrevious
                                            : null,
                                        child: Icon(
                                          Icons.skip_previous_rounded,
                                          size: 23,
                                          color: scheme.onSurfaceVariant
                                              .withValues(
                                                alpha: canControl && vm.canPrev
                                                    ? 1
                                                    : 0.35,
                                              ),
                                        ),
                                      ),
                                      playButton,
                                      _DockIconButton(
                                        tooltip: '下一首',
                                        size: 32,
                                        onPressed: canControl && vm.canNext
                                            ? controller.playNext
                                            : null,
                                        child: Icon(
                                          Icons.skip_next_rounded,
                                          size: 23,
                                          color: scheme.onSurfaceVariant
                                              .withValues(
                                                alpha: canControl && vm.canNext
                                                    ? 1
                                                    : 0.35,
                                              ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              // 并入态：单行标题 + 播放键。
                              IgnorePointer(
                                key: const ValueKey('dock-controls-compact'),
                                ignoring: compactOnly < 0.5,
                                child: Opacity(
                                  opacity: compactOnly,
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: labels(showArtist: false),
                                      ),
                                      playButton,
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  // 进度条左右内缩一段：贴着胶囊底边画会被圆角裁掉两端，
                  // 看起来像"没有进度条"。
                  //
                  // 16pt 高的是**热区**，看得见的线仍然只有 3pt（见
                  // MiniPlayerProgressBar）：细线手指按不准，但热区不能画出来。
                  // 这里只注册横向拖动，点播放条其它位置仍然是打开播放页。
                  Positioned(
                    left: 4,
                    right: 4,
                    bottom: 0,
                    height: 16,
                    child: MiniPlayerProgressBar(
                      key: const ValueKey('dock-progress'),
                      bottomInset: 2,
                      horizontalInset: 8,
                      scrubEnabled: scrubProgress,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 底部进度线改由 [MiniPlayerProgressBar] 承担：视觉上仍是同一条细线，
/// 但多了「左右拖动跳转」的能力（见那个文件头部的说明）。
class _DockIconButton extends StatelessWidget {
  const _DockIconButton({
    required this.tooltip,
    required this.size,
    required this.onPressed,
    required this.child,
  });

  final String tooltip;
  final double size;
  final VoidCallback? onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      padding: EdgeInsets.zero,
      constraints: BoxConstraints.tightFor(width: size, height: size),
      icon: child,
    );
  }
}
