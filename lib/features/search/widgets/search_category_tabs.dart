import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/search_category.dart';
import '../../../theme/app_motion.dart';
import '../search_controller.dart';

/// 搜索分类切换：单曲 / 专辑 / 歌单。
///
/// 单曲永远排在第一个并且是默认值：它最快，用户十次搜索有九次只是想找歌。
/// 专辑、歌单要等切过去才发请求（上游那两类页面重得多），
/// 所以这个控件本身不预取，只负责改分类。
class SearchCategoryTabs extends ConsumerWidget {
  const SearchCategoryTabs({super.key});

  static const Map<SearchCategory, String> _labels = <SearchCategory, String>{
    SearchCategory.song: '单曲',
    SearchCategory.album: '专辑',
    SearchCategory.playlist: '歌单',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final selected = ref.watch(
      searchControllerProvider.select((state) => state.category),
    );
    final categories = SearchCategory.values;
    final selectedIndex = categories.indexOf(selected);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final duration = reduceMotion ? Duration.zero : AppMotion.medium;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
      child: Container(
        key: const ValueKey('search-category-tabs'),
        height: 32,
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: 0.18),
          ),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final itemWidth = constraints.maxWidth / categories.length;
            return Stack(
              children: [
                AnimatedPositioned(
                  left: (selectedIndex < 0 ? 0 : selectedIndex) * itemWidth,
                  top: 0,
                  bottom: 0,
                  width: itemWidth,
                  duration: duration,
                  curve: AppMotion.emphasized,
                  child: Container(
                    decoration: BoxDecoration(
                      color: scheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(9),
                    ),
                  ),
                ),
                Row(
                  children: [
                    for (final category in categories)
                      Expanded(
                        child: _CategoryTab(
                          key: ValueKey('search-category-${category.code}'),
                          label: _labels[category] ?? category.code,
                          selected: category == selected,
                          onTap: () => ref
                              .read(searchControllerProvider.notifier)
                              .setCategory(category),
                        ),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _CategoryTab extends StatelessWidget {
  const _CategoryTab({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(9),
      child: Center(
        child: AnimatedDefaultTextStyle(
          duration: AppMotion.short,
          style: TextStyle(
            color: selected
                ? scheme.onSecondaryContainer
                : scheme.onSurfaceVariant,
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            height: 1.1,
            letterSpacing: 0,
          ),
          child: Text(label),
        ),
      ),
    );
  }
}
