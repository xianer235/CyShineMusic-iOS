import 'package:flutter/material.dart';

enum _NasTrackAction { play, download, delete }

/// NAS 曲目的长按面板。
///
/// 和「歌曲」页的 [showSongActionsSheet] 保持同一套层次：身份区 → 主操作 →
/// 次操作 → 危险操作 → 取消。差异只有一处：这里的删除是**删 NAS 上的文件**，
/// 所以单独给一行说明，不能让人误以为是「从列表移除」。
Future<void> showNasTrackActionsSheet(
  BuildContext context, {
  required String title,
  required String subtitle,
  required bool savedOffline,
  required VoidCallback onPlay,
  required VoidCallback onDownload,
  required VoidCallback onDelete,
}) async {
  final scheme = Theme.of(context).colorScheme;
  final action = await showModalBottomSheet<_NasTrackAction>(
    context: context,
    useRootNavigator: true,
    useSafeArea: true,
    showDragHandle: true,
    // 小屏（iPhone SE）上这套内容比默认的 9/16 高，交给滚动比压缩间距体面。
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 560),
    barrierColor: scheme.scrim.withValues(alpha: 0.36),
    builder: (_) => _NasTrackActionsSheet(
      title: title,
      subtitle: subtitle,
      savedOffline: savedOffline,
    ),
  );
  if (action == null || !context.mounted) return;
  switch (action) {
    case _NasTrackAction.play:
      onPlay();
    case _NasTrackAction.download:
      onDownload();
    case _NasTrackAction.delete:
      onDelete();
  }
}

class _NasTrackActionsSheet extends StatelessWidget {
  const _NasTrackActionsSheet({
    required this.title,
    required this.subtitle,
    required this.savedOffline,
  });

  final String title;
  final String subtitle;
  final bool savedOffline;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    void close(_NasTrackAction action) => Navigator.of(context).pop(action);

    return SafeArea(
      key: const ValueKey('nas-track-actions-sheet'),
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title.isEmpty ? '(无标题)' : title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              subtitle.isEmpty ? 'NAS 曲库' : '$subtitle · NAS 曲库',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.tonalIcon(
              key: const ValueKey('nas-action-play'),
              onPressed: () => close(_NasTrackAction.play),
              icon: const Icon(Icons.play_arrow_rounded),
              label: const Text('立即播放'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(46),
                shape: const StadiumBorder(),
              ),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              key: const ValueKey('nas-action-download'),
              onPressed: () => close(_NasTrackAction.download),
              icon: Icon(
                savedOffline
                    ? Icons.offline_pin_rounded
                    : Icons.download_for_offline_outlined,
              ),
              label: Text(savedOffline ? '已存到手机（点一下重下）' : '存到手机（离线听）'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(46),
                shape: const StadiumBorder(),
              ),
            ),
            const SizedBox(height: 14),
            Divider(color: scheme.outlineVariant.withValues(alpha: 0.5)),
            ListTile(
              key: const ValueKey('nas-action-delete'),
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              leading: Icon(Icons.delete_forever_rounded, color: scheme.error),
              title: Text(
                '从 NAS 删除',
                style: TextStyle(
                  color: scheme.error,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: const Text('删除磁盘上的文件，不可恢复'),
              onTap: () => close(_NasTrackAction.delete),
            ),
            const SizedBox(height: 4),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              style: TextButton.styleFrom(
                minimumSize: const Size.fromHeight(44),
                shape: const StadiumBorder(),
              ),
              child: const Text('取消'),
            ),
          ],
        ),
      ),
    );
  }
}
