#!/usr/bin/env python3
"""Zero-dependency environment check & optional one-shot bootstrap for pure-code-video."""

import argparse
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

CJK_FONT_CANDIDATES = [
    "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
    "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc",
    "/usr/share/fonts/truetype/noto/NotoSansCJK-Regular.ttc",
    "/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc",
    "/usr/share/fonts/truetype/wqy/wqy-microhei.ttc",
    "/System/Library/Fonts/PingFang.ttc",
    "/System/Library/Fonts/Hiragino Sans GB.ttc",
]


def find_sharp() -> str | None:
    candidates = [
        "/opt/dsh/node_modules/sharp/package.json",
        "/usr/local/lib/node_modules/sharp/package.json",
    ]
    for p in candidates:
        if Path(p).is_file():
            return str(Path(p).parent)
    return None


def find_cjk_fonts() -> list[str]:
    found = [p for p in CJK_FONT_CANDIDATES if Path(p).is_file()]
    if not found and shutil.which("fc-list"):
        try:
            out = subprocess.check_output(
                ["fc-list", ":lang=zh", "file"], text=True, timeout=5, stderr=subprocess.DEVNULL
            )
            for line in out.splitlines():
                path = line.split(":", 1)[0].strip()
                if path and Path(path).is_file() and path not in found:
                    found.append(path)
                    if len(found) >= 5:
                        break
        except Exception:
            pass
    return found


def has_python_module(mod: str) -> bool:
    try:
        __import__(mod)
        return True
    except Exception:
        return False


def detect_encoders(ffmpeg: str | None) -> list[str]:
    if not ffmpeg:
        return []
    try:
        out = subprocess.check_output([ffmpeg, "-hide_banner", "-encoders"], text=True, timeout=8, stderr=subprocess.DEVNULL)
        return [enc for enc in ("h264_videotoolbox", "h264_nvenc", "libx264") if enc in out]
    except Exception:
        return []


def inspect_env() -> dict:
    ffmpeg = shutil.which("ffmpeg")
    ffprobe = shutil.which("ffprobe")
    node = shutil.which("node")
    sharp = find_sharp()
    fonts = find_cjk_fonts()
    return {
        "python": sys.executable,
        "python_version": sys.version.split()[0],
        "node": node,
        "sharp": sharp,
        "ffmpeg": ffmpeg,
        "ffprobe": ffprobe,
        "encoders": detect_encoders(ffmpeg),
        "pillow": has_python_module("PIL"),
        "edge_tts": shutil.which("edge-tts") is not None or has_python_module("edge_tts"),
        "cjk_fonts": fonts,
        "ready_for_cards": bool(node and sharp) or has_python_module("PIL"),
        "ready_for_mp4": bool(ffmpeg and ffprobe),
    }


def bootstrap() -> list[str]:
    notes: list[str] = []
    apt = shutil.which("apt-get")
    if apt and (not shutil.which("ffmpeg") or not find_cjk_fonts()):
        pkgs = []
        if not shutil.which("ffmpeg"):
            pkgs.append("ffmpeg")
        if not find_cjk_fonts():
            pkgs.append("fonts-noto-cjk")
        if pkgs:
            notes.append(f"apt-get install {' '.join(pkgs)}")
            subprocess.run([apt, "update", "-qq"], check=False)
            subprocess.run(
                [apt, "install", "-y", "--no-install-recommends", *pkgs],
                env={**os.environ, "DEBIAN_FRONTEND": "noninteractive"},
                check=False,
            )
    missing_pip = [pkg for pkg, mod in (("Pillow", "PIL"), ("edge-tts", "edge_tts")) if not has_python_module(mod)]
    if missing_pip:
        notes.append(f"pip install {' '.join(missing_pip)}")
        subprocess.run(
            [
                sys.executable,
                "-m",
                "pip",
                "install",
                "--quiet",
                "-i",
                "https://pypi.tuna.tsinghua.edu.cn/simple",
                *missing_pip,
            ],
            check=False,
        )
    return notes


def main() -> int:
    parser = argparse.ArgumentParser(description="Check or bootstrap pure-code-video environment.")
    parser.add_argument("--bootstrap", action="store_true", help="Auto-install missing ffmpeg, CJK fonts, Pillow, edge-tts.")
    args = parser.parse_args()
    actions: list[str] = []
    if args.bootstrap:
        actions = bootstrap()
    info = inspect_env()
    if actions:
        info["bootstrap_actions"] = actions
    print(json.dumps(info, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
