import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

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
import '../songs/widgets/library_action_strip.dart';
import '../songs/widgets/library_chrome.dart';
import '../songs/widgets/library_scope_switch.dart';
import 'offline_downloader.dart';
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
  final FocusNode _searchFocusNode = FocusNode();
  String _query = '';
  bool _searchVisible = false;

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  void _toggleSearch() {
    final next = !_searchVisible;
    setState(() => _searchVisible = next);
    if (next) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocusNode.requestFocus();
      });
      return;
    }
    _searchFocusNode.unfocus();
    _clearSearch();
  }

  void _clearSearch() {
    _searchController.clear();
    if (_query.isEmpty) return;
    setState(() => _query = '');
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
  Future<void> _playAll(
    List<OfflineEntry> entries, {
    bool shuffle = false,
  }) async {
    final docs = await getApplicationDocumentsDirectory();
    final source = shuffle ? ([...entries]..shuffle(math.Random())) : entries;
    final items = <QueueItem>[];
    for (final entry in source) {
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
    final totalBytes = entries.fold<int>(0, (sum, e) => sum + e.bytes);
    final visible = entries.where(_matches).toList(growable: false);

    // 和本机、NAS 完全同一条顶栏：标题 + 放大镜 + ⋮。
    // 离线视图没有「重新扫描」这类动作，菜单里就只剩跨页入口与删除全部。
    syncLibraryChrome(
      context,
      ref,
      LibraryChromeActions(
        scope: LibraryScope.offline,
        title: '歌曲',
        onSearch: entries.isEmpty ? null : _toggleSearch,
        searchLabel: '搜索离线歌曲',
        menu: [
          LibraryMenuEntry(
            label: '下载历史',
            icon: Icons.history_rounded,
            onSelected: () => context.go('/downloads'),
          ),
          LibraryMenuEntry(
            label: '我的收藏',
            icon: Icons.favorite_border_rounded,
            onSelected: () => context.go('/favorites'),
          ),
          if (entries.isNotEmpty)
            LibraryMenuEntry(
              label: '删除全部离线文件',
              icon: Icons.delete_sweep_outlined,
              destructive: true,
              onSelected: () => unawaited(_clearAll(entries)),
            ),
        ],
      ),
    );

    return Column(
      children: [
        if (_searchVisible && entries.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
            child: LibrarySearchField(
              key: const ValueKey('offline-search'),
              controller: _searchController,
              focusNode: _searchFocusNode,
              hintText: '搜歌名、歌手、专辑',
              clearable: _query.isNotEmpty,
              onChanged: (value) => setState(() => _query = value),
              onClear: _clearSearch,
            ),
          ),
        if (entries.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
            child: LibraryActionStrip(
              count: entries.length,
              meta: '共 ${entries.length} 首 · ${formatBytes(totalBytes)}',
              onPlayAll: () => unawaited(_playAll(entries)),
              onShuffle: () => unawaited(_playAll(entries, shuffle: true)),
            ),
          ),
        const LibraryDownloadStatus(),
        Expanded(
          child: entries.isEmpty
              ? AppEmptyState(
                  icon: Icons.download_done_rounded,
                  title: '还没有离线音乐',
                  message:
                      '在「NAS 库」里点歌曲右侧的下载按钮，就会存到手机；'
                      '存好后这里能看到占用空间，断网也能直接播放。',
                  actionLabel: '去 NAS 库',
                  onAction: () => context.go('/nas'),
                  bottomInset: ShellBottomArea.contentPadding(context, 108),
                )
              : visible.isEmpty
              ? AppEmptyState(
                  icon: Icons.search_off_rounded,
                  title: '没有匹配的歌曲',
                  message: '换一个歌曲名、歌手或专辑试试',
                  bottomInset: ShellBottomArea.contentPadding(context, 108),
                )
              : ListView.separated(
                  padding: EdgeInsets.fromLTRB(
                    16,
                    4,
                    16,
                    ShellBottomArea.contentPadding(context, 140),
                  ),
                  itemCount: visible.length,
                  separatorBuilder: (_, _) => Divider(
                    height: 1,
                    thickness: 0.7,
                    indent: 66,
                    color: scheme.outlineVariant.withValues(alpha: 0.3),
                  ),
                  itemBuilder: (context, index) {
                    final entry = visible[index];
                    return _OfflineRow(
                      entry: entry,
                      coverUrl: client?.coverUrl(entry.coverPath),
                      coverHeaders: client?.imageHeaders,
                    );
                  },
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
