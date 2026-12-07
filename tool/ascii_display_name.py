#!/usr/bin/env python3
"""把 App 的显示名改成 ASCII，桌面上仍显示中文。

为什么需要：
SideStore / AltStore 给 IPA 签自签证书时，会拿 CFBundleDisplayName 当「App ID 名称」
提交给苹果开发者接口。苹果这个字段只接受 ASCII，所以「栖弦」会直接报

    Failed to Install 栖弦
    Bundle identifier unavailable: An invalid value '栖弦' was
    provided for the parameter 'appIdName'.

换掉基础显示名（Base 值）后，中文名写进 zh-Hans.lproj/InfoPlist.strings，
设备语言是中文时桌面看到的还是「栖弦」，只是签名链路拿到的是 ASCII。

用法：
    python3 tool/ascii_display_name.py build/ipa/Payload/Runner.app [ASCII名]
主 App 用默认的 Qixian，内部 PlugIns/*.appex 自动命名为 "<ASCII名> Widget"。
已经是 ASCII 的名字会跳过，所以可以重复跑。
"""

import pathlib
import plistlib
import sys


def patch_bundle(bundle: pathlib.Path, ascii_name: str) -> bool:
    info = bundle / "Info.plist"
    if not info.is_file():
        print(f"[skip] {bundle} 没有 Info.plist")
        return False

    with info.open("rb") as fp:
        data = plistlib.load(fp)

    original = data.get("CFBundleDisplayName")
    if not isinstance(original, str) or not original:
        print(f"[skip] {bundle.name} 没有 CFBundleDisplayName，不用改")
        return False
    if original.isascii():
        print(f"[ok]   {bundle.name} 已是 ASCII（{original}）")
        return False

    data["CFBundleDisplayName"] = ascii_name
    with info.open("wb") as fp:
        plistlib.dump(data, fp, fmt=plistlib.FMT_BINARY)

    # 本地化覆盖：InfoPlist.strings 里的值只影响系统展示，不影响 SideStore 读的 Base 值。
    lproj = bundle / "zh-Hans.lproj"
    lproj.mkdir(exist_ok=True)
    (lproj / "InfoPlist.strings").write_text(
        f'"CFBundleDisplayName" = "{original}";\n'
        f'"CFBundleName" = "{original}";\n',
        encoding="utf-8",
    )
    print(f"[fix]  {bundle.name}: {original} -> {ascii_name}（中文名写进 zh-Hans 本地化）")
    return True


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__)
        return 2

    app = pathlib.Path(sys.argv[1])
    if not app.is_dir():
        print(f"[error] {app} 不是目录", file=sys.stderr)
        return 1

    ascii_name = sys.argv[2] if len(sys.argv) > 2 else "Qixian"
    patch_bundle(app, ascii_name)

    plugins = app / "PlugIns"
    if plugins.is_dir():
        for appex in sorted(plugins.glob("*.appex")):
            patch_bundle(appex, f"{ascii_name} Widget")

    return 0


if __name__ == "__main__":
    sys.exit(main())
