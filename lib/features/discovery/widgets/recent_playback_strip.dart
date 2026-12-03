import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/gateway/gateway_client.dart';
import '../../../core/gateway/gateway_cover.dart';
import '../../../core/storage/playback_history_store.dart';
import '../../../core/ui/app_toast.dart';
import '../../player/player_controller.dart';
import '../../player/queue_item.dart';

/// 首页的「最近播放」横排。
///
/// 数据只在本地：不请求网关，所以断网也能看到听过什么。
/// 历史为空时整块不占位，不给新用户留一块空白区域。
class RecentPlaybackStrip extends ConsumerWidget {
  const RecentPlaybackStrip({super.key, this.limit = 12});

  final int limit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entries = ref.watch(playbackHistoryProvider).valueOrNull;
    if (entries == null || entries.isEmpty) return const SizedBox.shrink();

    final shown = entries.take(limit).toList(growable: false);
    final client = ref.watch(gatewayClientProvider);
    final scheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 0, 2, 10),
          child: Text(
            '最近播放',
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
        ),
        SizedBox(
          height: 148,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 2),
            itemCount: shown.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (context, index) {
              final entry = shown[index];
              return _RecentCard(
                entry: entry,
                coverUrl:
                    signedCoverUrl(client, entry.coverUrl) ?? entry.coverUrl,
                labelColor: scheme.onSurface,
                subColor: scheme.onSurfaceVariant,
                onTap: () => _playFrom(context, ref, shown, index),
              );
            },
          ),
        ),
      ],
    );
  }

  /// 点一首时把整个最近播放列表变成队列，和收藏页的行为保持一致。
  Future<void> _playFrom(
    BuildContext context,
    WidgetRef ref,
    List<PlaybackHistoryEntry> shown,
    int index,
  ) async {
    final items = <QueueItem>[];
    final startById = <String, int>{};
    for (final entry in shown) {
      final item = _queueItemFromHistory(entry);
      if (item == null) continue;
      startById[entry.id] = items.length;
      items.add(item);
    }
    if (items.isEmpty) {
      showAppToast(context, '这条记录暂时无法播放', type: AppToastType.warning);
      return;
    }
    await ref
        .read(playerControllerProvider.notifier)
        .playQueue(
          items,
          startIndex: startById[shown[index].id] ?? 0,
          origin: '最近播放',
        );
  }

  static QueueItem? _queueItemFromHistory(PlaybackHistoryEntry entry) {
    final music = entry.music;
    if (music != null) return QueueItem.fromMusic(music);
    final path = entry.localPath?.trim();
    if (path == null || path.isEmpty) return null;
    return QueueItem.fromLocalFile(
      id: entry.id,
      title: entry.title,
      artist: entry.artist,
      album: entry.album,
      sourceLabel: entry.sourceLabel,
      path: path,
      coverUrl: entry.coverUrl,
    );
  }
}

class _RecentCard extends StatelessWidget {
  const _RecentCard({
    required this.entry,
    required this.coverUrl,
    required this.labelColor,
    required this.subColor,
    required this.onTap,
  });

  final PlaybackHistoryEntry entry;
  final String? coverUrl;
  final Color labelColor;
  final Color subColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fallback = Container(
      color: scheme.surfaceContainerHighest,
      child: Icon(
        Icons.music_note_rounded,
        size: 28,
        color: scheme.onSurfaceVariant,
      ),
    );
    final url = coverUrl?.trim();
    return SizedBox(
      width: 96,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: SizedBox.square(
                dimension: 96,
                child: url == null || url.isEmpty
                    ? fallback
                    : CachedNetworkImage(
                        imageUrl: url,
                        fit: BoxFit.cover,
                        memCacheWidth: 288,
                        memCacheHeight: 288,
                        placeholder: (_, _) => fallback,
                        errorWidget: (_, _, _) => fallback,
                      ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              entry.title.trim().isEmpty ? '未知歌曲' : entry.title.trim(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: labelColor,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              entry.artist.trim().isEmpty ? '未知歌手' : entry.artist.trim(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: subColor, fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }
}
