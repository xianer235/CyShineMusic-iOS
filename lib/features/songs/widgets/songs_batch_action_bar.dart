import 'package:flutter/material.dart';

import '../../../theme/app_motion.dart';

class SongsBatchActionBar extends StatelessWidget {
  const SongsBatchActionBar({
    super.key,
    required this.selectedCount,
    required this.onDelete,
    required this.onAddToPlaylist,
    required this.onPlaySelected,
    this.onEnqueue,
    this.onFavorite,
    this.playlistMode = false,
  });

  final int selectedCount;
  final VoidCallback? onDelete;
  final VoidCallback? onAddToPlaylist;
  final VoidCallback? onPlaySelected;

  /// 接在队尾（不打断当前播放）与批量收藏。
  final VoidCallback? onEnqueue;
  final VoidCallback? onFavorite;
  final bool playlistMode;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 悬浮胶囊，和底部导航同一套语言：左右留 14、圆角 22、不带分割线。
    // 以前是贴着屏底的直角条 + elevation，和页面里其它圆角控件不像一家人。
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
      child: Material(
        key: const ValueKey('songs-batch-bottom-bar'),
        color: scheme.surfaceContainerHigh,
        elevation: 3,
        shadowColor: scheme.shadow.withValues(alpha: 0.16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          height: 60,
          child: Row(
            children: [
              Expanded(
                child: _SongsBatchAction(
                  icon: playlistMode
                      ? Icons.playlist_remove_rounded
                      : Icons.delete_outline_rounded,
                  label: playlistMode ? '移出歌单' : '永久删除',
                  onPressed: onDelete,
                  enabledColor: scheme.error,
                ),
              ),
              if (!playlistMode)
                Expanded(
                  child: _SongsBatchAction(
                    icon: Icons.playlist_add_rounded,
                    label: '加入歌单',
                    onPressed: onAddToPlaylist,
                  ),
                ),
              if (onEnqueue != null)
                Expanded(
                  child: _SongsBatchAction(
                    icon: Icons.queue_music_rounded,
                    label: '加队列',
                    onPressed: onEnqueue,
                  ),
                ),
              if (onFavorite != null)
                Expanded(
                  child: _SongsBatchAction(
                    icon: Icons.favorite_border_rounded,
                    label: '收藏',
                    onPressed: onFavorite,
                  ),
                ),
              Expanded(
                child: _SongsBatchAction(
                  icon: Icons.playlist_play_rounded,
                  label: selectedCount == 0 ? '播放选中' : '播放 $selectedCount 首',
                  onPressed: onPlaySelected,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SongsBatchAction extends StatelessWidget {
  const _SongsBatchAction({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.enabledColor,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final Color? enabledColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    final color = enabled
        ? enabledColor ?? scheme.onSurfaceVariant
        : scheme.onSurface.withValues(alpha: 0.34);
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onPressed,
          child: AnimatedOpacity(
            duration: AppMotion.short,
            opacity: enabled ? 1 : 0.72,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 21, color: color),
                const SizedBox(height: 3),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: color,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w500,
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
