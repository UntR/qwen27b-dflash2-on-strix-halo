#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
ENV_FILE="$ROOT_DIR/.env"
PID_FILE="$ROOT_DIR/.run/llama-server.pid"

if [[ ! -f "$ENV_FILE" || ! -f "$PID_FILE" ]]; then
  echo "No configured server PID was found; nothing to stop."
  exit 0
fi

set -a
source "$ENV_FILE"
set +a

: "${LLAMA_SERVER:?LLAMA_SERVER is required}"
: "${TARGET_MODEL:?TARGET_MODEL is required}"
: "${DRAFT_MODEL:?DRAFT_MODEL is required}"
: "${PORT:=8080}"
: "${MODEL_ALIAS:=qwen3.8-27b-q5-dflash2}"

pid="$(<"$PID_FILE")"
if [[ ! "$pid" =~ ^[0-9]+$ ]]; then
  echo "Invalid PID file; refusing to signal any process." >&2
  exit 1
fi

if ! kill -0 "$pid" 2>/dev/null; then
  rm -f -- "$PID_FILE"
  echo "Recorded process is no longer running. Removed stale PID file."
  exit 0
fi

if [[ ! -r "/proc/$pid/cmdline" ]]; then
  echo "Cannot inspect /proc/$pid/cmdline; refusing to stop the process." >&2
  exit 1
fi

cmdline="$(tr '\0' ' ' <"/proc/$pid/cmdline")"
for expected in "$LLAMA_SERVER" "$TARGET_MODEL" "$DRAFT_MODEL" "$MODEL_ALIAS" "$PORT"; do
  if [[ "$cmdline" != *"$expected"* ]]; then
    echo "PID $pid does not match this repository's configuration; refusing to stop it." >&2
    exit 1
  fi
done

kill -TERM "$pid"

for _ in {1..30}; do
  if ! kill -0 "$pid" 2>/dev/null; then
    rm -f -- "$PID_FILE"
    echo "Stopped llama-server PID $pid."
    exit 0
  fi
  sleep 1
done

echo "PID $pid did not exit after 30 seconds. No forced kill was sent." >&2
exit 1
