#!/usr/bin/env bash
# Runs the NousResearch Hermes Agent local gateway on loopback inside Workspace Pilot PRoot.
set -euo pipefail

HERMES_ROOT="${HERMES_ROOT:-/opt/workspace-pilot-engines/hermes}"
HERMES_BIN="$HERMES_ROOT/venv/bin/hermes"
HOST="${HERMES_HOST:-127.0.0.1}"
PORT="${HERMES_PORT:-18789}"
HOME_DIR="${HERMES_HOME:-$HOME/.hermes}"

mkdir -p "$HOME_DIR"
export HERMES_HOME="$HOME_DIR"

if [[ ! -x "$HERMES_BIN" ]]; then
  echo "[workspace-pilot-hermes] hermes binary not found at $HERMES_BIN; run install-hermes-in-proot.sh first" >&2
  exit 127
fi

exec "$HERMES_BIN" gateway --host "$HOST" --port "$PORT"
