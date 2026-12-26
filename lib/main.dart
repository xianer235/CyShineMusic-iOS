import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'app.dart';
import 'core/services/app_logger.dart';
import 'core/services/native_log_bridge.dart';
import 'core/services/ui_health.dart';
import 'core/debug/debug_paint_guard.dart';
import 'core/gateway/gateway_config.dart';
import 'core/storage/default_dirs.dart';
import 'core/storage/settings_store.dart';
import 'features/offline/offline_lifecycle.dart';
import 'features/offline/offline_store.dart';
import 'features/player/player_audio_handler.dart';
import 'features/player/now_playing_service.dart';
import 'features/player/music_home_widget_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 原生失败（实时活动、备用图标…）默认只写 NSLog，Release 包上用户看不到。
  // 尽早装上这条桥，后面原生一有问题就直接出现在 App 内的「日志」页。
  if (Platform.isIOS) NativeLogBridge.install();
  await AppLogger.logEnvironment();
  // 掉帧诊断：真机上「一操作就卡」靠猜定位不了，先让卡顿留下记录。
  UiHealth.install();
  // 预编译液态玻璃着色器，避免底栏第一帧闪白。失败只影响观感（控件会自动降级），
  // 不能因此起不来，所以吞掉异常并记一笔。
  try {
    await LiquidGlassWidgets.initialize();
  } catch (error, stackTrace) {
    await AppLogger.write('startup', 'liquid glass 着色器预热失败: $error\n$stackTrace');
  }
  DebugPaintGuard.install();
  if (Platform.isAndroid) {
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarDividerColor: Colors.transparent,
        systemStatusBarContrastEnforced: false,
        systemNavigationBarContrastEnforced: false,
      ),
    );
    // A widget or media service can start this engine without an Activity.
    // Android's platform channel then has no UI handler and never replies;
    // waiting here would prevent the player and widget controls from starting.
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  }
  final prefs = await SharedPreferences.getInstance();
  hydrateNetworkAdapterPreference(prefs);
  // 默认下载目录按平台解析：iOS 是沙盒 Documents/CyShineMusic（安卓仍是公共 Music/CyShineMusic）。
  final defaultDownloadDir = await resolveDefaultDownloadDir();
  final audioHandler = await initializePlayerAudioHandler(
    allowMixWithOthers: readAllowMixWithOthersPreference(prefs),
  );
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      defaultDownloadDirProvider.overrideWithValue(defaultDownloadDir),
      playerAudioHandlerProvider.overrideWithValue(audioHandler),
    ],
  );
  // 网关配置（地址在 SharedPreferences、令牌在钥匙串）是异步读出来的。
  // 播放器恢复上次会话、歌单/收藏云备份补传都会在首帧后立刻读
  // gatewayClientProvider；配置没读完时它是 null，会被静默当成「没配网关」
  // 跳过（在线曲目恢复失败、云备份不补拉）。在 runApp 前等一次。
  try {
    await container.read(gatewayConfigProvider.future);
  } catch (_) {
    // 读盘失败不阻断启动，后面按「未配置网关」处理。
  }
  // The media-service engine can start without an Activity or a rendered
  // frame. Install widget controls before runApp, using the same providers.
  await container.read(musicHomeWidgetProvider).initialize();
  // iOS 的系统「正在播放」维护（资格兜底 + 队列位置）与桌面小组件数据：
  // 与桌面小组件同理，尽早建立通道监听，免得从锁屏 / 耳机直接点播放时错过第一次状态变化。
  await container.read(nowPlayingProvider).initialize();
  // 离线索引与磁盘对账：系统清理/用户手动删除后，不要把「已离线」留在界面上。
  unawaited(container.read(offlineStoreProvider.notifier).reconcile());
  // 下载队列跟随前后台：iOS 切后台会挂起网络，继续跑只会把剩下的任务排成失败。
  installOfflineDownloadLifecycle(container);
  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const CyShineMusicApp(),
    ),
  );
}
