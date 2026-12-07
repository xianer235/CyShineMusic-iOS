import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_config.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/models/enums.dart';
import '../../core/models/music_info.dart';
import '../../core/ui/app_refresh_indicator.dart';
import '../../core/ui/app_scrollbar.dart';
import '../../core/ui/app_toast.dart';
import '../../core/ui/cover_placeholder.dart';
import '../../core/ui/track_row.dart';
import '../gateway/gateway_widgets.dart';
import '../offline/offline_downloader.dart';
import '../offline/offline_models.dart';
import '../offline/offline_store.dart';
import '../player/player_controller.dart';
import '../player/queue_item.dart';
import '../shell/shell_navigation.dart';
import '../songs/widgets/library_action_strip.dart';
import '../songs/widgets/library_chrome.dart';
import '../songs/widgets/library_scope_switch.dart';
import 'widgets/nas_track_actions_sheet.dart';

/// 把网关曲目翻译成播放器认识的 [MusicInfo]。
///
/// 音质按源文件后缀推断 —— 网关不转码，文件是什么就是什么。
MusicInfo nasTrackToMusicInfo(NasTrack track) {
  final quality = switch (track.ext?.toLowerCase()) {
    'flac' => Quality.flac,
    'ape' => Quality.ape,
    'wav' => Quality.wav,
    _ => Quality.k320,
  };
  return MusicInfo(
    id: track.id,
    name: track.title,
    singer: track.artist,
    source: MusicSource.nas,
    interval: track.intervalLabel,
    meta: MusicMeta(
      songId: track.id,
      albumName: track.album,
      qualitys: [QualityOption(type: quality)],
      raw: <String, dynamic>{
        if (track.filename != null) 'filename': track.filename,
        if (track.ext != null) 'ext': track.ext,
      },
    ),
    raw: <String, dynamic>{
      'album': track.album,
      'filename': track.filename,
      // 播放页/锁屏需要无头封面地址：播放器拿得到网关令牌，会在播放时
      // 用这个路径现签一个，列表页不需要额外传参。
      if (track.coverPath != null && track.coverPath!.isNotEmpty)
        'coverPath': track.coverPath,
    },
  );
}

/// 与 [PlayerTrack.fromMusic] 生成的 id 保持一致（`来源:曲目:remote`）。
String _playerTrackId(String trackId) =>
    '${MusicSource.nas.code}:$trackId:remote';

/// NAS 曲库的三种视图。
///
/// 网关只提供"列表 + 关键字"，没有聚合接口；按歌手/专辑看要客户端自己
/// 归并。归并完点某个名字再回落到 `q=` 过滤，保证和搜索走同一条路。
enum _NasView { all, artist, album }

enum _NasGroupKind { artist, album }

/// 一个歌手 / 专辑分组。
class _NasGroup {
  const _NasGroup({
    required this.kind,
    required this.name,
    required this.count,
  });

  final _NasGroupKind kind;
  final String name;
  final int count;

  String get label => kind == _NasGroupKind.artist ? '歌手' : '专辑';
}

/// 把曲目按歌手或专辑归并，数量多的排前面。
///
/// 歌手字段原样当作一个分组（"A/B" 算一个），不按分隔符拆：
/// 分隔符各平台写法不同，拆错比不拆更难解释。
List<_NasGroup> _groupTracks(List<NasTrack> tracks, _NasGroupKind kind) {
  final counts = <String, int>{};
  for (final track in tracks) {
    final name = switch (kind) {
      _NasGroupKind.artist => track.displayArtist,
      _NasGroupKind.album => track.album.isEmpty ? '未知专辑' : track.album,
    };
    counts[name] = (counts[name] ?? 0) + 1;
  }
  final groups = counts.entries
      .map(
        (entry) => _NasGroup(kind: kind, name: entry.key, count: entry.value),
      )
      .toList();
  groups.sort((a, b) {
    final byCount = b.count.compareTo(a.count);
    return byCount != 0 ? byCount : a.name.compareTo(b.name);
  });
  return groups;
}

/// NAS 音乐库（网关 `/api/library/tracks`）。
///
/// 与 SongsPage 的分工：那边扫本机文件（`dart:io`），这边读 music-dl 里
/// 已经存进 NAS 的曲目，列表和音频都走 HTTP。
///
/// 数据量按上千首设计：分页加载，搜索交给网关做全库过滤
/// （不受"已加载几页"限制）。
class NasLibraryPage extends ConsumerStatefulWidget {
  const NasLibraryPage({super.key});

  @override
  ConsumerState<NasLibraryPage> createState() => _NasLibraryPageState();
}

class _NasLibraryPageState extends ConsumerState<NasLibraryPage> {
  static const int _pageSize = 100;
  static const Duration _searchDebounce = Duration(milliseconds: 350);

  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final List<NasTrack> _tracks = <NasTrack>[];

  Timer? _debounceTimer;
  int _total = 0;
  bool _hasMore = false;
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;
  String _query = '';

  _NasView _view = _NasView.all;

  /// 聚合视图里点开的分组。非空时列表显示该分组的曲目。
  _NasGroup? _groupFilter;
  List<_NasGroup> _groups = <_NasGroup>[];
  bool _groupsLoading = false;
  String? _groupsError;
  bool _groupsTruncated = false;

  /// 分组请求序号。切视图时自增，晚到的旧结果直接丢弃，
  /// 否则从「按歌手」快速切到「按专辑」会看到歌手分组配专辑标题。
  int _groupsRequest = 0;

  /// 重新扫描是异步任务，点了只代表"已排队"，不能立刻刷新列表。
  bool _reindexing = false;

  /// 搜索框默认收起，点顶栏放大镜就地展开——和本机/离线同一个入口，
  /// 不再让 NAS 独占一整条搜索框。
  bool _searchVisible = false;
  final FocusNode _searchFocusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_handleScroll);
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _scrollController.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  void _clearSearch() {
    _searchController.clear();
    _debounceTimer?.cancel();
    if (_query.isEmpty) return;
    setState(() => _query = '');
    unawaited(_load(reset: true));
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
    if (_query.isEmpty) return;
    _searchController.clear();
    _debounceTimer?.cancel();
    setState(() {
      _query = '';
      _groupFilter = null;
    });
    unawaited(_load(reset: true));
  }

  Future<void> _bootstrap() async {
    final config = await ref.read(gatewayConfigProvider.future);
    if (!mounted || !config.isConfigured) return;
    await _load(reset: true);
  }

  void _handleScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 320) {
      unawaited(_load(reset: false));
    }
  }

  void _handleQueryChanged(String value) {
    // 手输关键字即视为放弃分组筛选，否则两种过滤叠加用户看不懂结果。
    if (_groupFilter != null) {
      setState(() => _groupFilter = null);
    }
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_searchDebounce, () {
      final next = value.trim();
      if (next == _query) return;
      _query = next;
      unawaited(_load(reset: true));
    });
  }

  /// 当前真正发给网关的关键字：分组筛选优先于搜索框。
  String get _effectiveQuery => _groupFilter?.name ?? _query;

  void _switchView(_NasView view) {
    if (view == _view) return;
    setState(() {
      _view = view;
      _groupFilter = null;
    });
    if (view == _NasView.all) {
      unawaited(_load(reset: true));
    } else {
      unawaited(_loadGroups());
    }
  }

  /// 聚合视图：把曲库翻完后在本地归并。
  ///
  /// 网关单页最大 500，库大时要翻多页；这里限一个总量上限，
  /// 免得 NAS 上几万首时一直转圈。超出时界面会说明"只统计了前 N 首"。
  Future<void> _loadGroups() async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) return;
    final request = ++_groupsRequest;
    final kind = _view == _NasView.artist
        ? _NasGroupKind.artist
        : _NasGroupKind.album;
    setState(() {
      _groupsLoading = true;
      _groupsError = null;
    });

    const int pageSize = 500;
    const int maxTracks = 10000;
    final collected = <NasTrack>[];
    var offset = 0;
    var truncated = false;
    try {
      while (true) {
        final page = await client.libraryTracks(
          offset: offset,
          limit: pageSize,
        );
        if (!mounted || request != _groupsRequest) return;
        collected.addAll(page.tracks);
        if (!page.hasMore || page.tracks.isEmpty) break;
        offset += page.tracks.length;
        if (collected.length >= maxTracks) {
          truncated = true;
          break;
        }
      }
    } on GatewayException catch (error) {
      if (!mounted || request != _groupsRequest) return;
      setState(() {
        _groupsLoading = false;
        _groupsError = error.displayMessage;
      });
      return;
    }
    if (!mounted || request != _groupsRequest) return;
    setState(() {
      _groups = _groupTracks(collected, kind);
      _groupsTruncated = truncated;
      _groupsLoading = false;
      _groupsError = null;
    });
  }

  void _openGroup(_NasGroup group) {
    setState(() => _groupFilter = group);
    unawaited(_load(reset: true));
  }

  void _exitGroup() {
    setState(() => _groupFilter = null);
  }

  /// 把当前列表（整库或某个分组）全部排进离线队列。
  Future<void> _enqueueVisible() async {
    if (_tracks.isEmpty) return;
    final label = _groupFilter == null ? '当前列表' : _groupFilter!.name;
    final count = _tracks.length;
    final accepted = await ref.read(offlineDownloaderProvider).enqueue(_tracks);
    if (!mounted) return;
    showAppToast(
      context,
      accepted
          ? '已加入下载队列：$label（$count 首）'
          : '当前用的是蜂窝网络，整组下载已跳过（设置里可关闭「仅 Wi-Fi 下载」）',
      type: accepted ? AppToastType.info : AppToastType.warning,
    );
  }

  /// 让 NAS 重新扫描曲库。上游是异步任务，这里只能确认"已受理"。
  Future<void> _triggerReindex() async {
    final client = ref.read(gatewayClientProvider);
    if (client == null || _reindexing) return;
    setState(() => _reindexing = true);
    try {
      await client.refreshLibrary();
      if (!mounted) return;
      showAppToast(context, '已触发重新扫描，稍后下拉刷新查看', type: AppToastType.success);
    } on GatewayException catch (error) {
      if (!mounted) return;
      showAppToast(context, error.displayMessage, type: AppToastType.error);
    } finally {
      if (mounted) setState(() => _reindexing = false);
    }
  }

  Future<void> _load({required bool reset}) async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) return;
    if (!reset && (_loadingMore || _loading || !_hasMore)) return;

    setState(() {
      if (reset) {
        _loading = true;
        _error = null;
      } else {
        _loadingMore = true;
      }
    });

    try {
      final page = await client.libraryTracks(
        offset: reset ? 0 : _tracks.length,
        limit: _pageSize,
        query: _effectiveQuery.isEmpty ? null : _effectiveQuery,
      );
      if (!mounted) return;
      setState(() {
        if (reset) _tracks.clear();
        _tracks.addAll(page.tracks);
        _total = page.total;
        _hasMore = page.hasMore;
        _loading = false;
        _loadingMore = false;
      });
    } on GatewayException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = error.displayMessage;
      });
    }
  }

  Future<void> _play(NasTrack track) async {
    // 把「用户点击时看到的整个列表」交给队列，播放页的上一首/下一首
    // 才能在离开本页后继续可用。过滤掉不可播项会改变索引，所以按
    // 原列表位置算出它在过滤后队列里的新起点。
    final clickedIndex = _tracks.indexOf(track);
    final items = <QueueItem>[];
    int? startIndex;
    for (var index = 0; index < _tracks.length; index++) {
      final item = QueueItem.fromMusic(nasTrackToMusicInfo(_tracks[index]));
      if (item == null) continue;
      if (index == clickedIndex) startIndex = items.length;
      items.add(item);
    }
    if (startIndex == null || items.isEmpty) {
      showAppToast(context, '这首歌暂时无法播放', type: AppToastType.warning);
      return;
    }
    openPlayer(context, returnLocation: '/nas');
    try {
      await ref
          .read(playerControllerProvider.notifier)
          .playQueue(
            items,
            startIndex: startIndex,
            origin: _groupFilter == null
                ? 'NAS · 曲库'
                : 'NAS · ${_groupFilter!.name}',
          );
    } on Object catch (error) {
      if (!mounted) return;
      showAppToast(context, '$error', type: AppToastType.error);
    }
  }

  /// 播放当前列表：顺序或随机。和 [_play] 一样把「用户看到的整列」交给队列。
  Future<void> _playVisible({required bool shuffle}) async {
    if (_tracks.isEmpty) return;
    final source = shuffle ? ([..._tracks]..shuffle(math.Random())) : _tracks;
    final items = <QueueItem>[];
    for (final track in source) {
      final item = QueueItem.fromMusic(nasTrackToMusicInfo(track));
      if (item != null) items.add(item);
    }
    if (items.isEmpty) {
      showAppToast(context, '这些歌暂时都无法播放', type: AppToastType.warning);
      return;
    }
    openPlayer(context, returnLocation: '/nas');
    try {
      await ref
          .read(playerControllerProvider.notifier)
          .playQueue(
            items,
            startIndex: 0,
            origin: _groupFilter == null
                ? 'NAS · 曲库'
                : 'NAS · ${_groupFilter!.name}',
          );
    } on Object catch (error) {
      if (!mounted) return;
      showAppToast(context, '$error', type: AppToastType.error);
    }
  }

  /// 列表上方那一行的说明文字（原来单独的统计条，现在并进操作行）。
  String? get _summaryLabel {
    if (_loading) return '加载中';
    if (_tracks.isEmpty) return null;
    final buffer = StringBuffer('共 $_total 首');
    if (_effectiveQuery.isNotEmpty) buffer.write(' · 匹配');
    if (_tracks.length < _total) buffer.write(' · 已加载 ${_tracks.length}');
    return buffer.toString();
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
        message: 'NAS 音乐库通过网关读取。填好网关地址和令牌，这里就会列出你存进 NAS 的歌。',
        actionLabel: '去设置网关',
        onAction: () => context.go('/settings/gateway'),
      );
    }

    // 顶栏的三个入口（标题 / 放大镜 / ⋮）和本机、离线完全一样，
    // 菜单项由本视图自己声明：重新扫描与「集合」原来挤在搜索框右边，
    // 现在收进 ⋮，和「重新扫描本机」同一个位置。
    syncLibraryChrome(
      context,
      ref,
      LibraryChromeActions(
        scope: LibraryScope.nas,
        title: '歌曲',
        onSearch: _toggleSearch,
        searchLabel: '搜索 NAS 曲库',
        menu: [
          LibraryMenuEntry(
            label: _reindexing ? '正在重新扫描' : '重新扫描曲库',
            icon: Icons.refresh_rounded,
            busy: _reindexing,
            onSelected: () => unawaited(_triggerReindex()),
          ),
          LibraryMenuEntry(
            label: '集合',
            icon: Icons.collections_bookmark_outlined,
            onSelected: () => context.push('/nas/collections'),
          ),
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
        ],
      ),
    );

    final showTracks = _view == _NasView.all || _groupFilter != null;
    return Column(
      children: [
        if (_searchVisible)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
            child: LibrarySearchField(
              key: const ValueKey('nas-search-field'),
              controller: _searchController,
              focusNode: _searchFocusNode,
              hintText: '搜歌名、歌手、专辑',
              clearable: _query.isNotEmpty,
              onChanged: _handleQueryChanged,
              onClear: _clearSearch,
            ),
          ),
        _ViewChips(view: _view, onChanged: _switchView),
        // 「开始听」放在筛选之下、列表之上，三个视图位置一致。
        if (showTracks)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
            child: LibraryActionStrip(
              count: _tracks.length,
              meta: _summaryLabel,
              onPlayAll: () => unawaited(_playVisible(shuffle: false)),
              onShuffle: () => unawaited(_playVisible(shuffle: true)),
            ),
          ),
        if (_groupFilter != null)
          _GroupFilterBar(
            group: _groupFilter!,
            onClear: _exitGroup,
            onDownloadAll: _enqueueVisible,
          ),
        const LibraryDownloadStatus(),
        Expanded(child: _buildBody()),
      ],
    );
  }

  Widget _buildBody() {
    if (_view != _NasView.all && _groupFilter == null) {
      return _buildGroups();
    }
    return _buildList();
  }

  Widget _buildGroups() {
    if (_groupsLoading && _groups.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_groupsError != null && _groups.isEmpty) {
      return GatewayNoticeCard(
        icon: Icons.cloud_off_rounded,
        title: '没读到曲库',
        message: _groupsError!,
        actionLabel: '重试',
        onAction: _loadGroups,
        secondaryLabel: '检查网关设置',
        onSecondary: () => context.go('/settings/gateway'),
      );
    }
    if (_groups.isEmpty) {
      return GatewayNoticeCard(
        icon: Icons.library_music_outlined,
        title: '还没有可聚合的曲目',
        message: 'NAS 曲库还是空的。先在「探索全网」里存几首歌，再回来按歌手或专辑看。',
        actionLabel: '去探索全网',
        onAction: () => context.go('/gateway'),
      );
    }

    final isArtist = _view == _NasView.artist;
    return AppRefreshIndicator(
      onRefresh: _loadGroups,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        itemCount: _groups.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return _GroupHeader(
              title: isArtist ? '按歌手' : '按专辑',
              count: _groups.length,
              hint: _groupsTruncated ? '曲库较大，只统计了前一部分曲目' : null,
            );
          }
          final group = _groups[index - 1];
          return ListTile(
            dense: true,
            leading: Icon(
              isArtist ? Icons.person_outline_rounded : Icons.album_outlined,
              size: 22,
            ),
            title: Text(
              group.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Text(
              '${group.count} 首',
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            onTap: () => _openGroup(group),
          );
        },
      ),
    );
  }

  Widget _buildList() {
    if (_loading && _tracks.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _tracks.isEmpty) {
      return GatewayNoticeCard(
        icon: Icons.cloud_off_rounded,
        title: '没读到曲库',
        message: _error!,
        actionLabel: '重试',
        onAction: () => _load(reset: true),
        secondaryLabel: '检查网关设置',
        onSecondary: () => context.go('/settings/gateway'),
      );
    }
    if (_tracks.isEmpty) {
      final filtered = _groupFilter != null;
      return GatewayNoticeCard(
        icon: Icons.library_music_outlined,
        title: filtered
            ? '这个${_groupFilter!.label}下没找到歌'
            : (_query.isEmpty ? 'NAS 上还没有歌' : '没搜到'),
        message: filtered
            ? '网关的搜索是模糊匹配，可能这条记录刚被重新扫描移除，返回分组列表再看看。'
            : (_query.isEmpty
                  ? '在「探索全网」里搜到喜欢的歌，点右侧的下载图标就会存到 NAS，存好后出现在这里。'
                  : '换个关键词试试，比如只填歌名或只填歌手。'),
        actionLabel: filtered ? '返回分组列表' : (_query.isEmpty ? '去探索全网' : null),
        onAction: filtered
            ? _exitGroup
            : (_query.isEmpty ? () => context.go('/gateway') : null),
      );
    }

    final currentId = ref.watch(
      playerControllerProvider.select((state) => state.track?.id),
    );
    final client = ref.read(gatewayClientProvider);

    return AppRefreshIndicator(
      onRefresh: () async => _load(reset: true),
      child: AppScrollbar(
        controller: _scrollController,
        child: ListView.builder(
          controller: _scrollController,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          itemCount: _tracks.length + (_hasMore ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= _tracks.length) {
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
            final track = _tracks[index];
            return _NasTrackRow(
              track: track,
              coverUrl: client?.coverUrl(track.coverPath),
              coverHeaders: client?.imageHeaders,
              playing: currentId == _playerTrackId(track.id),
              onTap: () => _play(track),
              onDeleted: () => unawaited(_load(reset: true)),
            );
          },
        ),
      ),
    );
  }
}

/// 视图切换：全部 / 按歌手 / 按专辑。
///
/// 用筛选 chip 而不是 SegmentedButton：上面那排「本机 / NAS 库 / 离线」才是
/// 页面级切换（等宽分段），这里只是「换一种看法」——两级必须视觉分层，
/// 以前两枚分段控件上下紧挨着，是最刺眼的一处不统一。
class _ViewChips extends StatelessWidget {
  const _ViewChips({required this.view, required this.onChanged});

  final _NasView view;
  final ValueChanged<_NasView> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget chip(_NasView value, String label) {
      final selected = value == view;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: Semantics(
          button: true,
          selected: selected,
          child: Material(
            color: selected
                ? scheme.secondaryContainer
                : scheme.surfaceContainerHighest.withValues(alpha: 0.5),
            shape: const StadiumBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: ValueKey('nas-view-${value.name}'),
              onTap: () => onChanged(value),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 7,
                ),
                child: Text(
                  label,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.1,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected
                        ? scheme.onSecondaryContainer
                        : scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
      child: Row(
        children: [
          chip(_NasView.all, '全部'),
          chip(_NasView.artist, '按歌手'),
          chip(_NasView.album, '按专辑'),
        ],
      ),
    );
  }
}

/// 分组筛选提示条：说清当前是按什么过滤的、以及能一键退出。
class _GroupFilterBar extends StatelessWidget {
  const _GroupFilterBar({
    required this.group,
    required this.onClear,
    required this.onDownloadAll,
  });

  final _NasGroup group;
  final VoidCallback onClear;
  final VoidCallback onDownloadAll;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '${group.label}：${group.name}（模糊匹配）',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(
                context,
              ).textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          IconButton(
            tooltip: '把这一组全部存到手机',
            visualDensity: VisualDensity.compact,
            onPressed: onDownloadAll,
            icon: const Icon(Icons.download_for_offline_outlined, size: 20),
          ),
          TextButton(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            onPressed: onClear,
            child: const Text('返回列表'),
          ),
        ],
      ),
    );
  }
}

/// 分组列表的表头，说明当前分组维度与数量。
class _GroupHeader extends StatelessWidget {
  const _GroupHeader({required this.title, required this.count, this.hint});

  final String title;
  final int count;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = Theme.of(
      context,
    ).textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$title（$count 个）', style: style),
          if (hint != null) ...[
            const SizedBox(height: 2),
            Text(hint!, style: style?.copyWith(color: scheme.tertiary)),
          ],
        ],
      ),
    );
  }
}

class _NasTrackRow extends ConsumerWidget {
  const _NasTrackRow({
    required this.track,
    required this.coverUrl,
    required this.coverHeaders,
    required this.playing,
    required this.onTap,
    required this.onDeleted,
  });

  final NasTrack track;
  final String? coverUrl;
  final Map<String, String>? coverHeaders;
  final bool playing;
  final VoidCallback onTap;

  /// 删除成功后通知页面重新拉一次列表（网关那侧的缓存已经作废）。
  final VoidCallback onDeleted;

  Future<void> _download(BuildContext context, WidgetRef ref) async {
    final accepted = await ref.read(offlineDownloaderProvider).enqueue([track]);
    if (!context.mounted) return;
    showAppToast(
      context,
      accepted ? '已加入下载：${track.title}' : '当前用的是蜂窝网络，已按设置跳过下载',
      type: accepted ? AppToastType.info : AppToastType.warning,
    );
  }

  /// 长按：播放 / 存到手机 / 从 NAS 删除。
  ///
  /// 删除放在这里而不是常驻行尾：它是低频且不可逆的动作，
  /// 摆在外面会让每行都长一个红色按钮，也和「点一下就是播」冲突。
  Future<void> _showActions(BuildContext context, WidgetRef ref) async {
    final subtitle = [
      track.displayArtist,
      if (track.album.isNotEmpty) track.album,
    ].join(' · ');
    final saved = ref
        .read(offlineStoreProvider)
        .any((e) => e.key == offlineKey('nas', track.id));

    await showNasTrackActionsSheet(
      context,
      title: track.title,
      subtitle: subtitle,
      savedOffline: saved,
      onPlay: onTap,
      onDownload: () => unawaited(_download(context, ref)),
      onDelete: () => unawaited(_deleteFromNas(context, ref)),
    );
  }

  Future<void> _deleteFromNas(BuildContext context, WidgetRef ref) async {
    final scheme = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('从 NAS 删除？'),
        content: Text(
          '「${track.title.isEmpty ? '(无标题)' : track.title}」的文件会从 NAS 磁盘上永久删除，无法恢复。\n\n'
          '歌单和收藏里的条目会保留，但会变成失效状态。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;

    final client = ref.read(gatewayClientProvider);
    if (client == null) return;
    try {
      await client.deleteLibraryTrack(track.id);
      if (!context.mounted) return;
      showAppToast(
        context,
        '已从 NAS 删除：${track.title}',
        type: AppToastType.info,
      );
      onDeleted();
    } on GatewayException catch (error) {
      if (!context.mounted) return;
      showAppToast(context, error.message, type: AppToastType.error);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final subtitle = [
      track.displayArtist,
      if (track.album.isNotEmpty) track.album,
    ].join(' · ');

    final key = offlineKey('nas', track.id);
    final saved = ref.watch(offlineStoreProvider).any((e) => e.key == key);
    final progress = ref.watch(offlineProgressProvider).valueFor(key);
    final queue = ref.watch(offlineQueueProvider);
    final queued = queue.isQueued(key);
    final failed = queue.hasFailed(key);

    return TrackRow(
      cover: _Cover(url: coverUrl, headers: coverHeaders),
      title: track.title.isEmpty ? '(无标题)' : track.title,
      subtitle: saved ? '$subtitle · 已离线' : subtitle,
      leadingIndicator: playing ? const PlayingEqualizer(active: true) : null,
      playing: playing,
      onTap: onTap,
      onLongPress: () => unawaited(_showActions(context, ref)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            track.intervalLabel ?? '',
            style: Theme.of(
              context,
            ).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(width: 8),
          SizedBox.square(
            dimension: 40,
            child: switch ((progress, saved, failed, queued)) {
              (final double value, _, _, _) => Padding(
                padding: const EdgeInsets.all(11),
                child: CircularProgressIndicator(
                  value: value <= 0 ? null : value,
                  strokeWidth: 2.2,
                ),
              ),
              (_, true, _, _) => Icon(
                Icons.offline_pin_rounded,
                size: 20,
                color: scheme.primary,
              ),
              (_, _, true, _) => IconButton(
                key: ValueKey('nas-offline-retry-$key'),
                tooltip: '上次没下完，点这里重试',
                onPressed: () => _download(context, ref),
                icon: Icon(
                  Icons.error_outline_rounded,
                  size: 20,
                  color: scheme.error,
                ),
                visualDensity: VisualDensity.compact,
              ),
              (_, _, _, true) => Tooltip(
                message: '已排队，等待下载',
                child: Icon(
                  Icons.schedule_rounded,
                  size: 20,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              _ => IconButton(
                key: ValueKey('nas-offline-$key'),
                tooltip: '存到手机（离线听）',
                onPressed: () => _download(context, ref),
                icon: const Icon(Icons.download_for_offline_outlined, size: 21),
                visualDensity: VisualDensity.compact,
              ),
            },
          ),
        ],
      ),
    );
  }
}

class _Cover extends StatelessWidget {
  const _Cover({required this.url, required this.headers});

  static const double _size = trackRowCoverSize;

  final String? url;
  final Map<String, String>? headers;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(10);

    final placeholder = Container(
      width: _size,
      height: _size,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: radius,
      ),
      alignment: Alignment.center,
      child: const CoverUnavailablePlaceholder(iconSize: 18),
    );

    if (url == null || url!.isEmpty) return placeholder;

    return ClipRRect(
      borderRadius: radius,
      child: CachedNetworkImage(
        imageUrl: url!,
        // 网关的封面接口要 Bearer 令牌，图片组件默认不带请求头。
        httpHeaders: headers,
        width: _size,
        height: _size,
        fit: BoxFit.cover,
        memCacheWidth: 132,
        memCacheHeight: 132,
        placeholder: (_, _) => placeholder,
        errorWidget: (_, _, _) => placeholder,
      ),
    );
  }
}
