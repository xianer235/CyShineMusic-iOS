// CyShineMusic 默认封面（占位图）。
//
// 什么时候用：曲目本来就没有封面、封面地址为空、下载/解码失败，或者上游给的
// 是空白 / 全透明 / 纯黑的占位图（主 App 侧 CyShineLiveActivityBridge 的
// isUsableArtwork 会判掉，不写入 App Group）。此时灵动岛、锁屏卡片、桌面
// 小组件统一显示这一张设计好的默认封面，而不是让封面区域空着 / 变成黑块。
//
// 纯代码绘制（SwiftUI 渐变 + SF Symbol）：不依赖资源目录，手工组装的 .appex
// 里也能稳定渲染 —— 之前手灌 Assets 的做法在 xcrun swiftc 的构建流程里不可用。

import SwiftUI

/// 栖弦默认封面：深绿渐变底 + 光斑 + 白色音符。
struct CyShineDefaultArtwork: View {
    /// 边长（正方向）。灵动岛紧凑态 20 / 展开态 46 / 锁屏卡片 56 / 桌面小组件 56。
    let size: CGFloat
    /// 圆角；不传时按尺寸自动取（小图标约 22%，封面约 25%）。
    var corner: CGFloat?

    private var resolvedCorner: CGFloat {
        corner ?? max(4, size * 0.24)
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.16, green: 0.80, blue: 0.48),
                    Color(red: 0.04, green: 0.56, blue: 0.30),
                    Color(red: 0.02, green: 0.36, blue: 0.22),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // 右上角光斑，让默认封面看起来是有设计感的图案而不是纯色块。
            Circle()
                .fill(Color.white.opacity(0.14))
                .frame(width: size * 0.78, height: size * 0.78)
                .offset(x: size * 0.28, y: -size * 0.30)

            // 左下角细环。
            Circle()
                .stroke(Color.white.opacity(0.16), lineWidth: max(1, size * 0.028))
                .frame(width: size * 0.54, height: size * 0.54)
                .offset(x: -size * 0.32, y: size * 0.32)

            Image(systemName: "music.note")
                .font(.system(size: size * 0.46, weight: .bold))
                .foregroundStyle(.white)
                .shadow(color: Color.black.opacity(0.18), radius: size * 0.04, y: size * 0.02)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: resolvedCorner, style: .continuous))
        .accessibilityHidden(true)
    }
}
