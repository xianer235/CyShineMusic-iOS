import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_slidable/flutter_slidable.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_cover.dart';
import '../../core/storage/favorite_store.dart';
import '../../core/ui/app_scrollbar.dart';
import '../../core/ui/app_toast.dart';
import '../player/player_controller.dart';
import '../player/queue_item.dart';
import '../shell/shell_bottom_area.dart';
import 'favorite_adapters.dart';
import 'favorite_button.dart';

/// 「我的收藏」。
///
/// 收藏是纯本地数据，不依赖上游账号：上游接口变不变都不影响这里。
/// 播放时把整页收藏塞进队列，和歌单/榜单的操作保持一致，
/// 这样从收藏里点一首，下一首还能接着放。
class FavoritesPage extends ConsumerWidget {
  const FavoritesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final favorites = ref.watch(favoritesProvider);
    return Scaffold(
      body: favorites.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => _FavoritesMessage(
          icon: Icons.error_outline_rounded,
          title: '收藏读取失败',
          message: '$error',
        ),
        data: (tracks) => tracks.isEmpty
            ? const _FavoritesMessage(
                icon: Icons.favorite_border_rounded,
                title: '还没有收藏',
                message: '在搜索、探索或播放页点一下红心，收藏的歌会出现在这里。',
              )
            : _FavoritesList(tracks: tracks),
      ),
    );
  }
}

class _FavoritesList extends ConsumerStatefulWidget {
  const _FavoritesList({required this.tracks});

  final List<FavoriteTrack> tracks;

  @override
  ConsumerState<_FavoritesList> createState() => _FavoritesListState();
}

class _FavoritesListState extends ConsumerState<_FavoritesList> {
  final ScrollController _scrollController = ScrollController();

  List<FavoriteTrack> get tracks => widget.tracks;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final client = ref.watch(gatewayClientProvider);
    return AppScrollbar(
      controller: _scrollController,
      child: ListView.separated(
        controller: _scrollController,
        key: const PageStorageKey('favorites-list'),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        padding: EdgeInsets.fromLTRB(
          12,
          4,
          12,
          ShellBottomArea.contentPadding(context, 116),
        ),
        itemCount: tracks.length,
        separatorBuilder: (_, _) => const SizedBox(height: 2),
        itemBuilder: (context, index) {
          final track = tracks[index];
          return Slidable(
            key: ValueKey('favorite-${track.id}'),
            endActionPane: ActionPane(
              motion: const DrawerMotion(),
              extentRatio: 0.25,
              children: [
                SlidableAction(
                  onPressed: (_) => ref
                      .read(favoritesProvider.notifier)
                      .toggle(track),
                  backgroundColor: Theme.of(context).colorScheme.errorContainer,
                  foregroundColor: Theme.of(
                    context,
                  ).colorScheme.onErrorContainer,
                  icon: Icons.heart_broken_outlined,
                  label: '取消收藏',
                ),
              ],
            ),
            child: _FavoriteTile(
              track: track,
              coverUrl:
                  signedCoverUrl(client, track.coverUrl) ?? track.coverUrl,
              onTap: () => _playFrom(context, ref, index),
            ),
          );
        },
      ),
    );
  }

  /// 点击某一首时把整页收藏变成队列，再定位到这一首。
  ///
  /// 不能只播单曲：用户从收藏点第一首，期望的是顺着往下听。
  Future<void> _playFrom(BuildContext context, WidgetRef ref, int index) async {
    final items = <QueueItem>[];
    final startById = <String, int>{};
    for (final track in tracks) {
      final item = queueItemFromFavorite(track);
      if (item == null) continue;
      startById[track.id] = items.length;
      items.add(item);
    }
    if (items.isEmpty) {
      showAppToast(context, '这些收藏暂时都无法播放', type: AppToastType.error);
      return;
    }
    final start = startById[tracks[index].id] ?? 0;
    await ref
        .read(playerControllerProvider.notifier)
        .playQueue(items, startIndex: start, origin: '收藏');
  }
}

class _FavoriteTile extends StatelessWidget {
  const _FavoriteTile({
    required this.track,
    required this.coverUrl,
    required this.onTap,
  });

  final FavoriteTrack track;
  final String? coverUrl;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final subtitle = [
      track.artist.trim().isEmpty ? '未知歌手' : track.artist.trim(),
      if (track.album.trim().isNotEmpty) track.album.trim(),
    ].join(' · ');

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Row(
            children: [
              _FavoriteCover(url: coverUrl),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      track.title.trim().isEmpty ? '未知歌曲' : track.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: scheme.onSurface,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              FavoriteIconButton(track: track),
            ],
          ),
        ),
      ),
    );
  }
}

class _FavoriteCover extends StatelessWidget {
  const _FavoriteCover({required this.url});

  final String? url;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fallback = Container(
      color: scheme.surfaceContainerHighest,
      child: Icon(
        Icons.music_note_rounded,
        size: 20,
        color: scheme.onSurfaceVariant,
      ),
    );
    final target = url?.trim();
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: SizedBox.square(
        dimension: 44,
        child: target == null || target.isEmpty
            ? fallback
            : CachedNetworkImage(
                imageUrl: target,
                fit: BoxFit.cover,
                memCacheWidth: 132,
                memCacheHeight: 132,
                placeholder: (_, _) => fallback,
                errorWidget: (_, _, _) => fallback,
              ),
      ),
    );
  }
}

class _FavoritesMessage extends StatelessWidget {
  const _FavoritesMessage({
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(
              title,
              style: TextStyle(
                color: scheme.onSurface,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: scheme.onSurfaceVariant,
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
