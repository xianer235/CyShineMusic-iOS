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
import '../player/player_controller.dart';
import '../shell/shell_navigation.dart';
import 'gateway_media.dart';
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
      final result = _isToplist
          ? await client.toplistTracks(
              source: widget.source,
              id: widget.id,
              page: page,
            )
          : await client.playlistTracks(
              source: widget.source,
              id: widget.id,
              page: page,
            );
      if (!mounted) return;
      setState(() {
        _songs.addAll(result.songs);
        _page = page;
        _total = result.total;
        _totalPages = result.totalPages <= 0 ? 1 : result.totalPages;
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
    openPlayer(context, returnLocation: '/gateway/$_kindPath');
    try {
      await ref.read(playerControllerProvider.notifier).playFromMusic(music);
    } on Object catch (error) {
      if (!mounted) return;
      showAppToast(context, '$error', type: AppToastType.error);
    }
  }

  String get _kindPath => _isToplist ? 'toplist' : 'playlist';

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

  /// 播完自动续播。理由同探索页：播放队列绑下载历史，在线曲目进不去。
  String? _autoAdvancedId;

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

  @override
  Widget build(BuildContext context) {
    ref.listen<PlayerState>(playerControllerProvider, _handlePlayerChanged);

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
        _buildHeader(),
        Expanded(child: _buildBody(client, currentId)),
      ],
    );
  }

  Widget _buildHeader() {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final subtitle = [
      gatewaySourceLabel(widget.source),
      if (_total > 0) '$_total 首',
    ].join(' · ');

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 8, 6),
      child: Row(
        children: [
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
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          TextButton.icon(
            onPressed: _songs.isEmpty || _savingAll ? null : _saveAll,
            icon: _savingAll
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.playlist_add_check_rounded, size: 19),
            label: Text(_savingAll ? '提交中' : '全部存到 NAS'),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(GatewayClient client, String? currentId) {
    if (_loading) return const Center(child: CircularProgressIndicator());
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
      return const GatewayNoticeCard(
        icon: Icons.music_off_rounded,
        title: '这个歌单是空的',
        message: '上游没有返回曲目，可能是歌单已失效，或者需要登录才能查看。',
      );
    }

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
                currentId == '${source.code}:${track.id}:remote';
            return GatewayTrackTile(
              track: track,
              indexLabel: _isToplist ? '${index + 1}' : null,
              coverUrl: client.coverUrl(track.coverPath),
              coverHeaders: client.imageHeaders,
              playing: playing,
              saving: _saving.contains(_key(track)),
              onTap: () => _play(track),
              onSave: () => _saveOne(track),
            );
          },
        ),
      ),
    );
  }
}
