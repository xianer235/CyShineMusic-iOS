import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_config.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/gateway/track_probe_controller.dart';
import '../../core/models/enums.dart';
import '../../core/storage/search_history_store.dart';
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

/// 探索全网（走网关）。
///
/// 与首页「发现」的分工：发现页是底座原有的 JS 音源平台，需要用户自己
/// 导入脚本；这里所有请求都经网关打到 music-dl，**不需要任何音源脚本**，
/// 而且每首歌旁边就有「存到 NAS」。
///
/// 上游一次只能返回一种结果（单曲或歌单），所以顶部有「单曲 / 歌单」切换。
class GatewayExplorePage extends ConsumerStatefulWidget {
  const GatewayExplorePage({super.key});

  @override
  ConsumerState<GatewayExplorePage> createState() => _GatewayExplorePageState();
}

enum _SearchKind { song, playlist, album }

class _GatewayExplorePageState extends ConsumerState<GatewayExplorePage> {
  static const Duration _debounce = Duration(milliseconds: 400);

  /// 网关单次存歌接口的上限；多选超过这个数就拆批，避免整批被拒。
  static const int _saveBatchSize = 100;

  static const List<MusicSource> _sources = [
    MusicSource.all,
    MusicSource.wy,
    MusicSource.tx,
    MusicSource.kg,
    MusicSource.kw,
    MusicSource.mg,
  ];

  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final ScrollController _scrollController = ScrollController();
  Timer? _debounceTimer;

  _SearchKind _kind = _SearchKind.song;
  MusicSource _source = MusicSource.all;
  String _query = '';

  // 搜索结果
  final List<GatewayTrack> _songs = <GatewayTrack>[];
  final List<GatewayCollection> _collections = <GatewayCollection>[];
  int _page = 1;
  int _total = 0;
  bool _hasMore = false;
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;
  String? _errorTitle;

  // 首页（无关键词时）
  List<GatewayToplistGroup> _toplists = const <GatewayToplistGroup>[];
  List<GatewayCollection> _recommend = const <GatewayCollection>[];
  // 平台账号里收藏的歌单（A5）。只有 music-dl 侧配了 Cookie、上游登录态
  // 有效时才非空；取不到不算错误，整块隐藏。
  List<GatewayCollection> _userPlaylists = const <GatewayCollection>[];
  // 首帧就是加载态：配置读盘期间不该闪一下「没有推荐内容」。
  bool _homeLoading = true;
  String? _homeError;

  /// 正在提交「存到 NAS」的曲目（source:id），避免重复点击。
  final Set<String> _saving = <String>{};

  /// 多选模式：进入后行点击改为勾选，底部出现批量操作栏。
  bool _selectionMode = false;
  final Set<String> _selected = <String>{};
  bool _batchSaving = false;

  @override
  void initState() {
    super.initState();
    // 历史 chips 只在「有焦点且没输入」时出现，焦点变化要触发重建。
    _searchFocus.addListener(_handleSearchFocusChanged);
    unawaited(_bootstrap());
  }

  void _handleSearchFocusChanged() {
    if (mounted) setState(() {});
  }

  /// 配置是异步读出来的，initState 那一刻 provider 多半还是 null。
  /// 等配置落定再拉首页，否则会白跑一次、页面停在"没有推荐内容"。
  Future<void> _bootstrap() async {
    await ref.read(gatewayConfigProvider.future);
    if (!mounted) return;
    await _loadHome();
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _searchFocus
      ..removeListener(_handleSearchFocusChanged)
      ..dispose();
    _scrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  bool get _searching => _query.isNotEmpty;

  String _key(GatewayTrack track) => '${track.source}:${track.id}';

  void _handleQueryChanged(String value) {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_debounce, () {
      final next = value.trim();
      if (next == _query) return;
      if (next.isEmpty) {
        setState(() {
          _query = '';
          _clearSelectionState();
          _songs.clear();
          _collections.clear();
          _total = 0;
          _hasMore = false;
          _error = null;
          _errorTitle = null;
        });
        return;
      }
      setState(() {
        _clearSelectionState();
        _query = next;
      });
      // 防抖后关键词真的变了才算一次搜索，这时才落历史，避免把
      // 输入过程中的每个半截词都记下来。
      unawaited(ref.read(searchHistoryProvider.notifier).record(next));
      unawaited(_search(reset: true));
    });
  }

  /// 回车或点历史 chip 的路径：立即搜，并把这个词提到历史最前。
  void _submitQuery(String raw) {
    _debounceTimer?.cancel();
    final next = raw.trim();
    if (_searchController.text != next) {
      _searchController.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: next.length),
      );
    }
    _searchFocus.unfocus();
    if (next.isEmpty) {
      setState(() {
        _query = '';
        _clearSelectionState();
        _songs.clear();
        _collections.clear();
        _total = 0;
        _hasMore = false;
        _error = null;
        _errorTitle = null;
      });
      return;
    }
    setState(() {
      _clearSelectionState();
      _query = next;
    });
    unawaited(ref.read(searchHistoryProvider.notifier).record(next));
    unawaited(_search(reset: true));
  }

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
    setState(() {
      final key = _key(track);
      if (!_selected.remove(key)) _selected.add(key);
      // 取消最后一首时自动退出，避免停在「已选 0 首」的死状态。
      if (_selected.isEmpty) _selectionMode = false;
    });
  }

  void _exitSelection() {
    if (!_selectionMode && _selected.isEmpty) return;
    setState(_clearSelectionState);
  }

  /// 424 是网关明确告知「上游页面没解析出来」，跟网络/令牌无关，
  /// 笼统说「搜索失败」会让用户白折腾，这里直接给出该做的事。
  String _describeSearchError(GatewayException error) {
    if (error.statusCode == 424) {
      final suffix = error.requestId == null ? '' : '（请求号 ${error.requestId}）';
      return '音乐源页面结构变了，需要更新网关。把网关镜像更新到最新版后再试。$suffix';
    }
    return error.displayMessage;
  }

  /// 批量存选中的曲目。网关单批上限 100，超过就拆开发，
  /// 累加每批的 accepted / skipped 后一次性汇报。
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
      for (var start = 0; start < tracks.length; start += _saveBatchSize) {
        final end = math.min(start + _saveBatchSize, tracks.length);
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

  Future<void> _loadHome() async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) return;
    setState(() {
      _homeLoading = true;
      _homeError = null;
    });
    try {
      // 三路并发拿，谁失败都不影响另外两路：
      // · 榜单页 594KB，本来就慢；
      // · 我的歌单依赖上游登录态，没配 Cookie 时上游会直接报错，不能把
      //   整页拖成「没读到推荐和榜单」。
      final results = await Future.wait<Object>([
        client.recommend(),
        client.toplists(),
        client.userPlaylists().catchError((_) => const <GatewayCollection>[]),
      ]);
      if (!mounted) return;
      setState(() {
        _recommend = results[0] as List<GatewayCollection>;
        _toplists = results[1] as List<GatewayToplistGroup>;
        _userPlaylists = results[2] as List<GatewayCollection>;
        _homeLoading = false;
      });
    } on GatewayException catch (error) {
      if (!mounted) return;
      setState(() {
        _homeLoading = false;
        _homeError = error.displayMessage;
      });
    }
  }

  Future<void> _search({required bool reset}) async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) return;
    if (!reset && (_loading || _loadingMore || !_hasMore)) return;

    final page = reset ? 1 : _page + 1;
    setState(() {
      if (reset) {
        _loading = true;
        _error = null;
        _errorTitle = null;
        _songs.clear();
        _collections.clear();
        _total = 0;
        _hasMore = false;
      } else {
        _loadingMore = true;
      }
    });

    try {
      final result = await client.search(
        query: _query,
        type: switch (_kind) {
          _SearchKind.song => 'song',
          _SearchKind.playlist => 'playlist',
          _SearchKind.album => 'album',
        },
        sources: _source == MusicSource.all
            ? const []
            : [gatewaySourceCode(_source)],
        page: page,
      );
      if (!mounted) return;
      setState(() {
        _songs.addAll(result.songs);
        _collections.addAll(result.collections);
        _page = page;
        _total = result.total;
        _hasMore = result.hasMore;
        _loading = false;
        _loadingMore = false;
      });
    } on GatewayException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _errorTitle = error.statusCode == 424 ? '需要更新网关' : '搜索失败';
        _error = _describeSearchError(error);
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
    // 当前搜索结果整体入队；过滤掉无法解析的条目后，按原位置重算起点，
    // 不能沿用列表索引（过滤会让索引位移）。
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
    openPlayer(context, returnLocation: '/gateway');
    try {
      await ref
          .read(playerControllerProvider.notifier)
          .playQueue(items, startIndex: startIndex, origin: '网关 · 搜索');
    } on Object catch (error) {
      if (!mounted) return;
      showAppToast(context, '$error', type: AppToastType.error);
    }
  }

  Future<void> _save(GatewayTrack track) async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) return;
    final key = _key(track);
    if (_saving.contains(key)) return;
    setState(() => _saving.add(key));
    try {
      final result = await client.saveToNas([track]);
      if (!mounted) return;
      final skipped = result.skipped > 0 ? '，${result.skipped} 首已在队列' : '';
      showAppToast(
        context,
        '已加入存歌队列：${result.accepted} 首$skipped',
        type: result.accepted > 0 ? AppToastType.success : AppToastType.info,
      );
    } on GatewayException catch (error) {
      if (!mounted) return;
      showAppToast(context, error.displayMessage, type: AppToastType.error);
    } finally {
      if (mounted) setState(() => _saving.remove(key));
    }
  }

  void _openCollection(String kind, String source, String id, String name) {
    final uri = Uri(
      path: '/gateway/$kind',
      queryParameters: {'source': source, 'id': id, 'name': name},
    );
    context.go(uri.toString());
  }

  @override
  Widget build(BuildContext context) {
    final configAsync = ref.watch(gatewayConfigProvider);
    final config = configAsync.valueOrNull;
    if (config == null) {
      if (configAsync.hasError) {
        return GatewayNoticeCard(
          icon: Icons.error_outline_rounded,
          title: '读取网关配置失败',
          message: '${configAsync.error}',
          actionLabel: '去设置网关',
          onAction: () => context.go('/settings/gateway'),
        );
      }
      return const Center(child: CircularProgressIndicator());
    }
    if (!config.isConfigured) {
      return GatewayNoticeCard(
        icon: Icons.lan_outlined,
        title: '还没有连接网关',
        message: '探索全网要经过网关查 music-dl。填好地址和令牌后，这里就能搜歌、看榜单，并一键存到服务器库。',
        actionLabel: '去设置网关',
        onAction: () => context.go('/settings/gateway'),
      );
    }

    final history = ref.watch(searchHistoryProvider);
    return Column(
      children: [
        if (_selectionMode)
          _buildSelectionHeader()
        else ...[
          _buildSearchBar(),
          if (history.isNotEmpty) _buildHistoryArea(history),
          _buildFilterRow(),
        ],
        if (!_selectionMode && _searching) _buildSearchSummary(),
        Expanded(child: _searching ? _buildSearchBody() : _buildHomeBody()),
        if (_selectionMode) _buildSelectionActionBar(),
      ],
    );
  }

  /// 多选模式下顶部的「取消 / 已选 N 首」条，替代搜索栏。
  /// 标题栏本身归 shell 所有，这里用页面内的条来表达同样的信息。
  Widget _buildSelectionHeader() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 6, 16, 6),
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
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          // 与左侧「取消」等宽，让标题保持在视觉正中。
          const SizedBox(width: 64),
        ],
      ),
    );
  }

  /// 底部批量操作栏。要抬到 shell 悬浮工具条上方，否则会被导航栏盖住。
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
        label: Text(_batchSaving ? '正在加入队列…' : '存 ${_selected.length} 首到服务器库'),
      ),
    );
  }

  /// 只在「输入框有焦点且内容为空」时露出历史。用 ValueListenableBuilder
  /// 单独跟随输入内容，避免为了几枚 chips 在每次击键时重建整个列表。
  Widget _buildHistoryArea(List<String> history) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _searchController,
      builder: (context, value, _) {
        if (!_searchFocus.hasFocus || value.text.trim().isNotEmpty) {
          return const SizedBox.shrink();
        }
        return _buildHistoryPanel(history);
      },
    );
  }

  /// 搜索框下方的最近搜索。删除和清空都直接生效，不弹确认——
  /// 历史不是重要数据，多一步确认反而碍事。
  Widget _buildHistoryPanel(List<String> history) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 8, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '最近搜索',
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              TextButton(
                onPressed: () =>
                    unawaited(ref.read(searchHistoryProvider.notifier).clear()),
                child: const Text('清空'),
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final keyword in history)
                GestureDetector(
                  key: ValueKey('search-history-$keyword'),
                  // 小叉之外再给一个长按删除，单手操作更容易。
                  onLongPress: () => unawaited(
                    ref.read(searchHistoryProvider.notifier).remove(keyword),
                  ),
                  child: InputChip(
                    label: Text(keyword),
                    visualDensity: VisualDensity.compact,
                    labelStyle: Theme.of(context).textTheme.labelMedium,
                    onPressed: () => _submitQuery(keyword),
                    onDeleted: () => unawaited(
                      ref.read(searchHistoryProvider.notifier).remove(keyword),
                    ),
                    deleteButtonTooltipMessage: '删除这条记录',
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
        ],
      ),
    );
  }

  Widget _buildSearchBar() {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 4),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _searchController,
              focusNode: _searchFocus,
              onChanged: _handleQueryChanged,
              onSubmitted: _submitQuery,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: switch (_kind) {
                  _SearchKind.song => '搜歌名、歌手、专辑',
                  _SearchKind.playlist => '搜歌单',
                  _SearchKind.album => '搜专辑名或歌手',
                },
                isDense: true,
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                // 输入框自己不会因为文字变化重建，用 ValueListenableBuilder
                // 单独驱动清空按钮的出现与消失。
                suffixIcon: ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _searchController,
                  builder: (context, value, _) {
                    if (value.text.isEmpty) return const SizedBox.shrink();
                    return IconButton(
                      tooltip: '清空',
                      onPressed: () {
                        _searchController.clear();
                        _handleQueryChanged('');
                      },
                      icon: const Icon(Icons.close_rounded, size: 18),
                    );
                  },
                ),
                filled: true,
                fillColor: scheme.surfaceContainerHighest.withValues(
                  alpha: 0.45,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
              ),
            ),
          ),
          // 单曲 / 歌单二选一是上游限制：一次只解析一种页面。
          PopupMenuButton<_SearchKind>(
            tooltip: '搜索类型',
            initialValue: _kind,
            onSelected: (value) {
              if (value == _kind) return;
              setState(() {
                _kind = value;
                _clearSelectionState();
              });
              if (_query.isNotEmpty) unawaited(_search(reset: true));
            },
            itemBuilder: (context) => const [
              PopupMenuItem(value: _SearchKind.song, child: Text('搜单曲')),
              PopupMenuItem(value: _SearchKind.playlist, child: Text('搜歌单')),
              PopupMenuItem(value: _SearchKind.album, child: Text('搜专辑')),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  Text(
                    switch (_kind) {
                      _SearchKind.song => '单曲',
                      _SearchKind.playlist => '歌单',
                      _SearchKind.album => '专辑',
                    },
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  Icon(
                    Icons.arrow_drop_down_rounded,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          IconButton(
            tooltip: '存歌队列',
            onPressed: () => context.go('/gateway/downloads'),
            icon: const Icon(Icons.downloading_rounded),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterRow() {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 40,
      child: Row(
        children: [
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(left: 14),
              children: [
                for (final source in _sources)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: ChoiceChip(
                      label: Text(source.label),
                      selected: _source == source,
                      visualDensity: VisualDensity.compact,
                      labelStyle: Theme.of(context).textTheme.labelMedium,
                      onSelected: (_) {
                        if (_source == source) return;
                        setState(() {
                          _source = source;
                          _clearSelectionState();
                        });
                        if (_query.isNotEmpty) unawaited(_search(reset: true));
                      },
                    ),
                  ),
              ],
            ),
          ),
          // 「分类」固定在右侧，不跟着平台横滑。
          //
          // 以前它接在 chip 列表末尾，屏宽不够时被五个平台挤到屏幕外——
          // 用户既看不见、也想不到要往右滑，等于没有入口。
          Container(
            width: 1,
            height: 18,
            margin: const EdgeInsets.only(left: 6, right: 8),
            color: scheme.outlineVariant,
          ),
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: ActionChip(
              key: const ValueKey('gateway-categories-entry'),
              avatar: const Icon(Icons.grid_view_rounded, size: 15),
              label: const Text('分类'),
              visualDensity: VisualDensity.compact,
              labelStyle: Theme.of(context).textTheme.labelMedium,
              tooltip: '按平台逛歌单分类',
              onPressed: () => context.go('/gateway/categories'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchSummary() {
    final scheme = Theme.of(context).colorScheme;
    final buffer = StringBuffer();
    if (_total > 0) buffer.write('共 $_total 条');
    if (_loading) {
      if (buffer.isNotEmpty) buffer.write(' · ');
      buffer.write('搜索中');
      // 歌单与专辑要等上游渲染整页，比单曲慢一个量级，先说清楚免得用户以为卡死。
      if (_kind == _SearchKind.playlist) {
        buffer.write('，歌单搜索较慢，可能要十几秒');
      } else if (_kind == _SearchKind.album) {
        buffer.write('，专辑搜索较慢，可能要几十秒');
      }
    }
    if (buffer.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 4),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          buffer.toString(),
          style: Theme.of(
            context,
          ).textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ),
    );
  }

  Widget _buildSearchBody() {
    if (_loading) {
      if (_kind == _SearchKind.playlist || _kind == _SearchKind.album) {
        final isAlbum = _kind == _SearchKind.album;
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(
                isAlbum ? '专辑搜索比较慢，可能要几十秒' : '歌单搜索比较慢，可能要十几秒',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        );
      }
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return GatewayNoticeCard(
        icon: Icons.cloud_off_rounded,
        title: _errorTitle ?? '搜索失败',
        message: _error!,
        actionLabel: '重试',
        onAction: () => _search(reset: true),
        secondaryLabel: '检查网关设置',
        onSecondary: () => context.go('/settings/gateway'),
      );
    }
    if (_kind == _SearchKind.playlist || _kind == _SearchKind.album) {
      final isAlbum = _kind == _SearchKind.album;
      if (_collections.isEmpty) {
        return GatewayNoticeCard(
          icon: isAlbum ? Icons.album_outlined : Icons.queue_music_rounded,
          title: isAlbum ? '没搜到专辑' : '没搜到歌单',
          message: isAlbum
              ? '换个关键词试试。专辑搜索要等上游渲染整页，第一次可能要几十秒。'
              : '换个关键词试试。歌单搜索比单曲慢，第一次可能要等十几秒。',
        );
      }
      return _buildCollectionGrid(_collections);
    }
    if (_songs.isEmpty) {
      return const GatewayNoticeCard(
        icon: Icons.search_off_rounded,
        title: '没搜到',
        message: '换个关键词，或者把平台切到「全部」再试一次。',
      );
    }
    return _buildSongList();
  }

  Widget _buildSongList() {
    final client = ref.read(gatewayClientProvider);
    final currentId = ref.watch(
      playerControllerProvider.select((state) => state.track?.id),
    );
    final probes = ref.watch(trackProbeProvider);

    return AppRefreshIndicator(
      onRefresh: () async => _search(reset: true),
      child: AppScrollbar(
        controller: _scrollController,
        child: ListView.builder(
          controller: _scrollController,
          padding: const EdgeInsets.only(bottom: 24),
          itemCount: _songs.length + (_hasMore ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= _songs.length) {
              // 滚到底自动续页，省掉一个「加载更多」按钮。
              WidgetsBinding.instance.addPostFrameCallback((_) {
                unawaited(_search(reset: false));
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
                currentId == '${source.code}:${track.id}:remote';
            return GatewayTrackTile(
              track: track,
              coverUrl: client?.coverUrl(track.coverPath),
              coverHeaders: client?.imageHeaders,
              playing: playing,
              saving: _saving.contains(_key(track)),
              selectionMode: _selectionMode,
              selected: _selected.contains(_key(track)),
              // 多选时整行点击是勾选；单击仍然播放，长按进入多选。
              onTap: _selectionMode
                  ? () => _toggleSelection(track)
                  : () => _play(track),
              onLongPress: () => _enterSelection(track),
              onSave: () => _save(track),
              onMore: () => showGatewayTrackMenu(
                context,
                track: track,
                saving: _saving.contains(_key(track)),
                unplayable:
                    probes[gatewayTrackProbeKey(track)]?.isDead ?? false,
                onPlay: () => _play(track),
                onSaveToNas: () => _save(track),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildCollectionGrid(List<GatewayCollection> items) {
    final client = ref.read(gatewayClientProvider);
    return AppRefreshIndicator(
      onRefresh: () async => _search(reset: true),
      child: AppScrollbar(
        controller: _scrollController,
        child: GridView.builder(
          controller: _scrollController,
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            crossAxisSpacing: 14,
            mainAxisSpacing: 16,
            childAspectRatio: 0.68,
          ),
          itemCount: items.length + (_hasMore ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= items.length) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                unawaited(_search(reset: false));
              });
              return const Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                ),
              );
            }
            final item = items[index];
            return GatewayCollectionCard(
              name: item.name,
              coverUrl: client?.coverUrl(item.coverPath),
              coverHeaders: client?.imageHeaders,
              subtitle: _collectionSubtitle(item),
              onTap: () => _openCollection(
                _kind == _SearchKind.album ? 'album' : 'playlist',
                item.source,
                item.id,
                item.name,
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildHomeBody() {
    if (_homeLoading) return const Center(child: CircularProgressIndicator());
    if (_homeError != null) {
      return GatewayNoticeCard(
        icon: Icons.explore_off_rounded,
        title: '没读到推荐和榜单',
        message: _homeError!,
        actionLabel: '重试',
        onAction: _loadHome,
      );
    }
    if (_recommend.isEmpty && _toplists.isEmpty && _userPlaylists.isEmpty) {
      return const GatewayNoticeCard(
        icon: Icons.travel_explore_rounded,
        title: '没有推荐内容',
        message: 'music-dl 还没返回推荐或榜单。直接在上方搜歌名也能用。',
      );
    }

    return AppRefreshIndicator(
      onRefresh: _loadHome,
      child: AppScrollbar(
        controller: _scrollController,
        child: ListView(
          controller: _scrollController,
          padding: const EdgeInsets.only(top: 4, bottom: 28),
          children: [
            if (_userPlaylists.isNotEmpty) ...[
              const _SectionTitle('我的歌单'),
              _horizontalCollections(_userPlaylists),
            ],
            if (_recommend.isNotEmpty) ...[
              const _SectionTitle('推荐歌单'),
              _horizontalCollections(_recommend),
            ],
            for (final group in _toplists)
              if (group.items.isNotEmpty) ...[
                _SectionTitle('${group.name}榜单'),
                _horizontalToplists(group),
              ],
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
              child: Text(
                '点右侧按钮把单曲存到服务器库；搜索结果里长按曲目可多选批量存；歌单详情里能整单入库。',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _horizontalCollections(List<GatewayCollection> items) {
    final client = ref.read(gatewayClientProvider);
    return SizedBox(
      height: 196,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 12),
        itemBuilder: (context, index) {
          final item = items[index];
          return SizedBox(
            width: 118,
            child: GatewayCollectionCard(
              name: item.name,
              coverUrl: client?.coverUrl(item.coverPath),
              coverHeaders: client?.imageHeaders,
              subtitle: _collectionSubtitle(item),
              onTap: () => _openCollection(
                _kind == _SearchKind.album ? 'album' : 'playlist',
                item.source,
                item.id,
                item.name,
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _horizontalToplists(GatewayToplistGroup group) {
    final client = ref.read(gatewayClientProvider);
    return SizedBox(
      height: 196,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: group.items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 12),
        itemBuilder: (context, index) {
          final item = group.items[index];
          return SizedBox(
            width: 118,
            child: GatewayCollectionCard(
              name: item.name,
              coverUrl: client?.coverUrl(item.coverPath),
              coverHeaders: client?.imageHeaders,
              subtitle: item.updateFrequency?.isNotEmpty == true
                  ? item.updateFrequency!
                  : gatewaySourceLabel(item.source),
              onTap: () =>
                  _openCollection('toplist', item.source, item.id, item.name),
            ),
          );
        },
      ),
    );
  }

  String _collectionSubtitle(GatewayCollection item) {
    // 与搜索结果一致：作者在前、平台在后，先看这是谁的专辑/歌单。
    final parts = <String>[
      if (item.creator.isNotEmpty) item.creator,
      gatewaySourceLabel(item.source),
      if (item.trackCount > 0) '${item.trackCount} 首',
    ];
    return parts.join(' · ');
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
      child: Text(
        title,
        style: Theme.of(
          context,
        ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
      ),
    );
  }
}
