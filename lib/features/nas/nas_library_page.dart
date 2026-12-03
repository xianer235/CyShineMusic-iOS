import 'dart:async';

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
import '../player/player_controller.dart';
import '../shell/shell_navigation.dart';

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
    raw: <String, dynamic>{'album': track.album, 'filename': track.filename},
  );
}

/// 与 [PlayerTrack.fromMusic] 生成的 id 保持一致（`来源:曲目:remote`）。
String _playerTrackId(String trackId) =>
    '${MusicSource.nas.code}:$trackId:remote';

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

  /// 已经因播放结束自动续播过的曲目 id，避免同一首反复触发。
  String? _autoAdvancedTrackId;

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
    super.dispose();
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
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_searchDebounce, () {
      final next = value.trim();
      if (next == _query) return;
      _query = next;
      unawaited(_load(reset: true));
    });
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
        query: _query.isEmpty ? null : _query,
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
    openPlayer(context, returnLocation: '/nas');
    try {
      await ref
          .read(playerControllerProvider.notifier)
          .playFromMusic(nasTrackToMusicInfo(track));
    } on Object catch (error) {
      if (!mounted) return;
      showAppToast(context, '$error', type: AppToastType.error);
    }
  }

  /// 播放器的队列绑的是"下载历史"条目，NAS 曲目进不去，所以「下一首」
  /// 在播放页不可用。这里在页面层补上播完自动续播，保证顺序听歌不断。
  void _handlePlayerChanged(PlayerState? previous, PlayerState next) {
    if (!mounted) return;
    if (next.processingState != PlayerProcessingState.completed) return;
    if (next.playbackMode == PlayerPlaybackMode.repeatOne) return;

    final track = next.track;
    if (track == null) return;
    if (!track.id.startsWith('${MusicSource.nas.code}:')) return;
    if (_autoAdvancedTrackId == track.id) return;

    final index = _tracks.indexWhere(
      (item) => _playerTrackId(item.id) == track.id,
    );
    if (index < 0 || index + 1 >= _tracks.length) return;

    _autoAdvancedTrackId = track.id;
    unawaited(
      ref
          .read(playerControllerProvider.notifier)
          .playFromMusic(nasTrackToMusicInfo(_tracks[index + 1])),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<PlayerState>(playerControllerProvider, _handlePlayerChanged);

    final configAsync = ref.watch(gatewayConfigProvider);
    final config = configAsync.valueOrNull;

    if (config == null) {
      if (configAsync.hasError) {
        return _CenteredCard(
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
      return _CenteredCard(
        icon: Icons.lan_outlined,
        title: '还没有连接网关',
        message: 'NAS 音乐库通过网关读取。填好网关地址和令牌，这里就会列出你存进 NAS 的歌。',
        actionLabel: '去设置网关',
        onAction: () => context.go('/settings/gateway'),
      );
    }

    return Column(
      children: [
        _SearchBar(
          controller: _searchController,
          onChanged: _handleQueryChanged,
          onRefresh: () => _load(reset: true),
        ),
        _SummaryBar(
          total: _total,
          shown: _tracks.length,
          query: _query,
          loading: _loading,
        ),
        Expanded(child: _buildList()),
      ],
    );
  }

  Widget _buildList() {
    if (_loading && _tracks.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _tracks.isEmpty) {
      return _CenteredCard(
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
      return _CenteredCard(
        icon: Icons.library_music_outlined,
        title: _query.isEmpty ? 'NAS 上还没有歌' : '没搜到',
        message: _query.isEmpty
            ? '在「探索全网」里搜到喜欢的歌，点右侧的下载图标就会存到 NAS，存好后出现在这里。'
            : '换个关键词试试，比如只填歌名或只填歌手。',
        actionLabel: _query.isEmpty ? '去探索全网' : null,
        onAction: _query.isEmpty ? () => context.go('/gateway') : null,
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
          padding: const EdgeInsets.only(bottom: 24),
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
            );
          },
        ),
      ),
    );
  }
}

class _SearchBar extends StatelessWidget {
  const _SearchBar({
    required this.controller,
    required this.onChanged,
    required this.onRefresh,
  });

  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: controller,
              onChanged: onChanged,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: '搜歌名、歌手、专辑',
                isDense: true,
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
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
          IconButton(
            tooltip: '刷新曲库',
            onPressed: () => onRefresh(),
            icon: const Icon(Icons.refresh_rounded),
          ),
          IconButton(
            tooltip: '探索全网',
            onPressed: () => context.go('/gateway'),
            icon: const Icon(Icons.travel_explore_rounded),
          ),
          IconButton(
            tooltip: '本机歌曲',
            onPressed: () => context.go('/songs'),
            icon: const Icon(Icons.smartphone_rounded),
          ),
        ],
      ),
    );
  }
}

class _SummaryBar extends StatelessWidget {
  const _SummaryBar({
    required this.total,
    required this.shown,
    required this.query,
    required this.loading,
  });

  final int total;
  final int shown;
  final String query;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = Theme.of(
      context,
    ).textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant);

    final buffer = StringBuffer('共 $total 首');
    if (query.isNotEmpty) buffer.write('，匹配「$query」');
    if (shown > 0 && shown < total) buffer.write('，已加载 $shown');
    if (loading) buffer.write(' · 加载中');

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(buffer.toString(), style: style),
      ),
    );
  }
}

class _NasTrackRow extends StatelessWidget {
  const _NasTrackRow({
    required this.track,
    required this.coverUrl,
    required this.coverHeaders,
    required this.playing,
    required this.onTap,
  });

  final NasTrack track;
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
            _Cover(url: coverUrl, headers: coverHeaders, playing: playing),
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

class _Cover extends StatelessWidget {
  const _Cover({
    required this.url,
    required this.headers,
    required this.playing,
  });

  static const double _size = 44;

  final String? url;
  final Map<String, String>? headers;
  final bool playing;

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
      child: playing
          ? Icon(Icons.graphic_eq_rounded, size: 20, color: scheme.primary)
          : const CoverUnavailablePlaceholder(iconSize: 18),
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

class _CenteredCard extends StatelessWidget {
  const _CenteredCard({
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
    this.secondaryLabel,
    this.onSecondary,
  });

  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 44, color: scheme.onSurfaceVariant),
            const SizedBox(height: 16),
            Text(
              title,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: Text(
                message,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.5,
                ),
                textAlign: TextAlign.center,
              ),
            ),
            if (actionLabel != null) ...[
              const SizedBox(height: 20),
              FilledButton(onPressed: onAction, child: Text(actionLabel!)),
            ],
            if (secondaryLabel != null) ...[
              const SizedBox(height: 8),
              TextButton(onPressed: onSecondary, child: Text(secondaryLabel!)),
            ],
          ],
        ),
      ),
    );
  }
}
