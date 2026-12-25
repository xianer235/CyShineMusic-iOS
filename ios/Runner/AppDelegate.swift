import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // 启动期剪贴板兜底：Flutter 的输入框一挂载就会问一次系统剪贴板，
    // iOS 27 对没授权过的 App 会在这条同步 XPC 上永久卡住（表现为卡启动图、
    // 10 秒后被看门狗杀掉）。详见 PasteboardLaunchGuard.swift 顶部注释。
    PasteboardLaunchGuard.install()

    // 下载完成等本地通知：不设置 delegate 时，APP 在前台收到的通知会被系统
    // 直接丢弃，用户看不到横幅。FlutterAppDelegate 会把回调转发给已注册的插件。
    UNUserNotificationCenter.current().delegate = self
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // 注册 Runner 侧自带的 6 个通道（app_icon / media_scan / storage_browser /
    // audio_intent / native_tagger / app_task）。这些不经过 pub 插件机制，
    // 所以必须在这里手动登记，否则 Dart 侧会拿到 MissingPluginException。
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "CyShineNativePlugin") {
      CyShineNativePlugin.register(with: registrar)
    }

    // 系统「正在播放」的资格兜底 / 队列号，以及桌面小组件的共享数据桥
    // （通道 `cy_shine_music/now_playing`）。系统播放面板本身由 audio_service
    // 写入 MPNowPlayingInfoCenter + MPRemoteCommandCenter 驱动，不在这里创建卡片。
    if let registrar = engineBridge.pluginRegistry
      .registrar(forPlugin: "CyShineNowPlayingBridge") {
      CyShineNowPlayingBridge.register(with: registrar.messenger())
    }
  }

  /// 老式（无 Scene）路径下的 URL 回跳：其他 App 分享来的音频文件。
  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if url.isFileURL {
      CyShineIncomingAudio.shared.accept(url: url)
      return true
    }
    return super.application(app, open: url, options: options)
  }
}
