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

/// 任务归属的三个阶段桶。
///
/// 上游的状态字符串五花八门（`pending` / `downloading` / `error` ...），
/// 界面只关心"要不要等、成没成、要不要动手"，所以先归一化成三个桶，
/// 筛选和操作菜单都以桶为准，避免每个状态各写一遍分支。
enum DownloadBucket { running, completed, failed }

/// 存歌队列（网关 `/api/downloads`）。
///
/// 上游只给状态、不给百分比（网关把 `progressMode` 明说成 `status`），
/// 所以这里显示阶段文字，不画假进度条。
///
/// 队列在 NAS 上跑，关掉页面也在继续；所以页面开着时每 5 秒拉一次，
/// 关掉就停，不做后台轮询。「已完成 / 失败」两个视图基本不会变，
/// 轮询只留在「进行中」，其余靠手动刷新，省掉无意义的请求。
/// 「到服务器」：网关存歌队列（排队中 / 已完成 / 失败）。
///
/// 不自带 Scaffold——它是下载中心「到服务器」页签的内容。
class ServerDownloadsView extends ConsumerStatefulWidget {
  const ServerDownloadsView({super.key});

  @override
  ConsumerState<ServerDownloadsView> createState() =>
      _ServerDownloadsViewState();
}

class _ServerDownloadsViewState extends ConsumerState<ServerDownloadsView> {
  static const Duration _pollInterval = Duration(seconds: 5);

  final ScrollController _scrollController = ScrollController();
  Timer? _pollTimer;
  GatewayDownloadQueue? _queue;
  bool _loading = true;
  bool _refreshing = false;
  String? _error;
  final Set<String> _acting = <String>{};
  int _tabIndex = 0;

  // C6 服务器下载记录（与当前队列分开：上游持久化的历史，分页返回）。
  static const int _historyPageSize = 30;
  List<GatewayDownloadHistoryTask> _history =
      const <GatewayDownloadHistoryTask>[];
  int _historyTotal = 0;
  int _historyPage = 0;
  bool _historyLoading = false;
  bool _historyLoadingMore = false;
  bool _historyLoaded = false;
  String? _historyError;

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
    _startPolling();
  }

  @override
  void dispose() {
    _stopPolling();
    _scrollController.dispose();
    super.dispose();
  }

  void _startPolling() {
    if (_pollTimer != null) return;
    if (_tabIndex != 0) return;
    _pollTimer = Timer.periodic(_pollInterval, (_) {
      // 静默刷新：不显示 loading，避免每 5 秒闪一下。
      unawaited(_load(silent: true));
    });
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  /// 切换筛选：只有「进行中」需要持续轮询，其余只拉一次。
  /// 第 4 个「下载记录」是另一个接口（C6），首次切过去才拉。
  void _switchTab(int index) {
    if (index == _tabIndex) return;
    setState(() => _tabIndex = index);
    if (index == 0) {
      _startPolling();
    } else {
      _stopPolling();
    }
    if (index == 3) {
      if (!_historyLoaded && !_historyLoading) {
        unawaited(_loadHistory(reset: true));
      }
      return;
    }
    unawaited(_load(silent: true));
  }

  /// 拉服务器下载记录。首次/重试传 [reset]；翻页追加，失败保留现有列表。
  Future<void> _loadHistory({required bool reset}) async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) return;
    if (_historyLoading || _historyLoadingMore) return;
    final page = reset ? 1 : _historyPage + 1;
    setState(() {
      if (reset) {
        _historyLoading = true;
        _historyError = null;
      } else {
        _historyLoadingMore = true;
      }
    });
    try {
      final result = await client.downloadHistory(
        page: page,
        pageSize: _historyPageSize,
      );
      if (!mounted) return;
      setState(() {
        _history = reset
            ? result.tasks
            : <GatewayDownloadHistoryTask>[..._history, ...result.tasks];
        _historyTotal = result.total;
        _historyPage = result.page > 0 ? result.page : page;
        _historyLoaded = true;
        _historyLoading = false;
        _historyLoadingMore = false;
        _historyError = null;
      });
    } on GatewayException catch (error) {
      if (!mounted) return;
      final hadData = _history.isNotEmpty;
      setState(() {
        _historyLoading = false;
        _historyLoadingMore = false;
        if (!hadData) _historyError = error.displayMessage;
      });
      if (hadData) {
        showAppToast(context, error.displayMessage, type: AppToastType.error);
      }
    }
  }

  Future<void> _load({bool silent = false, bool manual = false}) async {
    final client = ref.read(gatewayClientProvider);
    if (client == null) return;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    if (manual) setState(() => _refreshing = true);
    try {
      final queue = await client.downloadQueue();
      if (!mounted) return;
      setState(() {
        _queue = queue;
        _loading = false;
        _refreshing = false;
        _error = null;
      });
    } on GatewayException catch (error) {
      if (!mounted) return;
      if (silent && _queue != null) {
        setState(() => _refreshing = false);
        // 轮询失败不打断已有内容，但用户手动点刷新时必须给个交代。
        if (manual) {
          showAppToast(context, error.displayMessage, type: AppToastType.error);
        }
        return;
      }
      setState(() {
        _loading = false;
        _refreshing = false;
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
      if (action == 'delete') {
        await client.deleteDownloadTask(task.id);
      } else {
        await client.downloadAction(task.id, action);
      }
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
    // 进页时还没配网关，之后保存配置 / 换网关：立刻重拉队列并恢复轮询，
    // 不必等下一轮 5 秒定时器（之前要空等一轮才出内容）。
    ref.listen<GatewayClient?>(gatewayClientProvider, (previous, next) {
      if (identical(previous, next)) return;
      if (next == null) {
        _stopPolling();
        return;
      }
      _history = const <GatewayDownloadHistoryTask>[];
      _historyTotal = 0;
      _historyPage = 0;
      _historyLoaded = false;
      _historyError = null;
      _historyLoading = false;
      _historyLoadingMore = false;
      unawaited(_load());
      if (_tabIndex == 3) unawaited(_loadHistory(reset: true));
      _startPolling();
    });
    if (client == null) {
      return GatewayNoticeCard(
        icon: Icons.lan_outlined,
        title: '还没有连接网关',
        message: '存歌队列在服务器上跑，要经过网关查看。',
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
    final allTasks = queue?.tasks ?? const <GatewayDownloadTask>[];
    final isHistory = _tabIndex == 3;
    final tasks = isHistory
        ? const <GatewayDownloadTask>[]
        : allTasks
              .where((task) => downloadBucketOf(task.status) == _currentBucket)
              .toList();

    return Column(
      children: [
        if (!isHistory && queue != null)
          _CountsBar(
            counts: queue.counts,
            total: queue.total,
            shown: allTasks.length,
            refreshing: _refreshing,
            onRefresh: () => _load(silent: true, manual: true),
          ),
        _FilterTabs(
          index: _tabIndex,
          counts: _bucketCounts(allTasks, queue?.counts),
          onChanged: _switchTab,
        ),
        Expanded(
          child: isHistory
              ? _buildHistory()
              : tasks.isEmpty
              ? GatewayNoticeCard(
                  icon: Icons.download_done_rounded,
                  title: _emptyTitle,
                  message: _emptyMessage(allTasks.isEmpty),
                )
              : AppRefreshIndicator(
                  onRefresh: () => _load(manual: true),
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

  Widget _buildHistory() {
    if (_historyLoading && _history.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_historyError != null && _history.isEmpty) {
      return GatewayNoticeCard(
        icon: Icons.cloud_off_rounded,
        title: '没读到下载记录',
        message: _historyError!,
        actionLabel: '重试',
        onAction: () => _loadHistory(reset: true),
      );
    }
    if (_history.isEmpty) {
      return const GatewayNoticeCard(
        icon: Icons.history_rounded,
        title: '还没有服务器下载记录',
        message: '在歌曲或歌单页点「存到服务器库」，完成的任务会记在这里。',
      );
    }
    final hasMore = _history.length < _historyTotal;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 4, 6, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _historyTotal > 0
                      ? '共 $_historyTotal 条服务器下载记录'
                      : '服务器下载记录',
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              IconButton(
                tooltip: '刷新下载记录',
                visualDensity: VisualDensity.compact,
                onPressed: _historyLoading
                    ? null
                    : () => _loadHistory(reset: true),
                icon: const Icon(Icons.refresh_rounded, size: 20),
              ),
            ],
          ),
        ),
        Expanded(
          child: AppRefreshIndicator(
            onRefresh: () => _loadHistory(reset: true),
            child: AppScrollbar(
              controller: _scrollController,
              child: ListView.separated(
                controller: _scrollController,
                physics: const AlwaysScrollableScrollPhysics(
                  parent: BouncingScrollPhysics(),
                ),
                padding: const EdgeInsets.only(bottom: 24),
                itemCount: _history.length + (hasMore ? 1 : 0),
                separatorBuilder: (_, _) =>
                    const Divider(height: 1, indent: 18, endIndent: 18),
                itemBuilder: (context, index) {
                  if (index >= _history.length) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      child: Center(
                        child: _historyLoadingMore
                            ? const SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : TextButton(
                                onPressed: () =>
                                    _loadHistory(reset: false),
                                child: const Text('加载更多'),
                              ),
                      ),
                    );
                  }
                  return _HistoryRow(task: _history[index]);
                },
              ),
            ),
          ),
        ),
      ],
    );
  }

  DownloadBucket get _currentBucket => switch (_tabIndex) {
    1 => DownloadBucket.completed,
    2 => DownloadBucket.failed,
    _ => DownloadBucket.running,
  };

  String get _emptyTitle => switch (_currentBucket) {
    DownloadBucket.running => '没有进行中的任务',
    DownloadBucket.completed => '还没有已完成的下载',
    DownloadBucket.failed => '没有失败的任务',
  };

  String _emptyMessage(bool queueEmpty) {
    if (queueEmpty) return '在探索页或歌单详情里点「存到服务器库」，任务就会出现在这里。';
    return switch (_currentBucket) {
      DownloadBucket.running => '队列现在是空的，切到「已完成」看看存好了哪些。',
      DownloadBucket.completed => '任务跑完之后会出现在这里。',
      DownloadBucket.failed => '上游没有报错的下载，暂时不用处理。',
    };
  }

  /// 汇总条上的三个数字要覆盖整个队列，而不只是当前这一页任务，
  /// 所以优先用网关给的 `counts`（全量状态计数）。
  Map<DownloadBucket, int> _bucketCounts(
    List<GatewayDownloadTask> tasks,
    Map<String, int>? counts,
  ) {
    final result = <DownloadBucket, int>{
      DownloadBucket.running: 0,
      DownloadBucket.completed: 0,
      DownloadBucket.failed: 0,
    };
    if (counts != null && counts.isNotEmpty) {
      counts.forEach((status, value) {
        final bucket = downloadBucketOf(status);
        if (bucket != null) result[bucket] = (result[bucket] ?? 0) + value;
      });
      return result;
    }
    for (final task in tasks) {
      final bucket = downloadBucketOf(task.status);
      if (bucket != null) result[bucket] = (result[bucket] ?? 0) + 1;
    }
    return result;
  }
}

/// 三态筛选条。带数量，点之前就知道哪个视图里有东西。
class _FilterTabs extends StatelessWidget {
  const _FilterTabs({
    required this.index,
    required this.counts,
    required this.onChanged,
  });

  final int index;
  final Map<DownloadBucket, int> counts;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final running = counts[DownloadBucket.running] ?? 0;
    final completed = counts[DownloadBucket.completed] ?? 0;
    final failed = counts[DownloadBucket.failed] ?? 0;

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
      child: SizedBox(
        width: double.infinity,
        child: SegmentedButton<int>(
          segments: [
            ButtonSegment(value: 0, label: Text('进行中 $running')),
            ButtonSegment(value: 1, label: Text('已完成 $completed')),
            ButtonSegment(value: 2, label: Text('失败 $failed')),
            const ButtonSegment(value: 3, label: Text('下载记录')),
          ],
          selected: {index},
          showSelectedIcon: false,
          style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 6),
            ),
            textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 13)),
          ),
          onSelectionChanged: (value) => onChanged(value.first),
        ),
      ),
    );
  }
}

class _CountsBar extends StatelessWidget {
  const _CountsBar({
    required this.counts,
    required this.total,
    required this.shown,
    required this.refreshing,
    required this.onRefresh,
  });

  final Map<String, int> counts;
  final int total;
  final int shown;
  final bool refreshing;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final entries = counts.entries.where((e) => e.value > 0).toList();

    final text = StringBuffer();
    if (entries.isEmpty) {
      text.write('共 $total 首');
    } else {
      text.write(
        entries
            .map((e) => '${downloadStatusLabel(e.key)} ${e.value}')
            .join(' / '),
      );
    }
    // 队列接口只回第一页，明确告诉用户"下面只列了最近的这些"，
    // 免得以为已完成的全丢了。
    if (total > shown) text.write('，仅显示最近 $shown 条');

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 4, 6, 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text.toString(),
              style: Theme.of(
                context,
              ).textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          IconButton(
            tooltip: '刷新队列',
            visualDensity: VisualDensity.compact,
            onPressed: refreshing ? null : () => onRefresh(),
            icon: refreshing
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded, size: 20),
          ),
        ],
      ),
    );
  }
}

/// 一条服务器下载记录：标题 + 歌手 / 完成时间 + 状态。没有重试或取消，
/// 这些是已经跑完的任务（清理队列任务在「已完成 / 失败」里，不在历史里）。
class _HistoryRow extends StatelessWidget {
  const _HistoryRow({required this.task});

  final GatewayDownloadHistoryTask task;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bucket = downloadBucketOf(task.status);
    final failed = bucket == DownloadBucket.failed;
    final meta = [
      if (task.artist.isNotEmpty) task.artist,
      if (task.finishedAt.isNotEmpty) formatDownloadFinishedAt(task.finishedAt),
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
                  meta.isEmpty ? '完成时间未知' : meta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            downloadStatusLabel(task.status),
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: failed ? scheme.error : scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 把网关返回的秒级 RFC3339 转成本地时间 `yyyy-MM-dd HH:mm`；
/// 解析不了就原样显示，不把时间藏掉。
String formatDownloadFinishedAt(String raw) {
  final value = raw.trim();
  if (value.isEmpty) return '';
  final parsed = DateTime.tryParse(value);
  if (parsed == null) return value;
  final local = parsed.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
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
    final bucket = downloadBucketOf(task.status);
    final failed = bucket == DownloadBucket.failed;
    // 已取消不算"失败"：重试按钮对它没意义，只留清理。
    final cancelled = task.status.toLowerCase().contains('cancel');
    final hint = downloadFailureHint(task.error);

    final subtitle = [
      if (task.artist.isNotEmpty) task.artist,
      downloadStatusLabel(task.status),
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
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (task.error != null && task.error!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    // 归类得出来就给一句人话，原文附在后面；归不出来只给原文，
                    // 不硬猜原因。
                    hint == null ? task.error! : '$hint：${task.error!}',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: failed ? scheme.error : scheme.onSurfaceVariant,
                      height: 1.35,
                    ),
                  ),
                ],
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
              itemBuilder: (context) => cancelled
                  ? const [PopupMenuItem(value: 'delete', child: Text('删除任务'))]
                  : switch (bucket) {
                      DownloadBucket.failed => const [
                        PopupMenuItem(value: 'retry', child: Text('重试')),
                        PopupMenuItem(value: 'delete', child: Text('删除任务')),
                      ],
                      DownloadBucket.running => const [
                        PopupMenuItem(value: 'cancel', child: Text('取消下载')),
                      ],
                      // 已完成 / 未知状态：只剩清理。
                      _ => const [
                        PopupMenuItem(value: 'delete', child: Text('删除任务')),
                      ],
                    },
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

/// 上游状态字符串 → 三态桶。未知状态返回 null，界面不会把它算进任何统计。
DownloadBucket? downloadBucketOf(String status) {
  final value = status.toLowerCase();
  if (value.contains('fail') || value.contains('error')) {
    return DownloadBucket.failed;
  }
  if (value.contains('cancel')) return DownloadBucket.failed;
  if (value.contains('complete') ||
      value.contains('success') ||
      value.contains('skip') ||
      value.contains('exist')) {
    return DownloadBucket.completed;
  }
  if (value.contains('download') ||
      value.contains('pending') ||
      value.contains('queue') ||
      value.contains('waiting') ||
      value.contains('running')) {
    return DownloadBucket.running;
  }
  return null;
}

/// 上游错误文本 → 一句人话。
///
/// 只按关键字归类，归不出来返回 null（界面原样显示错误），
/// 不做"可能是什么原因"的猜测 —— 猜错会把用户引到错误的方向。
String? downloadFailureHint(String? error) {
  final text = (error ?? '').toLowerCase();
  if (text.isEmpty) return null;
  const disk = ['space', 'disk', 'enospc', '空间', '容量', '磁盘'];
  const login = ['login', 'auth', 'token', 'cookie', '登录', '未授权', '403'];
  const existing = ['exist', 'skip', 'duplicate', '已存在', '重复'];
  const source = [
    '音源',
    'source',
    'url',
    'not found',
    'no playable',
    '版权',
    '解析',
  ];
  if (disk.any(text.contains)) return '磁盘空间不足';
  if (login.any(text.contains)) return '登录失效';
  if (existing.any(text.contains)) return '已存在，已跳过';
  if (source.any(text.contains)) return '取不到音源';
  return null;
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
