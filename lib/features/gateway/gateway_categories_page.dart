import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_cover.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/gateway/gateway_track_mapper.dart';
import '../../core/models/enums.dart';
import '../../core/ui/app_refresh_indicator.dart';
import '../../core/ui/app_scrollbar.dart';
import '../shell/shell_back_target.dart';
import '../shell/shell_bottom_area.dart';
import '../shell/widgets/shell_header.dart';
import 'gateway_widgets.dart';

/// 歌单分类：看某个平台的分类列表。
///
/// 平台不再在这一页选：浏览页顶部有音源切换，三个页签（排行榜 / 精选 / 分类）
/// 跟着同一个音源走。原来这一页自带一排平台 chips，等于同一个选择在两处各做
/// 一次，用户切完发现页的音源进来还得再切一遍。
class PlaylistCategoriesView extends ConsumerStatefulWidget {
  const PlaylistCategoriesView({super.key, required this.source});

  final MusicSource source;

  @override
  ConsumerState<PlaylistCategoriesView> createState() =>
      _PlaylistCategoriesViewState();
}

class _PlaylistCategoriesViewState
    extends ConsumerState<PlaylistCategoriesView> {
  List<GatewayCollection> _categories = const [];
  bool _loading = true;
  String? _error;
  int _request = 0;
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant PlaylistCategoriesView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source) {
      _categories = const [];
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) {
      setState(() {
        _loading = false;
        _error = null;
      });
      return;
    }
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await client.playlistCategories(
        sources: [gatewaySourceCode(widget.source)],
      );
      if (!mounted || request != _request) return;
      setState(() {
        // 用「有名字」过滤，不能用「有 id」：music-dl 的「全部」分类 href
        // 只有 category_name、没有 category_id（上游各源会自己兜底成全部）。
        // 按 id 过滤会把「全部」吞掉，只剩几个子分类。
        _categories = items
            .where((item) => item.name.isNotEmpty)
            .toList(growable: false);
        _loading = false;
      });
    } on GatewayException catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _error = error.statusCode == 424 ? '音乐源页面结构变了，网关需要更新' : error.message;
        _loading = false;
      });
    }
  }

  void _openCategory(GatewayCollection category) {
    final uri = Uri(
      path: '/discover/category',
      queryParameters: {
        'source': category.source.isEmpty
            ? gatewaySourceCode(widget.source)
            : category.source,
        'id': category.id,
        'name': category.name,
      },
    );
    // push：返回时回到浏览页的分类页签，而不是发现首页。
    context.push(uri.toString());
  }

  @override
  Widget build(BuildContext context) {
    final client = ref.watch(gatewayClientProvider);
    // 进页时还没配网关，之后保存配置 / 换网关会自动重拉，不必切页或重进。
    ref.listen<GatewayClient?>(gatewayClientProvider, (previous, next) {
      if (identical(previous, next) || next == null) return;
      unawaited(_load());
    });
    if (client == null) {
      return GatewayNoticeCard(
        icon: Icons.lan_outlined,
        title: '还没有连接网关',
        message: '歌单分类要从 music-dl 取，先填网关地址和令牌。',
        actionLabel: '去设置网关',
        onAction: () => context.go('/settings/gateway'),
      );
    }
    return _buildBody(client);
  }

  Widget _buildBody(GatewayClient client) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return GatewayNoticeCard(
        icon: Icons.category_outlined,
        title: '没读到分类',
        message: _error!,
        actionLabel: '重试',
        onAction: _load,
      );
    }
    if (_categories.isEmpty) {
      return GatewayNoticeCard(
        icon: Icons.category_outlined,
        title: '这个平台没有分类',
        message: '顶栏换个音源试试，或者用发现页的搜索框直接搜歌名。',
      );
    }

    return AppRefreshIndicator(
      onRefresh: _load,
      child: AppScrollbar(
        controller: _scrollController,
        child: LayoutBuilder(
          builder: (context, constraints) {
            const horizontalPadding = 32.0;
            const gap = 10.0;
            final available = constraints.maxWidth - horizontalPadding;
            final columns = gatewayCollectionColumns(available);
            // 分类名最多两行（bodyMedium 行高 20×2）+ 上下内边距 20 + 余量。
            final tileHeight = 40 * gatewayTextScaleOf(context) + 24;
            return GridView.builder(
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(
                parent: BouncingScrollPhysics(),
              ),
              padding: EdgeInsets.fromLTRB(
                16,
                4,
                16,
                ShellBottomArea.contentPadding(context, 156),
              ),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisSpacing: 10,
                crossAxisSpacing: gap,
                mainAxisExtent: tileHeight,
              ),
              itemCount: _categories.length,
              itemBuilder: (context, index) {
                final category = _categories[index];
                return _CategoryTile(
                  name: category.name.isEmpty ? '(未命名分类)' : category.name,
                  onTap: () => _openCategory(category),
                );
              },
            );
          },
        ),
      ),
    );
  }
}

class _CategoryTile extends StatelessWidget {
  const _CategoryTile({required this.name, required this.onTap});

  final String name;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(
                    context,
                  ).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 某个分类下的歌单。
///
/// 上游这个接口一次给最多 120 个歌单、且忽略 page 参数，所以没有分页，
/// 一次拉完就是全部——不要在这里做「加载更多」，那会永远没有第二页。
class GatewayCategoryPlaylistsPage extends ConsumerStatefulWidget {
  const GatewayCategoryPlaylistsPage({
    super.key,
    required this.source,
    required this.categoryId,
    required this.categoryName,
  });

  final String source;
  final String categoryId;
  final String categoryName;

  @override
  ConsumerState<GatewayCategoryPlaylistsPage> createState() =>
      _GatewayCategoryPlaylistsPageState();
}

class _GatewayCategoryPlaylistsPageState
    extends ConsumerState<GatewayCategoryPlaylistsPage> {
  List<GatewayCollection> _playlists = const [];
  bool _loading = true;
  String? _error;
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) {
      setState(() => _loading = false);
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await client.categoryPlaylists(
        source: widget.source,
        categoryId: widget.categoryId,
        categoryName: widget.categoryName,
      );
      if (!mounted) return;
      setState(() {
        _playlists = items
            .where((item) => item.id.isNotEmpty)
            .toList(growable: false);
        _loading = false;
      });
    } on GatewayException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    }
  }

  void _openPlaylist(GatewayCollection item) {
    final source =
        musicSourceFromGateway(item.source) ??
        musicSourceFromGateway(widget.source);
    if (source == null) return;
    context.push(
      '/discover/playlists/${source.code}/${Uri.encodeComponent(item.id)}',
    );
  }

  @override
  Widget build(BuildContext context) {
    final client = ref.watch(gatewayClientProvider);
    // 进页时还没配网关，之后配好或换了网关要自动重拉。
    ref.listen<GatewayClient?>(gatewayClientProvider, (previous, next) {
      if (identical(previous, next) || next == null) return;
      unawaited(_load());
    });
    return Column(
      children: [
        // 发现区的路由由 AppShell 让出顶栏空间（详情页容器变换需要导航器
        // 高度不变），所以这一页必须自己画标题行。原来漏了这一步：整页没有
        // 标题，也没有返回箭头，只能靠 iOS 边缘手势退出去。
        ShellSectionHeader(
          title: widget.categoryName.isEmpty ? '分类歌单' : widget.categoryName,
          compact: true,
          fontSize: 22,
          onBack: () => shellDismissPage(
            context,
            location: '/discover/category',
            playlistBackLocation: '/songs',
          ),
        ),
        Expanded(child: _buildBody(client)),
      ],
    );
  }

  Widget _buildBody(GatewayClient? client) {
    if (client == null) {
      return GatewayNoticeCard(
        icon: Icons.lan_outlined,
        title: '还没有连接网关',
        message: '先填网关地址和令牌，才能看分类歌单。',
        actionLabel: '去设置网关',
        onAction: () => context.go('/settings/gateway'),
      );
    }
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return GatewayNoticeCard(
        icon: Icons.cloud_off_rounded,
        title: '没读到歌单',
        message: _error!,
        actionLabel: '重试',
        onAction: _load,
      );
    }
    if (_playlists.isEmpty) {
      return const GatewayNoticeCard(
        icon: Icons.playlist_remove_rounded,
        title: '这个分类下没有歌单',
        message: '换个分类，或者回发现页直接搜歌名。',
      );
    }

    return AppRefreshIndicator(
      onRefresh: _load,
      child: AppScrollbar(
        controller: _scrollController,
        child: LayoutBuilder(
          builder: (context, constraints) {
            const horizontalPadding = 32.0;
            const gap = 12.0;
            final available = constraints.maxWidth - horizontalPadding;
            final columns = gatewayCollectionColumns(available);
            final cardWidth = (available - gap * (columns - 1)) / columns;
            return GridView.builder(
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(
                parent: BouncingScrollPhysics(),
              ),
              padding: EdgeInsets.fromLTRB(
                16,
                4,
                16,
                ShellBottomArea.contentPadding(context, 156),
              ),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisSpacing: 14,
                crossAxisSpacing: gap,
                mainAxisExtent: gatewayCollectionTileHeight(context, cardWidth),
              ),
              itemCount: _playlists.length,
              itemBuilder: (context, index) {
                final item = _playlists[index];
                return GatewayCollectionCard(
                  name: item.name,
                  // 必须用签名地址：GatewayCover 对绝对地址不发 Authorization
                  // 头（防止把令牌泄露给第三方图床），而 /api/cover 需要鉴权。
                  // 这里以前用的是未签名的 client.coverUrl，绝对地址又带不了头，
                  // 结果全部 401，分类歌单一张封面都出不来。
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
    final parts = [
      if (item.creator.isNotEmpty) item.creator,
      if (item.trackCount > 0) '${item.trackCount} 首',
    ];
    if (parts.isEmpty) return widget.categoryName;
    return parts.join(' · ');
  }
}
