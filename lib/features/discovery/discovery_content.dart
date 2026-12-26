import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/gateway/gateway_identity.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/models/enums.dart';
import '../../core/ui/app_refresh_indicator.dart';
import '../../core/ui/car_display_layout.dart';
import '../gateway/gateway_categories_page.dart';
import '../gateway/gateway_user_playlists_view.dart';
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
///   最近（默认） / 排行榜 / 精选歌单 / 分类 / 我的歌单（有 account 能力才显示）
///
/// 音源（网易云 / QQ / 酷狗…）在页签上方切一次，各页签跟着走。原来同一个
/// 音源要在发现页、分类页、探索页各选一遍，是「每个页面都不太一样」的来源。
class DiscoveryContent extends ConsumerStatefulWidget {
  const DiscoveryContent({super.key, this.initialTab = 0});

  /// 0 最近 / 1 排行榜 / 2 精选歌单 / 3 分类 / 4 我的歌单（无 account 能力时没有这一项）。
  final int initialTab;

  @override
  ConsumerState<DiscoveryContent> createState() => _DiscoveryContentState();
}

class _DiscoveryContentState extends ConsumerState<DiscoveryContent>
    // 身份回来时页签数量会从 4/5 之间变化，需要重建 TabController，
    // SingleTickerProviderStateMixin 只允许创建一个 ticker，会直接断言。
    with TickerProviderStateMixin {
  late TabController _tabs;

  /// 是否显示第 5 个页签「我的歌单」。身份未知（null：加载中 / 老网关 / 未配置）
  /// 按有权限处理，等 `/api/me` 明确说没有 `account` 再收起来。
  late bool _showMine;
  bool _syncScheduled = false;

  bool _canAccount(AsyncValue<GatewayIdentity?> identity) {
    final value = identity.valueOrNull;
    return value == null || value.has(GatewayCapability.account);
  }

  int get _tabCount => _showMine ? 5 : 4;
  int get _maxTab => _tabCount - 1;

  @override
  void initState() {
    super.initState();
    _showMine = _canAccount(ref.read(gatewayIdentityProvider));
    _tabs = TabController(
      length: _tabCount,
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
      if (!mounted) return;
      final target = index.clamp(0, _tabs.length - 1);
      if (_tabs.index != target) _tabs.index = target;
    });
  }

  /// 能力变化导致页签数量增减时重建控制器；旧控制器等这一帧的组件
  /// 换绑到新控制器后再销毁，避免还挂着的 TabBarView 访问已 dispose 的对象。
  void _syncMineTab(bool showMine) {
    if (showMine == _showMine) return;
    final old = _tabs;
    final current = old.index;
    final next = TabController(
      length: showMine ? 5 : 4,
      initialIndex: current.clamp(0, showMine ? 4 : 3),
      vsync: this,
    );
    setState(() {
      _showMine = showMine;
      _tabs = next;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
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

    final canMine = _canAccount(ref.watch(gatewayIdentityProvider));
    if (canMine != _showMine && !_syncScheduled) {
      _syncScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _syncScheduled = false;
        if (!mounted) return;
        _syncMineTab(_canAccount(ref.read(gatewayIdentityProvider)));
      });
    }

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
          // 五个页签时每个只分到约 1/5 宽度，默认 16 的左右内边距会把
          // 「精选歌单」挤到换行；收窄到 4 在 320 宽的小屏也能一行放下。
          labelPadding: const EdgeInsets.symmetric(horizontal: 4),
          tabs: [
            const Tab(text: '最近'),
            const Tab(text: '排行榜'),
            const Tab(text: '精选歌单'),
            const Tab(text: '分类'),
            if (_showMine) const Tab(text: '我的歌单'),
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
              if (_showMine) UserPlaylistsView(source: selected),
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
