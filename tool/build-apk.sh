#!/usr/bin/env bash
# 本机出一个可以直接装手机的安卓包（release，已签名）。
#
# 前置：先跑一次 tool/make-android-keystore.sh 生成签名（只需一次）。
#
# 版本号取 tool/android_version.txt，**必须与 tool/ios_version.txt 相同**
# （发版脚本 tool/release-ios.sh 会把两份一起写，CI 也会校验）；
# versionCode 用 yymmddHHMM，既是递增整数（int32 放得下），也能看出出包时间。
#
# 用法：
#   bash tool/build-apk.sh
#   ANDROID_BUILD_NUMBER=2612081800 bash tool/build-apk.sh   # 指定构建号
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

export PATH="$HOME/development/flutter/bin:$PATH"
export FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
export PUB_HOSTED_URL=https://pub.flutter-io.cn

SIGNING_DIR="android/signing"
if [ ! -f "$SIGNING_DIR/main.properties" ] || [ ! -f "$SIGNING_DIR/main-release.jks" ]; then
  echo "[error] 还没有签名文件，先跑一次：" >&2
  echo "        bash tool/make-android-keystore.sh" >&2
  exit 1
fi

NAME_FILE="tool/android_version.txt"
if [ ! -f "$NAME_FILE" ]; then
  echo "[error] 缺少 $NAME_FILE（安卓版本号文件）" >&2
  exit 1
fi
NAME="$(tr -d '[:space:]' < "$NAME_FILE")"
if [ -z "$NAME" ]; then
  echo "[error] $NAME_FILE 是空的" >&2
  exit 1
fi

# versionCode 必须是不超过 2147483647 的递增整数。
# 用「Unix 分钟数」：现在约 2900 万，每分钟 +1，够用到很远的将来，也不会溢出。
NUMBER="${ANDROID_BUILD_NUMBER:-$(( $(date +%s) / 60 ))}"

APK="build/CyShineMusic-${NAME}.apk"
LEGACY_APK="build/CyShineMusic.apk"

echo "==> 版本 $NAME ($NUMBER)"

# flutter_audio_tagger 自带的 jar 是 Java 20 编译的，javac 17 读不了，必须换。
echo "==> 修补标签插件自带的 jar"
python3 tool/patch_audio_tagger_jar.py

echo "==> 构建 release（只打 arm64-v8a）"
flutter build apk --release \
  --target-platform android-arm64 \
  --build-name="$NAME" \
  --build-number="$NUMBER"

# 本项目的 Gradle buildDir 被重定向到仓库根的 build/（见 android/build.gradle.kts），
# 所以产物在 build/app/outputs/... 而不是 build/outputs/...
SRC="build/app/outputs/flutter-apk/app-release.apk"
if [ ! -f "$SRC" ]; then
  SRC="build/outputs/flutter-apk/app-release.apk"
fi
if [ ! -f "$SRC" ]; then
  echo "[error] 没找到产物（找过 build/app/outputs 与 build/outputs）" >&2
  exit 1
fi

cp -f "$SRC" "$APK"
ln -sf "CyShineMusic-${NAME}.apk" "$LEGACY_APK"

echo
ls -lh "$APK"
echo
echo "[done] 版本 ${NAME}（versionCode ${NUMBER}）"
echo "[done] 装这个：$APK"
echo "[done] 固定名 $LEGACY_APK 是指向它的软链接"
echo "[done] 传到手机点开安装即可；覆盖升级要求与上一版同一签名"
