import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../offline/offline_downloader.dart';
import '../../offline/offline_failed_sheet.dart';
import '../songs_toolbar_state.dart';

/// 歌曲库三个视图共用的「操作条」——列表上方那一行，高度固定 48，
/// 里面所有控件都是 40 高：
///
///   [ ▶ 播放全部 ] [⇄]        共 128 首 · 1.2 GB   [⇅ 标题] [☑]
///
/// 以前这是两条：一条放播放/随机，一条放计数/排序/批量。同一件事被拆成两行，
/// 行高与按钮形状还各用一套，所以看起来不像同一个 App。现在合成一条，
/// 计数变成弱化说明文字，排序/批量作为行尾动作由各视图传进来。
class LibraryActionStrip extends StatelessWidget {
  const LibraryActionStrip({
    super.key,
    required this.count,
    this.meta,
    this.onPlayAll,
    this.onShuffle,
    this.playAllLabel = '播放全部',
    this.buildActions,
  });

  /// 可播放的条目数；为 0 时两个播放按钮都禁用。
  final int count;

  /// 右侧说明文字，例如「共 128 首 · 1.2 GB」。窄屏自动退成「128 首」。
  final String? meta;

  final VoidCallback? onPlayAll;
  final VoidCallback? onShuffle;
  final String playAllLabel;

  /// 行尾动作。传 true 表示宽度吃紧，动作应退成纯图标。
  final List<Widget> Function(bool compact)? buildActions;

  static const double height = 48;
  static const double controlHeight = 40;

  String _shortMeta() => '$count 首';

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = count > 0;
    return SizedBox(
      key: const ValueKey('library-action-strip'),
      height: height,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // 手机宽度下「播放全部 + 随机 + 计数 + 排序 + 定位 + 批量」只够用短计数，
          // 完整说明（含体积）留给 iPad / 横屏；再窄就把计数整段收掉。
          // 三个行尾动作都要空间时（360~390 的手机）排序也退成图标。
          final narrow = constraints.maxWidth < 316;
          final roomy = constraints.maxWidth >= 420;
          final compact = constraints.maxWidth < 370;
          final fullMeta = meta?.trim();
          final metaText = narrow
              ? null
              : roomy && fullMeta != null && fullMeta.isNotEmpty
              ? fullMeta
              : _shortMeta();
          final actions = buildActions?.call(compact) ?? const <Widget>[];
          return Row(
            children: [
              Flexible(
                child: SizedBox(
                  height: controlHeight,
                  child: FilledButton.icon(
                    key: const ValueKey('library-play-all'),
                    onPressed: enabled ? onPlayAll : null,
                    icon: const Icon(Icons.play_arrow_rounded, size: 22),
                    label: Text(
                      playAllLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, controlHeight),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      textStyle: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                      shape: const StadiumBorder(),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox.square(
                dimension: controlHeight,
                child: IconButton.filledTonal(
                  key: const ValueKey('library-shuffle'),
                  tooltip: '随机播放',
                  onPressed: enabled ? onShuffle : null,
                  icon: const Icon(Icons.shuffle_rounded, size: 19),
                  style: IconButton.styleFrom(
                    minimumSize: const Size.square(controlHeight),
                    padding: EdgeInsets.zero,
                  ),
                ),
              ),
              if (metaText != null)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 10),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Text(
                        metaText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                )
              else
                const Spacer(),
              for (final action in actions) ...[
                const SizedBox(width: 6),
                action,
              ],
            ],
          );
        },
      ),
    );
  }
}

/// 排序入口：宽屏是一条带当前排序名的胶囊（状态可见），窄屏退成图标。
class LibrarySortButton extends StatelessWidget {
  const LibrarySortButton({
    super.key,
    required this.mode,
    required this.ascending,
    required this.onPressed,
    this.showLabel = true,
  });

  final SongSortMode mode;
  final bool ascending;
  final VoidCallback onPressed;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    return LibrarySortPill(
      label: mode.label,
      ascending: ascending,
      onPressed: onPressed,
      showLabel: showLabel,
    );
  }
}

/// 通用排序入口：本机 / 服务器库 / 离线共用同一外观，只是排序字段与
/// 状态由各自页面管理。
class LibrarySortPill extends StatelessWidget {
  const LibrarySortPill({
    super.key,
    required this.label,
    required this.ascending,
    required this.onPressed,
    this.showLabel = true,
    this.buttonKey = const ValueKey('songs-sort-button'),
  });

  final String label;
  final bool ascending;
  final VoidCallback onPressed;
  final bool showLabel;
  final Key buttonKey;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tooltip = '排序：$label（${ascending ? '升序' : '降序'}）';
    if (!showLabel) {
      return SizedBox.square(
        dimension: LibraryActionStrip.controlHeight,
        child: IconButton(
          key: buttonKey,
          tooltip: tooltip,
          onPressed: onPressed,
          icon: const Icon(Icons.sort_rounded, size: 20),
          visualDensity: VisualDensity.compact,
        ),
      );
    }
    return Tooltip(
      message: tooltip,
      child: SizedBox(
        height: LibraryActionStrip.controlHeight,
        child: TextButton(
          key: buttonKey,
          onPressed: onPressed,
          style: TextButton.styleFrom(
            foregroundColor: scheme.onSurfaceVariant,
            backgroundColor: scheme.surfaceContainerHighest.withValues(
              alpha: 0.6,
            ),
            minimumSize: const Size(0, LibraryActionStrip.controlHeight),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            shape: const StadiumBorder(),
            textStyle: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.sort_rounded, size: 18),
              const SizedBox(width: 5),
              Text(label, maxLines: 1),
              Icon(
                ascending
                    ? Icons.arrow_upward_rounded
                    : Icons.arrow_downward_rounded,
                size: 14,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 定位正在播放：只在当前库确实有正在播放的歌时出现，点一下滚到那一行，
/// 方便直接长按 / ⋮ 管理（比如删除）。
class LibraryLocateButton extends StatelessWidget {
  const LibraryLocateButton({
    super.key,
    required this.onPressed,
    this.buttonKey = const ValueKey('library-locate-button'),
  });

  final VoidCallback onPressed;
  final Key buttonKey;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: LibraryActionStrip.controlHeight,
      child: IconButton(
        key: buttonKey,
        tooltip: '定位正在播放的歌曲',
        visualDensity: VisualDensity.compact,
        onPressed: onPressed,
        icon: const Icon(Icons.my_location_rounded, size: 20),
      ),
    );
  }
}

/// 批量入口：进批量后原地变成高亮的退出按钮，不跳版。
class LibrarySelectButton extends StatelessWidget {
  const LibrarySelectButton({
    super.key,
    required this.active,
    required this.onPressed,
  });

  final bool active;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: LibraryActionStrip.controlHeight,
      child: IconButton(
        key: const ValueKey('songs-batch-button'),
        tooltip: active ? '退出批量操作' : '批量操作',
        onPressed: onPressed,
        style: IconButton.styleFrom(
          minimumSize: const Size.square(LibraryActionStrip.controlHeight),
          foregroundColor: active
              ? scheme.onSecondaryContainer
              : scheme.onSurfaceVariant,
          backgroundColor: active ? scheme.secondaryContainer : null,
          disabledForegroundColor: scheme.onSurface.withValues(alpha: 0.34),
        ),
        icon: Icon(
          active ? Icons.close_rounded : Icons.checklist_rounded,
          size: 20,
        ),
      ),
    );
  }
}

/// 批量模式下的同一条操作条：左边全选、中间已选数量、右边退出。
/// 它占据的位置与 [LibraryActionStrip] 完全一样，进出批量列表不会上下跳。
class LibraryBatchStrip extends StatelessWidget {
  const LibraryBatchStrip({
    super.key,
    required this.selectedCount,
    required this.allSelected,
    required this.onToggleSelectAll,
    required this.onExit,
  });

  final int selectedCount;
  final bool allSelected;
  final VoidCallback? onToggleSelectAll;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      key: const ValueKey('library-batch-strip'),
      height: LibraryActionStrip.height,
      child: Row(
        children: [
          TextButton(
            onPressed: onToggleSelectAll,
            style: TextButton.styleFrom(
              minimumSize: const Size(72, LibraryActionStrip.controlHeight),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              alignment: Alignment.centerLeft,
            ),
            child: Text(allSelected ? '取消全选' : '全选'),
          ),
          Expanded(
            child: Text(
              '已选 $selectedCount 首',
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: scheme.onSurface,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          TextButton(
            onPressed: onExit,
            style: TextButton.styleFrom(
              minimumSize: const Size(64, LibraryActionStrip.controlHeight),
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            child: const Text('取消'),
          ),
        ],
      ),
    );
  }
}

/// 三个视图共用的搜索框。本机在独立搜索页里用它，NAS / 离线点顶栏放大镜后
/// 就地展开同一个控件——同一个功能不该有三种长度的输入框。
class LibrarySearchField extends StatelessWidget {
  const LibrarySearchField({
    super.key,
    required this.controller,
    this.focusNode,
    required this.hintText,
    this.autofocus = false,
    required this.onChanged,
    this.onClear,
    this.clearable = false,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final String hintText;
  final bool autofocus;
  final ValueChanged<String> onChanged;
  final VoidCallback? onClear;
  final bool clearable;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SearchBar(
      controller: controller,
      focusNode: focusNode,
      autoFocus: autofocus,
      hintText: hintText,
      leading: Icon(
        Icons.search_rounded,
        size: 21,
        color: scheme.onSurfaceVariant,
      ),
      trailing: !clearable
          ? null
          : [
              IconButton(
                tooltip: '清除搜索',
                onPressed: onClear,
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            ],
      onChanged: onChanged,
      onSubmitted: (_) => FocusManager.instance.primaryFocus?.unfocus(),
      elevation: const WidgetStatePropertyAll(0),
      backgroundColor: WidgetStatePropertyAll(
        scheme.surfaceContainerHighest.withValues(alpha: 0.5),
      ),
      side: WidgetStatePropertyAll(
        BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      constraints: const BoxConstraints(minHeight: 48, maxHeight: 48),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 14),
      ),
    );
  }
}

/// 下载队列的一行状态（NAS / 离线共用）：正在下什么、还剩几首、失败几首。
/// 没有任务也没有失败时整行不占版面。
class LibraryDownloadStatus extends ConsumerWidget {
  const LibraryDownloadStatus({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final queue = ref.watch(offlineQueueProvider);
    final active = queue.activeTitle;
    final busy = active != null || queue.pendingCount > 0;
    if (!busy && queue.failedCount == 0) return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;
    final text = busy
        ? [
            if (active != null) '正在下载《$active》',
            if (queue.pendingCount > 0) '还有 ${queue.pendingCount} 首在排队',
            if (queue.failedCount > 0) '${queue.failedCount} 首失败',
          ].join(' · ')
        : '${queue.failedCount} 首没下完';

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            if (busy)
              const SizedBox.square(
                dimension: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              Icon(Icons.error_outline_rounded, size: 16, color: scheme.error),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: scheme.onSurfaceVariant,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            if (queue.failedCount > 0)
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                onPressed: () => showOfflineFailedSheet(context, ref),
                child: Text('查看 ${queue.failedCount} 首'),
              ),
          ],
        ),
      ),
    );
  }
}
