#!/bin/bash

# Script to free up cache space on macOS
# This script safely clears various cache directories

set -e

# Refuse root: pip disables its cache under root (~/Library/Caches is user-owned), so
# `pip cache purge` fails and aborts the run, and root leaves root-owned files in $HOME.
if [ "$(id -u)" -eq 0 ]; then
    echo 'run without sudo: everything it cleans is user-owned, and root leaves root-owned files in $HOME' >&2
    exit 1
fi

# --dry-run: report what would be freed without deleting anything or answering prompts.
# Space freed by tool-driven steps (pre-commit gc, git gc, Docker, brew, package managers)
# can't be estimated in advance, so it is not included in the dry-run total.
DRY_RUN=0
case "${1:-}" in
    "") ;;
    --dry-run) DRY_RUN=1 ;;
    *) echo "Usage: $0 [--dry-run]" >&2; exit 1 ;;
esac

# Run a destructive command unless in dry-run mode
act() {
    [ "$DRY_RUN" = 1 ] && return 0
    "$@"
}

# read -p replacement: in dry-run, never prompts and answers "no"
ask() {
    if [ "$DRY_RUN" = 1 ]; then
        echo "$1[dry-run: skipped]"
        confirm=n
    else
        read -r -p "$1" confirm
    fi
}

# Claude Code conversation transcripts (*.jsonl) older than this are proposed for
# deletion in the final alert below (opt-in, never automatic). Only the transcript
# files are targeted — memory notes (memory/*.md) are untouched either way.
CLAUDE_CONV_PURGE_DAYS=7

# Same for Codex rollout transcripts (~/.codex/{sessions,archived_sessions}/**/rollout-*.jsonl[.zst]).
CODEX_CONV_PURGE_DAYS=14

# Same for Pi session transcripts (~/.pi/agent/sessions/<cwd>/*.jsonl).
PI_CONV_PURGE_DAYS=14

# Root scanned for repo-local build caches (Nx, Turbo, Next, node_modules/.cache, Python tool caches)
CODE_ROOT="$HOME/git"

# Repos and worktrees with no source file modified in this many days get node_modules/.venv/dist etc. removed
STALE_DAYS=1

# Repos whose .git exceeds this size get `git gc` (at most once per GIT_GC_INTERVAL_DAYS)
GIT_GC_MIN_KB=$((300 * 1024))
GIT_GC_INTERVAL_DAYS=30
GIT_GC_STAMP="$HOME/.cache/free-cache-git-gc.stamp"

# Apps whose Electron/Chromium caches are cleared (dirs under ~/Library/Application Support)
ELECTRON_APPS=(Postman)
ELECTRON_CACHE_SUBDIRS=(Cache "Code Cache" GPUCache DawnCache DawnGraphiteCache DawnWebGPUCache "Service Worker/CacheStorage" "Service Worker/ScriptCache")

# Running total of space actually freed (KB), tracked per-operation rather than
# inferred from a before/after `df` snapshot — `df` on APFS is unreliable for this
# since deleted blocks can stay "purgeable" (not yet reported as free) for a while.
TOTAL_FREED_KB=0

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Function to get directory size
get_size() {
    if [ -d "$1" ]; then
        du -sh "$1" 2>/dev/null | awk '{print $1}'
    else
        echo "0B"
    fi
}

# Function to get directory size in bytes (for calculation)
get_size_bytes() {
    if [ -d "$1" ]; then
        local size
        size=$(du -sk "$1" 2>/dev/null | awk '{print $1}')
        echo "${size:-0}"
    else
        echo "0"
    fi
}

# Allocated size of a single file in KB (0 if missing) — sparse files report their real footprint
get_file_kb() {
    if [ -f "$1" ]; then
        du -sk "$1" 2>/dev/null | awk '{print $1}'
    else
        echo "0"
    fi
}

# Human label for a pid. Claude Code CLI processes are all named "claude", so map them
# to their session via ~/.claude/sessions/<pid>.json (name, cwd, tty, session id).
describe_pid() {
    local pid=$1 comm meta name cwd sid tty
    comm=$(ps -p "$pid" -o comm= 2>/dev/null)
    meta="$HOME/.claude/sessions/$pid.json"
    if [ "${comm##*/}" = "claude" ] && [ -f "$meta" ]; then
        name=$(grep -o '"name":"[^"]*"' "$meta" | head -1 | sed 's/"name":"//;s/"$//')
        cwd=$(grep -o '"cwd":"[^"]*"' "$meta" | head -1 | sed 's/"cwd":"//;s/"$//')
        sid=$(grep -o '"sessionId":"[^"]*"' "$meta" | head -1 | sed 's/"sessionId":"//;s/"$//')
        tty=$(ps -p "$pid" -o tty= 2>/dev/null | tr -d ' ')
        echo "claude \"${name:-unnamed}\" — ${cwd/#"$HOME"/\~} (tty $tty, session ${sid:0:8})"
    else
        echo "${comm##*/}"
    fi
}

# Function to clear cache directory
# Optional remaining args: names of entries directly under cache_dir to skip (e.g. a
# cache that's expensive to redownload, like Playwright's browser binaries, or one
# managed by its own tool, like Homebrew's).
clear_cache() {
    local cache_dir=$1
    local description=$2
    shift 2
    local excludes=("$@")

    if [ ! -d "$cache_dir" ]; then
        echo -e "${YELLOW}⚠️  $description: Directory not found, skipping${NC}"
        return
    fi

    local size_before=$(get_size_bytes "$cache_dir")
    local size_before_human=$(get_size "$cache_dir")

    echo -e "${YELLOW}Clearing: $description${NC}"
    echo "  Location: $cache_dir"
    echo "  Size before: $size_before_human"

    local prune_args=()
    for name in ${excludes[@]+"${excludes[@]}"}; do
        prune_args+=(! -name "$name")
    done

    # Remove contents but keep directory structure
    local size_freed
    if [ "$DRY_RUN" = 1 ]; then
        size_freed=$(find "$cache_dir" -mindepth 1 -maxdepth 1 "${prune_args[@]}" -exec du -sk {} + 2>/dev/null | awk '{s+=$1} END {print s+0}')
    else
        find "$cache_dir" -mindepth 1 -maxdepth 1 "${prune_args[@]}" -exec rm -rf {} + 2>/dev/null || true
        size_freed=$((size_before - $(get_size_bytes "$cache_dir")))
    fi
    local size_freed_mb=$((size_freed / 1024))

    if [ "$size_freed" -gt 0 ]; then
        TOTAL_FREED_KB=$((TOTAL_FREED_KB + size_freed))
    fi

    if [ $size_freed_mb -gt 0 ]; then
        echo -e "${GREEN}  ✓ Freed: ${size_freed_mb}MB${NC}"
    else
        echo -e "${GREEN}  ✓ Already clean${NC}"
    fi
    echo ""
}

# Prune VS Code-style workspaceStorage entries whose folder no longer exists on disk.
# Only local file:// folders without URL-encoding are judged; remote/encoded URIs are kept
# since their path can't be checked with a plain -d test.
prune_workspace_storage() {
    local storage_dir=$1
    local app=$2
    [ -d "$storage_dir" ] || return 0
    echo -e "${YELLOW}Pruning: $app workspaceStorage (orphaned workspaces)${NC}"
    local pruned=0 ws_dir folder size_kb
    for ws_dir in "$storage_dir"/*/; do
        [ -f "$ws_dir/workspace.json" ] || continue
        folder=$(grep -o '"folder":"file://[^"]*"' "$ws_dir/workspace.json" 2>/dev/null | head -1 | sed 's/"folder":"file:\/\///;s/"//')
        [[ -n "$folder" && "$folder" != *%* ]] || continue
        if [ ! -d "$folder" ]; then
            size_kb=$(du -sk "$ws_dir" 2>/dev/null | awk '{print $1}')
            act rm -rf "$ws_dir"
            pruned=$((pruned + ${size_kb:-0}))
        fi
    done
    if [ "$pruned" -gt 0 ]; then
        TOTAL_FREED_KB=$((TOTAL_FREED_KB + pruned))
        echo -e "${GREEN}  ✓ Freed: $((pruned / 1024))MB (orphaned workspaces)${NC}"
    else
        echo -e "${GREEN}  ✓ No orphaned workspaces found${NC}"
    fi
    echo ""
}

echo -e "${GREEN}========================================${NC}"
echo -e "${GREEN}macOS Cache Cleanup Script${NC}"
echo -e "${GREEN}========================================${NC}"
echo ""

# Check available space before
echo -e "${YELLOW}Current disk space:${NC}"
df -h / | tail -1
echo ""

# Get initial free space
initial_free=$(df -k / | tail -1 | awk '{print $4}')

# User caches (keep Homebrew — "brew cleanup" below manages its own cache, otherwise
# it has to re-download the ~15MB API JSON on every run)
clear_cache "$HOME/Library/Caches" "User Library Caches" "Homebrew"

# Playwright browser binaries (re-downloaded on next `npx playwright install`/test run)
clear_cache "$HOME/Library/Caches/ms-playwright" "Playwright Browser Binaries"

# Browser caches (optional - uncomment if needed)
# clear_cache "$HOME/Library/Caches/Google/Chrome" "Chrome Cache"
# clear_cache "$HOME/Library/Caches/com.apple.Safari" "Safari Cache"
# clear_cache "$HOME/Library/Caches/com.mozilla.firefox" "Firefox Cache"

# Google Chrome caches
for chrome_profile in "$HOME/Library/Application Support/Google/Chrome/Default" "$HOME/Library/Application Support/Google/Chrome/Profile "*; do
    [ -d "$chrome_profile" ] || continue
    profile_name=$(basename "$chrome_profile")
    clear_cache "$chrome_profile/Cache" "Chrome Cache ($profile_name)"
    clear_cache "$chrome_profile/Code Cache" "Chrome Code Cache ($profile_name)"
    clear_cache "$chrome_profile/GPUCache" "Chrome GPU Cache ($profile_name)"
    clear_cache "$chrome_profile/Service Worker/CacheStorage" "Chrome Service Worker Cache ($profile_name)"
done
clear_cache "$HOME/Library/Application Support/Google/Chrome/OptGuideOnDeviceModel" "Chrome on-device AI model"
clear_cache "$HOME/Library/Application Support/Google/GoogleUpdater/crx_cache" "Google Updater crx_cache"

# Nx global task cache + project graph DB (rebuilt on next nx run)
clear_cache "$HOME/.nx" "Nx global cache"

# Xcode derived data (if exists)
clear_cache "$HOME/Library/Developer/Xcode/DerivedData" "Xcode Derived Data"

# Xcode archives (if exists)
clear_cache "$HOME/Library/Developer/Xcode/Archives" "Xcode Archives"

# Repo-local build caches — all regenerated on next build/lint/test; only cost is a cold rebuild.
# node_modules is pruned (except its .cache) so the scan stays fast; depth covers
# <repo>/.claude/worktrees/<wt>/packages/<pkg>/.turbo.
if [ -d "$CODE_ROOT" ]; then
    while IFS= read -r dir; do
        [ "$(get_size_bytes "$dir")" -gt 0 ] || continue
        clear_cache "$dir" "Repo build cache"
    done < <(find "$CODE_ROOT" -maxdepth 7 \
        \( -name .git -o \( -path '*/node_modules/*' ! -path '*/node_modules/.cache' \) \) -prune -o \
        -type d \( -path '*/.nx/cache' -o -path '*/.nx/workspace-data' -o -name .turbo \
            -o -path '*/node_modules/.cache' -o -path '*/.next/cache' -o -path '*/.next/dev' \
            -o -name .pytest_cache -o -name .mypy_cache -o -name .ruff_cache \) \
        -print -prune 2>/dev/null)
else
    echo -e "${YELLOW}⚠️  Repo build caches: $CODE_ROOT not found, skipping${NC}"
    echo ""
fi

# Dependency/build dirs in git clones and worktrees with no source file edited for STALE_DAYS.
# Only gitignored dirs are removed; reinstall/rebuild if the repo is picked up again.
# Submodules also have a .git file, so only gitdirs pointing into .git/worktrees count.
# A clone's own scan skips client worktree dirs (.claude, .codex): each worktree is judged on its own activity.
# Directories belonging to another repository (nested clones, above or below the dir) are skipped.
if [ -d "$CODE_ROOT" ]; then
    echo -e "${YELLOW}Clearing: deps/build output in repos and worktrees untouched for ${STALE_DAYS}+ days${NC}"
    WT_PRUNE=(-path '*/.claude/worktrees' -o -path '*/.codex/worktrees')
    STALE_PRUNE=(-name .git -o -name node_modules -o -name .venv -o -name venv -o -name dist -o -name .expo -o -name .next -o -name .turbo -o -name build -o "${WT_PRUNE[@]}")
    while IFS= read -r gitpath; do
        if [ -f "$gitpath" ]; then
            grep -q '/worktrees/' "$gitpath" 2>/dev/null || continue
        fi
        wt=$(dirname "$gitpath")
        wt_top=$(git -C "$wt" rev-parse --show-toplevel 2>/dev/null) || continue
        [ -z "$(find "$wt" \( "${STALE_PRUNE[@]}" \) -prune -o -type f -mtime "-${STALE_DAYS}" -print -quit 2>/dev/null)" ] || continue
        while IFS= read -r dir; do
            # Trailing slash: venvs ignore themselves through an inner `*` .gitignore, which
            # only matches when the directory is named with a slash.
            git -C "$wt" check-ignore -q "$dir/" 2>/dev/null || continue
            # Nested clones are not visible to the outer repo's ignore rules or ls-files.
            dir_top=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) || continue
            [ "$dir_top" = "$wt_top" ] || continue
            # Captured without a pipe: an unreadable subtree stops the deletion, as for ls-files.
            nested=$(find "$dir" -name .git -print -quit) || continue
            [ -z "$nested" ] || continue
            # Keep any tracked file or untracked-but-not-ignored file: an inner .gitignore can
            # re-include files (`!keep`) under a directory that check-ignore reports as ignored.
            # Captured without a pipe so a failing git command stops the deletion.
            kept=$(git -C "$wt" ls-files --cached --others --exclude-standard -- "$dir") || continue
            [ -z "$kept" ] || continue
            size_kb=$(get_size_bytes "$dir")
            act rm -rf "$dir"
            TOTAL_FREED_KB=$((TOTAL_FREED_KB + size_kb))
            echo -e "${GREEN}  ✓ Removed $dir ($((size_kb / 1024))MB)${NC}"
        done < <(find "$wt" -maxdepth 4 \( -name .git -o "${WT_PRUNE[@]}" \) -prune -o -type d \
            \( -name node_modules -o -name .venv -o -name venv -o -name dist -o -name build -o -name .expo -o -name .next \) -print -prune 2>/dev/null)
    done < <(find "$CODE_ROOT" -maxdepth 5 -name node_modules -prune -o -name .git -prune -print 2>/dev/null)
    echo ""
fi

# Worktrees under <repo>/.claude/worktrees whose branch is already merged into the remote default
# branch and whose tree is clean. Stale registrations are pruned silently; removal is confirmed.
if [ -d "$CODE_ROOT" ]; then
    merged_wts=()
    merged_wt_repos=()
    while IFS= read -r gitdir; do
        repo=$(dirname "$gitdir")
        act git -C "$repo" worktree prune 2>/dev/null || true
        trunk=$(git -C "$repo" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null) || continue
        wt_path=""
        while IFS= read -r line; do
            case "$line" in
                "worktree "*) wt_path=${line#worktree } ;;
                "branch "*)
                    [[ "$wt_path" == "$repo/.claude/worktrees/"* ]] || continue
                    git -C "$repo" merge-base --is-ancestor "${line#branch }" "$trunk" 2>/dev/null || continue
                    [ -z "$(git -C "$wt_path" status --porcelain 2>/dev/null)" ] || continue
                    merged_wts+=("$wt_path")
                    merged_wt_repos+=("$repo")
                    ;;
            esac
        done < <(git -C "$repo" worktree list --porcelain 2>/dev/null)
    done < <(find "$CODE_ROOT" -maxdepth 2 -name .git -type d 2>/dev/null)

    if [ "${#merged_wts[@]}" -gt 0 ]; then
        echo -e "${RED}⚠️  Worktrees whose branch is merged into trunk (clean tree)${NC}"
        total_kb=0
        for i in "${!merged_wts[@]}"; do
            size_kb=$(get_size_bytes "${merged_wts[$i]}")
            total_kb=$((total_kb + size_kb))
            echo "  $((i+1)). ${merged_wts[$i]} ($((size_kb / 1024))MB)"
        done
        echo ""
        ask "Remove these ${#merged_wts[@]} worktree(s) now? [y/N] "
        if [[ "$confirm" =~ ^[Yy]$ ]]; then
            for i in "${!merged_wts[@]}"; do
                act git -C "${merged_wt_repos[$i]}" worktree remove "${merged_wts[$i]}" 2>/dev/null || true
            done
            TOTAL_FREED_KB=$((TOTAL_FREED_KB + total_kb))
            echo -e "${GREEN}  ✓ Worktrees removed${NC}"
        else
            echo -e "${YELLOW}  Skipped.${NC}"
        fi
        echo ""
    fi
fi

# git gc on bloated .git dirs, throttled by a stamp file since it is slow
if [ -d "$CODE_ROOT" ] && { [ ! -f "$GIT_GC_STAMP" ] || [ -n "$(find "$GIT_GC_STAMP" -mtime "+${GIT_GC_INTERVAL_DAYS}" 2>/dev/null)" ]; }; then
    echo -e "${YELLOW}Running: git gc on repos with .git > $((GIT_GC_MIN_KB / 1024))MB${NC}"
    while IFS= read -r gitdir; do
        size_before=$(get_size_bytes "$gitdir")
        [ "$size_before" -gt "$GIT_GC_MIN_KB" ] || continue
        repo=$(dirname "$gitdir")
        act timeout 30 git -C "$repo" remote prune origin &>/dev/null || true
        act git -C "$repo" gc --prune=now --quiet 2>/dev/null || true
        size_freed=$((size_before - $(get_size_bytes "$gitdir")))
        [ "$size_freed" -gt 0 ] && TOTAL_FREED_KB=$((TOTAL_FREED_KB + size_freed))
        echo -e "${GREEN}  ✓ $repo: freed $((size_freed / 1024))MB${NC}"
    done < <(find "$CODE_ROOT" -maxdepth 2 -name .git -type d 2>/dev/null)
    act mkdir -p "$(dirname "$GIT_GC_STAMP")"
    act touch "$GIT_GC_STAMP"
    echo ""
fi

# Jest and Metro/haste-map caches live in $TMPDIR, not in the repo (same as `expo start -c`)
echo -e "${YELLOW}Clearing: Jest / Metro / haste-map caches in \$TMPDIR${NC}"
for tmp_cache in "${TMPDIR:-/tmp}"/jest_* "${TMPDIR:-/tmp}"/metro-* "${TMPDIR:-/tmp}"/haste-map-*; do
    [ -e "$tmp_cache" ] || continue
    size_kb=$(du -sk "$tmp_cache" 2>/dev/null | awk '{print $1}')
    act rm -rf "$tmp_cache"
    TOTAL_FREED_KB=$((TOTAL_FREED_KB + ${size_kb:-0}))
    echo -e "${GREEN}  ✓ Removed $tmp_cache ($((${size_kb:-0} / 1024))MB)${NC}"
done
echo ""

# Per-run temp dirs, aged one by one after a day: every pytest run renews the mtime of
# pytest-of-<user>, so the 3-day sweep below never sees that parent as stale.
# -mmin, because BSD and GNU find round -mtime differently.
echo -e "${YELLOW}Clearing: pytest, Playwright and pip temp dirs older than 1 day${NC}"
while IFS= read -r -d '' entry; do
    size_kb=$(get_size_bytes "$entry")
    act rm -rf "$entry" 2>/dev/null || continue
    TOTAL_FREED_KB=$((TOTAL_FREED_KB + size_kb))
    echo -e "${GREEN}  ✓ Removed $entry ($((size_kb / 1024))MB)${NC}"
done < <(
    tmp_root="${TMPDIR:-/tmp}"
    find "${tmp_root%/}/" -mindepth 1 -maxdepth 1 -type d \
        \( -name 'playwright-download-*' -o -name 'pip-unpack-*' \) -mmin +1440 -print0 2>/dev/null
    find "${tmp_root%/}"/pytest-of-* -mindepth 1 -maxdepth 1 -type d -name 'pytest-*' -mmin +1440 -print0 2>/dev/null
)
echo ""

# Node's compile cache also renews its own mtime (one subdir per Node version)
clear_cache "${TMPDIR:-/tmp}/node-compile-cache" "Node compile cache"

# Stale entries in the per-user temp (T) and cache (C) dirs under /private/var/folders
echo -e "${YELLOW}Clearing: entries untouched for 3+ days in user temp/cache dirs${NC}"
for user_dir in "$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null)" "$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)"; do
    [ -d "$user_dir" ] || continue
    while IFS= read -r -d '' entry; do
        size_kb=$(du -sk "$entry" 2>/dev/null | awk '{print $1}')
        act rm -rf "$entry" 2>/dev/null || continue
        TOTAL_FREED_KB=$((TOTAL_FREED_KB + ${size_kb:-0}))
        echo -e "${GREEN}  ✓ Removed $entry ($((${size_kb:-0} / 1024))MB)${NC}"
    done < <(find "$user_dir" -mindepth 1 -maxdepth 1 -mtime +3 ! -name 'com.apple.*' ! -type s -print0 2>/dev/null)
done
echo ""

# npm cache (if exists)
if command -v npm &> /dev/null; then
    # `npm cache clean` doesn't touch npx's package installs
    clear_cache "$HOME/.npm/_npx" "npx cache"
    echo -e "${YELLOW}Clearing: npm cache${NC}"
    act npm cache clean --force 2>/dev/null || true
    echo -e "${GREEN}  ✓ npm cache cleared${NC}"
    echo ""
fi

# pip cache (if exists)
pip_command=""
if command -v pip &> /dev/null; then
    pip_command=pip
elif command -v pip3 &> /dev/null; then
    pip_command=pip3
fi
if [ -n "$pip_command" ]; then
    echo -e "${YELLOW}Clearing: pip cache${NC}"
    act "$pip_command" cache purge
    echo -e "${GREEN}  ✓ pip cache cleared${NC}"
    echo ""
fi

# uv cache (if exists). Prune only unreferenced entries: uv clones installs from the cache
# (APFS), so a full clean frees little and makes every new worktree re-download.
if command -v uv &> /dev/null; then
    echo -e "${YELLOW}Pruning: uv cache${NC}"
    act uv cache prune
    echo -e "${GREEN}  ✓ uv cache pruned${NC}"
    echo ""
fi

# pnpm store (if exists). Store versions describe the on-disk format, not the CLI
# version. Older stores can be downloaded again if an older pnpm is used later.
if command -v pnpm &> /dev/null; then
    pnpm_store=$(pnpm store path)
    pnpm_store_version=${pnpm_store##*/}
    if [[ "$pnpm_store" != /* || ! "$pnpm_store_version" =~ ^v[0-9]+$ ]]; then
        echo "Cannot identify the active pnpm store: $pnpm_store" >&2
        exit 1
    fi

    echo -e "${YELLOW}Clearing: pnpm store (unreferenced packages)${NC}"
    act pnpm store prune
    echo -e "${GREEN}  ✓ pnpm store pruned${NC}"
    echo ""

    for old_pnpm_store in "${pnpm_store%/*}"/v*; do
        [ -d "$old_pnpm_store" ] && [ ! -L "$old_pnpm_store" ] || continue
        old_pnpm_version=${old_pnpm_store##*/}
        [[ "$old_pnpm_version" =~ ^v[0-9]+$ ]] || continue
        if (( 10#${old_pnpm_version#v} < 10#${pnpm_store_version#v} )); then
            clear_cache "$old_pnpm_store" "pnpm older store ($old_pnpm_version)"
        fi
    done
fi

# Corepack downloads package-manager executables here, independently of their
# package stores. Run after pnpm so its executable remains available until then.
# Keep root metadata (e.g. lastKnownGood.json); only versioned download dirs go.
corepack_cache_root="${COREPACK_HOME:-${XDG_CACHE_HOME:-${LOCALAPPDATA:-$HOME/.cache}}/node/corepack}"
if [[ "$corepack_cache_root" != /* || "$corepack_cache_root" = / ]]; then
    echo "Cannot identify the Corepack cache: $corepack_cache_root" >&2
    exit 1
fi
for corepack_cache in "$corepack_cache_root"/v*; do
    [ -d "$corepack_cache" ] && [ ! -L "$corepack_cache" ] || continue
    [[ "${corepack_cache##*/}" =~ ^v[0-9]+$ ]] || continue
    clear_cache "$corepack_cache" "Corepack package-manager downloads (${corepack_cache##*/})"
done

# pre-commit hook envs — gc only drops envs no longer referenced by any known repo config
if command -v pre-commit &> /dev/null; then
    size_before=$(get_size_bytes "$HOME/.cache/pre-commit")
    echo -e "${YELLOW}Clearing: pre-commit unused hook envs${NC}"
    act pre-commit gc 2>/dev/null || true
    size_freed=$((size_before - $(get_size_bytes "$HOME/.cache/pre-commit")))
    [ "$size_freed" -gt 0 ] && TOTAL_FREED_KB=$((TOTAL_FREED_KB + size_freed))
    echo -e "${GREEN}  ✓ Freed: $((size_freed / 1024))MB${NC}"
    echo ""
fi

# Leftover pre-commit store: pre-commit gc above only handles the default location
clear_cache "$HOME/.pc-cache" "Secondary pre-commit store"

# GitHub CLI cache (API responses, workflow run logs)
clear_cache "$HOME/.cache/gh" "GitHub CLI cache"

# Homebrew cache (if exists)
if command -v brew &> /dev/null; then
    echo -e "${YELLOW}Clearing: Homebrew cache${NC}"
    act brew autoremove || true
    act brew cleanup --prune=all || true
    echo -e "${GREEN}  ✓ Homebrew cache cleared${NC}"
    echo ""

    # Truncate (not delete) so running services keep writing to the same file.
    # A crash-looping service (e.g. php-fpm failing to bind its port) can grow its log to GBs.
    while IFS= read -r -d '' log; do
        size_kb=$(du -sk "$log" 2>/dev/null | awk '{print $1}')
        [ "$DRY_RUN" = 1 ] || : > "$log"
        TOTAL_FREED_KB=$((TOTAL_FREED_KB + ${size_kb:-0}))
        echo -e "${GREEN}  ✓ Truncated $log (freed $((${size_kb:-0} / 1024))MB)${NC}"
    done < <(find "$(brew --prefix)/var/log" -maxdepth 2 -type f -size +100M -print0 2>/dev/null)
    echo ""
fi

# Docker cache (if Docker is running)
# "docker info" gathers metadata from every installed CLI plugin (e.g. docker-ai /
# "Ask Gordon") and has no built-in timeout, so a stuck plugin hangs it forever.
# Bound it with timeout so a broken plugin can't stall the whole script.
DOCKER_UNSTICK="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/docker-unstick-macos.sh"
# Succeeds when the daemon answers. Otherwise restarts Docker Desktop via docker-unstick,
# which kills running containers (volumes and images are kept, the prune only drops unused images).
ensure_docker_responsive() {
    timeout 10 docker info &>/dev/null && return 0
    pgrep -qf 'Docker.app' || return 1
    if [ "$DRY_RUN" = 1 ]; then
        echo -e "${YELLOW}  Docker is unresponsive [dry-run: not restarting]${NC}"
        return 1
    fi
    echo -e "${YELLOW}  Docker is unresponsive, restarting it (docker-unstick)...${NC}"
    if ! unstick_out=$("$DOCKER_UNSTICK" 2>&1); then
        unstick_last=$(printf '%s\n' "$unstick_out" | tail -1)
        echo -e "${YELLOW}  ${unstick_last:-docker-unstick failed without output}${NC}"
    fi
    if timeout 10 docker info &>/dev/null; then
        echo -e "${GREEN}  ✓ Docker restarted${NC}"
        return 0
    fi
    echo -e "${RED}  ✗ Docker restart failed${NC}"
    return 1
}
if command -v docker &> /dev/null && ensure_docker_responsive; then
    # Images and build cache are regenerable (re-pull/re-build), safe to auto-prune.
    # Volumes are NOT included here — they can hold real data (dev databases, etc.)
    # for a project that's just not running right now. See the confirmation prompt below.
    echo -e "${YELLOW}Clearing: Docker images and build cache${NC}"
    DOCKER_RAW="$HOME/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw"
    docker_raw_before=$(get_file_kb "$DOCKER_RAW")
    act docker system prune -af || true
    echo -e "${GREEN}  ✓ Docker images/build cache cleared${NC}"
    echo ""

    # Prune frees blocks inside the VM only; the sparse Docker.raw on the host shrinks
    # once the VM issues TRIM, which otherwise only happens when Docker restarts.
    if [ -f "$DOCKER_RAW" ]; then
        echo -e "${YELLOW}Trimming: Docker VM disk (releases freed blocks to macOS)${NC}"
        act timeout 120 docker run --rm --privileged --pid=host alpine nsenter -t 1 -m -- fstrim -av &>/dev/null || true
        docker_raw_freed=$((docker_raw_before - $(get_file_kb "$DOCKER_RAW")))
        if [ "$docker_raw_freed" -gt 0 ]; then
            TOTAL_FREED_KB=$((TOTAL_FREED_KB + docker_raw_freed))
            echo -e "${GREEN}  ✓ Freed: $((docker_raw_freed / 1024))MB${NC}"
        else
            echo -e "${GREEN}  ✓ Already trimmed${NC}"
        fi
        # The privileged nsenter container can leave the daemon wedged.
        ensure_docker_responsive || true
        echo ""
    fi

    # Unused volumes (not attached to any container, LINKS = 0): list + confirm before deleting
    unused_volumes=()
    unused_volume_sizes=()
    while IFS=$'\t' read -r vname vlinks vsize; do
        [ "$vlinks" = "0" ] || continue
        unused_volumes+=("$vname")
        unused_volume_sizes+=("$vsize")
    done < <(timeout 15 docker system df -v 2>/dev/null | awk '/^VOLUME NAME/{f=1;next} /^$/{f=0} f{print $1"\t"$2"\t"$3}')

    if [ "${#unused_volumes[@]}" -gt 0 ]; then
        echo -e "${RED}⚠️  Unused Docker volumes (no attached container)${NC}"
        echo -e "${YELLOW}These may hold real data (dev databases, uploads, etc.) for a stopped project.${NC}"
        for i in "${!unused_volumes[@]}"; do
            echo "  $((i+1)). ${unused_volumes[$i]} (${unused_volume_sizes[$i]})"
        done
        echo ""
        ask "Delete all ${#unused_volumes[@]} unused volumes now? [y/N] "
        if [[ "$confirm" =~ ^[Yy]$ ]]; then
            vol_deleted=0
            vol_failed=0
            for vname in "${unused_volumes[@]}"; do
                # Bounded: a wedged daemon (e.g. after the fstrim container) must not hang
                # the script, and failures must be reported rather than counted as deleted.
                vol_rc=0
                retried=0
                vol_err=$(act timeout 30 docker volume rm "$vname" 2>&1 >/dev/null) || vol_rc=$?
                if [ "$vol_rc" = 124 ] && ensure_docker_responsive; then
                    retried=1
                    vol_rc=0
                    vol_err=$(act timeout 30 docker volume rm "$vname" 2>&1 >/dev/null) || vol_rc=$?
                fi
                # After a timed-out attempt the volume may already be gone: that is success.
                if [ "$retried" = 1 ] && [ "$vol_rc" != 0 ] && printf '%s' "$vol_err" | grep -qi 'no such volume'; then
                    vol_rc=0
                fi
                if [ "$vol_rc" = 0 ]; then
                    vol_deleted=$((vol_deleted + 1))
                else
                    vol_failed=$((vol_failed + 1))
                    if [ "$vol_rc" = 124 ]; then
                        vol_msg="timed out (Docker unresponsive? try docker-unstick)"
                    else
                        vol_msg="${vol_err:-exit status $vol_rc}"
                    fi
                    echo -e "${RED}  ✗ ${vname}: ${vol_msg}${NC}"
                fi
            done
            if [ "$vol_deleted" -gt 0 ]; then
                echo -e "${GREEN}  ✓ Deleted ${vol_deleted} unused volume(s)${NC}"
            fi
            if [ "$vol_failed" -gt 0 ]; then
                echo -e "${RED}  ✗ Failed: ${vol_failed} volume(s)${NC}"
            fi
        else
            echo -e "${YELLOW}  Skipped. Run 'docker volume rm <name>' manually if desired.${NC}"
        fi
        echo ""
    fi
fi

# VS Code caches (if exists)
VSCODE_DIR="$HOME/Library/Application Support/Code"
if [ -d "$VSCODE_DIR" ]; then
    if pgrep -f "Visual Studio Code" > /dev/null; then
        echo -e "${YELLOW}⚠️  VS Code appears to be running. Cache clearing may be incomplete.${NC}"
        echo ""
    fi
    clear_cache "$VSCODE_DIR/Cache" "VS Code Cache"
    clear_cache "$VSCODE_DIR/CachedData" "VS Code CachedData"
    clear_cache "$VSCODE_DIR/CachedExtensionVSIXs" "VS Code Extension Cache"
    clear_cache "$VSCODE_DIR/logs" "VS Code Logs"
    clear_cache "$VSCODE_DIR/Code Cache" "VS Code Code Cache"
    clear_cache "$VSCODE_DIR/GPUCache" "VS Code GPU Cache"
    clear_cache "$VSCODE_DIR/WebStorage" "VS Code Web Storage"
    clear_cache "$VSCODE_DIR/Crashpad" "VS Code Crash Reports"
    clear_cache "$VSCODE_DIR/Partitions" "VS Code Partitions Cache"
    prune_workspace_storage "$VSCODE_DIR/User/workspaceStorage" "VS Code"
    echo -e "${GREEN}  ✓ VS Code caches cleared${NC}"
    echo ""
fi

# Cursor is no longer used: remove its data entirely (confirmed, as it holds settings and chat history)
cursor_paths=()
for p in "$HOME/Library/Application Support/Cursor" "$HOME/.cursor" "$HOME/.local/share/cursor-agent" \
    "$HOME/Library/Caches/com.todesktop.230313mzl4w4u92" "$HOME/Library/Saved Application State/com.todesktop.230313mzl4w4u92.savedState"; do
    [ -e "$p" ] && cursor_paths+=("$p")
done
if [ "${#cursor_paths[@]}" -gt 0 ]; then
    echo -e "${RED}⚠️  Leftover Cursor data${NC}"
    total_kb=0
    for p in "${cursor_paths[@]}"; do
        size_kb=$(du -sk "$p" 2>/dev/null | awk '{print $1}')
        total_kb=$((total_kb + ${size_kb:-0}))
        echo "  $p ($((${size_kb:-0} / 1024))MB)"
    done
    echo ""
    ask "Delete all Cursor data now? [y/N] "
    if [[ "$confirm" =~ ^[Yy]$ ]]; then
        act rm -rf "${cursor_paths[@]}"
        TOTAL_FREED_KB=$((TOTAL_FREED_KB + total_kb))
        echo -e "${GREEN}  ✓ Cursor data deleted${NC}"
    else
        echo -e "${YELLOW}  Skipped.${NC}"
    fi
    echo ""
fi

# Electron app caches
for app in "${ELECTRON_APPS[@]}"; do
    app_dir="$HOME/Library/Application Support/$app"
    [ -d "$app_dir" ] || continue
    for sub in "${ELECTRON_CACHE_SUBDIRS[@]}"; do
        [ -d "$app_dir/$sub" ] && clear_cache "$app_dir/$sub" "$app $sub"
    done
done
SLACK_DIR="$HOME/Library/Containers/com.tinyspeck.slackmacgap/Data/Library/Application Support/Slack"
if [ -d "$SLACK_DIR" ]; then
    for sub in "${ELECTRON_CACHE_SUBDIRS[@]}"; do
        [ -d "$SLACK_DIR/$sub" ] && clear_cache "$SLACK_DIR/$sub" "Slack $sub"
    done
fi

# Superseded versions: old Claude Code binaries (keep the one ~/.local/bin/claude points to)
# and VS Code extensions it already marked obsolete
# Keep the release the `current` symlink points to; remove the other entries of the directory,
# except one a running process still executes from (a daemon stays on its old version until restarted).
prune_superseded_releases() {
    local releases_dir=$1 current_link=$2 label=$3 v size_kb
    # -e follows the link: a dangling `current` would make every release look superseded.
    [ -d "$releases_dir" ] && [ -L "$current_link" ] && [ -e "$current_link" ] || return 0
    for v in "$releases_dir"/*; do
        [ -e "$v" ] || continue
        [ "$v" -ef "$current_link" ] && continue
        pgrep -f "$v" > /dev/null && continue
        size_kb=$(du -sk "$v" 2>/dev/null | awk '{print $1 + 0}')
        act rm -rf "$v"
        TOTAL_FREED_KB=$((TOTAL_FREED_KB + size_kb))
        echo -e "${GREEN}  ✓ Removed old $label ${v##*/} ($((size_kb / 1024))MB)${NC}"
    done
}
prune_superseded_releases "$HOME/.local/share/claude/versions" "$HOME/.local/bin/claude" "Claude Code"
for pkg in app-server-daemon standalone; do
    prune_superseded_releases "$HOME/.codex/packages/$pkg/releases" "$HOME/.codex/packages/$pkg/current" "Codex $pkg"
done
VSCODE_EXT_DIR="$HOME/.vscode/extensions"
if [ -f "$VSCODE_EXT_DIR/.obsolete" ]; then
    while IFS= read -r ext; do
        [ -d "$VSCODE_EXT_DIR/$ext" ] || continue
        size_kb=$(get_size_bytes "$VSCODE_EXT_DIR/$ext")
        act rm -rf "${VSCODE_EXT_DIR:?}/$ext"
        TOTAL_FREED_KB=$((TOTAL_FREED_KB + size_kb))
        echo -e "${GREEN}  ✓ Removed obsolete VS Code extension $ext ($((size_kb / 1024))MB)${NC}"
    done < <(grep -o '"[^"]*":true' "$VSCODE_EXT_DIR/.obsolete" | sed 's/":true//;s/^"//')
fi
echo ""

# Claude app caches
CLAUDE_DIR="$HOME/Library/Application Support/Claude"
if [ -d "$CLAUDE_DIR" ]; then
    echo -e "${YELLOW}Clearing: Claude app caches${NC}"
    clear_cache "$CLAUDE_DIR/Cache" "Claude Cache"
    clear_cache "$CLAUDE_DIR/Code Cache" "Claude Code Cache"
    clear_cache "$CLAUDE_DIR/GPUCache" "Claude GPU Cache"
    clear_cache "$CLAUDE_DIR/DawnWebGPUCache" "Claude DawnWebGPU Cache"
    clear_cache "$CLAUDE_DIR/DawnGraphiteCache" "Claude DawnGraphite Cache"
    echo -e "${GREEN}  ✓ Claude caches cleared${NC}"
    echo ""
fi

# Claude Code scratch space
clear_cache "/private/tmp/claude-scratch" "Claude Code Scratch"

# Claude Code local caches (safe/regenerable: undo history, telemetry, paste buffer, shell snapshots, debug logs)
clear_cache "$HOME/.claude/file-history" "Claude Code File History (undo backups)"
clear_cache "$HOME/.claude/telemetry" "Claude Code Telemetry"
clear_cache "$HOME/.claude/cache" "Claude Code Cache"
clear_cache "$HOME/.claude/paste-cache" "Claude Code Paste Cache"
clear_cache "$HOME/.claude/shell-snapshots" "Claude Code Shell Snapshots"
clear_cache "$HOME/.claude/debug" "Claude Code Debug Logs"

# Codex (OpenAI) regenerable data. The plugin catalog is re-downloaded on demand; .tmp, shell
# snapshots and the SQLite logs are only touched when Codex is not running (lock files, open DBs:
# deleting a SQLite file under a live writer can corrupt it). History DBs are never touched.
CODEX_DIR="$HOME/.codex"
if [ -d "$CODEX_DIR" ]; then
    clear_cache "$CODEX_DIR/cache/remote_plugin_catalog" "Codex Plugin Catalog Cache"
    if pgrep -f "$CODEX_DIR/packages/" > /dev/null || pgrep -x Codex > /dev/null || pgrep -x codex > /dev/null; then
        echo -e "${YELLOW}⚠️  Codex is running: skipping its .tmp, shell snapshots and logs. Quit it and re-run to free them.${NC}"
        echo ""
    else
        clear_cache "$CODEX_DIR/.tmp" "Codex Temp (plugin clones)"
        clear_cache "$CODEX_DIR/shell_snapshots" "Codex Shell Snapshots"
        for f in "$CODEX_DIR"/logs_*.sqlite "$CODEX_DIR"/logs_*.sqlite-wal "$CODEX_DIR"/logs_*.sqlite-shm; do
            [ -f "$f" ] || continue
            size_kb=$(get_file_kb "$f")
            act rm -f "$f"
            TOTAL_FREED_KB=$((TOTAL_FREED_KB + size_kb))
            echo -e "${GREEN}  ✓ Removed Codex log ${f##*/} ($((size_kb / 1024))MB)${NC}"
        done
        echo ""
    fi
fi

# Detect Claude Code project transcripts (~/.claude/projects) whose source repo is
# gone. Not cleared above: these hold real conversation history and any saved memory
# notes for a project, so deletion is deferred to the final alert + confirmation below.
CLAUDE_PROJECTS_DIR="$HOME/.claude/projects"
orphan_dirs=()
orphan_sources=()
if [ -d "$CLAUDE_PROJECTS_DIR" ]; then
    for proj_dir in "$CLAUDE_PROJECTS_DIR"/*/; do
        [ -d "$proj_dir" ] || continue
        # Read the real source directory from a transcript's "cwd" field
        # (folder names have "-" escaped from "/", which is ambiguous to reverse
        # since real paths also contain literal hyphens).
        sample_jsonl=$(find "$proj_dir" -maxdepth 1 -name "*.jsonl" | head -1)
        [ -n "$sample_jsonl" ] || continue
        source_path=$(grep -o '"cwd":"[^"]*"' "$sample_jsonl" | head -1 | sed 's/"cwd":"//;s/"//')
        if [ -n "$source_path" ] && [ ! -d "$source_path" ]; then
            orphan_dirs+=("$proj_dir")
            orphan_sources+=("$source_path")
        fi
    done
fi

# Stremio server cache (if exists)
clear_cache "$HOME/Library/Application Support/stremio-server" "Stremio Server"

# Empty Trash
trash_size_kb=$(get_size_bytes "$HOME/.Trash")
echo -e "${YELLOW}Emptying Trash...${NC}"
act rm -rf ~/.Trash/* 2>/dev/null || true
if [ "$trash_size_kb" -gt 0 ]; then
    TOTAL_FREED_KB=$((TOTAL_FREED_KB + trash_size_kb))
fi
echo -e "${GREEN}  ✓ Trash emptied${NC}"
echo ""

# Deleted files still held open: their blocks stay allocated until the holding process
# exits, so an `rm` on a running app's cache (or a rotated log) frees nothing until then.
# Runs after every cleanup step so it also catches what this script just deleted.
echo -e "${YELLOW}Checking: deleted files still held open by running processes${NC}"
held_lines=()
held_apps=()
while read -r kb pid; do
    [ "${kb:-0}" -gt $((200 * 1024)) ] || continue
    comm=$(ps -p "$pid" -o comm= 2>/dev/null)
    app=""
    if [[ "$comm" == *.app/* ]]; then
        app=${comm%%.app/*}
        app=${app##*/}
        [[ " ${held_apps[*]} " == *" $app "* ]] || held_apps+=("$app")
    fi
    held_lines+=("$((kb / 1024))MB  pid $pid  ${app:-$(describe_pid "$pid")}")
done < <(lsof -nP +L1 2>/dev/null | awk '$5=="REG" {kb[$2]+=$7/1024} END {for (p in kb) printf "%d %s\n", kb[p], p}' | sort -rn | head -5)

if [ "${#held_lines[@]}" -gt 0 ]; then
    echo -e "${RED}⚠️  Space not yet released — freed only when these processes exit:${NC}"
    for line in "${held_lines[@]}"; do
        echo "  $line"
    done
    echo ""
    if [ "${#held_apps[@]}" -gt 0 ]; then
        ask "Quit ${held_apps[*]} now to release it? [y/N] "
        if [[ "$confirm" =~ ^[Yy]$ ]]; then
            for app in "${held_apps[@]}"; do
                act osascript -e "quit app \"$app\"" &>/dev/null || true
            done
            echo -e "${GREEN}  ✓ Quit requested (apps save state and exit gracefully)${NC}"
        else
            echo -e "${YELLOW}  Skipped. Quit them yourself, or reboot, to release the space.${NC}"
        fi
    else
        echo -e "${YELLOW}  Not GUI apps — restart the owning service(s) to release the space.${NC}"
    fi
else
    echo -e "${GREEN}  ✓ Nothing held open${NC}"
fi
echo ""

# Final alert: orphaned Claude Code project transcripts (source repo no longer exists)
if [ "${#orphan_dirs[@]}" -gt 0 ]; then
    echo -e "${RED}========================================${NC}"
    echo -e "${RED}⚠️  Orphaned Claude Code project transcripts${NC}"
    echo -e "${RED}========================================${NC}"
    echo -e "${YELLOW}These transcript folders reference a source repo that no longer exists.${NC}"
    echo -e "${YELLOW}They may contain saved memory notes — review before deleting.${NC}"
    echo ""
    total_kb=0
    for i in "${!orphan_dirs[@]}"; do
        size=$(get_size "${orphan_dirs[$i]}")
        size_kb=$(get_size_bytes "${orphan_dirs[$i]}")
        total_kb=$((total_kb + size_kb))
        echo "  $((i+1)). ${orphan_dirs[$i]} ($size) -> was ${orphan_sources[$i]}"
    done
    echo ""
    echo -e "${YELLOW}Total: $((total_kb / 1024))MB across ${#orphan_dirs[@]} folder(s)${NC}"
    echo ""
    ask "Delete all of these now? [y/N] "
    if [[ "$confirm" =~ ^[Yy]$ ]]; then
        for proj_dir in "${orphan_dirs[@]}"; do
            act rm -rf "$proj_dir"
        done
        TOTAL_FREED_KB=$((TOTAL_FREED_KB + total_kb))
        echo -e "${GREEN}  ✓ Deleted ${#orphan_dirs[@]} orphaned project folder(s)${NC}"
    else
        echo -e "${YELLOW}  Skipped. Delete manually later with 'rm -rf <path>' if desired.${NC}"
    fi
    echo ""
fi

# Final alert: Claude Code conversation transcripts older than CLAUDE_CONV_PURGE_DAYS.
# Only *.jsonl transcript files are listed/removed — memory/*.md notes are never touched
# since they're a different file type living alongside the transcripts.
old_convs=()
if [ -d "$CLAUDE_PROJECTS_DIR" ]; then
    while IFS= read -r -d '' f; do
        old_convs+=("$f")
    done < <(find "$CLAUDE_PROJECTS_DIR" -name "*.jsonl" -mtime "+${CLAUDE_CONV_PURGE_DAYS}" -print0 2>/dev/null)
fi

if [ "${#old_convs[@]}" -gt 0 ]; then
    echo -e "${RED}========================================${NC}"
    echo -e "${RED}⚠️  Claude Code conversations older than ${CLAUDE_CONV_PURGE_DAYS} days${NC}"
    echo -e "${RED}========================================${NC}"
    echo -e "${YELLOW}These are session transcripts, not memory notes (memory/*.md is never touched).${NC}"
    echo -e "${YELLOW}Deleting them removes the ability to --resume those sessions.${NC}"
    echo ""
    total_kb=0
    for f in "${old_convs[@]}"; do
        size_kb=$(du -sk "$f" 2>/dev/null | awk '{print $1}')
        total_kb=$((total_kb + ${size_kb:-0}))
    done
    echo -e "${YELLOW}Total: $((total_kb / 1024))MB across ${#old_convs[@]} conversation(s)${NC}"
    echo ""
    ask "Delete all of these now? [y/N] "
    if [[ "$confirm" =~ ^[Yy]$ ]]; then
        for f in "${old_convs[@]}"; do
            act rm -f "$f"
        done
        TOTAL_FREED_KB=$((TOTAL_FREED_KB + total_kb))
        echo -e "${GREEN}  ✓ Deleted ${#old_convs[@]} conversation transcript(s)${NC}"
    else
        echo -e "${YELLOW}  Skipped. Adjust CLAUDE_CONV_PURGE_DAYS at the top of the script to change the threshold.${NC}"
    fi
    echo ""
fi

# Final alert: Codex session transcripts older than CODEX_CONV_PURGE_DAYS (opt-in, never automatic).
# Not gated on Codex running: its app-server daemon runs permanently, and a rollout untouched for
# that long is not being written. The thread index (thread_history_*.sqlite) keeps a stale entry
# for a deleted rollout either way; it only makes that session non-resumable. A rollout a codex
# process holds open is kept: an unlinked file would swallow that thread's next turns.
old_codex=()
open_rollouts=$(lsof -nP -c codex -Fn 2>/dev/null | sed -n 's/^n//p' | grep '/rollout-' || true)
for codex_sessions_dir in "$HOME/.codex/sessions" "$HOME/.codex/archived_sessions"; do
    [ -d "$codex_sessions_dir" ] || continue
    while IFS= read -r -d '' f; do
        grep -qxF "$f" <<< "$open_rollouts" && continue
        old_codex+=("$f")
    done < <(find "$codex_sessions_dir" -type f \( -name "rollout-*.jsonl" -o -name "rollout-*.jsonl.zst" \) -mtime "+${CODEX_CONV_PURGE_DAYS}" -print0 2>/dev/null)
done

if [ "${#old_codex[@]}" -gt 0 ]; then
    echo -e "${RED}========================================${NC}"
    echo -e "${RED}⚠️  Codex sessions older than ${CODEX_CONV_PURGE_DAYS} days${NC}"
    echo -e "${RED}========================================${NC}"
    echo -e "${YELLOW}Deleting them removes the ability to resume those sessions.${NC}"
    echo ""
    total_kb=0
    for f in "${old_codex[@]}"; do
        size_kb=$(du -sk "$f" 2>/dev/null | awk '{print $1}')
        total_kb=$((total_kb + ${size_kb:-0}))
    done
    echo -e "${YELLOW}Total: $((total_kb / 1024))MB across ${#old_codex[@]} session(s)${NC}"
    echo ""
    ask "Delete all of these now? [y/N] "
    if [[ "$confirm" =~ ^[Yy]$ ]]; then
        for f in "${old_codex[@]}"; do
            act rm -f "$f"
        done
        # Drop the sessions/YYYY/MM/DD directories the purge emptied.
        [ -d "$HOME/.codex/sessions" ] && act find "$HOME/.codex/sessions" -mindepth 1 -type d -empty -delete 2>/dev/null || true
        TOTAL_FREED_KB=$((TOTAL_FREED_KB + total_kb))
        echo -e "${GREEN}  ✓ Deleted ${#old_codex[@]} Codex session(s)${NC}"
    else
        echo -e "${YELLOW}  Skipped. Adjust CODEX_CONV_PURGE_DAYS at the top of the script to change the threshold.${NC}"
    fi
    echo ""
fi

# Final alert: Pi sessions older than PI_CONV_PURGE_DAYS (opt-in, never automatic).
# Pi does not keep its transcript open, so a session left idle that long can't be detected.
old_pi=()
if [ -d "$HOME/.pi/agent/sessions" ]; then
    while IFS= read -r -d '' f; do
        old_pi+=("$f")
    done < <(find "$HOME/.pi/agent/sessions" -type f -name "*.jsonl" -mtime "+${PI_CONV_PURGE_DAYS}" -print0 2>/dev/null)
fi

if [ "${#old_pi[@]}" -gt 0 ]; then
    echo -e "${RED}========================================${NC}"
    echo -e "${RED}⚠️  Pi sessions older than ${PI_CONV_PURGE_DAYS} days${NC}"
    echo -e "${RED}========================================${NC}"
    echo -e "${YELLOW}Deleting them removes the ability to resume those sessions.${NC}"
    echo -e "${YELLOW}Close any Pi session left idle that long first: its history would be lost.${NC}"
    echo ""
    total_kb=0
    for f in "${old_pi[@]}"; do
        total_kb=$((total_kb + $(get_file_kb "$f")))
    done
    echo -e "${YELLOW}Total: $((total_kb / 1024))MB across ${#old_pi[@]} session(s)${NC}"
    echo ""
    ask "Delete all of these now? [y/N] "
    if [[ "$confirm" =~ ^[Yy]$ ]]; then
        for f in "${old_pi[@]}"; do
            act rm -f "$f"
        done
        TOTAL_FREED_KB=$((TOTAL_FREED_KB + total_kb))
        echo -e "${GREEN}  ✓ Deleted ${#old_pi[@]} Pi session(s)${NC}"
    else
        echo -e "${YELLOW}  Skipped. Adjust PI_CONV_PURGE_DAYS at the top of the script to change the threshold.${NC}"
    fi
    echo ""
fi

# Final summary — printed after every step (including the interactive orphan/old-conversation
# purges above) so it reflects everything that actually happened, not just the automatic part.
final_free=$(df -k / | tail -1 | awk '{print $4}')
space_freed_df=$((final_free - initial_free))

echo -e "${GREEN}========================================${NC}"
echo -e "${GREEN}Cleanup Complete!${NC}"
echo -e "${GREEN}========================================${NC}"
echo ""
echo -e "${YELLOW}Final disk space:${NC}"
df -h / | tail -1
echo ""

DRY_RUN_WORD="freed"
[ "$DRY_RUN" = 1 ] && DRY_RUN_WORD="that would be freed (dry-run, nothing deleted)"
if [ "$TOTAL_FREED_KB" -gt 0 ]; then
    total_freed_mb=$((TOTAL_FREED_KB / 1024))
    if [ "$total_freed_mb" -gt 1024 ]; then
        total_freed_gb=$(echo "scale=2; $TOTAL_FREED_KB / 1048576" | bc)
        echo -e "${GREEN}Total space ${DRY_RUN_WORD}: ${total_freed_gb}GB${NC}"
    else
        echo -e "${GREEN}Total space ${DRY_RUN_WORD}: ${total_freed_mb}MB${NC}"
    fi
else
    echo -e "${GREEN}Nothing to clean — caches were already empty${NC}"
fi

# `df`'s free-space delta can lag behind (or diverge from) the tracked total above:
# APFS reclaims deleted blocks as "purgeable" space asynchronously, not instantly.
# This script never needs sudo — everything it touches is user-owned — so a gap here
# is reporting lag, not a permissions issue.
if [ "$TOTAL_FREED_KB" -gt 0 ] && [ $((TOTAL_FREED_KB - space_freed_df)) -gt $((512 * 1024)) ]; then
    echo -e "${YELLOW}Note: reported free disk space hasn't fully caught up yet — APFS reclaims purgeable space asynchronously and it should settle within a few minutes.${NC}"
fi
echo ""

# Space only a reboot (or quitting apps) releases — root-owned or process-bound, so
# report it rather than attempt it (this script never uses sudo).
diskutil info / 2>/dev/null | grep "Container Free Space" | sed 's/^ *//;s/ (exactly.*//'
swap_used_mb=$(sysctl -n vm.swapusage 2>/dev/null | sed -n 's/.*used = \([0-9]*\).*/\1/p')
if [ "${swap_used_mb:-0}" -gt 1024 ]; then
    echo -e "${YELLOW}⚠️  $((swap_used_mb / 1024))GB in swap (/private/var/vm) — released only by quitting memory-heavy apps or rebooting. Top memory users:${NC}"
    while read -r rss pid; do
        echo "  $((rss / 1024))MB  pid $pid  $(describe_pid "$pid")"
    done < <(ps -axo rss=,pid= | sort -rn | head -3)
fi
snapshot_count=$(tmutil listlocalsnapshots / 2>/dev/null | grep -c "com.apple.TimeMachine" || true)
if [ "${snapshot_count:-0}" -gt 0 ]; then
    echo -e "${YELLOW}⚠️  $snapshot_count Time Machine local snapshot(s) holding space — thin with: tmutil thinlocalsnapshots / 999999999999 4${NC}"
fi
echo ""

echo -e "${YELLOW}Top 10 largest folders in ~ (depth 2):${NC}"
du -xd 2 -k "$HOME" 2>/dev/null | sort -rn | sed -n '2,11p' | awk '{printf "  %6.1fGB  %s\n", $1/1048576, substr($0, index($0,$2))}'
echo ""
