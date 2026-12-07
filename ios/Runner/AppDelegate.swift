import Flutter
import UIKit
import UserNotifications

/// 实时活动 / 桌面小组件的深链 scheme。
/// 与 ios/CyShineMusicWidget/Info.plist 的 CFBundleURLTypes 保持一致。
let cyShineURLScheme = "cyshinemusic"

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

    // 实时活动（灵动岛）/ 桌面小组件的桥接。
    // Activity.request/update/end 与 ActivityContent 都是 iOS 16.2 起才有
    // （16.1 只有 Activity.activities 与 ActivityAuthorizationInfo）。
    // Runner 的部署目标已是 16.2，这里再判一次是为了让代码在更低的
    // 部署目标下也能编译。
    if #available(iOS 16.2, *),
       let registrar = engineBridge.pluginRegistry
        .registrar(forPlugin: "CyShineLiveActivityBridge") {
      CyShineLiveActivityBridge.register(with: registrar.messenger())
    }
  }

  /// 老式（无 Scene）路径下的 URL 回跳：文件分享与 `cyshinemusic://` 深链。
  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if url.isFileURL {
      CyShineIncomingAudio.shared.accept(url: url)
      return true
    }
    if url.scheme?.lowercased() == cyShineURLScheme {
      return CyShineIncomingAudio.handleAppURL(url)
    }
    return super.application(app, open: url, options: options)
  }
}
