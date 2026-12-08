#!/usr/bin/env bash
# 安卓真机调试（热重载）。等价于 flutter run，只是把环境变量和镜像配好。
#
# 前提：手机开「开发者选项 → USB 调试」，数据线连电脑，`adb devices` 能看到设备。
# 热重载：运行后按 r；热重启按 R；退出按 q。
#
# 用法：
#   bash tool/run-android.sh            # 直接跑
#   bash tool/run-android.sh --full     # 先 pub get 再跑（改过 pubspec 后用）
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

export PATH="$HOME/development/flutter/bin:$PATH"
export FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
export PUB_HOSTED_URL=https://pub.flutter-io.cn

if [ "${1:-}" = "--full" ]; then
  shift
  echo "==> flutter pub get"
  flutter pub get
fi

if ! flutter devices 2>/dev/null | grep -qi android; then
  echo "[warn] 没检测到安卓设备。检查：" >&2
  echo "       1) 手机已开 USB 调试并授权本机" >&2
  echo "       2) adb devices 能看到设备（$HOME/Library/Android/sdk/platform-tools/adb）" >&2
fi

# flutter_audio_tagger 自带的 jar 是 Java 20 编译的，javac 17 读不了，必须换。
python3 tool/patch_audio_tagger_jar.py

flutter run "$@"
