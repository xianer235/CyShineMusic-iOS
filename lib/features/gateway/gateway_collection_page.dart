import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_config.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/gateway/track_probe_controller.dart';
import '../../core/models/track_key.dart';
import '../../core/storage/settings_store.dart';
import '../../core/ui/app_refresh_indicator.dart';
import '../../core/ui/app_scrollbar.dart';
import '../../core/ui/app_toast.dart';
import '../player/player_controller.dart';
import '../player/queue_item.dart';
import '../shell/shell_bottom_area.dart';
import '../shell/shell_navigation.dart';
import 'gateway_media.dart';
import 'gateway_track_menu.dart';
import 'gateway_widgets.dart';

/// 歌单 / 榜单详情（走网关）。
///
/// 两种详情的数据源不同（`/api/playlists` 与 `/api/toplists`），曲目形状一样，
/// 所以共用一个页面，只在取数据时分开。
class GatewayCollectionPage extends ConsumerStatefulWidget {
  const GatewayCollectionPage({
    super.key,
    required this.kind,
    required this.source,
    required this.id,
    required this.name,
  });

  /// `playlist` 或 `toplist`。
  final String kind;
  final String source;
  final String id;
  final String name;

  @override
  ConsumerState<GatewayCollectionPage> createState() =>
      _GatewayCollectionPageState();
}

class _GatewayCollectionPageState extends ConsumerState<GatewayCollectionPage> {
  /// 网关单批上限 100 首；整单入库按这个粒度分批，避免一次请求过大。
  static const int _saveBatch = 100;

  final ScrollController _scrollController = ScrollController();
  final List<GatewayTrack> _songs = <GatewayTrack>[];
  int _page = 1;
  int _totalPages = 1;
  int _total = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _savingAll = false;
  String? _error;
  final Set<String> _saving = <String>{};

  /// 多选模式：长按任意一首进入，之后点行是勾选而不是播放。
  ///
  /// 之前这里只有「单曲存」和「整单存」，想存中间几首只能一首首点；
  /// 歌单一两百首时这不现实。多选解决了「只存一部分」这个最常遇到的场景。
  bool _selectionMode = false;
  final Set<String> _selected = <String>{};
  bool _batchSaving = false;

  @override
  void initState() {
    super.initState();
    unawaited(_bootstrap());
  }

  /// 等配置读盘完成再请求，理由同探索页。
  Future<void> _bootstrap() async {
    await ref.read(gatewayConfigProvider.future);
    if (!mounted) return;
    await _load(reset: true);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  bool get _isToplist => widget.kind == 'toplist';
  bool get _isAlbum => widget.kind == 'album';

  String _key(GatewayTrack track) => '${track.source}:${track.id}';

  Future<void> _load({required bool reset}) async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) return;
    if (!reset && (_loading || _loadingMore || _page >= _totalPages)) return;

    final page = reset ? 1 : _page + 1;
    setState(() {
      if (reset) {
        _loading = true;
        _error = null;
        _songs.clear();
      } else {
        _loadingMore = true;
      }
    });

    try {
      // 三个接口的返回类型不同（歌单/榜单是 record，专辑是 GatewayTrackPage），
      // 先各自取出来再归一化，避免 switch 表达式被推断成 Object。
      final List<GatewayTrack> songs;
      final int total;
      final int totalPages;
      if (_isToplist) {
        final result = await client.toplistTracks(
          source: widget.source,
          id: widget.id,
          page: page,
        );
        songs = result.songs;
        total = result.total;
        totalPages = result.totalPages;
      } else if (_isAlbum) {
        final result = await client.albumDetail(
          source: widget.source,
          id: widget.id,
          name: widget.name,
          page: page,
        );
        songs = result.songs;
        total = result.total;
        totalPages = result.totalPages;
      } else {
        final result = await client.playlistTracks(
          source: widget.source,
          id: widget.id,
          page: page,
        );
        songs = result.songs;
        total = result.total;
        totalPages = result.totalPages;
      }
      if (!mounted) return;
      setState(() {
        _songs.addAll(songs);
        _page = page;
        _total = total;
        _totalPages = totalPages <= 0 ? 1 : totalPages;
        _loading = false;
        _loadingMore = false;
      });
      // 后台探测这一页能不能播：不阻塞列表显示，结论到了再标灰。
      // 已探过的曲目在控制器里会被跳过，滚动加载只探新增的部分。
      if (ref.read(settingsProvider).autoProbeTracks) {
        unawaited(ref.read(trackProbeProvider.notifier).probe(songs));
      }
    } on GatewayException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = error.displayMessage;
      });
    }
  }

  Future<void> _play(GatewayTrack track) async {
    final music = gatewayTrackToMusicInfo(track);
    if (music == null) {
      showAppToast(
        context,
        '暂不支持该平台（${track.source}）',
        type: AppToastType.warning,
      );
      return;
    }
    // 整个歌单/榜单作为播放队列；过滤后按原位置重算被点这首的新起点。
    final clickedIndex = _songs.indexOf(track);
    final items = <QueueItem>[];
    int? startIndex;
    for (var index = 0; index < _songs.length; index++) {
      final candidateMusic = gatewayTrackToMusicInfo(_songs[index]);
      if (candidateMusic == null) continue;
      final item = QueueItem.fromMusic(candidateMusic);
      if (item == null) continue;
      if (index == clickedIndex) startIndex = items.length;
      items.add(item);
    }
    if (startIndex == null || items.isEmpty) {
      showAppToast(context, '这首歌暂时无法播放', type: AppToastType.warning);
      return;
    }
    openPlayer(context, returnLocation: '/gateway/$_kindPath');
    try {
      await ref
          .read(playerControllerProvider.notifier)
          .playQueue(
            items,
            startIndex: startIndex,
            origin: _isToplist ? '网关 · 榜单' : '网关 · 歌单',
            // 这一页只是歌单的前 100 首；把「取下一页」交给播放队列，
            // 这样播到页尾能自己续上，退出页面也不受影响。
            continuation: _queueContinuationFor(items),
          );
    } on Object catch (error) {
      if (!mounted) return;
      showAppToast(context, '$error', type: AppToastType.error);
    }
  }

  /// 给播放队列配一个「取下一页」的回调。
  ///
  /// 歌单在页面上是滚动分页的（网关一页 100 首），但播放队列拿到的是
  /// **已经加载的那几页**。不配这个回调，播到第 100 首就没有下一首了。
  ///
  /// 游标不持有页面 State：播放队列的生命周期比页面长，用户切到播放页或其他
  /// 页面之后仍要能接着取，所以只把客户端与歌单标识带过去。
  QueueContinuation? _queueContinuationFor(List<QueueItem> queue) {
    if (_page >= _totalPages) return null;
    final client = ref.read(gatewayClientProvider);
    if (client == null) return null;
    final cursor = _GatewayCollectionCursor(
      client: client,
      isToplist: _isToplist,
      source: widget.source,
      id: widget.id,
      page: _page,
      totalPages: _totalPages,
      seen: {for (final item in queue) item.id},
    );
    return cursor.next;
  }

  String get _kindPath => switch (widget.kind) {
    'toplist' => 'toplist',
    'album' => 'album',
    _ => 'playlist',
  };

  // ---- 多选 ----

  void _clearSelectionState() {
    _selectionMode = false;
    _selected.clear();
    _batchSaving = false;
  }

  void _enterSelection(GatewayTrack track) {
    if (_selectionMode) return;
    setState(() {
      _selectionMode = true;
      _selected
        ..clear()
        ..add(_key(track));
    });
  }

  void _toggleSelection(GatewayTrack track) {
    if (_batchSaving) return;
    setState(() {
      final key = _key(track);
      if (!_selected.remove(key)) _selected.add(key);
      // 取消最后一首时自动退出，避免停在「已选 0 首」的死状态。
      if (_selected.isEmpty) _selectionMode = false;
    });
  }

  bool get _allVisibleSelected =>
      _songs.isNotEmpty && _songs.every((t) => _selected.contains(_key(t)));

  void _toggleSelectAll() {
    if (_batchSaving) return;
    setState(() {
      if (_allVisibleSelected) {
        _selected.clear();
      } else {
        _selected
          ..clear()
          ..addAll(_songs.map(_key));
      }
    });
  }

  void _exitSelection() {
    if (!_selectionMode && _selected.isEmpty) return;
    setState(_clearSelectionState);
  }

  /// 批量存选中的曲目。网关单批上限 100，超过就拆开发。
  Future<void> _saveSelected() async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) return;
    final tracks = [
      for (final track in _songs)
        if (_selected.contains(_key(track))) track,
    ];
    if (tracks.isEmpty) return;

    setState(() => _batchSaving = true);
    var accepted = 0;
    var skipped = 0;
    try {
      for (var start = 0; start < tracks.length; start += _saveBatch) {
        final end = math.min(start + _saveBatch, tracks.length);
        final result = await client.saveToNas(tracks.sublist(start, end));
        accepted += result.accepted;
        skipped += result.skipped;
      }
      if (!mounted) return;
      showAppToast(
        context,
        '已加入队列 $accepted 首，跳过 $skipped 首',
        type: accepted > 0 ? AppToastType.success : AppToastType.info,
      );
      setState(_clearSelectionState);
    } on GatewayException catch (error) {
      if (!mounted) return;
      setState(() => _batchSaving = false);
      final prefix = accepted > 0 ? '已加入队列 $accepted 首，之后失败：' : '';
      showAppToast(
        context,
        '$prefix${error.displayMessage}',
        type: AppToastType.error,
      );
    }
  }

  Future<void> _saveOne(GatewayTrack track) async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) return;
    final key = _key(track);
    if (_saving.contains(key)) return;
    setState(() => _saving.add(key));
    try {
      final result = await client.saveToNas([track]);
      if (!mounted) return;
      showAppToast(
        context,
        result.accepted > 0 ? '已加入存歌队列' : '这首已经在队列里了',
        type: result.accepted > 0 ? AppToastType.success : AppToastType.info,
      );
    } on GatewayException catch (error) {
      if (!mounted) return;
      showAppToast(context, error.displayMessage, type: AppToastType.error);
    } finally {
      if (mounted) setState(() => _saving.remove(key));
    }
  }

  /// 整单存到 NAS。
  ///
  /// 先问一句再动手：一个歌单动辄上百首、占满 NAS 磁盘，误触代价太大。
  /// 确认后优先走 container（上游一次认下整单），失败再退回逐首分批 ——
  /// 用户既然点了，就要尽力把这件事做完，而不是甩一句"失败"。
  Future<void> _saveAll() async {
    final client = ref.read(gatewayClientProvider);
    if (client == null || _savingAll || _songs.isEmpty) return;

    final totalHint = _total > 0 ? _total : _songs.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('全部存到 NAS'),
        content: Text(
          '把这个歌单的 $totalHint 首全部存到 NAS？\n\n提交后在 NAS 后台排队下载，可以离开这个页面。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text('存 $totalHint 首'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _savingAll = true);

    GatewayException? containerFailure;
    try {
      final result = await client.saveContainer(
        kind: widget.kind,
        source: widget.source,
        id: widget.id,
      );
      if (!mounted) return;
      setState(() => _savingAll = false);
      showAppToast(
        context,
        _containerMessage(result),
        type: result.accepted > 0 ? AppToastType.success : AppToastType.info,
      );
      return;
    } on GatewayException catch (error) {
      // 网关明确报错（4xx/5xx、解析失败）才降级；网络断开时逐首也不会成功，
      // 但试一次的成本很低，而且能给出更具体的错误。
      containerFailure = error;
    }

    var accepted = 0;
    var skipped = 0;
    String? batchFailure;
    try {
      for (var start = 0; start < _songs.length; start += _saveBatch) {
        final end = (start + _saveBatch).clamp(0, _songs.length);
        final batch = _songs.sublist(start, end);
        final result = await client.saveToNas(batch);
        accepted += result.accepted;
        skipped += result.skipped;
      }
    } on GatewayException catch (error) {
      batchFailure = error.displayMessage;
    } finally {
      if (mounted) setState(() => _savingAll = false);
    }

    if (!mounted) return;
    if (batchFailure != null && accepted == 0) {
      showAppToast(
        context,
        '整单入队失败，逐首提交也失败了：$batchFailure',
        type: AppToastType.error,
      );
      return;
    }

    final buffer = StringBuffer('整单入队失败，已改用逐首提交：新增 $accepted 首');
    if (skipped > 0) buffer.write('，跳过 $skipped 首（已存在）');
    // 逐首提交只能覆盖已经翻到的页；没翻到的部分要说清楚，
    // 避免用户以为整单都进了队列。
    if (_total > _songs.length) buffer.write('（仅提交已加载的 ${_songs.length} 首）');
    if (batchFailure != null) {
      buffer.write('，中途失败：$batchFailure');
    } else {
      buffer.write('（原因：${containerFailure.displayMessage}）');
    }
    showAppToast(
      context,
      buffer.toString(),
      type: batchFailure == null ? AppToastType.warning : AppToastType.error,
    );
  }

  String _containerMessage(GatewayContainerResult result) {
    if (result.accepted == 0 && result.skipped > 0) {
      return '这 ${result.skipped} 首都已经在库里了';
    }
    final buffer = StringBuffer('已提交 ${result.accepted} 首到存歌队列');
    if (result.skipped > 0) buffer.write('，跳过 ${result.skipped} 首（已存在）');
    return buffer.toString();
  }

  @override
  Widget build(BuildContext context) {
    final client = ref.read(gatewayClientProvider);
    final currentId = ref.watch(
      playerControllerProvider.select((state) => state.track?.id),
    );

    if (client == null) {
      return GatewayNoticeCard(
        icon: Icons.lan_outlined,
        title: '网关未配置',
        message: '这个页面要经网关读 music-dl 的歌单。',
        actionLabel: '去设置网关',
        onAction: () => context.go('/settings/gateway'),
      );
    }

    return Column(
      children: [
        _selectionMode ? _buildSelectionHeader() : _buildHeader(client),
        Expanded(child: _buildBody(client, currentId)),
        if (_selectionMode) _buildSelectionActionBar(),
      ],
    );
  }

  /// 多选模式下的顶部条：取消 / 已选 N 首 / 全选。
  Widget _buildSelectionHeader() {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 8, 2),
      child: Row(
        children: [
          TextButton(
            onPressed: _batchSaving ? null : _exitSelection,
            child: const Text('取消'),
          ),
          Expanded(
            child: Text(
              '已选 ${_selected.length} 首',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
          ),
          TextButton(
            onPressed: _batchSaving || _songs.isEmpty ? null : _toggleSelectAll,
            child: Text(_allVisibleSelected ? '取消全选' : '全选'),
          ),
        ],
      ),
    );
  }

  /// 底部批量操作条。抬到 shell 悬浮工具条上方，否则会被导航栏盖住。
  Widget _buildSelectionActionBar() {
    final bottomGap = ShellBottomArea.contentPadding(context, 84);
    return Container(
      padding: EdgeInsets.fromLTRB(16, 8, 16, bottomGap),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(
          top: BorderSide(
            color: Theme.of(
              context,
            ).colorScheme.outlineVariant.withValues(alpha: 0.3),
          ),
        ),
      ),
      child: FilledButton.icon(
        onPressed: _batchSaving || _selected.isEmpty ? null : _saveSelected,
        icon: _batchSaving
            ? const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.download_for_offline_outlined, size: 19),
        label: Text(_batchSaving ? '正在加入队列…' : '存 ${_selected.length} 首到 NAS'),
      ),
    );
  }

  Widget _buildHeader(GatewayClient client) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final subtitle = [
      gatewaySourceLabel(widget.source),
      if (_total > 0) '$_total 首',
    ].join(' · ');
    final coverUrl = _songs.isEmpty
        ? null
        : client.coverUrl(_songs.first.coverPath);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 8, 8),
      child: Row(
        children: [
          // 封面取自首曲（歌单接口不单独返回封面），让这一页与在线歌单详情
          // 的观感一致，不再只有两行文字。
          GatewayCover(
            url: coverUrl,
            headers: client.imageHeaders,
            size: 56,
            radius: 12,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.name.isEmpty ? '未命名' : widget.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  style: textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          IconButton.filledTonal(
            key: const ValueKey('gateway-collection-play-all'),
            tooltip: '播放全部',
            onPressed: _songs.isEmpty ? null : _playAll,
            icon: const Icon(Icons.play_arrow_rounded, size: 22),
            visualDensity: VisualDensity.compact,
          ),
          IconButton(
            key: const ValueKey('gateway-collection-select'),
            tooltip: '多选',
            onPressed: _songs.isEmpty || _savingAll
                ? null
                : () => setState(() => _selectionMode = true),
            icon: const Icon(Icons.checklist_rounded, size: 21),
          ),
          IconButton(
            key: const ValueKey('gateway-collection-save-all'),
            tooltip: '全部存到 NAS',
            onPressed: _songs.isEmpty || _savingAll ? null : _saveAll,
            icon: _savingAll
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.playlist_add_check_rounded, size: 21),
          ),
        ],
      ),
    );
  }

  /// 从头开始播放整个歌单/榜单。
  Future<void> _playAll() async {
    if (_songs.isEmpty) return;
    await _play(_songs.first);
  }

  Widget _buildBody(GatewayClient client, String? currentId) {
    if (_loading) {
      if (!_isAlbum) return const Center(child: CircularProgressIndicator());
      // 专辑页上游要 40 秒以上，光转圈会让人以为卡死。
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(
              '专辑页上游较慢，可能要几十秒',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }
    if (_error != null) {
      return GatewayNoticeCard(
        icon: Icons.cloud_off_rounded,
        title: '没读到曲目',
        message: _error!,
        actionLabel: '重试',
        onAction: () => _load(reset: true),
      );
    }
    if (_songs.isEmpty) {
      return GatewayNoticeCard(
        icon: Icons.music_off_rounded,
        title: _isAlbum ? '这张专辑没有曲目' : '这个歌单是空的',
        message: _isAlbum
            ? '上游没有返回曲目，可能是专辑页解析失败，换个来源再试。'
            : '上游没有返回曲目，可能是歌单已失效，或者需要登录才能查看。',
      );
    }

    // 探测结果整页 watch 一次，避免每个行 widget 各订阅一遍。
    final probes = ref.watch(trackProbeProvider);

    return AppRefreshIndicator(
      onRefresh: () async => _load(reset: true),
      child: AppScrollbar(
        controller: _scrollController,
        child: ListView.builder(
          controller: _scrollController,
          padding: const EdgeInsets.only(bottom: 24),
          itemCount: _songs.length + (_page < _totalPages ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= _songs.length) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                unawaited(_load(reset: false));
              });
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2.2),
                  ),
                ),
              );
            }
            final track = _songs[index];
            final source = musicSourceFromGateway(track.source);
            final playing =
                source != null &&
                currentId == remoteTrackKey(source.code, track.id);
            return GatewayTrackTile(
              track: track,
              indexLabel: _isToplist ? '${index + 1}' : null,
              coverUrl: client.coverUrl(track.coverPath),
              coverHeaders: client.imageHeaders,
              playing: playing,
              unplayable: probes[gatewayTrackProbeKey(track)]?.isDead ?? false,
              saving: _saving.contains(_key(track)),
              selectionMode: _selectionMode,
              selected: _selected.contains(_key(track)),
              onTap: _selectionMode
                  ? () => _toggleSelection(track)
                  : () => _play(track),
              onLongPress: () => _enterSelection(track),
              onSave: () => _saveOne(track),
              onMore: () => showGatewayTrackMenu(
                context,
                track: track,
                saving: _saving.contains(_key(track)),
                unplayable:
                    probes[gatewayTrackProbeKey(track)]?.isDead ?? false,
                onPlay: () => _play(track),
                onSaveToNas: () => _saveOne(track),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 歌单 / 榜单的翻页游标，专供播放队列续页使用。
///
/// 与页面的 [_GatewayCollectionPageState._load] 是两个独立的读数者：
/// 页面负责「用户往下滚时把列表补长」，游标负责「播放队列见底时把下一首补上」。
/// 两边都可能取到同一页，所以这里用 [seen] 记住已经进过队列的曲目 id，
/// 重复项直接丢掉。
class _GatewayCollectionCursor {
  _GatewayCollectionCursor({
    required this.client,
    required this.isToplist,
    required this.source,
    required this.id,
    required int page,
    required int totalPages,
    required this.seen,
  }) : _page = page,
       _totalPages = totalPages;

  final GatewayClient client;
  final bool isToplist;
  final String source;
  final String id;

  /// 已经进过播放队列的曲目 id（`<音源>:<歌曲 id>`）。
  final Set<String> seen;

  int _page;
  int _totalPages;

  Future<List<QueueItem>> next() async {
    final items = <QueueItem>[];
    // 一整页可能都是「已经加载过」或「本来就没音源」的曲目：这时继续取下一页。
    // 否则补了一次却没多出一首，队列就会僵在页尾。
    while (items.isEmpty && _page < _totalPages) {
      final target = _page + 1;
      final page = isToplist
          ? await client.toplistTracks(source: source, id: id, page: target)
          : await client.playlistTracks(source: source, id: id, page: target);
      _page = target;
      if (page.totalPages > 0) _totalPages = page.totalPages;
      if (page.songs.isEmpty) {
        // 上游给了空页：认为到头了，别再问。
        _totalPages = _page;
        break;
      }
      for (final track in page.songs) {
        final music = gatewayTrackToMusicInfo(track);
        if (music == null) continue;
        final item = QueueItem.fromMusic(music);
        if (item == null) continue;
        if (!seen.add(item.id)) continue;
        items.add(item);
      }
    }
    return items;
  }
}
