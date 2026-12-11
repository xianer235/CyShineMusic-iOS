import 'package:flutter/material.dart';

enum _SongAction {
  play,
  addNext,
  addToQueue,
  addToPlaylist,
  favorite,
  saveToServer,
  downloadToPhone,
  selectMultiple,
  remove,
}

/// 曲目操作面板。所有曲目行（本机 / 服务器库 / 离线 / 收藏 / 在线歌单）
/// 共用这一套动作，长按出来的东西在各处一致。
///
/// 布局按 iOS 操作面板的层次：
///   1. 顶部身份区：一眼确认「我点的是哪首歌」；
///   2. 主操作：「立即播放」是唯一的主按钮；
///   3. 次操作：两列卡片，图标 + 标题 + 一行说明；
///   4. 危险操作：分隔线以下、红色；
///   5. 取消：单独一行。
///
/// 在线曲目多出「收藏 / 存到服务器库 / 下载到手机」三项，本地曲目多出
/// 「删除」。不传的回调对应的项直接不渲染，调用方不必传占位函数。
/// [playlistMode] 为真表示这首歌本来就在歌单里：此时不出现「添加到歌单」，
/// 底部危险项也变成「从歌单移除」。
Future<void> showSongActionsSheet(
  BuildContext context, {
  required String title,
  required String subtitle,
  required bool playlistMode,
  required VoidCallback onPlay,
  required VoidCallback onAddNext,
  required VoidCallback onAddToQueue,
  VoidCallback? onAddToPlaylist,
  VoidCallback? onRemove,
  VoidCallback? onFavorite,
  bool favorited = false,
  VoidCallback? onSaveToServer,
  bool savingToServer = false,
  VoidCallback? onDownloadToPhone,
  bool downloadedToPhone = false,
  VoidCallback? onSelectMultiple,
  String? removeLabel,
  String? removeHint,
}) async {
  final scheme = Theme.of(context).colorScheme;
  final action = await showModalBottomSheet<_SongAction>(
    context: context,
    useRootNavigator: true,
    useSafeArea: true,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 560),
    barrierColor: scheme.scrim.withValues(alpha: 0.36),
    builder: (_) => _SongActionsSheet(
      title: title,
      subtitle: subtitle,
      playlistMode: playlistMode,
      onAddToPlaylist: onAddToPlaylist,
      onRemove: onRemove,
      onFavorite: onFavorite,
      favorited: favorited,
      onSaveToServer: onSaveToServer,
      savingToServer: savingToServer,
      onDownloadToPhone: onDownloadToPhone,
      downloadedToPhone: downloadedToPhone,
      onSelectMultiple: onSelectMultiple,
      removeLabel: removeLabel,
      removeHint: removeHint,
    ),
  );
  if (action == null || !context.mounted) return;
  switch (action) {
    case _SongAction.play:
      onPlay();
    case _SongAction.addNext:
      onAddNext();
    case _SongAction.addToQueue:
      onAddToQueue();
    case _SongAction.addToPlaylist:
      onAddToPlaylist?.call();
    case _SongAction.favorite:
      onFavorite?.call();
    case _SongAction.saveToServer:
      onSaveToServer?.call();
    case _SongAction.downloadToPhone:
      onDownloadToPhone?.call();
    case _SongAction.selectMultiple:
      onSelectMultiple?.call();
    case _SongAction.remove:
      onRemove?.call();
  }
}

class _SongActionsSheet extends StatelessWidget {
  const _SongActionsSheet({
    required this.title,
    required this.subtitle,
    required this.playlistMode,
    required this.onAddToPlaylist,
    required this.onRemove,
    required this.onFavorite,
    required this.favorited,
    required this.onSaveToServer,
    required this.savingToServer,
    required this.onDownloadToPhone,
    required this.downloadedToPhone,
    required this.onSelectMultiple,
    required this.removeLabel,
    required this.removeHint,
  });

  final String title;
  final String subtitle;
  final bool playlistMode;
  final VoidCallback? onAddToPlaylist;
  final VoidCallback? onRemove;
  final VoidCallback? onFavorite;
  final bool favorited;
  final VoidCallback? onSaveToServer;
  final bool savingToServer;
  final VoidCallback? onDownloadToPhone;

  /// 手机上已经有这份文件：图标变实心、文案说明「点一下重下」，
  /// 不再暗示「点了就开始下载」。
  final bool downloadedToPhone;
  final VoidCallback? onSelectMultiple;

  /// 危险操作的文案覆盖。默认按 [playlistMode] 二选一；
  /// 服务器库那种「删的是服务器磁盘上的文件」需要写明后果，由调用方传入。
  final String? removeLabel;
  final String? removeHint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    void close(_SongAction action) => Navigator.of(context).pop(action);

    final secondary = <Widget>[
      _ActionCard(
        key: const ValueKey('song-action-add-next'),
        icon: Icons.playlist_play_rounded,
        title: '下一首播放',
        subtitle: '紧跟当前曲',
        onTap: () => close(_SongAction.addNext),
      ),
      _ActionCard(
        key: const ValueKey('song-action-add-to-queue'),
        icon: Icons.queue_music_rounded,
        title: '加入播放队列',
        subtitle: '接在队尾',
        onTap: () => close(_SongAction.addToQueue),
      ),
      if (onFavorite != null)
        _ActionCard(
          key: const ValueKey('song-action-favorite'),
          icon: favorited
              ? Icons.favorite_rounded
              : Icons.favorite_border_rounded,
          title: favorited ? '取消收藏' : '收藏',
          subtitle: favorited ? '从我的收藏移除' : '收进我的收藏',
          highlight: favorited,
          onTap: () => close(_SongAction.favorite),
        ),
      // 歌单视图里不出现「添加到歌单」：那首歌已经在某个歌单里了，
      // 同一处再给一个「加歌单」只会让人以为要把它挪走。整个 App
      // （列表左滑、批量条）都按这条约定走。
      if (!playlistMode && onAddToPlaylist != null)
        _ActionCard(
          key: const ValueKey('song-action-add-to-playlist'),
          icon: Icons.library_add_rounded,
          title: '添加到歌单',
          subtitle: '选一个歌单',
          onTap: () => close(_SongAction.addToPlaylist),
        ),
      if (onSaveToServer != null)
        _ActionCard(
          key: const ValueKey('song-action-save-to-server'),
          icon: savingToServer
              ? Icons.downloading_rounded
              : Icons.cloud_upload_outlined,
          title: savingToServer ? '正在加入队列' : '存到服务器库',
          subtitle: '由网关下载到服务器',
          onTap: () => close(_SongAction.saveToServer),
        ),
      if (onDownloadToPhone != null)
        _ActionCard(
          key: const ValueKey('song-action-download-to-phone'),
          icon: downloadedToPhone
              ? Icons.offline_pin_rounded
              : Icons.download_for_offline_outlined,
          title: downloadedToPhone ? '已下载到手机' : '下载到手机',
          subtitle: downloadedToPhone ? '点一下重新下载' : '离线也能听',
          onTap: () => close(_SongAction.downloadToPhone),
        ),
    ];

    return SafeArea(
      key: const ValueKey('song-actions-sheet'),
      top: false,
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SongIdentity(title: title, subtitle: subtitle),
              const SizedBox(height: 20),
              SizedBox(
                height: 52,
                child: FilledButton.icon(
                  key: const ValueKey('song-action-play'),
                  onPressed: () => close(_SongAction.play),
                  icon: const Icon(Icons.play_arrow_rounded, size: 24),
                  label: const Text('立即播放'),
                  style: FilledButton.styleFrom(
                    shape: const StadiumBorder(),
                    textStyle: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              for (var index = 0; index < secondary.length; index += 2) ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: secondary[index]),
                    const SizedBox(width: 12),
                    Expanded(
                      child: index + 1 < secondary.length
                          ? secondary[index + 1]
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              if (onSelectMultiple != null)
                _ActionCard(
                  key: const ValueKey('song-action-select-multiple'),
                  icon: Icons.checklist_rounded,
                  title: '多选',
                  subtitle: '批量收藏 / 入库 / 下载',
                  onTap: () => close(_SongAction.selectMultiple),
                ),
              if (onRemove != null) ...[
                const SizedBox(height: 4),
                Divider(height: 1, color: scheme.outlineVariant),
                const SizedBox(height: 4),
                ListTile(
                  key: const ValueKey('song-action-remove'),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                  minTileHeight: 60,
                  leading: Icon(
                    playlistMode
                        ? Icons.playlist_remove_rounded
                        : Icons.delete_outline_rounded,
                    color: scheme.error,
                  ),
                  title: Text(
                    removeLabel ?? (playlistMode ? '从歌单移除' : '删除歌曲'),
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: scheme.error,
                    ),
                  ),
                  subtitle: Text(
                    removeHint ??
                        (playlistMode ? '不会删除手机里的文件' : '同时删除手机里的文件'),
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  onTap: () => close(_SongAction.remove),
                ),
              ],
              const SizedBox(height: 4),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  foregroundColor: scheme.onSurfaceVariant,
                ),
                child: const Text('取消'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 顶部身份区：色块 + 歌名 + 歌手，确认点的是哪首。
class _SongIdentity extends StatelessWidget {
  const _SongIdentity({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(
            color: scheme.primaryContainer,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Icon(
            Icons.music_note_rounded,
            size: 26,
            color: scheme.onPrimaryContainer,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                ),
              ),
              if (subtitle.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// 次操作卡片：图标 + 标题 + 一行说明。
class _ActionCard extends StatelessWidget {
  const _ActionCard({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.highlight = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  /// 已选中的状态（目前只有「已收藏」用）：图标与文字用主色。
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = highlight ? scheme.primary : scheme.onSurfaceVariant;
    return Material(
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 22, color: accent),
              const SizedBox(height: 10),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: highlight ? scheme.primary : null,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
