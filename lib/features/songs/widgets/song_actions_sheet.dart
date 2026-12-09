import 'package:flutter/material.dart';

enum _SongAction { play, addNext, addToQueue, addToPlaylist, remove }

/// 歌曲操作面板。
///
/// 设计取舍：旧版是四个等高的 ListTile 排下来，「播放」和「删除」长得一样重，
/// 每次都要从头读一遍才知道点哪个。现在按 iOS 操作面板的层次重排：
///
///   1. 顶部身份区：一眼确认「我点的是哪首歌」；
///   2. 主操作：整宽填充按钮，「立即播放」是唯一的主按钮；
///   3. 次操作：两张并排卡片，带一行说明，扫一眼就懂；
///   4. 危险操作：分隔线以下，红色，和上面拉开距离；
///   5. 取消：单独一行，符合 iOS 的下拉面板习惯。
///
/// 仍然是一层，点完即走，不产生二级弹窗。
Future<void> showSongActionsSheet(
  BuildContext context, {
  required String title,
  required String subtitle,
  required bool playlistMode,
  required VoidCallback onPlay,
  required VoidCallback onAddNext,
  required VoidCallback onAddToQueue,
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
    case _SongAction.addToQueue:
      onAddToQueue();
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
    void close(_SongAction action) => Navigator.of(context).pop(action);

    return SafeArea(
      key: const ValueKey('song-actions-sheet'),
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _SongIdentity(title: title, subtitle: subtitle),
            const SizedBox(height: 20),
            SizedBox(
              height: 52,
              child: FilledButton.icon(
                key: const ValueKey('song-action-play'),
                onPressed: () => close(_SongAction.play),
                icon: const Icon(Icons.play_arrow_rounded, size: 24),
                label: const Text('立即播放'),
                style: FilledButton.styleFrom(
                  shape: const StadiumBorder(),
                  textStyle: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _ActionCard(
                    key: const ValueKey('song-action-add-next'),
                    icon: Icons.playlist_play_rounded,
                    title: '下一首播放',
                    subtitle: '紧跟当前曲',
                    onTap: () => close(_SongAction.addNext),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _ActionCard(
                    key: const ValueKey('song-action-add-to-queue'),
                    icon: Icons.queue_music_rounded,
                    title: '加入播放队列',
                    subtitle: '接在队尾',
                    onTap: () => close(_SongAction.addToQueue),
                  ),
                ),
              ],
            ),
            if (!playlistMode) ...[
              const SizedBox(height: 12),
              _ActionCard(
                key: const ValueKey('song-action-add-to-playlist'),
                icon: Icons.library_add_rounded,
                title: '添加到歌单',
                subtitle: '选一个歌单',
                onTap: () => close(_SongAction.addToPlaylist),
              ),
            ],
            const SizedBox(height: 16),
            Divider(height: 1, color: scheme.outlineVariant),
            const SizedBox(height: 4),
            ListTile(
              key: const ValueKey('song-action-remove'),
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              minTileHeight: 60,
              leading: Icon(
                playlistMode
                    ? Icons.playlist_remove_rounded
                    : Icons.delete_outline_rounded,
                color: scheme.error,
              ),
              title: Text(
                playlistMode ? '从歌单移除' : '删除歌曲',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: scheme.error,
                ),
              ),
              subtitle: Text(
                playlistMode ? '不会删除手机里的文件' : '同时删除手机里的文件',
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              onTap: () => close(_SongAction.remove),
            ),
            const SizedBox(height: 4),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 44),
                foregroundColor: scheme.onSurfaceVariant,
              ),
              child: const Text('取消'),
            ),
          ],
        ),
      ),
    );
  }
}

/// 顶部身份区：色块 + 歌名 + 歌手，确认点的是哪首。
class _SongIdentity extends StatelessWidget {
  const _SongIdentity({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(
            color: scheme.primaryContainer,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Icon(
            Icons.music_note_rounded,
            size: 26,
            color: scheme.onPrimaryContainer,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                ),
              ),
              if (subtitle.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// 次操作卡片：图标 + 标题 + 一行说明，两张并排。
class _ActionCard extends StatelessWidget {
  const _ActionCard({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 22, color: scheme.onSurfaceVariant),
              const SizedBox(height: 10),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
