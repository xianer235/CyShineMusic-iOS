#!/usr/bin/env bash
# 生成安卓发布签名（一次性）。之后所有 release APK 都用它签名。
#
# 为什么必须固定签名：安卓只允许「同一个包名 + 同一个签名」覆盖升级。
# 换签名或丢签名，手机上就只能先卸载再装——本地数据、登录态、离线歌曲全没。
# 所以生成后请把 android/signing/main-release.jks 和 main.properties 一起备份。
#
# 用法：
#   bash tool/make-android-keystore.sh
#
# 已存在时脚本会拒绝执行（防止误覆盖），要重建请先手动删除这两个文件。
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

SIGNING_DIR="android/signing"
KEYSTORE="$SIGNING_DIR/main-release.jks"
PROPERTIES="$SIGNING_DIR/main.properties"
ALIAS="cyshine"

if [ -f "$KEYSTORE" ] || [ -f "$PROPERTIES" ]; then
  echo "[error] 签名已存在，未做任何改动：" >&2
  [ -f "$KEYSTORE" ] && echo "  $KEYSTORE" >&2
  [ -f "$PROPERTIES" ] && echo "  $PROPERTIES" >&2
  echo "        确认要重建（会导致已装设备无法覆盖升级）时，先手动删除它们。" >&2
  exit 1
fi

# 找一个可用的 keytool：优先 JAVA_HOME，其次 macOS 标准 JDK 目录，最后 PATH。
find_keytool() {
  local candidates=()
  [ -n "${JAVA_HOME:-}" ] && candidates+=("$JAVA_HOME/bin/keytool")
  for home in "$HOME"/Library/Java/JavaVirtualMachines/*/Contents/Home; do
    candidates+=("$home/bin/keytool")
  done
  candidates+=("/opt/homebrew/opt/openjdk@17/bin/keytool")
  local cmd
  cmd="$(command -v keytool || true)"
  [ -n "$cmd" ] && candidates+=("$cmd")
  local candidate
  for candidate in "${candidates[@]}"; do
    if [ -x "$candidate" ]; then
      echo "$candidate"
      return 0
    fi
  done
  return 1
}

KEYTOOL="$(find_keytool || true)"
if [ -z "${KEYTOOL:-}" ]; then
  echo "[error] 找不到 keytool。先装 JDK 17，或用 flutter config --jdk-dir 指向 JDK。" >&2
  exit 1
fi

# 随机密码，只取十六进制字符，避开 properties 文件里需要转义的内容。
if command -v openssl >/dev/null 2>&1; then
  PASSWORD="$(openssl rand -hex 10)"
else
  PASSWORD="$(python3 -c 'import secrets; print(secrets.token_hex(10))')"
fi

mkdir -p "$SIGNING_DIR"

"$KEYTOOL" -genkeypair \
  -keystore "$KEYSTORE" \
  -storetype PKCS12 \
  -alias "$ALIAS" \
  -keyalg RSA \
  -keysize 2048 \
  -validity 10000 \
  -storepass "$PASSWORD" \
  -keypass "$PASSWORD" \
  -dname "CN=CyShine Music, OU=Personal, O=Personal, L=Xi'an, ST=Shaanxi, C=CN" >/dev/null

cat > "$PROPERTIES" <<EOF
# 安卓发布签名。本文件含密码，已被 .gitignore 排除，切勿提交。
# 丢失 keystore 或密码，就无法覆盖升级已安装的 App。
storeFile=main-release.jks
storePassword=$PASSWORD
keyAlias=$ALIAS
keyPassword=$PASSWORD
EOF

chmod 600 "$PROPERTIES" "$KEYSTORE"

cat <<EOF

[done] 签名已生成
       证书：$KEYSTORE
       配置：$PROPERTIES
       密码：$PASSWORD

请立刻做两件事：
  1. 把密码记进密码管理器（或在安全的地方留一份）。
  2. 把 android/signing/ 整个目录备份到网盘/U 盘——只备份 jks 不够，密码在 properties 里。
EOF
