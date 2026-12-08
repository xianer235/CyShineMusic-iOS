import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_slidable/flutter_slidable.dart';

import '../../../core/ui/expressive_download_button.dart';
import '../../../core/ui/track_row.dart';
import '../../downloads/download_progress.dart';
import '../resolved_playlist_track.dart';
import 'playlist_artwork.dart';

class PlaylistTrackTile extends ConsumerWidget {
  const PlaylistTrackTile({
    super.key,
    required this.playlistId,
    required this.index,
    required this.item,
    required this.playing,
    required this.batchMode,
    required this.batchSubmitting,
    required this.selected,
    required this.onToggleSelected,
    required this.onPlay,
    required this.onPlayInline,
    required this.onDownload,
    required this.onRemove,
  });

  final String playlistId;
  final int index;
  final ResolvedPlaylistTrack item;
  final bool playing;
  final bool batchMode;
  final bool batchSubmitting;
  final bool selected;
  final VoidCallback onToggleSelected;
  final VoidCallback onPlay;

  /// 行尾播放键：只开始播放，不跳播放页。点整行仍然直接进播放页。
  final VoidCallback onPlayInline;
  final VoidCallback? onDownload;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final music = item.track.musicInfo;
    final task = music == null
        ? null
        : ref.watch(
            downloadProgressProvider.select(
              (value) => value.latestTaskForMusic(music.id),
            ),
          );
    final isLocal = item.localEntry != null;
    final selectionEnabled = !batchSubmitting && task?.isBusy != true;

    final row = TrackRow(
      cover: ResolvingPlaylistTrackArtwork(
        playlistId: playlistId,
        track: item.track,
        size: trackRowCoverSize,
        radius: trackRowCoverRadius,
        placeholder: Container(
          width: trackRowCoverSize,
          height: trackRowCoverSize,
          color: scheme.secondaryContainer,
          alignment: Alignment.center,
          child: Text(
            '${index + 1}',
            style: TextStyle(
              color: scheme.onSecondaryContainer,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
      title: item.track.name.trim().isEmpty ? '未知歌曲' : item.track.name,
      subtitle: [
        item.track.singer.trim().isEmpty ? '未知歌手' : item.track.singer,
        isLocal ? '本地' : item.track.source.label,
      ].join(' · '),
      leadingIndicator: playing ? const PlayingEqualizer(active: true) : null,
      playing: playing,
      selected: batchMode && selected,
      semanticHint: batchMode ? '轻触选择歌曲' : null,
      onTap: batchMode ? (selectionEnabled ? onToggleSelected : null) : onPlay,
      trailing: TrackRowTrailingSwitcher(
        child: batchMode
            ? TrackRowCheckbox(
                key: const ValueKey('playlist-select-action'),
                selected: selected,
                onChanged: selectionEnabled ? onToggleSelected : null,
              )
            : Row(
                key: const ValueKey('playlist-track-actions'),
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 先播放、再决定要不要进播放页：挑歌的时候不用来回切页。
                  // 正在播放的那首把图标换成高亮色，和行内状态保持一致。
                  SizedBox.square(
                    dimension: 44,
                    child: IconButton(
                      key: const ValueKey('playlist-inline-play-action'),
                      tooltip: playing ? '正在播放' : '播放（不离开列表）',
                      onPressed: playing ? null : onPlayInline,
                      style: IconButton.styleFrom(
                        foregroundColor: playing
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                        disabledForegroundColor: scheme.primary,
                      ),
                      icon: Icon(
                        playing
                            ? Icons.graphic_eq_rounded
                            : Icons.play_arrow_rounded,
                        size: 23,
                      ),
                    ),
                  ),
                  if (!isLocal && onDownload != null)
                    ExpressiveDownloadButton(
                      key: const ValueKey('playlist-download-action'),
                      isLoading: task?.isBusy ?? false,
                      isDone: task?.stage == DownloadStage.done,
                      progress: task?.fraction,
                      onPressed: task?.isBusy == true ? null : onDownload,
                      tooltip: '选择音质下载',
                      size: 44,
                      tonal: true,
                    )
                  else
                    const SizedBox.square(dimension: 44),
                ],
              ),
      ),
    );

    return Slidable(
      key: ValueKey('playlist-track-slide-${item.track.id}'),
      groupTag: 'playlist-tracks',
      enabled: !batchMode,
      endActionPane: ActionPane(
        motion: const BehindMotion(),
        extentRatio: 0.24,
        children: [
          SlidableAction(
            key: const ValueKey('playlist-remove-action'),
            onPressed: (_) => onRemove(),
            backgroundColor: scheme.error,
            foregroundColor: scheme.onError,
            icon: Icons.playlist_remove_rounded,
            label: '移除',
          ),
        ],
      ),
      child: row,
    );
  }
}
