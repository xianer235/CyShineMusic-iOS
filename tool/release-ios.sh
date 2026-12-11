#!/usr/bin/env bash
# 一键发版：改版本号 → 提交 → 打 tag → 推送。编译、出 IPA、发 GitHub Release
# 全部交给 CI（见 .github/workflows/ios-build.yml 末尾的 release 任务）。
# 同一个 tag 还会并行构建安卓 APK，两个包挂在同一个 Release 上。
#
# 两端版本号**强制相同**：本脚本会把 tool/ios_version.txt 与
# tool/android_version.txt 一起写成同一个号。以前两个文件各改各的，安卓那份
# 从 2.0.20 起就没人动，一路发到 2.0.25 时 Release 里的 APK 还叫 2.0.19，
# 手机上看版本号像回退了。CI 里另有一道校验（tag ≠ android_version 直接失败）。
#
# 用法：
#   bash tool/release-ios.sh 2.0.11        # 改成 2.0.11 并发版
#   bash tool/release-ios.sh --tag-only    # 版本号已手动改好并提交，只补 tag
#   bash tool/release-ios.sh 2.0.11 --yes  # 不询问，直接推
#
# 为什么要有这个脚本：tag 里的版本号必须与 tool/ios_version.txt 完全一致，
# 手工分开做很容易错一位（文件 2.0.11、tag 打成 ios-v2.0.1），
# 那一次就要白等 10 分钟编译才在 CI 报错。这里把两件事绑在一起。
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

BOLD=$'\033[1m'
DIM=$'\033[2m'
RED=$'\033[31m'
RESET=$'\033[0m'

die() {
  printf '%serror%s %s\n' "$RED" "$RESET" "$1" >&2
  exit 1
}

ASSUME_YES=0
TAG_ONLY=0
NEW_VERSION=""

for arg in "$@"; do
  case "$arg" in
    --yes|-y) ASSUME_YES=1 ;;
    --tag-only) TAG_ONLY=1 ;;
    -*) die "不认识的参数：${arg}（可用：--tag-only、--yes）" ;;
    *) NEW_VERSION="$arg" ;;
  esac
done

# 1) 基本前提：在 ios 分支上、工作区干净
BRANCH="$(git rev-parse --abbrev-ref HEAD)"
[ "$BRANCH" = "ios" ] || die "当前在 $BRANCH 分支，发版要在 ios 分支上做"

DIRTY="$(git status --porcelain)"
if [ -n "$DIRTY" ]; then
  printf '%s工作区有未提交的改动：%s\n' "$DIM" "$RESET" >&2
  printf '%s%s\n' "$DIM" "$DIRTY" >&2
  die "先提交或撤销这些改动再发版（脚本要替你提交版本号，必须干净）"
fi

CURRENT="$(tr -d '[:space:]' < tool/ios_version.txt)"

# 2) 定版本号
if [ "$TAG_ONLY" = "1" ]; then
  [ -z "$NEW_VERSION" ] || die "--tag-only 不接受版本号参数，版本号从 tool/ios_version.txt 读"
  VERSION="$CURRENT"
  printf '%s版本号取自文件：%s%s\n' "$DIM" "$VERSION" "$RESET"
else
  [ -n "$NEW_VERSION" ] || die "缺少版本号。用法：bash tool/release-ios.sh 2.0.11"
  printf '%s' "$NEW_VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' \
    || die "版本号要写成 x.y.z（例：2.0.11），当前传的是 '$NEW_VERSION'"
  # 版本号只往上加，不回收：手机上装着 2.0.10 时，2.0.9 的包会被当成降级。
  if [ "$(printf '%s\n%s\n' "$CURRENT" "$NEW_VERSION" | sort -V | tail -1)" = "$CURRENT" ]; then
    die "新版本号 $NEW_VERSION 不比当前的 $CURRENT 大。只想给当前版本补 tag 就用 --tag-only"
  fi
  VERSION="$NEW_VERSION"
fi

TAG="ios-v$VERSION"

# 3) tag 不能重复（本地和远端都要查）
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
  die "本地已存在 tag ${TAG}，换一个版本号，或先删掉它：git tag -d $TAG"
fi
if git ls-remote --exit-code --tags origin "refs/tags/$TAG" >/dev/null 2>&1; then
  die "远端已存在 tag ${TAG}（可能上次推过一半），先删掉：git push origin :refs/tags/$TAG"
fi

# 4) 确认
printf '\n'
printf '%s即将：%s\n' "$BOLD" "$RESET"
printf '  1. 把 tool/ios_version.txt 与 tool/android_version.txt 都写成 %s\n' "$VERSION"
if [ "$TAG_ONLY" = "1" ]; then
  printf '     （版本号已是 %s 且两文件一致时不产生新提交）\n' "$VERSION"
fi
printf '  2. 打 tag %s\n' "$TAG"
printf '  3. 推送 ios 分支与这个 tag\n'
printf '\n'
printf '%s推送后 CI 会自动编译并发布 Release（约 10 分钟），手机上用 SideStore 就能看到更新。%s\n' "$DIM" "$RESET"
printf '\n'

if [ "$ASSUME_YES" != "1" ]; then
  read -r -p "继续？[y/N] " ANSWER
  case "$ANSWER" in
    y|Y|yes|YES) ;;
    *) echo "已取消"; exit 0 ;;
  esac
fi

# 5) 落地
#
# 两个版本文件一起写：安卓版本号曾经与 iOS 分开编号，结果从 2.0.20 起就没人
# 跟着改，Release 里挂着 2.0.19 的 APK。写同一个号之后物理上不可能再脱节。
# --tag-only 的情况也走这里：文件已经一致就不会产生 diff，也就不会多一个提交。
printf '%s\n' "$VERSION" > tool/ios_version.txt
ANDROID_CURRENT="$(tr -d '[:space:]' < tool/android_version.txt 2>/dev/null || true)"
printf '%s\n' "$VERSION" > tool/android_version.txt
if [ "$ANDROID_CURRENT" != "$VERSION" ]; then
  printf '%s安卓版本号从 %s 同步为 %s%s\n' "$DIM" "${ANDROID_CURRENT:-空}" "$VERSION" "$RESET"
fi

if ! git diff --quiet -- tool/ios_version.txt tool/android_version.txt; then
  git add tool/ios_version.txt tool/android_version.txt
  git commit -q -m "chore(release): 版本号 ${VERSION}（iOS 与安卓一致）"
  printf '已提交版本号改动：%s\n' "$(git log --oneline -1)"
else
  printf '%s版本号文件已是 %s，没有新提交%s\n' "$DIM" "$VERSION" "$RESET"
fi

git tag -a "$TAG" -m "栖弦 iOS $VERSION"

git push origin ios
git push origin "refs/tags/$TAG"

REPO="$(git remote get-url origin | sed -E 's#.*github\.com[:/]([^/]+/[^/.]+)(\.git)?#\1#')"
printf '\n%s已推送 %s。%s\n' "$BOLD" "$TAG" "$RESET"
printf 'CI 会同时构建 iOS 与安卓两个包，等两个都跑完 Release 里才有 APK。\n'
if printf '%s' "$REPO" | grep -Eq '^[^/]+/[^/]+$'; then
  printf '构建与发版进度：https://github.com/%s/actions\n' "$REPO"
  printf '发好后的 Release：https://github.com/%s/releases/tag/%s\n' "$REPO" "$TAG"
else
  printf 'origin 不是 GitHub 仓库，去它的 Actions / CI 页面看构建进度。\n'
fi
