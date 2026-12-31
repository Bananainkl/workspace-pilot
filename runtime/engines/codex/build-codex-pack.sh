#!/usr/bin/env bash
# Builds an optional on-device OpenAI Codex (codex-rs) ARM64/x64 engine pack for Workspace Pilot v2.0.
# Runs independently of `runtime/patches/pins.json` so the baseline DSH runtime hash is untouched.
#
# Usage:
#   CODEX_SRC=/path/to/openai-codex runtime/engines/codex/build-codex-pack.sh arm64-v8a
#   CODEX_BIN=/path/to/prebuilt-codex runtime/engines/codex/build-codex-pack.sh arm64-v8a
set -euo pipefail

ABI="${1:-arm64-v8a}"
HERE="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${CODEX_PACK_OUT:-$HERE/out/$ABI}"
mkdir -p "$OUT_DIR"

case "$ABI" in
  arm64-v8a) RUST_TARGET="aarch64-unknown-linux-gnu" ;;
  x86_64)    RUST_TARGET="x86_64-unknown-linux-gnu" ;;
  *) echo "[codex-pack] unsupported ABI: $ABI (expected arm64-v8a or x86_64)" >&2; exit 1 ;;
esac

if [[ -n "${CODEX_BIN:-}" ]]; then
  [[ -f "$CODEX_BIN" ]] || { echo "[codex-pack] CODEX_BIN not found: $CODEX_BIN" >&2; exit 1; }
  cp "$CODEX_BIN" "$OUT_DIR/codex"
elif [[ -n "${CODEX_SRC:-}" ]]; then
  [[ -d "$CODEX_SRC/codex-rs" ]] || { echo "[codex-pack] codex-rs not found in $CODEX_SRC" >&2; exit 1; }
  echo "[codex-pack] compiling codex-cli for $RUST_TARGET..."
  (cd "$CODEX_SRC/codex-rs" && cargo build --release --target "$RUST_TARGET" -p codex-cli)
  cp "$CODEX_SRC/codex-rs/target/$RUST_TARGET/release/codex" "$OUT_DIR/codex"
else
  echo "[codex-pack] set CODEX_SRC=/path/to/openai-codex or CODEX_BIN=/path/to/codex" >&2
  exit 1
fi

chmod +x "$OUT_DIR/codex"
SHA="$(shasum -a 256 "$OUT_DIR/codex" | awk '{print $1}')"
SIZE="$(wc -c < "$OUT_DIR/codex" | tr -d ' ')"

cat > "$OUT_DIR/manifest.json" <<EOF
{
  "engine": "codex",
  "license": "Apache-2.0",
  "abi": "$ABI",
  "rustTarget": "$RUST_TARGET",
  "binary": "codex",
  "sizeBytes": $SIZE,
  "sha256": "$SHA",
  "entrypoint": "launch-codex-app-server.sh"
}
EOF

cp "$HERE/launch-codex-app-server.sh" "$OUT_DIR/launch-codex-app-server.sh"
chmod +x "$OUT_DIR/launch-codex-app-server.sh"
echo "[codex-pack] ready: $OUT_DIR/codex ($SIZE bytes, sha256=$SHA)"
