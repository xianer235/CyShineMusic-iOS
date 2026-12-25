// CyShineMusic —— 系统「正在播放」与桌面小组件的数据桥（主 App 侧）。
//
// 与 Dart 的契约（通道 `cy_shine_music/now_playing`）：
//   Dart → 原生：
//     ensureNowPlaying  主信息 / 音频会话自检（CyShineNowPlaying.ensure）+ 补队列号
//     nowPlaying        只补 MPNowPlayingInfoCenter 的队列位置（CarPlay 用）
//     widgetUpdate      {trackId,title,artist,playing,cover,headers}
//                       写桌面小组件数据 + 封面，并刷新时间线
//     widgetPlayback    {playing} 更新桌面小组件的播放 / 暂停状态
//
// 系统的灵动岛 / 锁屏 / 控制中心「正在播放」面板**完全由系统根据
// MPNowPlayingInfoCenter 与 MPRemoteCommandCenter 自己绘制**：主信息与远程
// 命令都归 audio_service 单一写入（见 docs/04 待办 19；按钮由
// PlaybackState.systemActions 启用）。这里只做它做不到的部分：
//   · 队列位置（QueueIndex / QueueCount）；
//   · 资格兜底自检（见 CyShineNowPlaying.swift）；
//   · 桌面小组件（WidgetKit）的共享数据与封面文件。
//
// ★ 不要再在这里新建 Live Activity / ActivityKit 卡片：App 自绘卡片与系统
//   「正在播放」面板重复，已整套删除（docs/04 第 61 条）。

import Flutter
import Foundation
import MediaPlayer
import UIKit
import WidgetKit

@available(iOS 13.0, *)
final class CyShineNowPlayingBridge: NSObject {

  static let channelName = "cy_shine_music/now_playing"
  static let appGroupIdentifier = "group.com.cyshine.music"

  private static let artworkDirectory = "artwork"
  private static let maxArtworkPixels: CGFloat = 256

  /// 当前桌面小组件展示的曲目与写入代次（异步下载封面时用代次防旧歌覆盖新歌）。
  private static var widgetTrackId = ""
  private static var widgetGeneration = 0

  /// 封面写盘串行队列。
  private static let artworkQueue = DispatchQueue(label: "com.cyshine.music.widget-artwork")

  private(set) static var shared: CyShineNowPlayingBridge?

  static func register(with messenger: FlutterBinaryMessenger) {
    let instance = CyShineNowPlayingBridge()
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak instance] call, result in
      instance?.handle(call, result: result)
    }
    shared = instance
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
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
      out["queueApplied"] = Self.supplementQueueInfo(args)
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
      result(Self.supplementQueueInfo(args))

    // 桌面小组件：曲目变化时写入标题 / 歌手 / 播放态并异步落封面。
    case "widgetUpdate":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "INVALID_ARGS", message: "缺少参数", details: nil))
        return
      }
      updateWidgetTrack(args)
      result(true)

    // 桌面小组件：只更新播放 / 暂停态（换歌之外的播放状态变化）。
    case "widgetPlayback":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "INVALID_ARGS", message: "缺少参数", details: nil))
        return
      }
      Self.writeSharedState(
        trackId: nil,
        title: nil,
        artist: nil,
        playing: (args["playing"] as? Bool) ?? false,
        artworkPath: nil,
        touchOnlyPlaying: true
      )
      Self.reloadWidgetTimelines()
      result(true)

    default:
      result(FlutterMethodNotImplemented)
    }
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
  private static func supplementQueueInfo(_ args: [String: Any]) -> Bool {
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

  // MARK: - 桌面小组件（App Group 共享数据）

  private func updateWidgetTrack(_ args: [String: Any]) {
    let trackId = (args["trackId"] as? String) ?? ""
    let title = (args["title"] as? String) ?? ""
    let artist = (args["artist"] as? String) ?? ""
    let playing = (args["playing"] as? Bool) ?? false
    let cover = (args["cover"] as? String) ?? ""
    let headers = (args["headers"] as? [String: Any])?
      .reduce(into: [String: String]()) { acc, e in
        acc[e.key] = String(describing: e.value)
      } ?? [:]

    Self.widgetTrackId = trackId
    Self.widgetGeneration += 1
    let generation = Self.widgetGeneration

    // 先写入文字信息并清空旧封面（换歌不该先挂上一首的图），封面下载完再补。
    Self.writeSharedState(
      trackId: trackId,
      title: title,
      artist: artist,
      playing: playing,
      artworkPath: nil,
      touchOnlyPlaying: false
    )
    Self.reloadWidgetTimelines()

    guard !trackId.isEmpty else { return }
    Task.detached(priority: .utility) {
      let relative = Self.artworkQueue.sync {
        Self.storeArtwork(trackId: trackId, cover: cover, headers: headers)
      }
      guard let relative else { return }
      await MainActor.run {
        guard Self.widgetGeneration == generation, Self.widgetTrackId == trackId else { return }
        UserDefaults(suiteName: Self.appGroupIdentifier)?
          .set(relative, forKey: "widget.artworkFile")
        Self.reloadWidgetTimelines()
      }
    }
  }

  /// 写入桌面小组件读取的 UserDefaults 键（与 ios/CyShineMusicWidget/CyShineHomeWidget.swift
  /// 的 `CyShineWidgetKey` 对齐）。
  ///
  /// `touchOnlyPlaying = true` 只改播放态，不碰标题 / 歌手 / 封面（曲目没变）。
  private static func writeSharedState(
    trackId: String?,
    title: String?,
    artist: String?,
    playing: Bool,
    artworkPath: String?,
    touchOnlyPlaying: Bool
  ) {
    guard let defaults = UserDefaults(suiteName: Self.appGroupIdentifier) else { return }
    if !touchOnlyPlaying {
      defaults.set(trackId ?? "", forKey: "widget.trackId")
      defaults.set(title ?? "", forKey: "widget.title")
      defaults.set(artist ?? "", forKey: "widget.artist")
      defaults.set(artworkPath ?? "", forKey: "widget.artworkFile")
    }
    defaults.set(playing, forKey: "widget.playing")
    defaults.set(Date().timeIntervalSince1970, forKey: "widget.updatedAt")
  }

  private static func reloadWidgetTimelines() {
    if #available(iOS 14.0, *) {
      WidgetCenter.shared.reloadAllTimelines()
    }
  }

  // MARK: - 封面

  /// 把封面落到 App Group 容器，返回相对路径。
  ///
  /// 容器不可用（没开 App Groups 能力）、没有封面地址、下载/解码失败，或图片本身
  /// 是空白/纯黑/几乎全透明（拿不到封面时上游偶尔会回这种占位图）都返回 nil ——
  /// 调用方保持 `artworkFile` 为空，UI 统一显示默认封面，不会再出现「黑色块 / 黑条」。
  ///
  /// ★ 文件名按曲目 id 生成（不共用 current.jpg）：封面是异步下载的，快速换歌时
  ///   两个任务会并发；共用一个文件会被旧歌的下载结果覆盖新歌封面。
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
    guard isUsableArtwork(image) else {
      CyShineNativeLog.write(
        "widget",
        "封面为空白/纯黑/过小图片，改用默认封面 track=\(trackId)"
      )
      return nil
    }
    guard let scaled = downscale(image, maxPixels: maxArtworkPixels),
          let jpeg = scaled.jpegData(compressionQuality: 0.82) else { return nil }

    let directory = base.appendingPathComponent(artworkDirectory, isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let name = artworkFileName(for: trackId)
    let file = directory.appendingPathComponent(name)
    guard (try? jpeg.write(to: file, options: .atomic)) != nil else { return nil }

    // 清理一天前的旧封面文件（每个曲目一份，避免容器无限增长；保留新写入的）。
    let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
    let contents = (try? FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
    )) ?? []
    for url in contents where url.lastPathComponent != name {
      let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
        .contentModificationDate
      if let modified, modified < cutoff {
        try? FileManager.default.removeItem(at: url)
      }
    }
    return "\(artworkDirectory)/\(name)"
  }

  /// 由曲目 id 生成稳定的文件名：前 32 个安全字符 + FNV-1a 哈希，避免冲突与超长。
  private static func artworkFileName(for trackId: String) -> String {
    var hash: UInt64 = 14695981039346656037
    for byte in trackId.utf8 {
      hash ^= UInt64(byte)
      hash = hash &* 1099511628211
    }
    let safe = trackId.replacingOccurrences(
      of: "[^A-Za-z0-9_-]",
      with: "_",
      options: .regularExpression
    )
    let prefix = safe.prefix(32)
    return "art-\(prefix)-\(String(hash, radix: 16)).jpg"
  }

  /// 判断图片是否像一张真封面：过小、几乎全透明、纯黑或近似单色空白都判为不可用。
  private static func isUsableArtwork(_ image: UIImage) -> Bool {
    guard let cgImage = image.cgImage else { return false }
    let width = cgImage.width
    let height = cgImage.height
    guard width >= 16, height >= 16 else { return false }

    let side = 16
    var pixels = [UInt8](repeating: 0, count: side * side * 4)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard let context = CGContext(
        data: buffer.baseAddress,
        width: side,
        height: side,
        bitsPerComponent: 8,
        bytesPerRow: side * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ) else { return false }
      context.interpolationQuality = .low
      context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
      return true
    }
    guard drawn else { return true }

    let total = side * side
    var opaque = 0
    var minLuma = 255
    var maxLuma = 0
    var sumLuma = 0
    for index in stride(from: 0, to: pixels.count, by: 4) {
      let alpha = Int(pixels[index + 3])
      if alpha > 16 { opaque += 1 }
      let luma = (Int(pixels[index]) * 299
        + Int(pixels[index + 1]) * 587
        + Int(pixels[index + 2]) * 114) / 1000
      minLuma = min(minLuma, luma)
      maxLuma = max(maxLuma, luma)
      sumLuma += luma
    }
    if opaque * 10 < total { return false }          // 几乎全透明
    if maxLuma < 12 { return false }                 // 纯黑
    let average = sumLuma / total
    if maxLuma - minLuma < 6 && average < 24 { return false }  // 近似单色深黑
    return true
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
}
