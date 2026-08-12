#!/bin/bash

set -Eeuo pipefail

SCRIPT_DIR="$(CDPATH= cd -P -- "$(dirname -- "$0")" && pwd)"
PROJECT_ROOT="$(CDPATH= cd -P -- "$SCRIPT_DIR/.." && pwd)"
MODEL_ID="MiniMaxAI/MiniMax-H3"

REPO_DIR="${H3_REPO_DIR:-}"
MODEL_DIR="${H3_MODEL_DIR:-}"
INCLUDE_SOURCE=0
INCLUDE_TOOLS=0
DRY_RUN=0
ASSUME_YES=0

log() {
    printf '\n[%s] %s\n' "h3-cleanup" "$*"
}

warn() {
    printf '\n[h3-cleanup] 警告：%s\n' "$*" >&2
}

die() {
    printf '\n[h3-cleanup] 錯誤：%s\n' "$*" >&2
    exit 1
}

pause_on_error() {
    status=$?
    if [ "$status" -ne 0 ] && [ -t 0 ]; then
        printf '\n按 Enter 關閉視窗…' >&2
        read -r _unused || true
    fi
    return "$status"
}
trap pause_on_error EXIT

usage() {
    cat <<'EOF'
MiniMax H3 for Mac 一鍵清除腳本

用法：
  雙擊 h3-one-click-cleanup.command
  ./h3-one-click-cleanup.command [選項]

預設清除：
  - MiniMax-H3 模型、未完成下載、鎖定檔與本地下載中繼資料
  - 網頁控制台上傳的圖片暫存副本
  - h3.c 預設輸出影片及影格
  - h3.c 編譯產物
  - Hugging Face 全域快取中僅屬於 MiniMaxAI/MiniMax-H3 的目錄

預設保留：
  - h3.c 原始碼及其中的使用者修改
  - Homebrew 的 hf、FFmpeg 及其共用相依套件
  - Hugging Face 登入憑證及其他模型
  - 本清除腳本與一鍵啟用腳本

選項：
  --include-source       連 h3.c 原始碼目錄一併清除
  --include-tools        解除安裝 Homebrew 的 hf 與 ffmpeg（可能被其他專案共用）
  --all                  等同 --include-source --include-tools
  --dry-run              只顯示清除計畫，不刪除任何內容
  --repo-dir PATH        指定 h3.c 原始碼目錄
  --model-dir PATH       指定 MiniMax-H3 模型目錄
  --yes                  非互動模式確認清除；請審慎使用
  -h, --help             顯示說明

環境變數：
  H3_REPO_DIR            與 --repo-dir 相同
  H3_MODEL_DIR           與 --model-dir 相同

清除為永久刪除，不會移入垃圾桶。
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --include-source)
            INCLUDE_SOURCE=1
            ;;
        --include-tools)
            INCLUDE_TOOLS=1
            ;;
        --all)
            INCLUDE_SOURCE=1
            INCLUDE_TOOLS=1
            ;;
        --dry-run)
            DRY_RUN=1
            ;;
        --repo-dir)
            [ "$#" -ge 2 ] || die "--repo-dir 需要路徑參數"
            REPO_DIR=$2
            shift
            ;;
        --model-dir)
            [ "$#" -ge 2 ] || die "--model-dir 需要路徑參數"
            MODEL_DIR=$2
            shift
            ;;
        --yes)
            ASSUME_YES=1
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            die "未知選項：$1（請使用 --help）"
            ;;
    esac
    shift
done

if [ -z "$REPO_DIR" ]; then
    workspace_repo="$SCRIPT_DIR/../work/h3"
    fallback_repo="$SCRIPT_DIR/h3-local"
    if [ -d "$workspace_repo" ]; then
        REPO_DIR=$workspace_repo
    elif [ -d "$fallback_repo" ]; then
        REPO_DIR=$fallback_repo
    else
        REPO_DIR=$workspace_repo
    fi
fi

case "$REPO_DIR" in
    /*) ;;
    *) REPO_DIR="$PWD/$REPO_DIR" ;;
esac

if [ -d "$(dirname -- "$REPO_DIR")" ]; then
    REPO_DIR="$(CDPATH= cd -P -- "$(dirname -- "$REPO_DIR")" && pwd)/$(basename -- "$REPO_DIR")"
fi

if [ -z "$MODEL_DIR" ]; then
    MODEL_DIR="$REPO_DIR/MiniMax-H3"
fi
case "$MODEL_DIR" in
    /*) ;;
    *) MODEL_DIR="$PWD/$MODEL_DIR" ;;
esac
if [ -d "$(dirname -- "$MODEL_DIR")" ]; then
    MODEL_DIR="$(CDPATH= cd -P -- "$(dirname -- "$MODEL_DIR")" && pwd)/$(basename -- "$MODEL_DIR")"
fi

hf_home_default="${XDG_CACHE_HOME:-$HOME/.cache}/huggingface"
hf_home="${HF_HOME:-$hf_home_default}"
hf_hub_cache="${HF_HUB_CACHE:-${HUGGINGFACE_HUB_CACHE:-$hf_home/hub}}"
case "$hf_hub_cache" in
    /*) ;;
    *) hf_hub_cache="$PWD/$hf_hub_cache" ;;
esac
global_model_cache="$hf_hub_cache/models--MiniMaxAI--MiniMax-H3"
global_model_locks="$hf_hub_cache/.locks/models--MiniMaxAI--MiniMax-H3"
repo_outputs="$REPO_DIR/outputs"
control_uploads="$PROJECT_ROOT/work/h3-control-runtime/uploads"

is_dangerous_target() {
    target=${1%/}
    case "$target" in
        ""|/|/System|/Library|/Applications|/Users|/Volumes|/opt|/opt/homebrew|"$HOME"|"${HOME%/}/Documents"|"$SCRIPT_DIR"|"$PROJECT_ROOT")
            return 0
            ;;
    esac
    return 1
}

assert_safe_target() {
    label=$1
    target=$2
    if is_dangerous_target "$target"; then
        die "$label 解析成危險路徑，拒絕清除：$target"
    fi
}

assert_safe_target "原始碼目錄" "$REPO_DIR"
assert_safe_target "模型目錄" "$MODEL_DIR"
assert_safe_target "輸出目錄" "$repo_outputs"
assert_safe_target "控制台圖片暫存" "$control_uploads"
assert_safe_target "Hugging Face 模型快取" "$global_model_cache"
assert_safe_target "Hugging Face 模型鎖定目錄" "$global_model_locks"

if [ -e "$REPO_DIR" ] || [ -L "$REPO_DIR" ]; then
    if [ ! -f "$REPO_DIR/h3.c" ] || [ ! -f "$REPO_DIR/Makefile" ]; then
        die "原始碼目錄存在，但未通過 h3.c 身分檢查：$REPO_DIR"
    fi
fi

if [ -e "$MODEL_DIR" ] || [ -L "$MODEL_DIR" ]; then
    model_identity_ok=0
    if [ "$MODEL_DIR" = "$REPO_DIR/MiniMax-H3" ]; then
        model_identity_ok=1
    elif [ -e "$MODEL_DIR/FL2VA/model_index.json" ] || \
         [ -e "$MODEL_DIR/.h3-fl2va-ready" ] || \
         [ -d "$MODEL_DIR/.cache/huggingface" ]; then
        model_identity_ok=1
    fi
    [ "$model_identity_ok" -eq 1 ] || \
        die "模型目錄未通過 MiniMax-H3 身分檢查：$MODEL_DIR"
fi

case "$(basename -- "$global_model_cache")" in
    models--MiniMaxAI--MiniMax-H3) ;;
    *) die "Hugging Face 快取名稱異常，拒絕清除：$global_model_cache" ;;
esac

path_is_inside_repo() {
    case "$1" in
        "$REPO_DIR"/*) return 0 ;;
        *) return 1 ;;
    esac
}

describe_target() {
    label=$1
    target=$2
    if [ -e "$target" ] || [ -L "$target" ]; then
        size="$(du -sh "$target" 2>/dev/null | awk 'NR == 1 {print $1}')"
        [ -n "$size" ] || size="未知"
        printf '  刪除：%-24s %8s  %s\n' "$label" "$size" "$target"
        return 0
    fi
    printf '  略過：%-24s %s（不存在）\n' "$label" "$target"
    return 1
}

log "清除計畫"
printf '  模型 ID：%s\n' "$MODEL_ID"

if [ "$INCLUDE_SOURCE" -eq 1 ]; then
    describe_target "h3.c 原始碼與內含資料" "$REPO_DIR" || true
    if ! path_is_inside_repo "$MODEL_DIR"; then
        describe_target "外部 MiniMax-H3 模型" "$MODEL_DIR" || true
    fi
else
    describe_target "MiniMax-H3 模型" "$MODEL_DIR" || true
    describe_target "預設生成輸出" "$repo_outputs" || true
    if [ -f "$REPO_DIR/Makefile" ]; then
        printf '  清除：%-24s %8s  %s\n' "h3.c 編譯產物" "依現況" "${REPO_DIR}（make clean）"
    else
        printf '  略過：%-24s %s（原始碼不存在）\n' "h3.c 編譯產物" "$REPO_DIR"
    fi
fi

describe_target "HF 專屬模型快取" "$global_model_cache" || true
describe_target "HF 專屬下載鎖定檔" "$global_model_locks" || true
describe_target "控制台圖片暫存" "$control_uploads" || true

if [ "$INCLUDE_TOOLS" -eq 1 ]; then
    printf '  卸載：Homebrew hf 與 ffmpeg（保留其他套件、HF 帳號與其他模型）\n'
elif [ "$INCLUDE_SOURCE" -eq 1 ]; then
    printf '  保留：Homebrew hf／ffmpeg、HF 帳號、其他模型及兩支一鍵腳本\n'
else
    printf '  保留：h3.c 原始碼、Homebrew hf／ffmpeg、HF 帳號與其他模型\n'
fi

active_pids=""
if command -v pgrep >/dev/null 2>&1; then
    active_pids="$({
        pgrep -f "hf download $MODEL_ID" 2>/dev/null || true
        pgrep -f "$REPO_DIR/h3" 2>/dev/null || true
        pgrep -f "h3 .*MiniMax-H3" 2>/dev/null || true
    } | awk -v self="$$" -v parent="$PPID" '$1 != self && $1 != parent && !seen[$1]++')"
fi

if [ -n "$active_pids" ]; then
    warn "偵測到可能仍在下載或生成的 H3 程序；確認清除後會先正常終止："
    for pid in $active_pids; do
        process_command="$(ps -p "$pid" -o command= 2>/dev/null || true)"
        printf '  PID %s  %s\n' "$pid" "$process_command" >&2
    done
fi

if [ "$DRY_RUN" -eq 1 ]; then
    log "dry-run 完成：未停止程序，也未刪除或卸載任何內容。"
    trap - EXIT
    exit 0
fi

if [ "$ASSUME_YES" -ne 1 ]; then
    [ -t 0 ] || die "非互動模式請加上 --yes，或先用 --dry-run 檢查"
    printf '\n以上內容將永久刪除。若確認，請輸入 DELETE H3：'
    read -r confirmation
    [ "$confirmation" = "DELETE H3" ] || die "確認字串不符，已取消"
fi

if [ "$INCLUDE_TOOLS" -eq 1 ] && [ "$ASSUME_YES" -ne 1 ]; then
    printf '\nhf 與 ffmpeg 可能被其他專案共用。若仍要卸載，請輸入 DELETE TOOLS：'
    read -r tools_confirmation
    [ "$tools_confirmation" = "DELETE TOOLS" ] || die "未確認卸載共用工具，已取消全部清除"
fi

if [ -n "$active_pids" ]; then
    log "停止 H3 下載／生成程序"
    for pid in $active_pids; do
        kill -TERM "$pid" 2>/dev/null || true
    done
    sleep 2
    for pid in $active_pids; do
        if kill -0 "$pid" 2>/dev/null; then
            die "PID $pid 未正常停止；為避免下載與刪除競爭，請手動關閉該程序後重跑"
        fi
    done
fi

remove_target() {
    label=$1
    target=$2
    if [ ! -e "$target" ] && [ ! -L "$target" ]; then
        return 0
    fi
    assert_safe_target "$label" "$target"
    log "刪除 ${label}：${target}"
    /bin/rm -rf -- "$target"
}

if [ "$INCLUDE_SOURCE" -eq 1 ]; then
    if ! path_is_inside_repo "$MODEL_DIR"; then
        remove_target "外部 MiniMax-H3 模型" "$MODEL_DIR"
    fi
    remove_target "h3.c 原始碼與內含資料" "$REPO_DIR"
else
    remove_target "MiniMax-H3 模型" "$MODEL_DIR"
    remove_target "預設生成輸出" "$repo_outputs"
    if [ -f "$REPO_DIR/Makefile" ]; then
        log "清除 h3.c 編譯產物"
        if ! make -C "$REPO_DIR" clean; then
            warn "make clean 未完全成功；原始碼仍保留，可稍後再檢查"
        fi
    fi
fi

remove_target "HF 專屬模型快取" "$global_model_cache"
remove_target "HF 專屬下載鎖定檔" "$global_model_locks"
remove_target "控制台圖片暫存" "$control_uploads"

if [ "$INCLUDE_TOOLS" -eq 1 ]; then
    command -v brew >/dev/null 2>&1 || die "找不到 Homebrew，無法解除安裝工具"
    if brew list --formula hf >/dev/null 2>&1; then
        log "解除安裝 Homebrew hf"
        brew uninstall hf
    fi
    if brew list --formula ffmpeg >/dev/null 2>&1; then
        log "解除安裝 Homebrew ffmpeg"
        brew uninstall ffmpeg
    fi
fi

log "清除完成"
printf '%s\n' \
    "已清除所選 H3 資料；永久刪除無法從垃圾桶復原。" \
    "一鍵啟用與本清除腳本仍保留在：$SCRIPT_DIR"

trap - EXIT
if [ -t 0 ]; then
    printf '\n按 Enter 關閉視窗…'
    read -r _unused || true
fi
