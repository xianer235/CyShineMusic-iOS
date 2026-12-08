<div align="center">
  <img src="./logo.png" width="112" alt="CyShineMusic Logo">
  <h1>栖弦 iOS · go-music-dl 客户端</h1>
  <p>把 CyShineMusic 移植到 iOS，音源换成自建的 go-music-dl，中间加一层 Go 网关</p>
  <p>
    <a href="https://github.com/xianer235/CyShineMusic-iOS/releases/latest"><img src="https://img.shields.io/github/v/release/xianer235/CyShineMusic-iOS?label=Release" alt="Release"></a>
    <a href="./LICENSE"><img src="https://img.shields.io/badge/License-MIT-yellow.svg" alt="MIT License"></a>
    <img src="https://img.shields.io/badge/iOS-16.2%2B-blue" alt="iOS 16.2+">
    <a href="https://github.com/xianer235/musicdl-gateway"><img src="https://img.shields.io/badge/需要-musicdl--gateway-green" alt="需要网关"></a>
  </p>
  <p>
    <a href="https://github.com/xianer235/CyShineMusic-iOS/releases/latest"><strong>下载 IPA</strong></a>
    ·
    <a href="https://github.com/xianer235/musicdl-gateway"><strong>网关仓</strong></a>
    ·
    <a href="./docs/README.md">方案文档</a>
    ·
    <a href="https://github.com/xianer235/CyShineMusic-iOS/issues">问题反馈</a>
  </p>
</div>

> **一句话**：搜全网 → 挑一首 → 直接听，或者让 NAS 把歌下载下来存着 → 以后从 App 里翻 NAS 的库听。iOS 上没有第二套东西，播放页、锁屏、灵动岛、桌面小组件都能用。

## 这是什么

三件事叠在一起，所以它有别于上游的几个仓储：

1. **App 本体**来自 [KevinllBin/CyShineMusic](https://github.com/KevinllBin/CyShineMusic) —— 一个 Flutter 写的 Android 音乐播放器，支持自定义音源脚本。本仓把这个项目**移植到了 iOS**：11 个 Android 专属的原生通道（播放内核、音源运行时、桌面小组件、标签读写等）全部用 Swift 1:1 复刻，Dart 业务层几乎原样复用。
2. **iOS 移植的起点**是 [chenweitian423/CyShineMusic-iOS](https://github.com/chenweitian423/CyShineMusic-iOS)。本仓在它之上继续开发。
3. **音源换成了 [go-music-dl](https://github.com/guohuiyuan/go-music-dl)** —— 一个自建的音乐搜索/下载服务。这带来一个硬限制：**必须先部署配套网关**（见下一节），App 才能拿得到歌。

换句话说：**它不是"又一个 iOS 移植"，而是"iOS 移植 + 直连自家 music-dl 的客户端"**。原来的自定义音源脚本在网关模式下不参与播放，App 从"自己解析音源"变成"只吃网关的 JSON"。

项目只做个人/家庭自用，不上架 App Store（内容性质过不了审核）。

## 三个仓库，缺一不可

| 仓库 | 角色 | 跑在哪 |
| --- | --- | --- |
| **[CyShineMusic-iOS](https://github.com/xianer235/CyShineMusic-iOS)**（本仓） | 手机 App：Flutter + iOS 原生（BASS 播放内核） | 你的 iPhone |
| **[musicdl-gateway](https://github.com/xianer235/musicdl-gateway)** | Go 网关：维护 music-dl 登录态、把 9 个网页解析成统一 JSON、代理音频流 | NAS / 一台常开的机器（Docker） |
| **[go-music-dl](https://github.com/guohuiyuan/go-music-dl)** | 真正的搜索抓取与下载入库 | 同上，与网关并列 |

```
  iPhone（本仓 App）        只吃 JSON，不解析网页，不直连 music-dl
        ↓
  musicdl-gateway（Go）    搜索/榜单/歌单/歌词/封面/音频流 统一出口
        ↓
  go-music-dl              抓取、下载、入库（不改它）
```

## 功能特色

### 找歌与播歌

- **多平台并行搜索**：单曲 / 歌单 / 专辑三个 tab，来源筛选与音质选择；结果行标出「已在 NAS」。
- **播放前预检 + 自动换源**：点播放先问网关能不能取到音源，原平台没有就自动换一个平台，并且**明确告诉你换了**（"网易云没有，已换成酷我"），不是偷偷换了。
- **说清楚"为什么播不了"**：全平台都取不到时给明确结论；连续跳歌失败会自动停下来，不无限跳；失败过的歌进 24 小时黑名单，顺序播放直接跳过。
- **列表自动探测可播性**：歌单/榜单/专辑打开后批量问网关每首能不能播，无源的标灰显示「暂无音源」，「播放全部」自动跳过——避免播到一半卡住。
- **BASS 播放内核**：原生音量、均衡器（iOS 没有 BASS_FX，用自研 biquad 实现）、倍速、定时关闭、播放模式、通用队列（拖拽排序 / 下一首播放 / 清空）。
- **歌词**：逐行高亮可点跳转，支持一行挂多个时间标签、行内逐字标签（酷狗 KRC 转 LRC 的常见形态）、翻译/音译。

### 存到 NAS，再当本地库听

- **存到 NAS**：单曲入队、整单一键、批量多选；下载中心看排队/进行中/完成的进度；失败原因翻译成人话（取不到音源 / 已存在 / 磁盘满 / 登录失效）。
- **NAS 音乐库**：库内分页浏览、本地搜索过滤、集合浏览、直接播放（不走抓取，秒开）、重新扫描。
- **记住哪些已经存过**：按「歌名 + 歌手 + 时长」跟 NAS 整库比对，列表里标出「已在 NAS」，批量存的时候自动跳过重复的。

### 离线到手机

- NAS 里的曲目挑着下到手机：串行队列（不跟 1 核 NAS 抢带宽）、`.partial` + Range 续传、切后台自动暂停回前台继续、启动时和磁盘对账、占用统计与批量清理。

### iOS 专属

- **灵动岛 / 锁屏实时活动 / 桌面小组件**：播放状态在系统层可见。
  - 前提：① 设置 → 栖弦 → 实时活动打开；② 灵动岛需要 iPhone 14 Pro 及以上，刘海屏只能在锁屏看。
  - ★ 前台运行 App 时不显示自己的实时活动，回桌面或锁屏再看。
  - 桌面小组件的真实数据依赖 App Groups（免费签名拿不到，会停在引导态，属预期）。
- **5 套应用图标**可切换（iOS 每次切换都会弹一次系统提示，绕不过）。
- 后台播放、锁屏/控制中心卡片、耳机线控、来电打断后手动恢复。

### 界面

- Material 3、浅色/深色/跟随系统、自定义主题色、封面取色模糊背景。
- 迷你播放条常驻底部 Dock，带**可拖动**的进度线；二级页统一下拉收起与左上返回。

> 截图见[附录](#附录上游-android-readme-原文)：Dart 层复用上游，界面基本一致，截图沿用上游的。

## ⚠️ 用之前必须先部署网关

**App 没有内置音源**。没配网关时它只能退回底座自带的平台 SDK（体验差、且拿不到 NAS 能力）；要完整用起来，下面这条链路必须先在 NAS 上跑起来。

1. 部署 **[go-music-dl](https://github.com/guohuiyuan/go-music-dl)**（本项目不改它，按它的文档起容器）。
2. 部署 **[musicdl-gateway](https://github.com/xianer235/musicdl-gateway)**，与 music-dl 并列，`docker compose up -d`；环境变量只填 `GATEWAY_TOKEN`、`MUSICDL_ADMIN_USERNAME`、`MUSICDL_ADMIN_PASSWORD` 三处。
3. App 首次启动填**网关地址** + **访问令牌**，点「测试连接」通过后进主界面。

部署细节、镜像地址（`ghcr.io/xianer235/musicdl-gateway`）、反代与端口都在网关仓的 README 里。接口约定见 [`docs/02-网关功能清单.md`](./docs/02-网关功能清单.md)，架构与取舍见 [`docs/03-技术方案.md`](./docs/03-技术方案.md)。

## 安装

### iOS（主要维护）

1. 到 [Releases](https://github.com/xianer235/CyShineMusic-iOS/releases/latest) 下载 `CyShineMusic-unsigned.ipa`（未签名）。
2. 用 **SideStore / AltStore** 侧载（免费证书 7 天有效，需续签）。
3. 设置 → 通用 → VPN 与设备管理 → 信任开发者证书。

**要求 iOS 16.2+**（实时活动 API 的下限）。侧载、续签、登录报错对照见 [`docs/05-侧载与续签.md`](./docs/05-侧载与续签.md)。

### Android

本仓同一份 Dart 代码也能出安卓包（`bash tool/build-apk.sh`），但**安卓侧主要以跑通构建为目标**，界面与交互的打磨都在 iOS 上做。想要原汁原味的安卓版，用上游 [KevinllBin/CyShineMusic](https://github.com/KevinllBin/CyShineMusic)。

## 版本号

- **iOS 版本号独立编号**，唯一来源是 `tool/ios_version.txt`，当前 `2.0.17`；tag 形如 `ios-v2.0.17`，由 CI 自动构建并发布 Release。
- `pubspec.yaml` 里的版本是上游 Android 的号，**不要拿它当 iOS 版本**。
- 发版：`bash tool/release-ios.sh 2.0.18`（脚本负责改版本文件、提交、打 tag、推送）。
- **同一个 tag 会同时构建安卓包**：CI 里 IPA 与 APK 并行编译，挂到同一个 Release。APK 版本号取 `tool/android_version.txt`（与 iOS 分开编号），所以 Release 标题是 iOS 版本、说明里单列 Android 版本。

## 自己构建

```bash
# iOS 正式包（未签名 IPA，拖 SideStore 自签）
bash tool/build-ipa.sh          # → build/CyShineMusic-unsigned.ipa

# 安卓包（仅 arm64-v8a，已签名）
bash tool/build-apk.sh          # → build/CyShineMusic-<版本>.apk

# iOS 热重载调试
bash tool/run-ios.sh            # 加 --full 会先 pub get + pod install
```

国内网络必须先 export 镜像源，否则 `pub.dev` 会 502：

```bash
export FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
export PUB_HOSTED_URL=https://pub.flutter-io.cn
```

iOS 侧的原生实现、通道契约、踩坑记录在 [`ios/README-IOS.md`](./ios/README-IOS.md) 与 [`recon/IOS-PORT-INTERNALS.md`](./recon/IOS-PORT-INTERNALS.md)。BASS 二进制不在仓库里，首次构建跑 `tool/fetch_bass_ios.sh`。

## 文档

| 文档 | 内容 |
| --- | --- |
| [00-项目概览](./docs/00-项目概览.md) | 为什么要有网关这一层 |
| [01-App功能清单](./docs/01-App功能清单.md) | 每个页面的功能与交互约定 |
| [02-网关功能清单](./docs/02-网关功能清单.md) | 接口、错误码、安全约定 |
| [03-技术方案](./docs/03-技术方案.md) | 架构与关键决策 |
| [04-开发进度](./docs/04-开发进度.md) | **当前实现到哪一步，先看这个** |
| [05-侧载与续签](./docs/05-侧载与续签.md) | 装到手机、7 天续签 |
| [06-安卓兼容与出包](./docs/06-安卓兼容与出包.md) | 双端复用范围、如何出 APK |

## 致谢

这个项目站在别人的肩膀上，三个来源都要写清楚：

- **[KevinllBin/CyShineMusic](https://github.com/KevinllBin/CyShineMusic)** —— App 的原始项目（Flutter / Android，MIT）。整个 Dart 业务层、界面骨架、播放器与自定义音源设计都来自这里。没有它就没有这个 App。
- **[chenweitian423/CyShineMusic-iOS](https://github.com/chenweitian423/CyShineMusic-iOS)** —— iOS 移植的起点，本仓在此基础上继续。
- **[guohuiyuan/go-music-dl](https://github.com/guohuiyuan/go-music-dl)** —— 音源与下载入库服务。搜索、播放、存 NAS 的能力全部来自它，本项目只做客户端和一层薄网关。

上游 MIT 许可证与本仓一致，版权声明保留在 [LICENSE](./LICENSE) 中。

## 许可证

本项目基于 [MIT License](./LICENSE) 开源，与上游一致。

## 免责声明

本项目仅用于技术研究与学习交流，**不提供、不内置、不分发任何音乐内容**。所有音频均由用户自行部署的 music-dl 从第三方平台获取，可用性不受本项目控制。使用者应遵守所在地区法律法规、第三方服务条款及著作权要求，并自行承担使用本项目产生的责任。

---

## 附录：上游 Android README 原文

<details>
<summary>展开查看 KevinllBin/CyShineMusic 的原始 README（Android 版说明、截图、交流群）</summary>

<div align="center">
  <img src="./logo.png" width="112" alt="CyShineMusic Logo">
  <h1>CyShineMusic</h1>
  <p>栖弦 - 面向 Android 的自定义源音乐播放器</p>
  <p>
    <a href="https://github.com/KevinllBin/CyShineMusic"><strong>项目主页</strong></a>
  </p>
  <p>
    <a href="./LICENSE"><img src="https://img.shields.io/badge/License-MIT-yellow.svg" alt="MIT License"></a>
  </p>
</div>

## 项目简介

CyShineMusic 是一个使用 Flutter 构建的 Android 音乐客户端，提供自定义源管理、音乐检索、下载管理、本地歌曲库和播放器能力。项目重点放在移动端体验、本地媒体整理、歌词展示和 Material 3 界面。

项目不内置或分发任何音乐内容。用户需要自行配置可用的自定义源，并自行确认相关内容来源的合法性。

## 交流群

欢迎加入 QQ 群交流使用问题、功能建议和开发想法：`949229928`。

<div align="center">
  <img src="./screenshots/qq-group.png" width="260" alt="CyShineMusic QQ 交流群二维码">
  <br>
  <sub>QQ 群：949229928</sub>
</div>

## 功能特性

- **自定义源**：支持导入、启用、禁用和管理自定义音乐源。
- **音乐检索**：提供关键词搜索、来源筛选和搜索结果分页。
- **下载管理**：支持下载队列、实时进度、完成记录和失败记录。
- **本地歌曲库**：扫描自定义目录，读取本地音频标签，并支持排序、搜索、选择和批量操作。
- **元数据整理**：支持写入歌曲名、歌手、专辑、封面和歌词。
- **歌词体验**：支持逐句歌词、逐字歌词、翻译/音译展示和播放同步。
- **本地播放器**：支持在线播放、本地播放、后台播放、系统媒体通知和耳机按键控制。
- **播放队列**：支持上一首、下一首、随机、循环和播放队列管理。
- **主题外观**：支持浅色、深色、跟随系统、动态取色和自定义主题色。
- **调试工具**：提供应用内日志和基础网络设置，方便定位自定义源或下载问题。

## 截图

<table>
  <tr>
    <td align="center"><img src="./screenshots/discovery.png" width="220" alt="发现页"><br>发现</td>
    <td align="center"><img src="./screenshots/playlist-detail.png" width="220" alt="歌单详情"><br>歌单详情</td>
    <td align="center"><img src="./screenshots/songs.png" width="220" alt="本地歌曲"><br>本地歌曲</td>
  </tr>
  <tr>
    <td align="center"><img src="./screenshots/player-cover.png" width="220" alt="播放器封面"><br>播放器</td>
    <td align="center"><img src="./screenshots/player-lyrics.png" width="220" alt="逐字歌词"><br>逐字歌词</td>
    <td align="center"><img src="./screenshots/settings-network.png" width="220" alt="设置"><br>设置</td>
  </tr>
  <tr>
    <td align="center"><img src="./screenshots/settings-appearance.png" width="220" alt="浅色外观设置"><br>浅色外观</td>
    <td align="center"><img src="./screenshots/settings-dark.png" width="220" alt="深色外观设置"><br>深色外观</td>
    <td align="center"><img src="./screenshots/online-playlist-detail.jpg" width="220" alt="在线歌单详情"><br>在线歌单</td>
  </tr>
</table>

## 开发环境（Android）

- Flutter stable，Dart SDK `>=3.11.4 <4.0.0`
- Android SDK
- Android 真机或模拟器

```powershell
flutter pub get
flutter analyze
flutter test
flutter run
```

仅构建 `arm64-v8a` 发布包：

```powershell
flutter build apk --target-platform=android-arm64
```

构建渠道由当前 Git 分支自动决定：`main` 生成包名
`com.cyshine.music`、应用名“栖弦”的正式版，`dev` 生成包名
`com.cyshine.music.dev`、应用名“栖弦dev”的开发版，两者可同时安装。Release
构建分别使用固定签名；签名文件配置见 `android/signing/README.md`。

## 项目结构

```text
lib/
├── main.dart                    # 应用入口与依赖初始化
├── app.dart                     # MaterialApp、主题与全局状态
├── router.dart                  # 页面路由
├── core/
│   ├── api/                     # 网络客户端与通用请求封装
│   ├── models/                  # 音乐、歌词、音质与响应模型
│   ├── music_sources/           # 自定义源管理与运行时
│   ├── sdk/                     # 源适配与解析辅助
│   ├── services/                # 下载、标签、歌词、权限与日志
│   ├── storage/                 # 设置与本地持久化
│   └── ui/                      # 通用 UI 组件
├── features/
│   ├── search/                  # 搜索、来源筛选与音质选择
│   ├── downloads/               # 下载队列与历史记录
│   ├── songs/                   # 本地歌曲库
│   ├── player/                  # 播放器与歌词同步
│   ├── music_sources/           # 自定义源导入与管理
│   ├── playlists/               # 歌单与收藏管理
│   ├── settings/                # 下载、网络和外观设置
│   ├── shell/                   # 应用导航框架
│   └── startup/                 # 启动页
└── theme/                       # Material 3 主题与动效
```

## 友情链接

- [Linux.do 社区](https://linux.do/)

## 许可证

本项目基于 [MIT License](./LICENSE) 开源。

</details>
