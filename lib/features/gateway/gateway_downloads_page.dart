import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_config.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/ui/app_refresh_indicator.dart';
import '../../core/ui/app_scrollbar.dart';
import '../../core/ui/app_toast.dart';
import 'gateway_widgets.dart';

/// 存歌队列（网关 `/api/downloads`）。
///
/// 上游只给状态、不给百分比（网关把 `progressMode` 明说成 `status`），
/// 所以这里显示阶段文字，不画假进度条。
///
/// 队列在 NAS 上跑，关掉页面也在继续；所以页面开着时每 5 秒拉一次，
/// 关掉就停，不做后台轮询。
class GatewayDownloadsPage extends ConsumerStatefulWidget {
  const GatewayDownloadsPage({super.key});

  @override
  ConsumerState<GatewayDownloadsPage> createState() =>
      _GatewayDownloadsPageState();
}

class _GatewayDownloadsPageState extends ConsumerState<GatewayDownloadsPage> {
  static const Duration _pollInterval = Duration(seconds: 5);

  final ScrollController _scrollController = ScrollController();
  Timer? _pollTimer;
  GatewayDownloadQueue? _queue;
  bool _loading = true;
  String? _error;
  final Set<String> _acting = <String>{};

  @override
  void initState() {
    super.initState();
    unawaited(_bootstrap());
  }

  /// 等配置读盘完成再拉队列；轮询也在这之后启动，
  /// 避免配置没好时每 5 秒空转一次。
  Future<void> _bootstrap() async {
    await ref.read(gatewayConfigProvider.future);
    if (!mounted) return;
    await _load();
    if (!mounted) return;
    _pollTimer = Timer.periodic(_pollInterval, (_) {
      // 静默刷新：不显示 loading，避免每 5 秒闪一下。
      unawaited(_load(silent: true));
    });
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) return;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final queue = await client.downloadQueue();
      if (!mounted) return;
      setState(() {
        _queue = queue;
        _loading = false;
        _error = null;
      });
    } on GatewayException catch (error) {
      if (!mounted) return;
      if (silent && _queue != null) return; // 轮询失败不打断已有内容
      setState(() {
        _loading = false;
        _error = error.displayMessage;
      });
    }
  }

  Future<void> _act(GatewayDownloadTask task, String action) async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) return;
    if (_acting.contains(task.id)) return;
    setState(() => _acting.add(task.id));
    try {
      await client.downloadAction(task.id, action);
      if (!mounted) return;
      showAppToast(context, switch (action) {
        'retry' => '已重新提交',
        'cancel' => '已取消',
        'delete' => '已删除',
        _ => '已提交',
      }, type: AppToastType.success);
      await _load(silent: true);
    } on GatewayException catch (error) {
      if (!mounted) return;
      showAppToast(context, error.displayMessage, type: AppToastType.error);
    } finally {
      if (mounted) setState(() => _acting.remove(task.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final client = ref.watch(gatewayClientProvider);
    if (client == null) {
      return GatewayNoticeCard(
        icon: Icons.lan_outlined,
        title: '还没有连接网关',
        message: '存歌队列在 NAS 上跑，要经过网关查看。',
        actionLabel: '去设置网关',
        onAction: () => context.go('/settings/gateway'),
      );
    }

    if (_loading && _queue == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _queue == null) {
      return GatewayNoticeCard(
        icon: Icons.cloud_off_rounded,
        title: '没读到队列',
        message: _error!,
        actionLabel: '重试',
        onAction: _load,
      );
    }

    final queue = _queue;
    final tasks = queue?.tasks ?? const <GatewayDownloadTask>[];

    return Column(
      children: [
        if (queue != null) _CountsBar(counts: queue.counts, total: queue.total),
        Expanded(
          child: tasks.isEmpty
              ? const GatewayNoticeCard(
                  icon: Icons.download_done_rounded,
                  title: '队列是空的',
                  message: '在探索页或歌单详情里点「存到 NAS」，任务就会出现在这里。',
                )
              : AppRefreshIndicator(
                  onRefresh: _load,
                  child: AppScrollbar(
                    controller: _scrollController,
                    child: ListView.separated(
                      controller: _scrollController,
                      padding: const EdgeInsets.only(bottom: 24),
                      itemCount: tasks.length,
                      separatorBuilder: (_, _) =>
                          const Divider(height: 1, indent: 18, endIndent: 18),
                      itemBuilder: (context, index) {
                        final task = tasks[index];
                        return _TaskRow(
                          task: task,
                          busy: _acting.contains(task.id),
                          onAction: (action) => _act(task, action),
                        );
                      },
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

class _CountsBar extends StatelessWidget {
  const _CountsBar({required this.counts, required this.total});

  final Map<String, int> counts;
  final int total;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final entries = counts.entries.where((e) => e.value > 0).toList();
    if (entries.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(18, 4, 18, 8),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            '共 $total 首',
            style: Theme.of(
              context,
            ).textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final entry in entries)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '${downloadStatusLabel(entry.key)} ${entry.value}',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({
    required this.task,
    required this.busy,
    required this.onAction,
  });

  final GatewayDownloadTask task;
  final bool busy;
  final ValueChanged<String> onAction;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final status = task.status.toLowerCase();
    final failed = status.contains('fail') || status.contains('error');
    final done = status.contains('complete') || status.contains('success');
    final running =
        status.contains('download') ||
        status.contains('pending') ||
        status.contains('queue');

    final subtitle = [
      if (task.artist.isNotEmpty) task.artist,
      downloadStatusLabel(task.status),
      if (task.error?.isNotEmpty == true) task.error!,
    ].join(' · ');

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  task.title.isEmpty ? '(无标题)' : task.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(
                    context,
                  ).textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w500),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: failed ? scheme.error : scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (busy)
            const SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            PopupMenuButton<String>(
              tooltip: '任务操作',
              onSelected: onAction,
              itemBuilder: (context) => [
                if (failed)
                  const PopupMenuItem(value: 'retry', child: Text('重试')),
                if (running)
                  const PopupMenuItem(value: 'cancel', child: Text('取消')),
                if (done || failed)
                  const PopupMenuItem(value: 'delete', child: Text('删除任务')),
              ],
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Icon(
                  Icons.more_horiz_rounded,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 上游状态字符串 → 中文。未知状态原样显示，方便排查上游新增的状态。
String downloadStatusLabel(String status) {
  return switch (status.toLowerCase()) {
    'pending' || 'queued' || 'waiting' => '排队中',
    'downloading' || 'running' => '下载中',
    'completed' || 'complete' || 'success' => '已完成',
    'failed' || 'error' => '失败',
    'cancelled' || 'canceled' => '已取消',
    'skipped' || 'existing' => '已存在',
    _ => status.isEmpty ? '未知' : status,
  };
}
