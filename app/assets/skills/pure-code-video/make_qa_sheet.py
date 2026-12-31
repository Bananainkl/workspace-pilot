#!/usr/bin/env python3
"""Verify rendered MP4 specs with ffprobe and build a 5x5 QA contact sheet with ffmpeg."""

import argparse
import json
import shutil
import subprocess
import sys
from pathlib import Path


def probe_video(video: Path, ffprobe: str) -> dict:
    raw = subprocess.check_output(
        [
            ffprobe,
            "-v",
            "error",
            "-show_entries",
            "format=duration,size:stream=codec_type,codec_name,width,height,r_frame_rate,avg_frame_rate",
            "-of",
            "json",
            str(video),
        ],
        text=True,
    )
    data = json.loads(raw)
    streams = data.get("streams", [])
    v_stream = next((s for s in streams if s.get("codec_type") == "video"), {})
    a_stream = next((s for s in streams if s.get("codec_type") == "audio"), {})
    duration = float(data.get("format", {}).get("duration", 0) or 0)
    size_bytes = int(data.get("format", {}).get("size", 0) or video.stat().st_size)
    return {
        "duration_sec": round(duration, 3),
        "size_mb": round(size_bytes / (1024 * 1024), 2),
        "width": v_stream.get("width"),
        "height": v_stream.get("height"),
        "video_codec": v_stream.get("codec_name"),
        "fps": v_stream.get("avg_frame_rate") or v_stream.get("r_frame_rate"),
        "has_audio": bool(a_stream),
        "audio_codec": a_stream.get("codec_name"),
    }


def make_contact_sheet(video: Path, out: Path, duration: float, ffmpeg: str) -> None:
    dur = max(duration, 1.0)
    out.parent.mkdir(parents=True, exist_ok=True)
    vf = f"fps=25/{dur:.4f},scale=384:216:force_original_aspect_ratio=decrease,pad=384:216:(ow-iw)/2:(oh-ih)/2:black,tile=5x5:padding=4:margin=4:color=black"
    subprocess.run(
        [ffmpeg, "-y", "-i", str(video), "-vf", vf, "-frames:v", "1", "-q:v", "2", str(out)],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
    )


def main() -> int:
    parser = argparse.ArgumentParser(description="Validate MP4 specs and build 5x5 QA contact sheet.")
    parser.add_argument("--video", required=True, help="Path to rendered MP4 file.")
    parser.add_argument("--out", default="qa_5x5_contact_sheet.jpg", help="Output contact sheet path.")
    args = parser.parse_args()

    ffmpeg = shutil.which("ffmpeg")
    ffprobe = shutil.which("ffprobe")
    if not ffmpeg or not ffprobe:
        print(json.dumps({"ok": False, "error": "ffmpeg/ffprobe not installed; run check_env.py --bootstrap"}))
        return 1

    video = Path(args.video)
    if not video.is_file():
        print(json.dumps({"ok": False, "error": f"video not found: {video}"}))
        return 1

    meta = probe_video(video, ffprobe)
    out = Path(args.out)
    make_contact_sheet(video, out, meta["duration_sec"], ffmpeg)
    print(json.dumps({"ok": True, "meta": meta, "contact_sheet": str(out.resolve())}, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
