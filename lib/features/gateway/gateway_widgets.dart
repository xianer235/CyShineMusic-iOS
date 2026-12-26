import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../core/gateway/gateway_models.dart';
import '../../core/ui/cover_placeholder.dart';
import '../favorites/favorite_adapters.dart';
import '../favorites/favorite_button.dart';

/// 网关相关页面共用的小部件。
///
/// 探索 / 歌单详情 / 存歌队列三处都要显示「封面 + 两行文字 + 右侧动作」，
/// 抽出来是为了三处的头像尺寸、圆角、颜色与 NAS 音乐库保持一致。

/// 封面图。网关封面接口要 Bearer 令牌，[headers] 必须带上，
/// 否则 `<img>` 会拿到 401 而显示成占位图。
class GatewayCover extends StatelessWidget {
  const GatewayCover({
    super.key,
    required this.url,
    required this.headers,
    this.size = 44,
    this.radius = 10,
    this.playing = false,
  });

  final String? url;
  final Map<String, String>? headers;
  final double size;
  final double radius;
  final bool playing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final borderRadius = BorderRadius.circular(radius);

    final placeholder = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: borderRadius,
      ),
      alignment: Alignment.center,
      child: playing
          ? Icon(
              Icons.graphic_eq_rounded,
              size: size * 0.45,
              color: scheme.primary,
            )
          : CoverUnavailablePlaceholder(iconSize: size * 0.4),
    );

    if (url == null || url!.isEmpty) return placeholder;

    // 绝对地址是上游图床（旧网关或未转代理路径的情况），
    // 绝不能把网关的 Authorization 头发给第三方，否则等于泄露令牌。
    final uri = Uri.tryParse(url!);
    final isRemoteAbsolute =
        uri != null && (uri.hasScheme || uri.hasAuthority);
    final safeHeaders = isRemoteAbsolute ? null : headers;

    return ClipRRect(
      borderRadius: borderRadius,
      child: CachedNetworkImage(
        imageUrl: url!,
        httpHeaders: safeHeaders,
        width: size,
        height: size,
        fit: BoxFit.cover,
        memCacheWidth: (size * 3).round(),
        memCacheHeight: (size * 3).round(),
        placeholder: (_, _) => placeholder,
        errorWidget: (_, _, _) => placeholder,
      ),
    );
  }
}

/// 一首在线曲目的行。
///
/// 右侧放「存到 NAS」而不是长按菜单：这是本 App 最核心的动作，
/// 藏在长按里没人找得到。试听曲目额外挂一个角标，避免用户误以为存下来是整首。
class GatewayTrackTile extends StatelessWidget {
  const GatewayTrackTile({
    super.key,
    required this.track,
    required this.coverUrl,
    required this.coverHeaders,
    required this.playing,
    required this.saving,
    required this.onTap,
    this.onSave,
    this.indexLabel,
    this.selectionMode = false,
    this.selected = false,
    this.onLongPress,
    this.onMore,
    this.unplayable = false,
  });

  final GatewayTrack track;
  final String? coverUrl;
  final Map<String, String>? coverHeaders;
  final bool playing;
  final bool saving;
  final VoidCallback onTap;

  /// 点右侧「存到服务器库」。当前身份没有写库能力时由调用方传 null，
  /// 按钮整颗不渲染。
  final VoidCallback? onSave;
  final VoidCallback? onLongPress;

  /// 行尾「更多」：打开单层操作菜单（播放 / 存到 NAS / 存歌队列）。
  final VoidCallback? onMore;

  /// 榜单里显示的名次。普通搜索结果不传。
  final String? indexLabel;

  /// 多选模式：行首换成勾选圈，右侧的收藏/下载按钮收起来，
  /// 避免「想勾选却点到下载」。点击行为由调用方改成切换选中。
  final bool selectionMode;
  final bool selected;

  /// 探测确认「所有平台都取不到音源」。
  ///
  /// 只做视觉标记，不禁用点击：结论 6 小时就过期，用户想再试一次应该允许。
  /// 自动续播会跳过这类曲目，这才是真正省时间的地方。
  final bool unplayable;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final subtitle = [
      track.displayArtist,
      if (track.album.isNotEmpty) track.album,
    ].join(' · ');
    final highlight = selected
        ? scheme.primaryContainer.withValues(alpha: 0.24)
        : (playing ? scheme.primaryContainer.withValues(alpha: 0.12) : null);

    return Material(
      color: highlight ?? Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
          child: Row(
            children: [
              if (selectionMode) ...[
                Icon(
                  selected
                      ? Icons.check_circle_rounded
                      : Icons.radio_button_unchecked_rounded,
                  size: 22,
                  color: selected ? scheme.primary : scheme.outlineVariant,
                ),
                const SizedBox(width: 8),
              ],
              if (indexLabel != null) ...[
                SizedBox(
                  width: 26,
                  child: Text(
                    indexLabel!,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 4),
              ],
              GatewayCover(
                url: coverUrl,
                headers: coverHeaders,
                playing: playing,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            track.title.isEmpty ? '(无标题)' : track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodyLarge
                                ?.copyWith(
                                  color: playing
                                      ? scheme.primary
                                      : (unplayable
                                            ? scheme.onSurfaceVariant
                                            : scheme.onSurface),
                                  fontWeight: playing
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                ),
                          ),
                        ),
                        if (unplayable) ...[
                          const SizedBox(width: 6),
                          const _UnplayableBadge(),
                        ],
                        if (track.previewOnly) ...[
                          const SizedBox(width: 6),
                          _PreviewBadge(),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              if (!selectionMode) ...[
                FavoriteIconButton(track: favoriteFromGatewayTrack(track)),
                if (track.intervalLabel != null)
                  Text(
                    track.intervalLabel!,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                if (onMore != null)
                  IconButton(
                    tooltip: '更多操作',
                    visualDensity: VisualDensity.compact,
                    onPressed: onMore,
                    icon: const Icon(Icons.more_horiz_rounded, size: 21),
                  ),
                if (onSave != null)
                  IconButton(
                    tooltip: '存到服务器库',
                    visualDensity: VisualDensity.compact,
                    onPressed: saving ? null : onSave,
                    icon: saving
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(
                            Icons.download_for_offline_outlined,
                            size: 21,
                          ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 「暂无音源」标记。用中性灰而不是红色：这是提示，不是错误，
/// 满屏红字会让整个歌单看起来像坏了。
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
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: scheme.onSurfaceVariant,
          fontSize: 10,
          height: 1.2,
        ),
      ),
    );
  }
}

class _PreviewBadge extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        '试听',
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: scheme.onTertiaryContainer,
          fontSize: 10,
          height: 1.2,
        ),
      ),
    );
  }
}

/// 歌单 / 分类卡片网格在给定可用宽度下的列数。
///
/// 断点与排行榜页一致：手机竖屏默认 2 列（搜索结果传 `compact: 3`），
/// 平板横屏、车机等宽屏按宽度加到 4～5 列，避免固定列数被拉成整屏大卡片。
int gatewayCollectionColumns(double availableWidth, {int compact = 2}) {
  if (availableWidth >= 1000) return 5;
  if (availableWidth >= 720) return 4;
  if (availableWidth >= 500) return 3;
  return compact;
}

/// 系统字号相对默认 14 号的缩放倍数（兼容非线性缩放）。
double gatewayTextScaleOf(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(14) / 14;

/// 单张 [GatewayCollectionCard] 在网格里需要的高度。
///
/// 封面是 1:1 正方形，[cardWidth] 就是封面高度；下方依次是 6 间距、两行
/// 标题（20×2）、2 间距、一行副标题（16）。写死高度会在宽屏（封面随列宽
/// 变大）或长标题换行时把卡片撑爆，必须按列宽 + 字号算，多留 2 像素余量。
double gatewayCollectionTileHeight(BuildContext context, double cardWidth) {
  final textScale = gatewayTextScaleOf(context);
  return cardWidth + 56 * textScale + 10;
}

/// 歌单 / 榜单卡片（两列网格里的一个）。
class GatewayCollectionCard extends StatelessWidget {
  const GatewayCollectionCard({
    super.key,
    required this.name,
    required this.coverUrl,
    required this.coverHeaders,
    required this.subtitle,
    required this.onTap,
    this.onDownload,
    this.downloading = false,
    this.downloaded = false,
  });

  final String name;
  final String? coverUrl;
  final Map<String, String>? coverHeaders;
  final String subtitle;
  final VoidCallback onTap;

  /// 非空时在封面右上角显示「整张存到服务器库」按钮。
  ///
  /// 卡片本身也要能点（打开详情页），所以这个按钮必须自己吃掉点击，
  /// 不能让它冒泡到外层的 InkWell。
  final VoidCallback? onDownload;
  final bool downloading;
  final bool downloaded;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: Stack(
              children: [
                Positioned.fill(
                  child: LayoutBuilder(
                    builder: (context, constraints) => GatewayCover(
                      url: coverUrl,
                      headers: coverHeaders,
                      size: constraints.maxWidth,
                      radius: 12,
                    ),
                  ),
                ),
                if (onDownload != null)
                  Positioned(
                    top: 6,
                    right: 6,
                    child: _CardDownloadButton(
                      scheme: scheme,
                      downloading: downloading,
                      downloaded: downloaded,
                      onPressed: onDownload!,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            name.isEmpty ? '(未命名歌单)' : name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(
              context,
            ).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _CardDownloadButton extends StatelessWidget {
  const _CardDownloadButton({
    required this.scheme,
    required this.downloading,
    required this.downloaded,
    required this.onPressed,
  });

  final ColorScheme scheme;
  final bool downloading;
  final bool downloaded;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final settled = downloaded && !downloading;
    return Tooltip(
      message: settled ? '已加入服务器库队列' : '整张存到服务器库',
      child: Material(
        color: settled
            ? scheme.primary
            : Colors.black.withValues(alpha: 0.42),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: downloading || settled ? null : onPressed,
          child: SizedBox.square(
            dimension: 30,
            child: Center(
              child: downloading
                  ? const SizedBox.square(
                      dimension: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        color: Colors.white,
                      ),
                    )
                  : Icon(
                      settled
                          ? Icons.check_rounded
                          : Icons.download_rounded,
                      size: 17,
                      color: Colors.white,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}


/// 居中提示卡（未配置网关 / 空结果 / 出错），与 NAS 音乐库的空态样式一致。
class GatewayNoticeCard extends StatelessWidget {
  const GatewayNoticeCard({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
    this.secondaryLabel,
    this.onSecondary,
  });

  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 44, color: scheme.onSurfaceVariant),
            const SizedBox(height: 16),
            Text(
              title,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: Text(
                message,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.5,
                ),
                textAlign: TextAlign.center,
              ),
            ),
            if (actionLabel != null) ...[
              const SizedBox(height: 20),
              FilledButton(onPressed: onAction, child: Text(actionLabel!)),
            ],
            if (secondaryLabel != null) ...[
              const SizedBox(height: 8),
              TextButton(onPressed: onSecondary, child: Text(secondaryLabel!)),
            ],
          ],
        ),
      ),
    );
  }
}

/// 平台中文名（用于列表上方的筛选条与歌单卡副标题）。
String gatewaySourceLabel(String source) {
  return switch (source.trim().toLowerCase()) {
    'netease' => '网易云',
    'qq' => 'QQ',
    'kugou' => '酷狗',
    'kuwo' => '酷我',
    'migu' => '咪咕',
    'local' || 'nas' => '服务器库',
    _ => source.isEmpty ? '未知平台' : source,
  };
}
