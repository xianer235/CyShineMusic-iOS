import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_slidable/flutter_slidable.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_cover.dart';
import '../../core/storage/favorite_store.dart';
import '../../core/ui/app_scrollbar.dart';
import '../../core/ui/app_toast.dart';
import '../downloads/track_download_target_sheet.dart';
import '../player/player_controller.dart';
import '../player/queue_item.dart';
import '../playlists/playlist_browser_sheet.dart';
import '../playlists/playlist_store.dart';
import '../shell/shell_bottom_area.dart';
import '../songs/widgets/song_actions_sheet.dart';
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

  /// 多选：长按任意一行进入，之后点行是勾选而不是播放。
  /// 收藏是「一组歌」，批量加队列 / 加歌单是这里最常见的动作。
  bool _selectionMode = false;
  final Set<String> _selected = <String>{};
  bool _busy = false;

  List<FavoriteTrack> get tracks => widget.tracks;

  void _enterSelection(String id) {
    if (_selectionMode) return;
    setState(() {
      _selectionMode = true;
      _selected
        ..clear()
        ..add(id);
    });
  }

  void _toggleSelection(String id) {
    if (_busy) return;
    setState(() {
      if (!_selected.remove(id)) _selected.add(id);
      if (_selected.isEmpty) _selectionMode = false;
    });
  }

  void _exitSelection() {
    if (!_selectionMode && _selected.isEmpty) return;
    setState(() {
      _selectionMode = false;
      _selected.clear();
      _busy = false;
    });
  }

  List<FavoriteTrack> get _selectedTracks => [
    for (final track in tracks)
      if (_selected.contains(track.id)) track,
  ];

  Future<void> _enqueueSelected() async {
    final items = [
      for (final track in _selectedTracks) ?queueItemFromFavorite(track),
    ];
    if (items.isEmpty) {
      showAppToast(context, '选中的收藏都缺少可播放信息', type: AppToastType.warning);
      return;
    }
    final player = ref.read(playerControllerProvider.notifier);
    for (final item in items) {
      await player.enqueueLastItem(item);
    }
    if (!mounted) return;
    showAppToast(context, '已加入播放队列 ${items.length} 首', type: AppToastType.success);
    _exitSelection();
  }

  Future<void> _addSelectedToPlaylist() async {
    final destination = await showPlaylistBrowserSheet(
      context,
      mode: PlaylistBrowserMode.addSongs,
    );
    if (!mounted || destination == null) return;
    const prefix = '/playlists/';
    if (!destination.startsWith(prefix)) return;
    final playlistId = destination.substring(prefix.length);
    final store = ref.read(localPlaylistsProvider.notifier);
    final target = store.byId(playlistId);
    if (target == null) {
      showAppToast(context, '歌单不存在或已被删除', type: AppToastType.warning);
      return;
    }
    setState(() => _busy = true);
    var added = 0;
    var skipped = 0;
    try {
      for (final track in _selectedTracks) {
        final music = track.music;
        if (music == null) {
          skipped++;
          continue;
        }
        final count = await store.addMusic(playlistId, music);
        if (count > 0) {
          added++;
        } else {
          skipped++;
        }
      }
      if (!mounted) return;
      showAppToast(
        context,
        skipped == 0
            ? '已添加到「${target.name}」$added 首'
            : '已添加 $added 首，$skipped 首已在歌单或缺少信息',
        type: added > 0 ? AppToastType.success : AppToastType.info,
      );
      _exitSelection();
    } catch (error) {
      if (!mounted) return;
      showAppToast(context, '添加到歌单失败：$error', type: AppToastType.error);
      setState(() => _busy = false);
    }
  }

  Future<void> _removeSelected() async {
    setState(() => _busy = true);
    final notifier = ref.read(favoritesProvider.notifier);
    for (final track in _selectedTracks) {
      await notifier.toggle(track);
    }
    if (!mounted) return;
    showAppToast(context, '已取消收藏 ${_selected.length} 首', type: AppToastType.success);
    _exitSelection();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final client = ref.watch(gatewayClientProvider);
    final list = AppScrollbar(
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
          ShellBottomArea.contentPadding(context, _selectionMode ? 190 : 116),
        ),
        itemCount: tracks.length,
        separatorBuilder: (_, _) => const SizedBox(height: 2),
        itemBuilder: (context, index) {
          final track = tracks[index];
          if (_selectionMode) {
            return _SelectableFavoriteTile(
              track: track,
              coverUrl:
                  signedCoverUrl(client, track.coverUrl) ?? track.coverUrl,
              selected: _selected.contains(track.id),
              onTap: () => _toggleSelection(track.id),
            );
          }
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
              onLongPress: () => _enterSelection(track.id),
              onMore: () => unawaited(_showActions(track, index)),
            ),
          );
        },
      ),
    );
    if (!_selectionMode) return list;
    return Stack(
      children: [
        list,
        Positioned(
          left: 12,
          right: 12,
          bottom: ShellBottomArea.contentPadding(context, 78),
          child: _BatchBar(
            count: _selected.length,
            busy: _busy,
            onCancel: _exitSelection,
            onEnqueue: () => unawaited(_enqueueSelected()),
            onAddToPlaylist: () => unawaited(_addSelectedToPlaylist()),
            onRemove: () => unawaited(_removeSelected()),
          ),
        ),
      ],
    );
  }

  /// 单曲的完整操作菜单，与在线 / 本机曲目同一套。
  Future<void> _showActions(FavoriteTrack track, int index) async {
    final player = ref.read(playerControllerProvider.notifier);
    await showSongActionsSheet(
      context,
      title: track.title.trim().isEmpty ? '未知歌曲' : track.title,
      subtitle: [
        track.artist.trim().isEmpty ? '未知歌手' : track.artist.trim(),
        if (track.album.trim().isNotEmpty) track.album.trim(),
      ].join(' · '),
      playlistMode: false,
      favorited: true,
      onPlay: () => unawaited(_playFrom(context, ref, index)),
      onAddNext: () {
        final item = queueItemFromFavorite(track);
        if (item == null) return;
        player.enqueueNextItem(item);
        showAppToast(context, '已添加到下一首播放', type: AppToastType.success);
      },
      onAddToQueue: () {
        final item = queueItemFromFavorite(track);
        if (item == null) return;
        unawaited(player.enqueueLastItem(item));
        showAppToast(context, '已加入播放队列', type: AppToastType.success);
      },
      onFavorite: () => unawaited(
        ref.read(favoritesProvider.notifier).toggle(track),
      ),
      // 收藏里也要能直接下载到手机：有网关且身份能写库时弹「服务器库 /
      // 手机」二选一，游客或只读时直接进手机音质选择。
      onDownloadToPhone: track.music == null
          ? null
          : () => unawaited(
              showTrackDownloadTargetSheet(context, ref, track.music!),
            ),
      onSelectMultiple: () => _enterSelection(track.id),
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
    this.onLongPress,
    this.onMore,
  });

  final FavoriteTrack track;
  final String? coverUrl;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onMore;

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
        onLongPress: onLongPress,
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
              if (onMore != null)
                IconButton(
                  tooltip: '更多操作',
                  onPressed: onMore,
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.more_horiz_rounded, size: 20),
                ),
              FavoriteIconButton(track: track),
            ],
          ),
        ),
      ),
    );
  }
}

/// 多选态的一行：左边勾选框，点行是勾选。
class _SelectableFavoriteTile extends StatelessWidget {
  const _SelectableFavoriteTile({
    required this.track,
    required this.coverUrl,
    required this.selected,
    required this.onTap,
  });

  final FavoriteTrack track;
  final String? coverUrl;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: selected
          ? scheme.primaryContainer.withValues(alpha: 0.35)
          : Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(6, 6, 10, 6),
          child: Row(
            children: [
              Icon(
                selected
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: 22,
                color: selected ? scheme.primary : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 10),
              _FavoriteCover(url: coverUrl),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  track.title.trim().isEmpty ? '未知歌曲' : track.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: scheme.onSurface,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 多选态的底部操作条：加队列 / 加歌单 / 取消收藏。
class _BatchBar extends StatelessWidget {
  const _BatchBar({
    required this.count,
    required this.busy,
    required this.onCancel,
    required this.onEnqueue,
    required this.onAddToPlaylist,
    required this.onRemove,
  });

  final int count;
  final bool busy;
  final VoidCallback onCancel;
  final VoidCallback onEnqueue;
  final VoidCallback onAddToPlaylist;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHigh,
      elevation: 6,
      borderRadius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
        child: Row(
          children: [
            IconButton(
              tooltip: '退出多选',
              onPressed: busy ? null : onCancel,
              icon: const Icon(Icons.close_rounded),
            ),
            Text(
              '已选 $count 首',
              style: TextStyle(
                color: scheme.onSurface,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            const Spacer(),
            _BatchAction(
              icon: Icons.queue_music_rounded,
              label: '加队列',
              onTap: busy || count == 0 ? null : onEnqueue,
            ),
            _BatchAction(
              icon: Icons.playlist_add_rounded,
              label: '加歌单',
              onTap: busy || count == 0 ? null : onAddToPlaylist,
            ),
            _BatchAction(
              icon: Icons.heart_broken_outlined,
              label: '取消收藏',
              onTap: busy || count == 0 ? null : onRemove,
            ),
          ],
        ),
      ),
    );
  }
}

class _BatchAction extends StatelessWidget {
  const _BatchAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 21, color: scheme.onSurface),
            const SizedBox(height: 3),
            Text(
              label,
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
            ),
          ],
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
