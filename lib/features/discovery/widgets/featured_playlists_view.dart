import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/music_api.dart';
import '../../../core/models/enums.dart';
import '../../../core/models/playlist_summary.dart';
import '../../../core/ui/app_refresh_indicator.dart';
import '../../../core/ui/car_display_layout.dart';
import '../../shell/shell_bottom_area.dart';
import '../discovery_controller.dart';
import 'discovery_helpers.dart';
import 'discovery_placeholders.dart';
import 'featured_category_menu.dart';
import 'masonry_playlist_grid.dart';

/// 「精选歌单」列表：滚动分页的瀑布流网格。
///
/// 原来是发现页里嵌着的私有实现（跟着 PageView 的音源分页走）。发现页拆成
/// 「首页 / 浏览」两层后，这一块整体搬进浏览页的「精选歌单」页签，音源由
/// 浏览页顶部统一切换，所以这里只按传入的 [source] 取数。
class FeaturedPlaylistsView extends ConsumerStatefulWidget {
  const FeaturedPlaylistsView({super.key, required this.source});

  final MusicSource source;

  @override
  ConsumerState<FeaturedPlaylistsView> createState() =>
      _FeaturedPlaylistsViewState();
}

class _FeaturedPlaylistsViewState extends ConsumerState<FeaturedPlaylistsView> {
  final ScrollController _scrollController = ScrollController();
  late List<PlaylistSummary> _items;
  var _nextPage = 2;
  var _loadingMore = false;
  var _hasMore = true;
  var _adoptScheduled = false;

  /// 已经采纳过的首屏数据引用。只有 provider 换了一份新列表（切分类、
  /// 下拉刷新）才重置本地分页；否则「已加载 60 条」会被第一页的 30 条反复盖掉。
  List<PlaylistSummary>? _adopted;
  Object? _loadMoreError;

  /// 只认已到达的数据；分类切换期间 provider 处于 loading，此时不分页。
  List<PlaylistSummary>? get _loadedItems =>
      _featured.isLoading ? null : _featured.asData?.value;

  AsyncValue<List<PlaylistSummary>> get _featured =>
      ref.watch(featuredPlaylistsProvider(widget.source));

  @override
  void initState() {
    super.initState();
    _items = const <PlaylistSummary>[];
    _scrollController.addListener(_maybeLoadMore);
    _scheduleFillViewport();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (TickerMode.valuesOf(context).enabled) _scheduleFillViewport();
  }

  @override
  void didUpdateWidget(covariant FeaturedPlaylistsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source) {
      _reset(null);
      _scheduleFillViewport();
    }
  }

  @override
  void dispose() {
    _scrollController
      ..removeListener(_maybeLoadMore)
      ..dispose();
    super.dispose();
  }

  void _reset(List<PlaylistSummary>? items) {
    _items = List<PlaylistSummary>.from(items ?? const <PlaylistSummary>[]);
    _nextPage = 2;
    _loadingMore = false;
    _hasMore = items != null && items.isNotEmpty;
    _loadMoreError = null;
  }

  void _scheduleFillViewport() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeLoadMore());
  }

  void _maybeLoadMore() {
    if (!mounted ||
        !TickerMode.valuesOf(context).enabled ||
        !_scrollController.hasClients ||
        _scrollController.position.extentAfter > 600) {
      return;
    }
    _loadMore();
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });
    try {
      final page = await ref
          .read(musicApiProvider)
          .featuredPlaylists(
            source: widget.source,
            page: _nextPage,
            limit: discoveryPlaylistPageSize,
            categoryId: ref.read(
              selectedDiscoveryCategoryProvider(widget.source),
            ),
          );
      if (!mounted) return;
      final seen = _items.map((item) => item.key).toSet();
      final additions = [
        for (final item in page)
          if (seen.add(item.key)) item,
      ];
      setState(() {
        _items.addAll(additions);
        _nextPage++;
        _hasMore = page.isNotEmpty && additions.isNotEmpty;
      });
      if (_hasMore) _scheduleFillViewport();
    } catch (error) {
      if (!mounted) return;
      setState(() => _loadMoreError = error);
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _refresh() async {
    _adopted = null;
    ref.invalidate(featuredPlaylistsProvider(widget.source));
    final next = await ref.read(featuredPlaylistsProvider(widget.source).future);
    if (!mounted) return;
    setState(() => _reset(next));
  }

  /// 首屏数据（或切分类后的新一页）到达时，把本地分页列表重置成它。
  void _adoptFirstPage(List<PlaylistSummary>? loaded) {
    if (loaded == null) return;
    final sameLength = loaded.length == _items.length;
    final sameHead =
        loaded.isEmpty ||
        _items.isEmpty ||
        loaded.first.key == _items.first.key;
    if (sameLength && sameHead) return;
    setState(() => _reset(loaded));
    if (_hasMore) _scheduleFillViewport();
  }

  @override
  Widget build(BuildContext context) {
    final featured = ref.watch(featuredPlaylistsProvider(widget.source));
    final loaded = featured.isLoading ? null : featured.asData?.value;
    // 首屏是缓存的：build 时 data 已经在手，不会再有「新值到达」的回调，
    // 所以这里补一次调度。重复调度由 _adoptFirstPage 自身判等收敛。
    if (loaded != null && !_adoptScheduled) {
      _adoptScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _adoptScheduled = false;
        if (mounted) _adoptFirstPage(loaded);
      });
    }

    return AppRefreshIndicator(
      onRefresh: _refresh,
      child: CustomScrollView(
        key: PageStorageKey('featured-${widget.source.code}-scroll'),
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(
          parent: BouncingScrollPhysics(),
        ),
        slivers: [
          SliverToBoxAdapter(
            child: Center(
              child: ConstrainedBox(
                constraints: CarDisplayLayout.contentConstraints(
                  context,
                  maxWidth: 960,
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
                  child: Row(
                    children: [
                      Text(
                        '精选歌单',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const Spacer(),
                      // 分类菜单「最热 / 最新 / 推荐」和它控制的那块内容
                      // 在同一行，不再用悬浮按钮压住封面。
                      FeaturedCategoryMenu(source: widget.source),
                    ],
                  ),
                ),
              ),
            ),
          ),
          ..._buildBody(featured, loaded),
        ],
      ),
    );
  }

  List<Widget> _buildBody(
    AsyncValue<List<PlaylistSummary>> featured,
    List<PlaylistSummary>? loaded,
  ) {
    if (loaded == null) {
      final error = featured.error;
      if (error != null && !featured.isLoading) {
        return [
          SliverToBoxAdapter(
            child: discoveryIsUnavailable(error)
                ? DiscoverySectionUnavailable(
                    message: discoveryFriendlyError(error),
                  )
                : DiscoverySectionError(
                    message: discoveryFriendlyError(error),
                    onRetry: () => ref.invalidate(
                      featuredPlaylistsProvider(widget.source),
                    ),
                  ),
          ),
        ];
      }
      return const [SliverToBoxAdapter(child: DiscoverySectionLoading())];
    }
    if (_items.isEmpty) {
      return const [SliverToBoxAdapter(child: DiscoverySectionEmpty())];
    }
    return [
      SliverPadding(
        padding: EdgeInsets.fromLTRB(
          12,
          0,
          12,
          ShellBottomArea.contentPadding(context, 156),
        ),
        sliver: SliverToBoxAdapter(
          child: Center(
            child: ConstrainedBox(
              constraints: CarDisplayLayout.contentConstraints(
                context,
                maxWidth: 960,
              ),
              child: MasonryPlaylistGrid(items: _items),
            ),
          ),
        ),
      ),
      if (_loadingMore)
        const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.only(top: 18, bottom: 40),
            child: Center(child: CircularProgressIndicator()),
          ),
        )
      else if (_loadMoreError != null)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 14, bottom: 40),
            child: Center(
              child: IconButton.filledTonal(
                tooltip: '重新加载',
                onPressed: _loadMore,
                icon: const Icon(Icons.refresh_rounded),
              ),
            ),
          ),
        ),
    ];
  }
}
