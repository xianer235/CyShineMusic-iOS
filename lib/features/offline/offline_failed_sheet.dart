import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'offline_downloader.dart';

/// 打开「没下完的曲目」面板。
///
/// 只重试单条比「全部重试」更常用：通常是某一首上游失效，用户想跳过它。
Future<void> showOfflineFailedSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.5,
      minChildSize: 0.3,
      maxChildSize: 0.9,
      builder: (context, controller) => Consumer(
        builder: (context, ref, _) {
          final queue = ref.watch(offlineQueueProvider);
          final failures = queue.failures;
          final scheme = Theme.of(context).colorScheme;

          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        failures.isEmpty
                            ? '没有失败的任务'
                            : '${failures.length} 首没下完',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (failures.isNotEmpty) ...[
                      TextButton(
                        onPressed: () {
                          final downloader = ref.read(
                            offlineDownloaderProvider,
                          );
                          unawaited(downloader.retryFailed());
                          Navigator.of(context).pop();
                        },
                        child: const Text('全部重试'),
                      ),
                      TextButton(
                        onPressed: () {
                          queue.clearFailed();
                          Navigator.of(context).pop();
                        },
                        child: const Text('全部忽略'),
                      ),
                    ],
                  ],
                ),
              ),
              Expanded(
                child: failures.isEmpty
                    ? Center(
                        child: Text(
                          '都下完了',
                          style: TextStyle(color: scheme.onSurfaceVariant),
                        ),
                      )
                    : ListView.separated(
                        controller: controller,
                        itemCount: failures.length,
                        separatorBuilder: (_, _) => Divider(
                          height: 1,
                          indent: 20,
                          endIndent: 20,
                          color: scheme.outlineVariant.withValues(alpha: 0.3),
                        ),
                        itemBuilder: (context, index) {
                          final item = failures[index];
                          return ListTile(
                            title: Text(
                              item.track.title.isEmpty
                                  ? '未知歌曲'
                                  : item.track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              '${item.track.displayArtist} · ${item.reason}',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: '重试这一首',
                                  icon: const Icon(Icons.refresh_rounded),
                                  onPressed: () {
                                    unawaited(
                                      ref
                                          .read(offlineDownloaderProvider)
                                          .enqueue([item.track]),
                                    );
                                    Navigator.of(context).pop();
                                  },
                                ),
                                IconButton(
                                  tooltip: '不再提示',
                                  icon: const Icon(Icons.close_rounded),
                                  onPressed: () =>
                                      queue.dismissFailure(item.key),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
            ],
          );
        },
      ),
    ),
  );
}
