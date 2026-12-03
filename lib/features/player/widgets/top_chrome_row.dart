import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../downloads/download_progress.dart';
import '../../shell/player_pull_scope.dart';
import '../../../core/storage/favorite_store.dart';
import '../../../core/ui/app_toast.dart';
import '../player_controller.dart';
import '../sleep_timer_controller.dart';
import 'player_download_sheet.dart';
import 'player_palette.dart';
import 'player_sleep_timer_sheet.dart';
import 'track_change_switcher.dart';

class TopChromeRow extends ConsumerWidget {
  const TopChromeRow({super.key, required this.onOpenSongs});

  final VoidCallback onOpenSongs;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final busy = ref.watch(downloadProgressProvider.select((p) => p.isBusy));
    final trackMetadata = ref.watch(
      playerControllerProvider.select(
        (s) =>
            (id: s.track?.id, title: s.track?.title, artist: s.track?.artist),
      ),
    );
    return PlayerPullHandle(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(28, 8, 12, 4),
        child: Row(
          children: [
            Expanded(
              child: TrackChangeSwitcher(
                transitionKey:
                    'top-title:${trackMetadata.id ?? 'loading'}:'
                    '${trackMetadata.title ?? ''}:'
                    '${trackMetadata.artist ?? ''}',
                alignment: Alignment.centerLeft,
                child:
                    trackMetadata.title != null &&
                        trackMetadata.title!.trim().isNotEmpty
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            key: const ValueKey('player-header-title'),
                            trackMetadata.title!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: playerInk(context),
                              fontSize: 18,
                              fontWeight: FontWeight.w500,
                              height: 1.05,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            key: const ValueKey('player-header-artist'),
                            trackMetadata.artist?.trim().isNotEmpty == true
                                ? trackMetadata.artist!.trim()
                                : '未知歌手',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: playerMuted(
                                context,
                              ).withValues(alpha: 0.78),
                              fontSize: 13,
                              fontWeight: FontWeight.w400,
                              height: 1.05,
                            ),
                          ),
                        ],
                      )
                    : const SizedBox(height: 36),
              ),
            ),
            const SizedBox(width: 12),
            const _PlayerDownloadButton(),
            const SizedBox(width: 8),
            const _PlayerFavoriteButton(),
            const SizedBox(width: 8),
            const _SleepTimerButton(),
            const SizedBox(width: 8),
            _ChromeIconButton(
              icon: Symbols.library_music_rounded,
              tooltip: '本地歌曲',
              onPressed: onOpenSongs,
              badge: busy,
            ),
          ],
        ),
      ),
    );
  }
}

/// 播放页顶部的下载入口。
///
/// 放在这里而不是只塞进封面「⋮」菜单：用户找不到的入口等于没有。
/// 点击后自己选「存到 NAS」还是「存到手机」（见 [showPlayerDownloadSheet]）。
/// 本地文件已在手机上，没有可下载的东西，直接置灰。
class _PlayerDownloadButton extends ConsumerWidget {
  const _PlayerDownloadButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canDownload = ref.watch(
      playerControllerProvider.select(
        (state) => state.track != null && !state.track!.isLocal,
      ),
    );
    return _ChromeIconButton(
      key: const ValueKey('player-download-button'),
      icon: Icons.download_for_offline_outlined,
      tooltip: canDownload ? '下载当前歌曲' : '本地歌曲无需下载',
      enabled: canDownload,
      onPressed: () => showPlayerDownloadSheet(context, ref),
    );
  }
}

/// 播放页顶部的收藏按钮。
///
/// 直接从当前队列项取 MusicInfo，而不是用 `PlayerTrack.coverUrl`：
/// 后者可能已经是带签名的临时地址，存进收藏过几十分钟就失效了。
class _PlayerFavoriteButton extends ConsumerWidget {
  const _PlayerFavoriteButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final snapshot = ref.watch(
      playerControllerProvider.select((state) {
        final track = state.track;
        if (track == null) return null;
        final queue = state.queue;
        final index = state.queueIndex;
        final music = index >= 0 && index < queue.length
            ? queue[index].music
            : null;
        return (track: track, music: music);
      }),
    );
    final track = snapshot?.track;
    if (track == null) return const SizedBox.shrink();

    final music = snapshot?.music;
    final favorite = FavoriteTrack(
      id: track.id,
      title: track.title,
      artist: track.artist,
      album: track.album,
      sourceLabel: track.sourceLabel,
      coverUrl: music?.meta.picUrl ?? track.coverUrl,
      localPath: track.localPath,
      music: music,
      addedAt: DateTime.now(),
    );
    final active = ref.watch(favoriteIdsProvider).contains(track.id);

    return _ChromeIconButton(
      key: const ValueKey('player-favorite-button'),
      icon: active ? Icons.favorite_rounded : Icons.favorite_border_rounded,
      tooltip: active ? '取消收藏' : '收藏',
      onPressed: () async {
        final nowFavorite = await ref
            .read(favoritesProvider.notifier)
            .toggle(favorite);
        if (!context.mounted) return;
        showAppToast(
          context,
          nowFavorite ? '已收藏' : '已取消收藏',
          type: nowFavorite ? AppToastType.success : AppToastType.info,
          duration: const Duration(milliseconds: 1200),
        );
      },
    );
  }
}

class _SleepTimerButton extends ConsumerWidget {
  const _SleepTimerButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final remaining = ref.watch(sleepTimerProvider);
    if (remaining == null) {
      return _ChromeIconButton(
        key: const ValueKey('player-sleep-timer-button'),
        icon: Icons.timer_outlined,
        tooltip: '定时关闭音乐',
        onPressed: () => showPlayerSleepTimerSheet(context, ref),
      );
    }
    final scheme = Theme.of(context).colorScheme;
    final label = formatSleepTimerRemaining(remaining);
    return Tooltip(
      message: '定时关闭音乐 · 剩余 $label',
      child: Material(
        color: scheme.primaryContainer,
        shape: const StadiumBorder(),
        child: InkWell(
          key: const ValueKey('player-sleep-timer-button'),
          customBorder: const StadiumBorder(),
          onTap: () => showPlayerSleepTimerSheet(context, ref),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: SizedBox(
              height: 36,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.timer_rounded,
                    color: scheme.onPrimaryContainer,
                    size: 18,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    label,
                    style: TextStyle(
                      color: scheme.onPrimaryContainer,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ChromeIconButton extends StatelessWidget {
  const _ChromeIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.badge = false,
    this.enabled = true,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool badge;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final ink = playerInk(context);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.white.withValues(alpha: 0.28),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: enabled ? onPressed : null,
          child: SizedBox(
            width: 36,
            height: 36,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Icon(
                  icon,
                  color: enabled ? ink : ink.withValues(alpha: 0.32),
                  size: 20,
                ),
                if (badge)
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Container(
                      width: 7,
                      height: 7,
                      decoration: const BoxDecoration(
                        color: Color(0xFFFF6B57),
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
