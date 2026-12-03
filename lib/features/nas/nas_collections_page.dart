import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_config.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/ui/app_refresh_indicator.dart';
import '../../core/ui/app_scrollbar.dart';
import '../../core/ui/app_toast.dart';
import '../gateway/gateway_media.dart';
import '../gateway/gateway_widgets.dart';
import '../player/player_controller.dart';
import '../shell/shell_navigation.dart';

/// music-dl 的"集合"列表（网关 `/api/library/collections`）。
///
/// 集合是 music-dl 自己库里的整单（导入过的歌单 / 收藏），和「探索全网」
/// 里的平台歌单不同：它在 NAS 上，不依赖上游还活着。
class NasCollectionsPage extends ConsumerStatefulWidget {
  const NasCollectionsPage({super.key});

  @override
  ConsumerState<NasCollectionsPage> createState() => _NasCollectionsPageState();
}

class _NasCollectionsPageState extends ConsumerState<NasCollectionsPage> {
  List<NasCollection> _collections = const <NasCollection>[];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_bootstrap());
  }

  /// 等配置读盘完成再请求，理由同其他网关页面。
  Future<void> _bootstrap() async {
    await ref.read(gatewayConfigProvider.future);
    if (!mounted) return;
    await _load();
  }

  Future<void> _load() async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final collections = await client.libraryCollections();
      if (!mounted) return;
      setState(() {
        _collections = collections;
        _loading = false;
      });
    } on GatewayException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.displayMessage;
      });
    }
  }

  /// 走 go_router 深链，路由由 shell 统一挂载；title 放 query，
  /// 详情页拿不到时还能退化成"集合"。
  void _open(NasCollection collection) {
    final path = '/nas/collections/${Uri.encodeComponent(collection.id)}';
    final uri = Uri(path: path, queryParameters: {'title': collection.name});
    context.push(uri.toString());
  }

  @override
  Widget build(BuildContext context) {
    final client = ref.watch(gatewayClientProvider);
    if (client == null) {
      return GatewayNoticeCard(
        icon: Icons.lan_outlined,
        title: '还没有连接网关',
        message: '集合存在 NAS 的 music-dl 里，要经过网关读取。',
        actionLabel: '去设置网关',
        onAction: () => context.go('/settings/gateway'),
      );
    }
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return GatewayNoticeCard(
        icon: Icons.cloud_off_rounded,
        title: '没读到集合',
        message: _error!,
        actionLabel: '重试',
        onAction: _load,
      );
    }
    if (_collections.isEmpty) {
      return const GatewayNoticeCard(
        icon: Icons.collections_bookmark_outlined,
        title: 'music-dl 里还没有集合',
        message: '在 music-dl 里导入一个歌单后，它会作为集合出现在这里，可以整单播放。',
      );
    }

    return AppRefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 6),
        itemCount: _collections.length,
        itemBuilder: (context, index) {
          final collection = _collections[index];
          return ListTile(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 4,
            ),
            leading: GatewayCover(
              url: client.coverUrl(collection.coverPath),
              headers: client.imageHeaders,
              size: 48,
              radius: 10,
            ),
            title: Text(
              collection.name.isEmpty ? '(未命名集合)' : collection.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              _subtitle(collection),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.chevron_right_rounded, size: 20),
            onTap: () => _open(collection),
          );
        },
      ),
    );
  }

  String _subtitle(NasCollection collection) {
    final parts = <String>['${collection.trackCount} 首'];
    if (collection.kind.isNotEmpty) parts.add(collection.kind);
    if (collection.source.isNotEmpty) {
      parts.add(gatewaySourceLabel(collection.source));
    }
    return parts.join(' · ');
  }
}

/// 某个集合里的曲目。
///
/// 集合里的歌可能来自在线平台（导入时带来源），也可能已经落在本地；
/// 播放统一交给 `playFromMusic`，由音源解析按 `source` 选网关接口。
class NasCollectionSongsPage extends ConsumerStatefulWidget {
  const NasCollectionSongsPage({
    super.key,
    required this.collectionId,
    required this.title,
  });

  final String collectionId;
  final String title;

  @override
  ConsumerState<NasCollectionSongsPage> createState() =>
      _NasCollectionSongsPageState();
}

class _NasCollectionSongsPageState
    extends ConsumerState<NasCollectionSongsPage> {
  final ScrollController _scrollController = ScrollController();
  List<GatewayTrack> _songs = const <GatewayTrack>[];
  bool _loading = true;
  String? _error;

  /// 已经因播放结束自动续播过的曲目，避免同一首反复触发。
  String? _autoAdvancedId;

  @override
  void initState() {
    super.initState();
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    await ref.read(gatewayConfigProvider.future);
    if (!mounted) return;
    await _load();
  }

  Future<void> _load() async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final songs = await client.libraryCollectionSongs(widget.collectionId);
      if (!mounted) return;
      setState(() {
        _songs = songs;
        _loading = false;
      });
    } on GatewayException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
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
    openPlayer(context, returnLocation: '/nas/collections');
    try {
      await ref.read(playerControllerProvider.notifier).playFromMusic(music);
    } on Object catch (error) {
      if (!mounted) return;
      showAppToast(context, '$error', type: AppToastType.error);
    }
  }

  /// 播放队列绑的是下载历史，NAS/在线曲目进不去；在页面层补上自动续播。
  void _handlePlayerChanged(PlayerState? previous, PlayerState next) {
    if (!mounted) return;
    if (next.processingState != PlayerProcessingState.completed) return;
    if (next.playbackMode == PlayerPlaybackMode.repeatOne) return;

    final current = next.track;
    if (current == null || _songs.isEmpty) return;
    if (_autoAdvancedId == current.id) return;

    final index = _songs.indexWhere((item) {
      final source = musicSourceFromGateway(item.source);
      return source != null && '${source.code}:${item.id}:remote' == current.id;
    });
    if (index < 0 || index + 1 >= _songs.length) return;

    _autoAdvancedId = current.id;
    final music = gatewayTrackToMusicInfo(_songs[index + 1]);
    if (music == null) return;
    unawaited(ref.read(playerControllerProvider.notifier).playFromMusic(music));
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<PlayerState>(playerControllerProvider, _handlePlayerChanged);

    final client = ref.watch(gatewayClientProvider);
    final scheme = Theme.of(context).colorScheme;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.title.isEmpty ? '集合' : widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _songs.isEmpty ? '读取中…' : '共 ${_songs.length} 首',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(child: _buildBody(client)),
      ],
    );
  }

  Widget _buildBody(GatewayClient? client) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return GatewayNoticeCard(
        icon: Icons.cloud_off_rounded,
        title: '没读到集合里的歌',
        message: _error!,
        actionLabel: '重试',
        onAction: _load,
      );
    }
    if (_songs.isEmpty) {
      return const GatewayNoticeCard(
        icon: Icons.music_off_rounded,
        title: '这个集合是空的',
        message: 'music-dl 里这个集合还没有曲目。',
      );
    }

    final currentId = ref.watch(
      playerControllerProvider.select((state) => state.track?.id),
    );

    return AppRefreshIndicator(
      onRefresh: _load,
      child: AppScrollbar(
        controller: _scrollController,
        child: ListView.separated(
          controller: _scrollController,
          padding: const EdgeInsets.only(bottom: 24),
          itemCount: _songs.length,
          separatorBuilder: (_, _) =>
              const Divider(height: 1, indent: 18, endIndent: 18),
          itemBuilder: (context, index) {
            final track = _songs[index];
            final source = musicSourceFromGateway(track.source);
            final playing =
                source != null &&
                currentId == '${source.code}:${track.id}:remote';
            return _CollectionSongRow(
              track: track,
              coverUrl: client?.coverUrl(track.coverPath),
              coverHeaders: client?.imageHeaders,
              playing: playing,
              onTap: () => _play(track),
            );
          },
        ),
      ),
    );
  }
}

class _CollectionSongRow extends StatelessWidget {
  const _CollectionSongRow({
    required this.track,
    required this.coverUrl,
    required this.coverHeaders,
    required this.playing,
    required this.onTap,
  });

  final GatewayTrack track;
  final String? coverUrl;
  final Map<String, String>? coverHeaders;
  final bool playing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final subtitle = [
      track.displayArtist,
      if (track.album.isNotEmpty) track.album,
    ].join(' · ');

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            GatewayCover(
              url: coverUrl,
              headers: coverHeaders,
              playing: playing,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    track.title.isEmpty ? '(无标题)' : track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                      color: playing ? scheme.primary : scheme.onSurface,
                      fontWeight: playing ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              track.intervalLabel ?? '',
              style: Theme.of(
                context,
              ).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
