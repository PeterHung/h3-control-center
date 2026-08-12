#!/bin/bash

set -Eeuo pipefail

SCRIPT_DIR="$(CDPATH= cd -P -- "$(dirname -- "$0")" && pwd)"
REMOTE_URL="${H3_GIT_REMOTE:-https://github.com/PeterHung/h3-control-center.git}"
REMOTE_WEB="${REMOTE_URL%.git}"

export PATH="/opt/homebrew/bin:/usr/local/bin:${HOME}/.local/bin:${PATH}"

pause_on_exit() {
    status=$?
    if [ "$status" -eq 0 ]; then
        printf '\n[H3 Git] 完成。\n'
    else
        printf '\n[H3 Git] 執行失敗（exit code %s）。\n' "$status" >&2
    fi
    if [ -t 0 ]; then
        printf '按 Enter 關閉視窗…'
        read -r _unused || true
    fi
    return "$status"
}
trap pause_on_exit EXIT

die() {
    printf '\n[H3 Git] 錯誤：%s\n' "$*" >&2
    exit 1
}

if [ -d "$SCRIPT_DIR/h3-local-studio-git/.git" ]; then
    REPO_DIR="$SCRIPT_DIR/h3-local-studio-git"
elif [ -d "$SCRIPT_DIR/.git" ]; then
    REPO_DIR="$SCRIPT_DIR"
else
    die "找不到 h3-local-studio-git Git 專案"
fi

command -v git >/dev/null 2>&1 || die "找不到 Git，請先安裝 Xcode Command Line Tools"

printf '[H3 Git] 專案：%s\n' "$REPO_DIR"
printf '[H3 Git] 遠端：%s\n' "$REMOTE_URL"

current_branch="$(git -C "$REPO_DIR" branch --show-current)"
[ "$current_branch" = "main" ] || die "目前分支是 $current_branch；為避免推錯分支，請先切換至 main"

if [ -n "$(git -C "$REPO_DIR" status --porcelain)" ]; then
    git -C "$REPO_DIR" status --short >&2
    die "專案有尚未提交的變更，已停止推送"
fi

if git -C "$REPO_DIR" remote get-url origin >/dev/null 2>&1; then
    current_remote="$(git -C "$REPO_DIR" remote get-url origin)"
    [ "$current_remote" = "$REMOTE_URL" ] || \
        die "origin 已指向其他位置：$current_remote"
else
    git -C "$REPO_DIR" remote add origin "$REMOTE_URL"
fi

if ! command -v gh >/dev/null 2>&1; then
    command -v brew >/dev/null 2>&1 || \
        die "找不到 GitHub CLI 與 Homebrew；請先安裝 Homebrew：https://brew.sh"
    printf '\n[H3 Git] 安裝 GitHub CLI…\n'
    brew install gh
    hash -r
fi

if ! gh auth status --hostname github.com >/dev/null 2>&1; then
    printf '\n[H3 Git] 即將開啟 GitHub 瀏覽器登入。\n'
    printf '[H3 Git] 請依畫面完成授權；不需要把 Token 貼入終端。\n\n'
    gh auth login --hostname github.com --git-protocol https --web
fi

gh auth setup-git --hostname github.com

printf '\n[H3 Git] 檢查遠端分支…\n'
remote_commit="$(git -C "$REPO_DIR" ls-remote origin refs/heads/main | awk 'NR == 1 {print $1}')"

if [ -n "$remote_commit" ]; then
    git -C "$REPO_DIR" fetch --quiet origin main
    if git -C "$REPO_DIR" merge-base --is-ancestor origin/main main; then
        :
    elif git -C "$REPO_DIR" merge-base --is-ancestor main origin/main; then
        die "GitHub 的 main 比本機新；請先檢查並合併遠端內容"
    else
        die "本機與 GitHub 的 main 已分岔；為保護內容，不會強制推送"
    fi
fi

printf '[H3 Git] 推送 main…\n'
git -C "$REPO_DIR" push --set-upstream origin main

printf '\n[H3 Git] 已成功發布：%s\n' "$REMOTE_WEB"
/usr/bin/open "$REMOTE_WEB" >/dev/null 2>&1 || true
