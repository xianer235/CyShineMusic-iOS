import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/gateway/gateway_models.dart';

enum _GatewayTrackAction { play, save, queue }

/// 在线曲目的单层操作菜单。
///
/// 以前一首歌的动作散在行尾的几个小图标里，长按又是「进入多选」，
/// 想看存歌进度还得回发现页找入口。现在一首歌的全部动作都在一个弹层里：
/// 播放 / 存到 NAS / 查看存歌队列，不再有二级跳转。
Future<void> showGatewayTrackMenu(
  BuildContext context, {
  required GatewayTrack track,
  required bool saving,
  required bool unplayable,
  required VoidCallback onPlay,
  required VoidCallback onSaveToNas,
}) async {
  final scheme = Theme.of(context).colorScheme;
  final action = await showModalBottomSheet<_GatewayTrackAction>(
    context: context,
    useRootNavigator: true,
    useSafeArea: true,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 560),
    barrierColor: scheme.scrim.withValues(alpha: 0.36),
    builder: (_) => _GatewayTrackMenuSheet(
      track: track,
      saving: saving,
      unplayable: unplayable,
    ),
  );
  if (action == null || !context.mounted) return;
  switch (action) {
    case _GatewayTrackAction.play:
      onPlay();
    case _GatewayTrackAction.save:
      onSaveToNas();
    case _GatewayTrackAction.queue:
      context.go('/gateway/downloads');
  }
}

class _GatewayTrackMenuSheet extends StatelessWidget {
  const _GatewayTrackMenuSheet({
    required this.track,
    required this.saving,
    required this.unplayable,
  });

  final GatewayTrack track;
  final bool saving;
  final bool unplayable;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final artist = track.displayArtist;
    final subtitle = [
      if (artist.isNotEmpty) artist,
      if (track.album.isNotEmpty) track.album,
      if (unplayable) '暂无音源',
    ].join(' · ');

    return SafeArea(
      key: const ValueKey('gateway-track-menu'),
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
                    track.title.isEmpty ? '(无标题)' : track.title,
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
            _TrackMenuTile(
              id: 'play',
              icon: Icons.play_arrow_rounded,
              title: '立即播放',
              subtitle: unplayable ? '所有平台暂时都取不到音源，仍可再试一次' : '直接播放这首',
              onTap: () =>
                  Navigator.of(context).pop(_GatewayTrackAction.play),
            ),
            _TrackMenuTile(
              id: 'save',
              icon: saving
                  ? Icons.downloading_rounded
                  : Icons.download_for_offline_outlined,
              title: saving ? '正在加入存歌队列' : '存到 NAS',
              subtitle: '加入存歌队列，由网关下载到 NAS',
              enabled: !saving,
              onTap: () =>
                  Navigator.of(context).pop(_GatewayTrackAction.save),
            ),
            _TrackMenuTile(
              id: 'queue',
              icon: Icons.cloud_upload_outlined,
              title: '查看存歌队列',
              subtitle: '入库进度、失败重试都在这里',
              onTap: () =>
                  Navigator.of(context).pop(_GatewayTrackAction.queue),
            ),
          ],
        ),
      ),
    );
  }
}

class _TrackMenuTile extends StatelessWidget {
  const _TrackMenuTile({
    required this.id,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.enabled = true,
  });

  final String id;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      key: ValueKey('gateway-track-menu-$id'),
      minTileHeight: 64,
      enabled: enabled,
      leading: Icon(icon),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(subtitle),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      tileColor: scheme.surfaceContainer,
      onTap: enabled ? onTap : null,
    );
  }
}
