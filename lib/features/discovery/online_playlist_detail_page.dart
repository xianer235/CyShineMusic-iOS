import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/music_api.dart';
import '../../core/api/music_backend.dart';
import '../shell/shell_bottom_area.dart';
import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_identity.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/gateway/gateway_track_mapper.dart';
import '../../core/gateway/nas_library_controller.dart';
import '../../core/gateway/track_probe_controller.dart';
import '../../core/models/enums.dart';
import '../../core/models/music_info.dart';
import '../../core/models/online_collection_kind.dart';
import '../../core/models/playlist_info.dart';
import '../../core/models/playlist_summary.dart';
import '../../core/models/track_key.dart';
import '../../core/services/app_logger.dart';
import '../../core/services/download_service.dart';
import '../../core/storage/favorite_store.dart';
import '../../core/storage/settings_store.dart';
import '../../core/ui/app_toast.dart';
import '../../core/ui/app_refresh_indicator.dart';
import '../../core/ui/app_scrollbar.dart';
import '../../core/ui/cover_placeholder.dart';
import '../../core/ui/car_display_layout.dart';
import '../downloads/download_history_store.dart';
import '../downloads/download_progress.dart';
import '../downloads/track_download_target_sheet.dart';
import '../music_sources/music_source_action_guard.dart';
import '../player/player_controller.dart';
import '../favorites/favorite_adapters.dart';
import '../playlists/playlist_browser_sheet.dart';
import '../playlists/playlist_models.dart';
import '../playlists/playlist_store.dart';
import '../player/queue_item.dart';
import '../songs/widgets/song_actions_sheet.dart';
import '../playlists/widgets/immersive_playlist_chrome.dart';
import '../playlists/widgets/playlist_detail_actions.dart';
import '../playlists/widgets/playlist_wide_layout.dart';
import '../search/widgets/search_result_tile.dart';
import 'discovery_controller.dart';
import '../shell/shell_navigation.dart';

/// 骨架态按钮的占位回调：`const` 组件里不能用闭包，用顶层函数顶一下。
void _noop() {}

class OnlinePlaylistDetailPage extends ConsumerStatefulWidget {
  const OnlinePlaylistDetailPage({
    super.key,
    required this.source,
    required this.playlistId,
    this.kind = OnlineCollectionKind.playlist,
    this.summary,
  });

  final MusicSource source;
  final String playlistId;
  final OnlineCollectionKind kind;
  final PlaylistSummary? summary;

  @override
  ConsumerState<OnlinePlaylistDetailPage> createState() =>
      _OnlinePlaylistDetailPageState();
}

class _OnlinePlaylistDetailPageState
    extends ConsumerState<OnlinePlaylistDetailPage> {
  static const _summaryCacheLimit = 48;

  int _trackLimit = onlinePlaylistDetailInitialTrackLimit;
  PlaylistInfo? _lastPlaylist;
  PlaylistSummary? _summary;
  bool _saving = false;
  bool _removingFavorite = false;
  final ScrollController _scrollController = ScrollController();

  /// 已经送去探测的曲目数量。翻页只探新增部分，重进页面也能复用网关缓存。
  int _probedTrackCount = 0;

  /// 多选：长按曲目进入后，点行是勾选而不是播放。
  ///
  /// 这个页面（在线歌单与榜单共用）以前每首只能单独下载，想存十首要
  /// 点十次、还得每次选音质。批量入口放在这里，一次挑完再决定去处。
  bool _selectionMode = false;
  final Set<String> _selected = <String>{};
  bool _batchBusy = false;

  String _selectionKey(MusicInfo music) => '${music.source.code}:${music.id}';

  void _clearSelection() {
    _selectionMode = false;
    _selected.clear();
    _batchBusy = false;
  }

  void _enterSelection(MusicInfo music) {
    if (_selectionMode) return;
    setState(() {
      _selectionMode = true;
      _selected
        ..clear()
        ..add(_selectionKey(music));
    });
  }

  void _toggleSelection(MusicInfo music) {
    if (_batchBusy) return;
    setState(() {
      final key = _selectionKey(music);
      if (!_selected.remove(key)) _selected.add(key);
      if (_selected.isEmpty) _selectionMode = false;
    });
  }

  void _exitSelection() {
    if (!_selectionMode && _selected.isEmpty) return;
    setState(_clearSelection);
  }

  /// 把新增曲目提交给可播性探测。
  ///
  /// 只有配了网关才能探（探测接口在网关侧）；没配网关时这里静默跳过，
  /// 界面也就不会出现「暂无音源」标记，行为和以前一致。
  void _maybeProbeTracks(PlaylistInfo playlist) {
    if (!ref.read(settingsProvider).autoProbeTracks) return;
    if (playlist.tracks.length <= _probedTrackCount) return;
    _probedTrackCount = playlist.tracks.length;

    final tracks = <GatewayTrack>[];
    for (final music in playlist.tracks) {
      final track = musicInfoToGatewayTrack(music);
      if (track != null) tracks.add(track);
    }
    if (tracks.isEmpty) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(ref.read(trackProbeProvider.notifier).probe(tracks));
    });
  }

  List<MusicInfo> _selectedMusics(PlaylistInfo playlist) => [
    for (final music in playlist.tracks)
      if (_selected.contains(_selectionKey(music))) music,
  ];

  bool _allTracksSelected(PlaylistInfo playlist) =>
      playlist.tracks.isNotEmpty &&
      playlist.tracks.every((m) => _selected.contains(_selectionKey(m)));

  void _toggleSelectAll(PlaylistInfo playlist) {
    if (_batchBusy) return;
    setState(() {
      if (_allTracksSelected(playlist)) {
        _selected.clear();
      } else {
        _selected
          ..clear()
          ..addAll(playlist.tracks.map(_selectionKey));
      }
    });
  }

  /// 批量存 NAS。网关单批 100 首，超过拆开发。
  Future<void> _saveSelectedToNas(PlaylistInfo playlist) async {
    final saved = await _enqueueToNas(_selectedMusics(playlist));
    if (saved && mounted) setState(_clearSelection);
  }

  /// 一键把整个歌单/榜单存到 NAS。上千首的榜单先确认一次，避免误触。
  Future<void> _saveAllToNas(PlaylistInfo playlist) async {
    final musics = playlist.tracks;
    if (musics.isEmpty) return;
    if (ref.read(gatewayClientProvider) == null) return;
    final nasIndex = ref.read(nasLibraryProvider).valueOrNull;
    final alreadyInNas = nasIndex == null
        ? 0
        : musics.where(nasIndex.containsMusic).length;
    if (alreadyInNas == musics.length) {
      showAppToast(
        context,
        '这 ${musics.length} 首都已经在服务器库里了',
        type: AppToastType.info,
      );
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('全部存到服务器库'),
        content: Text(
          '把 ${musics.length} 首加入存歌队列？由网关在后台下载，'
          '可在「存歌队列」查看进度。'
          '${alreadyInNas > 0 ? '\n\n其中 $alreadyInNas 首已经在服务器库里，会自动跳过。' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('全部存入'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _enqueueToNas(musics);
  }

  /// 把一批曲目交给网关入队。返回 true 表示请求已提交（允许部分跳过）。
  ///
  /// 提交前先按 NAS 库索引剔掉已经存在的歌：网关的上游虽然也会跳过重复，
  /// 但那要先把整批提交上去、由上游逐首判断，100 首里 90 首已有时既慢
  /// 又多出一堆「跳过」。本地能算的就在本地算掉，并且给用户一句明确的
  /// 「这几首不用再下」。
  Future<bool> _enqueueToNas(List<MusicInfo> musics) async {
    final client = ref.read(gatewayClientProvider);
    if (client == null || musics.isEmpty) return false;

    final index = ref.read(nasLibraryProvider).valueOrNull;
    final alreadyInNas = <MusicInfo>[];
    final pending = <MusicInfo>[];
    for (final music in musics) {
      if (index?.containsMusic(music) ?? false) {
        alreadyInNas.add(music);
      } else {
        pending.add(music);
      }
    }
    if (pending.isEmpty) {
      if (mounted) {
        showAppToast(
          context,
          '这 ${alreadyInNas.length} 首都已经在服务器库里了',
          type: AppToastType.info,
        );
      }
      return true;
    }

    final tracks = pending
        .map(musicInfoToGatewayTrack)
        .whereType<GatewayTrack>()
        .toList();
    if (tracks.isEmpty) {
      if (mounted) {
        showAppToast(
          context,
          '选中的歌曲没有可入库的平台信息',
          type: AppToastType.warning,
        );
      }
      return false;
    }

    setState(() => _batchBusy = true);
    var accepted = 0;
    var skipped = 0;
    try {
      for (var start = 0; start < tracks.length; start += 100) {
        final end = math.min(start + 100, tracks.length);
        final result = await client.saveToNas(tracks.sublist(start, end));
        accepted += result.accepted;
        skipped += result.skipped;
      }
      // 上游认下或被它跳过，都说明 NAS 侧已经有这首（在队列里或库里），
      // 立即标记，免得用户在这个页面又点一次。
      ref.read(nasLibraryProvider.notifier).markStored(pending);
      if (!mounted) return true;
      final skippedTotal = skipped + alreadyInNas.length;
      showAppToast(
        context,
        accepted > 0
            ? '已加入队列 $accepted 首'
                  '${skippedTotal > 0 ? '，跳过 $skippedTotal 首' : ''}'
            : '这些歌都已在服务器库或存歌队列里',
        type: accepted > 0 ? AppToastType.success : AppToastType.info,
      );
      return true;
    } on GatewayException catch (error) {
      if (!mounted) return false;
      showAppToast(context, error.displayMessage, type: AppToastType.error);
      return false;
    } finally {
      if (mounted) setState(() => _batchBusy = false);
    }
  }

  Future<void> _downloadSelectedToPhone(PlaylistInfo playlist) async {
    final musics = _selectedMusics(playlist);
    if (musics.isEmpty) return;
    final quality = ref.read(settingsProvider).batchDownloadQuality;

    setState(() => _batchBusy = true);
    try {
      final results = await ref
          .read(downloadServiceProvider)
          .downloadMany(
            musics: musics,
            embed: const EmbedRequest.richest(),
            qualityPreference: quality,
          );
      if (!mounted) return;
      final failed = results.where((item) => !item.success).length;
      final succeeded = results.length - failed;
      showAppToast(
        context,
        failed == 0 ? '下载完成：$succeeded 首' : '下载完成：$succeeded 首，失败 $failed 首',
        type: failed == 0 ? AppToastType.success : AppToastType.warning,
      );
      setState(_clearSelection);
    } catch (error) {
      if (!mounted) return;
      setState(() => _batchBusy = false);
      showAppToast(context, '批量下载失败：$error', type: AppToastType.error);
    }
  }

  OnlinePlaylistIdentity get _identity =>
      (source: widget.source, id: widget.playlistId, kind: widget.kind);

  int get _savedTrackLimit =>
      ref.read(onlinePlaylistTrackLimitCacheProvider)[_identity] ??
      onlinePlaylistDetailInitialTrackLimit;

  OnlinePlaylistKey get _key => OnlinePlaylistKey(
    source: widget.source,
    id: widget.playlistId,
    kind: widget.kind,
    maxTracks: _trackLimit,
  );

  String get _returnLocation => switch (widget.kind) {
    OnlineCollectionKind.playlist =>
      '/discover/playlists/${widget.source.code}/${widget.playlistId}',
    OnlineCollectionKind.leaderboard =>
      '/discover/leaderboards/${widget.source.code}/${widget.playlistId}',
    OnlineCollectionKind.album =>
      '/discover/album/${widget.source.code}/${widget.playlistId}',
  };

  String get _detailLabel => '${widget.kind.noun}详情';

  @override
  void initState() {
    super.initState();
    _trackLimit = _savedTrackLimit;
    _summary =
        widget.summary ??
        ref.read(onlinePlaylistSummaryCacheProvider)[_identity];
    _cacheSummary(_summary);
  }

  @override
  void didUpdateWidget(covariant OnlinePlaylistDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final identityChanged =
        oldWidget.source != widget.source ||
        oldWidget.playlistId != widget.playlistId ||
        oldWidget.kind != widget.kind;
    if (identityChanged) {
      _trackLimit = _savedTrackLimit;
      _lastPlaylist = null;
      _summary =
          widget.summary ??
          ref.read(onlinePlaylistSummaryCacheProvider)[_identity];
      _saving = false;
      _removingFavorite = false;
    } else if (widget.summary != null) {
      _summary = widget.summary;
    }
    _cacheSummary(_summary);
  }

  void _cacheSummary(PlaylistSummary? summary) {
    if (summary == null) return;
    final cache = ref.read(onlinePlaylistSummaryCacheProvider);
    if (cache.length >= _summaryCacheLimit && !cache.containsKey(_identity)) {
      cache.remove(cache.keys.first);
    }
    cache[_identity] = summary;
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final carPadModeEnabled =
        ref.watch(
          settingsProvider.select((settings) => settings.carPadModeEnabled),
        ) ||
        CarDisplayLayout.wideOf(context);
    final detail = ref.watch(onlinePlaylistDetailProvider(_key));
    final loaded = detail.asData?.value;
    if (loaded != null) {
      _lastPlaylist = _withDiscoveryArtwork(loaded);
      // Restore the same cached range before PageStorage restores its offset.
      ref.read(onlinePlaylistTrackLimitCacheProvider)[_identity] = _trackLimit;
    }
    final cached = _lastPlaylist;
    if (cached != null && loaded == null) {
      final loadMoreError = detail.whenOrNull(
        error: (error, _) => _friendlyError(error),
      );
      return _buildPlaylist(
        context,
        cached,
        carPadModeEnabled: carPadModeEnabled,
        loadingMore: detail.isLoading,
        loadMoreError: loadMoreError,
      );
    }
    return detail.when(
      loading: () => _DetailLoading(
        summary: _summary,
        source: widget.source,
        playlistId: widget.playlistId,
        kind: widget.kind,
        carPadModeEnabled: carPadModeEnabled,
      ),
      error: (error, _) => _DetailError(
        summary: _summary,
        source: widget.source,
        playlistId: widget.playlistId,
        kind: widget.kind,
        message: _friendlyError(error),
        onRetry: () => ref.invalidate(onlinePlaylistDetailProvider(_key)),
        carPadModeEnabled: carPadModeEnabled,
      ),
      data: (playlist) => _buildPlaylist(
        context,
        _withDiscoveryArtwork(playlist),
        carPadModeEnabled: carPadModeEnabled,
      ),
    );
  }

  PlaylistInfo _withDiscoveryArtwork(PlaylistInfo playlist) {
    final summary = _summary;
    if (summary == null) return playlist;
    return PlaylistInfo(
      id: playlist.id,
      name: playlist.name,
      source: playlist.source,
      tracks: playlist.tracks,
      coverUrl: summary.coverUrl?.trim().isNotEmpty == true
          ? summary.coverUrl
          : playlist.coverUrl,
      creator: playlist.creator,
      description: playlist.description,
      playCount: playlist.playCount,
      trackCount: playlist.trackCount,
    );
  }

  Widget _buildPlaylist(
    BuildContext context,
    PlaylistInfo playlist, {
    required bool carPadModeEnabled,
    bool loadingMore = false,
    String? loadMoreError,
  }) {
    final local = _findSavedPlaylist(
      ref.watch(localPlaylistsProvider),
      playlist,
    );
    final queue = _onlinePlaylistQueue(playlist);
    // 行 → 队列项的对应按「音源 + 歌曲 id」建索引。
    // 以前是拿队列项里那份 musicJson 的 `id` 去比：网关来的曲目 raw 里没有
    // id，永远匹配不上，于是每一行的播放回调都是 null —— 点了毫无反应。
    final queueByKey = <String, DownloadHistoryEntry>{
      for (final entry in queue) '${entry.sourceCode}:${entry.musicId}': entry,
    };
    // 曲目由 provider 直接给到界面，没有单独的回调点，所以在这里判断是否需要
    // 探一批新的。探测本身异步，不阻塞首帧。
    final probes = ref.watch(trackProbeProvider);
    // NAS 库索引：标记「已在 NAS」，并让「存到 NAS」跳过重复曲目。
    // 没配网关时为 null，界面照旧。
    final nasIndex = ref.watch(nasLibraryProvider).valueOrNull;
    // 没有「写服务器库」能力（游客 / 全站只读）时不显示「全部存入服务器库」。
    final canWriteLibrary =
        ref
            .watch(gatewayIdentityProvider)
            .valueOrNull
            ?.has(GatewayCapability.libraryWrite) ??
        true;
    _maybeProbeTracks(playlist);

    final artworkProvider = networkPlaylistArtworkProvider(
      playlist.coverUrl,
      size: _summary == null ? 1200 : discoveryPlaylistArtworkSize,
    );
    final wide = playlistDetailUsesWideLayout(
      context,
      carPadModeEnabled: carPadModeEnabled,
    );
    final metadata = [
      playlist.source.label,
      if (playlist.creator?.trim().isNotEmpty == true) playlist.creator!.trim(),
      '${playlist.totalTracks} 首',
      if (playlist.playCount != null)
        '${_compactCount(playlist.playCount!)} 次播放',
    ].join(' · ');
    return PlaylistArtworkTheme(
      artworkProvider: artworkProvider,
      cacheKey: _onlineArtworkCacheKey(
        widget.source,
        widget.playlistId,
        playlist.coverUrl,
        kind: widget.kind,
      ),
      immersiveStatusBar: !wide,
      child: Builder(
        builder: (context) {
          final scheme = Theme.of(context).colorScheme;
          Future<void> refresh() async {
            ref.invalidate(onlinePlaylistDetailProvider(_key));
            // 别的设备可能刚存了新歌，顺手把 NAS 库索引也对一遍。
            ref.invalidate(nasLibraryProvider);
            await ref.read(onlinePlaylistDetailProvider(_key).future);
          }

          PlaylistDetailActions actionsWith(EdgeInsetsGeometry padding) {
            return PlaylistDetailActions(
              onPlay: queue.isEmpty
                  ? null
                  : () => _playQueue(playlist, queue.first),
              onFavorite: _saving
                  ? null
                  : () => _toggleFavorite(playlist, local),
              // 始终传（哪怕曲目还没到），否则加载完成后多出一个按钮，
              // 会把「播放全部/收藏」挤走 —— 头部在加载前后必须保持稳定。
              // 空歌单时方法内部会直接返回，按钮靠 loading/saveAllBusy 置灰。
              onSaveAll: canWriteLibrary
                  ? () => _saveAllToNas(playlist)
                  : null,
              saveAllBusy: _batchBusy,
              saving: _saving,
              removingFavorite: _removingFavorite,
              saved: local != null,
              favoriteLabel: switch (widget.kind) {
                OnlineCollectionKind.playlist => null,
                OnlineCollectionKind.leaderboard => local != null
                    ? '已收藏'
                    : '收藏榜单',
                OnlineCollectionKind.album => local != null ? '已收藏' : '收藏专辑',
              },
              padding: padding,
            );
          }

          final hasTrackFooter =
              loadingMore ||
              (loadMoreError != null &&
                  playlist.tracks.length < playlist.totalTracks);
          final trackSlivers = <Widget>[
            SliverToBoxAdapter(
              child: _PlaylistTracksHeading(
                count: playlist.tracks.length,
                total: playlist.totalTracks,
                onSelect: _selectionMode || playlist.tracks.isEmpty
                    ? null
                    : () => setState(() => _selectionMode = true),
              ),
            ),
            if (playlist.tracks.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Text(
                    '这个${widget.kind.noun}暂时没有可用歌曲',
                  ),
                ),
              )
            else
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  12,
                  0,
                  12,
                  hasTrackFooter ? 0 : 156,
                ),
                sliver: SliverList.separated(
                  itemCount: playlist.tracks.length,
                  separatorBuilder: (_, _) =>
                      _trackListDivider(context, scheme),
                  itemBuilder: (context, index) {
                    _requestMoreTracksIfNeeded(playlist, index);
                    final music = playlist.tracks[index];
                    final entry = queueByKey['${music.source.code}:${music.id}'];
                    return Center(
                      child: ConstrainedBox(
                        constraints: CarDisplayLayout.contentConstraints(
                          context,
                          maxWidth: 900,
                        ),
                        child: _OnlinePlaylistTrackTile(
                          music: music,
                          onPlay: entry == null
                              ? null
                              : () => _playQueue(playlist, entry),
                          selectionMode: _selectionMode,
                          selected: _selected.contains(_selectionKey(music)),
                          onToggleSelection: () => _toggleSelection(music),
                          onLongPress: () =>
                              unawaited(_showTrackActions(music, playlist)),
                          unplayable:
                              probes[remoteTrackKey(
                                    music.source.code,
                                    music.id,
                                  )]
                                  ?.isDead ??
                              false,
                          inNasLibrary:
                              nasIndex?.containsMusic(music) ?? false,
                        ),
                      ),
                    );
                  },
                ),
              ),
            if (loadingMore)
              const SliverToBoxAdapter(child: _LoadMoreTracksIndicator())
            else if (loadMoreError != null &&
                playlist.tracks.length < playlist.totalTracks)
              SliverToBoxAdapter(
                child: _LoadMoreTracksError(
                  message: loadMoreError,
                  onRetry: () => _loadMoreTracks(playlist),
                ),
              ),
          ];

          return Scaffold(
            backgroundColor: scheme.surface,
            body: Stack(
              fit: StackFit.expand,
              children: [
                wide
                    ? PlaylistWideBody(
                        topBar: ImmersivePlaylistTopBar(
                          title: _detailLabel,
                          onImage: false,
                        ),
                        infoPane: PlaylistWideInfoPane(
                          artworkProvider: artworkProvider,
                          artworkHeroTag: onlinePlaylistArtworkHeroTag(
                            playlist.source,
                            playlist.id,
                            kind: widget.kind,
                          ),
                          title: playlist.name,
                          metadata: metadata,
                          description: playlist.description,
                          actions: actionsWith(const EdgeInsets.only(top: 4)),
                        ),
                        right: AppScrollbar(
                          controller: _scrollController,
                          child: AppRefreshIndicator(
                            onRefresh: refresh,
                            child: CustomScrollView(
                              controller: _scrollController,
                              key: PageStorageKey(
                                'online-playlist-wide-${playlist.source.code}-${playlist.id}',
                              ),
                              physics: const AlwaysScrollableScrollPhysics(
                                parent: BouncingScrollPhysics(),
                              ),
                              slivers: trackSlivers,
                            ),
                          ),
                        ),
                      )
                    : AppScrollbar(
                        controller: _scrollController,
                        child: AppRefreshIndicator(
                          onRefresh: refresh,
                          child: CustomScrollView(
                            controller: _scrollController,
                            key: PageStorageKey(
                              'online-playlist-${playlist.source.code}-${playlist.id}',
                            ),
                            physics: const AlwaysScrollableScrollPhysics(
                              parent: BouncingScrollPhysics(),
                            ),
                            slivers: [
                              SliverToBoxAdapter(
                                child: ImmersivePlaylistHeader(
                                  artworkProvider: artworkProvider,
                                  artworkHeroTag: onlinePlaylistArtworkHeroTag(
                                    playlist.source,
                                    playlist.id,
                                    kind: widget.kind,
                                  ),
                                  topBar: ImmersivePlaylistTopBar(
                                    title: _detailLabel,
                                  ),
                                ),
                              ),
                              SliverToBoxAdapter(
                                child: PlaylistDetailInfo(
                                  title: playlist.name,
                                  metadata: metadata,
                                  description: playlist.description,
                                ),
                              ),
                              SliverToBoxAdapter(
                                child: actionsWith(
                                  const EdgeInsets.fromLTRB(16, 4, 16, 8),
                                ),
                              ),
                              ...trackSlivers,
                            ],
                          ),
                        ),
                      ),
                if (_selectionMode)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: _buildSelectionBar(playlist),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildSelectionBar(PlaylistInfo playlist) {
    final scheme = Theme.of(context).colorScheme;
    final hasGateway = ref.watch(gatewayClientProvider) != null;
    final canWriteLibrary =
        ref
            .watch(gatewayIdentityProvider)
            .valueOrNull
            ?.has(GatewayCapability.libraryWrite) ??
        true;
    final count = _selected.length;
    final allSelected = _allTracksSelected(playlist);
    final nasIndex = ref.watch(nasLibraryProvider).valueOrNull;
    final alreadyInNas = nasIndex == null
        ? 0
        : _selectedMusics(playlist).where(nasIndex.containsMusic).length;
    return Material(
      color: scheme.surfaceContainerHigh,
      elevation: 8,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  TextButton(
                    onPressed: _batchBusy ? null : _exitSelection,
                    child: const Text('取消'),
                  ),
                  Expanded(
                    child: Text(
                      alreadyInNas > 0
                          ? '已选 $count 首 · $alreadyInNas 首已在服务器库'
                          : '已选 $count 首',
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _batchBusy
                        ? null
                        : () => _toggleSelectAll(playlist),
                    child: Text(allSelected ? '取消全选' : '全选'),
                  ),
                ],
              ),
              Row(
                children: [
                  if (hasGateway && canWriteLibrary) ...[
                    Expanded(
                      child: FilledButton.tonalIcon(
                        key: const ValueKey('online-playlist-save-nas'),
                        onPressed: _batchBusy || count == 0
                            ? null
                            : () => _saveSelectedToNas(playlist),
                        icon: const Icon(
                          Icons.download_for_offline_outlined,
                          size: 19,
                        ),
                        label: const Text('存到服务器库'),
                      ),
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: FilledButton.icon(
                      key: const ValueKey('online-playlist-download-phone'),
                      onPressed: _batchBusy || count == 0
                          ? null
                          : () => _downloadSelectedToPhone(playlist),
                      icon: _batchBusy
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.download_rounded, size: 19),
                      label: Text(_batchBusy ? '处理中…' : '下载到手机'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 长按曲目：打开与其他列表一致的完整操作面板。
  ///
  /// 以前长按等于「进入多选」，想收藏一首或下一首播放都无处可点；现在
  /// 长按给全集，多选作为面板里的一项。
  Future<void> _showTrackActions(MusicInfo music, PlaylistInfo playlist) async {
    final queue = _onlinePlaylistQueue(playlist);
    final entry = queue
        .where(
          (item) =>
              item.sourceCode == music.source.code && item.musicId == music.id,
        )
        .firstOrNull;
    final favorites = ref.read(favoritesProvider).valueOrNull ?? const [];
    final favorited = favorites.any((item) => item.id == music.id);
    final playing = ref.read(playerControllerProvider.notifier);
    final canWriteLibrary =
        ref
            .read(gatewayIdentityProvider)
            .valueOrNull
            ?.has(GatewayCapability.libraryWrite) ??
        true;

    await showSongActionsSheet(
      context,
      title: music.name,
      subtitle: [
        if (music.singer.trim().isNotEmpty) music.singer.trim(),
        if (music.meta.albumName.trim().isNotEmpty) music.meta.albumName.trim(),
      ].join(' · '),
      playlistMode: false,
      favorited: favorited,
      onPlay: () {
        if (entry != null) unawaited(_playQueue(playlist, entry));
      },
      onAddNext: () {
        final item = QueueItem.fromMusic(music);
        if (item == null) return;
        playing.enqueueNextItem(item);
        showAppToast(context, '已添加到下一首播放', type: AppToastType.success);
      },
      onAddToQueue: () {
        final item = QueueItem.fromMusic(music);
        if (item == null) return;
        unawaited(playing.enqueueLastItem(item));
        showAppToast(context, '已加入播放队列', type: AppToastType.success);
      },
      onFavorite: () {
        final favorite = favoriteFromMusic(music);
        if (favorite == null) return;
        unawaited(() async {
          final now = await ref
              .read(favoritesProvider.notifier)
              .toggle(favorite);
          if (!mounted) return;
          showAppToast(
            context,
            now ? '已收藏' : '已取消收藏',
            type: AppToastType.success,
          );
        }());
      },
      onAddToPlaylist: () => unawaited(_addTrackToPlaylist(music)),
      onSaveToServer: canWriteLibrary
          ? () => unawaited(_enqueueToNas([music]))
          : null,
      onDownloadToPhone: () => unawaited(_downloadTrackToPhone(music)),
      onSelectMultiple: () => _enterSelection(music),
    );
  }

  Future<void> _addTrackToPlaylist(MusicInfo music) async {
    final destination = await showPlaylistBrowserSheet(
      context,
      mode: PlaylistBrowserMode.addSongs,
    );
    if (!mounted || destination == null) return;
    const prefix = '/playlists/';
    if (!destination.startsWith(prefix)) return;
    final playlistId = destination.substring(prefix.length);
    final store = ref.read(localPlaylistsProvider.notifier);
    final target = store.byId(playlistId);
    if (target == null) {
      showAppToast(context, '歌单不存在或已被删除', type: AppToastType.warning);
      return;
    }
    try {
      final added = await store.addMusic(playlistId, music);
      if (!mounted) return;
      showAppToast(
        context,
        added == 0 ? '歌曲已在「${target.name}」中' : '已添加到「${target.name}」',
        type: added == 0 ? AppToastType.info : AppToastType.success,
      );
    } catch (error) {
      if (!mounted) return;
      showAppToast(context, '添加到歌单失败：$error', type: AppToastType.error);
    }
  }

  Future<void> _downloadTrackToPhone(MusicInfo music) async {
    try {
      final results = await ref
          .read(downloadServiceProvider)
          .downloadMany(
            musics: [music],
            embed: const EmbedRequest.richest(),
            qualityPreference: ref.read(settingsProvider).batchDownloadQuality,
          );
      if (!mounted) return;
      final ok = results.isNotEmpty && results.first.success;
      showAppToast(
        context,
        ok ? '已下载到手机' : '下载失败',
        type: ok ? AppToastType.success : AppToastType.warning,
      );
    } catch (error) {
      if (!mounted) return;
      showAppToast(context, '下载失败：$error', type: AppToastType.error);
    }
  }

  Future<void> _playQueue(
    PlaylistInfo playlist,
    DownloadHistoryEntry selectedEntry,
  ) async {
    final available = await ensureQueueEntryMusicSourceAvailable(
      context,
      selectedEntry,
    );
    if (!available || !mounted) return;

    final queue = _onlinePlaylistQueue(playlist);
    final entry = _matchingQueueEntry(queue, selectedEntry);
    if (entry == null) return;
    final player = ref.read(playerControllerProvider.notifier);
    final api = ref.read(musicApiProvider);

    openPlayer(context, returnLocation: _returnLocation);
    final playback = player.playFromPlaylistQueue(entry, queue);
    if (playlist.tracks.length < playlist.totalTracks) {
      unawaited(
        _expandOnlinePlaylistQueue(
          api: api,
          player: player,
          playlist: playlist,
          kind: widget.kind,
          initialQueue: queue,
        ),
      );
    }
    await playback;
  }

  Future<void> _toggleFavorite(
    PlaylistInfo playlist,
    LocalPlaylist? savedPlaylist,
  ) async {
    if (_saving) return;
    final removing = savedPlaylist != null;
    setState(() {
      _saving = true;
      _removingFavorite = removing;
    });
    try {
      final notifier = ref.read(localPlaylistsProvider.notifier);
      if (savedPlaylist == null) {
        final loaded = await loadOnlineCollection(
          ref.read(musicApiProvider),
          kind: widget.kind,
          source: playlist.source,
          id: playlist.id,
        );
        final fullPlaylist = _withDiscoveryArtwork(loaded);
        await notifier.importOnline(fullPlaylist);
      } else {
        await notifier.delete(savedPlaylist.id);
      }
      if (!mounted) return;
      showAppToast(
        context,
        removing ? '已取消收藏' : '已完整收藏到我的歌单',
        type: AppToastType.success,
      );
    } catch (error) {
      if (!mounted) return;
      showAppToast(
        context,
        '${removing ? '取消收藏' : '收藏'}失败：$error',
        type: AppToastType.error,
      );
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          _removingFavorite = false;
        });
      }
    }
  }

  void _requestMoreTracksIfNeeded(PlaylistInfo playlist, int index) {
    if (index < playlist.tracks.length - 6) return;
    _loadMoreTracks(playlist);
  }

  void _loadMoreTracks(PlaylistInfo playlist) {
    if (!TickerMode.valuesOf(context).enabled) return;
    if (playlist.tracks.length >= playlist.totalTracks) return;
    if (_trackLimit >= playlist.totalTracks) return;
    final next = _trackLimit + onlinePlaylistDetailTrackPageSize;
    final target = next > playlist.totalTracks ? playlist.totalTracks : next;
    if (target <= _trackLimit) return;
    final identity = _identity;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _identity != identity ||
          !TickerMode.valuesOf(context).enabled ||
          _trackLimit >= target) {
        return;
      }
      setState(() => _trackLimit = target);
    });
  }
}

class _OnlinePlaylistTrackTile extends ConsumerStatefulWidget {
  const _OnlinePlaylistTrackTile({
    required this.music,
    required this.onPlay,
    this.selectionMode = false,
    this.selected = false,
    this.onToggleSelection,
    this.onLongPress,
    this.unplayable = false,
    this.inNasLibrary = false,
  });

  final MusicInfo music;
  final VoidCallback? onPlay;
  final bool selectionMode;
  final bool selected;
  final bool unplayable;

  /// 已经在 NAS 音乐库里。点下载时「存到 NAS」那一项会被置灰。
  final bool inNasLibrary;
  final VoidCallback? onToggleSelection;
  final VoidCallback? onLongPress;

  @override
  ConsumerState<_OnlinePlaylistTrackTile> createState() =>
      _OnlinePlaylistTrackTileState();
}

class _OnlinePlaylistTrackTileState
    extends ConsumerState<_OnlinePlaylistTrackTile> {
  late bool _fallbackRequested = _embeddedCover.isEmpty;

  String get _embeddedCover => widget.music.meta.picUrl?.trim() ?? '';

  @override
  void didUpdateWidget(covariant _OnlinePlaylistTrackTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.music.id != widget.music.id) {
      _fallbackRequested = _embeddedCover.isEmpty;
    }
  }

  void _requestFallbackCover() {
    if (_fallbackRequested || !mounted) return;
    setState(() => _fallbackRequested = true);
  }

  @override
  Widget build(BuildContext context) {
    final task = ref.watch(
      downloadProgressProvider.select(
        (value) => value.latestTaskForMusic(widget.music.id),
      ),
    );
    final fallback = _fallbackRequested
        ? ref.watch(onlineTrackCoverProvider(OnlineTrackCoverKey(widget.music)))
        : null;
    final resolved = fallback?.asData?.value?.trim() ?? '';
    final coverUrl = resolved.isNotEmpty ? resolved : _embeddedCover;
    return SearchResultTile(
      music: widget.music,
      coverUrl: coverUrl,
      coverLoading: fallback?.isLoading ?? false,
      onCoverError: _requestFallbackCover,
      downloadTask: task,
      unplayable: widget.unplayable,
      inNasLibrary: widget.inNasLibrary,
      // 列表里的下载按钮不再直接下到手机：先问用户去哪（NAS / 手机）。
      // 已在 NAS 库里时那一项会置灰，避免重复入队。
      onDownload: () =>
          showTrackDownloadTargetSheet(context, ref, widget.music),
      // 多选时点击是勾选；即使这首当前播不了（onPlay 为空）也要能选中。
      onPlay: widget.selectionMode
          ? (widget.onToggleSelection ?? () {})
          : (widget.onPlay ?? () {}),
      onLongPress: widget.onLongPress,
      selectionMode: widget.selectionMode,
      selected: widget.selected,
    );
  }
}

class _DetailLoading extends ConsumerWidget {
  const _DetailLoading({
    required this.summary,
    required this.source,
    required this.playlistId,
    required this.kind,
    required this.carPadModeEnabled,
  });

  final PlaylistSummary? summary;
  final MusicSource source;
  final String playlistId;
  final OnlineCollectionKind kind;
  final bool carPadModeEnabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 骨架要与真实头部按钮数量一致：没有写库能力时不保留存库按钮的位置。
    final canWriteLibrary = ref.gatewayCan(GatewayCapability.libraryWrite);
    final item = summary;
    final artworkProvider = networkPlaylistArtworkProvider(
      item?.coverUrl,
      size: discoveryPlaylistArtworkSize,
    );
    final wide = playlistDetailUsesWideLayout(
      context,
      carPadModeEnabled: carPadModeEnabled,
    );
    final detailLabel = '${kind.noun}详情';
    final title = item?.name ?? detailLabel;
    final metadata = item == null
        ? '正在读取${kind.noun}信息'
        : _summaryMetadata(item);
    final descriptionLoading = item?.description?.trim().isEmpty ?? true;
    return PlaylistArtworkTheme(
      artworkProvider: artworkProvider,
      cacheKey: _onlineArtworkCacheKey(
        source,
        playlistId,
        item?.coverUrl,
        kind: kind,
      ),
      immersiveStatusBar: !wide,
      child: Builder(
        builder: (context) {
          final scheme = Theme.of(context).colorScheme;
          final skeletonSliver = SliverPadding(
            padding: EdgeInsets.fromLTRB(
              12,
              0,
              12,
              ShellBottomArea.contentPadding(context, 150),
            ),
            sliver: SliverList.separated(
              itemCount: wide ? 8 : 5,
              separatorBuilder: (_, _) => _trackListDivider(context, scheme),
              itemBuilder: (_, _) => const _DetailTrackSkeleton(),
            ),
          );
          return Scaffold(
            backgroundColor: scheme.surface,
            body: wide
                ? PlaylistWideBody(
                    topBar: ImmersivePlaylistTopBar(
                      title: detailLabel,
                      onImage: false,
                    ),
                    infoPane: PlaylistWideInfoPane(
                      artworkProvider: artworkProvider,
                      artworkLoading: artworkProvider == null,
                      artworkHeroTag: onlinePlaylistArtworkHeroTag(
                        source,
                        playlistId,
                        kind: kind,
                      ),
                      title: title,
                      metadata: metadata,
                      description: item?.description,
                      descriptionLoading: descriptionLoading,
                      actions: PlaylistDetailActions(
                        loading: true,
                        onSaveAll: canWriteLibrary ? _noop : null,
                        padding: const EdgeInsets.only(top: 4),
                      ),
                    ),
                    right: CustomScrollView(
                      physics: const AlwaysScrollableScrollPhysics(
                        parent: BouncingScrollPhysics(),
                      ),
                      slivers: [
                        SliverToBoxAdapter(
                          child: _PlaylistTracksHeading(
                            count: item?.trackCount,
                          ),
                        ),
                        skeletonSliver,
                      ],
                    ),
                  )
                : CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(
                      parent: BouncingScrollPhysics(),
                    ),
                    slivers: [
                      SliverToBoxAdapter(
                        child: ImmersivePlaylistHeader(
                          artworkProvider: artworkProvider,
                          artworkLoading: artworkProvider == null,
                          artworkHeroTag: onlinePlaylistArtworkHeroTag(
                            source,
                            playlistId,
                            kind: kind,
                          ),
                          topBar: ImmersivePlaylistTopBar(title: detailLabel),
                        ),
                      ),
                      SliverToBoxAdapter(
                        child: PlaylistDetailInfo(
                          title: title,
                          metadata: metadata,
                          description: item?.description,
                          descriptionLoading: descriptionLoading,
                        ),
                      ),
                      SliverToBoxAdapter(
                        // 加载骨架也要和真实按钮数量一致：有存库能力时占满
                        // 三个按钮，否则数据到位后按钮数量变化会让人以为
                        // 页面往下跳了一截。
                        child: PlaylistDetailActions(
                          loading: true,
                          onSaveAll: canWriteLibrary ? _noop : null,
                        ),
                      ),
                      SliverToBoxAdapter(
                        child: _PlaylistTracksHeading(count: item?.trackCount),
                      ),
                      skeletonSliver,
                    ],
                  ),
          );
        },
      ),
    );
  }
}

class _DetailError extends StatelessWidget {
  const _DetailError({
    required this.summary,
    required this.source,
    required this.playlistId,
    required this.kind,
    required this.message,
    required this.onRetry,
    required this.carPadModeEnabled,
  });

  final PlaylistSummary? summary;
  final MusicSource source;
  final String playlistId;
  final OnlineCollectionKind kind;
  final String message;
  final VoidCallback onRetry;
  final bool carPadModeEnabled;

  @override
  Widget build(BuildContext context) {
    final item = summary;
    final artworkProvider = networkPlaylistArtworkProvider(
      item?.coverUrl,
      size: discoveryPlaylistArtworkSize,
    );
    final wide = playlistDetailUsesWideLayout(
      context,
      carPadModeEnabled: carPadModeEnabled,
    );
    final detailLabel = '${kind.noun}详情';
    final title = item?.name ?? detailLabel;
    final metadata = item == null ? source.label : _summaryMetadata(item);
    final errorContent = Center(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          28,
          24,
          28,
          ShellBottomArea.contentPadding(context, 140),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded, size: 44),
            const SizedBox(height: 14),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 14),
            IconButton.filledTonal(
              tooltip: '重试',
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
      ),
    );
    return PlaylistArtworkTheme(
      artworkProvider: artworkProvider,
      cacheKey: _onlineArtworkCacheKey(
        source,
        playlistId,
        item?.coverUrl,
        kind: kind,
      ),
      immersiveStatusBar: !wide,
      child: Builder(
        builder: (context) {
          final scheme = Theme.of(context).colorScheme;
          return Scaffold(
            backgroundColor: scheme.surface,
            body: wide
                ? PlaylistWideBody(
                    topBar: ImmersivePlaylistTopBar(
                      title: detailLabel,
                      onImage: false,
                    ),
                    infoPane: PlaylistWideInfoPane(
                      artworkProvider: artworkProvider,
                      artworkHeroTag: onlinePlaylistArtworkHeroTag(
                        source,
                        playlistId,
                        kind: kind,
                      ),
                      title: title,
                      metadata: metadata,
                      description: item?.description,
                    ),
                    right: errorContent,
                  )
                : CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(
                      parent: BouncingScrollPhysics(),
                    ),
                    slivers: [
                      SliverToBoxAdapter(
                        child: ImmersivePlaylistHeader(
                          artworkProvider: artworkProvider,
                          artworkHeroTag: onlinePlaylistArtworkHeroTag(
                            source,
                            playlistId,
                            kind: kind,
                          ),
                          topBar: ImmersivePlaylistTopBar(title: detailLabel),
                        ),
                      ),
                      SliverToBoxAdapter(
                        child: PlaylistDetailInfo(
                          title: title,
                          metadata: metadata,
                          description: item?.description,
                        ),
                      ),
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: errorContent,
                      ),
                    ],
                  ),
          );
        },
      ),
    );
  }
}

class _PlaylistTracksHeading extends StatelessWidget {
  const _PlaylistTracksHeading({this.count, this.total, this.onSelect});

  final int? count;
  final int? total;

  /// 进入多选。传空则不显示按钮（例如加载中）。
  final VoidCallback? onSelect;

  String get _label {
    final loaded = count;
    final all = total;
    if (loaded == null) return '歌曲';
    if (all != null && all > loaded) return '歌曲  $loaded/$all';
    return '歌曲  $loaded';
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, onSelect == null ? 16 : 8, 8),
      child: Center(
        child: ConstrainedBox(
          constraints: CarDisplayLayout.contentConstraints(
            context,
            maxWidth: 900,
          ),
          child: SizedBox(
            height: 24,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _label,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0,
                    ),
                  ),
                ),
                if (onSelect != null)
                  TextButton.icon(
                    key: const ValueKey('online-playlist-select-mode'),
                    onPressed: onSelect,
                    // 固定 24 高：加载态没有这个按钮，高度一变会把下面
                    // 整段内容推下去（有测试盯着两态的行位置一致）。
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 24),
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: const Icon(Icons.checklist_rounded, size: 17),
                    label: const Text('多选'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _LoadMoreTracksIndicator extends StatelessWidget {
  const _LoadMoreTracksIndicator();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        12,
        16,
        ShellBottomArea.contentPadding(context, 156),
      ),
      child: const Center(
        child: SizedBox.square(
          dimension: 22,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
      ),
    );
  }
}

class _LoadMoreTracksError extends StatelessWidget {
  const _LoadMoreTracksError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        12,
        16,
        ShellBottomArea.contentPadding(context, 156),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: CarDisplayLayout.contentConstraints(
            context,
            maxWidth: 900,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  message,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                tooltip: '重试',
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DetailTrackSkeleton extends StatelessWidget {
  const _DetailTrackSkeleton();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 与数据态的 SearchResultTile 行保持同宽同高（900 限宽居中、行高 62、
    // 封面 44），loading → data 切换不跳动。
    return Center(
      child: ConstrainedBox(
        constraints: CarDisplayLayout.contentConstraints(
          context,
          maxWidth: 900,
        ),
        child: SizedBox(
          key: const ValueKey('detail-track-skeleton'),
          height: 62,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 2, 2, 2),
            child: Row(
              children: [
                const ClipRRect(
                  borderRadius: BorderRadius.all(Radius.circular(8)),
                  child: SizedBox.square(
                    dimension: 44,
                    child: CoverLoadingSkeleton(),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      FractionallySizedBox(
                        widthFactor: 0.58,
                        child: Container(
                          height: 12,
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(6),
                          ),
                        ),
                      ),
                      const SizedBox(height: 9),
                      FractionallySizedBox(
                        widthFactor: 0.36,
                        child: Container(
                          height: 9,
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainerHigh,
                            borderRadius: BorderRadius.circular(5),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 44),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Widget _trackListDivider(BuildContext context, ColorScheme scheme) {
  return Center(
    child: ConstrainedBox(
      constraints: CarDisplayLayout.contentConstraints(context, maxWidth: 900),
      child: Divider(
        height: 1,
        indent: 56,
        color: scheme.outlineVariant.withValues(alpha: 0.35),
      ),
    ),
  );
}

String _summaryMetadata(PlaylistSummary summary) {
  return [
    summary.source.label,
    if (summary.creator?.trim().isNotEmpty == true) summary.creator!.trim(),
    if (summary.trackCount != null) '${summary.trackCount} 首',
    if (summary.playCount != null) '${_compactCount(summary.playCount!)} 次播放',
  ].join(' · ');
}

String _onlineArtworkCacheKey(
  MusicSource source,
  String playlistId,
  String? coverUrl, {
  OnlineCollectionKind kind = OnlineCollectionKind.playlist,
}) {
  return 'online:${kind.name}:${source.code}:$playlistId:'
      '${coverUrl?.trim() ?? ''}';
}

List<DownloadHistoryEntry> _onlinePlaylistQueue(PlaylistInfo playlist) {
  final queueId = 'online:${playlist.source.code}:${playlist.id}';
  final queue = <DownloadHistoryEntry>[];
  for (final music in playlist.tracks) {
    final entry = PlaylistTrack.fromMusicInfo(
      music,
    ).toQueueEntry(playlistId: queueId);
    if (entry != null) queue.add(entry);
  }
  return queue;
}

DownloadHistoryEntry? _matchingQueueEntry(
  Iterable<DownloadHistoryEntry> queue,
  DownloadHistoryEntry selected,
) {
  for (final entry in queue) {
    if (entry.id == selected.id ||
        (entry.sourceCode == selected.sourceCode &&
            entry.musicId == selected.musicId)) {
      return entry;
    }
  }
  return null;
}

Future<void> _expandOnlinePlaylistQueue({
  required MusicBackend api,
  required PlayerController player,
  required PlaylistInfo playlist,
  required OnlineCollectionKind kind,
  required List<DownloadHistoryEntry> initialQueue,
}) async {
  try {
    final fullPlaylist = await loadOnlineCollection(
      api,
      kind: kind,
      source: playlist.source,
      id: playlist.id,
    );
    final fullQueue = _onlinePlaylistQueue(fullPlaylist);
    player.expandPlaylistQueue(
      expectedQueue: initialQueue,
      expandedQueue: fullQueue,
    );
  } catch (error) {
    await AppLogger.write(
      'player',
      'expand online playlist queue failed: $error',
    );
  }
}

LocalPlaylist? _findSavedPlaylist(
  List<LocalPlaylist> playlists,
  PlaylistInfo online,
) {
  for (final playlist in playlists) {
    if (playlist.originSourceCode == online.source.code &&
        playlist.originPlaylistId == online.id) {
      return playlist;
    }
  }
  return null;
}

String _compactCount(int count) {
  if (count >= 100000000) {
    return '${(count / 100000000).toStringAsFixed(count >= 1000000000 ? 0 : 1)}亿';
  }
  if (count >= 10000) {
    return '${(count / 10000).toStringAsFixed(count >= 100000 ? 0 : 1)}万';
  }
  return '$count';
}

String _friendlyError(Object error) {
  final value = error.toString().replaceFirst('Exception: ', '').trim();
  return value.isEmpty ? '歌单加载失败，请稍后重试' : value;
}
