import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../storage/settings_store.dart';
import 'app_logger.dart';

/// 下载完成后的系统通知。
///
/// 设计取舍：
/// - 启动时**不**申请权限，只有用户在设置里第一次打开开关才弹系统授权框，
///   避免用户刚进 APP 就被打断；
/// - 通知只在任务真正完成后发一次，失败不发；
/// - 同一个任务 id 只通知一次（下载中心清理后重建的任务会有新 id）。
class DownloadNotificationService {
  DownloadNotificationService(this._prefs);

  /// 开关的持久化 key。默认开启，与设置页「下载完成通知」一致。
  static const String enabledPreferenceKey =
      'download_completion_notification_enabled';

  static const String _channelId = 'download_complete';
  static const String _channelName = '下载完成';
  static const String _channelDescription = '音乐下载完成后的提醒';

  final SharedPreferences _prefs;
  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  final Set<String> _notifiedTaskIds = <String>{};
  Future<void>? _initializeFuture;

  /// 只有移动端有通知插件实现；桌面 / 测试环境直接跳过，避免
  /// MissingPluginException 影响下载主流程。
  bool get _supported =>
      !kIsWeb && (Platform.isIOS || Platform.isAndroid);

  bool get enabled => _prefs.getBool(enabledPreferenceKey) ?? true;

  Future<void> setEnabled(bool value) async {
    await _prefs.setBool(enabledPreferenceKey, value);
  }

  /// 在设置里打开开关时调用。返回系统是否授予了通知权限。
  Future<bool> requestPermission() async {
    if (!_supported) return false;
    await _ensureInitialized();
    try {
      if (Platform.isIOS) {
        final granted = await _plugin
            .resolvePlatformSpecificImplementation<
              IOSFlutterLocalNotificationsPlugin
            >()
            ?.requestPermissions(alert: true, badge: false, sound: true);
        return granted ?? false;
      }
      final granted = await _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.requestNotificationsPermission();
      // Android 13 以下没有运行时通知权限，null 视为可用。
      return granted ?? true;
    } catch (error) {
      await AppLogger.write('download-notify', '申请通知权限失败: $error');
      return false;
    }
  }

  /// 任务从「进行中」变为「已完成」时调用。失败的任务不会走到这里。
  Future<void> notifyCompleted({
    required String taskId,
    required String songName,
  }) async {
    if (!_supported || !enabled) return;
    if (!_notifiedTaskIds.add(taskId)) return;
    // 下载中心会不断产生新任务，集合只用于去重，不做长期审计。
    if (_notifiedTaskIds.length > 500) _notifiedTaskIds.clear();
    await _ensureInitialized();

    final name = songName.trim().isEmpty ? '未知歌曲' : songName.trim();
    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        _channelId,
        _channelName,
        channelDescription: _channelDescription,
        importance: Importance.defaultImportance,
        priority: Priority.defaultPriority,
      ),
      iOS: DarwinNotificationDetails(
        presentAlert: true,
        presentBanner: true,
        presentList: true,
        presentSound: true,
        presentBadge: false,
      ),
    );
    try {
      await _plugin.show(
        id: taskId.hashCode & 0x7fffffff,
        title: '下载完成',
        body: '已存入服务器库：$name',
        notificationDetails: details,
      );
    } catch (error) {
      await AppLogger.write('download-notify', '发送通知失败: $error');
    }
  }

  Future<void> _ensureInitialized() => _initializeFuture ??= _initialize();

  Future<void> _initialize() async {
    if (!_supported) return;
    // 三个 request*Permission 全部关闭：初始化阶段不允许弹系统授权框。
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
        defaultPresentAlert: true,
        defaultPresentBanner: true,
        defaultPresentList: true,
        defaultPresentSound: true,
        defaultPresentBadge: false,
      ),
    );
    try {
      await _plugin.initialize(settings: settings);
    } catch (error) {
      await AppLogger.write('download-notify', '初始化通知插件失败: $error');
    }
  }
}

final downloadNotificationServiceProvider = Provider<DownloadNotificationService>(
  (ref) => DownloadNotificationService(ref.watch(sharedPreferencesProvider)),
);

/// 设置页开关的状态来源，读写同一个持久化 key。
class DownloadNotificationEnabledNotifier extends Notifier<bool> {
  @override
  bool build() => ref.watch(downloadNotificationServiceProvider).enabled;

  /// 返回系统是否授予了通知权限（关闭开关时恒为 true）。
  Future<bool> setEnabled(bool value) async {
    final service = ref.read(downloadNotificationServiceProvider);
    await service.setEnabled(value);
    state = value;
    if (!value) return true;
    return service.requestPermission();
  }
}

final downloadNotificationEnabledProvider =
    NotifierProvider<DownloadNotificationEnabledNotifier, bool>(
      DownloadNotificationEnabledNotifier.new,
    );
