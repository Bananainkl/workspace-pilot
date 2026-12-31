#!/usr/bin/env bash
# Experimental launcher only. `danger-full-access` provides no Codex command sandbox, and
# Workspace Pilot's client-side approval policy is not an operating-system isolation boundary.
# Do not ship or enable this launcher as the production Android path until a supported
# transport, authentication, approval flow, and PRoot isolation policy are verified.
set -euo pipefail

CODEX_BIN="${CODEX_BIN:-/opt/workspace-pilot-engines/codex/codex}"
HOST="${CODEX_HOST:-127.0.0.1}"
PORT="${CODEX_PORT:-4500}"
WORKSPACE="${CODEX_WORKDIR:-$HOME/workspace}"

mkdir -p "$WORKSPACE"
cd "$WORKSPACE"

if [[ ! -x "$CODEX_BIN" ]]; then
  echo "[workspace-pilot-codex] binary not installed at $CODEX_BIN" >&2
  exit 127
fi

exec "$CODEX_BIN" app-server \
  --listen "ws://${HOST}:${PORT}" \
  --sandbox danger-full-access
