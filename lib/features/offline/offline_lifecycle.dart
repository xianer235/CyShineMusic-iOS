import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'offline_downloader.dart';

/// 让离线下载跟着前后台走。
///
/// iOS 在 App 切到后台后会挂起网络：不主动停的话，Dio 的流会以超时收场，
/// 队列里剩下的曲目会一首接一首失败。这里在切后台时取消当前请求（半成品
/// `.partial` 保留），回前台再从队首续传。
///
/// [AppLifecycleListener] 持有系统注册，必须保留引用，否则被回收后
/// 回调就不会再来。
AppLifecycleListener? _listener;

void installOfflineDownloadLifecycle(ProviderContainer container) {
  _listener?.dispose();
  _listener = AppLifecycleListener(
    onPause: () => container.read(offlineDownloaderProvider).pause(),
    onResume: () => container.read(offlineDownloaderProvider).resume(),
  );
}
