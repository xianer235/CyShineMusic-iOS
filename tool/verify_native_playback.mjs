// 原生播放面板 / 桌面小组件构建的防回归检查。
//
// 背景：
//   · 系统「正在播放」面板（灵动岛 / 锁屏 / 控制中心）由 audio_service 单一写入
//     MPNowPlayingInfoCenter，并用 PlaybackState.systemActions 启用按钮；
//     这里守住「上一首 / 下一首 + 进度拖动 / 循环 / 随机 / 长按快进退」都在，
//     且不得启用 rewind / fastForward（会顶掉上一首 / 下一首，2026-12-26 踩过）。
//   · App 曾经自建过一套 ActivityKit 实时活动卡片，与系统面板重复，已整套
//     删除（docs/04 第 61 条）。这里防止 ActivityKit 代码被重新带回来；
//     但主 App Info.plist 的 NSSupportsLiveActivities 必须保留（系统播放面板
//     上灵动岛要用，见 2026-12-26 日志定位）。
//   · Widget Extension 是手工 swiftc 编译的：入口点必须保留
//     -Xlinker -e -Xlinker _NSExtensionMain 与 -Xlinker -u -Xlinker _main。
//
// 用法：node tool/verify_native_playback.mjs

import { existsSync, readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const read = (rel) => readFileSync(join(root, rel), 'utf8');

const failures = [];

// ① 系统播放控件的按钮：上一首 / 下一首 + 进度拖动 / 循环 / 随机 / 长按快进退；
//    不得启用 rewind / fastForward（iOS 会用「后退 / 前进 15 秒」顶掉上一首 / 下一首）。
const handler = read('lib/features/player/player_audio_handler.dart');
const systemActionsMatch = handler.match(/systemActions:\s*hasItem\s*\?[\s\S]*?:\s*const\s*\{\}/);
if (!systemActionsMatch) {
  failures.push('player_audio_handler.dart 里找不到 systemActions 块');
} else {
  for (const action of [
    'MediaAction.seek',
    'MediaAction.seekForward',
    'MediaAction.seekBackward',
    'MediaAction.setRepeatMode',
    'MediaAction.setShuffleMode',
  ]) {
    if (!systemActionsMatch[0].includes(action)) {
      failures.push(
        `player_audio_handler.dart 的 systemActions 缺少 ${action} —— ` +
          '系统播放面板会少按钮（进度拖动 / 长按快进退 / 循环 / 随机）。'
      );
    }
  }
  for (const action of ['MediaAction.rewind', 'MediaAction.fastForward']) {
    if (systemActionsMatch[0].includes(action)) {
      failures.push(
        `player_audio_handler.dart 的 systemActions 又加了 ${action} —— ` +
          'iOS 锁屏 / 控制中心会用「后退 / 前进 15 秒」顶掉上一首 / 下一首，别加回来。'
      );
    }
  }
}
for (const control of ['MediaControl.skipToPrevious', 'MediaControl.skipToNext']) {
  if (!handler.includes(control)) {
    failures.push(
      `player_audio_handler.dart 的 controls 缺少 ${control} —— 锁屏 / 灵动岛要的是上一首 / 下一首。`
    );
  }
}
if (/fastForwardInterval:\s*/.test(handler) || /rewindInterval:\s*/.test(handler)) {
  failures.push(
    'player_audio_service_config 不应再设 fastForwardInterval / rewindInterval —— ' +
      '它们只服务已撤掉的 15 秒快进退。'
  );
}

// ② Dart 与原生通道名、方法名一致
const service = read('lib/features/player/now_playing_service.dart');
const bridge = read('ios/Runner/CyShineNowPlayingBridge.swift');
// 注释里出现 MPRemoteCommandCenter 只是在说明「归 audio_service 管」，先剥掉注释再查实际用法。
const bridgeCode = bridge.replace(/\/\/[^\n]*/g, ' ').replace(/\/\*[\s\S]*?\*\//g, ' ');
if (!service.includes("'cy_shine_music/now_playing'")) {
  failures.push('now_playing_service.dart 的通道名不是 cy_shine_music/now_playing');
}
if (!bridge.includes('"cy_shine_music/now_playing"')) {
  failures.push('CyShineNowPlayingBridge.swift 的通道名不是 cy_shine_music/now_playing');
}
for (const method of ['ensureNowPlaying', 'nowPlaying', 'widgetUpdate', 'widgetPlayback']) {
  if (!service.includes(`'${method}'`)) {
    failures.push(`now_playing_service.dart 没有调用 ${method}`);
  }
  if (!bridge.includes(`case "${method}"`)) {
    failures.push(`CyShineNowPlayingBridge.swift 没有处理 case "${method}"`);
  }
}

// ③ App 自建实时活动必须保持已删除状态
for (const removed of [
  'lib/features/player/live_activity_service.dart',
  'ios/Runner/CyShineLiveActivityBridge.swift',
  'ios/CyShineMusicWidget/CyShineLiveActivityWidget.swift',
  'ios/CyShineMusicWidget/CyShineActivityAttributes.swift',
]) {
  if (existsSync(join(root, removed))) {
    failures.push(`${removed} 又出现了 —— App 自建实时活动卡片已删除，别再恢复`);
  }
}
if (!existsSync(join(root, 'ios/Runner/CyShineNowPlayingBridge.swift'))) {
  failures.push('ios/Runner/CyShineNowPlayingBridge.swift 缺失（系统 Now Playing 与桌面小组件的数据桥）');
}
for (const rel of [
  'ios/Runner/CyShineNativePlugin.swift',
  'ios/Runner/CyShineNowPlayingBridge.swift',
  'ios/Runner/CyShineNowPlaying.swift',
]) {
  const text = read(rel);
  if (/import\s+ActivityKit|Activity<|Activity\.request/.test(text)) {
    failures.push(`${rel} 又引用了 ActivityKit —— App 不应再自建实时活动`);
  }
}
if (/MPRemoteCommandCenter/.test(bridgeCode)) {
  failures.push(
    'CyShineNowPlayingBridge.swift 不应注册 / 操作 MPRemoteCommandCenter —— ' +
      '远程命令归 audio_service 单一写入方（双写会互相覆盖、把拖动进度关掉）。'
  );
}

// ④ Info.plist：主 App 必须声明支持实时活动（系统「正在播放」在灵动岛上
//    显示要用），但自建卡片的深链与扩展侧的实时活动配置不应回来。
const runnerPlist = read('ios/Runner/Info.plist');
const widgetPlist = read('ios/CyShineMusicWidget/Info.plist');
if (!/<key>NSSupportsLiveActivities<\/key>\s*<true\s*\/>/.test(runnerPlist)) {
  failures.push(
    'ios/Runner/Info.plist 缺少 NSSupportsLiveActivities —— ' +
      'iOS 26/27 上系统「正在播放」面板要在灵动岛显示需要它（App 不再自建卡片，但这个声明必须留）'
  );
}
if (runnerPlist.includes('cyshinemusic')) {
  failures.push('ios/Runner/Info.plist 还残留 cyshinemusic 深链（自建卡片已删除）');
}
if (widgetPlist.includes('NSSupportsLiveActivities') || widgetPlist.includes('cyshinemusic')) {
  failures.push('ios/CyShineMusicWidget/Info.plist 还残留实时活动 / 深链配置（扩展只做桌面小组件）');
}
if (!/FlutterDeepLinkingEnabled<\/key>\s*<false\s*\/>/.test(runnerPlist)) {
  failures.push('ios/Runner/Info.plist 的 FlutterDeepLinkingEnabled 应保持 false，避免外部 URL 被当成页面路由');
}

// ⑤ Widget Extension 构建红线
const widgetBuild = read('tool/build_widget_extension.sh');
if (!widgetBuild.includes('-Xlinker -e -Xlinker _NSExtensionMain')) {
  failures.push('build_widget_extension.sh 缺少 "-Xlinker -e -Xlinker _NSExtensionMain"');
}
if (!widgetBuild.includes('-Xlinker -u -Xlinker _main')) {
  failures.push('build_widget_extension.sh 缺少 "-Xlinker -u -Xlinker _main"');
}
for (const src of ['CyShineHomeWidget.swift', 'CyShineDefaultArtwork.swift', 'CyShineWidgetBundle.swift']) {
  if (!widgetBuild.includes(src)) {
    failures.push(`build_widget_extension.sh 没有编译 ${src}`);
  }
}
if (/ActivityKit|CyShineLiveActivityWidget|CyShineActivityAttributes/.test(widgetBuild)) {
  failures.push('build_widget_extension.sh 还带着实时活动的源码或 ActivityKit 链接参数');
}
if (!/<key>UIDeviceFamily<\/key>/.test(widgetPlist)) {
  failures.push('ios/CyShineMusicWidget/Info.plist 缺少 UIDeviceFamily —— 扩展可能不被系统加载');
}

// ⑥ 混音开关归 Dart 的 audio_session 单一管理：
//    BASS 默认 BASS_CONFIG_IOS_SESSION = MIX，BASS_Init 会把 AVAudioSession 改回
//    Playback + mixWithOthers，冲掉设置里关掉的「允许与其他 APP 共同播放」。
//    插件必须在 BASS_Init 之前置 DISABLE，且不得自己 setCategory。
const bassPlugin = read('packages/bass_player/ios/Classes/BassPlayerPlugin.swift');
const disableIndex = bassPlugin.indexOf('BASS_IOS_SESSION_DISABLE');
const initIndex = bassPlugin.indexOf('BASS_Init(');
if (disableIndex < 0 || (initIndex >= 0 && disableIndex > initIndex)) {
  failures.push(
    'BassPlayerPlugin.swift 必须在 BASS_Init 之前置 BASS_IOS_SESSION_DISABLE —— ' +
      'BASS_Init 默认会把会话改成 mixWithOthers，导致「允许与其他 APP 共同播放」关掉也照样混音'
  );
}
if (/\.setCategory\s*\(/.test(bassPlugin)) {
  failures.push(
    'BassPlayerPlugin.swift 不得自己 setCategory —— 音频会话类别 / 混音选项归 Dart audio_session 管理'
  );
}

// ---- 输出 ----
if (failures.length) {
  console.error(`✗ ${failures.length} 项不通过：\n`);
  failures.forEach((f, i) => console.error(`  ${i + 1}. ${f}\n`));
  process.exit(1);
}
console.log('✓ 全部通过：系统播放控件按钮齐全、无自建实时活动残留、扩展构建参数完整。');
