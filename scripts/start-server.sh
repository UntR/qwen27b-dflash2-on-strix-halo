#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
ENV_FILE="$ROOT_DIR/.env"
PID_FILE="$ROOT_DIR/.run/llama-server.pid"
LOG_FILE="$ROOT_DIR/logs/llama-server.log"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "Missing $ENV_FILE. Copy .env.example to .env and edit it first." >&2
  exit 1
fi

set -a
source "$ENV_FILE"
set +a

: "${LLAMA_SERVER:?LLAMA_SERVER is required}"
: "${TARGET_MODEL:?TARGET_MODEL is required}"
: "${DRAFT_MODEL:?DRAFT_MODEL is required}"
: "${BIND_HOST:=127.0.0.1}"
: "${PORT:=8080}"
: "${MODEL_ALIAS:=qwen3.8-27b-q5-dflash2}"
: "${CONTEXT_SIZE:=65536}"
: "${PARALLEL:=1}"
: "${DRAFT_N_MAX:=4}"
: "${THREADS:=16}"
: "${BATCH_THREADS:=32}"

for file in "$LLAMA_SERVER" "$TARGET_MODEL" "$DRAFT_MODEL"; do
  if [[ ! -f "$file" ]]; then
    echo "Required file not found: $file" >&2
    exit 1
  fi
done

if [[ -f "$PID_FILE" ]]; then
  old_pid="$(<"$PID_FILE")"
  if [[ "$old_pid" =~ ^[0-9]+$ ]] && kill -0 "$old_pid" 2>/dev/null; then
    echo "Server already appears to be running with PID $old_pid." >&2
    exit 1
  fi
  rm -f -- "$PID_FILE"
fi

if command -v ss >/dev/null 2>&1 && ss -H -ltn "sport = :$PORT" | grep -q .; then
  echo "TCP port $PORT is already in use; refusing to start." >&2
  exit 1
fi

mkdir -p -- "$ROOT_DIR/.run" "$ROOT_DIR/logs"

args=(
  -m "$TARGET_MODEL"
  -md "$DRAFT_MODEL"
  -ngl 999
  -ngld 999
  -fa on
  -ctk f16
  -ctv f16
  -ctkd q8_0
  -ctvd q8_0
  -c "$CONTEXT_SIZE"
  -np "$PARALLEL"
  -b 4096
  -ub 4096
  -t "$THREADS"
  -tb "$BATCH_THREADS"
  --fit off
  --jinja
  --metrics
  --spec-type draft-dflash
  --spec-draft-n-max "$DRAFT_N_MAX"
  --alias "$MODEL_ALIAS"
  --host "$BIND_HOST"
  --port "$PORT"
)

nohup "$LLAMA_SERVER" "${args[@]}" >>"$LOG_FILE" 2>&1 &
server_pid=$!
printf '%s\n' "$server_pid" >"$PID_FILE"

sleep 1
if ! kill -0 "$server_pid" 2>/dev/null; then
  rm -f -- "$PID_FILE"
  echo "Server exited during startup. Inspect $LOG_FILE." >&2
  exit 1
fi

echo "Started llama-server with PID $server_pid."
echo "Log: $LOG_FILE"

