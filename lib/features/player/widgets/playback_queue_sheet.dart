import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../../core/services/tagger.dart';
import '../../../core/ui/app_toast.dart';
import '../../../core/ui/cover_image_source.dart';
import '../../../theme/app_motion.dart';
import '../player_controller.dart';
import '../queue_item.dart';
import 'player_palette.dart';

const _queueEntryHeight = 66.0;
const _queueEntrySpacing = 6.0;
const _queueItemExtent = _queueEntryHeight + _queueEntrySpacing;
const _queueListTopPadding = 12.0;

class PlaybackQueueButton extends StatelessWidget {
  const PlaybackQueueButton({
    super.key,
    this.color,
    required this.count,
    required this.enabled,
    required this.onPressed,
  });

  final int count;
  final Color? color;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final color = enabled
        ? (this.color ?? playerInk(context))
        : playerMuted(context);
    return IconButton(
      tooltip: count > 0 ? '播放列表，共 $count 首' : '播放列表',
      onPressed: enabled ? onPressed : null,
      style: IconButton.styleFrom(fixedSize: const Size.square(48)),
      icon: ExcludeSemantics(
        child: SizedBox.square(
          dimension: 30,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Align(
                alignment: Alignment.center,
                child: Icon(Icons.queue_music_rounded, color: color, size: 27),
              ),
              if (enabled && count > 0)
                Positioned(
                  top: -3,
                  right: -4,
                  child: Container(
                    constraints: const BoxConstraints(
                      minWidth: 16,
                      minHeight: 16,
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: playerSurface(context).withValues(alpha: 0.92),
                        width: 1.5,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      count > 99 ? '99+' : '$count',
                      style: TextStyle(
                        color: playerSurface(context),
                        fontSize: 8.5,
                        fontWeight: FontWeight.w600,
                        height: 1,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> showPlaybackQueueSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    showDragHandle: false,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.32),
    builder: (_) => const _PlaybackQueueSheet(),
  );
}

/// 「清空」是不可撤销的，所以先确认。文案直接说明保留了什么：
/// 用户点清空通常只是不想继续往下播，正在听的这首不该跟着消失。
Future<void> _confirmClearQueue(
  BuildContext context,
  WidgetRef ref, {
  required int remaining,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('清空播放列表'),
      content: Text('清空后队列里只剩当前播放的歌曲，其余 $remaining 首会被移除。'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('清空'),
        ),
      ],
    ),
  );
  if (confirmed != true) return;
  ref.read(playerControllerProvider.notifier).clearPlaybackQueue();
}

class _PlaybackQueueSheet extends ConsumerWidget {
  const _PlaybackQueueSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final vm = ref.watch(
      playerControllerProvider.select(
        (state) => (
          queue: state.queue,
          queueIndex: state.queueIndex,
          track: state.track,
          playing: state.playing,
          mode: state.playbackMode,
        ),
      ),
    );
    final count = vm.queue.isNotEmpty
        ? vm.queue.length
        : (vm.track == null ? 0 : 1);
    final hasCurrent = vm.queueIndex >= 0 && vm.queueIndex < vm.queue.length;
    // 只剩当前这一首时"清空"没有意义，直接禁用而不是弹一个什么都改不了的确认框。
    final canClearQueue =
        vm.queue.isNotEmpty && vm.queue.length > (hasCurrent ? 1 : 0);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final sheetColor = Color.alphaBlend(
      (dark ? Colors.black : Colors.white).withValues(alpha: 0.32),
      playerSurface(context),
    );

    return FractionallySizedBox(
      heightFactor: 0.72,
      child: Material(
        color: sheetColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
        clipBehavior: Clip.antiAlias,
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: playerInk(context).withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 16, 14, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '播放列表',
                            style: TextStyle(
                              color: playerInk(context),
                              fontSize: 22,
                              fontWeight: FontWeight.w600,
                              height: 1.1,
                              letterSpacing: -0.2,
                            ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            '$count 首 · ${vm.mode.label}',
                            style: TextStyle(
                              color: playerMuted(context),
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                    TextButton(
                      onPressed: canClearQueue
                          ? () => _confirmClearQueue(
                              context,
                              ref,
                              remaining: vm.queue.length - (hasCurrent ? 1 : 0),
                            )
                          : null,
                      style: TextButton.styleFrom(
                        foregroundColor: playerMuted(context),
                        disabledForegroundColor: playerMuted(
                          context,
                        ).withValues(alpha: 0.4),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        minimumSize: const Size(0, 40),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text(
                        '清空',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭播放列表',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                      color: playerInk(context),
                    ),
                  ],
                ),
              ),
              Divider(
                height: 1,
                color: playerInk(context).withValues(alpha: 0.08),
              ),
              Expanded(
                child: vm.queue.isNotEmpty
                    ? _PlaybackQueueList(
                        queue: vm.queue,
                        queueIndex: vm.queueIndex,
                        track: vm.track,
                        playing: vm.playing,
                        onSelect: (index) => ref
                            .read(playerControllerProvider.notifier)
                            .playQueueItem(index),
                        onReorder: (from, to) => ref
                            .read(playerControllerProvider.notifier)
                            .moveQueueItem(from, to),
                        onRemove: (index) => ref
                            .read(playerControllerProvider.notifier)
                            .removeQueueItemAt(index),
                        onEnqueueNext: (item) => ref
                            .read(playerControllerProvider.notifier)
                            .enqueueNextItem(item),
                      )
                    : vm.track == null
                    ? const _PlaybackQueueEmpty()
                    : ListView(
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
                        children: [
                          _PlaybackQueueCurrentTrackTile(
                            track: vm.track!,
                            playing: vm.playing,
                          ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PlaybackQueueList extends StatefulWidget {
  const _PlaybackQueueList({
    required this.queue,
    required this.queueIndex,
    required this.track,
    required this.playing,
    required this.onSelect,
    required this.onReorder,
    required this.onRemove,
    required this.onEnqueueNext,
  });

  final List<QueueItem> queue;
  final int queueIndex;
  final PlayerTrack? track;
  final bool playing;
  final ValueChanged<int> onSelect;
  final void Function(int from, int to) onReorder;
  final ValueChanged<int> onRemove;
  final ValueChanged<QueueItem> onEnqueueNext;

  @override
  State<_PlaybackQueueList> createState() => _PlaybackQueueListState();
}

class _PlaybackQueueListState extends State<_PlaybackQueueList> {
  ScrollController? _scrollController;

  @override
  void dispose() {
    _scrollController?.dispose();
    super.dispose();
  }

  double _initialScrollOffset(double viewportHeight) {
    final currentIndex =
        widget.queueIndex >= 0 && widget.queueIndex < widget.queue.length
        ? widget.queueIndex
        : 0;
    final currentItemCenter =
        _queueListTopPadding +
        currentIndex * _queueItemExtent +
        _queueEntryHeight / 2;
    return math.max(0, currentItemCenter - viewportHeight / 2);
  }

  /// 同一首歌允许在队列里出现多次，所以重排用的 key 不能用 id 单独标识，
  /// 要带上"这是第几次出现"。否则两行同 id 的项会被 ReorderableListView
  /// 当成同一个，拖完互相顶掉。
  String _stableKey(int index) {
    final id = widget.queue[index].id;
    var occurrence = 0;
    for (var cursor = 0; cursor < index; cursor++) {
      if (widget.queue[cursor].id == id) occurrence++;
    }
    return '$id#$occurrence';
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _scrollController ??= ScrollController(
          initialScrollOffset: _initialScrollOffset(constraints.maxHeight),
        );
        return SlidableAutoCloseBehavior(
          child: ReorderableListView.builder(
            key: const ValueKey('playback-queue-list'),
            scrollController: _scrollController,
            padding: const EdgeInsets.fromLTRB(
              14,
              _queueListTopPadding,
              14,
              18,
            ),
            itemCount: widget.queue.length,
            itemExtent: _queueItemExtent,
            // 只有一项时没有可交换的对象，也别给用户"能拖"的假象。
            buildDefaultDragHandles: widget.queue.length > 1,
            // onReorderItem 的 newIndex 已经是"移除旧位置之后"的坐标，与
            // moveQueueItem 的约定一致，不需要再手工归一化。
            onReorderItem: widget.onReorder,
            itemBuilder: (context, index) => _buildEntry(context, index),
          ),
        );
      },
    );
  }

  Widget _buildEntry(BuildContext context, int index) {
    final item = widget.queue[index];
    final active = index == widget.queueIndex;
    final scheme = Theme.of(context).colorScheme;
    final stableKey = _stableKey(index);
    return KeyedSubtree(
      key: ValueKey('playback-queue-row-$stableKey'),
      child: Padding(
        padding: const EdgeInsets.only(bottom: _queueEntrySpacing),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: Slidable(
            key: ValueKey('playback-queue-slide-$stableKey'),
            groupTag: 'playback-queue',
            endActionPane: ActionPane(
              motion: const BehindMotion(),
              extentRatio: 0.28,
              children: [
                SlidableAction(
                  onPressed: (actionContext) {
                    if (active) {
                      // 当前项不能删，入口保持可见但明显置灰，点按只给提示。
                      showAppToast(
                        context,
                        '正在播放的歌曲不能从队列移除',
                        type: AppToastType.warning,
                      );
                      return;
                    }
                    // 先收起滑动面板再删：这一行马上就没了，半开的动作页
                    // 会让相邻行继承到"已展开"的视觉状态。
                    Slidable.of(actionContext)?.close();
                    widget.onRemove(index);
                  },
                  backgroundColor: active
                      ? playerInk(context).withValues(alpha: 0.10)
                      : scheme.error,
                  foregroundColor: active
                      ? playerMuted(context)
                      : scheme.onError,
                  icon: Icons.delete_outline_rounded,
                  label: '移除',
                ),
              ],
            ),
            child: _PlaybackQueueEntryTile(
              // 按位置命名的 key 保留：播放页测试用它定位"当前曲那一行"。
              key: ValueKey('playback-queue-entry-$index'),
              item: item,
              active: active,
              playing: active && widget.playing,
              currentTrack: active ? widget.track : null,
              canRemove: !active,
              onTap: () => widget.onSelect(index),
              onEnqueueNext: () => widget.onEnqueueNext(item),
              onRemove: () => widget.onRemove(index),
            ),
          ),
        ),
      ),
    );
  }
}

class _PlaybackQueueEntryTile extends StatelessWidget {
  const _PlaybackQueueEntryTile({
    super.key,
    required this.item,
    required this.active,
    required this.playing,
    required this.currentTrack,
    required this.canRemove,
    required this.onTap,
    required this.onEnqueueNext,
    required this.onRemove,
  });

  final QueueItem item;
  final bool active;
  final bool playing;
  final PlayerTrack? currentTrack;
  final bool canRemove;
  final VoidCallback onTap;
  final VoidCallback onEnqueueNext;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final title = active
        ? currentTrack?.title ?? item.displayTitle
        : item.displayTitle;
    final artist = active
        ? currentTrack?.artist ?? item.displayArtist
        : item.displayArtist;
    final album = active ? currentTrack?.album ?? item.album : item.album;
    final sourceLabel = item.sourceLabel.trim();
    final subtitle = [
      artist.trim().isEmpty ? '未知歌手' : artist.trim(),
      if (album.trim().isNotEmpty) album.trim(),
      if (sourceLabel.isNotEmpty) sourceLabel,
    ].join(' · ');
    final quality = item.qualityCode?.trim().toUpperCase() ?? '';

    return AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : AppMotion.medium,
      curve: AppMotion.emphasized,
      decoration: BoxDecoration(
        color: active
            ? playerInk(context).withValues(alpha: 0.075)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 10, 8),
            child: Row(
              children: [
                _QueueArtwork(
                  path: item.isLocal ? item.localPath : null,
                  url: item.coverUrl,
                  bytes: active ? currentTrack?.coverBytes : null,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: active
                              ? playerInk(context)
                              : playerInk(context).withValues(alpha: 0.86),
                          fontSize: 14.5,
                          fontWeight: active
                              ? FontWeight.w600
                              : FontWeight.w500,
                          height: 1.15,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: playerMuted(context),
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          height: 1.15,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                _QueueSourceBadge(isLocal: item.isLocal, label: sourceLabel),
                const SizedBox(width: 6),
                if (active)
                  _PlaybackStateIcon(playing: playing)
                else if (quality.isNotEmpty)
                  Text(
                    quality,
                    style: TextStyle(
                      color: playerMuted(context).withValues(alpha: 0.78),
                      fontSize: 9.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                _QueueRowMenu(
                  canRemove: canRemove,
                  onEnqueueNext: onEnqueueNext,
                  onRemove: onRemove,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum _QueueRowAction { playNext, remove }

/// 行尾的「更多」菜单。
///
/// 滑动删除在触屏上够用，但读屏和键盘用户发现不了，所以把同样的操作也放进菜单；
/// 正在播放的项不给「从队列移除」，与左滑时的置灰行为保持一致。
class _QueueRowMenu extends StatelessWidget {
  const _QueueRowMenu({
    required this.canRemove,
    required this.onEnqueueNext,
    required this.onRemove,
  });

  final bool canRemove;
  final VoidCallback onEnqueueNext;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<_QueueRowAction>(
      tooltip: '更多操作',
      padding: const EdgeInsets.all(7),
      splashRadius: 18,
      icon: Icon(
        Icons.more_vert_rounded,
        size: 18,
        color: playerMuted(context),
      ),
      onSelected: (action) => switch (action) {
        _QueueRowAction.playNext => onEnqueueNext(),
        _QueueRowAction.remove => onRemove(),
      },
      itemBuilder: (context) => [
        const PopupMenuItem(
          value: _QueueRowAction.playNext,
          height: 44,
          child: Text('下一首播放'),
        ),
        if (canRemove)
          const PopupMenuItem(
            value: _QueueRowAction.remove,
            height: 44,
            child: Text('从队列移除'),
          ),
      ],
    );
  }
}

/// 队列项来源标识：本地文件与云端在线用不同图标区分，避免远程项看起来和本地项一样。
class _QueueSourceBadge extends StatelessWidget {
  const _QueueSourceBadge({required this.isLocal, required this.label});

  final bool isLocal;
  final String label;

  @override
  Widget build(BuildContext context) {
    final kind = isLocal ? '本地' : '云端';
    return Tooltip(
      message: label.isEmpty ? kind : '$kind · $label',
      child: Icon(
        isLocal ? Symbols.smartphone_rounded : Symbols.cloud_rounded,
        size: 15,
        color: playerMuted(context).withValues(alpha: 0.72),
      ),
    );
  }
}

class _PlaybackQueueCurrentTrackTile extends StatelessWidget {
  const _PlaybackQueueCurrentTrackTile({
    required this.track,
    required this.playing,
  });

  final PlayerTrack track;
  final bool playing;

  @override
  Widget build(BuildContext context) {
    final subtitle = [
      track.artist,
      if (track.album.trim().isNotEmpty) track.album.trim(),
    ].join(' · ');
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 8, 10, 8),
      decoration: BoxDecoration(
        color: playerInk(context).withValues(alpha: 0.075),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        children: [
          _QueueArtwork(
            path: track.localPath,
            url: track.coverUrl,
            bytes: track.coverBytes,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  track.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: playerInk(context),
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: playerMuted(context),
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          _PlaybackStateIcon(playing: playing),
        ],
      ),
    );
  }
}

class _PlaybackStateIcon extends StatefulWidget {
  const _PlaybackStateIcon({required this.playing});

  final bool playing;

  @override
  State<_PlaybackStateIcon> createState() => _PlaybackStateIconState();
}

class _PlaybackStateIconState extends State<_PlaybackStateIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _animationsDisabled = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 920),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _animationsDisabled = MediaQuery.disableAnimationsOf(context);
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant _PlaybackStateIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.playing != oldWidget.playing) _syncAnimation();
  }

  void _syncAnimation() {
    if (widget.playing && !_animationsDisabled) {
      if (!_controller.isAnimating) _controller.repeat();
    } else {
      _controller.stop(canceled: false);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 24,
      child: AnimatedSwitcher(
        duration: _animationsDisabled ? Duration.zero : AppMotion.short,
        child: widget.playing
            ? _AnimatedPlayingBars(
                key: const ValueKey('playing-bars'),
                animation: _controller,
                animate: !_animationsDisabled,
              )
            : Icon(
                Icons.play_arrow_rounded,
                key: ValueKey('play-arrow'),
                color: playerInk(context),
                size: 24,
              ),
      ),
    );
  }
}

class _AnimatedPlayingBars extends AnimatedWidget {
  const _AnimatedPlayingBars({
    super.key,
    required Animation<double> animation,
    required this.animate,
  }) : super(listenable: animation);

  final bool animate;

  @override
  Widget build(BuildContext context) {
    final progress = (listenable as Animation<double>).value;
    const barHeights = [12.0, 19.0, 15.0, 20.0, 11.0];

    return RepaintBoundary(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: List.generate(barHeights.length, (index) {
          final wave = animate
              ? (math.sin((progress * math.pi * 2) + (index * 1.18)) + 1) / 2
              : 0.55;
          final scaleY = 0.32 + (wave * 0.68);
          return Padding(
            padding: EdgeInsets.only(
              right: index == barHeights.length - 1 ? 0 : 1.5,
            ),
            child: Transform.scale(
              alignment: Alignment.bottomCenter,
              scaleY: scaleY,
              child: Container(
                width: 2.6,
                height: barHeights[index],
                decoration: BoxDecoration(
                  color: playerInk(context),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
          );
        }),
      ),
    );
  }
}

class _QueueArtwork extends StatefulWidget {
  const _QueueArtwork({this.path, this.url, this.bytes});

  final String? path;
  final String? url;
  final Uint8List? bytes;

  @override
  State<_QueueArtwork> createState() => _QueueArtworkState();
}

class _QueueArtworkState extends State<_QueueArtwork> {
  // Process-wide LRU of embedded artwork reads plus inflight de-dup. Static
  // on purpose: the cache must survive sheet rebuilds and there must be
  // exactly one copy in the app.
  static const _maxArtworkCacheEntries = 36;
  static final Map<String, Uint8List?> _artworkCache = {};
  static final Map<String, Future<Uint8List?>> _inflightArtworkReads = {};

  Uint8List? _embeddedBytes;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _rememberDirectArtwork();
    _resolveEmbeddedArtwork();
  }

  @override
  void didUpdateWidget(covariant _QueueArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    _rememberDirectArtwork();
    if (_hasBytes(widget.bytes)) {
      _loadGeneration++;
      _embeddedBytes = null;
      return;
    }
    if (widget.path != oldWidget.path || _hasBytes(oldWidget.bytes)) {
      _resolveEmbeddedArtwork();
    }
  }

  void _rememberDirectArtwork() {
    final path = _normalizedPath(widget.path);
    final bytes = widget.bytes;
    if (path == null || !_hasBytes(bytes)) return;
    _cacheArtwork(path, bytes);
  }

  void _resolveEmbeddedArtwork() {
    final generation = ++_loadGeneration;
    final path = _normalizedPath(widget.path);
    if (_hasBytes(widget.bytes) || path == null) {
      _embeddedBytes = null;
      return;
    }

    if (_artworkCache.containsKey(path)) {
      final cached = _artworkCache.remove(path);
      _artworkCache[path] = cached;
      _embeddedBytes = cached;
      return;
    }

    _embeddedBytes = null;
    unawaited(
      _loadArtwork(path).then((bytes) {
        if (!mounted ||
            generation != _loadGeneration ||
            path != _normalizedPath(widget.path) ||
            _hasBytes(widget.bytes)) {
          return;
        }
        setState(() => _embeddedBytes = bytes);
      }),
    );
  }

  static Future<Uint8List?> _loadArtwork(String path) {
    if (_artworkCache.containsKey(path)) {
      final cached = _artworkCache.remove(path);
      _artworkCache[path] = cached;
      return Future<Uint8List?>.value(cached);
    }
    final inflight = _inflightArtworkReads[path];
    if (inflight != null) return inflight;

    final future = _readArtwork(path);
    _inflightArtworkReads[path] = future;
    unawaited(
      future
          .then((bytes) {
            _cacheArtwork(path, bytes);
          })
          .whenComplete(() {
            _inflightArtworkReads.remove(path);
          }),
    );
    return future;
  }

  static Future<Uint8List?> _readArtwork(String path) async {
    try {
      final bytes = (await Tagger.readEmbeddedTags(
        path,
        includeLyrics: false,
      ))?.artworkBytes;
      return _hasBytes(bytes) ? bytes : null;
    } catch (_) {
      return null;
    }
  }

  static void _cacheArtwork(String path, Uint8List? bytes) {
    _artworkCache.remove(path);
    _artworkCache[path] = bytes;
    while (_artworkCache.length > _maxArtworkCacheEntries) {
      _artworkCache.remove(_artworkCache.keys.first);
    }
  }

  static String? _normalizedPath(String? path) {
    final trimmed = path?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  static bool _hasBytes(Uint8List? bytes) => bytes != null && bytes.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final placeholder = Container(
      key: const ValueKey('queue-artwork-placeholder'),
      width: 50,
      height: 50,
      decoration: BoxDecoration(
        color: playerInk(context).withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(13),
      ),
      alignment: Alignment.center,
      child: Icon(
        Icons.music_note_rounded,
        color: playerInk(context).withValues(alpha: 0.42),
        size: 22,
      ),
    );
    final resolvedBytes = _hasBytes(widget.bytes)
        ? widget.bytes
        : _embeddedBytes;
    final Widget artwork;
    if (_hasBytes(resolvedBytes)) {
      artwork = ClipRRect(
        key: ValueKey(
          'queue-artwork-memory:${_normalizedPath(widget.path) ?? identityHashCode(resolvedBytes)}',
        ),
        borderRadius: BorderRadius.circular(13),
        child: Image.memory(
          resolvedBytes!,
          width: 50,
          height: 50,
          fit: BoxFit.cover,
          cacheWidth: 150,
          cacheHeight: 150,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => placeholder,
        ),
      );
    } else {
      final normalized = CoverImageSource.normalizeUrl(widget.url, size: 180);
      artwork = normalized == null || normalized.isEmpty
          ? placeholder
          : ClipRRect(
              key: ValueKey('queue-artwork-network:$normalized'),
              borderRadius: BorderRadius.circular(13),
              child: CachedNetworkImage(
                imageUrl: normalized,
                httpHeaders: CoverImageSource.headersFor(normalized),
                width: 50,
                height: 50,
                fit: BoxFit.cover,
                memCacheWidth: 150,
                memCacheHeight: 150,
                placeholder: (_, _) => placeholder,
                errorWidget: (_, _, _) => placeholder,
              ),
            );
    }
    return AnimatedSwitcher(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : AppMotion.short,
      switchInCurve: AppMotion.emphasizedDecelerate,
      switchOutCurve: AppMotion.emphasizedAccelerate,
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.94, end: 1).animate(animation),
          child: child,
        ),
      ),
      child: artwork,
    );
  }
}

class _PlaybackQueueEmpty extends StatelessWidget {
  const _PlaybackQueueEmpty();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Text(
        '当前没有可显示的播放列表',
        style: TextStyle(
          color: playerMuted(context),
          fontSize: 13,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}
