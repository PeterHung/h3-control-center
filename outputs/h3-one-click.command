#!/bin/bash

set -Eeuo pipefail

SCRIPT_DIR="$(CDPATH= cd -P -- "$(dirname -- "$0")" && pwd)"
SOURCE_URL="https://github.com/antirez/h3.c.git"
MODEL_ID="MiniMaxAI/MiniMax-H3"
MODEL_LICENSE_URL="https://huggingface.co/MiniMaxAI/MiniMax-H3/blob/main/LICENSE"

MODE="interactive"
PROFILE="preview"
PROMPT_TEXT=""
OUTPUT_PATH=""
REPO_DIR="${H3_REPO_DIR:-}"
MODEL_DIR="${H3_MODEL_DIR:-}"
ASSUME_YES=0
LICENSE_ACCEPTED=0
CHECK_ONLY=0

log() {
    printf '\n[%s] %s\n' "h3" "$*"
}

warn() {
    printf '\n[h3] 警告：%s\n' "$*" >&2
}

die() {
    printf '\n[h3] 錯誤：%s\n' "$*" >&2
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
MiniMax H3 for Mac 一鍵啟用腳本

用法：
  雙擊 h3-one-click.command             安裝、建置並啟動低記憶體互動模式
  ./h3-one-click.command [選項]

選項：
  --preview              256x256、22 幀、4 steps（預設，M1/32 GB 建議）
  --balanced             512x512、22 幀、20 steps、45 layers、reuse 2
  --prompt TEXT          產生單支影片，不進入互動模式
  --output PATH          指定 --prompt 的輸出 MP4
  --setup-only           只安裝、下載、編譯及執行模型資訊檢查
  --check-only           唯讀檢查，不安裝、不下載、不編譯
  --repo-dir PATH        指定 h3.c 原始碼目錄
  --model-dir PATH       指定 MiniMax-H3 模型目錄
  --yes                  自動同意安裝一般依賴（不代表接受模型授權）
  --accept-license       明確表示已閱讀並接受 MiniMax H3 模型授權
  -h, --help             顯示說明

環境變數：
  H3_REPO_DIR            與 --repo-dir 相同
  H3_MODEL_DIR           與 --model-dir 相同

重要：
  首次只下載 FL2VA，約需 144 GB；腳本要求至少保留 170 GiB 可用空間。
  模型授權排除美國、歐盟、英國及韓國等地，請依實際使用地確認資格。
EOF
}

confirm() {
    question=$1
    if [ "$ASSUME_YES" -eq 1 ]; then
        return 0
    fi
    if [ ! -t 0 ]; then
        die "$question（非互動模式請加上 --yes）"
    fi
    printf '%s [y/N] ' "$question"
    read -r reply
    case "$reply" in
        y|Y|yes|YES|Yes) return 0 ;;
        *) return 1 ;;
    esac
}

run() {
    printf '[h3] 執行：'
    printf '%q ' "$@"
    printf '\n'
    "$@"
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --preview)
            PROFILE="preview"
            ;;
        --balanced)
            PROFILE="balanced"
            ;;
        --prompt)
            [ "$#" -ge 2 ] || die "--prompt 需要文字參數"
            PROMPT_TEXT=$2
            MODE="oneshot"
            shift
            ;;
        --output)
            [ "$#" -ge 2 ] || die "--output 需要路徑參數"
            OUTPUT_PATH=$2
            shift
            ;;
        --setup-only)
            MODE="setup"
            ;;
        --check-only)
            CHECK_ONLY=1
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
        --accept-license)
            LICENSE_ACCEPTED=1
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
    if [ -d "$workspace_repo/.git" ]; then
        REPO_DIR="$(CDPATH= cd -P -- "$workspace_repo" && pwd)"
    else
        REPO_DIR="$SCRIPT_DIR/h3-local"
    fi
fi

if [ -z "$MODEL_DIR" ]; then
    MODEL_DIR="$REPO_DIR/MiniMax-H3"
fi

case "$REPO_DIR" in
    /*) ;;
    *) REPO_DIR="$PWD/$REPO_DIR" ;;
esac
case "$MODEL_DIR" in
    /*) ;;
    *) MODEL_DIR="$PWD/$MODEL_DIR" ;;
esac

export PATH="/opt/homebrew/bin:/usr/local/bin:${HOME}/.local/bin:${PATH}"

if [ "$(uname -s)" != "Darwin" ]; then
    die "h3.c 只支援 macOS"
fi
if [ "$(uname -m)" != "arm64" ]; then
    die "h3.c 需要 Apple Silicon（目前架構：$(uname -m)）"
fi

memory_bytes="$(sysctl -n hw.memsize 2>/dev/null || printf '0')"
if [ "$memory_bytes" -gt 0 ]; then
    memory_gib=$((memory_bytes / 1024 / 1024 / 1024))
else
    memory_gib="未知"
fi

available_kib="$(df -Pk "$SCRIPT_DIR" | awk 'NR == 2 {print $4}')"
available_gib=$((available_kib / 1024 / 1024))

print_check() {
    label=$1
    shift
    if "$@" >/dev/null 2>&1; then
        printf '  ✓ %s\n' "$label"
        return 0
    fi
    printf '  ✗ %s\n' "$label"
    return 1
}

if [ "$CHECK_ONLY" -eq 1 ]; then
    log "唯讀環境檢查"
    printf '  硬體：Apple Silicon，記憶體 %s GiB\n' "$memory_gib"
    printf '  可用空間：%s GiB\n' "$available_gib"
    check_status=0
    print_check "Xcode Command Line Tools" xcode-select -p || check_status=1
    print_check "Git" command -v git || check_status=1
    print_check "Clang" command -v clang || check_status=1
    print_check "Make" command -v make || check_status=1
    print_check "FFmpeg" command -v ffmpeg || check_status=1
    print_check "FFprobe" command -v ffprobe || check_status=1
    print_check "Hugging Face CLI（hf）" hf --help || check_status=1
    if [ -f "$REPO_DIR/Makefile" ]; then
        printf '  ✓ h3.c 原始碼：%s\n' "$REPO_DIR"
    else
        printf '  ✗ h3.c 原始碼尚未下載：%s\n' "$REPO_DIR"
        check_status=1
    fi
    if [ -f "$MODEL_DIR/.h3-fl2va-ready" ]; then
        printf '  ✓ FL2VA 模型已由此腳本完成下載\n'
    else
        printf '  ✗ FL2VA 模型尚未完成下載\n'
        check_status=1
    fi
    exit "$check_status"
fi

log "平台確認：Apple Silicon，記憶體 ${memory_gib} GiB，可用空間 ${available_gib} GiB"

if ! xcode-select -p >/dev/null 2>&1; then
    log "需要安裝 Xcode Command Line Tools"
    xcode-select --install || true
    die "請完成 Apple 安裝視窗後重新執行本腳本"
fi

for required_command in git clang make curl; do
    command -v "$required_command" >/dev/null 2>&1 || \
        die "缺少必要命令：$required_command"
done

if [ ! -d "$REPO_DIR" ]; then
    log "下載 h3.c 原始碼"
    mkdir -p "$(dirname -- "$REPO_DIR")"
    run git clone --depth 1 "$SOURCE_URL" "$REPO_DIR"
elif [ ! -f "$REPO_DIR/Makefile" ] || [ ! -f "$REPO_DIR/h3.c" ]; then
    die "原始碼目錄已存在但不是 h3.c：$REPO_DIR"
else
    log "沿用現有原始碼，不自動更新或覆蓋：$REPO_DIR"
fi

if ! command -v ffmpeg >/dev/null 2>&1 || ! command -v ffprobe >/dev/null 2>&1; then
    command -v brew >/dev/null 2>&1 || \
        die "缺少 FFmpeg，且找不到 Homebrew。請先安裝 Homebrew：https://brew.sh"
    confirm "缺少 FFmpeg／FFprobe，是否允許更新 Homebrew 並安裝 ffmpeg？" || \
        die "需要 FFmpeg／FFprobe 才能輸入媒體及輸出 MP4"
    log "更新 Homebrew（目前版本若不支援本版 macOS，這一步是必要的）"
    run brew update
    run brew install ffmpeg
fi

if ! hf --help >/dev/null 2>&1; then
    command -v brew >/dev/null 2>&1 || \
        die "缺少 Hugging Face CLI，且找不到 Homebrew。請先安裝 Homebrew：https://brew.sh"
    confirm "缺少 Hugging Face CLI，是否由 Homebrew 安裝 hf（含相容的 Python）？" || \
        die "需要 hf CLI 下載模型"
    log "透過 Homebrew 安裝 Hugging Face CLI"
    run brew install hf
    hash -r
fi
hf --help >/dev/null 2>&1 || \
    die "hf 安裝後仍無法執行；請執行 'brew doctor' 檢查 Homebrew"

model_ready_marker="$MODEL_DIR/.h3-fl2va-ready"
if [ ! -f "$model_ready_marker" ]; then
    log "模型授權確認"
    printf '%s\n' \
        "MiniMax H3 權重不是 MIT；使用即表示接受其 Community License。" \
        "排除地區包括美國、歐盟、英國與韓國。" \
        "授權全文：$MODEL_LICENSE_URL" \
        "本腳本只下載 FL2VA，約 144 GB。"
    if [ "$LICENSE_ACCEPTED" -ne 1 ]; then
        [ -t 0 ] || die "非互動模式必須加上 --accept-license"
        printf '\n若你已閱讀、使用地符合資格並接受授權，請輸入 ACCEPT：'
        read -r license_reply
        [ "$license_reply" = "ACCEPT" ] || die "未接受模型授權，已停止"
    fi

    mkdir -p "$MODEL_DIR"
    model_parent="$(CDPATH= cd -P -- "$(dirname -- "$MODEL_DIR")" && pwd)"
    model_available_kib="$(df -Pk "$model_parent" | awk 'NR == 2 {print $4}')"
    required_kib=$((170 * 1024 * 1024))
    if [ "$model_available_kib" -lt "$required_kib" ]; then
        model_available_gib=$((model_available_kib / 1024 / 1024))
        die "模型磁碟空間不足：目前 ${model_available_gib} GiB，至少需要 170 GiB"
    fi

    log "下載 FL2VA 模型；中斷後重跑可續傳"
    run hf download "$MODEL_ID" \
        --include "model_index.json" \
        --include "FL2VA/*" \
        --local-dir "$MODEL_DIR"
    touch "$model_ready_marker"
else
    log "FL2VA 模型已就緒：$MODEL_DIR"
fi

log "編譯 h3.c"
cpu_jobs="$(sysctl -n hw.ncpu 2>/dev/null || printf '8')"
run make -C "$REPO_DIR" -j"$cpu_jobs"

mkdir -p "$REPO_DIR/outputs"

log "檢查模型佈局與 Metal 裝置"
run "$REPO_DIR/h3" --info -d "$MODEL_DIR"

if [ "$MODE" = "setup" ]; then
    log "安裝完成。之後雙擊本腳本即可啟動。"
    trap - EXIT
    exit 0
fi

if [ "$PROFILE" = "balanced" ]; then
    WIDTH=512
    HEIGHT=512
    FRAMES=22
    STEPS=20
    LAYERS=45
    REUSE=2
else
    WIDTH=256
    HEIGHT=256
    FRAMES=22
    STEPS=4
    LAYERS=50
    REUSE=1
fi

h3_args=(
    -d "$MODEL_DIR"
    --width "$WIDTH"
    --height "$HEIGHT"
    --frames "$FRAMES"
    --steps "$STEPS"
    --layers "$LAYERS"
    --reuse "$REUSE"
    --ssd-streaming
    --profile
)

if [ "$MODE" = "oneshot" ]; then
    if [ -z "$OUTPUT_PATH" ]; then
        OUTPUT_PATH="$REPO_DIR/outputs/h3-$(date '+%Y%m%d-%H%M%S').mp4"
    elif [ "${OUTPUT_PATH#/}" = "$OUTPUT_PATH" ]; then
        OUTPUT_PATH="$PWD/$OUTPUT_PATH"
    fi
    mkdir -p "$(dirname -- "$OUTPUT_PATH")"
    h3_args+=( -p "$PROMPT_TEXT" -o "$OUTPUT_PATH" )
    log "開始單次生成：$OUTPUT_PATH"
else
    log "啟動互動模式。輸入 !help 查看命令，Ctrl-D 離開。"
fi

cd "$REPO_DIR"
run ./h3 "${h3_args[@]}"

if [ "$MODE" = "oneshot" ]; then
    log "完成：$OUTPUT_PATH"
else
    log "H3 已結束"
fi

trap - EXIT
if [ -t 0 ]; then
    printf '\n按 Enter 關閉視窗…'
    read -r _unused || true
fi
