#!/usr/bin/env bash
# 本机出一条未签名 IPA（和 CI 产物一致，带灵动岛实时活动与桌面小组件）。
#
# 为什么需要这个脚本：灵动岛不是 Runner.xcodeproj 里的 target，而是
# tool/build_widget_extension.sh 独立编译后塞进 Runner.app/PlugIns/ 的
# （原因见那个脚本头部的注释）。所以 `flutter run` 装的调试包**永远没有
# 灵动岛**，只能用正式包验证。
#
# 出包后：把 build/CyShineMusic-<版本号>-unsigned.ipa 拖进 SideStore / AltStore 自签安装。
# 文件名带版本号，是为了在「文件」App 或 AirDrop 列表里一眼看出这是哪一版。
# 同时会留一个固定名软链接 build/CyShineMusic-unsigned.ipa 指向最新出的包。
#
# 用法：
#   bash tool/build-ipa.sh              # 版本号取 tool/ios_version.txt，构建号取当前时间
#   IOS_BUILD_NUMBER=123 bash tool/build-ipa.sh   # 指定构建号
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

export PATH="$HOME/development/flutter/bin:$PATH"
export FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
export PUB_HOSTED_URL=https://pub.flutter-io.cn

NAME="$(tr -d '[:space:]' < tool/ios_version.txt)"
if [ -z "$NAME" ]; then
  echo "[error] tool/ios_version.txt 是空的" >&2
  exit 1
fi
# iOS 的 CFBundleVersion 必须是递增整数。用 yyyymmddHHMM 既递增又能看出出包时间。
NUMBER="${IOS_BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"

# 文件名带上版本号，和 GitHub Release 附件同名，下载下来一眼能对上。
IPA="build/CyShineMusic-${NAME}-unsigned.ipa"
LEGACY_IPA="build/CyShineMusic-unsigned.ipa"

echo "==> 版本 $NAME ($NUMBER)"

# 与 CI 同一套工程修补：把新增 Swift 文件接进 Compile Sources、部署目标对齐 16.2。
# 幂等，正常情况下不会产生改动。
echo "==> 检查 Xcode 工程接线"
python3 tool/patch_xcodeproj.py

echo "==> 构建 release（不签名）"
flutter build ios --release --no-codesign \
  --build-name="$NAME" \
  --build-number="$NUMBER"

echo "==> 编译并嵌入扩展"
IOS_BUILD_NAME="$NAME" IOS_BUILD_NUMBER="$NUMBER" \
  bash tool/build_widget_extension.sh build/ios/iphoneos/Runner.app

if [ ! -d build/ios/iphoneos/Runner.app/PlugIns/CyShineMusicWidget.appex ]; then
  echo "[error] 扩展没有进到 Runner.app/PlugIns/，灵动岛不会出现" >&2
  exit 1
fi

echo "==> 打包未签名 IPA"
rm -rf build/ipa
mkdir -p build/ipa/Payload
cp -R build/ios/iphoneos/Runner.app build/ipa/Payload/

# SideStore / AltStore 签名时拿 CFBundleDisplayName 当 App ID 名称提交给苹果，
# 这个字段只收 ASCII，「栖弦」会直接报 invalid value ... 'appIdName' 装不上。
# 这里换成 ASCII（默认 Qixian），中文名靠 zh-Hans 本地化保住，桌面显示不变。
echo "==> 显示名转 ASCII（给 SideStore 申请 App ID 用）"
python3 tool/ascii_display_name.py build/ipa/Payload/Runner.app "${SIDELOAD_DISPLAY_NAME:-Qixian}"

( cd build/ipa && zip -qry "../$(basename "$IPA")" Payload )

# 固定名做成软链接，老文档、习惯路径、以及可能残留的脚本引用都不会断。
# 每次出包重新指向新文件，不会留下上一个版本的副本。
ln -sf "CyShineMusic-${NAME}-unsigned.ipa" "$LEGACY_IPA"

echo
ls -lh "$IPA"
echo
echo "[done] 版本 ${NAME}（build ${NUMBER}）"
echo "[done] 装这个：$IPA"
echo "[done] 固定名 $LEGACY_IPA 是指向它的软链接"
echo "[done] 装完在 App 里 设置 → 检查更新 能看到「当前版本」，用来核对装的是不是最新"
