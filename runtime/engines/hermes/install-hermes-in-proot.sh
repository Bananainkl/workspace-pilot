#!/usr/bin/env bash
# Installs NousResearch Hermes Agent (MIT) into an isolated Python 3.12 virtualenv
# inside Workspace Pilot's existing PRoot Ubuntu 24.04 rootfs (no external Termux required).
set -euo pipefail

HERMES_ROOT="${HERMES_ROOT:-/opt/workspace-pilot-engines/hermes}"
VENV_DIR="$HERMES_ROOT/venv"
PYTHON_BIN="${PYTHON_BIN:-$(command -v python3 || echo /usr/local/bin/python3)}"
HERMES_PACKAGE="${HERMES_PACKAGE:-hermes-agent}"

if [[ ! -x "$PYTHON_BIN" ]]; then
  echo "[workspace-pilot-hermes] python3 not found at $PYTHON_BIN" >&2
  exit 127
fi

mkdir -p "$HERMES_ROOT"
if [[ ! -d "$VENV_DIR" ]]; then
  echo "[workspace-pilot-hermes] creating isolated Python venv at $VENV_DIR..."
  "$PYTHON_BIN" -m venv "$VENV_DIR"
fi

"$VENV_DIR/bin/pip" install --upgrade pip wheel >/dev/null
echo "[workspace-pilot-hermes] installing $HERMES_PACKAGE..."
"$VENV_DIR/bin/pip" install --upgrade "$HERMES_PACKAGE"

cat > "$HERMES_ROOT/manifest.json" <<EOF
{
  "engine": "hermes",
  "license": "MIT",
  "venv": "$VENV_DIR",
  "package": "$HERMES_PACKAGE",
  "entrypoint": "launch-hermes-gateway.sh"
}
EOF
echo "[workspace-pilot-hermes] installed successfully into $VENV_DIR"
