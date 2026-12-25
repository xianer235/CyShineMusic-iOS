// CyShineMusic 灵动岛（实时活动）+ 锁屏播放卡片。
//
// 灵动岛 UI 本身是 iOS 16.1 起的，但主 App 侧发起/更新/结束活动用的
// `Activity.request/update/end` 与 `ActivityContent` 是 **16.2** 才有的。
// 两端必须同一个门槛，否则会出现「UI 能编译、桥接编译不过」，这里统一按 16.2。
// 主 App 侧由 ios/Runner/CyShineLiveActivityBridge.swift 负责 start/update/end。

import ActivityKit
import SwiftUI
import UIKit
import WidgetKit

/// 打开 App 的深链。主 App 在 Info.plist 里注册了 `cyshinemusic` scheme，
/// AppDelegate / SceneDelegate 收到后转给 Dart 处理（见 CyShineLiveActivityBridge）。
private let openPlayerURL = URL(string: "cyshinemusic://player")
private let toggleURL = URL(string: "cyshinemusic://player/toggle")
private let previousURL = URL(string: "cyshinemusic://player/previous")
private let nextURL = URL(string: "cyshinemusic://player/next")
// 2026-12-25 补全的卡片按钮：收藏 / 切换播放模式 / 打开播放队列。
private let favoriteURL = URL(string: "cyshinemusic://player/favorite")
private let modeURL = URL(string: "cyshinemusic://player/mode")
private let queueURL = URL(string: "cyshinemusic://player/queue")
/// 拼 URL 失败时的占位（正常不会用到）：至少保证 Link 的目标非空。
private let fallbackURL = URL(string: "cyshinemusic://")!

@available(iOS 16.2, *)
struct CyShineLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CyShineActivityAttributes.self) { context in
            // 锁屏 / 通知中心上的卡片
            CyShineLockScreenView(context: context)
                .activityBackgroundTint(Color(red: 0.08, green: 0.08, blue: 0.09))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(openPlayerURL)
        } dynamicIsland: { context in
            // ★ 展开态布局（2026-12-25 定版，别改回左右分列、也别改居中）：
            //   ① 参照系统「正在播放」和 QQ音乐 / 网易云的展开卡片：封面在左，
            //      歌名/歌手**紧挨封面右侧**（整组靠左对齐），下方是占满宽度的
            //      进度条和居中的上一首 / 播放暂停 / 下一首。
            //      以前封面放 leading、歌名放 trailing，两侧各占半宽、中间空一大块；
            //      试过放 center 居中一行，整块看着像居中的小标签，也不好看。
            //      只用 leading + bottom，**不要同时声明 leading / trailing / center**：
            //      三块会互相抢宽度，把中间挤成 0 宽、整块塌成黑带。
            //   ② 区域里不许写 `.frame(maxWidth: .infinity)`：展开区宽度由系统
            //      给定，请求无限宽会让布局求解失败，同样塌成 0 高。
            //   ③ 前景色一律显式给白色系，不依赖系统继承 —— 一旦继承到黑色，
            //      黑底黑字看起来就是「没有内容」。
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    // 封面 + 歌名/歌手紧挨着排成一组，靠左
                    HStack(spacing: 10) {
                        CyShineArtwork(context: context, size: 46, corner: 11)
                        CyShineTrackText(context: context)
                    }
                    .padding(.leading, 2)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 7) {
                        // 时长未解析出来时也占住 4pt：否则内容从「只有按钮」
                        // 变成「进度条+按钮」时展开区高度跳变，系统会把它压窄/错位。
                        Group {
                            if context.state.durationMs > 0 {
                                CyShineProgressBar(context: context, live: false)
                            } else {
                                Color.clear
                            }
                        }
                        .frame(height: 4)
                        CyShineTransportButtons(
                            state: context.state,
                            tint: .white,
                            iconSize: 22
                        )
                    }
                    .padding(.horizontal, 6)
                    .padding(.top, 2)
                }
            } compactLeading: {
                // 紧凑态左侧：小封面（拿不到就显示音符占位）
                CyShineArtwork(context: context, size: 20, corner: 5)
                    .frame(width: 20, height: 20)
            } compactTrailing: {
                // 紧凑态右侧：播放中的波形 / 暂停图标
                Image(systemName: context.state.playing ? "waveform" : "pause.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(context.state.playing ? Color.green : Color.white.opacity(0.7))
                    .frame(width: 20, height: 20)
            } minimal: {
                // 最小态：只放一个音符，避免和别的活动挤在一起时太乱
                Image(systemName: "music.note")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.green)
                    .frame(width: 20, height: 20)
            }
            .keylineTint(.green)
            .widgetURL(openPlayerURL)
        }
    }
}

// MARK: - 锁屏卡片

/// 锁屏 / 通知中心里的实时活动卡片。
///
/// 显示封面、歌名、歌手、进度，以及补全后的整排控制按钮（模式 / 收藏 /
/// 上一首 / 播放暂停 / 下一首 / 队列，见 `CyShineTransportButtons`）。
/// 注意：这张卡片只有用户打开 App 设置里的「灵动岛播放卡片」开关后才会出现；
/// 默认关闭时锁屏与灵动岛全部交给系统自带的「正在播放」面板。
@available(iOS 16.2, *)
private struct CyShineLockScreenView: View {
    let context: ActivityViewContext<CyShineActivityAttributes>

    var body: some View {
        HStack(spacing: 12) {
            CyShineArtwork(context: context, size: 56, corner: 14)

            VStack(alignment: .leading, spacing: 3) {
                Text(context.state.title.isEmpty ? "栖弦" : context.state.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(context.state.artist)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
                if context.state.durationMs > 0 {
                    HStack(spacing: 6) {
                        CyShineProgressBar(context: context, live: true)
                        Text(context.state.remainingText(at: Date()))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.75))
                            .frame(minWidth: 32, alignment: .trailing)
                    }
                    .padding(.top, 2)
                }
                CyShineTransportButtons(
                    state: context.state,
                    tint: .white,
                    iconSize: 21
                )
                .padding(.top, 5)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
    }
}

// MARK: - 复用组件

/// 封面。优先读 App Group 共享容器里的文件；拿不到（没有封面 / 下载失败 /
/// 没开 App Groups 能力）就回退到统一的默认封面 —— 灵动岛、锁屏卡片、
/// 桌面小组件都用同一张，不会再出现空的黑色块。
@available(iOS 16.2, *)
private struct CyShineArtwork: View {
    let context: ActivityViewContext<CyShineActivityAttributes>
    let size: CGFloat
    let corner: CGFloat

    private var image: UIImage? {
        CyShineSharedArtwork.load(relativePath: context.state.artworkPath)
    }

    var body: some View {
        Group {
            if let image {
                // 先定死 20/46pt 再裁切：以前 aspectRatio(.fill) 后不加 clipped，
                // 封面会按自身比例画出格子外，紧凑态看起来就是内容溢出 / 错位。
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.medium)
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipped()
            } else {
                CyShineDefaultArtwork(size: size, corner: corner)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

/// 展开态的歌名 / 歌手（紧跟封面右侧，整组靠左，像系统「正在播放」）。
///
/// 刻意**不加 `.frame(maxWidth:)`**：展开区宽度由系统给定，请求无限宽会让
/// 整个展开区塌成 0 高（现象是「点开只变宽、高度不涨、一片黑」）。
/// 宽度交给内容自然宽即可。
@available(iOS 16.2, *)
private struct CyShineTrackText: View {
    let context: ActivityViewContext<CyShineActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(context.state.title.isEmpty ? "未在播放" : context.state.title)
                // 固定字号，不跟系统动态字体放大：文字变高会顶出展开区，
                // 系统会把整个灵动岛压窄（偶发的高度不对 / 错位）。
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            if !context.state.artist.isEmpty {
                Text(context.state.artist)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
            }
        }
        .multilineTextAlignment(.leading)
    }
}

/// 进度条。
///
/// [live] 为 true 时用 `ProgressView(timerInterval:)` —— 系统自己推进，
/// 主 App 不需要每秒推更新（锁屏卡片用这一种）。
/// 灵动岛展开区用 false（静态值），因为展开区的尺寸求解比锁屏严格，
/// 定时进度条一旦算不出区间就会把整块布局带崩。Dart 侧本来就按 5 秒量化
/// 推送位置，静态值看着也是准的。
@available(iOS 16.2, *)
private struct CyShineProgressBar: View {
    let context: ActivityViewContext<CyShineActivityAttributes>
    var live: Bool = true

    var body: some View {
        Group {
            if live, context.state.playing {
                // ★ 两个端点必须用**同一个** now 算，否则 start/end 会各自
                //   取一次 Date()，极小概率拼出 upperBound < lowerBound 的区间，
                //   `ClosedRange` 构造会直接崩溃（扩展进程一崩，展开区就是黑的）。
                let now = Date()
                ProgressView(
                    timerInterval: context.state.playbackStart(at: now)
                        ... context.state.playbackEnd(at: now),
                    countsDown: false
                )
            } else {
                ProgressView(value: context.state.progress(at: Date()) ?? 0)
            }
        }
        .progressViewStyle(.linear)
        .tint(.green)
        .frame(height: 4)
    }
}

/// 卡片上的整排控制按钮：播放模式 / 收藏 / 上一首 / 播放暂停 / 下一首 / 队列。
///
/// 与播放页底部控制栏对齐（模式、上一首、播放、下一首、队列）并补上收藏，
/// 灵动岛展开区与锁屏卡片共用；按钮图标状态（爱心实心、模式图标、播放/暂停）
/// 来自 `ContentState`，由 Dart 侧随状态变化推送。
///
/// 用 `Link` 而不是 AppIntent：`Link` 在 iOS 16.2 就能用，点一下会打开 App
/// 并交给 Dart 执行（见 CyShineLiveActivityBridge 对 `cyshinemusic://` 的处理）。
/// 代价是会切到前台。
///
/// 横向尺寸：6 个按钮各 30pt + 5 个 8pt 间距 = 220pt，落在灵动岛展开区
///（约 350pt）与锁屏卡片文字列（约 250pt）里都放得下；按钮高度 28pt 与
/// 旧版三个传输键一致，**不会把展开区顶高**（高度塌陷是已知老坑，别加大）。
@available(iOS 16.2, *)
private struct CyShineTransportButtons: View {
    let state: CyShineActivityAttributes.ContentState
    let tint: Color
    let iconSize: CGFloat

    private var playbackModeSymbol: String {
        switch state.playbackModeName {
        case "shuffle": return "shuffle"
        case "repeatOne": return "repeat.1"
        default: return "list.number"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Link(destination: modeURL ?? fallbackURL) {
                Image(systemName: playbackModeSymbol)
                    .font(.system(size: iconSize * 0.7, weight: .semibold))
                    .frame(width: 30, height: 28)
                    .contentShape(Rectangle())
            }
            Link(destination: favoriteURL ?? fallbackURL) {
                Image(systemName: state.isFavorite ? "heart.fill" : "heart")
                    .font(.system(size: iconSize * 0.78, weight: .semibold))
                    .foregroundStyle(state.isFavorite ? Color.red : tint)
                    .frame(width: 30, height: 28)
                    .contentShape(Rectangle())
            }
            Link(destination: previousURL ?? fallbackURL) {
                Image(systemName: "backward.fill")
                    .font(.system(size: iconSize * 0.8, weight: .semibold))
                    .frame(width: 30, height: 28)
                    .contentShape(Rectangle())
            }
            Link(destination: toggleURL ?? fallbackURL) {
                Image(systemName: state.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: iconSize, weight: .bold))
                    .frame(width: 34, height: 28)
                    .contentShape(Rectangle())
            }
            Link(destination: nextURL ?? fallbackURL) {
                Image(systemName: "forward.fill")
                    .font(.system(size: iconSize * 0.8, weight: .semibold))
                    .frame(width: 30, height: 28)
                    .contentShape(Rectangle())
            }
            Link(destination: queueURL ?? fallbackURL) {
                Image(systemName: "music.note.list")
                    .font(.system(size: iconSize * 0.74, weight: .semibold))
                    .frame(width: 30, height: 28)
                    .contentShape(Rectangle())
            }
        }
        .foregroundStyle(tint)
    }
}

// MARK: - App Group 封面读取

/// 从 App Group 共享容器读封面。容器不可用时返回 nil（不报错）。
enum CyShineSharedArtwork {
    /// 必须与主 App 侧（CyShineLiveActivityBridge / MusicHomeWidgetPlugin）一致。
    static let appGroupIdentifier = "group.com.cyshine.music"

    static func containerURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)
    }

    static func load(relativePath: String?) -> UIImage? {
        guard let relativePath, !relativePath.isEmpty else { return nil }
        guard let base = containerURL() else { return nil }
        return UIImage(contentsOfFile: base.appendingPathComponent(relativePath).path)
    }
}
