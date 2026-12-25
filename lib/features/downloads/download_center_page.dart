import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/gateway/gateway_identity.dart';
import '../../core/gateway/gateway_models.dart';
import '../gateway/gateway_downloads_page.dart';
import 'download_history_page.dart';
import 'download_progress.dart';

/// 下载中心：一个页面两个页签。
///
/// 「到手机」与「到服务器」原来是两个藏在库视图菜单里的独立页，名字还都叫
/// 「下载历史」，用户分不清哪个是哪个。合成一页后：页签名字直接说明去处，
/// 入口只有一个（音乐库页头的下载图标）。
class DownloadCenterPage extends ConsumerStatefulWidget {
  const DownloadCenterPage({super.key, this.initialTab = 0});

  /// 0 到手机 / 1 到服务器。旧链接 `/gateway/downloads` 会带 `tab=server`。
  final int initialTab;

  @override
  ConsumerState<DownloadCenterPage> createState() => _DownloadCenterPageState();
}

class _DownloadCenterPageState extends ConsumerState<DownloadCenterPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: 2,
      initialIndex: widget.initialTab.clamp(0, 1),
      vsync: this,
    );
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 「到服务器」是存歌队列（`/api/downloads`），需要「写服务器库」能力；
    // 没有这项能力（游客 / 全站只读）时页面只有「到手机」一栏。
    final canWriteLibrary = ref.gatewayCan(GatewayCapability.libraryWrite);
    if (!canWriteLibrary) {
      return const Scaffold(body: PhoneDownloadsView());
    }
    return Scaffold(
      body: Column(
        children: [
          TabBar(
            controller: _tabs,
            labelStyle: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
            labelColor: scheme.primary,
            unselectedLabelColor: scheme.onSurfaceVariant,
            indicatorColor: scheme.primary,
            indicatorSize: TabBarIndicatorSize.label,
            dividerColor: Colors.transparent,
            tabs: const [
              Tab(text: '到手机'),
              Tab(text: '到服务器'),
            ],
          ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: const [PhoneDownloadsView(), ServerDownloadsView()],
            ),
          ),
        ],
      ),
    );
  }
}

/// 音乐库页头的下载入口图标：进行中数量用角标。
///
/// 数字只统计「正在跑」的任务（手机下载 + 服务器排队），已完成的数以
/// 历史记录里的角标表示，不在这里累加。
class DownloadCenterButton extends StatelessWidget {
  const DownloadCenterButton({
    super.key,
    required this.busyCount,
    required this.onPressed,
  });

  final int busyCount;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 44,
      child: IconButton(
        tooltip: '下载中心',
        onPressed: onPressed,
        visualDensity: VisualDensity.compact,
        icon: Badge(
          isLabelVisible: busyCount > 0,
          label: Text('$busyCount'),
          child: const Icon(Icons.download_rounded, size: 21),
        ),
      ),
    );
  }
}

/// 正在跑的下载任务数（手机侧）。
int phoneBusyDownloadCount(DownloadProgress progress) =>
    progress.tasks.where((task) => task.isBusy).length;
