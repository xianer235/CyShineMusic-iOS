import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/gateway/gateway_track_mapper.dart';
import '../../core/models/enums.dart';
import '../../core/ui/app_refresh_indicator.dart';
import '../../core/ui/app_scrollbar.dart';
import 'gateway_widgets.dart';

/// 支持歌单分类的源。顺序按国内常用度排，网关允许任意 source，
/// 但 App 只暴露有现成标签与映射的这五个，避免出现「英文代码」的选项。
const List<MusicSource> _categorySources = [
  MusicSource.wy,
  MusicSource.tx,
  MusicSource.kg,
  MusicSource.kw,
  MusicSource.mg,
];

/// 歌单分类：先选平台，再看这个平台的分类。
///
/// 为什么单独一页而不是塞进探索页：分类是每个平台各自一套（同一个「摇滚」，
/// 网易云和 QQ 的 id 也不同），混在一屏会变成一堆分不清来源的方块。
/// 先选平台这一步省不掉。
class GatewayCategoriesPage extends ConsumerStatefulWidget {
  const GatewayCategoriesPage({super.key});

  @override
  ConsumerState<GatewayCategoriesPage> createState() =>
      _GatewayCategoriesPageState();
}

class _GatewayCategoriesPageState extends ConsumerState<GatewayCategoriesPage> {
  MusicSource _source = _categorySources.first;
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
        sources: [gatewaySourceCode(_source)],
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

  void _selectSource(MusicSource source) {
    if (source == _source) return;
    setState(() {
      _source = source;
      _categories = const [];
    });
    unawaited(_load());
  }

  void _openCategory(GatewayCollection category) {
    final uri = Uri(
      path: '/gateway/category',
      queryParameters: {
        'source': category.source.isEmpty
            ? gatewaySourceCode(_source)
            : category.source,
        'id': category.id,
        'name': category.name,
      },
    );
    context.go(uri.toString());
  }

  @override
  Widget build(BuildContext context) {
    final client = ref.watch(gatewayClientProvider);
    if (client == null) {
      return GatewayNoticeCard(
        icon: Icons.lan_outlined,
        title: '还没有连接网关',
        message: '歌单分类要从 music-dl 取，先填网关地址和令牌。',
        actionLabel: '去设置网关',
        onAction: () => context.go('/settings/gateway'),
      );
    }

    return Column(
      children: [
        _SourceChips(
          sources: _categorySources,
          selected: _source,
          onSelected: _selectSource,
        ),
        Expanded(child: _buildBody(client)),
      ],
    );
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
        message: '换个平台看看，或者直接回探索页搜歌名。',
        actionLabel: '回到探索',
        onAction: () => context.go('/gateway'),
      );
    }

    return AppRefreshIndicator(
      onRefresh: _load,
      child: AppScrollbar(
        controller: _scrollController,
        child: GridView.builder(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(
            parent: BouncingScrollPhysics(),
          ),
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            mainAxisExtent: 62,
          ),
          itemCount: _categories.length,
          itemBuilder: (context, index) {
            final category = _categories[index];
            return _CategoryTile(
              name: category.name.isEmpty ? '(未命名分类)' : category.name,
              onTap: () => _openCategory(category),
            );
          },
        ),
      ),
    );
  }
}

class _SourceChips extends StatelessWidget {
  const _SourceChips({
    required this.sources,
    required this.selected,
    required this.onSelected,
  });

  final List<MusicSource> sources;
  final MusicSource selected;
  final ValueChanged<MusicSource> onSelected;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          for (final source in sources)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(source.label),
                selected: source == selected,
                visualDensity: VisualDensity.compact,
                labelStyle: Theme.of(context).textTheme.labelMedium,
                onSelected: (_) => onSelected(source),
              ),
            ),
        ],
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
    final uri = Uri(
      path: '/gateway/playlist',
      queryParameters: {
        'source': item.source,
        'id': item.id,
        'name': item.name,
      },
    );
    context.go(uri.toString());
  }

  @override
  Widget build(BuildContext context) {
    final client = ref.watch(gatewayClientProvider);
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
        message: '换个分类，或者回探索页直接搜歌名。',
      );
    }

    return AppRefreshIndicator(
      onRefresh: _load,
      child: AppScrollbar(
        controller: _scrollController,
        child: GridView.builder(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(
            parent: BouncingScrollPhysics(),
          ),
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            mainAxisSpacing: 14,
            crossAxisSpacing: 12,
            mainAxisExtent: 246,
          ),
          itemCount: _playlists.length,
          itemBuilder: (context, index) {
            final item = _playlists[index];
            return GatewayCollectionCard(
              name: item.name,
              coverUrl: client.coverUrl(item.coverPath),
              coverHeaders: client.imageHeaders,
              subtitle: _subtitle(item),
              onTap: () => _openPlaylist(item),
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
