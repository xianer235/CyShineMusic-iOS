import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_cover.dart';
import '../../core/gateway/gateway_config.dart';
import '../../core/gateway/gateway_identity.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/gateway/gateway_track_mapper.dart';
import '../../core/models/enums.dart';
import '../../core/models/music_info.dart';
import '../../core/storage/favorite_store.dart';
import '../../core/storage/settings_store.dart';
import '../../core/ui/app_refresh_indicator.dart';
import '../../core/ui/app_scrollbar.dart';
import '../../core/ui/app_toast.dart';
import '../../core/ui/cover_placeholder.dart';
import '../../core/ui/track_row.dart';
import '../favorites/favorite_adapters.dart';
import '../gateway/gateway_widgets.dart';
import '../offline/offline_downloader.dart';
import '../offline/offline_models.dart';
import '../offline/offline_store.dart';
import '../player/player_controller.dart';
import '../player/queue_item.dart';
import '../playlists/playlist_browser_sheet.dart';
import '../playlists/playlist_store.dart';
import '../shell/shell_navigation.dart';
import '../songs/widgets/library_action_strip.dart';
import '../songs/widgets/library_chrome.dart';
import '../songs/widgets/library_scope_switch.dart';
import '../songs/widgets/library_sort_sheet.dart';
import '../songs/widgets/song_actions_sheet.dart';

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

/// 音乐库（网关 `/api/library/tracks`）。
///
/// 与 SongsPage 的分工：那边扫本机文件（`dart:io`），这边读 NAS 上的曲目，
/// 列表和音频都走 HTTP。
///
/// 曲库量级不大（几千到两万首），进入页面就翻页读完整个列表，搜索与排序
/// 都在本地做，不再只先给 100 首让用户滚动加载。
class NasLibraryPage extends ConsumerStatefulWidget {
  const NasLibraryPage({super.key});

  @override
  ConsumerState<NasLibraryPage> createState() => _NasLibraryPageState();
}

class _NasLibraryPageState extends ConsumerState<NasLibraryPage> {
  /// 网关单页上限 500；整库读完要靠循环翻页。
  static const int _pageSize = 500;
  static const Duration _searchDebounce = Duration(milliseconds: 350);
  static const String _sortFieldKey = 'nas_library_sort_field_v1';
  static const String _sortAscendingKey = 'nas_library_sort_ascending_v1';

  /// 服务器库可选排序：网关曲目不带「添加/修改时间」，所以不提供按时间排。
  static const List<LibrarySortField> _sortFields = [
    LibrarySortField.title,
    LibrarySortField.artist,
    LibrarySortField.album,
    LibrarySortField.added,
    LibrarySortField.duration,
    LibrarySortField.size,
  ];

  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final List<NasTrack> _tracks = <NasTrack>[];

  Timer? _debounceTimer;
  int _total = 0;
  bool _loading = false;
  String? _error;
  String _query = '';

  /// 每次重新加载自增，晚到的旧请求直接丢弃（搜索防抖 / 删除后刷新 / 下拉刷新）。
  int _loadRequest = 0;

  LibrarySortField _sortField = LibrarySortField.title;
  bool _sortAscending = true;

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

  /// 多选：从曲库里挑若干首下到手机。
  ///
  /// 「整组下载」只解决「按歌手/专辑整块拿走」，想挑 20 首混着听时只能
  /// 一首首点行尾图标；这里补的是这个缺口。
  bool _selectionMode = false;
  final Set<String> _selectedIds = <String>{};

  @override
  void initState() {
    super.initState();
    final prefs = ref.read(sharedPreferencesProvider);
    final savedField = LibrarySortField.fromCode(
      prefs.getString(_sortFieldKey),
      fallback: LibrarySortField.title,
    );
    _sortField = _sortFields.contains(savedField)
        ? savedField
        : LibrarySortField.title;
    _sortAscending =
        prefs.getBool(_sortAscendingKey) ?? _sortField.defaultAscending;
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
    unawaited(_load());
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
    unawaited(_load());
  }

  Future<void> _bootstrap() async {
    final config = await ref.read(gatewayConfigProvider.future);
    if (!mounted || !config.isConfigured) return;
    // 身份还没回来时先等一等：缺少「看服务器库」能力时不必发注定 403 的请求，
    // 页面直接由 build 里的提示卡接管。
    final identity = await ref.read(gatewayIdentityProvider.future);
    if (!mounted) return;
    if (identity != null && !identity.canLibraryRead) return;
    await _load();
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
      unawaited(_load());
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
      unawaited(_load());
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
    unawaited(_load());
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

  void _setSelectionMode(bool enabled) {
    if (_selectionMode == enabled) return;
    setState(() {
      _selectionMode = enabled;
      if (!enabled) _selectedIds.clear();
    });
  }

  void _toggleSelection(NasTrack track) {
    setState(() {
      if (!_selectedIds.add(track.id)) _selectedIds.remove(track.id);
    });
  }

  /// 已选曲目（按当前列表顺序，队列看起来才不会乱）。
  List<NasTrack> get _selectedTracks =>
      _tracks.where((track) => _selectedIds.contains(track.id)).toList();

  Future<void> _enqueueSelected() async {
    final tracks = _selectedTracks;
    if (tracks.isEmpty) {
      showAppToast(context, '请先选择要下载的歌曲', type: AppToastType.warning);
      return;
    }
    final accepted = await ref.read(offlineDownloaderProvider).enqueue(tracks);
    if (!mounted) return;
    if (!accepted) {
      showAppToast(context, '当前用的是蜂窝网络，已按设置跳过下载', type: AppToastType.warning);
      return;
    }
    _setSelectionMode(false);
    showAppToast(
      context,
      '已加入下载队列：${tracks.length} 首',
      type: AppToastType.info,
    );
  }

  /// 多选后接在队尾，不打断当前播放。
  Future<void> _enqueueSelectedToQueue() async {
    final tracks = _selectedTracks;
    if (tracks.isEmpty) return;
    final player = ref.read(playerControllerProvider.notifier);
    var added = 0;
    for (final track in tracks) {
      final item = QueueItem.fromMusic(nasTrackToMusicInfo(track));
      if (item == null) continue;
      await player.enqueueLastItem(item);
      added++;
    }
    if (!mounted) return;
    _setSelectionMode(false);
    showAppToast(
      context,
      added == 0 ? '这些歌暂时无法加入队列' : '已加入播放队列 $added 首',
      type: added == 0 ? AppToastType.warning : AppToastType.success,
    );
  }

  /// 批量收藏：选中的还有没收藏的就统一收藏，全都收藏了才批量取消。
  /// 这样点一下不会出现「一部分收藏、一部分取消」的意外结果。
  Future<void> _favoriteSelected() async {
    final favorites = <FavoriteTrack>[];
    for (final track in _selectedTracks) {
      final favorite = favoriteFromMusic(nasTrackToMusicInfo(track));
      if (favorite != null) favorites.add(favorite);
    }
    if (favorites.isEmpty) {
      showAppToast(context, '这些歌缺少收藏所需的信息', type: AppToastType.warning);
      return;
    }
    final ids = ref.read(favoriteIdsProvider);
    final missing = [
      for (final favorite in favorites)
        if (!ids.contains(favorite.id)) favorite,
    ];
    final adding = missing.isNotEmpty;
    final targets = adding ? missing : favorites;
    final notifier = ref.read(favoritesProvider.notifier);
    for (final favorite in targets) {
      await notifier.toggle(favorite);
    }
    if (!mounted) return;
    _setSelectionMode(false);
    showAppToast(
      context,
      adding ? '已收藏 ${targets.length} 首' : '已取消收藏 ${targets.length} 首',
      type: AppToastType.success,
    );
  }

  /// 整库对比：只补手机上还没有的那部分。
  Future<void> _openLibrarySync() async {
    final started = await showDialog<int>(
      context: context,
      builder: (_) => const _LibrarySyncDialog(),
    );
    if (!mounted || started == null) return;
    if (started < 0) {
      showAppToast(context, '当前用的是蜂窝网络，已按设置跳过下载', type: AppToastType.warning);
      return;
    }
    showAppToast(
      context,
      started == 0 ? '手机上已经是最新的了' : '已加入下载队列：$started 首',
      type: started == 0 ? AppToastType.info : AppToastType.success,
    );
  }

  /// 让 NAS 重新扫描曲库。上游是异步任务，这里只能确认"已受理"。
  Future<void> _triggerReindex() async {
    final client = ref.read(gatewayClientProvider);
    if (client == null || _reindexing) return;
    final canWrite =
        ref.read(gatewayIdentityProvider).valueOrNull?.canLibraryWrite ?? true;
    if (!canWrite) {
      showAppToast(
        context,
        '当前身份没有重新扫描服务器库的权限',
        type: AppToastType.warning,
      );
      return;
    }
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

  /// 拉全库：网关单页最多 500 首，循环翻页直到 `hasMore` 为 false。
  ///
  /// 曲库量级在几千到两万首，整库读完比滚动加载少很多「到底了没」的疑惑；
  /// 每读到一页就刷新列表，等待时已经可以浏览前面的歌。
  Future<void> _load() async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) return;
    final identity = ref.read(gatewayIdentityProvider).valueOrNull;
    if (identity != null && !identity.canLibraryRead) return;
    final request = ++_loadRequest;
    final query = _effectiveQuery;
    final previousTotal = _total;

    setState(() {
      _loading = true;
      _error = null;
      _total = 0;
    });

    final collected = <NasTrack>[];
    var total = 0;
    try {
      var offset = 0;
      while (true) {
        final page = await client.libraryTracks(
          offset: offset,
          limit: _pageSize,
          query: query.isEmpty ? null : query,
        );
        if (!mounted || request != _loadRequest) return;
        collected.addAll(page.tracks);
        total = page.total;
        offset += page.tracks.length;
        setState(() {
          _tracks
            ..clear()
            ..addAll(_sortedTracks(collected));
          _total = total;
        });
        if (!page.hasMore || page.tracks.isEmpty) break;
      }
      if (!mounted || request != _loadRequest) return;
      setState(() {
        _loading = false;
        _error = null;
      });
    } on GatewayException catch (error) {
      if (!mounted || request != _loadRequest) return;
      final hasVisible = collected.isNotEmpty || _tracks.isNotEmpty;
      setState(() {
        _loading = false;
        if (collected.isEmpty) {
          _error = error.displayMessage;
          _total = previousTotal;
        }
      });
      if (hasVisible) {
        showAppToast(context, error.displayMessage, type: AppToastType.error);
      }
    }
  }

  /// 服务器库可选字段与方向都由本地排（网关的 `sort` 每个字段方向固定，
  /// 不能同时支持升序 / 降序两种切法）。
  List<NasTrack> _sortedTracks(Iterable<NasTrack> tracks) {
    final out = tracks.toList();
    out.sort((a, b) {
      final primary = _compareTracks(a, b);
      if (primary != 0) return primary;
      final byTitle = a.title.toLowerCase().compareTo(b.title.toLowerCase());
      if (byTitle != 0) return byTitle;
      return a.id.compareTo(b.id);
    });
    return out;
  }

  int _compareTracks(NasTrack a, NasTrack b) {
    if (_sortField == LibrarySortField.added) {
      // 「添加时间」就是网关返回的 modified_at（入库 / 文件修改时间）。
      // 没有时间的（旧网关不返回 / 上游缺字段）不管升序降序都垫底。
      final aTime = a.modifiedAt ?? '';
      final bTime = b.modifiedAt ?? '';
      if (aTime.isEmpty != bTime.isEmpty) return aTime.isEmpty ? 1 : -1;
      final byTime = aTime.compareTo(bTime);
      return _sortAscending ? byTime : -byTime;
    }
    final result = switch (_sortField) {
      LibrarySortField.title => a.title.toLowerCase().compareTo(
        b.title.toLowerCase(),
      ),
      LibrarySortField.artist => a.displayArtist.toLowerCase().compareTo(
        b.displayArtist.toLowerCase(),
      ),
      LibrarySortField.album => a.album.toLowerCase().compareTo(
        b.album.toLowerCase(),
      ),
      LibrarySortField.duration => a.duration.compareTo(b.duration),
      LibrarySortField.size => (a.size ?? 0).compareTo(b.size ?? 0),
      LibrarySortField.added => 0,
    };
    return _sortAscending ? result : -result;
  }

  void _setSort(LibrarySortField field, bool ascending) {
    if (!mounted || (_sortField == field && _sortAscending == ascending))
      return;
    setState(() {
      _sortField = field;
      _sortAscending = ascending;
      final sorted = _sortedTracks(_tracks);
      _tracks
        ..clear()
        ..addAll(sorted);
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

  bool _isNasPlayerTrackId(String? id) =>
      id != null &&
      id.startsWith('${MusicSource.nas.code}:') &&
      id.endsWith(':remote');

  /// 顶栏菜单入口：在「按歌手 / 按专辑」分组页也能用，先切回全部列表再定位。
  Future<void> _locateFromMenu() async {
    if (_view != _NasView.all && _groupFilter == null) {
      setState(() {
        _view = _NasView.all;
        _groupFilter = null;
      });
      await _load();
      if (!mounted) return;
    }
    _locatePlaying();
  }

  void _locatePlaying() {
    final currentId = ref.read(playerControllerProvider).track?.id;
    if (currentId == null) return;
    final index = _tracks.indexWhere(
      (track) => _playerTrackId(track.id) == currentId,
    );
    if (index >= 0) {
      _scrollToTrack(index);
      return;
    }
    if (!_isNasPlayerTrackId(currentId)) {
      showAppToast(context, '正在播放的歌曲不在服务器库里', type: AppToastType.info);
      return;
    }
    if (_groupFilter != null) {
      showAppToast(
        context,
        '正在播放的歌曲不在「${_groupFilter!.name}」里',
        type: AppToastType.info,
      );
    } else if (_query.isNotEmpty) {
      showAppToast(context, '正在播放的歌曲不在搜索结果里，先清空搜索', type: AppToastType.info);
    } else {
      showAppToast(context, '当前列表里找不到正在播放的歌曲', type: AppToastType.info);
    }
  }

  void _scrollToTrack(int index) {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    final target = (index * trackRowMinHeight - 8)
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
                ? '服务器库 · 曲库'
                : '服务器库 · ${_groupFilter!.name}',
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
                ? '服务器库 · 曲库'
                : '服务器库 · ${_groupFilter!.name}',
          );
    } on Object catch (error) {
      if (!mounted) return;
      showAppToast(context, '$error', type: AppToastType.error);
    }
  }

  /// 列表上方那一行的说明文字（原来单独的统计条，现在并进操作行）。
  String? get _summaryLabel {
    if (_loading) {
      if (_tracks.isEmpty) {
        return _total > 0 ? '正在读取 · 共 $_total 首' : '加载中';
      }
      final totalText = _total > 0 ? ' / $_total' : '';
      return '正在读取 ${_tracks.length}$totalText 首';
    }
    if (_tracks.isEmpty) return null;
    final buffer = StringBuffer('共 $_total 首');
    if (_effectiveQuery.isNotEmpty) buffer.write(' · 匹配');
    return buffer.toString();
  }

  @override
  Widget build(BuildContext context) {
    final configAsync = ref.watch(gatewayConfigProvider);
    final config = configAsync.valueOrNull;
    final currentId = ref.watch(
      playerControllerProvider.select((state) => state.track?.id),
    );
    final nasPlaying = _isNasPlayerTrackId(currentId);
    final identity = ref.watch(gatewayIdentityProvider).valueOrNull;
    // 没有「写服务器库」能力（游客 / 全站只读）时不显示删除与重新扫描，
    // 并在视图切换旁标出「只读」。
    final canWriteLibrary = identity == null || identity.canLibraryWrite;
    final readOnly = identity != null && !identity.canLibraryWrite;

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
        message: '服务器库通过网关读取。填好网关地址和令牌，这里就会列出你存进服务器库的歌。',
        actionLabel: '去设置网关',
        onAction: () => context.go('/settings/gateway'),
      );
    }

    if (identity != null && !identity.canLibraryRead) {
      return GatewayNoticeCard(
        icon: Icons.lock_outline_rounded,
        title: '当前身份看不到服务器库',
        message:
            '当前身份是「${identity.displayLabel}」，没有「看服务器库」的权限。'
            '让主人在网关管理页 /admin 打开，或改用主人令牌。',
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
        owner: this,
        scope: LibraryScope.nas,
        title: '音乐库',
        onSearch: _toggleSearch,
        searchLabel: '搜索服务器库',
        menu: [
          if (nasPlaying)
            LibraryMenuEntry(
              label: '定位正在播放',
              icon: Icons.my_location_rounded,
              onSelected: () => unawaited(_locateFromMenu()),
            ),
          if (canWriteLibrary)
            LibraryMenuEntry(
              label: _reindexing ? '正在重新扫描' : '重新扫描曲库',
              icon: Icons.refresh_rounded,
              busy: _reindexing,
              onSelected: () => unawaited(_triggerReindex()),
            ),
          LibraryMenuEntry(
            label: '同步到手机',
            icon: Icons.sync_rounded,
            onSelected: () => unawaited(_openLibrarySync()),
          ),
          LibraryMenuEntry(
            label: '集合',
            icon: Icons.collections_bookmark_outlined,
            onSelected: () => context.push('/nas/collections'),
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
        _ViewChips(
          view: _view,
          onChanged: _switchView,
          readOnly: readOnly,
        ),
        // 「开始听」放在筛选之下、列表之上，三个视图位置一致。
        if (showTracks)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
            child: _selectionMode
                ? _NasSelectionBar(
                    count: _selectedIds.length,
                    bytes: _selectedTracks.fold<int>(
                      0,
                      (sum, track) => sum + (track.size ?? 0),
                    ),
                    onCancel: () => _setSelectionMode(false),
                    onDownload: _enqueueSelected,
                    onEnqueue: () => unawaited(_enqueueSelectedToQueue()),
                    onFavorite: () => unawaited(_favoriteSelected()),
                  )
                : LibraryActionStrip(
                    count: _tracks.length,
                    meta: _summaryLabel,
                    onPlayAll: () => unawaited(_playVisible(shuffle: false)),
                    onShuffle: () => unawaited(_playVisible(shuffle: true)),
                    // 多选入口：整组拿走之外，还想挑几首。
                    buildActions: (compact) => [
                      if (nasPlaying)
                        LibraryLocateButton(
                          buttonKey: const ValueKey('nas-locate-button'),
                          onPressed: _locatePlaying,
                        ),
                      LibrarySortPill(
                        label: _sortField.label,
                        ascending: _sortAscending,
                        showLabel: !compact,
                        buttonKey: const ValueKey('nas-sort-button'),
                        onPressed: () => unawaited(_openSortSheet()),
                      ),
                      IconButton(
                        key: const ValueKey('nas-selection-enter'),
                        tooltip: '选择歌曲下载到手机',
                        visualDensity: VisualDensity.compact,
                        onPressed: _tracks.isEmpty
                            ? null
                            : () => _setSelectionMode(true),
                        icon: const Icon(Icons.checklist_rounded, size: 20),
                      ),
                    ],
                  ),
          ),
        if (_groupFilter != null)
          _GroupFilterBar(
            group: _groupFilter!,
            onClear: _exitGroup,
            onDownloadAll: _enqueueVisible,
          ),
        const LibraryDownloadStatus(),
        Expanded(child: _buildBody(currentId)),
      ],
    );
  }

  Widget _buildBody(String? currentId) {
    if (_view != _NasView.all && _groupFilter == null) {
      return _buildGroups();
    }
    return _buildList(currentId);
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
        message: '服务器库还是空的。先在「浏览」里找到喜欢的歌，点右侧下载存几首，再回来按歌手或专辑看。',
        actionLabel: '去浏览',
        onAction: () => context.go('/discover/browse'),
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

  Widget _buildList(String? currentId) {
    if (_loading && _tracks.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _tracks.isEmpty) {
      return GatewayNoticeCard(
        icon: Icons.cloud_off_rounded,
        title: '没读到曲库',
        message: _error!,
        actionLabel: '重试',
        onAction: () => unawaited(_load()),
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
            : (_query.isEmpty ? '服务器库里还没有歌' : '没搜到'),
        message: filtered
            ? '网关的搜索是模糊匹配，可能这条记录刚被重新扫描移除，返回分组列表再看看。'
            : (_query.isEmpty
                  ? '在「浏览」里搜到喜欢的歌，点右侧的下载图标就会存到服务器库，存好后出现在这里。'
                  : '换个关键词试试，比如只填歌名或只填歌手。'),
        actionLabel: filtered ? '返回分组列表' : (_query.isEmpty ? '去浏览' : null),
        onAction: filtered
            ? _exitGroup
            : (_query.isEmpty ? () => context.go('/discover/browse') : null),
      );
    }

    final client = ref.read(gatewayClientProvider);

    return AppRefreshIndicator(
      onRefresh: () async => _load(),
      child: AppScrollbar(
        controller: _scrollController,
        child: ListView.builder(
          controller: _scrollController,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          itemCount: _tracks.length,
          itemBuilder: (context, index) {
            final track = _tracks[index];
            return _NasTrackRow(
              track: track,
              coverUrl: signedCoverUrl(client, track.coverPath),
              coverHeaders: client?.imageHeaders,
              playing: currentId == _playerTrackId(track.id),
              selectionMode: _selectionMode,
              selected: _selectedIds.contains(track.id),
              onToggleSelected: () => _toggleSelection(track),
              onEnterSelection: () {
                _setSelectionMode(true);
                _toggleSelection(track);
              },
              onTap: () =>
                  _selectionMode ? _toggleSelection(track) : _play(track),
              onDeleted: () {
                if (!mounted) return;
                // 本地先移除，不重新翻页读整库（删一首就重拉两万首太慢）。
                setState(() {
                  _tracks.removeWhere((item) => item.id == track.id);
                  _selectedIds.remove(track.id);
                  if (_total > 0) _total -= 1;
                });
              },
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
  const _ViewChips({
    required this.view,
    required this.onChanged,
    this.readOnly = false,
  });

  final _NasView view;
  final ValueChanged<_NasView> onChanged;

  /// 当前身份只能看不能改（游客 / 全站只读）时在右侧标出「只读」。
  final bool readOnly;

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
          if (readOnly) ...[
            const Spacer(),
            const _ReadOnlyBadge(),
          ],
        ],
      ),
    );
  }
}

/// 「只读」标签：服务器库当前身份不能写（存歌、删除、重新扫描）。
class _ReadOnlyBadge extends StatelessWidget {
  const _ReadOnlyBadge();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('nas-read-only-badge'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: scheme.tertiaryContainer.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        '只读',
        style: TextStyle(
          fontSize: 11,
          height: 1.1,
          fontWeight: FontWeight.w600,
          color: scheme.onTertiaryContainer,
        ),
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
    this.selectionMode = false,
    this.selected = false,
    this.onToggleSelected,
    this.onEnterSelection,
  });

  final NasTrack track;
  final String? coverUrl;
  final Map<String, String>? coverHeaders;
  final bool playing;
  final VoidCallback onTap;

  /// 删除成功后通知页面重新拉一次列表（网关那侧的缓存已经作废）。
  final VoidCallback onDeleted;

  final bool selectionMode;
  final bool selected;
  final VoidCallback? onToggleSelected;

  /// 面板里的「多选」：交给页面把整页切成多选态。
  final VoidCallback? onEnterSelection;

  Future<void> _download(BuildContext context, WidgetRef ref) async {
    final accepted = await ref.read(offlineDownloaderProvider).enqueue([track]);
    if (!context.mounted) return;
    showAppToast(
      context,
      accepted ? '已加入下载：${track.title}' : '当前用的是蜂窝网络，已按设置跳过下载',
      type: accepted ? AppToastType.info : AppToastType.warning,
    );
  }

  /// 长按：与其他曲目列表同一个面板（播放 / 队列 / 歌单 / 收藏 / 下载 / 多选），
  /// 只有危险项的文案换成「从服务器库删除」，因为这里删的是服务器磁盘上的文件。
  Future<void> _showActions(BuildContext context, WidgetRef ref) async {
    final subtitle = [
      track.displayArtist,
      if (track.album.isNotEmpty) track.album,
    ].join(' · ');
    final saved = ref
        .read(offlineStoreProvider)
        .any((e) => e.key == offlineKey('nas', track.id));
    final music = nasTrackToMusicInfo(track);
    final favorite = favoriteFromMusic(music);
    final favorited =
        favorite != null && ref.read(favoriteIdsProvider).contains(favorite.id);
    final player = ref.read(playerControllerProvider.notifier);
    // 删除服务器上的文件属于写服务器库；游客看不到这一项。
    final canWrite =
        ref.read(gatewayIdentityProvider).valueOrNull?.canLibraryWrite ?? true;

    await showSongActionsSheet(
      context,
      title: track.title.isEmpty ? '(无标题)' : track.title,
      subtitle: subtitle.isEmpty ? '服务器库' : '$subtitle · 服务器库',
      playlistMode: false,
      downloadedToPhone: saved,
      favorited: favorited,
      onPlay: onTap,
      onAddNext: () {
        final item = QueueItem.fromMusic(music);
        if (item == null) return;
        player.enqueueNextItem(item);
        showAppToast(context, '已添加到下一首播放', type: AppToastType.success);
      },
      onAddToQueue: () {
        final item = QueueItem.fromMusic(music);
        if (item == null) return;
        unawaited(player.enqueueLastItem(item));
        showAppToast(context, '已加入播放队列', type: AppToastType.success);
      },
      onAddToPlaylist: () => unawaited(_addToPlaylist(context, ref, music)),
      onFavorite: favorite == null
          ? null
          : () => unawaited(
              ref.read(favoritesProvider.notifier).toggle(favorite),
            ),
      onDownloadToPhone: () => unawaited(_download(context, ref)),
      onSelectMultiple: onEnterSelection,
      removeLabel: '从服务器库删除',
      removeHint: '删除磁盘上的文件，不可恢复',
      onRemove: canWrite
          ? () => unawaited(_deleteFromNas(context, ref))
          : null,
    );
  }

  Future<void> _addToPlaylist(
    BuildContext context,
    WidgetRef ref,
    MusicInfo music,
  ) async {
    final destination = await showPlaylistBrowserSheet(
      context,
      mode: PlaylistBrowserMode.addSongs,
    );
    if (destination == null) return;
    const prefix = '/playlists/';
    if (!destination.startsWith(prefix)) return;
    final playlistId = destination.substring(prefix.length);
    final store = ref.read(localPlaylistsProvider.notifier);
    final target = store.byId(playlistId);
    if (target == null) return;
    final count = await store.addMusic(playlistId, music);
    if (!context.mounted) return;
    showAppToast(
      context,
      count > 0 ? '已添加到「${target.name}」' : '这首歌已经在「${target.name}」里',
      type: count > 0 ? AppToastType.success : AppToastType.info,
    );
  }

  Future<void> _deleteFromNas(BuildContext context, WidgetRef ref) async {
    final scheme = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('从服务器库删除？'),
        content: Text(
          '「${track.title.isEmpty ? '(无标题)' : track.title}」的文件会从服务器的磁盘上永久删除，无法恢复。\n\n'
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
      showAppToast(context, '已从服务器库删除：${track.title}', type: AppToastType.info);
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
      leadingIndicator: playing && !selectionMode
          ? const PlayingEqualizer(active: true)
          : null,
      playing: playing,
      selected: selected,
      // 多选态：封面左边让出一个勾选框，点整行就是勾选。
      leading: selectionMode
          ? TrackRowCheckbox(
              key: ValueKey('nas-select-$key'),
              selected: selected,
              onChanged: onToggleSelected,
            )
          : null,
      onTap: onTap,
      onLongPress: selectionMode
          ? onToggleSelected
          : () => unawaited(_showActions(context, ref)),
      trailing: selectionMode
          ? null
          : TrackRowTrailingSwitcher(
              child: Row(
                key: const ValueKey('nas-track-actions'),
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    track.intervalLabel ?? '',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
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
                        icon: const Icon(
                          Icons.download_for_offline_outlined,
                          size: 21,
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                    },
                  ),
                ],
              ),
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

/// 多选态的操作条：与 [LibraryActionStrip] 同高同位置，切换时列表不跳。
class _NasSelectionBar extends StatelessWidget {
  const _NasSelectionBar({
    required this.count,
    required this.bytes,
    required this.onCancel,
    required this.onDownload,
    required this.onEnqueue,
    required this.onFavorite,
  });

  final int count;
  final int bytes;
  final VoidCallback onCancel;
  final VoidCallback onDownload;
  final VoidCallback onEnqueue;
  final VoidCallback onFavorite;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      key: const ValueKey('nas-selection-bar'),
      height: LibraryActionStrip.height,
      child: Row(
        children: [
          TextButton(
            key: const ValueKey('nas-selection-cancel'),
            onPressed: onCancel,
            child: const Text('取消'),
          ),
          const SizedBox(width: 2),
          Expanded(
            child: Text(
              count == 0
                  ? '点歌曲勾选，可多选'
                  : '已选 $count 首${bytes > 0 ? ' · 约 ${_sizeLabel(bytes)}' : ''}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(
                context,
              ).textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            key: const ValueKey('nas-selection-enqueue'),
            tooltip: '加入播放队列',
            visualDensity: VisualDensity.compact,
            onPressed: count == 0 ? null : onEnqueue,
            icon: const Icon(Icons.queue_music_rounded, size: 20),
          ),
          IconButton(
            key: const ValueKey('nas-selection-favorite'),
            tooltip: '收藏',
            visualDensity: VisualDensity.compact,
            onPressed: count == 0 ? null : onFavorite,
            icon: const Icon(Icons.favorite_border_rounded, size: 20),
          ),
          FilledButton.icon(
            key: const ValueKey('nas-selection-download'),
            onPressed: count == 0 ? null : onDownload,
            icon: const Icon(Icons.download_for_offline_outlined, size: 19),
            label: const Text('下载到手机'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, LibraryActionStrip.controlHeight),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              shape: const StadiumBorder(),
              textStyle: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _sizeLabel(int bytes) {
  if (bytes <= 0) return '';
  final mb = bytes / (1024 * 1024);
  if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(1)} GB';
  return '${mb.toStringAsFixed(mb >= 10 ? 0 : 1)} MB';
}

/// 「同步到手机」：拉一遍全量曲库，和离线索引做差集，只补缺的那部分。
///
/// 为什么不做成一键「全部重下」：两万多首、无损一首几十兆，整库可能是几十
/// GB，NAS 也只有一核；而且大部分其实已经在手机上。先算清楚要下多少、
/// 占多少空间，用户确认后再排队。
///
/// 判断「已离线」不只看 id 在不在索引里：索引记的字节数和云端对不上时，
/// 说明是半截文件或库里换过源文件，一并重下。
class _LibrarySyncDialog extends ConsumerStatefulWidget {
  const _LibrarySyncDialog();

  @override
  ConsumerState<_LibrarySyncDialog> createState() => _LibrarySyncDialogState();
}

class _LibrarySyncDialogState extends ConsumerState<_LibrarySyncDialog> {
  static const int _pageSize = 500;

  /// 上游没给文件大小时按这个估，宁可估高一点。
  static const int _assumedBytes = 8 * 1024 * 1024;

  bool _scanning = true;
  String? _error;
  int _scanned = 0;
  int _libraryTotal = 0;
  List<NasTrack> _missing = const <NasTrack>[];
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    unawaited(_scan());
  }

  Future<void> _scan() async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) {
      setState(() {
        _scanning = false;
        _error = '还没配置网关，读不到服务器库';
      });
      return;
    }
    final existing = <String, OfflineEntry>{
      for (final entry in ref.read(offlineStoreProvider)) entry.key: entry,
    };
    final missing = <NasTrack>[];
    var offset = 0;
    try {
      while (true) {
        final page = await client.libraryTracks(
          offset: offset,
          limit: _pageSize,
        );
        for (final track in page.tracks) {
          final entry = existing[offlineKey('nas', track.id)];
          if (entry == null) {
            missing.add(track);
            continue;
          }
          final size = track.size;
          if (size != null &&
              size > 0 &&
              entry.bytes > 0 &&
              entry.bytes != size) {
            missing.add(track);
          }
        }
        offset += page.tracks.length;
        if (!mounted) return;
        setState(() {
          _scanned = offset;
          _libraryTotal = page.total;
        });
        if (!page.hasMore || page.tracks.isEmpty) break;
      }
      if (!mounted) return;
      setState(() {
        _missing = missing;
        _scanning = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _scanning = false;
        _error = '$error';
      });
    }
  }

  Future<void> _start() async {
    if (_missing.isEmpty) {
      Navigator.of(context).pop(0);
      return;
    }
    setState(() => _submitting = true);
    final accepted = await ref
        .read(offlineDownloaderProvider)
        .enqueue(_missing);
    if (!mounted) return;
    Navigator.of(context).pop(accepted ? _missing.length : -1);
  }

  int get _missingBytes => _missing.fold<int>(
    0,
    (sum, track) => sum + (track.size ?? _assumedBytes),
  );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    Widget content;
    if (_scanning) {
      content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LinearProgressIndicator(
            value: _libraryTotal > 0 ? _scanned / _libraryTotal : null,
            borderRadius: BorderRadius.circular(999),
          ),
          const SizedBox(height: 14),
          Text(
            _libraryTotal > 0
                ? '正在对比：已读 $_scanned / $_libraryTotal 首'
                : '正在对比：已读 $_scanned 首',
            style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 6),
          Text(
            '曲库大时要十几秒，先读完再算差集。',
            style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      );
    } else if (_error != null) {
      content = Text('对比失败：$_error');
    } else if (_missing.isEmpty) {
      content = Text(
        '服务器库 $_libraryTotal 首都已经在手机上了，不用再下。',
        style: text.bodyMedium,
      );
    } else {
      final offlineCount = _libraryTotal - _missing.length;
      content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '服务器库 $_libraryTotal 首，手机上已有 $offlineCount 首。',
            style: text.bodyMedium,
          ),
          const SizedBox(height: 10),
          Text(
            '还要下载 ${_missing.length} 首，约 ${_sizeLabel(_missingBytes)}。',
            style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 10),
          Text(
            '按现有队列一首一首下，可以随时在下载条上暂停；中途用蜂窝网络会被「仅 Wi-Fi 下载」拦住。',
            style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      );
    }

    return AlertDialog(
      title: const Text('同步到手机'),
      content: content,
      actions: _scanning
          ? [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('取消'),
              ),
            ]
          : [
              TextButton(
                onPressed: _submitting
                    ? null
                    : () => Navigator.of(context).pop(),
                child: Text(_missing.isEmpty || _error != null ? '知道了' : '取消'),
              ),
              if (_error == null && _missing.isNotEmpty)
                FilledButton(
                  key: const ValueKey('nas-sync-start'),
                  onPressed: _submitting ? null : _start,
                  child: Text(_submitting ? '正在加入…' : '开始下载'),
                ),
            ],
    );
  }
}
