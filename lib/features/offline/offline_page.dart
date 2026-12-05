import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/ui/app_toast.dart';
import '../../core/ui/empty_state.dart';
import '../../core/ui/track_row.dart';
import '../gateway/gateway_widgets.dart';
import '../player/player_controller.dart';
import '../player/queue_item.dart';
import '../shell/shell_bottom_area.dart';
import '../shell/shell_navigation.dart';
import 'offline_downloader.dart';
import 'offline_failed_sheet.dart';
import 'offline_models.dart';
import 'offline_store.dart';

/// 离线音乐：手机上已经下载、断网也能听的曲目。
///
/// 与「存歌队列」严格区分：那边是**让 NAS 去下载**，这边是**已经躺在手机上**。
class OfflinePage extends ConsumerStatefulWidget {
  const OfflinePage({super.key});

  @override
  ConsumerState<OfflinePage> createState() => _OfflinePageState();
}

class _OfflinePageState extends ConsumerState<OfflinePage> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool _matches(OfflineEntry entry) {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return true;
    return entry.title.toLowerCase().contains(q) ||
        entry.artist.toLowerCase().contains(q) ||
        entry.album.toLowerCase().contains(q);
  }

  /// 清空手机上所有离线文件。要二次确认：删了就断网听不了，
  /// 而重新下载要走一遍 NAS。
  Future<void> _clearAll(List<OfflineEntry> entries) async {
    if (entries.isEmpty) return;
    final totalBytes = entries.fold<int>(0, (sum, e) => sum + e.bytes);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除全部离线文件'),
        content: Text(
          '从手机删除 ${entries.length} 首（约 ${formatBytes(totalBytes)}）？'
          'NAS 上的原文件不受影响，之后可以重新下载。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('全部删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final downloader = ref.read(offlineDownloaderProvider);
    final store = ref.read(offlineStoreProvider.notifier);
    for (final entry in entries) {
      await downloader.deleteFiles(entry);
      await store.remove(entry.key);
    }
    ref.read(offlineQueueProvider).clearFailed();
    if (!mounted) return;
    showAppToast(context, '已删除 ${entries.length} 首离线文件');
  }

  /// 按列表顺序播全部离线曲目。文件被系统清掉的那些跳过，
  /// 不要让它们变成队列里的黑洞。
  Future<void> _playAll(List<OfflineEntry> entries) async {
    final docs = await getApplicationDocumentsDirectory();
    final items = <QueueItem>[];
    for (final entry in entries) {
      final file = File(p.join(docs.path, entry.relativePath));
      if (!await file.exists()) continue;
      items.add(
        QueueItem(
          id: '${entry.source}:${entry.trackId}:offline',
          kind: QueueItemKind.localFile,
          title: entry.title,
          artist: entry.artist,
          album: entry.album,
          sourceLabel: '离线',
          qualityCode: entry.ext.toUpperCase(),
          localPath: file.path,
        ),
      );
    }
    if (items.isEmpty) {
      if (!mounted) return;
      showAppToast(context, '离线文件都不在了，请重新下载', type: AppToastType.warning);
      return;
    }
    if (!mounted) return;
    openPlayer(context, returnLocation: '/offline');
    await ref
        .read(playerControllerProvider.notifier)
        .playQueue(items, startIndex: 0, origin: '离线音乐');
  }

  @override
  Widget build(BuildContext context) {
    final entries = ref.watch(offlineStoreProvider);
    final client = ref.watch(gatewayClientProvider);
    final scheme = Theme.of(context).colorScheme;

    if (entries.isEmpty) {
      return AppEmptyState(
        icon: Icons.download_done_rounded,
        title: '还没有离线音乐',
        message: '在「NAS 库」里点歌曲右侧的下载按钮，就会存到手机；'
            '存好后这里能看到占用空间，断网也能直接播放。',
        actionLabel: '去 NAS 库',
        onAction: () => context.go('/nas'),
        bottomInset: ShellBottomArea.contentPadding(context, 108),
      );
    }

    final totalBytes = entries.fold<int>(0, (sum, e) => sum + e.bytes);
    final visible = entries.where(_matches).toList(growable: false);
    // 只有十来首时不占一行搜索框，列表长了才需要找。
    final showSearch = entries.length > 8;
    final headerCount = 1 + (showSearch ? 1 : 0);

    return ListView.separated(
      padding: EdgeInsets.fromLTRB(
        12,
        4,
        12,
        ShellBottomArea.contentPadding(context, 140),
      ),
      itemCount: visible.length + headerCount,
      separatorBuilder: (_, index) => index < headerCount - 1
          ? const SizedBox(height: 10)
          : Divider(
              height: 1,
              indent: 64,
              color: scheme.outlineVariant.withValues(alpha: 0.28),
            ),
      itemBuilder: (context, index) {
        if (index == 0) {
          return _OfflineSummary(
            count: entries.length,
            totalBytes: totalBytes,
            onClearAll: () => _clearAll(entries),
            onPlayAll: () => _playAll(entries),
          );
        }
        if (showSearch && index == 1) {
          return _OfflineSearchBar(
            controller: _searchController,
            onChanged: (value) => setState(() => _query = value),
          );
        }
        final entry = visible[index - headerCount];
        return _OfflineRow(
          entry: entry,
          coverUrl: client?.coverUrl(entry.coverPath),
          coverHeaders: client?.imageHeaders,
        );
      },
    );
  }
}

class _OfflineSearchBar extends StatelessWidget {
  const _OfflineSearchBar({required this.controller, required this.onChanged});

  final TextEditingController controller;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return TextField(
      key: const ValueKey('offline-search'),
      controller: controller,
      onChanged: onChanged,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: '搜歌名、歌手、专辑',
        isDense: true,
        prefixIcon: const Icon(Icons.search_rounded, size: 20),
        filled: true,
        fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
        contentPadding: const EdgeInsets.symmetric(vertical: 12),
      ),
    );
  }
}

class _OfflineSummary extends ConsumerWidget {
  const _OfflineSummary({
    required this.count,
    required this.totalBytes,
    required this.onClearAll,
    required this.onPlayAll,
  });

  final int count;
  final int totalBytes;
  final VoidCallback onClearAll;
  final VoidCallback onPlayAll;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    final queue = ref.watch(offlineQueueProvider);
    final active = queue.activeTitle;
    final busy = active != null || queue.pendingCount > 0;
    final detail = busy
        ? [
            if (active != null) '正在下载《$active》',
            if (queue.pendingCount > 0) '还有 ${queue.pendingCount} 首排队',
            if (queue.failedCount > 0) '${queue.failedCount} 首失败',
          ].join(' · ')
        : (queue.failedCount > 0 ? '${queue.failedCount} 首没下完' : null);

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(14, 8, 4, 8),
          decoration: BoxDecoration(
            color: scheme.surfaceContainer,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            children: [
              Icon(Icons.offline_pin_rounded, color: scheme.primary, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '共 $count 首 · 占用 ${formatBytes(totalBytes)}',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('offline-play-all'),
                tooltip: '按顺序播放全部',
                onPressed: onPlayAll,
                icon: const Icon(Icons.play_circle_outline_rounded, size: 22),
              ),
              PopupMenuButton<String>(
                tooltip: '更多操作',
                icon: const Icon(Icons.more_horiz_rounded, size: 20),
                onSelected: (value) {
                  if (value == 'clear') onClearAll();
                },
                itemBuilder: (context) => const [
                  PopupMenuItem(value: 'clear', child: Text('删除全部离线文件')),
                ],
              ),
            ],
          ),
        ),
        if (detail != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: [
                if (busy)
                  const SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  Icon(
                    Icons.error_outline_rounded,
                    size: 16,
                    color: scheme.error,
                  ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    detail,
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
      ],
    );
  }
}

class _OfflineRow extends ConsumerWidget {
  const _OfflineRow({
    required this.entry,
    required this.coverUrl,
    required this.coverHeaders,
  });

  final OfflineEntry entry;
  final String? coverUrl;
  final Map<String, String>? coverHeaders;

  Future<void> _play(BuildContext context, WidgetRef ref) async {
    final file = await entry.resolveFile();
    if (!await file.exists()) {
      if (context.mounted) {
        showAppToast(context, '文件已经不在了，请重新下载', type: AppToastType.warning);
      }
      return;
    }
    if (!context.mounted) return;
    openPlayer(context, returnLocation: '/offline');
    await ref.read(playerControllerProvider.notifier).playFromFile(file.path);
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除离线文件'),
        content: Text('从手机删除《${entry.title}》？NAS 上的原文件不受影响。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await ref.read(offlineDownloaderProvider).deleteFiles(entry);
    await ref.read(offlineStoreProvider.notifier).remove(entry.key);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final subtitle = [
      entry.artist.isEmpty ? '未知歌手' : entry.artist,
      if (entry.sizeLabel.isNotEmpty) entry.sizeLabel,
      entry.ext.toUpperCase(),
    ].join(' · ');
    // 正在播的一定是磁盘上的绝对路径，索引用的是相对路径，比后缀即可。
    final currentPath = ref.watch(
      playerControllerProvider.select((state) => state.track?.localPath),
    );
    final playing =
        currentPath != null && currentPath.endsWith(entry.relativePath);

    return TrackRow(
      key: ValueKey('offline-row-${entry.key}'),
      cover: GatewayCover(
        url: coverUrl,
        headers: coverHeaders,
        size: trackRowCoverSize,
        radius: trackRowCoverRadius,
      ),
      title: entry.title.isEmpty ? '未知歌曲' : entry.title,
      subtitle: subtitle,
      playing: playing,
      leadingIndicator: playing ? const PlayingEqualizer(active: true) : null,
      onTap: () => _play(context, ref),
      trailing: IconButton(
        tooltip: '删除离线文件',
        onPressed: () => _delete(context, ref),
        icon: const Icon(Icons.delete_outline_rounded, size: 20),
      ),
    );
  }
}

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 MB';
  final mb = bytes / (1024 * 1024);
  if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(2)} GB';
  return '${mb.toStringAsFixed(mb >= 10 ? 0 : 1)} MB';
}
