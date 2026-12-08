import 'package:flutter/material.dart';

import '../../../core/ui/car_display_layout.dart';

/// 歌单详情页的主操作区：播放全部 + 收藏/取消收藏。
///
/// 在线歌单详情、本地歌单详情以及宽屏分栏左列共用，保证两个页面的
/// 操作区视觉一致。[showFavorite] 为 false 时（本地非导入歌单）只保留
/// 播放全部一个按钮占满整行。
class PlaylistDetailActions extends StatelessWidget {
  const PlaylistDetailActions({
    super.key,
    this.onPlay,
    this.onFavorite,
    this.onSaveAll,
    this.showFavorite = true,
    this.saving = false,
    this.removingFavorite = false,
    this.saved = false,
    this.loading = false,
    this.saveAllBusy = false,
    this.favoriteLabel,
    this.padding = const EdgeInsets.fromLTRB(16, 4, 16, 8),
  });

  final VoidCallback? onPlay;
  final VoidCallback? onFavorite;

  /// 非空时多出「全部存 NAS」按钮（在线歌单/榜单详情用）。
  final VoidCallback? onSaveAll;
  final bool showFavorite;
  final bool saving;
  final bool removingFavorite;
  final bool saved;
  final bool loading;
  final bool saveAllBusy;
  final String? favoriteLabel;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final playButton = SizedBox(
      height: 48,
      child: FilledButton.icon(
        key: const ValueKey('playlist-play-all'),
        onPressed: loading ? null : onPlay,
        style: loading
            ? FilledButton.styleFrom(
                disabledBackgroundColor: scheme.primary,
                disabledForegroundColor: scheme.onPrimary,
              )
            : null,
        icon: const Icon(Icons.play_arrow_rounded),
        label: const Text('播放全部'),
      ),
    );
    final favoriteButton = SizedBox(
      height: 48,
      child: FilledButton.tonalIcon(
        key: const ValueKey('playlist-favorite'),
        onPressed: loading ? null : onFavorite,
        style: loading
            ? FilledButton.styleFrom(
                disabledBackgroundColor: scheme.secondaryContainer,
                disabledForegroundColor: scheme.onSecondaryContainer,
              )
            : null,
        icon: saving
            ? const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Icon(
                saved ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              ),
        label: Text(
          saving
              ? removingFavorite
                    ? '取消中'
                    : '收藏中'
              : favoriteLabel ?? (saved ? '已收藏' : '收藏歌单'),
        ),
      ),
    );
    return Padding(
      padding: padding,
      child: Center(
        child: ConstrainedBox(
          constraints: CarDisplayLayout.contentConstraints(
            context,
            maxWidth: 900,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final showSaveAllButton = onSaveAll != null;
              final saveAllButton = SizedBox(
                height: 48,
                child: FilledButton.tonalIcon(
                  key: const ValueKey('playlist-save-all'),
                  onPressed: loading || saveAllBusy ? null : onSaveAll,
                  icon: saveAllBusy
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.cloud_upload_outlined),
                  label: const Text('全部存入服务器库'),
                ),
              );
              // 极窄（宽屏分栏 ~308px 的左列）：每个按钮占整行。
              if ((showFavorite || showSaveAllButton) &&
                  constraints.maxWidth < _kStackedBreakpoint) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    playButton,
                    if (showFavorite) ...[
                      const SizedBox(height: 10),
                      favoriteButton,
                    ],
                    if (showSaveAllButton) ...[
                      const SizedBox(height: 10),
                      saveAllButton,
                    ],
                  ],
                );
              }
              // 手机宽度：播放/收藏保持同一行（这是原来的手感），
              // 只在下面多一行「全部存 NAS」，不去挤前两个按钮。
              if (showSaveAllButton && constraints.maxWidth < _kThreeUpBreakpoint) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(flex: 3, child: playButton),
                        if (showFavorite) ...[
                          const SizedBox(width: 10),
                          Expanded(flex: 2, child: favoriteButton),
                        ],
                      ],
                    ),
                    const SizedBox(height: 10),
                    saveAllButton,
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(flex: 3, child: playButton),
                  if (showFavorite) ...[
                    const SizedBox(width: 10),
                    Expanded(flex: 2, child: favoriteButton),
                  ],
                  if (showSaveAllButton) ...[
                    const SizedBox(width: 10),
                    Expanded(flex: 2, child: saveAllButton),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 低于该可用宽度时操作按钮改为上下两行。
const double _kStackedBreakpoint = 340;

/// 三个按钮并排所需的最小宽度；低于它时「全部存 NAS」单独占一行。
const double _kThreeUpBreakpoint = 520;
