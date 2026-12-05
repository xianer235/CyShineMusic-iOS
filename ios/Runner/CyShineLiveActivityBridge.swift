// CyShineMusic 实时活动（灵动岛）/ 桌面小组件 —— 主 App 侧桥接。
//
// 与 Dart 的契约（通道 `cy_shine_music/live_activity`）：
//   Dart → 原生：
//     isSupported   -> bool
//     start         {trackId,title,artist,cover,headers,durationMs,positionMs,playing}
//     update        {trackId,title,artist,cover,durationMs,positionMs,playing}
//     end           -> void
//     写入 App Group 给桌面小组件用的同一份数据（可选，容器不可用时静默跳过）
//   原生 → Dart：
//     control       "toggle" | "previous" | "next"   ← 灵动岛/锁屏卡片上的按钮
//     openPlayer                                     ← 点卡片主体
//
// 关于封面：Dart 给的是 `file://` 路径（audio_service 缓存好的内嵌封面）
// 或 http(s) 地址 + 请求头。这里把它解码、缩到 ≤256px、写成 JPEG 放进
// App Group 容器，再把相对路径放进 ContentState。**容器不可用时照常工作**，
// 只是灵动岛会显示扩展内置的音符占位图。
//
// 编译目标：Runner（主 App）。依赖同目录源码
// ios/CyShineMusicWidget/CyShineActivityAttributes.swift，
// 该文件由 tool/patch_xcodeproj.py 一并加进 Runner 的 Compile Sources。

import ActivityKit
// AVAudioSession 在 AVFoundation 里。写 nowPlayingInfo 前要重新激活音频会话，
// 少了这行会报 "Cannot find 'AVAudioSession' in scope"（CI 的
// tool/verify_swift_call_sites.mjs 会先拦一次）。
import AVFoundation
import Flutter
import Foundation
// MPNowPlayingInfoCenter / MPMediaItemArtwork 在 MediaPlayer 里。
// 锁屏播放卡片靠它，与 ActivityKit 无关 —— 缺这个 import 会报一串
// "Cannot find 'MPMediaItemPropertyArtist' in scope"。
import MediaPlayer
import UIKit
import UserNotifications

@available(iOS 16.2, *)
final class CyShineLiveActivityBridge: NSObject {

  static let channelName = "cy_shine_music/live_activity"
  static let urlScheme = "cyshinemusic"

  /// 与 MusicHomeWidgetPlugin / Widget 扩展里保持一致。
  static let appGroupIdentifier = "group.com.cyshine.music"

  private static let artworkDirectory = "artwork"
  private static let maxArtworkPixels: CGFloat = 256

  private var channel: FlutterMethodChannel?
  private var activity: Activity<CyShineActivityAttributes>?

  /// 进入前台前发起活动会被系统拒绝（ActivityKit 要求前台）。
  /// 这里把待发起的状态留住，回到前台时补发。
  private var pendingStart: [String: Any]?
  private var foregroundObserver: NSObjectProtocol?

  // MARK: - 注册

  static func register(with messenger: FlutterBinaryMessenger) {
    let instance = CyShineLiveActivityBridge()
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    instance.channel = channel
    channel.setMethodCallHandler { [weak instance] call, result in
      instance?.handle(call, result: result)
    }
    // 进程启动时清掉上次残留的活动（避免灵动岛上挂着一条已经过期的）
    instance.endOrphanedActivities()
    instance.observeForeground()
    // 先把通知授权状态查一遍存起来，诊断里就能直接看到"通知=?"
    Self.refreshNotificationStatus()
    // 通知授权弹窗被回答后主动叫 Dart 重试 —— 否则 Dart 可能已经拿着
    // areActivitiesEnabled=false 放弃了推送，要等下一次播放才恢复。
    Self.onAuthorizationResolved = { [weak instance] in
      instance?.channel?.invokeMethod("authorizationResolved", arguments: nil)
    }
    // 保持存活：通道回调是 weak 的，所以这里让 AppDelegate 侧持有
    shared = instance
  }

  /// 由 AppDelegate 持有，保证回调期间实例不被释放。
  private(set) static var shared: CyShineLiveActivityBridge?

  private func observeForeground() {
    foregroundObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      guard let self, let pending = self.pendingStart else { return }
      self.pendingStart = nil
      _ = self.performStart(pending)
    }
  }

  // MARK: - 通道

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "isSupported":
      // 顺手把一次性的诊断信息打到 App 内「日志」页。
      // 灵动岛不出现时，用户只要截一张日志就能判断是「开关关了」还是
      // 「扩展根本没打进包」还是「系统拒绝了发起」，不用来回猜。
      //
      // ★ 这里必须**先问通知授权**，否则整个功能进死锁（详见 ensureNotificationAuthorization）：
      //   iOS 17 起「实时活动」开关挂在通知授权上，通知处于 notDetermined 时
      //   areActivitiesEnabled 返回 false。若据此如实回false，Dart 就永远不会
      //   调用 start，而「问权限」的代码只写在 start 里 —— 两边互等，永不发起。
      Self.ensureNotificationAuthorization()
      CyShineNativeLog.write("live-activity", Self.diagnostics())
      let enabled = ActivityAuthorizationInfo().areActivitiesEnabled
      if !enabled && Self.isNotificationAuthorizationPending {
        // 弹窗已弹、用户还没回答：这不是「用户拒绝」。先按可用放行，
        // 让 Dart 挂上监听；授权结果回来后由 onAuthorizationResolved 主动重试。
        result(true)
      } else {
        result(enabled)
      }

    case "start":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "INVALID_ARGS", message: "缺少参数", details: nil))
        return
      }
      // 兜底再问一次（幂等）。正常路径下 isSupported 已经问过。
      Self.ensureNotificationAuthorization()
      // 用户在「设置 → 栖弦 → 实时活动」里真的关掉了：不是错误，不要回灌
      // FlutterError —— Dart 会把它写进日志，看起来像故障。
      // 注意这里**不能**把「还没问」也归到这个分支（那正是死锁的成因）。
      if ActivityAuthorizationInfo().areActivitiesEnabled == false,
         Self.isNotificationAuthorizationPending == false {
        CyShineNativeLog.write("live-activity",
                               "系统实时活动开关关闭，跳过发起（通知=\(Self.notificationStatus)）")
        result(false)
        return
      }
      if UIApplication.shared.applicationState == .active {
        applyStart(args, result: result)
      } else {
        pendingStart = args
        CyShineNativeLog.write("live-activity",
                               "App 不在前台，已暂存发起，回到前台再补")
        result(true)
      }

    case "update":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "INVALID_ARGS", message: "缺少参数", details: nil))
        return
      }
      applyUpdate(args)
      result(true)

    case "end":
      endActivity(policy: .immediate)
      pendingStart = nil
      // ★ 顺带清掉锁屏 / 控制中心的卡片。这张卡片与实时活动是两套机制，
      //   停止播放后如果不清，系统会一直停在「正在播放」，点也没有响应。
      clearNowPlayingInfo()
      result(nil)

    // ★ 只写锁屏/控制中心播放卡片，不碰 ActivityKit。
    //
    //   卡片由 MPNowPlayingInfoCenter 驱动，与「实时活动」开关、Widget 扩展、
    //   App Groups 全部无关。之前它只写在 start/update 里面，于是
    //   「设置 → 栖弦 → 实时活动」关掉时整条链路不执行 ⇒ 卡片永远不出现。
    //   现在 Dart 每次播放状态变化都会单独调这个方法，卡片不再被灵动岛绑架。
    case "nowPlaying":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "INVALID_ARGS", message: "缺少参数", details: nil))
        return
      }
      publishNowPlayingInfo(args, artworkPath: nil)
      result(true)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// 最近一次查到的通知授权状态。`getNotificationSettings` 是异步的，
  /// 而诊断常常在同步路径上被读，所以这里缓存一份，不阻塞主线程。
  private static var notificationStatus = "未查询"
  private static var didRequestNotificationAuthorization = false

  /// 权限弹窗已经弹出、但用户还没回答。
  ///
  /// ★ 这个状态必须和「用户拒绝」区分开：iOS 17 起 `areActivitiesEnabled`
  /// 在通知未询问时也返回 false，两者从这一位上无法分辨。如果把「还没问」
  /// 当成「用户拒绝」回给 Dart，Dart 就永远不调 start、也就永远问不到权限 ——
  /// 上一版把 `ensureNotificationAuthorization()` 放在 start 里就是这么死的。
  private static var isNotificationAuthorizationPending = false

  /// 授权结果落地后回调，触发 Dart 侧重试。
  /// 由 `isSupported` 挂上，避免 Dart 先于原生拿到结论。
  static var onAuthorizationResolved: (() -> Void)?

  /// 灵动岛是 iPhone 14 Pro 及以上的硬件。刘海屏机型（含 14/15/16 非 Pro）
  /// 的实时活动只出现在锁屏与通知中心 —— 这不是 bug，是硬件差异。
  /// 新机型没收录时按「支持」处理，避免误判成不支持。
  private static let dynamicIslandModels: Set<String> = [
    "iPhone15,2", "iPhone15,3",    // iPhone 14 Pro / Pro Max
    "iPhone16,1", "iPhone16,2",    // iPhone 15 Pro / Pro Max
    "iPhone17,1", "iPhone17,2",    // iPhone 16 Pro / Pro Max
    "iPhone18,1", "iPhone18,2",    // iPhone 17 Pro / Pro Max（预留）
  ]

  private static func modelIdentifier() -> String {
    var systemInfo = utsname()
    uname(&systemInfo)
    let mirror = Mirror(reflecting: systemInfo.machine)
    let identifier = mirror.children.reduce(into: "") { acc, element in
      guard let value = element.value as? Int8, value != 0 else { return }
      acc.append(Character(UnicodeScalar(UInt8(value))))
    }
    return identifier.isEmpty ? "unknown" : identifier
  }

  private static func deviceDescription() -> String {
    let model = modelIdentifier()
    guard model.hasPrefix("iPhone") else {
      // iPad 没有灵动岛，实时活动只出现在锁屏。
      return "\(model)(非 iPhone，无灵动岛)"
    }
    if dynamicIslandModels.contains(model) {
      return "\(model)(灵动岛机型)"
    }
    // 型号没收录时按支持处理，只提示一声，不误判。
    return "\(model)(未收录型号)"
  }

  /// 刷新缓存的通知授权状态。只写缓存、不弹窗、不阻塞。
  private static func refreshNotificationStatus() {
    UNUserNotificationCenter.current().getNotificationSettings { settings in
      Self.notificationStatus = Self.describe(settings.authorizationStatus)
    }
  }

  private static func describe(_ status: UNAuthorizationStatus) -> String {
    switch status {
    case .authorized: return "已授权"
    case .denied: return "被拒绝（实时活动不会显示，去设置里打开）"
    case .notDetermined: return "未询问"
    case .provisional: return "临时授权"
    case .ephemeral: return "临时(App Clip)"
    @unknown default: return "未知"
    }
  }

  /// ★ 实时活动要显示，App 必须有通知授权（iOS 17 起「实时活动」开关就挂在
  ///   App 的通知设置里）。上游是纯 Android 项目，从来没有请求过这个权限，
  ///   侧载后授权状态一直是 notDetermined —— 而此时 `areActivitiesEnabled`
  ///   返回 false，于是「不支持 → 不询问 → 永远不支持」成了死锁。
  ///
  ///   ★ 因此这个方法必须从 `isSupported` 就能调到（那条路径一定被执行），
  ///     **不能只写在 `start` 里** —— Dart 在 `isSupported` 为 false 时
  ///     压根不会调 start，权限就永远问不到。这正是上一版失效的原因。
  ///
  ///   幂等：只在第一次真正发起请求。放在首次 `isSupported`（= App 启动后
  ///   首次进入播放器）时问一次，不在冷启动就弹窗。
  static func ensureNotificationAuthorization() {
    guard didRequestNotificationAuthorization == false else { return }
    didRequestNotificationAuthorization = true
    isNotificationAuthorizationPending = true
    UNUserNotificationCenter.current().requestAuthorization(
      options: [.alert, .sound, .badge]
    ) { granted, error in
      Self.isNotificationAuthorizationPending = false
      Self.notificationStatus = granted ? "已授权" : "被拒绝"
      CyShineNativeLog.write(
        "live-activity",
        "通知授权结果 granted=\(granted) error=\(error?.localizedDescription ?? "无")"
      )
      Self.refreshNotificationStatus()
      // ★ 授权刚落地时 areActivitiesEnabled 才会翻成 true。此刻 Dart 那边
      //   可能已经因为拿到 false 而放弃了，必须主动叫它重试一次。
      let deliver = {
        let info = ActivityAuthorizationInfo()
        CyShineNativeLog.write(
          "live-activity",
          "授权后复查：开关=\(info.areActivitiesEnabled) | \(Self.diagnostics())"
        )
        Self.onAuthorizationResolved?()
      }
      if Thread.isMainThread {
        deliver()
      } else {
        DispatchQueue.main.async(execute: deliver)
      }
    }
  }

  /// 一次性的环境诊断。用来区分「没打进包」和「打进包但系统不给显示」。
  static func diagnostics() -> String {
    var parts: [String] = []
    parts.append("iOS \(UIDevice.current.systemVersion)")
    parts.append("机型=\(deviceDescription())")
    parts.append("开关=\(ActivityAuthorizationInfo().areActivitiesEnabled)")
    parts.append("通知=\(notificationStatus)")
    parts.append("在跑的活动=\(Activity<CyShineActivityAttributes>.activities.count)")

    // 扩展是否真的躺在包里 —— 侧载工具重签时把 PlugIns 丢了的话，这里会是缺失。
    let plugIns = Bundle.main.builtInPlugInsURL
    let appex = plugIns?.appendingPathComponent("CyShineMusicWidget.appex")
    let executable = appex?.appendingPathComponent("CyShineMusicWidget")
    var hasBundle = false
    var appexIdentifier = "?"
    if let appex, let executable {
      hasBundle = FileManager.default.fileExists(atPath: appex.path)
      let hasBinary = FileManager.default.fileExists(atPath: executable.path)
      parts.append("扩展=\(hasBundle ? "在" : "缺失")/\(hasBinary ? "二进制在" : "二进制缺失")")
      appexIdentifier = Bundle(url: appex)?.bundleIdentifier ?? "?"
    } else {
      parts.append("扩展=无法定位 PlugIns")
    }

    // ★ 侧载重签时最容易踩的一条：工具只把主 App 的 bundle id 换成自己的，
    //   扩展的 id 没跟着改 → 前缀不匹配 → iOS 直接拒绝加载扩展，
    //   表现为「灵动岛不显示 + 桌面搜不到小组件」，而主 App 一切正常。
    let appIdentifier = Bundle.main.bundleIdentifier ?? "?"
    let prefixMatched = appexIdentifier.hasPrefix("\(appIdentifier).")
    let bundleNote = (hasBundle && !prefixMatched) ? " ⚠前缀不匹配，扩展会被拒绝加载" : ""
    parts.append("Bundle=\(appIdentifier)/\(appexIdentifier)\(bundleNote)")

    let group = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier)
    parts.append("AppGroup=\(group == nil ? "不可用（封面回退占位图）" : "可用")")
    return parts.joined(separator: " ")
  }

  /// 由 AppDelegate / SceneDelegate 在收到 `cyshinemusic://…` 时调用。
  /// 返回 true 表示这个 URL 由本桥接消费掉了。
  @discardableResult
  func handleIncomingURL(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == Self.urlScheme else { return false }
    let host = url.host?.lowercased() ?? ""
    let action: String?
    switch (host, url.lastPathComponent.lowercased()) {
    case (_, "toggle"), ("player", "toggle"): action = "toggle"
    case (_, "previous"), ("player", "previous"): action = "previous"
    case (_, "next"), ("player", "next"): action = "next"
    default: action = nil
    }
    if let action {
      // 只在真的带动作时才派发；单纯打开播放器交给路由处理。
      channel?.invokeMethod("control", arguments: action)
    } else {
      channel?.invokeMethod("openPlayer", arguments: nil)
    }
    return true
  }

  // MARK: - 活动生命周期

  /// ★ 直接写 `MPNowPlayingInfoCenter`（锁屏 / 控制中心播放卡片）。
  ///
  ///   这张卡片与灵动岛是**两套独立机制**：它由系统根据 nowPlayingInfo 自己画，
  ///   不需要 ActivityKit、不需要 Widget 扩展、不需要 App Group。
  ///
  ///   为什么还要在这里再写一遍 —— `audio_service` 已经会写：
  ///   它的 Dart 侧要先把封面下载并落盘才发 `setMediaItem`，那一步是 await 的，
  ///   网络慢或封面取不到时**整条 nowPlayingInfo 都会被拖住甚至不发**
  ///   ⇒ 锁屏卡片一直不出现。这里用已经推给我们的标题/歌手/时长/进度
  ///   先写一份，保证卡片立刻可用；封面能拿到再补。
  ///
  ///   走的是同一份数据源（`start`/`update` 的 args），两侧不会打架。
  private func publishNowPlayingInfo(_ args: [String: Any], artworkPath: String?) {
    guard let title = args["title"] as? String, !title.isEmpty else { return }
    var info: [String: Any] = [:]
    info[MPMediaItemPropertyTitle] = title
    info[MPMediaItemPropertyArtist] = (args["artist"] as? String) ?? ""

    let durationMs = (args["durationMs"] as? NSNumber)?.intValue ?? 0
    if durationMs > 0 {
      info[MPMediaItemPropertyPlaybackDuration] = Double(durationMs) / 1000
    }
    let positionMs = (args["positionMs"] as? NSNumber)?.intValue ?? 0
    info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = Double(positionMs) / 1000

    let playing = (args["playing"] as? Bool) ?? false
    let rate: Double = playing ? 1.0 : 0.0
    info[MPNowPlayingInfoPropertyPlaybackRate] = rate
    info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
    info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue

    // 封面：每次调用都会整体替换 nowPlayingInfo，所以没带封面的那一次要
    // 复用上一张图，否则「播放中每 10 秒推一次进度」会把卡片封面刷没。
    let trackId = (args["trackId"] as? String) ?? ""
    if let image = Self.resolveArtwork(args, artworkPath: artworkPath) {
      Self.cachedArtwork = image
      Self.cachedArtworkTrackId = trackId
      info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in
        image
      }
    } else if !trackId.isEmpty,
              Self.cachedArtworkTrackId == trackId,
              let image = Self.cachedArtwork {
      info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in
        image
      }
    }

    // ★ 播放前先确保音频会话是「活动的」。
    //   nowPlayingInfo 写得再全，只要 session 不活跃，iOS 就不把本 App 当作
    //   正在播放的 App —— 锁屏和控制中心都不会出现卡片，而且**不报错**。
    //   切歌过程中 player 会先 pause，session 可能被系统降级；这里幂等地
    //   重新激活一次（已激活时是空操作，代价可忽略）。
    if playing {
      do {
        try AVAudioSession.sharedInstance().setActive(true)
      } catch {
        CyShineNativeLog.write("now-playing", "会话激活失败: \(Self.describe(error))")
      }
    }

    Self.lastPlaying = playing

    let center = MPNowPlayingInfoCenter.default()
    center.nowPlayingInfo = info
    // iOS 13 起可以显式声明播放态，卡片据此显示播放/暂停按钮与实时进度。
    center.playbackState = playing ? .playing : .paused

    // ★ 兜底接管远程控制命令（见 ensureRemoteCommands）。
    ensureRemoteCommands()
  }

  /// 最近一次写入的播放态。远程控制命令要据此判断「该播还是该停」。
  private static var lastPlaying = false
  private static var remoteCommandsOwner = "none"

  /// 停止播放时把卡片从系统里摘掉（步骤与写入相反）。
  private func clearNowPlayingInfo() {
    let center = MPNowPlayingInfoCenter.default()
    center.nowPlayingInfo = nil
    if #available(iOS 13.0, *) {
      center.playbackState = .stopped
    }
    Self.lastPlaying = false
    Self.cachedArtwork = nil
    Self.cachedArtworkTrackId = nil
  }

  /// ★ 让本 App 真正成为「正在播放的 App」。
  ///
  ///   只写 `MPNowPlayingInfoCenter` 是不够的：iOS 只有在 App 注册了至少一条
  ///   `MPRemoteCommandCenter` 命令之后，才把它当作可被系统接管播放会话的
  ///   App，锁屏 / 控制中心的卡片才会出现。注册这一步原本**只**由
  ///   `audio_service` 的 darwin 插件在自己的 `setState` 回调里做
  ///   （`activateCommandCenter`），一旦那条链路没走通（插件状态没到、
  ///   播放中切换音频会话、冷启动首次播放），卡片就永远不出现，
  ///   而且日志里看不到任何报错。
  ///
  ///   所以这里做一次兜底：只有当系统里**一条命令都没启用**时才注册我们自己的
  ///   处理函数 —— 绝不能在 `audio_service` 已接管的情况下重复注册，否则
  ///   同一个「下一首」会被触发两次。
  ///
  ///   命令最终都回灌到 Dart 已有的 `control` 通道（toggle / previous / next），
  ///   复用 `LiveActivityService._control`，不新增第二条控制路径。
  private func ensureRemoteCommands() {
    let commandCenter = MPRemoteCommandCenter.shared()
    // audio_service 的 activateCommandCenter 会无条件把这两个打开，
    // 它们为 true 就说明那条路已经接管，直接让位。
    if commandCenter.togglePlayPauseCommand.isEnabled || commandCenter.playCommand.isEnabled {
      if Self.remoteCommandsOwner != "audio_service" {
        Self.remoteCommandsOwner = "audio_service"
        CyShineNativeLog.write("now-playing", "远程控制由 audio_service 接管")
      }
      return
    }

    // 清掉可能残留的自己的 target，避免重复注册（addTarget 不去重）。
    for command in [commandCenter.playCommand, commandCenter.pauseCommand,
                    commandCenter.togglePlayPauseCommand,
                    commandCenter.nextTrackCommand, commandCenter.previousTrackCommand] {
      command.removeTarget(nil)
    }

    commandCenter.playCommand.isEnabled = true
    commandCenter.playCommand.addTarget { [weak self] _ in
      // 已经在播就不要再切一次，否则会反成暂停。
      if Self.lastPlaying { return .success }
      self?.dispatchRemoteControl("toggle")
      return .success
    }

    commandCenter.pauseCommand.isEnabled = true
    commandCenter.pauseCommand.addTarget { [weak self] _ in
      if !Self.lastPlaying { return .success }
      self?.dispatchRemoteControl("toggle")
      return .success
    }

    commandCenter.togglePlayPauseCommand.isEnabled = true
    commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
      self?.dispatchRemoteControl("toggle")
      return .success
    }

    commandCenter.nextTrackCommand.isEnabled = true
    commandCenter.nextTrackCommand.addTarget { [weak self] _ in
      self?.dispatchRemoteControl("next")
      return .success
    }

    commandCenter.previousTrackCommand.isEnabled = true
    commandCenter.previousTrackCommand.addTarget { [weak self] _ in
      self?.dispatchRemoteControl("previous")
      return .success
    }

    // 进度条拖动需要 audio_service 那条链路；我们自己还没接管 seek，
    // 明确关掉，免得卡片上出现拖不动的进度条。
    if #available(iOS 9.1, *) {
      commandCenter.changePlaybackPositionCommand.isEnabled = false
    }

    Self.remoteCommandsOwner = "bridge"
    CyShineNativeLog.write(
      "now-playing",
      "远程控制由本桥接兜底接管（audio_service 未启用任何命令）"
    )
  }

  /// 把锁屏 / 控制中心的按钮回灌给 Dart，走的是灵动岛同一套 `control` 通道。
  private func dispatchRemoteControl(_ action: String) {
    CyShineNativeLog.write("now-playing", "远程控制: \(action)")
    channel?.invokeMethod("control", arguments: action)
  }

  /// 上一张成功解码的封面。同一首歌的后续更新复用它，避免卡片封面闪掉。
  private static var cachedArtwork: UIImage?
  private static var cachedArtworkTrackId: String?

  /// 取封面：优先 App Group 里已落盘的文件，其次 Dart 给的 `file://` 文件。
  private static func resolveArtwork(
    _ args: [String: Any],
    artworkPath: String?
  ) -> UIImage? {
    if let artworkPath, let image = loadArtwork(relativePath: artworkPath) {
      return image
    }
    guard let cover = args["cover"] as? String,
          cover.hasPrefix("file://"),
          let url = URL(string: cover),
          let data = try? Data(contentsOf: url) else { return nil }
    return UIImage(data: data)
  }

  /// 从 App Group 容器读封面；容器不可用时返回 nil（卡片仍会显示，只是没缩略图）。
  private static func loadArtwork(relativePath: String) -> UIImage? {
    guard let base = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: appGroupIdentifier
    ) else { return nil }
    let url = base.appendingPathComponent(relativePath)
    guard let data = try? Data(contentsOf: url) else { return nil }
    return UIImage(data: data)
  }

  private func endOrphanedActivities() {
    Task { @MainActor in
      for stale in Activity<CyShineActivityAttributes>.activities {
        await stale.end(nil, dismissalPolicy: .immediate)
      }
    }
  }

  private func applyStart(_ args: [String: Any], result: @escaping FlutterResult) {
    if let error = performStart(args) {
      result(FlutterError(code: "LIVE_ACTIVITY_FAILED",
                          message: "实时活动发起失败",
                          details: "\(Self.describe(error)) | \(Self.diagnostics())"))
    } else {
      result(true)
    }
  }

  /// 真正发起活动。返回 nil 表示成功。
  private func performStart(_ args: [String: Any]) -> Error? {
    guard let trackId = args["trackId"] as? String, !trackId.isEmpty else {
      return NSError(domain: "CyShineLiveActivity", code: 1,
                     userInfo: [NSLocalizedDescriptionKey: "缺少 trackId"])
    }

    // ★ 不管灵动岛成不成，锁屏/控制中心的播放卡片都先写上 ——
    //   它只依赖 MPNowPlayingInfoCenter，与扩展是否被加载无关。
    publishNowPlayingInfo(args, artworkPath: nil)

    // 同一首歌重复 start 时退化成 update，避免灵动岛上出现两条。
    if let current = activity, current.attributes.trackId == trackId {
      applyUpdate(args)
      return nil
    }
    endActivity(policy: .immediate)

    let payload = Self.payload(from: args)
    let attributes = CyShineActivityAttributes(trackId: trackId)
    do {
      activity = try Activity.request(
        attributes: attributes,
        content: ActivityContent(state: payload, staleDate: nil),
        pushType: nil
      )
    } catch {
      NSLog("[live-activity] 启动失败: \(error.localizedDescription)")
      CyShineNativeLog.write("live-activity", "发起失败: \(Self.describe(error)) | \(Self.diagnostics())")
      activity = nil
      // 桌面小组件不依赖 ActivityKit，失败也要把数据写进去。
      writeSharedState(args: args, artworkPath: nil)
      resolveArtworkForCurrent(args)
      return error
    }
    CyShineNativeLog.write("live-activity",
                           "活动已发起 id=\(activity?.id ?? "?") title=\(payload.title)")
    writeSharedState(args: args, artworkPath: nil)
    resolveArtworkForCurrent(args)
    return nil
  }

  static func describe(_ error: Error) -> String {
    let ns = error as NSError
    return "\(ns.domain)#\(ns.code) \(ns.localizedDescription)"
  }

  private func applyUpdate(_ args: [String: Any]) {
    // ★ 先写锁屏卡片。下面几个分支会提前 return（活动被划掉 / 换歌），
    //   但卡片必须每次都刷新，不能跟着 ActivityKit 的存活状态走。
    publishNowPlayingInfo(args, artworkPath: nil)

    guard let activity else {
      // 活动已经不在（用户划掉了 / 系统回收了）—— 当作一次新的发起。
      _ = performStart(args)
      return
    }
    // 换歌了就走 start 的路径（会重建活动）
    if let trackId = args["trackId"] as? String,
       !trackId.isEmpty,
       trackId != activity.attributes.trackId {
      _ = performStart(args)
      return
    }
    let payload = Self.payload(from: args)
    let content = ActivityContent(state: payload, staleDate: nil)
    Task { @MainActor in
      await activity.update(content)
    }
    writeSharedState(args: args, artworkPath: payload.artworkPath)
  }
  private func endActivity(policy: ActivityUIDismissalPolicy) {
    guard let activity else { return }
    self.activity = nil
    Task { @MainActor in
      await activity.end(nil, dismissalPolicy: policy)
    }
  }

  // MARK: - 封面

  /// 先不阻塞地发起活动，再把封面异步补上（写进 App Group 后 update 一次）。
  private func resolveArtworkForCurrent(_ args: [String: Any]) {
    guard let trackId = args["trackId"] as? String, !trackId.isEmpty else { return }
    let cover = (args["cover"] as? String) ?? ""
    let headers = (args["headers"] as? [String: Any])?
      .reduce(into: [String: String]()) { acc, e in acc[e.key] = String(describing: e.value) } ?? [:]

    Task.detached(priority: .utility) { [weak self] in
      guard let self else { return }
      guard let relative = Self.storeArtwork(trackId: trackId, cover: cover, headers: headers) else {
        return
      }
      await MainActor.run {
        guard let activity = self.activity,
              activity.attributes.trackId == trackId else { return }
        var state = Self.lastState ?? Self.emptyState()
        state.artworkPath = relative
        Self.lastState = state
        Task { @MainActor in
          await activity.update(ActivityContent(state: state, staleDate: nil))
        }
        self.writeSharedState(args: args, artworkPath: relative)
      }
    }
  }

  /// 把封面落到 App Group 容器，返回相对路径。
  /// 容器不可用（没开 App Groups 能力）时返回 nil —— 调用方会让 UI 回退到占位图。
  private static func storeArtwork(
    trackId: String,
    cover: String,
    headers: [String: String]
  ) -> String? {
    guard let base = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: appGroupIdentifier) else { return nil }

    let data: Data?
    if cover.hasPrefix("file://"), let url = URL(string: cover) {
      data = try? Data(contentsOf: url)
    } else if let url = URL(string: cover), url.scheme?.hasPrefix("http") == true {
      data = downloadSynchronously(url: url, headers: headers)
    } else if !cover.isEmpty {
      data = try? Data(contentsOf: URL(fileURLWithPath: cover))
    } else {
      data = nil
    }
    guard let data, let image = UIImage(data: data) else { return nil }
    guard let scaled = downscale(image, maxPixels: maxArtworkPixels),
          let jpeg = scaled.jpegData(compressionQuality: 0.82) else { return nil }

    let directory = base.appendingPathComponent(artworkDirectory, isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let safeName = trackId.replacingOccurrences(
      of: "[^A-Za-z0-9_-]",
      with: "_",
      options: .regularExpression
    )
    // 固定用 current.jpg：避免每换一首歌就在容器里堆一个文件。
    let file = directory.appendingPathComponent("current.jpg")
    // 记录来源曲目，供小组件判断封面是否对应当前歌曲
    UserDefaults(suiteName: appGroupIdentifier)?
      .set(safeName, forKey: "widget.artworkTrackId")
    guard (try? jpeg.write(to: file, options: .atomic)) != nil else { return nil }
    return "\(artworkDirectory)/current.jpg"
  }

  private static func downloadSynchronously(
    url: URL,
    headers: [String: String]
  ) -> Data? {
    var request = URLRequest(url: url)
    request.timeoutInterval = 12
    for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
    let semaphore = DispatchSemaphore(value: 0)
    var output: Data?
    URLSession.shared.dataTask(with: request) { data, _, _ in
      output = data
      semaphore.signal()
    }.resume()
    _ = semaphore.wait(timeout: .now() + 15)
    return output
  }

  private static func downscale(_ image: UIImage, maxPixels: CGFloat) -> UIImage? {
    let side = max(image.size.width, image.size.height)
    guard side > 0 else { return nil }
    let scale = min(1, maxPixels / side)
    let target = CGSize(width: image.size.width * scale, height: image.size.height * scale)
    let format = UIGraphicsImageRendererFormat.default()
    format.scale = 1
    format.opaque = true
    return UIGraphicsImageRenderer(size: target, format: format).image { _ in
      image.draw(in: CGRect(origin: .zero, size: target))
    }
  }

  // MARK: - 给桌面小组件用的共享数据

  private func writeSharedState(args: [String: Any], artworkPath: String?) {
    guard let defaults = UserDefaults(suiteName: Self.appGroupIdentifier) else { return }
    defaults.set((args["trackId"] as? String) ?? "", forKey: "widget.trackId")
    defaults.set((args["title"] as? String) ?? "", forKey: "widget.title")
    defaults.set((args["artist"] as? String) ?? "", forKey: "widget.artist")
    defaults.set((args["playing"] as? Bool) ?? false, forKey: "widget.playing")
    defaults.set(artworkPath ?? "", forKey: "widget.artworkFile")
    defaults.set(Date().timeIntervalSince1970, forKey: "widget.updatedAt")
  }

  // MARK: - ContentState 构造

  /// 最近一次的 state。封面是异步补上的，需要一个地方暂存它。
  private static var lastState: CyShineActivityAttributes.ContentState?

  private static func emptyState() -> CyShineActivityAttributes.ContentState {
    .init(title: "", artist: "", positionMs: 0, durationMs: 0,
          playing: false, updatedAt: Date().timeIntervalSince1970, artworkPath: nil)
  }

  private static func payload(
    from args: [String: Any]
  ) -> CyShineActivityAttributes.ContentState {
    let durationMs = (args["durationMs"] as? NSNumber)?.intValue ?? 0
    let title = (args["title"] as? String) ?? ""
    let artist = (args["artist"] as? String) ?? ""
    var state = CyShineActivityAttributes.ContentState(
      title: title,
      artist: artist,
      positionMs: (args["positionMs"] as? NSNumber)?.intValue ?? 0,
      durationMs: durationMs,
      playing: (args["playing"] as? Bool) ?? false,
      updatedAt: Date().timeIntervalSince1970,
      // 同一首歌的后续更新沿用已经写好的封面路径
      artworkPath: lastState?.artworkPath
    )
    // 换歌时把上一首的封面路径丢掉，避免新歌短暂显示旧封面
    if let previous = lastState, previous.title != title, !previous.title.isEmpty {
      state.artworkPath = nil
    }
    lastState = state
    return state
  }
}
