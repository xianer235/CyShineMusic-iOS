import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// 歌曲页顶部的库范围切换：本机 / NAS 库 / 离线。
///
/// 以前 NAS 音乐库和离线文件都藏在歌曲页右上角的溢出菜单里，用户得先点
/// 「更多」才知道还有这些地方。这里提成标题下的一行，三个库一眼可见、
/// 一步切换。切换走路由，各自页面的滚动位置与状态都保留。
enum LibraryScope { local, nas, offline }

class LibraryScopeSwitch extends StatelessWidget {
  const LibraryScopeSwitch({super.key, required this.active});

  final LibraryScope active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SegmentedButton<LibraryScope>(
      key: const ValueKey('library-scope-switch'),
      showSelectedIcon: false,
      segments: const [
        ButtonSegment(
          value: LibraryScope.local,
          label: Text('本机'),
          icon: Icon(Icons.phone_iphone_rounded, size: 16),
        ),
        ButtonSegment(
          value: LibraryScope.nas,
          label: Text('NAS 库'),
          icon: Icon(Icons.lan_outlined, size: 16),
        ),
        ButtonSegment(
          value: LibraryScope.offline,
          label: Text('离线'),
          icon: Icon(Icons.offline_pin_outlined, size: 16),
        ),
      ],
      selected: {active},
      onSelectionChanged: (selection) {
        final next = selection.first;
        if (next == active) return;
        context.go(switch (next) {
          LibraryScope.local => '/songs',
          LibraryScope.nas => '/nas',
          LibraryScope.offline => '/offline',
        });
      },
      style: SegmentedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        minimumSize: const Size(0, 36),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        side: BorderSide(
          color: scheme.outlineVariant.withValues(alpha: 0.4),
        ),
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      ),
    );
  }
}
