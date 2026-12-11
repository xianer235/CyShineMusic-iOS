import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/ui/app_refresh_indicator.dart';
import '../../core/ui/car_display_layout.dart';
import '../shell/shell_bottom_area.dart';
import 'discovery_browse_page.dart';
import 'widgets/new_library_strip.dart';
import 'widgets/recent_playback_strip.dart';

/// 发现首页：只放「跟我自己有关的内容」。
///
/// 这里曾经是「首页 + 浏览」的混合体：顶部音源切换、排行榜、精选歌单瀑布流
/// 全堆在同一页，还各带一套自己的音源选择方式。拆开之后：
///   - 首页（本文件）＝ 搜索 + 最近播放 + 最近添加 + 去逛逛
///   - 浏览页（[DiscoveryBrowsePage]）＝ 音源切换 + 排行榜 / 精选 / 分类
class DiscoveryContent extends ConsumerWidget {
  const DiscoveryContent({super.key});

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
          2,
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
          const SizedBox(height: 18),
          Center(
            child: ConstrainedBox(
              constraints: CarDisplayLayout.contentConstraints(
                context,
                maxWidth: 960,
              ),
              child: BrowseEntryCard(
                onTap: () => context.go('/discover/browse'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
