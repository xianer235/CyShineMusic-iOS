import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_config.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/models/enums.dart';
import '../../core/ui/app_refresh_indicator.dart';
import '../../core/ui/app_scrollbar.dart';
import '../../core/ui/app_toast.dart';
import '../player/player_controller.dart';
import '../shell/shell_navigation.dart';
import 'gateway_media.dart';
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

enum _SearchKind { song, playlist }

class _GatewayExplorePageState extends ConsumerState<GatewayExplorePage> {
  static const Duration _debounce = Duration(milliseconds: 400);
  static const List<MusicSource> _sources = [
    MusicSource.all,
    MusicSource.wy,
    MusicSource.tx,
    MusicSource.kg,
    MusicSource.kw,
    MusicSource.mg,
  ];

  final TextEditingController _searchController = TextEditingController();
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

  // 首页（无关键词时）
  List<GatewayToplistGroup> _toplists = const <GatewayToplistGroup>[];
  List<GatewayCollection> _recommend = const <GatewayCollection>[];
  // 首帧就是加载态：配置读盘期间不该闪一下「没有推荐内容」。
  bool _homeLoading = true;
  String? _homeError;

  /// 正在提交「存到 NAS」的曲目（source:id），避免重复点击。
  final Set<String> _saving = <String>{};

  /// 已因播放结束自动续播过的曲目，避免同一首反复触发。
  String? _autoAdvancedId;

  @override
  void initState() {
    super.initState();
    unawaited(_bootstrap());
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
      _query = next;
      if (next.isEmpty) {
        setState(() {
          _songs.clear();
          _collections.clear();
          _total = 0;
          _hasMore = false;
          _error = null;
        });
        return;
      }
      unawaited(_search(reset: true));
    });
  }

  Future<void> _loadHome() async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) return;
    setState(() {
      _homeLoading = true;
      _homeError = null;
    });
    try {
      // 两路都慢（榜单页 594KB），并发拿，谁失败都不影响另一个。
      final results = await Future.wait<Object>([
        client.recommend(),
        client.toplists(),
      ]);
      if (!mounted) return;
      setState(() {
        _recommend = results[0] as List<GatewayCollection>;
        _toplists = results[1] as List<GatewayToplistGroup>;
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
        type: _kind == _SearchKind.song ? 'song' : 'playlist',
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
    openPlayer(context, returnLocation: '/gateway');
    try {
      await ref.read(playerControllerProvider.notifier).playFromMusic(music);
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

  /// 队列绑的是下载历史，在线曲目进不去，「下一首」在播放页不可用；
  /// 在页面层补自动续播，保证点一首能顺着听下去。
  void _handlePlayerChanged(PlayerState? previous, PlayerState next) {
    if (!mounted) return;
    if (next.processingState != PlayerProcessingState.completed) return;
    if (next.playbackMode == PlayerPlaybackMode.repeatOne) return;
    final track = next.track;
    if (track == null || _songs.isEmpty) return;
    if (_autoAdvancedId == track.id) return;

    final index = _songs.indexWhere((item) {
      final source = musicSourceFromGateway(item.source);
      return source != null && '${source.code}:${item.id}:remote' == track.id;
    });
    if (index < 0 || index + 1 >= _songs.length) return;

    _autoAdvancedId = track.id;
    final music = gatewayTrackToMusicInfo(_songs[index + 1]);
    if (music == null) return;
    unawaited(ref.read(playerControllerProvider.notifier).playFromMusic(music));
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
    ref.listen<PlayerState>(playerControllerProvider, _handlePlayerChanged);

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
        message: '探索全网要经过网关查 music-dl。填好地址和令牌后，这里就能搜歌、看榜单，并一键存到 NAS。',
        actionLabel: '去设置网关',
        onAction: () => context.go('/settings/gateway'),
      );
    }

    return Column(
      children: [
        _buildSearchBar(),
        _buildFilterRow(),
        if (_searching) _buildSearchSummary(),
        Expanded(child: _searching ? _buildSearchBody() : _buildHomeBody()),
      ],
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
              onChanged: _handleQueryChanged,
              onSubmitted: (value) {
                final next = value.trim();
                if (next == _query) return;
                _query = next;
                unawaited(_search(reset: true));
              },
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: _kind == _SearchKind.song ? '搜歌名、歌手、专辑' : '搜歌单',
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
              setState(() => _kind = value);
              if (_query.isNotEmpty) unawaited(_search(reset: true));
            },
            itemBuilder: (context) => const [
              PopupMenuItem(value: _SearchKind.song, child: Text('搜单曲')),
              PopupMenuItem(value: _SearchKind.playlist, child: Text('搜歌单')),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  Text(
                    _kind == _SearchKind.song ? '单曲' : '歌单',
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
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 14),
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
                  setState(() => _source = source);
                  if (_query.isNotEmpty) unawaited(_search(reset: true));
                },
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
    if (_loading) buffer.write(' · 搜索中');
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
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return GatewayNoticeCard(
        icon: Icons.cloud_off_rounded,
        title: '搜索失败',
        message: _error!,
        actionLabel: '重试',
        onAction: () => _search(reset: true),
        secondaryLabel: '检查网关设置',
        onSecondary: () => context.go('/settings/gateway'),
      );
    }
    if (_kind == _SearchKind.playlist) {
      if (_collections.isEmpty) {
        return const GatewayNoticeCard(
          icon: Icons.queue_music_rounded,
          title: '没搜到歌单',
          message: '换个关键词试试。歌单搜索比单曲慢，第一次可能要等十几秒。',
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
              onTap: () => _play(track),
              onSave: () => _save(track),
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
              onTap: () =>
                  _openCollection('playlist', item.source, item.id, item.name),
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
    if (_recommend.isEmpty && _toplists.isEmpty) {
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
                '长按/点右侧按钮把单曲存到 NAS；歌单详情里可以整单入库。',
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
              onTap: () =>
                  _openCollection('playlist', item.source, item.id, item.name),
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
    final parts = <String>[
      gatewaySourceLabel(item.source),
      if (item.creator.isNotEmpty) item.creator,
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
