import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../theme/app_motion.dart';
import '../../songs/songs_toolbar_state.dart';
import '../../songs/widgets/library_scope_switch.dart';
import '../page_dismiss_scope.dart';
import '../shell_back_target.dart';
import '../shell_route_utils.dart';
import 'library_view_menu.dart';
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
        location.startsWith('/discover/playlists/') || leaderboardDetail;
    final compact =
        location == '/' ||
        isSongsLibraryLocation(location) ||
        onlineCollectionDetail;
    final headerTitle =
        location == '/songs/search' &&
            ref.watch(songsLibraryPlaylistIdProvider) != null
        ? '搜索歌单歌曲'
        : _titleFor(location);

    if (location == '/songs') {
      final songsToolbar = ref.watch(songsToolbarStateProvider);
      return Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(16, top + 10, 16, 6),
            child: SongsHeader(state: songsToolbar, scheme: scheme),
          ),
          // 本机 / NAS 库一眼可见，不再藏在溢出菜单里。
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: LibraryScopeSwitch(active: LibraryScope.local),
            ),
          ),
        ],
      );
    }

    if (location == '/nas' || location == '/offline') {
      final active = location == '/nas'
          ? LibraryScope.nas
          : LibraryScope.offline;
      return Column(
        children: [
          ShellSectionHeader(
            title: headerTitle,
            compact: compact,
            onBack: () => shellDismissPage(
              context,
              location: location,
              playlistBackLocation: playlistBackLocation,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: LibraryScopeSwitch(active: active),
            ),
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
    if (location == '/playlists') return '歌单管理';
    if (location == '/favorites') return '我的收藏';
    if (location == '/playlists/import') return '导入歌单';
    if (location.startsWith('/playlists/')) return '歌单详情';
    if (location == '/songs/search') return '搜索本地歌曲';
    if (location == '/nas') return 'NAS 音乐库';
    if (location == '/offline') return '离线音乐';
    if (location == '/nas/collections') return '集合';
    if (location.startsWith('/nas/collections/')) return '集合曲目';
    if (location == '/gateway') return '探索全网';
    if (location == '/gateway/downloads') return '存歌队列';
    if (location == '/gateway/playlist') return '歌单详情';
    if (location == '/gateway/toplist') return '榜单详情';
    if (location == '/settings/sources') return '音源管理';
    if (location == '/settings/gateway') return '音乐库网关';
    if (location == '/settings/webdav') return 'WebDAV 同步';
    if (location == '/settings/equalizer') return '均衡器';
    switch (location) {
      case '/history':
      case '/downloads':
        return '下载';
      case '/songs':
        return '歌曲';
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
    this.onBack,
  });

  final String title;

  /// 紧凑留白（首页「发现」、歌曲库）。
  final bool compact;

  /// 为 null 时用 headlineSmall 的默认字号。
  final double? fontSize;

  final Widget? leading;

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
            ],
          ),
        ],
      ),
    );
    if (!dismissible) return content;
    return PageDismissDragArea(child: content);
  }
}

class SongsHeader extends StatelessWidget {
  const SongsHeader({super.key, required this.state, required this.scheme});

  final SongsToolbarState state;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    final title = Text(
      state.libraryTitle,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.headlineSmall?.copyWith(
        color: scheme.onSurface,
        fontSize: 22,
        fontWeight: FontWeight.w600,
        height: 1.05,
      ),
    );

    if (state.batchMode) {
      return Column(
        key: const ValueKey('songs-header-batch'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 44,
            child: Align(alignment: Alignment.centerLeft, child: title),
          ),
          Container(
            key: const ValueKey('songs-batch-header'),
            height: 44,
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(
                  color: scheme.outlineVariant.withValues(alpha: 0.34),
                ),
                bottom: BorderSide(
                  color: scheme.outlineVariant.withValues(alpha: 0.34),
                ),
              ),
            ),
            child: Row(
              children: [
                TextButton(
                  onPressed: state.hasSongs ? state.onToggleSelectAll : null,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(72, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    alignment: Alignment.centerLeft,
                  ),
                  child: Text(state.allSelected ? '取消全选' : '全选'),
                ),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: AppMotion.short,
                    child: Text(
                      '已选中 ${state.selectedCount} 项',
                      key: ValueKey(state.selectedCount),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: scheme.onSurface,
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
                SizedBox.square(
                  dimension: 44,
                  child: IconButton(
                    tooltip: '退出批量管理',
                    onPressed: state.onToggleBatch,
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }

    return SizedBox(
      key: const ValueKey('songs-header-normal'),
      height: 44,
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: LibraryViewMenu(
                    title: state.libraryTitle,
                    activePlaylistId: state.activePlaylistId,
                    scheme: scheme,
                    onSelected: state.onSelectLibraryPlaylist ?? (_) {},
                  ),
                ),
                const SizedBox(width: 4),
                _SongsHeaderIconButton(
                  tooltip: '歌单',
                  icon: Icons.queue_music_rounded,
                  onPressed: state.onOpenPlaylists,
                ),
                _SongsHeaderIconButton(
                  tooltip: '随机播放',
                  icon: Icons.shuffle_rounded,
                  onPressed: state.hasSongs ? state.onShuffle : null,
                ),
              ],
            ),
          ),
          _LibraryOverflowMenu(
            onOpenHistory: state.onOpenHistory,
            searchLabel: state.searchLabel,
            onSearch: state.onSearch,
            onUpdatePlaylist: state.onUpdatePlaylist,
            updatingPlaylist: state.updatingPlaylist,
          ),
        ],
      ),
    );
  }
}

class _SongsHeaderIconButton extends StatelessWidget {
  const _SongsHeaderIconButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 44,
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        icon: Icon(icon, size: 20),
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}

class _LibraryOverflowMenu extends StatelessWidget {
  const _LibraryOverflowMenu({
    this.onOpenHistory,
    this.searchLabel = '搜索本地歌曲',
    this.onSearch,
    this.onUpdatePlaylist,
    this.updatingPlaylist = false,
  });

  final VoidCallback? onOpenHistory;
  final String searchLabel;
  final VoidCallback? onSearch;
  final VoidCallback? onUpdatePlaylist;
  final bool updatingPlaylist;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MenuAnchor(
      key: const ValueKey('songs-overflow-menu'),
      useRootOverlay: true,
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        elevation: const WidgetStatePropertyAll(3),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(vertical: 6),
        ),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      menuChildren: [
        MenuItemButton(
          leadingIcon: const Icon(Icons.search_rounded, size: 20),
          onPressed: onSearch == null
              ? null
              : () {
                  FocusManager.instance.primaryFocus?.unfocus();
                  onSearch!();
                },
          child: Text(searchLabel),
        ),
        if (onUpdatePlaylist != null)
          MenuItemButton(
            leadingIcon: updatingPlaylist
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.2),
                  )
                : const Icon(Icons.refresh_rounded, size: 20),
            onPressed: updatingPlaylist ? null : onUpdatePlaylist,
            child: Text(updatingPlaylist ? '正在更新' : '更新歌单'),
          ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.history_rounded, size: 20),
          onPressed: onOpenHistory ?? () => context.go('/downloads'),
          child: const Text('下载历史'),
        ),
        // 收藏是纯本地数据，和下载历史、歌单并列放在这里。
        MenuItemButton(
          leadingIcon: const Icon(Icons.favorite_border_rounded, size: 20),
          onPressed: () => context.go('/favorites'),
          child: const Text('我的收藏'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.queue_music_rounded, size: 20),
          onPressed: () => context.go('/playlists'),
          child: const Text('我的歌单'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.settings_outlined, size: 20),
          onPressed: () => context.go('/settings'),
          child: const Text('设置'),
        ),
      ],
      builder: (context, controller, child) => SizedBox.square(
        dimension: 44,
        child: IconButton(
          tooltip: '更多歌曲操作',
          onPressed: () {
            if (controller.isOpen) {
              controller.close();
            } else {
              controller.open();
            }
          },
          icon: const Icon(Icons.more_vert_rounded, size: 21),
          visualDensity: VisualDensity.compact,
        ),
      ),
    );
  }
}
