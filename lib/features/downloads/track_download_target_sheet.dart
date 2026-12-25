import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_identity.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/gateway/gateway_track_mapper.dart';
import '../../core/gateway/nas_library_controller.dart';
import '../../core/models/music_info.dart';
import '../../core/ui/app_toast.dart';
import '../search/widgets/quality_picker_sheet.dart';

/// 单曲下载去处：「存到 NAS」还是「存到手机」。
///
/// 两条链路是两件事，不能替用户决定：
/// - 存到 NAS：提交给网关入队，文件留在 NAS，不占手机空间；
/// - 存到手机：选音质下载到本机，可离线听。
///
/// 列表页的行尾下载按钮、播放页的顶栏按钮都走这里，行为保持一致。
/// 没配网关时只留下「存到手机」，不再多问一次；传入 [canSaveToPhone]
/// 为 false（播放页正在放本地文件）且不能存 NAS 时直接提示无路可走。
Future<void> showTrackDownloadTargetSheet(
  BuildContext context,
  WidgetRef ref,
  MusicInfo music, {
  bool canSaveToPhone = true,
}) async {
  final client = ref.read(gatewayClientProvider);
  // NAS 曲目和本地文件没有平台身份，没有可提交给上游的 id。
  // 当前身份没有「写服务器库」能力（游客或全站只读）时，不弹二选一，
  // 直接进手机音质选择 —— 下载到手机只要求「听歌与浏览」能力。
  final canWriteLibrary = ref.gatewayCan(GatewayCapability.libraryWrite);
  final canSaveToNas =
      client != null && canWriteLibrary && music.source.isPlatform;
  final inNasLibrary =
      canSaveToNas &&
      (ref.read(nasLibraryProvider).valueOrNull?.containsMusic(music) ?? false);

  if (!canSaveToNas && !canSaveToPhone) {
    showAppToast(context, '这首歌暂时不能下载', type: AppToastType.warning);
    return;
  }
  if (!canSaveToNas) {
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
    builder: (_) => _DownloadTargetSheet(
      music: music,
      canSaveToPhone: canSaveToPhone,
      inNasLibrary: inNasLibrary,
    ),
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
    // 上游认下（或已经存在）都说明 NAS 侧有这首歌，立刻标记，避免
    // 用户在同一个歌单里再点一次「存到 NAS」。
    ref.read(nasLibraryProvider.notifier).markStored([music]);
    if (!context.mounted) return;
    showAppToast(
      context,
      result.accepted > 0 ? '已加入服务器库的存歌队列' : '这首歌已经在服务器库里了',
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
    required this.inNasLibrary,
  });

  final MusicInfo music;
  final bool canSaveToPhone;
  final bool inNasLibrary;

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
            icon: inNasLibrary
                ? Icons.cloud_done_outlined
                : Icons.cloud_download_outlined,
            title: inNasLibrary ? '已在服务器库' : '存到服务器库',
            subtitle: inNasLibrary
                ? '库里已经有这首歌，不用再存一次；可以改存到手机离线听'
                : '在服务器后台排队下载，文件留在服务器，不占手机空间',
            // 已存在时禁用，避免把同一首歌再提交一遍队列。
            enabled: !inNasLibrary,
            onTap: () => Navigator.of(context).pop(_DownloadTarget.nas),
          ),
          const SizedBox(height: 4),
          _DownloadTargetTile(
            id: 'phone',
            icon: Icons.download_for_offline_outlined,
            title: '存到手机',
            subtitle: canSaveToPhone
                ? '选择音质，下载到本机「文件」目录'
                : '当前曲目在本地，无需再下载',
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
      key: ValueKey('track-download-target-$id'),
      minTileHeight: 64,
      enabled: enabled,
      leading: Icon(
        icon,
        color: enabled ? scheme.onSurfaceVariant : null,
      ),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(subtitle),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      tileColor: scheme.surfaceContainer,
      onTap: enabled ? onTap : null,
    );
  }
}
