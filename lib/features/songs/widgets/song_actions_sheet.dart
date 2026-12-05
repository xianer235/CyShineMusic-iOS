import 'package:flutter/material.dart';

enum _SongAction { play, addNext, addToPlaylist, remove }

/// 本地歌曲的单层操作菜单。
///
/// 以前一首歌的动作分散在三个地方：行尾图标（下一首）、左滑（加入歌单 / 删除）、
/// 还有界面右上角菜单里的批量管理。想「把这首歌加进某个歌单」要先左滑再选歌单，
/// 删除又是另一套滑动手势，用户得记住两套手势。
///
/// 现在长按任意一行 → 一屏看到全部动作，点完即走，不再有二级弹窗。
Future<void> showSongActionsSheet(
  BuildContext context, {
  required String title,
  required String subtitle,
  required bool playlistMode,
  required VoidCallback onPlay,
  required VoidCallback onAddNext,
  required VoidCallback onAddToPlaylist,
  required VoidCallback onRemove,
}) async {
  final scheme = Theme.of(context).colorScheme;
  final action = await showModalBottomSheet<_SongAction>(
    context: context,
    useRootNavigator: true,
    useSafeArea: true,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 560),
    barrierColor: scheme.scrim.withValues(alpha: 0.36),
    builder: (_) => _SongActionsSheet(
      title: title,
      subtitle: subtitle,
      playlistMode: playlistMode,
    ),
  );
  if (action == null || !context.mounted) return;
  switch (action) {
    case _SongAction.play:
      onPlay();
    case _SongAction.addNext:
      onAddNext();
    case _SongAction.addToPlaylist:
      onAddToPlaylist();
    case _SongAction.remove:
      onRemove();
  }
}

class _SongActionsSheet extends StatelessWidget {
  const _SongActionsSheet({
    required this.title,
    required this.subtitle,
    required this.playlistMode,
  });

  final String title;
  final String subtitle;
  final bool playlistMode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SafeArea(
      key: const ValueKey('song-actions-sheet'),
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 2, 8, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (subtitle.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            _SongActionTile(
              id: 'play',
              icon: Icons.play_arrow_rounded,
              title: '播放',
              subtitle: '从这首歌开始播放当前列表',
              onTap: () => Navigator.of(context).pop(_SongAction.play),
            ),
            _SongActionTile(
              id: 'add-next',
              icon: Icons.playlist_add_rounded,
              title: '添加到下一首播放',
              subtitle: '插到队首，当前这首放完就播',
              onTap: () => Navigator.of(context).pop(_SongAction.addNext),
            ),
            if (!playlistMode)
              _SongActionTile(
                id: 'add-to-playlist',
                icon: Icons.library_add_rounded,
                title: '添加到歌单',
                subtitle: '选择一个歌单并加入',
                onTap: () =>
                    Navigator.of(context).pop(_SongAction.addToPlaylist),
              ),
            _SongActionTile(
              id: 'remove',
              icon: playlistMode
                  ? Icons.playlist_remove_rounded
                  : Icons.delete_outline_rounded,
              title: playlistMode ? '从歌单移除' : '删除歌曲',
              subtitle: playlistMode ? '不会删除手机里的文件' : '同时删除手机里的文件',
              destructive: true,
              onTap: () => Navigator.of(context).pop(_SongAction.remove),
            ),
          ],
        ),
      ),
    );
  }
}

class _SongActionTile extends StatelessWidget {
  const _SongActionTile({
    required this.id,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.destructive = false,
  });

  final String id;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = destructive ? scheme.error : scheme.onSurface;
    return ListTile(
      key: ValueKey('song-action-$id'),
      minTileHeight: 64,
      leading: Icon(icon, color: destructive ? scheme.error : null),
      title: Text(
        title,
        style: TextStyle(fontWeight: FontWeight.w600, color: color),
      ),
      subtitle: Text(subtitle),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      tileColor: scheme.surfaceContainer,
      onTap: onTap,
    );
  }
}
