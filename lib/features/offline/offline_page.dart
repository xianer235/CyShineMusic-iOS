import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_cover.dart';
import '../../core/storage/settings_store.dart';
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
import '../songs/widgets/library_sort_sheet.dart';
import '../songs/widgets/song_actions_sheet.dart';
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
  static const String _sortFieldKey = 'offline_sort_field_v1';
  static const String _sortAscendingKey = 'offline_sort_ascending_v1';
  static const List<LibrarySortField> _sortFields = [
    LibrarySortField.title,
    LibrarySortField.artist,
    LibrarySortField.album,
    LibrarySortField.added,
    LibrarySortField.duration,
    LibrarySortField.size,
  ];

  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();

  /// 默认「添加时间」倒序，和离线索引本身的顺序（最近下载在前）一致。
  LibrarySortField _sortField = LibrarySortField.added;
  bool _sortAscending = false;
  String _query = '';
  bool _searchVisible = false;

  /// 多选：长按一行进入，点行勾选。离线文件最常做的批量动作是「删一批」。
  bool _selectionMode = false;
  final Set<String> _selected = <String>{};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final prefs = ref.read(sharedPreferencesProvider);
    final savedField = LibrarySortField.fromCode(
      prefs.getString(_sortFieldKey),
      fallback: LibrarySortField.added,
    );
    _sortField = _sortFields.contains(savedField)
        ? savedField
        : LibrarySortField.added;
    _sortAscending =
        prefs.getBool(_sortAscendingKey) ?? _sortField.defaultAscending;
  }

  @override
  void dispose() {
    _scrollController.dispose();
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

  List<OfflineEntry> _sortedEntries(Iterable<OfflineEntry> entries) {
    final out = entries.toList();
    out.sort((a, b) {
      final primary = _compareEntries(a, b);
      if (primary != 0) return primary;
      final byTitle = a.title.toLowerCase().compareTo(b.title.toLowerCase());
      if (byTitle != 0) return byTitle;
      return a.key.compareTo(b.key);
    });
    return out;
  }

  int _compareEntries(OfflineEntry a, OfflineEntry b) {
    final result = switch (_sortField) {
      LibrarySortField.title => a.title.toLowerCase().compareTo(
        b.title.toLowerCase(),
      ),
      LibrarySortField.artist => a.artist.toLowerCase().compareTo(
        b.artist.toLowerCase(),
      ),
      LibrarySortField.album => a.album.toLowerCase().compareTo(
        b.album.toLowerCase(),
      ),
      LibrarySortField.added => a.updatedAt.compareTo(b.updatedAt),
      LibrarySortField.duration => a.durationSec.compareTo(b.durationSec),
      LibrarySortField.size => a.bytes.compareTo(b.bytes),
    };
    return _sortAscending ? result : -result;
  }

  void _setSort(LibrarySortField field, bool ascending) {
    if (!mounted || (_sortField == field && _sortAscending == ascending))
      return;
    setState(() {
      _sortField = field;
      _sortAscending = ascending;
    });
    final prefs = ref.read(sharedPreferencesProvider);
    unawaited(prefs.setString(_sortFieldKey, field.code));
    unawaited(prefs.setBool(_sortAscendingKey, ascending));
  }

  Future<void> _openSortSheet() async {
    FocusManager.instance.primaryFocus?.unfocus();
    await showLibrarySortSheet(
      context: context,
      fields: _sortFields,
      initialField: _sortField,
      initialAscending: _sortAscending,
      onChanged: _setSort,
    );
  }

  void _locatePlaying(
    List<OfflineEntry> entries,
    List<OfflineEntry> visible,
    String? currentPath,
  ) {
    if (currentPath == null) return;
    final index = visible.indexWhere(
      (entry) => _matchesOfflinePlaying(entry, currentPath),
    );
    if (index >= 0) {
      _scrollToEntry(index);
      return;
    }
    if (!entries.any((entry) => _matchesOfflinePlaying(entry, currentPath))) {
      showAppToast(context, '正在播放的歌曲不是离线文件', type: AppToastType.info);
      return;
    }
    showAppToast(context, '正在播放的歌曲不在搜索结果里，先清空搜索', type: AppToastType.info);
  }

  void _scrollToEntry(int index) {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    // 列表顶部内边距 4，行高 68 + 分隔线 1。
    final target = (4 + index * (trackRowMinHeight + 1) - 8)
        .clamp(0.0, position.maxScrollExtent)
        .toDouble();
    if (MediaQuery.disableAnimationsOf(context)) {
      _scrollController.jumpTo(target);
      return;
    }
    unawaited(
      _scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  /// 离线曲目进队列时的统一构造。四处在用（单曲、下一首、批量、整页播放），
  /// 别各写一份，否则封面、音质标签会在队列里长得不一样。
  QueueItem _queueItemFor(OfflineEntry entry, File file) => QueueItem(
    id: '${entry.source}:${entry.trackId}:offline',
    kind: QueueItemKind.localFile,
    title: entry.title,
    artist: entry.artist,
    album: entry.album,
    sourceLabel: '离线',
    qualityCode: entry.ext.toUpperCase(),
    coverUrl: signedCoverUrl(ref.read(gatewayClientProvider), entry.coverPath),
    localPath: file.path,
  );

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
          '服务器上的原文件不受影响，之后可以重新下载。',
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

  void _enterSelection(String key) {
    if (_selectionMode) return;
    setState(() {
      _selectionMode = true;
      _selected
        ..clear()
        ..add(key);
    });
  }

  void _toggleSelection(String key) {
    if (_busy) return;
    setState(() {
      if (!_selected.remove(key)) _selected.add(key);
      if (_selected.isEmpty) _selectionMode = false;
    });
  }

  void _exitSelection() {
    if (!_selectionMode && _selected.isEmpty) return;
    setState(() {
      _selectionMode = false;
      _selected.clear();
      _busy = false;
    });
  }

  List<OfflineEntry> _selectedEntries(List<OfflineEntry> entries) => [
    for (final entry in entries)
      if (_selected.contains(entry.key)) entry,
  ];

  Future<void> _deleteSelected(List<OfflineEntry> entries) async {
    final targets = _selectedEntries(entries);
    if (targets.isEmpty) return;
    final totalBytes = targets.fold<int>(0, (sum, e) => sum + e.bytes);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除选中的离线文件'),
        content: Text(
          '从手机删除 ${targets.length} 首（约 ${formatBytes(totalBytes)}）？'
          '服务器上的原文件不受影响，之后可以重新下载。',
        ),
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
    setState(() => _busy = true);
    final downloader = ref.read(offlineDownloaderProvider);
    final store = ref.read(offlineStoreProvider.notifier);
    for (final entry in targets) {
      await downloader.deleteFiles(entry);
      await store.remove(entry.key);
    }
    if (!mounted) return;
    showAppToast(context, '已删除 ${targets.length} 首离线文件');
    _exitSelection();
  }

  Future<void> _enqueueSelected(List<OfflineEntry> entries) async {
    final player = ref.read(playerControllerProvider.notifier);
    var added = 0;
    for (final entry in _selectedEntries(entries)) {
      final file = await entry.resolveFile();
      if (!await file.exists()) continue;
      await player.enqueueLastItem(_queueItemFor(entry, file));
      added++;
    }
    if (!mounted) return;
    showAppToast(
      context,
      added == 0 ? '文件都不在了，请重新下载' : '已加入播放队列 $added 首',
      type: added == 0 ? AppToastType.warning : AppToastType.success,
    );
    _exitSelection();
  }

  /// 单曲：接在队尾或紧跟当前曲。
  Future<void> _enqueueOne(OfflineEntry entry, {bool next = false}) async {
    final file = await entry.resolveFile();
    if (!await file.exists()) {
      if (!mounted) return;
      showAppToast(context, '文件已经不在了，请重新下载', type: AppToastType.warning);
      return;
    }
    final player = ref.read(playerControllerProvider.notifier);
    final item = _queueItemFor(entry, file);
    if (next) {
      player.enqueueNextItem(item);
    } else {
      await player.enqueueLastItem(item);
    }
    if (!mounted) return;
    showAppToast(
      context,
      next ? '已添加到下一首播放' : '已加入播放队列',
      type: AppToastType.success,
    );
  }

  Future<void> _playSingle(OfflineEntry entry) async {
    final file = await entry.resolveFile();
    if (!await file.exists()) {
      if (!mounted) return;
      showAppToast(context, '文件已经不在了，请重新下载', type: AppToastType.warning);
      return;
    }
    if (!mounted) return;
    openPlayer(context, returnLocation: '/offline');
    await ref.read(playerControllerProvider.notifier).playFromFile(file.path);
  }

  Future<void> _deleteOne(OfflineEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除离线文件'),
        content: Text('从手机删除《${entry.title}》？服务器上的原文件不受影响。'),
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
    if (!mounted) return;
    showAppToast(context, '已删除《${entry.title}》');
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
      items.add(_queueItemFor(entry, file));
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
    final currentPath = ref.watch(
      playerControllerProvider.select((state) => state.track?.localPath),
    );
    final visible = _sortedEntries(entries.where(_matches));
    final offlinePlaying =
        currentPath != null &&
        entries.any((entry) => _matchesOfflinePlaying(entry, currentPath));

    // 和本机、NAS 完全同一条顶栏：标题 + 放大镜 + ⋮。
    // 离线视图没有「重新扫描」这类动作，菜单里就只剩跨页入口与删除全部。
    syncLibraryChrome(
      context,
      ref,
      LibraryChromeActions(
        owner: this,
        scope: LibraryScope.offline,
        title: '音乐库',
        onSearch: entries.isEmpty ? null : _toggleSearch,
        searchLabel: '搜索离线歌曲',
        menu: [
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
              count: visible.length,
              meta: _query.trim().isEmpty
                  ? '共 ${entries.length} 首 · ${formatBytes(totalBytes)}'
                  : '共 ${entries.length} 首 · 匹配 ${visible.length} 首',
              onPlayAll: visible.isEmpty
                  ? null
                  : () => unawaited(_playAll(visible)),
              onShuffle: visible.isEmpty
                  ? null
                  : () => unawaited(_playAll(visible, shuffle: true)),
              buildActions: (compact) => [
                if (offlinePlaying)
                  LibraryLocateButton(
                    buttonKey: const ValueKey('offline-locate-button'),
                    onPressed: () =>
                        _locatePlaying(entries, visible, currentPath),
                  ),
                LibrarySortPill(
                  label: _sortField.label,
                  ascending: _sortAscending,
                  showLabel: !compact,
                  buttonKey: const ValueKey('offline-sort-button'),
                  onPressed: () => unawaited(_openSortSheet()),
                ),
              ],
            ),
          ),
        const LibraryDownloadStatus(),
        Expanded(
          child: Stack(
            children: [
              _buildList(context, entries, visible, client, scheme),
              if (_selectionMode)
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: ShellBottomArea.contentPadding(context, 78),
                  child: _OfflineBatchBar(
                    count: _selected.length,
                    busy: _busy,
                    onCancel: _exitSelection,
                    onEnqueue: () => unawaited(_enqueueSelected(entries)),
                    onDelete: () => unawaited(_deleteSelected(entries)),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildList(
    BuildContext context,
    List<OfflineEntry> entries,
    List<OfflineEntry> visible,
    GatewayClient? client,
    ColorScheme scheme,
  ) {
    if (entries.isEmpty) {
      return AppEmptyState(
        icon: Icons.download_done_rounded,
        title: '还没有离线音乐',
        message:
            '在「服务器库」里点歌曲右侧的下载按钮，就会存到手机；'
            '存好后这里能看到占用空间，断网也能直接播放。',
        actionLabel: '去服务器库',
        onAction: () => context.go('/nas'),
        bottomInset: ShellBottomArea.contentPadding(context, 108),
      );
    }
    if (visible.isEmpty) {
      return AppEmptyState(
        icon: Icons.search_off_rounded,
        title: '没有匹配的歌曲',
        message: '换一个歌曲名、歌手或专辑试试',
        bottomInset: ShellBottomArea.contentPadding(context, 108),
      );
    }
    return ListView.separated(
      controller: _scrollController,
      padding: EdgeInsets.fromLTRB(
        16,
        4,
        16,
        ShellBottomArea.contentPadding(context, _selectionMode ? 194 : 140),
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
          coverUrl: signedCoverUrl(client, entry.coverPath),
          coverHeaders: client?.imageHeaders,
          selectionMode: _selectionMode,
          selected: _selected.contains(entry.key),
          onToggleSelection: () => _toggleSelection(entry.key),
          onLongPress: () => _enterSelection(entry.key),
          onPlay: () => unawaited(_playSingle(entry)),
          onMore: () => unawaited(_showActions(entry)),
        );
      },
    );
  }

  /// 单曲操作面板，与在线 / 本机曲目同一套。
  Future<void> _showActions(OfflineEntry entry) async {
    final subtitle = [
      entry.artist.isEmpty ? '未知歌手' : entry.artist,
      if (entry.sizeLabel.isNotEmpty) entry.sizeLabel,
      entry.ext.toUpperCase(),
    ].join(' · ');
    await showSongActionsSheet(
      context,
      title: entry.title.isEmpty ? '未知歌曲' : entry.title,
      subtitle: subtitle,
      playlistMode: false,
      onPlay: () => unawaited(_playSingle(entry)),
      onAddNext: () => unawaited(_enqueueOne(entry, next: true)),
      onAddToQueue: () => unawaited(_enqueueOne(entry)),
      onSelectMultiple: () => _enterSelection(entry.key),
      onRemove: () => unawaited(_deleteOne(entry)),
    );
  }
}

class _OfflineRow extends ConsumerWidget {
  const _OfflineRow({
    required this.entry,
    required this.coverUrl,
    required this.coverHeaders,
    required this.selectionMode,
    required this.selected,
    required this.onToggleSelection,
    required this.onLongPress,
    required this.onPlay,
    required this.onMore,
  });

  final OfflineEntry entry;
  final String? coverUrl;
  final Map<String, String>? coverHeaders;
  final bool selectionMode;
  final bool selected;
  final VoidCallback onToggleSelection;
  final VoidCallback onLongPress;
  final VoidCallback onPlay;
  final VoidCallback onMore;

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
    final playing = _matchesOfflinePlaying(entry, currentPath);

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
      selected: selectionMode && selected,
      semanticHint: selectionMode ? '轻触选择歌曲' : null,
      leadingIndicator: playing && !selectionMode
          ? const PlayingEqualizer(active: true)
          : null,
      onTap: selectionMode ? onToggleSelection : onPlay,
      onLongPress: selectionMode ? null : onLongPress,
      trailing: TrackRowTrailingSwitcher(
        child: selectionMode
            ? TrackRowCheckbox(
                key: const ValueKey('offline-select-action'),
                selected: selected,
                onChanged: onToggleSelection,
              )
            : IconButton(
                key: const ValueKey('offline-more-action'),
                tooltip: '更多操作',
                onPressed: onMore,
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.more_horiz_rounded, size: 20),
              ),
      ),
    );
  }
}

/// 多选态底部操作条：加队列 / 删除。离线页最常用的是删一批腾空间。
class _OfflineBatchBar extends StatelessWidget {
  const _OfflineBatchBar({
    required this.count,
    required this.busy,
    required this.onCancel,
    required this.onEnqueue,
    required this.onDelete,
  });

  final int count;
  final bool busy;
  final VoidCallback onCancel;
  final VoidCallback onEnqueue;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHigh,
      elevation: 6,
      borderRadius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
        child: Row(
          children: [
            IconButton(
              tooltip: '退出多选',
              onPressed: busy ? null : onCancel,
              icon: const Icon(Icons.close_rounded),
            ),
            Text(
              '已选 $count 首',
              style: TextStyle(
                color: scheme.onSurface,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            const Spacer(),
            _OfflineBatchAction(
              icon: Icons.queue_music_rounded,
              label: '加队列',
              onTap: busy || count == 0 ? null : onEnqueue,
            ),
            _OfflineBatchAction(
              icon: Icons.delete_outline_rounded,
              label: '删除',
              onTap: busy || count == 0 ? null : onDelete,
            ),
          ],
        ),
      ),
    );
  }
}

class _OfflineBatchAction extends StatelessWidget {
  const _OfflineBatchAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 21, color: scheme.onSurface),
            const SizedBox(height: 3),
            Text(
              label,
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

bool _matchesOfflinePlaying(OfflineEntry entry, String? currentPath) =>
    currentPath != null &&
    currentPath.isNotEmpty &&
    currentPath.endsWith(entry.relativePath);

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 MB';
  final mb = bytes / (1024 * 1024);
  if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(2)} GB';
  return '${mb.toStringAsFixed(mb >= 10 ? 0 : 1)} MB';
}
