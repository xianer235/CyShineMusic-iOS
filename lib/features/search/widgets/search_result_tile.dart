import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../../core/models/enums.dart';
import '../../../core/models/music_info.dart';
import '../../../core/services/app_logger.dart';
import '../../../core/ui/cover_image_source.dart';
import '../../../core/ui/cover_placeholder.dart';
import '../../../core/ui/expressive_download_button.dart';
import '../../../core/ui/track_row.dart';
import '../../../theme/app_motion.dart';
import '../../../theme/app_theme.dart';
import '../../downloads/download_progress.dart';
import '../../favorites/favorite_adapters.dart';
import '../../favorites/favorite_button.dart';

const double _resultCoverSize = 44;
const double _resultRowMinHeight = 62;

class SearchResultTile extends StatelessWidget {
  const SearchResultTile({
    super.key,
    required this.music,
    required this.onDownload,
    required this.onPlay,
    this.onAddToPlaylist,
    this.downloadTask,
    this.coverUrl,
    this.coverLoading = false,
    this.onCoverError,
    this.onLongPress,
    this.selectionMode = false,
    this.selected = false,
    this.unplayable = false,
    this.inNasLibrary = false,
  });

  final MusicInfo music;
  final VoidCallback onDownload;
  final VoidCallback onPlay;
  final VoidCallback? onAddToPlaylist;
  final DownloadTask? downloadTask;
  final String? coverUrl;
  final bool coverLoading;
  final VoidCallback? onCoverError;
  final VoidCallback? onLongPress;

  /// 多选模式：行首换成勾选圈，右侧的收藏/歌单/下载按钮收起来，
  /// 避免「想勾选却点到下载」。点击行为由调用方改成切换选中。
  final bool selectionMode;
  final bool selected;

  /// 探测确认「所有平台都取不到音源」。只做视觉提示，不禁用点击：
  /// 结论 6 小时过期，用户想再试一次要允许；自动续播会跳过这类曲目。
  final bool unplayable;

  /// NAS 音乐库里已经有这首歌（按歌名 + 歌手 + 时长匹配）。
  ///
  /// 只做视觉提示，点下载仍然可用 —— 但「存到 NAS」那一项会被置灰，
  /// 避免把同一首歌重复提交给上游。
  final bool inNasLibrary;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final task = downloadTask;
    final done = task?.stage == DownloadStage.done;
    final busy = task?.isBusy ?? false;
    final failed = task?.stage == DownloadStage.failed;
    final artist = music.singer.trim().isEmpty ? '未知歌手' : music.singer.trim();
    final metadata = [
      artist,
      if (music.albumName.trim().isNotEmpty) music.albumName.trim(),
    ].join(' · ');
    final buttonTooltip = inNasLibrary
        ? '已在 NAS 音乐库，点此选择其他下载方式'
        : done
        ? '已下载完成'
        : failed
        ? '重新选择音质下载'
        : '选择存到 NAS 或手机';
    final backgroundColor = selected
        ? scheme.primaryContainer.withValues(alpha: 0.24)
        : done
        ? scheme.primaryContainer.withValues(alpha: 0.22)
        : failed
        ? scheme.errorContainer.withValues(alpha: 0.18)
        : Colors.transparent;
    final titleBadge = inNasLibrary || unplayable
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (inNasLibrary) const _NasStoredBadge(),
              if (inNasLibrary && unplayable) const SizedBox(width: 4),
              if (unplayable) const _UnplayableBadge(),
            ],
          )
        : null;

    return TrackRow(
      leading: selectionMode
          ? Padding(
              padding: const EdgeInsets.only(left: 4, right: 4),
              child: Icon(
                selected
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: 21,
                color: selected ? scheme.primary : scheme.outlineVariant,
              ),
            )
          : null,
      cover: _Cover(
        picUrl: coverUrl ?? music.meta.picUrl,
        loading: coverLoading,
        onError: onCoverError,
      ),
      title: music.name,
      titleBadge: titleBadge,
      subtitle: metadata,
      subtitleLeading: _SourceBadge(source: music.source),
      subtitleTrailing: (music.interval?.trim().isNotEmpty ?? false)
          ? Text(
              music.interval!,
              style: TextStyle(
                color: scheme.onSurfaceVariant.withValues(alpha: 0.78),
                fontSize: 10.5,
                fontWeight: FontWeight.w500,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            )
          : null,
      background: backgroundColor,
      titleStyle: const TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        height: 1.1,
        letterSpacing: 0,
      ),
      minHeight: _resultRowMinHeight,
      padding: const EdgeInsets.fromLTRB(4, 2, 2, 2),
      onTap: onPlay,
      onLongPress: onLongPress,
      trailing: !selectionMode
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FavoriteIconButton(track: favoriteFromMusic(music)),
                if (onAddToPlaylist != null)
                  ExpressiveDownloadButton(
                    key: ValueKey('search-result-add-to-playlist-${music.id}'),
                    isLoading: false,
                    onPressed: onAddToPlaylist,
                    tooltip: '添加到歌单',
                    size: 36,
                    tapTargetSize: 40,
                    tonal: true,
                    idleIcon: Icons.playlist_add_rounded,
                  ),
                if (onAddToPlaylist != null) const SizedBox(width: 2),
                ExpressiveDownloadButton(
                  key: ValueKey('search-result-download-${music.id}'),
                  isLoading: busy,
                  isDone: done,
                  progress: task?.fraction,
                  onPressed: busy || done ? null : onDownload,
                  tooltip: buttonTooltip,
                  size: 36,
                  tapTargetSize: 40,
                  tonal: true,
                ),
              ],
            )
          : null,
    );
  }
}

class _Cover extends StatelessWidget {
  const _Cover({required this.picUrl, required this.loading, this.onError});
  final String? picUrl;
  final bool loading;
  final VoidCallback? onError;

  // Dedup failures so we don't log the same broken cover URL hundreds of
  // times when the user scrolls / list rebuilds. CachedNetworkImage's
  // errorWidget fires once per rebuild per retry, which floods AppLogger.
  static final Set<String> _loggedFailures = <String>{};

  String? get _normalizedUrl {
    return CoverImageSource.normalizeUrl(picUrl, size: 300);
  }

  Map<String, String>? get _headers =>
      CoverImageSource.headersFor(_normalizedUrl);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final placeholder = Container(
      width: _resultCoverSize,
      height: _resultCoverSize,
      decoration: BoxDecoration(
        color: scheme.appContainerHighest,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.24),
        ),
      ),
      child: Icon(
        Icons.music_note_rounded,
        color: scheme.onSurfaceVariant,
        size: 19,
      ),
    );
    final imageUrl = _normalizedUrl;
    if (loading) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: const SizedBox.square(
          dimension: _resultCoverSize,
          child: CoverLoadingSkeleton(),
        ),
      );
    }
    if (imageUrl == null || imageUrl.isEmpty) return placeholder;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: CachedNetworkImage(
        imageUrl: imageUrl,
        httpHeaders: _headers,
        width: _resultCoverSize,
        height: _resultCoverSize,
        memCacheWidth: 120,
        memCacheHeight: 120,
        fit: BoxFit.cover,
        fadeInDuration: AppMotion.medium,
        fadeOutDuration: AppMotion.short,
        placeholder: (_, _) => const CoverLoadingSkeleton(),
        errorWidget: (_, url, error) {
          if (_loggedFailures.add(url)) {
            AppLogger.write('cover', 'search image FAIL url=$url error=$error');
          }
          if (onError != null) {
            WidgetsBinding.instance.addPostFrameCallback((_) => onError!());
          }
          return placeholder;
        },
      ),
    );
  }
}

/// 「已在 NAS」标记。用主色浅底而不是灰色：这是「不用再下」的提示，
/// 和「暂无音源」（灰色、表示取不到）是两种相反的信息。
class _NasStoredBadge extends StatelessWidget {
  const _NasStoredBadge();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        '已在 NAS',
        style: TextStyle(
          color: scheme.onPrimaryContainer,
          fontSize: 10,
          fontWeight: FontWeight.w500,
          height: 1.2,
        ),
      ),
    );
  }
}

/// 「暂无音源」标记。中性灰而不是红色：这是状态提示，不是报错。
class _UnplayableBadge extends StatelessWidget {
  const _UnplayableBadge();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        '暂无音源',
        style: TextStyle(
          color: scheme.onSurfaceVariant,
          fontSize: 10,
          fontWeight: FontWeight.w500,
          height: 1.2,
        ),
      ),
    );
  }
}

class _SourceBadge extends StatelessWidget {
  const _SourceBadge({required this.source});
  final MusicSource source;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(minWidth: 25, minHeight: 16),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(6),
      ),
      alignment: Alignment.center,
      child: Text(
        source.label,
        textAlign: TextAlign.center,
        style: TextStyle(
          color: scheme.onSecondaryContainer,
          fontSize: 8.75,
          fontWeight: FontWeight.w600,
          height: 1,
          letterSpacing: 0,
        ),
      ),
    );
  }
}
