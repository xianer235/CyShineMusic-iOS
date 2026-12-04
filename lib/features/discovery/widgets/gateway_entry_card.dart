import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// 发现页顶部的两个网关入口：探索全网 / 存歌队列。
///
/// 原来是一张整宽的「探索全网」大卡。实际使用里「找歌」和「看入库进度」
/// 是两个动作，做成并排两张小卡：左卡进搜索，右卡进队列，第一屏一次看全。
/// 网关没配置时点击也能进，两个页面自己会提示去设置。
class GatewayEntryCard extends StatelessWidget {
  const GatewayEntryCard({super.key});

  @override
  Widget build(BuildContext context) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: const [
          Expanded(
            child: _GatewayEntryTile(
              key: ValueKey('gateway-entry-explore'),
              icon: Icons.travel_explore_rounded,
              title: '探索全网',
              subtitle: '搜网易云/QQ/酷狗，可直接存到 NAS',
              location: '/gateway',
            ),
          ),
          SizedBox(width: 10),
          Expanded(
            child: _GatewayEntryTile(
              key: ValueKey('gateway-entry-downloads'),
              icon: Icons.cloud_upload_outlined,
              title: '存歌队列',
              subtitle: '查看入库进度、失败重试',
              location: '/gateway/downloads',
            ),
          ),
        ],
      ),
    );
  }
}

class _GatewayEntryTile extends StatelessWidget {
  const _GatewayEntryTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.location,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String location;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: scheme.surfaceContainer,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.24)),
      ),
      child: InkWell(
        onTap: () => context.go(location),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 10, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, size: 19, color: scheme.onPrimaryContainer),
              ),
              const SizedBox(height: 9),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.3,
                  fontSize: 11.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
