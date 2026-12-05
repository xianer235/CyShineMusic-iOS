import 'package:flutter/material.dart';

/// 歌曲库三个视图（本机 / NAS 库 / 离线）共用的播放操作行。
///
/// 以前「播放全部」只存在于离线页，本机只有一个不起眼的随机图标，
/// NAS 干脆没有。这一行把三个视图拉齐：
///
///   [ ▶ 播放全部 ]  [ ⇄ ]   共 128 首 · 1.2 GB
///
/// 主按钮占满剩余宽度（主操作），随机是次操作，右侧是可选的元信息。
/// 放在列表上方、不随列表滚动，跟系统音乐 App 的习惯一致。
class LibraryActionBar extends StatelessWidget {
  const LibraryActionBar({
    super.key,
    required this.count,
    this.meta,
    required this.onPlayAll,
    required this.onShuffle,
    this.playAllLabel = '播放全部',
    this.trailing,
  });

  /// 可播放的条目数；为 0 时两个按钮都禁用。
  final int count;

  /// 右侧说明文字，例如「共 128 首 · 1.2 GB」。
  final String? meta;

  final VoidCallback? onPlayAll;
  final VoidCallback? onShuffle;
  final String playAllLabel;

  /// 额外入口（例如离线页的「删除全部」）。
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = count > 0;
    final metaText = meta?.trim();
    return SizedBox(
      key: const ValueKey('library-action-bar'),
      height: 44,
      child: Row(
        children: [
          Expanded(
            child: SizedBox(
              height: 42,
              child: FilledButton.icon(
                key: const ValueKey('library-play-all'),
                onPressed: enabled ? onPlayAll : null,
                icon: const Icon(Icons.play_arrow_rounded, size: 22),
                label: Text(
                  playAllLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 42),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  textStyle: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                  shape: const StadiumBorder(),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          SizedBox.square(
            dimension: 42,
            child: IconButton.filledTonal(
              key: const ValueKey('library-shuffle'),
              tooltip: '随机播放',
              onPressed: enabled ? onShuffle : null,
              icon: const Icon(Icons.shuffle_rounded, size: 20),
              style: IconButton.styleFrom(
                minimumSize: const Size.square(42),
                padding: EdgeInsets.zero,
              ),
            ),
          ),
          if (metaText != null && metaText.isNotEmpty) ...[
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                metaText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyle(
                  color: scheme.onSurfaceVariant,
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
          ?trailing,
        ],
      ),
    );
  }
}
