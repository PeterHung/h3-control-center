#!/bin/bash

set -Eeuo pipefail

SCRIPT_DIR="$(CDPATH= cd -P -- "$(dirname -- "$0")" && pwd)"
PROJECT_ROOT="$(CDPATH= cd -P -- "$SCRIPT_DIR/.." && pwd)"
SERVER="$SCRIPT_DIR/h3-control-center/server.py"
CONTROL_URL="http://127.0.0.1:43173"
RUNTIME_DIR="$PROJECT_ROOT/work/h3-control-runtime"
SERVER_LOG="$RUNTIME_DIR/server.log"
SERVER_PID="$RUNTIME_DIR/server.pid"

export PATH="/opt/homebrew/bin:/usr/local/bin:${HOME}/.local/bin:${PATH}"

pause_error() {
    status=$?
    if [ "$status" -ne 0 ] && [ -t 0 ]; then
        printf '\n按 Enter 關閉視窗…' >&2
        read -r _unused || true
    fi
    return "$status"
}
trap pause_error EXIT

open_control_url() {
    if /usr/bin/open "$CONTROL_URL" >/dev/null 2>&1; then
        return 0
    fi

    for browser in "Safari" "Google Chrome" "Firefox"; do
        if /usr/bin/open -a "$browser" "$CONTROL_URL" >/dev/null 2>&1; then
            return 0
        fi
    done

    printf '[H3] 無法自動開啟瀏覽器，請手動開啟：%s\n' "$CONTROL_URL" >&2
    return 0
}

control_runtime_ok() {
    curl -fsS "$CONTROL_URL/api/status" 2>/dev/null | /usr/bin/python3 -c '
import json
import sys

try:
    status = json.load(sys.stdin)
except Exception:
    raise SystemExit(2)

if status.get("job", {}).get("running"):
    raise SystemExit(0)
if status.get("metalStatus") in ("ready", "not-configured"):
    raise SystemExit(0)
raise SystemExit(2)
'
}

stop_control_server() {
    curl -fsS -X POST \
        -H 'Content-Type: application/json' \
        -H 'X-H3-Control: local' \
        --data '{}' \
        "$CONTROL_URL/api/shutdown" >/dev/null 2>&1 || true
    attempt=0
    while [ "$attempt" -lt 20 ]; do
        if ! curl -fsS "$CONTROL_URL/api/health" >/dev/null 2>&1; then
            return 0
        fi
        attempt=$((attempt + 1))
        sleep 0.2
    done
    return 1
}

if [ ! -f "$SERVER" ]; then
    printf '[H3] 找不到控制台服務：%s\n' "$SERVER" >&2
    exit 1
fi

if curl -fsS "$CONTROL_URL/api/health" >/dev/null 2>&1; then
    if control_runtime_ok; then
        open_control_url
        trap - EXIT
        exit 0
    fi
    printf '[H3] 現有控制服務無法使用 Metal，正在以原生 Terminal 重新啟動…\n'
    stop_control_server || {
        printf '[H3] 無法停止舊控制服務。請關閉其 Terminal 視窗後重試。\n' >&2
        exit 1
    }
fi

mkdir -p "$RUNTIME_DIR"
printf '[H3] 啟動本機控制台…\n'
nohup env H3_PROJECT_ROOT="$PROJECT_ROOT" \
    /usr/bin/python3 "$SERVER" >>"$SERVER_LOG" 2>&1 </dev/null &
printf '%s\n' "$!" > "$SERVER_PID"

attempt=0
while [ "$attempt" -lt 40 ]; do
    if curl -fsS "$CONTROL_URL/api/health" >/dev/null 2>&1; then
        if control_runtime_ok; then
            printf '[H3] 控制台已啟動，Metal 狀態正常：%s\n' "$CONTROL_URL"
            open_control_url
            trap - EXIT
            exit 0
        fi
        printf '[H3] 控制台已啟動，但目前執行環境無法使用 Metal。\n' >&2
        stop_control_server || true
        tail -n 30 "$SERVER_LOG" >&2 2>/dev/null || true
        exit 1
    fi
    attempt=$((attempt + 1))
    sleep 0.25
done

printf '[H3] 控制台啟動失敗。最近紀錄：\n' >&2
tail -n 30 "$SERVER_LOG" >&2 2>/dev/null || true
exit 1
