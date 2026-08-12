#!/bin/bash

set -Eeuo pipefail

SCRIPT_DIR="$(CDPATH= cd -P -- "$(dirname -- "$0")" && pwd)"
CORE_SCRIPT="$SCRIPT_DIR/h3-one-click.command"

if [ ! -x "$CORE_SCRIPT" ]; then
    printf '[H3] 找不到核心部署腳本：%s\n' "$CORE_SCRIPT" >&2
    printf '按 Enter 關閉視窗…'
    read -r _unused || true
    exit 1
fi

exec "$CORE_SCRIPT" --setup-only "$@"
