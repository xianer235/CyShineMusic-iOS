import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/gateway/gateway_client.dart';
import '../../../core/gateway/gateway_config.dart';
import '../../../core/gateway/gateway_track_mapper.dart';
import '../../../core/models/music_info.dart';
import '../../../core/ui/app_toast.dart';
import '../../search/widgets/quality_picker_sheet.dart';
import '../player_controller.dart';
import 'player_palette.dart';

/// 播放页的下载入口。
///
/// 两个去处对应两条真实存在的链路，用户必须自己选，不能替他们决定：
/// - 存到 NAS：提交给网关入队，文件留在 NAS，不占手机空间（远程下载）
/// - 存到手机：选音质下载到本机「文件」目录，可离线听
///
/// 配了网关时两个都显示；没配网关、或者是 NAS 上的曲目，就只留下真正可用的那个。
Future<void> showPlayerDownloadSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  final track = ref.read(playerControllerProvider).track;
  final music = ref.read(playerControllerProvider.notifier).currentMusic;
  if (track == null || music == null) return;

  final client = ref.read(gatewayClientProvider);
  // 本地文件没有平台身份，没有可提交给上游的 id；NAS 曲目本来就在 NAS 上。
  final canSaveToNas = client != null && music.source.isPlatform;
  final canSaveToPhone = !track.isLocal;

  if (!canSaveToNas && !canSaveToPhone) {
    showAppToast(context, '这首歌暂时不能下载', type: AppToastType.warning);
    return;
  }
  // 只有一条路时不必再问一次，直接走那条。
  if (canSaveToPhone && !canSaveToNas) {
    await showQualityPickerSheet(context, music);
    return;
  }

  final result = await showModalBottomSheet<_DownloadTarget>(
    context: context,
    useRootNavigator: true,
    useSafeArea: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 560),
    barrierColor: Theme.of(context).colorScheme.scrim.withValues(alpha: 0.36),
    builder: (_) =>
        _DownloadTargetSheet(music: music, canSaveToPhone: canSaveToPhone),
  );
  if (result == null || !context.mounted) return;

  switch (result) {
    case _DownloadTarget.nas:
      await _saveToNas(context, ref, music);
    case _DownloadTarget.phone:
      await showQualityPickerSheet(context, music);
  }
}

enum _DownloadTarget { nas, phone }

Future<void> _saveToNas(
  BuildContext context,
  WidgetRef ref,
  MusicInfo music,
) async {
  final client = ref.read(gatewayClientProvider);
  final track = musicInfoToGatewayTrack(music);
  if (client == null || track == null) {
    showAppToast(context, '这首歌缺少入队所需的信息', type: AppToastType.warning);
    return;
  }
  try {
    final result = await client.saveToNas([track]);
    if (!context.mounted) return;
    showAppToast(
      context,
      result.accepted > 0 ? '已加入 NAS 存歌队列' : '这首歌已经在存歌队列里了',
      type: result.accepted > 0 ? AppToastType.success : AppToastType.info,
    );
  } on GatewayException catch (error) {
    if (!context.mounted) return;
    showAppToast(context, error.displayMessage, type: AppToastType.error);
  }
}

class _DownloadTargetSheet extends StatelessWidget {
  const _DownloadTargetSheet({
    required this.music,
    required this.canSaveToPhone,
  });

  final MusicInfo music;
  final bool canSaveToPhone;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final artist = music.singer.trim().isEmpty ? '未知歌手' : music.singer.trim();
    return Padding(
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
                  music.name.trim().isEmpty ? '未知歌曲' : music.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    color: scheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '$artist · ${music.source.label}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          _DownloadTargetTile(
            id: 'nas',
            icon: Icons.cloud_download_outlined,
            title: '存到 NAS',
            subtitle: '在 NAS 后台排队下载，文件留在 NAS，不占手机空间',
            onTap: () => Navigator.of(context).pop(_DownloadTarget.nas),
          ),
          const SizedBox(height: 4),
          _DownloadTargetTile(
            id: 'phone',
            icon: Icons.download_for_offline_outlined,
            title: '存到手机',
            subtitle: canSaveToPhone ? '选择音质，下载到本机「文件」目录' : '当前曲目在本地，无需再下载',
            enabled: canSaveToPhone,
            onTap: () => Navigator.of(context).pop(_DownloadTarget.phone),
          ),
        ],
      ),
    );
  }
}

class _DownloadTargetTile extends StatelessWidget {
  const _DownloadTargetTile({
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
      key: ValueKey('player-download-target-$id'),
      minTileHeight: 64,
      enabled: enabled,
      leading: Icon(icon, color: enabled ? playerInk(context) : null),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(subtitle),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      tileColor: scheme.surfaceContainer,
      onTap: enabled ? onTap : null,
    );
  }
}
