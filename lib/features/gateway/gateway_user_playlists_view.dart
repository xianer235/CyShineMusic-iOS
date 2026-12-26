import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_config.dart';
import '../../core/gateway/gateway_cover.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/gateway/gateway_track_mapper.dart';
import '../../core/models/enums.dart';
import '../../core/ui/app_refresh_indicator.dart';
import '../../core/ui/app_scrollbar.dart';
import '../shell/shell_bottom_area.dart';
import 'gateway_widgets.dart';

/// 上游 `/music/user_playlists` 支持读取个人歌单的平台。
///
/// 必须与 go-music-dl 的 `GetUserPlaylistSourceNames()` 保持一致
/// （netease / qq / kugou / soda / spotify）；App 目前没有汽水与 Spotify
/// 音源，所以只有前三个。上游对不支持的值不会报错，而是回退成“全部支持
/// 平台”，界面必须先拦住，否则酷我 / 咪咕页签会显示别家歌单。
const Set<MusicSource> _userPlaylistSources = <MusicSource>{
  MusicSource.wy,
  MusicSource.tx,
  MusicSource.kg,
};

/// 「我的歌单」页签：当前平台账号里创建 / 收藏的歌单。
///
/// 需要网关 `account` 能力（入口由发现页按能力决定是否出现），且上游
/// music-dl 已配置对应平台的登录态（Cookie / 扫码）。都没配时上游返回空，
/// 页面给一句可执行的提示，不当作错误。
class UserPlaylistsView extends ConsumerStatefulWidget {
  const UserPlaylistsView({super.key, required this.source});

  final MusicSource source;

  @override
  ConsumerState<UserPlaylistsView> createState() => _UserPlaylistsViewState();
}

class _UserPlaylistsViewState extends ConsumerState<UserPlaylistsView> {
  final ScrollController _scrollController = ScrollController();
  List<GatewayCollection>? _items;
  bool _loading = false;
  String? _error;
  int _request = 0;

  bool get _supported => _userPlaylistSources.contains(widget.source);

  @override
  void initState() {
    super.initState();
    if (_supported) unawaited(_bootstrap());
  }

  @override
  void didUpdateWidget(covariant UserPlaylistsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source == widget.source) return;
    // 作废还在路上的请求，避免旧平台的歌单晚到后覆盖新平台。
    _request++;
    _items = null;
    _error = null;
    _loading = false;
    if (_supported) unawaited(_bootstrap());
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    try {
      await ref.read(gatewayConfigProvider.future);
    } catch (_) {
      // 配置读盘失败按「未连接网关」处理，交给 build 里的空客户端提示。
    }
    if (!mounted) return;
    await _load();
  }

  Future<void> _load() async {
    if (!_supported) return;
    final client = ref.read(gatewayClientProvider);
    if (client == null) {
      setState(() {
        _loading = false;
        _error = null;
        _items = const <GatewayCollection>[];
      });
      return;
    }
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final code = gatewaySourceCode(widget.source);
      final raw = await client.userPlaylists(sources: [code]);
      if (!mounted || request != _request) return;
      setState(() {
        _items = raw
            .where(
              (item) =>
                  item.id.isNotEmpty &&
                  item.name.isNotEmpty &&
                  (item.source.isEmpty || item.source == code),
            )
            .toList(growable: false);
        _loading = false;
      });
    } on GatewayException catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _error = error.displayMessage;
        _loading = false;
      });
    }
  }

  void _openPlaylist(GatewayCollection item) {
    final source = musicSourceFromGateway(item.source) ?? widget.source;
    context.push(
      '/discover/playlists/${source.code}/${Uri.encodeComponent(item.id)}',
    );
  }

  @override
  Widget build(BuildContext context) {
    final client = ref.watch(gatewayClientProvider);
    // 进入页面时网关还没配好（_items 已是空列表），之后在设置页保存地址/
    // 令牌或换了网关，客户端会从 null 变成新实例：这里补拉一次，否则会一
    // 直停在「没有读到个人歌单」的误导提示上。
    ref.listen<GatewayClient?>(gatewayClientProvider, (previous, next) {
      if (!_supported || next == null || identical(previous, next)) return;
      if (_items == null) return; // 首次加载还在进行，_bootstrap 会自己拉
      _request++;
      unawaited(_load());
    });
    if (!_supported) {
      return GatewayNoticeCard(
        icon: Icons.library_music_outlined,
        title: '这个平台暂不支持我的歌单',
        message: '平台账号歌单目前支持网易云、QQ、酷狗，换顶上的音源再试。',
      );
    }
    if (client == null) {
      return GatewayNoticeCard(
        icon: Icons.lan_outlined,
        title: '还没有连接网关',
        message: '平台账号歌单要从 music-dl 取，先填网关地址和令牌。',
        actionLabel: '去设置网关',
        onAction: () => context.go('/settings/gateway'),
      );
    }
    if (_error != null) {
      return GatewayNoticeCard(
        icon: Icons.cloud_off_rounded,
        title: '没读到我的歌单',
        message: _error!,
        actionLabel: '重试',
        onAction: _load,
      );
    }
    final items = _items;
    if (items == null) return const Center(child: CircularProgressIndicator());
    if (_loading && items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (items.isEmpty) {
      return GatewayNoticeCard(
        icon: Icons.playlist_remove_rounded,
        title: '没有读到 ${widget.source.label} 的个人歌单',
        message: '可能还没在服务器的 music-dl 里登录这个平台账号，或这个账号下没有歌单。',
        actionLabel: '重新加载',
        onAction: _load,
      );
    }

    return AppRefreshIndicator(
      onRefresh: _load,
      child: AppScrollbar(
        controller: _scrollController,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final columns = constraints.maxWidth >= 720 ? 3 : 2;
            // 封面是 1:1 正方形，卡片高度随列宽变化：固定 246 在宽屏（3 列）
            // 或多列时封面本身就超过 246，标题被挤出卡片。按列宽 + 文字区算。
            const padding = 32.0;
            const gap = 12.0;
            final cardWidth =
                (constraints.maxWidth - padding - gap * (columns - 1)) /
                columns;
            final textScale = MediaQuery.textScalerOf(
              context,
            ).scale(1).clamp(1.0, 1.6);
            return GridView.builder(
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(
                parent: BouncingScrollPhysics(),
              ),
              padding: EdgeInsets.fromLTRB(
                16,
                6,
                16,
                ShellBottomArea.contentPadding(context, 156),
              ),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisSpacing: 14,
                crossAxisSpacing: gap,
                // 封面 + 6/2 间距 + 两行标题 + 一行副标题（默认字号下约 44）。
                mainAxisExtent: cardWidth + 44 * textScale + 4,
              ),
              itemCount: items.length,
              itemBuilder: (context, index) {
                final item = items[index];
                return GatewayCollectionCard(
                  name: item.name,
                  coverUrl: signedCoverUrl(client, item.coverPath),
                  coverHeaders: client.imageHeaders,
                  subtitle: _subtitle(item),
                  onTap: () => _openPlaylist(item),
                );
              },
            );
          },
        ),
      ),
    );
  }

  String _subtitle(GatewayCollection item) {
    final parts = <String>[
      if (item.creator.isNotEmpty) item.creator,
      if (item.trackCount > 0) '${item.trackCount} 首',
    ];
    if (parts.isEmpty) return widget.source.label;
    return parts.join(' · ');
  }
}
