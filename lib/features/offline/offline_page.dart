import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/ui/app_toast.dart';
import '../../core/ui/cover_placeholder.dart';
import '../gateway/gateway_widgets.dart';
import '../player/player_controller.dart';
import '../shell/shell_bottom_area.dart';
import '../shell/shell_navigation.dart';
import 'offline_downloader.dart';
import 'offline_models.dart';
import 'offline_store.dart';

/// 离线音乐：手机上已经下载、断网也能听的曲目。
///
/// 与「存歌队列」严格区分：那边是**让 NAS 去下载**，这边是**已经躺在手机上**。
class OfflinePage extends ConsumerWidget {
  const OfflinePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entries = ref.watch(offlineStoreProvider);
    final client = ref.watch(gatewayClientProvider);
    final scheme = Theme.of(context).colorScheme;

    if (entries.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: GatewayNoticeCard(
          icon: Icons.download_done_rounded,
          title: '还没有离线音乐',
          message: '在「NAS 库」里点歌曲右侧的下载按钮，就会存到手机；'
              '存好后这里能看到占用空间，断网也能直接播放。',
          actionLabel: '去 NAS 库',
          onAction: () => context.go('/nas'),
        ),
      );
    }

    final totalBytes = entries.fold<int>(0, (sum, e) => sum + e.bytes);
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(
        12,
        4,
        12,
        ShellBottomArea.contentPadding(context, 140),
      ),
      itemCount: entries.length + 1,
      separatorBuilder: (_, index) => index == 0
          ? const SizedBox(height: 10)
          : Divider(
              height: 1,
              indent: 64,
              color: scheme.outlineVariant.withValues(alpha: 0.28),
            ),
      itemBuilder: (context, index) {
        if (index == 0) {
          return _OfflineSummary(
            count: entries.length,
            totalBytes: totalBytes,
          );
        }
        final entry = entries[index - 1];
        return _OfflineRow(
          entry: entry,
          coverUrl: client == null ? null : client.coverUrl(entry.coverPath),
          coverHeaders: client?.imageHeaders,
        );
      },
    );
  }
}

class _OfflineSummary extends StatelessWidget {
  const _OfflineSummary({required this.count, required this.totalBytes});

  final int count;
  final int totalBytes;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(Icons.offline_pin_rounded, color: scheme.primary, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '共 $count 首 · 占用 ${formatBytes(totalBytes)}',
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Text(
            '断网可听',
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _OfflineRow extends ConsumerWidget {
  const _OfflineRow({
    required this.entry,
    required this.coverUrl,
    required this.coverHeaders,
  });

  final OfflineEntry entry;
  final String? coverUrl;
  final Map<String, String>? coverHeaders;

  Future<void> _play(BuildContext context, WidgetRef ref) async {
    final file = await entry.resolveFile();
    if (!await file.exists()) {
      if (context.mounted) {
        showAppToast(context, '文件已经不在了，请重新下载', type: AppToastType.warning);
      }
      return;
    }
    openPlayer(context, returnLocation: '/offline');
    await ref.read(playerControllerProvider.notifier).playFromFile(file.path);
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除离线文件'),
        content: Text('从手机删除《${entry.title}》？NAS 上的原文件不受影响。'),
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
    if (confirmed != true) return;
    await ref.read(offlineDownloaderProvider).deleteFiles(entry);
    await ref.read(offlineStoreProvider.notifier).remove(entry.key);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final subtitle = [
      entry.artist.isEmpty ? '未知歌手' : entry.artist,
      if (entry.sizeLabel.isNotEmpty) entry.sizeLabel,
      entry.ext.toUpperCase(),
    ].join(' · ');

    return ListTile(
      key: ValueKey('offline-row-${entry.key}'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      leading: GatewayCover(
        url: coverUrl,
        headers: coverHeaders,
        size: 48,
        radius: 10,
      ),
      title: Text(
        entry.title.isEmpty ? '未知歌曲' : entry.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        subtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      ),
      trailing: IconButton(
        tooltip: '删除离线文件',
        onPressed: () => _delete(context, ref),
        icon: const Icon(Icons.delete_outline_rounded, size: 20),
      ),
      onTap: () => _play(context, ref),
    );
  }
}

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 MB';
  final mb = bytes / (1024 * 1024);
  if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(2)} GB';
  return '${mb.toStringAsFixed(mb >= 10 ? 0 : 1)} MB';
}
