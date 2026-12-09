import 'dart:async';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_slidable/flutter_slidable.dart';

import '../../../core/services/embedded_artwork_cache.dart';
import '../../../core/ui/cover_image_source.dart';
import '../../../core/ui/track_row.dart';
import '../../downloads/download_history_store.dart';

const double _songRowCoverSize = trackRowCoverSize;
const double _songCoverRadius = trackRowCoverRadius;

class SongRow extends StatelessWidget {
  const SongRow({
    super.key,
    required this.entry,
    required this.artworkVersion,
    required this.playing,
    this.playingActive = false,
    required this.batchMode,
    required this.selected,
    required this.onToggleSelected,
    required this.onAddNext,
    required this.onAddToQueue,
    required this.onAddToPlaylist,
    required this.onPlay,
    required this.onDelete,
    this.onLongPress,
    this.playlistMode = false,
  });

  final DownloadHistoryEntry entry;
  final int? artworkVersion;
  final bool playing;
  final bool playingActive;
  final bool batchMode;
  final bool selected;
  final VoidCallback onToggleSelected;
  final VoidCallback onAddNext;
  final VoidCallback onAddToQueue;
  final VoidCallback onAddToPlaylist;
  final VoidCallback onPlay;
  final VoidCallback onDelete;

  /// 长按：打开单层操作菜单（播放 / 下一首 / 加入队列 / 加入歌单 / 删除）。
  final VoidCallback? onLongPress;
  final bool playlistMode;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final subtitle = _subtitle(entry);

    final row = TrackRow(
      cover: _SongCover(entry: entry, artworkVersion: artworkVersion),
      title: entry.name,
      subtitle: subtitle,
      leadingIndicator: playing
          ? PlayingEqualizer(
              key: ValueKey('song-playing-${entry.id}'),
              active: playingActive,
            )
          : null,
      subtitleLeading: _QualityBadge(code: entry.qualityCode),
      playing: playing,
      selected: batchMode && selected,
      semanticHint: batchMode ? '轻触选择歌曲' : null,
      onTap: batchMode ? onToggleSelected : onPlay,
      onLongPress: batchMode ? null : onLongPress,
      trailing: TrackRowTrailingSwitcher(
        child: batchMode
            ? TrackRowCheckbox(
                key: const ValueKey('song-select-action'),
                selected: selected,
                onChanged: onToggleSelected,
              )
            : TrackRowActionButton(
                key: const ValueKey('song-play-actions'),
                tooltip: '添加到下一首播放',
                icon: Icons.playlist_add_rounded,
                onPressed: onAddNext,
              ),
      ),
    );

    return Slidable(
      key: ValueKey('song-slide-${entry.id}'),
      groupTag: 'songs',
      enabled: !batchMode,
      endActionPane: ActionPane(
        motion: const BehindMotion(),
        extentRatio: playlistMode ? 0.4 : 0.55,
        children: [
          SlidableAction(
            key: const ValueKey('song-add-queue-action'),
            autoClose: false,
            onPressed: (actionContext) async {
              await Slidable.of(actionContext)?.close();
              onAddToQueue();
            },
            backgroundColor: scheme.tertiaryContainer,
            foregroundColor: scheme.onTertiaryContainer,
            icon: Icons.queue_music_rounded,
            label: '队列',
          ),
          if (!playlistMode)
            SlidableAction(
              key: const ValueKey('song-add-playlist-action'),
              autoClose: false,
              onPressed: (actionContext) async {
                await Slidable.of(actionContext)?.close();
                onAddToPlaylist();
              },
              backgroundColor: scheme.secondaryContainer,
              foregroundColor: scheme.onSecondaryContainer,
              icon: Icons.playlist_add_rounded,
              label: '歌单',
            ),
          SlidableAction(
            key: ValueKey(
              playlistMode
                  ? 'song-remove-playlist-action'
                  : 'song-delete-action',
            ),
            onPressed: (_) => onDelete(),
            backgroundColor: scheme.error,
            foregroundColor: scheme.onError,
            icon: playlistMode
                ? Icons.playlist_remove_rounded
                : Icons.delete_outline_rounded,
            label: playlistMode ? '移出歌单' : '删除',
          ),
        ],
      ),
      child: row,
    );
  }

  /// 歌手 · 专辑，菜单标题行也用同一份。
  static String subtitleFor(DownloadHistoryEntry entry) => _subtitle(entry);

  static String _subtitle(DownloadHistoryEntry entry) {
    final singer = entry.singer.trim().isEmpty ? '未知歌手' : entry.singer.trim();
    final album = entry.albumName.trim();
    return album.isEmpty ? singer : '$singer · $album';
  }
}

class _SongCover extends StatefulWidget {
  const _SongCover({required this.entry, required this.artworkVersion});

  final DownloadHistoryEntry entry;
  final int? artworkVersion;

  @override
  State<_SongCover> createState() => _SongCoverState();
}

class _SongCoverState extends State<_SongCover> {
  Uint8List? _artworkBytes;
  EmbeddedArtworkRequest? _artworkRequest;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _loadEmbeddedArtwork();
  }

  @override
  void didUpdateWidget(covariant _SongCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.entry.savedPath != oldWidget.entry.savedPath ||
        widget.artworkVersion != oldWidget.artworkVersion) {
      _loadEmbeddedArtwork();
    }
  }

  @override
  void dispose() {
    _loadGeneration++;
    _artworkRequest?.cancel();
    _artworkRequest = null;
    super.dispose();
  }

  void _loadEmbeddedArtwork() {
    final generation = ++_loadGeneration;
    _artworkRequest?.cancel();
    _artworkRequest = null;
    _artworkBytes = null;
    final path = widget.entry.savedPath?.trim();
    if (path == null || path.isEmpty) return;
    final version = widget.artworkVersion;
    final request = EmbeddedArtworkCache.subscribe(path, version: version);
    _artworkRequest = request;
    unawaited(
      request.future.then((bytes) {
        if (identical(_artworkRequest, request)) _artworkRequest = null;
        request.cancel();
        if (!mounted ||
            generation != _loadGeneration ||
            path != widget.entry.savedPath?.trim() ||
            version != widget.artworkVersion ||
            bytes == null ||
            bytes.isEmpty) {
          return;
        }
        setState(() => _artworkBytes = bytes);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final placeholder = Container(
      width: _songRowCoverSize,
      height: _songRowCoverSize,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(_songCoverRadius),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.24),
        ),
      ),
      child: Icon(
        Icons.album_rounded,
        color: scheme.onSurfaceVariant,
        size: 22,
      ),
    );
    final url = CoverImageSource.normalizeUrl(widget.entry.picUrl, size: 300);
    final artworkBytes = _artworkBytes;
    if (artworkBytes != null && artworkBytes.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(_songCoverRadius),
        child: Image.memory(
          artworkBytes,
          width: _songRowCoverSize,
          height: _songRowCoverSize,
          fit: BoxFit.cover,
          cacheWidth: 156,
          cacheHeight: 156,
          filterQuality: FilterQuality.medium,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => placeholder,
        ),
      );
    }
    if (url == null || url.isEmpty) return placeholder;
    return ClipRRect(
      borderRadius: BorderRadius.circular(_songCoverRadius),
      child: CachedNetworkImage(
        imageUrl: url,
        httpHeaders: CoverImageSource.headersFor(url),
        width: _songRowCoverSize,
        height: _songRowCoverSize,
        fit: BoxFit.cover,
        memCacheWidth: 156,
        memCacheHeight: 156,
        filterQuality: FilterQuality.medium,
        placeholder: (_, _) => placeholder,
        errorWidget: (_, _, _) => placeholder,
      ),
    );
  }
}

class _QualityBadge extends StatelessWidget {
  const _QualityBadge({required this.code});

  final String code;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final raw = code.trim();
    final normalized = raw.toLowerCase();
    final isHiRes =
        normalized.contains('hi') ||
        normalized.contains('hr') ||
        normalized.contains('master');
    final isLossless =
        isHiRes ||
        normalized.contains('flac') ||
        normalized.contains('lossless') ||
        normalized.contains('sq');

    final (label, backgroundColor, foregroundColor) = isHiRes
        ? ('Hi-Res', scheme.tertiaryContainer, scheme.onTertiaryContainer)
        : isLossless
        ? ('无损', scheme.secondaryContainer, scheme.onSecondaryContainer)
        : (
            raw.isEmpty ? '标准' : raw.toUpperCase(),
            scheme.surfaceContainerHighest,
            scheme.onSurfaceVariant,
          );

    return Container(
      constraints: const BoxConstraints(minWidth: 27, minHeight: 16),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(6),
      ),
      alignment: Alignment.center,
      child: Text(
        label,
        maxLines: 1,
        textAlign: TextAlign.center,
        style: TextStyle(
          color: foregroundColor,
          fontSize: 8.75,
          fontWeight: FontWeight.w600,
          height: 1,
          letterSpacing: 0.08,
        ),
      ),
    );
  }
}
