#!/usr/bin/env python3
"""把 pub 缓存里老插件的 compileSdk 抬到 36。

## 为什么需要

AGP 9 会检查 AAR 元数据：如果某个依赖库声明「依赖我的模块必须用 compileSdk ≥ 36」，
而插件还在用 34/35 编译，构建就会失败。本项目的实际报错：

    Dependency ':flutter_plugin_android_lifecycle' requires ... compileSdk 36 or later
    :file_picker is currently compiled against android-34.

file_picker 8.x、permission_handler_android 12.x 等是 2023–2024 年的包，作者仍写
compileSdk 34。抬到 36 只是「允许使用更新的 API」，不改变 minSdk/targetSdk，
对老系统没有影响。

## 机制

只改 `~/.pub-cache` 里插件的 `android/build.gradle` 与 `build.gradle.kts`，把
`compileSdkVersion 34` / `compileSdk = 34` / `compileSdk 34` 这类**写死的数字**
（小于 36 的）改成 36；`compileSdk = flutter.compileSdkVersion` 这种表达式不动。
原文件留 `.orig` 备份，重复执行不会重复改。

`flutter pub get` 重装包后需要再跑一次，所以由 tool/build-apk.sh 自动调用。
"""

from __future__ import annotations

import glob
import os
import re
import shutil
import sys

TARGET_SDK = 36
MIN_ACCEPTABLE = 36

# 三种写法：Groovy 的 compileSdkVersion 34 / compileSdk 34，以及 Kotlin/Groovy 的 compileSdk = 34
PATTERNS = [
    re.compile(r"(?m)^(\s*compileSdkVersion\s+)(\d+)\s*$"),
    re.compile(r"(?m)^(\s*compileSdk\s*=\s*)(\d+)\s*$"),
    re.compile(r"(?m)^(\s*compileSdk\s+)(\d+)\s*$"),
]


def patch_file(path: str) -> bool:
    with open(path, "r", encoding="utf-8") as fh:
        text = fh.read()
    original = text

    def repl(match: re.Match[str]) -> str:
        value = int(match.group(2))
        if value >= MIN_ACCEPTABLE:
            return match.group(0)
        return f"{match.group(1)}{TARGET_SDK}"

    for pattern in PATTERNS:
        text = pattern.sub(repl, text)

    if text == original:
        return False

    backup = path + ".orig"
    if not os.path.isfile(backup):
        shutil.copy2(path, backup)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(text)
    return True


def project_packages(lock_path: str) -> set[str]:
    """从 pubspec.lock 里取本项目实际用到的包名。

    只改这些包，避免把同一台机器上其他项目的 pub 缓存也一起改掉。
    """
    names: set[str] = set()
    in_packages = False
    try:
        with open(lock_path, "r", encoding="utf-8") as fh:
            for line in fh:
                if line.rstrip() == "packages:":
                    in_packages = True
                    continue
                if not in_packages:
                    continue
                if line and not line.startswith("  "):
                    in_packages = False
                    continue
                match = re.match(r"^  ([A-Za-z0-9_]+):\s*$", line)
                if match:
                    names.add(match.group(1))
    except OSError:
        return set()
    return names


def main() -> int:
    home = os.path.expanduser("~")
    project_dir = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    lock = os.path.join(project_dir, "pubspec.lock")
    wanted = project_packages(lock)
    if not wanted:
        print("[patch] 读不到 pubspec.lock，跳过", file=sys.stderr)
        return 0

    roots = glob.glob(os.path.join(home, ".pub-cache", "hosted", "*"))
    targets: list[str] = []
    for root in roots:
        targets.extend(glob.glob(os.path.join(root, "*", "android", "build.gradle")))
        targets.extend(glob.glob(os.path.join(root, "*", "android", "build.gradle.kts")))

    changed = 0
    for path in targets:
        package_name = os.path.basename(os.path.dirname(os.path.dirname(path)))
        # 目录名形如 file_picker-8.3.7（预发布版可能是 foo-1.0.0-beta），取版本号前的包名
        match = re.match(r"^(.+?)-\d", package_name)
        if match:
            package_name = match.group(1)
        if package_name not in wanted:
            continue
        try:
            if patch_file(path):
                print(f"[patch] compileSdk -> {TARGET_SDK}: {path}")
                changed += 1
        except OSError as error:
            print(f"[patch] 跳过 {path}: {error}", file=sys.stderr)

    print(f"[patch] 共修改 {changed} 个插件" if changed else "[patch] 无需修改")
    return 0


if __name__ == "__main__":
    sys.exit(main())
