import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/gateway/gateway_identity.dart';
import '../../../core/gateway/gateway_models.dart';
import '../../../theme/app_motion.dart';

/// 歌曲页顶部的库范围切换：本机 / NAS 库 / 离线。
///
/// 这三个不是「筛选条件」，而是同一页面的三个视图，所以做成占满宽度、
/// 等宽三段的分段控件：一眼看出「我在哪一格」，而不是一枚贴在左边的小胶囊。
/// 切换走路由，各自页面的滚动位置与状态都保留。
enum LibraryScope { local, nas, offline }

class LibraryScopeSwitch extends ConsumerWidget {
  const LibraryScopeSwitch({super.key, required this.active});

  final LibraryScope active;

  static const _segments = <(LibraryScope, String, IconData)>[
    (LibraryScope.local, '本机', Icons.phone_iphone_rounded),
    (LibraryScope.nas, '服务器库', Icons.lan_outlined),
    (LibraryScope.offline, '离线', Icons.offline_pin_outlined),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    // 没有「看服务器库」能力的身份不显示服务器库这一格（游客默认有，
    // 主人可以单独收掉；老网关/读取中按有权限处理）。
    final showNas = ref.gatewayCan(GatewayCapability.libraryRead);
    final segments = [
      for (final segment in _segments)
        if (showNas || segment.$1 != LibraryScope.nas) segment,
    ];
    return Container(
      key: const ValueKey('library-scope-switch'),
      height: 38,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        children: [
          for (final (scope, label, icon) in segments)
            Expanded(
              child: _ScopeTab(
                scope: scope,
                label: label,
                icon: icon,
                selected: scope == active,
                onTap: () => _select(context, scope),
              ),
            ),
        ],
      ),
    );
  }

  void _select(BuildContext context, LibraryScope next) {
    if (next == active) return;
    context.go(switch (next) {
      LibraryScope.local => '/songs',
      LibraryScope.nas => '/nas',
      LibraryScope.offline => '/offline',
    });
  }
}

class _ScopeTab extends StatelessWidget {
  const _ScopeTab({
    required this.scope,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final LibraryScope scope;
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      child: GestureDetector(
        key: ValueKey('library-scope-${scope.name}'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox.expand(
          child: AnimatedContainer(
            duration: AppMotion.short,
            curve: AppMotion.emphasized,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? scheme.surface : Colors.transparent,
              borderRadius: BorderRadius.circular(999),
              boxShadow: selected
                  ? [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.06),
                        blurRadius: 3,
                        offset: const Offset(0, 1),
                      ),
                    ]
                  : null,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  icon,
                  size: 15,
                  color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.1,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: selected
                          ? scheme.onSurface
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
