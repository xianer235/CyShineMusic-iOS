import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../downloads/download_center_page.dart';
import '../../downloads/download_progress.dart';
import '../../songs/songs_toolbar_state.dart';
import '../../songs/widgets/library_chrome.dart';
import '../../songs/widgets/library_scope_switch.dart';
import '../page_dismiss_scope.dart';
import '../shell_back_target.dart';
import '../shell_route_utils.dart';
import 'shell_back_button.dart';

class ShellHeader extends ConsumerWidget {
  const ShellHeader({
    super.key,
    required this.location,
    required this.playlistBackLocation,
  });

  final String location;
  final String playlistBackLocation;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = shellSchemeFor(location, Theme.of(context).colorScheme);
    final top = MediaQuery.viewPaddingOf(context).top;
    final leaderboardDetail =
        location.startsWith('/discover/leaderboards/') &&
        location.split('/').length > 4;
    final onlineCollectionDetail =
        location.startsWith('/discover/playlists/') ||
        location.startsWith('/discover/album/') ||
        leaderboardDetail;
    final compact =
        location == '/' ||
        isSongsLibraryLocation(location) ||
        onlineCollectionDetail;
    final headerTitle =
        location == '/songs/search' &&
            ref.watch(songsLibraryPlaylistIdProvider) != null
        ? '搜索歌单歌曲'
        : _titleFor(location);

    // 本机 / NAS 库 / 离线是**同一个页面**的三个视图，共用一套顶栏：
    // 一行「标题 + 放大镜 + ⋮」，下面一排等宽页签。
    //
    // 以前三个视图各画各的：本机是「标题下拉 + 搜索 + 歌单 + ⋮」四个控件，
    // NAS 是一整条搜索框加一枚分段控件，离线什么都没有。标题、搜索、更多
    // 这三件事每个视图都需要，所以位置固定、样式固定，页面只登记动作与菜单项。
    if (location == '/songs' || location == '/nas' || location == '/offline') {
      final active = switch (location) {
        '/nas' => LibraryScope.nas,
        '/offline' => LibraryScope.offline,
        _ => LibraryScope.local,
      };
      final chrome = ref.watch(libraryChromeProvider)[active];
      final busyDownloads = ref.watch(
        downloadProgressProvider.select(
          (progress) => progress.tasks.where((task) => task.isBusy).length,
        ),
      );
      return Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(16, top + 10, 8, 4),
            child: SizedBox(
              height: 44,
              child: Row(
                children: [
                  Expanded(
                    child: _LibraryTitle(chrome: chrome, scheme: scheme),
                  ),
                  SizedBox.square(
                    dimension: 44,
                    child: IconButton(
                      tooltip: chrome?.searchLabel ?? '搜索歌曲',
                      onPressed: chrome?.onSearch,
                      icon: const Icon(Icons.search_rounded, size: 20),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                  // 下载中心：到手机 / 到服务器都在这一页，角标是进行中数量。
                  // 三个库视图共用同一个入口，它跟「当前在看哪个库」无关。
                  DownloadCenterButton(
                    busyCount: busyDownloads,
                    onPressed: () => context.go('/downloads'),
                  ),
                  LibraryOverflowMenu(entries: chrome?.menu ?? const []),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: LibraryScopeSwitch(active: active),
          ),
        ],
      );
    }

    return ShellSectionHeader(
      title: headerTitle,
      compact: compact,
      fontSize: onlineCollectionDetail ? 18 : (compact ? 22 : null),
      onBack: switch (shellBackLocationFor(
        location,
        playlistBackLocation: playlistBackLocation,
      )) {
        null => null,
        _ => () => shellDismissPage(
          context,
          location: location,
          playlistBackLocation: playlistBackLocation,
        ),
      },
    );
  }

  String _titleFor(String location) {
    if (location == '/') return '发现';
    if (location.startsWith('/discover/playlists/')) return '歌单详情';
    if (location.startsWith('/discover/leaderboards/')) {
      return location.split('/').length > 4 ? '榜单详情' : '排行榜';
    }
    if (location == '/playlists') return '歌单';
    if (location == '/favorites') return '我的收藏';
    if (location == '/playlists/import') return '导入歌单';
    if (location.startsWith('/playlists/')) return '歌单详情';
    if (location == '/songs/search') return '搜索本地歌曲';
    if (location == '/nas') return '服务器库';
    if (location == '/offline') return '离线音乐';
    if (location == '/nas/collections') return '集合';
    if (location.startsWith('/nas/collections/')) return '集合曲目';
    if (location == '/discover/browse') return '浏览';
    if (location == '/discover/category') return '分类歌单';
    if (location.startsWith('/discover/album/')) return '专辑';
    if (location == '/settings/sources') return '音源管理';
    if (location == '/settings/gateway') return '音乐库网关';
    if (location == '/settings/webdav') return 'WebDAV 同步';
    if (location == '/settings/equalizer') return '均衡器';
    if (location == '/settings/advanced') return '高级';
    switch (location) {
      case '/history':
      case '/downloads':
        return '下载中心';
      case '/songs':
        return '音乐库';
      case '/player':
        return '播放';
      case '/settings':
        return '设置';
      case '/debug':
        return '调试日志';
      default:
        return '栖弦';
    }
  }
}

/// 分区标题行：状态栏留白 + 可选 leading + 标题。AppShell 的顶栏与自绘顶栏
/// 的发现区页面（`/` 的「发现」、排行榜列表）共用，保证同一套字号与留白。
///
/// 发现区页面自绘顶栏的原因：AppShell 对发现区全部路由不占顶栏空间，
/// 「发现 ↔ 歌单/榜单详情」之间导航器高度不变，详情页的容器变换才不会
/// 让下层列表跳动。
class ShellSectionHeader extends StatelessWidget {
  const ShellSectionHeader({
    super.key,
    required this.title,
    this.compact = false,
    this.fontSize,
    this.leading,
    this.trailing,
    this.onBack,
  });

  final String title;

  /// 紧凑留白（首页「发现」、歌曲库）。
  final bool compact;

  /// 为 null 时用 headlineSmall 的默认字号。
  final double? fontSize;

  final Widget? leading;

  /// 标题行右侧的动作按钮（如发现页的「分类」入口）。不传则不占空间。
  final Widget? trailing;

  /// 传了就在左上角画返回箭头；不传则看有没有可收起的页面作用域。
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final top = MediaQuery.viewPaddingOf(context).top;
    // 只有可收起的二级页才有这个作用域；顶层 tab 没有，就不画箭头与横条。
    final scopePresent = PageDismissScope.maybeOf(context) != null;
    final dismissible = scopePresent || onBack != null;
    final resolvedLeading =
        leading ??
        switch (onBack) {
          final back? => ShellBackButton(onPressed: back),
          null when scopePresent => ShellBackButton(
            onPressed: () => PageDismissScope.dismiss(context),
          ),
          null => null,
        };
    final content = Padding(
      padding: EdgeInsets.fromLTRB(
        18,
        top + (compact ? 10 : 16),
        18,
        compact ? 8 : 12,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (dismissible) ...[
            PageDragHandle(
              color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
            ),
            const SizedBox(height: 6),
          ],
          Row(
            children: [
              if (resolvedLeading case final leading?) ...[
                leading,
                const SizedBox(width: 4),
              ],
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.headlineSmall?.copyWith(
                    color: scheme.onSurface,
                    fontSize: fontSize,
                    fontWeight: FontWeight.w600,
                    height: 1.05,
                  ),
                ),
              ),
              if (trailing case final trailing?) ...[
                const SizedBox(width: 8),
                trailing,
              ],
            ],
          ),
        ],
      ),
    );
    if (!dismissible) return content;
    return PageDismissDragArea(child: content);
  }
}

/// 顶栏标题。三个视图共用一条纯文本标题。
///
/// 它曾经在本机视图里兼作「本地歌曲 / 我的歌单」下拉切换器，但歌单已经是
/// 独立一栏，同一个歌单在两处出现两种看法反而对不上；下拉已下线（2026-12-11）。
class _LibraryTitle extends StatelessWidget {
  const _LibraryTitle({required this.chrome, required this.scheme});

  final LibraryChromeActions? chrome;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Text(
        chrome?.title ?? '音乐库',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.headlineSmall?.copyWith(
          color: scheme.onSurface,
          fontSize: 22,
          fontWeight: FontWeight.w600,
          height: 1.05,
        ),
      ),
    );
  }
}
