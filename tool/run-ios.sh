#!/usr/bin/env bash
# 在 iPhone 上跑 App（debug 包，支持热重载）。
#
# 用法：
#   bash tool/run-ios.sh                 # 列出设备让你选
#   bash tool/run-ios.sh -d <设备ID>      # 直接指定设备
#   bash tool/run-ios.sh --full          # 先拉依赖 + pod install，再跑（改过 pubspec 时用）
#   bash tool/run-ios.sh --ipa           # 出带灵动岛的未签名 IPA（用 SideStore 装）
#
# 关于 --ipa：Widget 扩展不是 Runner.xcodeproj 里的 target，而是
# tool/build_widget_extension.sh 独立编译后塞进 Runner.app/PlugIns/ 的。
# `flutter run` 是「构建 → 签名 → 安装」一气呵成的，中途没有插入点，所以它
# 装出来的调试包**一定没有扩展**，灵动岛和桌面小组件必然不出现。
# 更硬的一条限制：本机免费证书的描述文件是显式 App ID
# （VRRAF8S4X7.com.cyshine.music），不覆盖 com.cyshine.music.widget，
# 手工塞进去再签也过不了 installd 的校验。要直装就得把扩展做成真正的
# target 让 Xcode 自动注册 App ID —— 那要改十几处 pbxproj，风险大于收益。
# 所以验证灵动岛统一走 --ipa：产出的包由 SideStore 重签（它会替扩展注册
# App ID），流程与 CI 完全一致。
#
# 为什么要有这个脚本：flutter 默认走 pub.dev / GitHub，国内会 502 或超时，
# 必须设镜像；而 xcodebuild 解析 Swift 包又依赖系统代理。这些变量手敲容易漏。
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

export PATH="$HOME/development/flutter/bin:$PATH"
export FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
export PUB_HOSTED_URL=https://pub.flutter-io.cn

FULL=0
IPA=0
ARGS=()
for arg in "$@"; do
  case "$arg" in
    --full) FULL=1 ;;
    --ipa) IPA=1 ;;
    *) ARGS+=("$arg") ;;
  esac
done

# --ipa 直接转给 build-ipa.sh，别往下走 pubspec 版本同步（它自己会用
# --build-name 注入，不需要改 pubspec）。
if [ "$IPA" = "1" ]; then
  echo "==> 走 IPA 流程：产物带灵动岛实时活动与桌面小组件"
  echo "    这个包不能 flutter run 直装，要用 SideStore / AltStore 自签。"
  exec bash tool/build-ipa.sh
fi

# iOS 版本号以 tool/ios_version.txt 为唯一来源（CI 也从这里读，见 .github/workflows/ios-build.yml）。
# 但 `flutter run` 没有 --build-name 参数（只有 `flutter build` 有），它读的是 pubspec.yaml
# 的 version。所以这里把 pubspec 的版本名同步成 ios_version.txt 的值，构建号保持不变。
# 不同步的话，手机上显示的就是上游 Android 那个旧号（1.0.8），分不清装的是哪一版。
IOS_VERSION="$(tr -d '[:space:]' < tool/ios_version.txt)"
if [ -z "$IOS_VERSION" ]; then
  echo "tool/ios_version.txt 是空的，版本号没法定" >&2
  exit 1
fi

CUR_VERSION="$(grep -m1 '^version:' pubspec.yaml | awk '{print $2}')"
CUR_NAME="${CUR_VERSION%%+*}"
if [ "$CUR_VERSION" = "$CUR_NAME" ]; then
  CUR_BUILD="1"          # pubspec 里没写 +构建号
else
  CUR_BUILD="${CUR_VERSION##*+}"
fi

if [ "$CUR_NAME" != "$IOS_VERSION" ]; then
  echo "==> 版本号对齐：pubspec ${CUR_NAME} -> ${IOS_VERSION}（构建号 ${CUR_BUILD} 不变）"
  # 不用 sed -i：macOS 自带的是 BSD sed（要 -i ''），装了 coreutils 又变成 GNU sed（要 -i），
  # 两边写法不兼容。写临时文件再替换最省事。
  awk -v v="${IOS_VERSION}+${CUR_BUILD}" \
    '/^version: /{print "version: " v; next} {print}' pubspec.yaml > pubspec.yaml.tmp
  mv pubspec.yaml.tmp pubspec.yaml
fi

if [ "$FULL" = "1" ]; then
  echo "==> 拉取 Dart 依赖"
  flutter pub get
  echo "==> 安装 iOS 原生依赖"
  ( cd ios && pod install )
fi

# macOS 自带 bash 3.2 在 set -u 下展开空数组会报 unbound variable，
# 所以这里按长度分支，不要直接 "${ARGS[@]}"。
echo "[提示] flutter run 的调试包不含 Widget 扩展，灵动岛/桌面小组件看不到；"
echo "       要验证这些用 bash tool/run-ios.sh --ipa"
if [ "${#ARGS[@]}" -gt 0 ]; then
  exec flutter run "${ARGS[@]}"
else
  exec flutter run
fi
