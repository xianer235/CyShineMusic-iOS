import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/music_info.dart';
import '../../downloads/track_download_target_sheet.dart';
import '../player_controller.dart';

/// 播放页的下载入口。
///
/// 与列表页共用同一张「存到 NAS / 存到手机」选择表（见
/// [showTrackDownloadTargetSheet]），避免两处行为不一致 —— 以前播放页会问
/// 去处、列表页直接下到手机，同一个动作在两处结果不同。
///
/// 唯一区别是播放页知道自己放的是不是本地文件：本地曲目没有可提交平台的
/// 身份，也没有必要再下到手机，那一项就置灰。
Future<void> showPlayerDownloadSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  final track = ref.read(playerControllerProvider).track;
  final MusicInfo? music = ref
      .read(playerControllerProvider.notifier)
      .currentMusic;
  if (track == null || music == null) return;

  await showTrackDownloadTargetSheet(
    context,
    ref,
    music,
    canSaveToPhone: !track.isLocal,
  );
}
