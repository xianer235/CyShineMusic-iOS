import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/models/enums.dart';
import '../../core/storage/favorite_store.dart';
import '../../core/ui/app_scrollbar.dart';
import '../../core/ui/app_toast.dart';
import '../../core/ui/car_display_layout.dart';
import '../../core/ui/empty_state.dart';
import '../../theme/app_motion.dart';
import '../shell/shell_bottom_area.dart';
import 'lx_playlist_import.dart';
import 'online_playlist_updater.dart';
import 'playlist_cover_resolver.dart';
import 'playlist_name_dialog.dart';
import 'playlist_models.dart';
import 'playlist_store.dart';
import 'widgets/playlist_artwork.dart';

class PlaylistManagementPage extends ConsumerStatefulWidget {
  const PlaylistManagementPage({super.key});

  @override
  ConsumerState<PlaylistManagementPage> createState() =>
      _PlaylistManagementPageState();
}

class _PlaylistManagementPageState
    extends ConsumerState<PlaylistManagementPage> {
  final ScrollController _scrollController = ScrollController();
  bool _importingLx = false;
  String? _lxImportProgress;
  final Set<String> _updatingPlaylistIds = <String>{};

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final playlists = ref.watch(localPlaylistsProvider);
    final favoriteCount = ref.watch(favoritesProvider).valueOrNull?.length ?? 0;
    return Scaffold(
      body: AppScrollbar(
        controller: _scrollController,
        child: CustomScrollView(
          controller: _scrollController,
          key: const PageStorageKey('playlists-manage-scroll'),
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
              sliver: SliverToBoxAdapter(
                child: Center(
                  child: ConstrainedBox(
                    constraints: CarDisplayLayout.contentConstraints(
                      context,
                      maxWidth: 760,
                    ),
                    child: _ManagementActions(
                      count: playlists.length,
                      favoriteCount: favoriteCount,
                      onCreate: () => _createPlaylist(context, ref),
                      onImport: () => context.go('/playlists/import'),
                      onImportLx: _importLxPlaylist,
                      importingLx: _importingLx,
                      lxImportProgress: _lxImportProgress,
                    ),
                  ),
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              sliver: SliverToBoxAdapter(
                child: Center(
                  child: ConstrainedBox(
                    constraints: CarDisplayLayout.contentConstraints(
                      context,
                      maxWidth: 760,
                    ),
                    child: _FavoritesEntryTile(count: favoriteCount),
                  ),
                ),
              ),
            ),
            if (playlists.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: _EmptyManagement(),
              )
            else
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  16,
                  10,
                  16,
                  ShellBottomArea.contentPadding(context, 116),
                ),
                sliver: SliverList.separated(
                  itemCount: playlists.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final playlist = playlists[index];
                    return Center(
                      child: ConstrainedBox(
                        constraints: CarDisplayLayout.contentConstraints(
                          context,
                          maxWidth: 760,
                        ),
                        child: _PlaylistManagementTile(
                          playlist: playlist,
                          onOpen: () => context.go(
                            _managementDetailLocation(playlist.id),
                          ),
                          onRename: () =>
                              _renamePlaylist(context, ref, playlist),
                          onUpdate: playlist.isOnlineImport
                              ? () => _updatePlaylist(playlist)
                              : null,
                          updating: _updatingPlaylistIds.contains(playlist.id),
                          onDelete: () =>
                              _deletePlaylist(context, ref, playlist),
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _createPlaylist(BuildContext context, WidgetRef ref) async {
    final name = await showPlaylistNameDialog(
      context,
      title: '新建歌单',
      actionLabel: '创建',
    );
    if (name == null || !context.mounted) return;
    try {
      final playlist = await ref
          .read(localPlaylistsProvider.notifier)
          .create(name);
      if (!context.mounted) return;
      showAppToast(
        context,
        '歌单“${playlist.name}”已创建',
        type: AppToastType.success,
      );
      context.go(_managementDetailLocation(playlist.id));
    } on PlaylistStoreException catch (error) {
      if (context.mounted) {
        showAppToast(context, error.message, type: AppToastType.warning);
      }
    }
  }

  Future<void> _importLxPlaylist() async {
    if (_importingLx) return;
    setState(() => _importingLx = true);
    try {
      final picked = await ref.read(lxPlaylistFilePickerProvider)();
      if (picked == null || !mounted) return;

      final document = parseLxPlaylistFile(picked.bytes, fileName: picked.name);
      final coverResolution = await resolveLxPlaylistCovers(
        document.playlists,
        ref.read(playlistCoverResolverProvider),
        onProgress: (completed, total) {
          if (!mounted) return;
          setState(() => _lxImportProgress = '封面 $completed/$total');
        },
      );
      if (!mounted) return;
      final imported = await ref
          .read(localPlaylistsProvider.notifier)
          .importLxPlaylists(coverResolution.playlists);
      if (!mounted) return;

      final trackCount = imported.fold<int>(
        0,
        (total, playlist) => total + playlist.tracks.length,
      );
      final skipped = document.skippedTrackCount;
      final message = imported.length == 1
          ? '已导入“${imported.single.name}”，共 $trackCount 首'
          : '已导入 ${imported.length} 个洛雪歌单，共 $trackCount 首';
      final coverMessage = coverResolution.resolvedCount > 0
          ? '，补全 ${coverResolution.resolvedCount} 张封面'
          : '';
      final skippedParts = <String>[
        if (document.skippedPlaylistCount > 0)
          '${document.skippedPlaylistCount} 个无效歌单',
        if (skipped > 0) '$skipped 首无效或不支持的歌曲',
      ];
      showAppToast(
        context,
        skippedParts.isEmpty
            ? '$message$coverMessage'
            : '$message$coverMessage，跳过 ${skippedParts.join('、')}',
        type: AppToastType.success,
      );
    } on LxPlaylistImportException catch (error) {
      if (mounted) {
        showAppToast(context, error.message, type: AppToastType.warning);
      }
    } catch (_) {
      if (mounted) {
        showAppToast(context, '读取洛雪歌单文件失败', type: AppToastType.error);
      }
    } finally {
      if (mounted) {
        setState(() {
          _importingLx = false;
          _lxImportProgress = null;
        });
      }
    }
  }

  Future<void> _renamePlaylist(
    BuildContext context,
    WidgetRef ref,
    LocalPlaylist playlist,
  ) async {
    final name = await showPlaylistNameDialog(
      context,
      title: '重命名歌单',
      actionLabel: '保存',
      initialValue: playlist.name,
    );
    if (name == null || !context.mounted) return;
    try {
      await ref.read(localPlaylistsProvider.notifier).rename(playlist.id, name);
      if (context.mounted) {
        showAppToast(context, '歌单名称已更新', type: AppToastType.success);
      }
    } on PlaylistStoreException catch (error) {
      if (context.mounted) {
        showAppToast(context, error.message, type: AppToastType.warning);
      }
    }
  }

  Future<void> _updatePlaylist(LocalPlaylist playlist) async {
    if (_updatingPlaylistIds.contains(playlist.id)) return;
    setState(() => _updatingPlaylistIds.add(playlist.id));
    try {
      final result = await ref
          .read(onlinePlaylistUpdaterProvider)
          .update(
            playlist: playlist,
            store: ref.read(localPlaylistsProvider.notifier),
          );
      if (!mounted) return;
      showAppToast(
        context,
        onlinePlaylistUpdateMessage(result),
        type: AppToastType.success,
      );
    } catch (error) {
      if (!mounted) return;
      showAppToast(context, '更新歌单失败：$error', type: AppToastType.error);
    } finally {
      if (mounted) setState(() => _updatingPlaylistIds.remove(playlist.id));
    }
  }

  Future<void> _deletePlaylist(
    BuildContext context,
    WidgetRef ref,
    LocalPlaylist playlist,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.delete_outline_rounded),
        title: const Text('删除这个歌单？'),
        content: Text('“${playlist.name}”会被删除，本地音乐文件和下载记录不会受到影响。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    await ref.read(localPlaylistsProvider.notifier).delete(playlist.id);
    if (context.mounted) {
      showAppToast(context, '歌单已删除', type: AppToastType.success);
    }
  }
}

class _ManagementActions extends StatelessWidget {
  const _ManagementActions({
    required this.count,
    required this.favoriteCount,
    required this.onCreate,
    required this.onImport,
    required this.onImportLx,
    required this.importingLx,
    required this.lxImportProgress,
  });

  final int count;
  final int favoriteCount;
  final VoidCallback onCreate;
  final VoidCallback onImport;
  final VoidCallback onImportLx;
  final bool importingLx;
  final String? lxImportProgress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.22),
        ),
      ),
      child: Row(
        children: [
          Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(16),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.queue_music_rounded,
                  color: scheme.onPrimaryContainer,
                ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '歌单',
                      style: TextStyle(
                        color: scheme.onSurface,
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      importingLx
                          ? (lxImportProgress ?? '正在导入洛雪歌单')
                          : favoriteCount > 0
                          ? '$count 个歌单 · 收藏 $favoriteCount 首'
                          : '$count 个歌单',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
          _CreateMenuButton(
            onCreate: onCreate,
            onImport: onImport,
            onImportLx: onImportLx,
            importingLx: importingLx,
            lxImportProgress: lxImportProgress,
          ),
        ],
      ),
    );
  }
}

enum _CreateMenuAction { create, importOnline, importLx }

/// 歌单页右上角的「+」。新建、在线导入、洛雪导入收进一个菜单，
/// 首屏不再被三个平铺按钮占掉。
class _CreateMenuButton extends StatelessWidget {
  const _CreateMenuButton({
    required this.onCreate,
    required this.onImport,
    required this.onImportLx,
    required this.importingLx,
    required this.lxImportProgress,
  });

  final VoidCallback onCreate;
  final VoidCallback onImport;
  final VoidCallback onImportLx;
  final bool importingLx;
  final String? lxImportProgress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopupMenuButton<_CreateMenuAction>(
      tooltip: '新建歌单',
      onSelected: (action) {
        switch (action) {
          case _CreateMenuAction.create:
            onCreate();
          case _CreateMenuAction.importOnline:
            onImport();
          case _CreateMenuAction.importLx:
            onImportLx();
        }
      },
      itemBuilder: (_) => [
        const PopupMenuItem(
          value: _CreateMenuAction.create,
          child: ListTile(
            leading: Icon(Icons.add_rounded),
            title: Text('新建歌单'),
            contentPadding: EdgeInsets.zero,
          ),
        ),
        const PopupMenuItem(
          value: _CreateMenuAction.importOnline,
          child: ListTile(
            leading: Icon(Icons.cloud_download_outlined),
            title: Text('导入在线歌单'),
            contentPadding: EdgeInsets.zero,
          ),
        ),
        PopupMenuItem(
          value: _CreateMenuAction.importLx,
          enabled: !importingLx,
          child: ListTile(
            leading: importingLx
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.2),
                  )
                : const Icon(Icons.upload_file_rounded),
            title: Text(importingLx ? lxImportProgress ?? '正在导入' : '导入洛雪歌单'),
            contentPadding: EdgeInsets.zero,
          ),
        ),
      ],
      child: Container(
        width: 40,
        height: 40,
        margin: const EdgeInsets.only(right: 8),
        decoration: BoxDecoration(
          color: scheme.primaryContainer,
          shape: BoxShape.circle,
        ),
        alignment: Alignment.center,
        child: Icon(Icons.add_rounded, color: scheme.onPrimaryContainer),
      ),
    );
  }
}

/// 收藏固定为歌单栏第一项：它本来就是「一组歌」，只是不能改名、不能删除。
class _FavoritesEntryTile extends StatelessWidget {
  const _FavoritesEntryTile({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.22),
        ),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => context.go('/favorites'),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 14, 10),
            child: Row(
              children: [
                Container(
                  width: 58,
                  height: 58,
                  decoration: BoxDecoration(
                    color: scheme.tertiaryContainer,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.favorite_rounded,
                    color: scheme.onTertiaryContainer,
                    size: 26,
                  ),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '我的收藏',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: scheme.onSurface,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        count > 0 ? '$count 首歌曲 · 固定' : '固定 · 不能删除',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  color: scheme.onSurfaceVariant,
                  size: 20,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String _managementDetailLocation(String playlistId) {
  return Uri(
    path: '/playlists/$playlistId',
    queryParameters: const {'from': 'manage'},
  ).toString();
}

enum _PlaylistMenuAction { update, rename, delete }

class _PlaylistManagementTile extends StatelessWidget {
  const _PlaylistManagementTile({
    required this.playlist,
    required this.onOpen,
    required this.onRename,
    required this.onUpdate,
    required this.updating,
    required this.onDelete,
  });

  final LocalPlaylist playlist;
  final VoidCallback onOpen;
  final VoidCallback onRename;
  final VoidCallback? onUpdate;
  final bool updating;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final importedSource = MusicSource.fromCode(
      playlist.originSourceCode ?? '',
    );
    return AnimatedContainer(
      duration: AppMotion.short,
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.22),
        ),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onOpen,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 4, 10),
            child: Row(
              children: [
                _PlaylistCover(playlist: playlist),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        playlist.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: scheme.onSurface,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        playlist.isOnlineImport
                            ? '${importedSource.label}导入 · ${playlist.tracks.length} 首'
                            : '${playlist.tracks.length} 首歌曲',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<_PlaylistMenuAction>(
                  tooltip: '歌单选项',
                  onSelected: (action) {
                    switch (action) {
                      case _PlaylistMenuAction.update:
                        onUpdate?.call();
                      case _PlaylistMenuAction.rename:
                        onRename();
                      case _PlaylistMenuAction.delete:
                        onDelete();
                    }
                  },
                  itemBuilder: (_) => [
                    if (onUpdate != null)
                      PopupMenuItem(
                        value: _PlaylistMenuAction.update,
                        enabled: !updating,
                        child: ListTile(
                          leading: updating
                              ? const SizedBox.square(
                                  dimension: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                  ),
                                )
                              : const Icon(Icons.refresh_rounded),
                          title: Text(updating ? '正在更新' : '更新歌单'),
                          contentPadding: EdgeInsets.zero,
                        ),
                      ),
                    const PopupMenuItem(
                      value: _PlaylistMenuAction.rename,
                      child: ListTile(
                        leading: Icon(Icons.edit_outlined),
                        title: Text('重命名'),
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                    const PopupMenuItem(
                      value: _PlaylistMenuAction.delete,
                      child: ListTile(
                        leading: Icon(Icons.delete_outline_rounded),
                        title: Text('删除'),
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  ],
                  icon: const Icon(Icons.more_vert_rounded),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PlaylistCover extends StatelessWidget {
  const _PlaylistCover({required this.playlist});

  final LocalPlaylist playlist;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final placeholder = Container(
      width: 58,
      height: 58,
      color: scheme.secondaryContainer,
      alignment: Alignment.center,
      child: Icon(
        playlist.isOnlineImport
            ? Icons.cloud_done_outlined
            : Icons.music_note_rounded,
        color: scheme.onSecondaryContainer,
        size: 25,
      ),
    );
    return PlaylistCover(
      playlist: playlist,
      size: 58,
      radius: 16,
      placeholder: placeholder,
    );
  }
}

class _EmptyManagement extends StatelessWidget {
  const _EmptyManagement();

  @override
  Widget build(BuildContext context) {
    return AppEmptyState(
      icon: Icons.playlist_add_rounded,
      title: '从第一个歌单开始',
      message: '新建空歌单，或从酷我、酷狗、QQ、网易云和咪咕导入公开歌单。',
      bottomInset: ShellBottomArea.contentPadding(context, 108),
    );
  }
}

