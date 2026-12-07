#!/usr/bin/env python3
"""生成并签名「一键续签」快捷指令。

用法（在 macOS 上跑）：
    python3 tool/make-renew-shortcut.py

产物：tool/shortcut/renew.shortcut（已签名，隔空投送到 iPhone 直接添加）

为什么用脚本而不是手写文件：VPN 这个动作的选择结果不在动作参数里，而是放在
导入问题（WFWorkflowImportQuestions）中，由用户在导入时选一次。手写 XML 很容易
把结构写错，脚本里集中写清楚，以后 SideStore 换了动作名也只需改一处。

参考格式：.shortcut 是二进制 plist；App Intent 动作的标识是
`<bundle id>.<intent 类名>`。SideStore 的刷新动作类名是 RefreshAllIntent
（见 SideStore 源码 RefreshAllAppsIntent.swift 里的 intentClassName），
不是结构体名 RefreshAllAppsIntent。
"""

from __future__ import annotations

import os
import plistlib
import subprocess
import sys
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT_DIR = ROOT / "tool" / "shortcut"
UNSIGNED = OUT_DIR / "renew.unsigned.shortcut"
SIGNED = OUT_DIR / "renew.shortcut"

SHORTCUT_NAME = "一键续签"
SIDESTORE_INTENT = "RefreshAllIntent"

# SideStore 是自签安装的，实际包名会带上签名团队后缀：
#   com.SideStore.SideStore.VRRAF8S4X7
# 快捷指令按"已安装 App 的包名"找动作，所以必须用带后缀的完整包名；
# 换了 Apple ID 重装 SideStore，后缀会变，要重新生成。
# 查当前值：
#   xcrun devicectl device info apps --device <UDID> | grep SideStore
SIDESTORE_BUNDLE_ID = os.environ.get(
    "SIDESTORE_BUNDLE", "com.SideStore.SideStore.VRRAF8S4X7"
)
TEAM_ID = SIDESTORE_BUNDLE_ID.rsplit(".", 1)[-1]

# 中性占位：导入前不能绑定任何具体 VPN，否则等于把别人的配置写死进包里。
# 同时 iOS 27.3 在 DefaultValue 为空时会崩，必须给一个"存在的空壳"。
VPN_PLACEHOLDER = {
    "serverAddress": "",
    "title": "VPN",
    "appDescriptor": {"BundleIdentifier": "", "Name": "", "TeamIdentifier": ""},
    "identifier": "00000000-0000-0000-0000-000000000000",
    "connected": False,
    "onDemandEnabled": False,
}


def action(identifier: str, params: dict | None = None) -> dict:
    p = {"UUID": str(uuid.uuid4()).upper()}
    if params:
        p.update(params)
    return {
        "WFWorkflowActionIdentifier": identifier,
        "WFWorkflowActionParameters": p,
    }


def build() -> dict:
    return {
        "WFWorkflowName": SHORTCUT_NAME,
        "WFWorkflowClientVersion": "4018.0.4",
        "WFWorkflowMinimumClientVersion": 900,
        "WFWorkflowMinimumClientVersionString": "900",
        "WFWorkflowIcon": {
            "WFWorkflowIconStartColor": 431817727,  # Teal
            "WFWorkflowIconGlyphNumber": 61440,
        },
        "WFWorkflowTypes": [],
        "WFQuickActionSurfaces": [],
        "WFWorkflowInputContentItemClasses": [
            "WFStringContentItem",
            "WFURLContentItem",
        ],
        "WFWorkflowOutputContentItemClasses": [],
        "WFWorkflowHasShortcutInputVariables": False,
        "WFWorkflowHasOutputFallback": False,
        # 导入时让用户选一次本地隧道（LocalDevVPN 或已有代理）
        "WFWorkflowImportQuestions": [
            {
                "ActionIndex": 0,
                "Category": "Parameter",
                "ParameterKey": "WFVPN",
                "DefaultValue": VPN_PLACEHOLDER,
            }
        ],
        "WFWorkflowActions": [
            # 1. 连接本地隧道
            action("is.workflow.actions.vpn.set", {"WFVPNOperation": "Connect"}),
            # 2. 等隧道起来
            action("is.workflow.actions.delay", {"WFDelayTime": 8}),
            # 3. SideStore 的「刷新全部应用」
            action(
                f"{SIDESTORE_BUNDLE_ID}.{SIDESTORE_INTENT}",
                {
                    "AppIntentDescriptor": {
                        "BundleIdentifier": SIDESTORE_BUNDLE_ID,
                        "AppIntentIdentifier": SIDESTORE_INTENT,
                        "Name": "SideStore",
                        "TeamIdentifier": TEAM_ID,
                    }
                },
            ),
            # 4. 给签名和安装留时间
            action("is.workflow.actions.delay", {"WFDelayTime": 45}),
            # 5. 结果提示
            action(
                "is.workflow.actions.notification",
                {
                    "WFNotificationActionTitle": "续签已执行",
                    "WFNotificationActionBody": "打开 SideStore 看 My Apps 的剩余天数是否回到 7 天",
                    "WFNotificationActionSound": True,
                },
            ),
        ],
    }


def main() -> int:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    with UNSIGNED.open("wb") as f:
        plistlib.dump(build(), f, fmt=plistlib.FMT_BINARY)

    proc = subprocess.run(
        [
            "/usr/bin/shortcuts",
            "sign",
            "--mode",
            "anyone",
            "--input",
            str(UNSIGNED),
            "--output",
            str(SIGNED),
        ],
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        print("签名失败：", proc.stderr.strip() or proc.stdout.strip(), file=sys.stderr)
        return 1

    print(f"已生成：{SIGNED.relative_to(ROOT)}（{SIGNED.stat().st_size // 1024} KB）")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
