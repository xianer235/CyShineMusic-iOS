import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/enums.dart';
import '../../core/ui/car_display_layout.dart';
import '../gateway/gateway_categories_page.dart';
import '../shell/shell_bottom_area.dart';
import '../shell/widgets/shell_header.dart';
import 'discovery_controller.dart';
import 'leaderboards_page.dart';
import 'widgets/featured_playlists_view.dart';

/// 「浏览」：找新歌的集中入口。
///
/// 发现首页只管「跟我有关的内容」（最近播放 / 最近添加），排行榜、精选歌单、
/// 分类三件事合并到这里，音源在顶部切一次、三个页签跟着走。
///
/// 以前这三块分散在：发现页（精选 + 榜单）、歌单分类页（还带一次「先选平台」）、
/// 探索全网（同一批数据再做一遍）。同一个音源要在三处各选一次，是「每个页面
/// 都不太一样」的直接来源。
class DiscoveryBrowsePage extends ConsumerStatefulWidget {
  const DiscoveryBrowsePage({super.key, this.initialTab = 0});

  /// 0 排行榜 / 1 精选歌单 / 2 分类。
  final int initialTab;

  @override
  ConsumerState<DiscoveryBrowsePage> createState() =>
      _DiscoveryBrowsePageState();
}

class _DiscoveryBrowsePageState extends ConsumerState<DiscoveryBrowsePage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: 3,
      initialIndex: widget.initialTab.clamp(0, 2),
      vsync: this,
    );
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sources = ref.watch(discoverySourcesProvider);
    final selected = ref.watch(selectedDiscoverySourceProvider);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      body: Column(
        children: [
          // 发现区页面自绘顶栏：详情页的容器变换需要导航器高度不变。
          const ShellSectionHeader(title: '浏览', compact: true, fontSize: 22),
          _SourceChips(
            sources: sources,
            selected: selected,
            onSelected: (source) =>
                ref.read(selectedDiscoverySourceProvider.notifier).state =
                    source,
          ),
          TabBar(
            controller: _tabs,
            labelStyle: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
            labelColor: scheme.primary,
            unselectedLabelColor: scheme.onSurfaceVariant,
            indicatorColor: scheme.primary,
            indicatorSize: TabBarIndicatorSize.label,
            dividerColor: Colors.transparent,
            tabs: const [
              Tab(text: '排行榜'),
              Tab(text: '精选歌单'),
              Tab(text: '分类'),
            ],
          ),
          const SizedBox(height: 4),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                LeaderboardsView(source: selected),
                FeaturedPlaylistsView(source: selected),
                PlaylistCategoriesView(source: selected),
              ],
            ),
          ),
        ],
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
    if (sources.length <= 1) return const SizedBox(height: 6);
    return SizedBox(
      height: 46,
      child: Center(
        child: ConstrainedBox(
          constraints: CarDisplayLayout.contentConstraints(
            context,
            maxWidth: 960,
          ),
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            children: [
              for (final source in sources)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    key: ValueKey('discovery-source-${source.code}'),
                    label: Text(source.label),
                    selected: source == selected,
                    visualDensity: VisualDensity.compact,
                    labelStyle: Theme.of(context).textTheme.labelMedium,
                    onSelected: (_) => onSelected(source),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 首页上的「去逛逛」，也是浏览页唯一的正门。
class BrowseEntryCard extends StatelessWidget {
  const BrowseEntryCard({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainer,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const ValueKey('discovery-browse-entry'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(
                  Icons.travel_explore_rounded,
                  color: scheme.onPrimaryContainer,
                ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '去逛逛',
                      style: TextStyle(
                        color: scheme.onSurface,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '排行榜 · 精选歌单 · 按风格分类',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}

/// 浏览页底部留白统一走这个常量，三个页签的列表尾部不会一高一低。
double browseBottomPadding(BuildContext context) =>
    ShellBottomArea.contentPadding(context, 156);
