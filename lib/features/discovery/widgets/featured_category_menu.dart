import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/enums.dart';
import '../../../core/models/playlist_category.dart';
import '../discovery_controller.dart';

/// 「精选歌单」标题行右侧的分类菜单（最热 / 最新 / 推荐 …）。
///
/// 原来是一个右下角悬浮按钮：压着内容，还要先找到它才知道能切分类。
/// 现在跟它控制的那块内容放在同一行，一屏之内一眼可见。
/// 只有一个分类的音源（咪咕）直接不显示，避免出现「点了没得选」的菜单。
class FeaturedCategoryMenu extends ConsumerWidget {
  const FeaturedCategoryMenu({super.key, required this.source});

  final MusicSource source;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final categories = playlistCatalogCategoriesFor(source);
    if (categories.length <= 1) return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;
    final selectedId = ref.watch(selectedDiscoveryCategoryProvider(source));
    final selected = categories.firstWhere(
      (category) => category.id == selectedId,
      orElse: () => categories.first,
    );

    return MenuAnchor(
      key: const ValueKey('discovery-category-menu-anchor'),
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
        for (final category in categories)
          MenuItemButton(
            key: ValueKey('discovery-category-${category.id}'),
            leadingIcon: Icon(
              category.id == selected.id
                  ? Icons.check_rounded
                  : _categoryIcon(category.label),
              size: 19,
            ),
            onPressed: category.id == selected.id
                ? null
                : () => ref
                      .read(selectedDiscoveryCategoryProvider(source).notifier)
                      .state = category.id,
            child: Text(category.label),
          ),
      ],
      builder: (context, controller, _) => Semantics(
        button: true,
        expanded: controller.isOpen,
        hint: '切换歌单分类',
        child: TextButton.icon(
          key: const ValueKey('discovery-category-menu'),
          onPressed: () =>
              controller.isOpen ? controller.close() : controller.open(),
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            minimumSize: const Size(0, 32),
            padding: const EdgeInsets.fromLTRB(10, 0, 6, 0),
            textStyle: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          icon: Icon(
            Icons.filter_list_rounded,
            size: 17,
            color: scheme.onSurfaceVariant,
          ),
          label: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(selected.label),
              Icon(
                controller.isOpen
                    ? Icons.arrow_drop_up_rounded
                    : Icons.arrow_drop_down_rounded,
                size: 20,
                color: scheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

IconData _categoryIcon(String label) => switch (label) {
  '推荐' => Icons.auto_awesome_rounded,
  '最热' => Icons.local_fire_department_rounded,
  '最新' => Icons.fiber_new_rounded,
  '热藏' => Icons.favorite_rounded,
  '飙升' => Icons.trending_up_rounded,
  _ => Icons.filter_list_rounded,
};
