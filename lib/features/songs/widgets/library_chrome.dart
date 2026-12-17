import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'library_scope_switch.dart';

/// 歌曲页三个视图（本机 / NAS 库 / 离线）共用的页头。
///
/// 顶栏由 AppShell 统一绘制，页面自己拿不到它的位置，所以这里用一张
/// 「按视图登记」的表把动作交上去：
///
///   [歌曲 ▾]                    [⌕] [⋮]
///
/// 每个视图各自登记 [LibraryChromeActions]，顶栏只读当前视图那一份。
/// 用 scope 做键（而不是一个全局单值）是因为三个视图的路由可能同时留在
/// 导航栈里，谁后 build 谁赢的写法会让顶栏串台。
@immutable
class LibraryChromeActions {
  const LibraryChromeActions({
    required this.owner,
    required this.scope,
    this.title = '歌曲',
    this.activePlaylistId,
    this.onSelectPlaylist,
    this.onSearch,
    this.searchLabel = '搜索歌曲',
    this.menu = const <LibraryMenuEntry>[],
  });

  /// 登记这份动作的页面 State 实例。
  ///
  /// ★ 必须参与 [sameAs]：页面离开再回来（例如 `/songs` → `/songs/search` →
  ///   返回）会创建新的 State，但标题、菜单项这些“看起来一样”的字段完全没变。
  ///   如果只比字段，新页面会被当成重复登记而跳过更新，顶栏的放大镜和 ⋮ 就会
  ///   继续调用**已经销毁的旧 State** 的闭包 —— 用户点下去没有任何反应。
  final Object owner;

  final LibraryScope scope;

  /// 标题文字。本机视图里它同时是「本地歌曲 / 我的歌单」切换器。
  final String title;

  final String? activePlaylistId;

  /// 传了才把标题画成可下拉的切换器；NAS / 离线是纯标题。
  final ValueChanged<String?>? onSelectPlaylist;

  /// 顶栏放大镜。为 null 时按钮禁用并变灰。
  final VoidCallback? onSearch;

  final String searchLabel;

  /// 溢出菜单（⋮）的内容，由各视图自己声明。
  final List<LibraryMenuEntry> menu;

  bool sameAs(LibraryChromeActions other) {
    if (!identical(owner, other.owner) ||
        scope != other.scope ||
        title != other.title ||
        activePlaylistId != other.activePlaylistId ||
        searchLabel != other.searchLabel ||
        (onSelectPlaylist == null) != (other.onSelectPlaylist == null) ||
        (onSearch == null) != (other.onSearch == null) ||
        menu.length != other.menu.length) {
      return false;
    }
    for (var index = 0; index < menu.length; index++) {
      final a = menu[index];
      final b = other.menu[index];
      if (a.label != b.label ||
          a.icon != b.icon ||
          a.busy != b.busy ||
          a.destructive != b.destructive ||
          (a.onSelected == null) != (b.onSelected == null)) {
        return false;
      }
    }
    return true;
  }
}

/// 溢出菜单的一条。动作用数据描述，图形与间距由 [LibraryOverflowMenu] 统一画，
/// 三个视图就不会出现「同一个菜单三种长相」。
@immutable
class LibraryMenuEntry {
  const LibraryMenuEntry({
    required this.label,
    required this.icon,
    this.onSelected,
    this.busy = false,
    this.destructive = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onSelected;

  /// 正在跑（例如更新歌单），画成转圈并禁用。
  final bool busy;

  /// 破坏性动作，文字用 error 色。
  final bool destructive;
}

final libraryChromeProvider =
    StateProvider<Map<LibraryScope, LibraryChromeActions>>(
      (ref) => const <LibraryScope, LibraryChromeActions>{},
    );

/// 页面在 build 末尾调用：把当前视图的页头动作交上去。
///
/// 两个细节不能省：
/// ① 只在「当前可见 + 动效开启」时登记，否则后台路由会把顶栏改成自己的内容；
/// ② 落到 post frame，避免在 build 过程中改 provider。
void syncLibraryChrome(
  BuildContext context,
  WidgetRef ref,
  LibraryChromeActions actions,
) {
  if (!_visible(context)) return;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!context.mounted || !_visible(context)) return;
    final map = ref.read(libraryChromeProvider);
    final current = map[actions.scope];
    if (current != null && current.sameAs(actions)) return;
    ref.read(libraryChromeProvider.notifier).state =
        <LibraryScope, LibraryChromeActions>{...map, actions.scope: actions};
  });
}

bool _visible(BuildContext context) {
  if (!TickerMode.valuesOf(context).enabled) return false;
  return ModalRoute.of(context)?.isCurrent ?? true;
}

/// 歌曲页的 ⋮ 菜单。宽度、圆角、行高、图标尺寸都在这里定死，
/// 三个视图传进来的只是一串 [LibraryMenuEntry]。
class LibraryOverflowMenu extends StatelessWidget {
  const LibraryOverflowMenu({super.key, required this.entries});

  final List<LibraryMenuEntry> entries;

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return MenuAnchor(
      key: const ValueKey('library-overflow-menu'),
      useRootOverlay: true,
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        elevation: const WidgetStatePropertyAll(3),
        minimumSize: const WidgetStatePropertyAll(Size(196, 0)),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(vertical: 6),
        ),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        ),
      ),
      menuChildren: [
        for (final entry in entries)
          MenuItemButton(
            leadingIcon: entry.busy
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.2),
                  )
                : Icon(entry.icon, size: 20),
            onPressed: entry.busy ? null : entry.onSelected,
            style: MenuItemButton.styleFrom(
              foregroundColor: entry.destructive ? scheme.error : null,
            ),
            child: Text(entry.label),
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
