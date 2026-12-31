#!/usr/bin/env python3
"""Generates gitignored GeneratedRelayConfig.swift from app/.env.local.json at build time.
Never prints or commits secret key values."""

import json
import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[2]
ENV_FILE = ROOT / "app" / ".env.local.json"
OUT_FILE = ROOT / "ios_native" / "WorkspacePilot" / "Services" / "GeneratedRelayConfig.swift"


def swift_escape(val: str) -> str:
    return (
        val.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
        .replace("\r", "")
    )


def main() -> None:
    data = {}
    if ENV_FILE.is_file():
        try:
            parsed = json.loads(ENV_FILE.read_text(encoding="utf-8"))
            if isinstance(parsed, dict):
                data = parsed
        except Exception:
            data = {}

    base_url = str(data.get("WORKSPACE_PILOT_RELAY_BASE_URL") or "https://api.openai.com").strip()
    api_key = str(data.get("WORKSPACE_PILOT_RELAY_API_KEY") or "").strip()
    chat_model = str(data.get("WORKSPACE_PILOT_RELAY_CHAT_MODEL") or "gpt-6.3-astra").strip()
    image_model = str(data.get("WORKSPACE_PILOT_RELAY_IMAGE_MODEL") or "gpt-image-2.6-sunburst").strip()
    deepseek_base_url = str(data.get("WORKSPACE_PILOT_DEEPSEEK_BASE_URL") or "https://api.deepseek.com/v1").strip()
    deepseek_api_key = str(data.get("WORKSPACE_PILOT_DEEPSEEK_API_KEY") or "").strip()

    content = f"""// Auto-generated at build time from app/.env.local.json (gitignored).
import Foundation

enum GeneratedRelayConfig {{
    static let baseURL: String = "{swift_escape(base_url)}"
    static let apiKey: String = "{swift_escape(api_key)}"
    static let defaultChatModel: String = "{swift_escape(chat_model)}"
    static let defaultImageModel: String = "{swift_escape(image_model)}"
    static let deepSeekBaseURL: String = "{swift_escape(deepseek_base_url)}"
    static let deepSeekAPIKey: String = "{swift_escape(deepseek_api_key)}"
}}
"""
    OUT_FILE.parent.mkdir(parents=True, exist_ok=True)
    if OUT_FILE.is_file() and OUT_FILE.read_text(encoding="utf-8") == content:
        return
    OUT_FILE.write_text(content, encoding="utf-8")


if __name__ == "__main__":
    main()
