#!/usr/bin/env python3
"""
Zero-maintenance AltStore / SideStore / Feather source feed generator for SwiftPili.

Invoked automatically by GitHub Actions release workflows and local release scripts to produce
`altsource.json` as a rolling GitHub Release asset with zero manual editing or git commit noise.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
from pathlib import Path


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Generate AltStore / SideStore / Feather altsource.json")
    parser.add_argument("--output", required=True, help="Output path for altsource.json")
    parser.add_argument("--repo", default="haikiseven/SwiftPili", help="GitHub owner/repo")
    parser.add_argument("--version", required=True, help="Marketing version (e.g. 1.0.0)")
    parser.add_argument("--build-version", default="1", help="CFBundleVersion or monotonic build string")
    parser.add_argument("--commit", default="", help="Short git commit SHA")
    parser.add_argument("--download-url", required=True, help="Direct HTTPS download URL of the .ipa asset")
    parser.add_argument("--size", required=True, type=int, help="Exact byte size of the .ipa file")
    parser.add_argument("--sha256", default="", help="SHA-256 hex digest of the .ipa file")
    parser.add_argument("--date", default="", help="ISO-8601 release timestamp (defaults to current UTC time)")
    parser.add_argument("--changelog", default="", help="Version description / recent commits text")
    parser.add_argument("--channel-name", default="SwiftPili", help="Source display name")
    parser.add_argument("--source-url", default="", help="Canonical self URL of altsource.json")
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    now_iso = args.date or dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    repo_url = f"https://github.com/{args.repo}"
    icon_url = f"https://raw.githubusercontent.com/{args.repo}/main/docs/images/app-icon.png"

    screenshot_urls = [
        f"https://raw.githubusercontent.com/{args.repo}/main/docs/images/screen-home.png",
        f"https://raw.githubusercontent.com/{args.repo}/main/docs/images/screen-player.png",
        f"https://raw.githubusercontent.com/{args.repo}/main/docs/images/screen-bangumi.png",
        f"https://raw.githubusercontent.com/{args.repo}/main/docs/images/screen-downloads.png",
    ]

    version_desc = args.changelog.strip()
    if not version_desc:
        suffix = f" ({args.commit})" if args.commit else ""
        version_desc = f"SwiftPili Release build{suffix}."

    version_entry: dict[str, object] = {
        "version": args.version,
        "buildVersion": args.build_version,
        "date": now_iso,
        "localizedDescription": version_desc,
        "downloadURL": args.download_url,
        "size": args.size,
        "minOSVersion": "18.0",
    }
    if args.sha256:
        version_entry["sha256"] = args.sha256

    app_entry: dict[str, object] = {
        "name": "SwiftPili",
        "bundleIdentifier": "com.swiftpili.app",
        "developerName": "haikiseven",
        "subtitle": "原生 iOS / iPadOS 哔哩哔哩第三方客户端",
        "localizedDescription": (
            "100% 原生 Swift 6 / SwiftUI 打造的 iOS 与 iPadOS 哔哩哔哩第三方客户端。"
            "支持 DASH / AV1 硬解、4K AirPlay 与 DLNA 投屏、高能进度条与 AI 视频总结、"
            "互动弹幕与空降助手、自由选区 GIF 制作、CoreHaptics 震动、收藏夹批量整理及离线列表连播。"
        ),
        "iconURL": icon_url,
        "tintColor": "#FB7299",
        "category": "entertainment",
        "screenshots": screenshot_urls,
        "versions": [version_entry],
        "appPermissions": {
            "entitlements": [],
            "privacy": {
                "NSLocalNetworkUsageDescription": "用于发现并连接局域网内的 AirPlay 与 DLNA 投屏设备。",
                "NSPhotoLibraryAddUsageDescription": "用于保存导出的视频、封面图片与制作的 GIF 动图。",
            },
        },
    }

    source_payload: dict[str, object] = {
        "name": args.channel_name,
        "identifier": "com.swiftpili.source",
        "subtitle": "SwiftPili 官方自动更新侧载订阅源",
        "description": "原生 iOS / iPadOS 18+ 哔哩哔哩第三方客户端自动构建订阅源（兼容 SideStore / AltStore / Feather）。",
        "iconURL": icon_url,
        "website": repo_url,
        "tintColor": "#FB7299",
        "featuredApps": ["com.swiftpili.app"],
        "apps": [app_entry],
        "news": [],
    }
    if args.source_url:
        source_payload["sourceURL"] = args.source_url

    out_path = Path(args.output)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(source_payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"Generated {out_path} ({out_path.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
