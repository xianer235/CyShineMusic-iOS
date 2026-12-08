#!/usr/bin/env python3
"""把 flutter_audio_tagger 自带的 jaudiotagger jar 换成 Java 8 编译的版本。

## 为什么需要这一步

`flutter_audio_tagger` 的 android 目录里自带 `libs/jaudiotagger-android.jar`，
但那个 jar 是用 **Java 20** 编译的（class 文件版本 64.0）。安卓工程按 Java 17
（版本 61.0）编译，javac 会拒绝读取它，报 100 个「找不到符号」，构建直接失败。

Maven 上的 `net.jthink:jaudiotagger:3.0.1` 是同一套 API、Java 8 编译（版本 52），
包含安卓需要的 `AndroidArtwork` 与 `PictureTypes`，替换后编译与运行都正常。
本仓的 app 模块本来就 `compileOnly` 了这个坐标，替换后两边的类完全一致。

## 为什么不在 pubspec 里解决

这个 jar 是包作者打包进 pub 包的，pub 上没有更新的修复版本（6.0.0 的 jar 一模一样）。
只能在本机构建前替换；`flutter pub get` 重装包后需要再跑一次，所以由
`tool/build-apk.sh` 与 `tool/run-android.sh` 自动调用。

用法：
    python3 tool/patch_audio_tagger_jar.py
"""

from __future__ import annotations

import glob
import os
import shutil
import struct
import sys
import urllib.request
import zipfile

VENDOR_JAR = os.path.join("android", "third_party", "jaudiotagger-android-3.0.1.jar")
MAVEN_URL = (
    "https://repo1.maven.org/maven2/net/jthink/jaudiotagger/3.0.1/"
    "jaudiotagger-3.0.1.jar"
)
MAX_SUPPORTED_MAJOR = 61  # Java 17


def class_major_version(jar_path: str) -> int | None:
    """读 jar 里 FieldKey.class 的 class 文件版本号，读不到返回 None。"""
    try:
        with zipfile.ZipFile(jar_path) as zf:
            data = zf.read("org/jaudiotagger/tag/FieldKey.class")
        return struct.unpack(">H", data[6:8])[0]
    except (KeyError, zipfile.BadZipFile, OSError):
        return None


def ensure_vendor_jar() -> str:
    if os.path.isfile(VENDOR_JAR):
        return VENDOR_JAR
    os.makedirs(os.path.dirname(VENDOR_JAR), exist_ok=True)
    print(f"[patch] 下载 {MAVEN_URL}")
    urllib.request.urlretrieve(MAVEN_URL, VENDOR_JAR)
    return VENDOR_JAR


def main() -> int:
    home = os.path.expanduser("~")
    pattern = os.path.join(
        home, ".pub-cache", "hosted", "*", "flutter_audio_tagger-*", "android", "libs"
    )
    libs_dirs = [d for d in glob.glob(pattern) if os.path.isdir(d)]
    if not libs_dirs:
        print("[patch] 没找到 flutter_audio_tagger 的 android/libs，跳过")
        return 0

    vendor = ensure_vendor_jar()
    patched = 0
    for libs in libs_dirs:
        target = os.path.join(libs, "jaudiotagger-android.jar")
        if not os.path.isfile(target):
            continue
        major = class_major_version(target)
        if major is not None and major <= MAX_SUPPORTED_MAJOR:
            print(f"[patch] 已是兼容版本（class {major}）：{target}")
            continue
        backup = target + ".orig"
        if not os.path.isfile(backup):
            shutil.copy2(target, backup)
        shutil.copy2(vendor, target)
        print(f"[patch] 已替换（class {major} -> 52）：{target}")
        patched += 1

    if patched == 0:
        print("[patch] 无需替换")
    return 0


if __name__ == "__main__":
    sys.exit(main())
