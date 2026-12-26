import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/gateway/gateway_client.dart';
import '../../../core/gateway/gateway_cover.dart';
import '../../../core/gateway/gateway_identity.dart';
import '../../../core/gateway/gateway_models.dart';
import '../../../core/gateway/gateway_track_mapper.dart';
import '../../../core/ui/app_toast.dart';
import '../../downloads/download_history_store.dart';
import '../../gateway/gateway_widgets.dart';
import '../../player/player_controller.dart';
import '../../player/queue_item.dart';
import '../../shell/shell_navigation.dart';

/// 首页「新入库」：网关曲库里按文件修改时间最新的十首。
///
/// 存在意义是给「存到 NAS」一个回声 —— 歌存进去以后，在 App 里能立刻
/// 看到自己刚存的歌，而不是只能去曲库手动翻。
///
/// 数据依赖网关（`sort=recent`），未配置网关时整块隐藏。存歌完成会让
/// 下载历史变化，这里顺带 watch 一下，不用手动刷新也能看到新歌。
final newLibraryTracksProvider = FutureProvider.autoDispose<List<NasTrack>>((
  ref,
) async {
  final client = ref.watch(gatewayClientProvider);
  if (client == null) return const <NasTrack>[];
  // 「新入库」读的是服务器库列表，需要「看服务器库」能力。
  if (!ref.gatewayCan(GatewayCapability.libraryRead)) {
    return const <NasTrack>[];
  }
  // 存歌入队/完成会改写下载历史，借它当「曲库可能变了」的信号。
  ref.watch(downloadHistoryProvider);
  final page = await client.libraryTracks(limit: 10, sort: 'recent');
  return page.tracks.take(10).toList(growable: false);
});

class NewLibraryStrip extends ConsumerWidget {
  const NewLibraryStrip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(newLibraryTracksProvider);
    final tracks = async.valueOrNull;
    if (tracks == null || tracks.isEmpty) return const SizedBox.shrink();

    final client = ref.watch(gatewayClientProvider);
    final scheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 0, 2, 10),
          child: Row(
            children: [
              Text(
                '新入库',
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(width: 8),
              Text(
                '刚存进服务器库的 ${tracks.length} 首',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              TextButton(
                onPressed: () => context.go('/nas'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: const Text('全部'),
              ),
            ],
          ),
        ),
        SizedBox(
          // 封面 118（1:1）+ 两行标题 + 副标题，长标题换行也不会撑爆。
          height: gatewayCollectionTileHeight(context, 118),
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 2),
            itemCount: tracks.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final track = tracks[index];
              return SizedBox(
                width: 118,
                child: GatewayCollectionCard(
                  name: track.title.trim().isEmpty ? '未知歌曲' : track.title,
                  coverUrl: signedCoverUrl(client, track.coverPath),
                  coverHeaders: client?.imageHeaders,
                  subtitle: track.displayArtist,
                  onTap: () => _play(context, ref, tracks, index),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Future<void> _play(
    BuildContext context,
    WidgetRef ref,
    List<NasTrack> tracks,
    int index,
  ) async {
    final items = <QueueItem>[];
    int? startIndex;
    for (var i = 0; i < tracks.length; i++) {
      final item = QueueItem.fromMusic(nasTrackToMusicInfo(tracks[i]));
      if (item == null) continue;
      if (i == index) startIndex = items.length;
      items.add(item);
    }
    if (startIndex == null || items.isEmpty) {
      showAppToast(context, '这首歌暂时无法播放', type: AppToastType.warning);
      return;
    }
    openPlayer(context, returnLocation: '/discover');
    try {
      await ref
          .read(playerControllerProvider.notifier)
          .playQueue(items, startIndex: startIndex, origin: '服务器库 · 新入库');
    } on Object catch (error) {
      if (context.mounted) {
        showAppToast(context, '$error', type: AppToastType.error);
      }
    }
  }
}
