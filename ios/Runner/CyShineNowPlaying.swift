// 锁屏 / 控制中心「正在播放」的资格兜底。
//
// 为什么需要兜底 —— 苹果的硬性规定（《Becoming a now playable app》与
// WWDC22「Explore media metadata publishing and playback interactions」）：
//
//   一个 App 要被系统认成 Now Playing App，必须**同时**满足三件事：
//     ① AVAudioSession 用非混音类别（.playback，且不能带 .mixWithOthers）；
//     ② 至少注册了一条 MPRemoteCommandCenter 远程命令；
//     ③ MPNowPlayingInfoCenter 里有标题 / 时长 / 播放速率等信息。
//   少任何一条，锁屏与控制中心的播放卡片就不出现，而且**不报任何错**。
//   混音（①里的 mixWithOthers）时系统是**故意**不显示的，不是 bug。
//
// 本 App 把 ①②③ 全部交给 `audio_service` 写（单一写入方的约束，见
// docs/04-开发进度.md 待办 19）。问题在于它的失败全是静默的：
// `MediaItem.duration == null` 会被写进字典成 0（系统据此不画进度条）、
// 封面不是本地文件就不给 artwork、某个回调没跑到就整条不写。
//
// 所以这里补的是「可观测 + 可自愈」这一层：
//   · 会话没配成 .playback → 就地配正；
//   · 正在播但会话没激活 → 激活一次；
//   · **主信息一个字都没写进来** → 用我们手上的同一份数据补一条完整字典。
// 正常路径下 `audio_service` 已经写了（标题 + 时长都在），这里就一行都不动，
// 不会和它抢字典、也不会出现字段来回闪。

import AVFoundation
import Foundation
import MediaPlayer
import UIKit

enum CyShineNowPlaying {

  /// 与 CyShineLiveActivityBridge / Widget 扩展保持一致。
  static let appGroupIdentifier = "group.com.cyshine.music"

  /// 上一次真正补写时的签名，用来避免每 3 秒重复刷同一条日志。
  private static var lastRepairSignature: String?

  /// 确保「成为 Now Playing App」的三条前提，必要时补写主信息。
  ///
  /// - Parameters:
  ///   - args: 与 Live Activity 同一份播放载荷（title / artist / durationMs /
  ///     positionMs / playing / queueIndex / queueCount）。
  ///   - mixWithOthers: 用户在设置里开了「允许与其他 App 同时播放」。
  ///     开着时系统不会给卡片，这是用户的选择，这里只如实回报原因。
  /// - Returns: 给 Dart 侧记日志用的结果字典（不能放 nil）。
  static func ensure(_ args: [String: Any], mixWithOthers: Bool) -> [String: Any] {
    var out: [String: Any] = [:]
    let title = ((args["title"] as? String) ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines
    )
    let artist = (args["artist"] as? String) ?? ""
    let durationMs = (args["durationMs"] as? NSNumber)?.intValue ?? 0
    let positionMs = (args["positionMs"] as? NSNumber)?.intValue ?? 0
    let playing = (args["playing"] as? Bool) ?? false

    out["mixWithOthers"] = mixWithOthers
    out["commands"] = enabledRemoteCommandCount()

    if mixWithOthers {
      // 系统行为：混音时本 App 不会成为 Now Playing App。不去改用户的设置，
      // 只把原因回报清楚，免得用户以为代码没写。
      out["written"] = false
      out["reason"] = "mixWithOthers"
      out["session"] = sessionCategoryDescription()
      return out
    }

    out["session"] = ensureSession(playing: playing)

    let center = MPNowPlayingInfoCenter.default()
    let existing = center.nowPlayingInfo
    let existingTitle = (existing?[MPMediaItemPropertyTitle] as? String) ?? ""
    let existingDuration =
      ((existing?[MPMediaItemPropertyPlaybackDuration] as? NSNumber)?.doubleValue)
      ?? 0
    let canOfferDuration = durationMs > 0
    // 什么都不缺就不碰 —— 这是 audio_service 的正常路径。
    // 只缺时长、而我们也没有时长可给时不补：那不是它的错，补了也变不出进度条。
    let mainInfoPresent =
      !existingTitle.isEmpty && (existingDuration > 0 || !canOfferDuration)
    if mainInfoPresent || (existingTitle.isEmpty && title.isEmpty) {
      out["written"] = false
      out["mainInfo"] = mainInfoPresent
      return out
    }

    // ★ 读—改—写，而不是整条覆盖：audio_service 可能已经写了专辑、封面等
    //   我们不知道的字段，整条替换会把它们抹掉（待办 19 踩过这个坑）。
    var dict = existing ?? [:]
    var repaired = false
    if existingTitle.isEmpty, !title.isEmpty {
      dict[MPMediaItemPropertyTitle] = title
      dict[MPMediaItemPropertyArtist] = artist
      dict[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
      repaired = true
    }
    if canOfferDuration, existingDuration <= 0 {
      dict[MPMediaItemPropertyPlaybackDuration] = Double(durationMs) / 1000
      repaired = true
    }
    if repaired {
      // 位置与速率跟着对正，系统据此自己推进进度条。
      dict[MPNowPlayingInfoPropertyElapsedPlaybackTime] = Double(positionMs) / 1000
      dict[MPNowPlayingInfoPropertyPlaybackRate] = playing ? 1.0 : 0.0
      dict[MPNowPlayingInfoPropertyDefaultPlaybackRate] = playing ? 1.0 : 0.0
      if dict[MPMediaItemPropertyArtwork] == nil, let artwork = sharedArtwork() {
        dict[MPMediaItemPropertyArtwork] = artwork
      }
      applyQueueInfo(args, to: &dict)
      center.nowPlayingInfo = dict
    }

    out["written"] = repaired
    out["mainInfo"] = false
    out["duration"] = durationMs
    out["artwork"] = dict[MPMediaItemPropertyArtwork] != nil

    // 只在内容变化时留一行日志，避免每 3 秒一条。
    let signature = "\(title)|\(durationMs)|\(playing)|\(out["commands"] ?? 0)"
    if signature != lastRepairSignature {
      lastRepairSignature = signature
      CyShineNativeLog.write(
        "now-playing",
        "audio_service 未写入主信息，已补：title=\(title) 时长=\(durationMs)ms "
          + "播放=\(playing) 远程命令=\(out["commands"] ?? 0)项 "
          + "会话=\(out["session"] ?? "?")"
      )
    }
    return out
  }

  /// 远程命令只读不写：注册方是 audio_service（单一写入方）。
  /// 返回 0 说明它还没接管 —— 此时系统不会给卡片，日志里必须能看出来。
  private static func enabledRemoteCommandCount() -> Int {
    let center = MPRemoteCommandCenter.shared()
    return [
      center.playCommand,
      center.pauseCommand,
      center.togglePlayPauseCommand,
      center.nextTrackCommand,
      center.previousTrackCommand,
      center.changePlaybackPositionCommand,
    ].filter(\.isEnabled).count
  }

  private static func sessionCategoryDescription() -> String {
    let session = AVAudioSession.sharedInstance()
    return "\(session.category.rawValue)/\(session.categoryOptions.rawValue)"
  }

  /// 把会话配回「非混音的音乐播放」类别，并在真的在播时激活。
  /// 返回一句状态描述，直接进日志。
  private static func ensureSession(playing: Bool) -> String {
    let session = AVAudioSession.sharedInstance()
    if session.category != .playback || !session.categoryOptions.isEmpty {
      do {
        try session.setCategory(.playback, mode: .default, options: [])
      } catch {
        return "category_failed:\(error.localizedDescription)"
      }
    }
    if playing {
      do {
        try session.setActive(true)
      } catch {
        // 被别的 App 抢走（例如通话）时这里会失败，属于正常情况。
        return "active_failed:\(error.localizedDescription)"
      }
    }
    return "ok"
  }

  /// 封面复用灵动岛写进 App Group 的那张：同一条链路，不重复下载。
  private static func sharedArtwork() -> MPMediaItemArtwork? {
    guard
      let base = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: appGroupIdentifier
      )
    else { return nil }
    let file = base
      .appendingPathComponent("artwork", isDirectory: true)
      .appendingPathComponent("current.jpg")
    guard let image = UIImage(contentsOfFile: file.path) else { return nil }
    return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
  }

  /// 队列位置（CarPlay / 车机的「第几首」）。锁屏不显示，但补上不花代价。
  static func applyQueueInfo(_ args: [String: Any], to dict: inout [String: Any]) {
    let count = (args["queueCount"] as? NSNumber)?.intValue ?? 0
    guard count > 0 else { return }
    let index = (args["queueIndex"] as? NSNumber)?.intValue ?? 0
    dict[MPNowPlayingInfoPropertyPlaybackQueueCount] = count
    dict[MPNowPlayingInfoPropertyPlaybackQueueIndex] = min(max(index, 0), count - 1)
  }
}
