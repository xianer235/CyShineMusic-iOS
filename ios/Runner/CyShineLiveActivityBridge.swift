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
import Flutter
import Foundation
// 锁屏 / 控制中心卡片由 audio_service 统一写 MPNowPlayingInfoCenter；
// 本文件只补它不写的队列字段，所以仍然需要 MediaPlayer 的常量。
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

  /// 当前活动里正在展示的曲目 id。
  ///
  /// 正常情况下等于 `activity.attributes.trackId`；但后台换歌时不能新建活动
  /// （ActivityKit 只允许前台 request），只能先把已有活动的内容更新成新歌，
  /// 这时属性里的 trackId 还是旧的。封面补图等异步逻辑按这个字段判断是否
  /// 还是当前曲目，不能再看 attributes。
  private var presentedTrackId: String?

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
      guard let self else { return }
      // 冷启动时 App 还没 active，那一刻问不了通知权限（见
      // ensureNotificationAuthorization），回到前台补问一次。
      if Self.needsAuthorizationRequest {
        Self.ensureNotificationAuthorization()
      }
      guard let pending = self.pendingStart else { return }
      self.pendingStart = nil
      if let error = self.performStart(pending) {
        CyShineNativeLog.write(
          "live-activity",
          "回到前台补发起失败: \(Self.describe(error)) | \(Self.diagnostics())"
        )
      }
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
      applyStart(args, result: result)

    case "update":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "INVALID_ARGS", message: "缺少参数", details: nil))
        return
      }
      let applied = applyUpdate(args)
      result(applied)

    case "end":
      endActivity(policy: .immediate)
      pendingStart = nil
      // 锁屏 / 控制中心的卡片不在这里清：它归 audio_service 的 stop() 管。
      // 两个写入方都去动 nowPlayingInfo，会出现「停了又回来」的幽灵卡片。
      result(nil)

    // ★ 锁屏 / 控制中心的「正在播放」资格自检 + 主信息兜底。
    //
    //   卡片本身仍由 audio_service 写（单一写入方），这里只做两件它做不到的事：
    //   ① 把音频会话校正成非混音的 .playback 并激活（苹果规定这是成为
    //      Now Playing App 的前提之一）；
    //   ② 它一个字都没写进来时，用同一份播放载荷补一条完整字典。
    //   正常路径下（标题与时长都在）它一行都不动。详见 CyShineNowPlaying.swift。
    case "ensureNowPlaying":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "INVALID_ARGS", message: "缺少参数", details: nil))
        return
      }
      let mix = (args["mixWithOthers"] as? Bool) ?? false
      var out = CyShineNowPlaying.ensure(args, mixWithOthers: mix)
      out["queueApplied"] = supplementQueueInfo(args)
      result(out)

    // ★ 只补队列字段，不写整张卡片。
    //
    //   卡片本身（标题 / 歌手 / 时长 / 封面 / 进度 / 播放态）由 audio_service
    //   通过 MPNowPlayingInfoCenter 统一写入，这是 Apple 规范要求的单一写入方。
    //   这个方法只补 audio_service 不支持的 MPNowPlayingInfoPropertyPlayback
    //   QueueIndex / QueueCount（CarPlay 的「第几首」）。
    case "nowPlaying":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "INVALID_ARGS", message: "缺少参数", details: nil))
        return
      }
      // false = 主信息还没写进来，Dart 侧会保留签名以便下一次状态推送重试。
      result(supplementQueueInfo(args))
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

  /// 冷启动时被跳过的那次「问通知权限」，等 App 真正 active 再补。
  ///
  /// ★ `main()` 在 `runApp` 之前就调了 `isSupported`，那一刻 App 还不是 active。
  ///   `requestAuthorization` 在这个时机不会弹窗，系统直接回 `granted=false`，
  ///   用户从头到尾没见过权限弹窗，却得到「通知=被拒绝 → areActivitiesEnabled=false」
  ///   → 设置里连「实时活动」这一项都不出现 → 看起来就是「不支持灵动岛」。
  private static var needsAuthorizationRequest = false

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
    // ★ 只在前台问。冷启动时 App 尚未 active（main() 在 runApp 之前就调到了这里），
    //   此时 requestAuthorization 不弹窗、直接回 granted=false，之后就永久
    //   「通知=被拒绝」——这是「灵动岛怎么都不出现」的一个真实成因。
    //   没 active 就记一笔，回到前台由 didBecomeActive 补问。
    guard UIApplication.shared.applicationState == .active else {
      guard needsAuthorizationRequest == false else { return }
      needsAuthorizationRequest = true
      CyShineNativeLog.write("live-activity", "App 未在前台，通知权限等回到前台再问")
      return
    }
    needsAuthorizationRequest = false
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

  // MARK: - 锁屏 / 控制中心的队列信息

  /// 只补 `MPNowPlayingInfoCenter` 里 `audio_service` 不写的两个队列字段。
  ///
  /// 为什么不再整条写：`audio_service` 的 darwin 插件本来就在写 nowPlayingInfo
  /// （标题 / 歌手 / 专辑 / 时长 / 封面 / 速率 / 进度）。两边各写一份完整字典
  /// 会互相覆盖 —— 它的字典没有队列信息，我们的字典没有专辑，锁屏上的字段
  /// 就会来回闪。Apple 的规范（Becoming a now playable app）要求**单一写入方**，
  /// 所以这里改成「读—改—写」，而且只碰这两个键。
  ///
  /// 队列信息只影响 CarPlay / 车机上的「第几首」，锁屏与控制中心不显示，
  /// 所以被 audio_service 下一次整条重写覆盖掉也不影响主界面；换歌时再补一次。
  /// 返回 false 表示「主信息还没来，稍后再试」——Dart 侧据此不要缓存去重签名。
  @discardableResult
  private func supplementQueueInfo(_ args: [String: Any]) -> Bool {
    let queueCount = (args["queueCount"] as? NSNumber)?.intValue ?? 0
    guard queueCount > 0 else { return true }
    let center = MPNowPlayingInfoCenter.default()
    // 还没有主信息时什么都不做：绝不抢先造一条只有队列号的空卡片。
    guard var info = center.nowPlayingInfo,
          info[MPMediaItemPropertyTitle] != nil else {
      CyShineNativeLog.write("now-playing", "主信息尚未写入，队列号稍后补")
      return false
    }
    let rawIndex = (args["queueIndex"] as? NSNumber)?.intValue ?? 0
    info[MPNowPlayingInfoPropertyPlaybackQueueCount] = queueCount
    info[MPNowPlayingInfoPropertyPlaybackQueueIndex] =
      min(max(rawIndex, 0), queueCount - 1)
    center.nowPlayingInfo = info
    return true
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

  /// 拿到仍然有效的活动。系统到 8 小时上限 / 用户从锁屏划掉后，
  /// `activity` 引用还在但 `activity.update` 已经什么都不做 —— 不清掉的话
  /// 之后所有更新都会打在死活动上，灵动岛再也不出现。
  private func currentActivity() -> Activity<CyShineActivityAttributes>? {
    guard let activity else { return nil }
    if activity.activityState == .ended || activity.activityState == .dismissed {
      CyShineNativeLog.write("live-activity", "活动已结束或被划掉，准备重建")
      self.activity = nil
      presentedTrackId = nil
      return nil
    }
    return activity
  }

  /// 真正发起活动。返回 nil 表示成功（包括「已记为待发起」）。
  private func performStart(_ args: [String: Any]) -> Error? {
    guard let trackId = args["trackId"] as? String, !trackId.isEmpty else {
      return NSError(domain: "CyShineLiveActivity", code: 1,
                     userInfo: [NSLocalizedDescriptionKey: "缺少 trackId"])
    }

    // 队列位置先补上；卡片主信息由 audio_service 写。
    supplementQueueInfo(args)

    // 同一首歌重复 start 时退化成 update，避免灵动岛上出现两条。
    if let current = currentActivity(), current.attributes.trackId == trackId {
      pendingStart = nil
      applyContent(args, to: current, trackId: trackId)
      return nil
    }

    // ★ 后台换歌（自动下一首、锁屏点下一首、控制中心切歌）不能先把旧活动
    //   结束再 request：ActivityKit 只允许前台新建活动，request 会失败，
    //   灵动岛直接消失，而锁屏播放卡片由 audio_service 写，看起来一切正常。
    //   这里先把已有活动的内容更新成新歌（界面只读 ContentState，不读
    //   attributes 里的 trackId），等回到前台再按新 trackId 重建。
    guard UIApplication.shared.applicationState == .active else {
      pendingStart = args
      if let current = currentActivity() {
        applyContent(args, to: current, trackId: trackId)
        resolveArtworkForCurrent(args)
      }
      CyShineNativeLog.write(
        "live-activity",
        "App 不在前台：已记为待发起；当前活动先更新内容 track=\(trackId)"
      )
      return nil
    }
    pendingStart = nil

    endActivity(policy: .immediate)

    let payload = Self.payload(from: args)
    let attributes = CyShineActivityAttributes(trackId: trackId)
    do {
      activity = try Activity.request(
        attributes: attributes,
        content: ActivityContent(state: payload, staleDate: Self.staleDate(for: payload)),
        pushType: nil
      )
      presentedTrackId = trackId
    } catch {
      NSLog("[live-activity] 启动失败: \(error.localizedDescription)")
      CyShineNativeLog.write("live-activity", "发起失败: \(Self.describe(error)) | \(Self.diagnostics())")
      activity = nil
      presentedTrackId = nil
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

  /// 把一份播放载荷写进已有活动。返回是否成功发出（失败只记日志）。
  private func applyContent(
    _ args: [String: Any],
    to activity: Activity<CyShineActivityAttributes>,
    trackId: String?
  ) {
    if let trackId, !trackId.isEmpty {
      presentedTrackId = trackId
    }
    let payload = Self.payload(from: args)
    let content = ActivityContent(state: payload, staleDate: Self.staleDate(for: payload))
    Task { @MainActor in
      await activity.update(content)
    }
    writeSharedState(args: args, artworkPath: payload.artworkPath)
  }

  /// 返回 false 表示这次更新没有落地（Dart 会清掉去重签名重试）。
  private func applyUpdate(_ args: [String: Any]) -> Bool {
    // 队列位置跟着更新一次（卡片主信息仍由 audio_service 写）。
    supplementQueueInfo(args)

    guard let current = currentActivity() else {
      // 活动已经不在（用户划掉了 / 系统回收了）—— 当作一次新的发起。
      return performStart(args) == nil
    }
    // 换歌了就走 start 的路径（前台会重建活动；后台只更新内容并记待发起）
    if let trackId = args["trackId"] as? String,
       !trackId.isEmpty,
       trackId != presentedTrackId {
      return performStart(args) == nil
    }
    applyContent(
      args,
      to: current,
      trackId: presentedTrackId ?? current.attributes.trackId
    )
    return true
  }

  /// 实时活动的「过期时刻」。
  ///
  /// Apple 要求给一个 staleDate：过了这个点系统会把活动标成过期（锁屏上仍留着，
  /// 直到 8 小时的硬上限）。以前给的是 nil —— App 崩溃或被系统杀掉后，灵动岛会
  /// 永远挂在上一首歌上，用户只能手动划掉。按「剩余时长 + 5 分钟」算，
  /// 时长未知（直播 / 还没解析出来）就保守给一小时。
  private static func staleDate(
    for state: CyShineActivityAttributes.ContentState
  ) -> Date {
    let now = Date()
    guard state.durationMs > 0 else { return now.addingTimeInterval(3600) }
    let remainMs = max(0, state.durationMs - state.positionMs)
    return now.addingTimeInterval(Double(remainMs) / 1000 + 300)
  }
  private func endActivity(policy: ActivityUIDismissalPolicy) {
    presentedTrackId = nil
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
        guard let activity = self.currentActivity(),
              self.presentedTrackId == trackId else { return }
        var state = Self.lastState ?? Self.emptyState()
        state.artworkPath = relative
        Self.lastState = state
        Task { @MainActor in
          // staleDate 必须跟着状态走：传 nil 等于「永不过期」，
          // 封面补完就把发起时设的过期时刻清掉了，App 被杀后灵动岛会一直挂着。
          await activity.update(
            ActivityContent(state: state, staleDate: Self.staleDate(for: state))
          )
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
