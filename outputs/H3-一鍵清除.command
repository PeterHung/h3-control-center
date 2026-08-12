#!/bin/bash

set -Eeuo pipefail

SCRIPT_DIR="$(CDPATH= cd -P -- "$(dirname -- "$0")" && pwd)"
CORE_SCRIPT="$SCRIPT_DIR/h3-one-click-cleanup.command"
CONTROL_URL="http://127.0.0.1:43173"
DRY_RUN=0

for argument in "$@"; do
    if [ "$argument" = "--dry-run" ]; then
        DRY_RUN=1
        break
    fi
done

if [ "$DRY_RUN" -eq 0 ] && command -v curl >/dev/null 2>&1; then
    curl -fsS -X POST \
        -H 'Content-Type: application/json' \
        -H 'X-H3-Control: local' \
        --data '{}' \
        "$CONTROL_URL/api/shutdown" >/dev/null 2>&1 || true
    sleep 1
fi

if [ ! -x "$CORE_SCRIPT" ]; then
    printf '[H3] 找不到核心清除腳本：%s\n' "$CORE_SCRIPT" >&2
    printf '按 Enter 關閉視窗…'
    read -r _unused || true
    exit 1
fi

exec "$CORE_SCRIPT" "$@"
