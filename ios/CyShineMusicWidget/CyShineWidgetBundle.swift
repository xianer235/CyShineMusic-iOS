// Widget Extension 的入口：桌面小组件。
//
// 系统的灵动岛 / 锁屏 / 控制中心「正在播放」面板由系统根据
// MPNowPlayingInfoCenter 自己绘制，不需要在这里放 ActivityKit 的实时活动。

import SwiftUI
import WidgetKit

@main
struct CyShineMusicWidgetBundle: WidgetBundle {
    var body: some Widget {
        // 桌面小组件
        CyShineHomeWidget()
    }
}
