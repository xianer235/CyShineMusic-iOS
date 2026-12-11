import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/enums.dart';
import '../../core/ui/app_refresh_indicator.dart';
import '../../core/ui/car_display_layout.dart';
import '../gateway/gateway_categories_page.dart';
import '../shell/shell_bottom_area.dart';
import 'discovery_controller.dart';
import 'leaderboards_page.dart';
import 'widgets/featured_playlists_view.dart';
import 'widgets/new_library_strip.dart';
import 'widgets/recent_playback_strip.dart';

/// 发现首页。
///
/// 曾经分成两层：首页只放「最近播放 / 最近入库」，排行榜、精选歌单、分类
/// 藏在另一个「浏览」页里，标题右侧和页面底部各给了一个入口。两个入口指
/// 同一个地方，点进去才看得到内容——这一步完全是多余的，所以 2026-12-12
/// 把浏览页收回本页，成为四个并列页签：
///
///   最近（默认） / 排行榜 / 精选歌单 / 分类
///
/// 音源（网易云 / QQ / 酷狗…）在页签上方切一次，四个页签跟着走。原来同一个
/// 音源要在发现页、分类页、探索页各选一遍，是「每个页面都不太一样」的来源。
class DiscoveryContent extends ConsumerStatefulWidget {
  const DiscoveryContent({super.key, this.initialTab = 0});

  /// 0 最近 / 1 排行榜 / 2 精选歌单 / 3 分类。
  final int initialTab;

  @override
  ConsumerState<DiscoveryContent> createState() => _DiscoveryContentState();
}

class _DiscoveryContentState extends ConsumerState<DiscoveryContent>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;

  static const _maxTab = 3;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: 4,
      initialIndex: widget.initialTab.clamp(0, _maxTab),
      vsync: this,
    );
  }

  @override
  void didUpdateWidget(covariant DiscoveryContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialTab == widget.initialTab) return;
    final index = widget.initialTab.clamp(0, _maxTab);
    if (_tabs.index == index) return;
    // 不能在 build 期间直接改 TabController：它会立刻驱动 PageView 动画并
    // 派发滚动通知，上层 ShellPageFrame 在 build 里 setState 会报
    // 「setState() called during build」。推到本帧之后再切。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _tabs.index != index) _tabs.index = index;
    });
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

    return Column(
      children: [
        _SourceChips(
          sources: sources,
          selected: selected,
          onSelected: (source) =>
              ref.read(selectedDiscoverySourceProvider.notifier).state = source,
        ),
        TabBar(
          controller: _tabs,
          labelStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          labelColor: scheme.primary,
          unselectedLabelColor: scheme.onSurfaceVariant,
          indicatorColor: scheme.primary,
          indicatorSize: TabBarIndicatorSize.label,
          dividerColor: Colors.transparent,
          tabs: const [
            Tab(text: '最近'),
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
              const _RecentView(),
              LeaderboardsView(source: selected),
              FeaturedPlaylistsView(source: selected),
              PlaylistCategoriesView(source: selected),
            ],
          ),
        ),
      ],
    );
  }
}

/// 第一个页签：跟我自己有关的内容（最近播放 + 刚存进服务器库的歌）。
class _RecentView extends ConsumerWidget {
  const _RecentView();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AppRefreshIndicator(
      onRefresh: () async {
        // 最近播放读本地历史（无需网络）；最近添加来自服务器库，重新拉一次。
        ref.invalidate(newLibraryTracksProvider);
        await ref.read(newLibraryTracksProvider.future);
      },
      child: ListView(
        key: const PageStorageKey('discovery-home-scroll'),
        physics: const AlwaysScrollableScrollPhysics(
          parent: BouncingScrollPhysics(),
        ),
        padding: EdgeInsets.fromLTRB(
          12,
          6,
          12,
          ShellBottomArea.contentPadding(context, 156),
        ),
        children: [
          // 回首页最常见的动作是继续上次那首；没有播放记录时组件自己隐藏，
          // 不会留一块空白。
          Center(
            child: ConstrainedBox(
              constraints: CarDisplayLayout.contentConstraints(
                context,
                maxWidth: 960,
              ),
              child: const RecentPlaybackStrip(),
            ),
          ),
          const SizedBox(height: 18),
          // 「刚存进来的歌」：存服务器库这个动作需要有回声，否则用户只能
          // 去曲库翻。没有网关或库里没有新歌时整块隐藏。
          Center(
            child: ConstrainedBox(
              constraints: CarDisplayLayout.contentConstraints(
                context,
                maxWidth: 960,
              ),
              child: const NewLibraryStrip(),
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
