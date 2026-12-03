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
ARGS=()
for arg in "$@"; do
  case "$arg" in
    --full) FULL=1 ;;
    *) ARGS+=("$arg") ;;
  esac
done

if [ "$FULL" = "1" ]; then
  echo "==> 拉取 Dart 依赖"
  flutter pub get
  echo "==> 安装 iOS 原生依赖"
  ( cd ios && pod install )
fi

exec flutter run "${ARGS[@]}"
