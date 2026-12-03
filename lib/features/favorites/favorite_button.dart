import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/storage/favorite_store.dart';
import '../../core/ui/app_toast.dart';

/// 列表行 / 播放页通用的收藏红心。
///
/// 自己 watch [favoriteIdsProvider]，所以同一个 id 在任意页面切换收藏后，
/// 其他位置的红心会一起变，不需要各页面互相通知。
class FavoriteIconButton extends ConsumerWidget {
  const FavoriteIconButton({
    super.key,
    required this.track,
    this.iconSize = 20,
    this.withTooltip = true,
  });

  /// 传 null 时整个按钮不占位：调用方拿不到可用的 id 时不应该显示红心。
  final FavoriteTrack? track;
  final double iconSize;
  final bool withTooltip;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final item = track;
    if (item == null) return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;
    final favorite = ref.watch(favoriteIdsProvider).contains(item.id);
    final icon = Icon(
      favorite ? Icons.favorite_rounded : Icons.favorite_border_rounded,
      size: iconSize,
      color: favorite ? scheme.error : scheme.onSurfaceVariant,
    );

    Future<void> toggle() async {
      final nowFavorite = await ref
          .read(favoritesProvider.notifier)
          .toggle(item);
      if (!context.mounted) return;
      showAppToast(
        context,
        nowFavorite ? '已收藏' : '已取消收藏',
        type: nowFavorite ? AppToastType.success : AppToastType.info,
        duration: const Duration(milliseconds: 1200),
      );
    }

    final button = IconButton(
      onPressed: toggle,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      iconSize: iconSize,
      icon: icon,
      tooltip: withTooltip ? (favorite ? '取消收藏' : '收藏') : null,
    );
    return Semantics(
      button: true,
      label: favorite ? '取消收藏' : '收藏',
      child: button,
    );
  }
}
