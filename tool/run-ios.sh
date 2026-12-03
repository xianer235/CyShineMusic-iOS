#!/usr/bin/env bash
# 在 iPhone 上跑 App（debug 包，支持热重载）。
#
# 用法：
#   bash tool/run-ios.sh                 # 列出设备让你选
#   bash tool/run-ios.sh -d <设备ID>      # 直接指定设备
#   bash tool/run-ios.sh --full          # 先拉依赖 + pod install，再跑（改过 pubspec 时用）
#
# 为什么要有这个脚本：flutter 默认走 pub.dev / GitHub，国内会 502 或超时，
# 必须设镜像；而 xcodebuild 解析 Swift 包又依赖系统代理。这些变量手敲容易漏。
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

export PATH="$HOME/development/flutter/bin:$PATH"
export FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
export PUB_HOSTED_URL=https://pub.flutter-io.cn

FULL=0
BUILD_NAME_GIVEN=0
ARGS=()
for arg in "$@"; do
  case "$arg" in
    --full) FULL=1 ;;
    --build-name|--build-name=*) BUILD_NAME_GIVEN=1; ARGS+=("$arg") ;;
    *) ARGS+=("$arg") ;;
  esac
done

# iOS 版本号以 tool/ios_version.txt 为唯一来源（CI 也从这里读，见 .github/workflows/ios-build.yml）。
# debug 装机走同一条来源，否则手机上显示的是 pubspec 里那个跟着上游 Android 的旧号，
# 出了问题分不清装的是哪一版。自己传了 --build-name 就以传入的为准。
if [ "${BUILD_NAME_GIVEN:-0}" = "0" ]; then
  IOS_VERSION="$(tr -d '[:space:]' < tool/ios_version.txt)"
  if [ -z "$IOS_VERSION" ]; then
    echo "tool/ios_version.txt 是空的，版本号没法定" >&2
    exit 1
  fi
  ARGS+=("--build-name=$IOS_VERSION")
fi

if [ "$FULL" = "1" ]; then
  echo "==> 拉取 Dart 依赖"
  flutter pub get
  echo "==> 安装 iOS 原生依赖"
  ( cd ios && pod install )
fi

# macOS 自带 bash 3.2 在 set -u 下展开空数组会报 unbound variable，
# 所以这里按长度分支，不要直接 "${ARGS[@]}"。
if [ "${#ARGS[@]}" -gt 0 ]; then
  exec flutter run "${ARGS[@]}"
else
  exec flutter run
fi
