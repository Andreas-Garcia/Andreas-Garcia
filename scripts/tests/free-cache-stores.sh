#!/bin/bash
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/../.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/bin" "$fixture/home"
export HOME="$fixture/home" TEST_LOG="$fixture/commands.log"
export COREPACK_HOME="$fixture/corepack cache"
export TEST_STORE="$fixture/pnpm store/v11"
unset XDG_CACHE_HOME LOCALAPPDATA

for tool in du awk find id rm grep dirname head; do
    ln -s "$(command -v "$tool")" "$fixture/bin/$tool"
done
cat > "$fixture/bin/pip3" <<'MOCK'
#!/bin/sh
echo "${0##*/} $*" >> "$TEST_LOG"
exit "${TEST_PIP_STATUS:-0}"
MOCK
cat > "$fixture/bin/pnpm" <<'MOCK'
#!/bin/sh
case "$*" in
    'store path') printf '%s\n' "$TEST_STORE" ;;
    'store prune') echo 'pnpm store prune' >> "$TEST_LOG"; exit "${TEST_PRUNE_STATUS:-0}" ;;
    *) exit 99 ;;
esac
MOCK
cat > "$fixture/bin/uv" <<'MOCK'
#!/bin/sh
case "$*" in
    'cache prune') echo 'uv cache prune' >> "$TEST_LOG"; exit "${TEST_UV_STATUS:-0}" ;;
    *) exit 99 ;;
esac
MOCK
# Real git, except that ls-files fails when TEST_LS_FILES_FAIL is set.
export TEST_REAL_GIT="$(command -v git)"
cat > "$fixture/bin/git" <<'MOCK'
#!/bin/sh
case "$*" in
    *' ls-files '*) [ -z "${TEST_LS_FILES_FAIL:-}" ] || exit 128 ;;
esac
exec "$TEST_REAL_GIT" "$@"
MOCK
chmod +x "$fixture/bin/pip3" "$fixture/bin/pnpm" "$fixture/bin/uv" "$fixture/bin/git"

# Execute the production helpers and package-store sections without running the
# unrelated machine-wide cleanup operations.
sed '/^# Prune VS Code-style/,$d' "$repo_root/scripts/free-cache-macos.sh" > "$fixture/cleanup.sh"
sed -n '/^# pip cache (if exists)/,/^# pnpm store (if exists)/{ /^# pnpm store (if exists)/!p; }' \
    "$repo_root/scripts/free-cache-macos.sh" >> "$fixture/cleanup.sh"
sed -n '/^# pnpm store (if exists)/,/^# pre-commit hook envs/{ /^# pre-commit hook envs/!p; }' \
    "$repo_root/scripts/free-cache-macos.sh" >> "$fixture/cleanup.sh"
sed -n '/^# Dependency\/build dirs in git clones/,/^# Worktrees under/{ /^# Worktrees under/!p; }' \
    "$repo_root/scripts/free-cache-macos.sh" >> "$fixture/cleanup.sh"

for version in v9 v10 v11 v12 v10-backup; do
    mkdir -p "${TEST_STORE%/*}/$version"
    echo package > "${TEST_STORE%/*}/$version/package"
done
mkdir -p "$COREPACK_HOME/v1" "$COREPACK_HOME/v2" "$fixture/external"
echo download > "$COREPACK_HOME/v1/package"
echo download > "$COREPACK_HOME/v2/package"
echo keep > "$fixture/external/package"
echo '{}' > "$COREPACK_HOME/lastKnownGood.json"
ln -s "$fixture/external" "$COREPACK_HOME/v3"
ln -s "$fixture/external" "${TEST_STORE%/*}/v8"

run_cleanup() {
    PATH="$fixture/bin" /bin/bash "$fixture/cleanup.sh" "$@" > "$fixture/output.log" 2>&1
}

# Dependency dirs in repos and worktrees. Venvs ignore themselves through an inner `*`
# .gitignore, so they are only matched with a trailing slash. Stale repos are aged;
# $code/fresh and the active client worktree stay recent.
code="$HOME/git"
mkdir -p "$code"
git_user=(-c user.name=test -c user.email=test@example.invalid)
make_venv() { mkdir -p "$1"; echo '*' > "$1/.gitignore"; echo 'home = /usr/bin' > "$1/pyvenv.cfg"; }
age() { find "$1" -name .git -prune -o -type f -exec touch -t 202001010000 {} +; }
for repo in stale-self stale-ignored stale-unignored stale-tracked stale-inner stale-closed stale-nested main-codex fresh; do git init -q "$code/$repo"; done
make_venv "$code/stale-closed/venv"
git -C "$code/stale-closed" "${git_user[@]}" commit -q --allow-empty -m init

make_venv "$code/stale-self/venv"
git -C "$code/stale-self" add -A
git -C "$code/stale-self" "${git_user[@]}" commit -q --allow-empty -m init

echo '.venv/' > "$code/stale-ignored/.gitignore"
make_venv "$code/stale-ignored/.venv"
git -C "$code/stale-ignored" add -A
git -C "$code/stale-ignored" "${git_user[@]}" commit -q --allow-empty -m init

git -C "$code/stale-unignored" "${git_user[@]}" commit -q --allow-empty -m init
mkdir -p "$code/stale-unignored/build"; echo out > "$code/stale-unignored/build/out.txt"

echo 'dist/' > "$code/stale-tracked/.gitignore"
mkdir -p "$code/stale-tracked/dist"; echo keep > "$code/stale-tracked/dist/keep.txt"
git -C "$code/stale-tracked" add -A
git -C "$code/stale-tracked" add -f dist/keep.txt

# Self-ignored venv re-including an untracked file: check-ignore says ignored, but keep.txt is not.
mkdir -p "$code/stale-inner/venv"
printf '*\n!keep.txt\n' > "$code/stale-inner/venv/.gitignore"
echo keep > "$code/stale-inner/venv/keep.txt"
echo 'home = /usr/bin' > "$code/stale-inner/venv/pyvenv.cfg"
git -C "$code/stale-inner" "${git_user[@]}" commit -q --allow-empty -m init
git -C "$code/stale-tracked" "${git_user[@]}" commit -q --allow-empty -m init

make_venv "$code/main-codex/.venv"
git -C "$code/main-codex" add -A
git -C "$code/main-codex" "${git_user[@]}" commit -q --allow-empty -m init
mkdir -p "$code/main-codex/.codex/worktrees"
git -C "$code/main-codex" worktree add -q "$code/main-codex/.codex/worktrees/wt" -b wt-test
make_venv "$code/main-codex/.codex/worktrees/wt/.venv"

# Nested clones (not submodules) under an idle outer repo that ignores node_modules/ and build/:
# the outer repo must not judge (and delete) directories owned by another repository.
printf 'node_modules/\nbuild/\n' > "$code/stale-nested/.gitignore"
git -C "$code/stale-nested" add -A
git -C "$code/stale-nested" "${git_user[@]}" commit -q -m init
git init -q "$code/stale-nested/inner"
mkdir -p "$code/stale-nested/inner/node_modules"
echo keep > "$code/stale-nested/inner/node_modules/keep.js"
git -C "$code/stale-nested/inner" add -A
git -C "$code/stale-nested/inner" "${git_user[@]}" commit -q -m init
git init -q "$code/stale-nested/build/nested"
echo keep > "$code/stale-nested/build/nested/keep.txt"
git -C "$code/stale-nested/build/nested" add -A
git -C "$code/stale-nested/build/nested" "${git_user[@]}" commit -q -m init

make_venv "$code/fresh/.venv"

for repo in stale-self stale-ignored stale-unignored stale-tracked stale-inner stale-closed stale-nested main-codex; do age "$code/$repo"; done
echo src > "$code/main-codex/.codex/worktrees/wt/src.py"
echo src > "$code/fresh/src.py"

run_cleanup --dry-run
test ! -e "$TEST_LOG"
test -d "$code/stale-self/venv"
test -d "$code/stale-ignored/.venv"
test -f "${TEST_STORE%/*}/v10/package"
test -f "$COREPACK_HOME/v1/package"
grep -q 'pnpm older store (v10)' "$fixture/output.log"
grep -q 'Corepack package-manager downloads (v1)' "$fixture/output.log"

if TEST_PIP_STATUS=2 run_cleanup; then echo 'pip failure was ignored' >&2; exit 1; fi
if TEST_PRUNE_STATUS=2 run_cleanup; then echo 'pnpm failure was ignored' >&2; exit 1; fi
if TEST_STORE="$fixture/unexpected" run_cleanup; then echo 'invalid store accepted' >&2; exit 1; fi
if TEST_UV_STATUS=2 run_cleanup; then echo 'uv failure was ignored' >&2; exit 1; fi
test -f "${TEST_STORE%/*}/v10/package"

# A failing listing must keep the venv (fail closed), not read as "nothing to keep".
TEST_LS_FILES_FAIL=1 run_cleanup
test -d "$code/stale-closed/venv"

rm -f "$TEST_LOG"
run_cleanup
grep -q '^pip3 cache purge$' "$TEST_LOG"
grep -q '^pnpm store prune$' "$TEST_LOG"
for version in v9 v10; do test ! -e "${TEST_STORE%/*}/$version/package"; done
for version in v11 v12 v10-backup; do test -f "${TEST_STORE%/*}/$version/package"; done
test ! -e "$COREPACK_HOME/v1/package"
test ! -e "$COREPACK_HOME/v2/package"
test -f "$COREPACK_HOME/lastKnownGood.json"
test -f "$fixture/external/package"

grep -q '^uv cache prune$' "$TEST_LOG"
if grep -q '^uv cache clean$' "$TEST_LOG"; then echo 'uv cache clean still used' >&2; exit 1; fi
test ! -e "$code/stale-self/venv"
test ! -e "$code/stale-ignored/.venv"
test ! -e "$code/stale-closed/venv"
test -f "$code/stale-unignored/build/out.txt"
test -f "$code/stale-tracked/dist/keep.txt"
test ! -e "$code/main-codex/.venv"
test -d "$code/main-codex/.codex/worktrees/wt/.venv"
test -d "$code/fresh/.venv"
test -f "$code/stale-inner/venv/keep.txt"
test -f "$code/stale-nested/inner/node_modules/keep.js"
test -f "$code/stale-nested/build/nested/keep.txt"

cp "$fixture/bin/pip3" "$fixture/bin/pip"
rm -f "$TEST_LOG"
run_cleanup
grep -q '^pip cache purge$' "$TEST_LOG"
if grep -q '^pip3 ' "$TEST_LOG"; then echo 'pip3 used despite pip being available' >&2; exit 1; fi

rm "$fixture/bin/pip" "$fixture/bin/pip3"
unset COREPACK_HOME
export XDG_CACHE_HOME="$fixture/xdg"
mkdir -p "$XDG_CACHE_HOME/node/corepack/v1"
echo cache > "$XDG_CACHE_HOME/node/corepack/v1/package"
run_cleanup
test ! -e "$XDG_CACHE_HOME/node/corepack/v1/package"
unset XDG_CACHE_HOME
mkdir -p "$HOME/.cache/node/corepack/v1"
echo cache > "$HOME/.cache/node/corepack/v1/package"
run_cleanup
test ! -e "$HOME/.cache/node/corepack/v1/package"
if COREPACK_HOME=/ run_cleanup; then echo 'unsafe Corepack root accepted' >&2; exit 1; fi

# Temp dirs, extra caches and Pi sessions, run as their own extract: the prompt needs an answer.
sed '/^# Prune VS Code-style/,$d' "$repo_root/scripts/free-cache-macos.sh" > "$fixture/cleanup.sh"
sed -n '/^# Per-run temp dirs/,/^# Stale entries in/p' "$repo_root/scripts/free-cache-macos.sh" >> "$fixture/cleanup.sh"
sed -n '/^# Leftover pre-commit store/,/^# Homebrew cache/p' "$repo_root/scripts/free-cache-macos.sh" >> "$fixture/cleanup.sh"
sed -n '/^# Final alert: Pi sessions/,/^# Final summary/p' "$repo_root/scripts/free-cache-macos.sh" >> "$fixture/cleanup.sh"

tmp="$fixture/tmp"
pi_sessions="$HOME/.pi/agent/sessions/--proj--"
mkdir -p "$tmp/pytest-of-me/pytest-1" "$tmp/pytest-of-me/pytest-2" "$tmp/pip-unpack-old" "$tmp/pip-unpack-new" \
    "$tmp/playwright-download-old" "$tmp/unrelated-old" "$tmp/node-compile-cache/v26" \
    "$HOME/.pc-cache/repo1" "$HOME/.cache/gh/0f" "$pi_sessions"
ln -s "$tmp/pytest-of-me/pytest-2" "$tmp/pytest-of-me/pytest-current"
echo '{}' > "$pi_sessions/old.jsonl"; echo '{}' > "$pi_sessions/new.jsonl"; echo note > "$pi_sessions/old.md"
touch -t 202001010000 "$tmp/pytest-of-me/pytest-1" "$tmp/pip-unpack-old" "$tmp/playwright-download-old" \
    "$tmp/unrelated-old" "$pi_sessions/old.jsonl" "$pi_sessions/old.md"
# Either side of the 1-day and 14-day limits. pytest dirs and pip/Playwright dirs go through
# separate finds. macOS find -mtime truncates to whole days, so +14 starts at 15 full days.
mkdir -p "$tmp/pytest-of-me/pytest-23h" "$tmp/pytest-of-me/pytest-25h" "$tmp/pip-unpack-23h" "$tmp/pip-unpack-25h"
echo '{}' > "$pi_sessions/14d.jsonl"; echo '{}' > "$pi_sessions/15d.jsonl"
touch -t "$(date -v-23H +%Y%m%d%H%M)" "$tmp/pytest-of-me/pytest-23h" "$tmp/pip-unpack-23h"
touch -t "$(date -v-25H +%Y%m%d%H%M)" "$tmp/pytest-of-me/pytest-25h" "$tmp/pip-unpack-25h"
touch -t "$(date -v-348H +%Y%m%d%H%M)" "$pi_sessions/14d.jsonl"  # 14.5 days
touch -t "$(date -v-372H +%Y%m%d%H%M)" "$pi_sessions/15d.jsonl"  # 15.5 days

TMPDIR="$tmp/" run_cleanup --dry-run
for kept in "$tmp/pytest-of-me/pytest-1" "$tmp/pip-unpack-old" "$tmp/playwright-download-old" \
    "$tmp/node-compile-cache/v26" "$HOME/.pc-cache/repo1" "$HOME/.cache/gh/0f" "$pi_sessions/old.jsonl"; do
    test -e "$kept"
done

TMPDIR="$tmp/" run_cleanup <<< n
test -f "$pi_sessions/old.jsonl"
for gone in "$tmp/pip-unpack-25h" "$tmp/pytest-of-me/pytest-25h" "$tmp/pytest-of-me/pytest-1" "$tmp/pip-unpack-old" "$tmp/playwright-download-old" \
    "$tmp/node-compile-cache/v26" "$HOME/.pc-cache/repo1" "$HOME/.cache/gh/0f"; do
    test ! -e "$gone"
done
for kept in "$tmp/pip-unpack-23h" "$tmp/pytest-of-me/pytest-23h" "$tmp/pytest-of-me/pytest-2" "$tmp/pytest-of-me/pytest-current" "$tmp/pip-unpack-new" "$tmp/unrelated-old"; do
    test -e "$kept"
done

TMPDIR="$tmp/" run_cleanup <<< y
test ! -e "$pi_sessions/old.jsonl"
test ! -e "$pi_sessions/15d.jsonl"
test -f "$pi_sessions/14d.jsonl"
test -f "$pi_sessions/new.jsonl"
test -f "$pi_sessions/old.md"

# Root is refused before any step runs (sudo leaves root-owned files and aborts at pip).
mkdir -p "$fixture/root-bin"
printf '#!/bin/sh\necho 0\n' > "$fixture/root-bin/id"
chmod +x "$fixture/root-bin/id"
if out=$(PATH="$fixture/root-bin:$fixture/bin" /bin/bash "$repo_root/scripts/free-cache-macos.sh" --dry-run 2>&1); then
    echo 'root run was not refused' >&2
    exit 1
fi
grep -q '^run without sudo' <<<"$out"

echo 'Package-store cleanup regression checks passed.'
