#!/usr/bin/env bash
#
# Behavioural tests for seed-worktree.sh.
#
# The hook is driven entirely by HERDR_PLUGIN_CONTEXT_JSON, so it can be
# exercised without Herdr running: build a repo, build a worktree, hand the
# script the context Herdr would have handed it, and assert on what appeared.
#
#   ./test.sh

set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/seed-worktree.sh"
PASS=0
FAIL=0

ok()   { printf '  ok    %s\n' "$1"; PASS=$((PASS + 1)); }
bad()  { printf '  FAIL  %s\n' "$1"; FAIL=$((FAIL + 1)); }

present()  { if [ -e "$2/$1" ]; then ok "$3"; else bad "$3 (expected $1 to exist)"; fi; }
absent()   { if [ -e "$2/$1" ]; then bad "$3 (did not expect $1)"; else ok "$3"; fi; }
contents() { if [ "$(cat "$2/$1" 2>/dev/null)" = "$3" ]; then ok "$4"; else bad "$4 (contents differ)"; fi; }

# Build a repo with one tracked file, two gitignored files, and a wholly
# ignored directory, then a worktree off it.
setup() {
	ROOT="$(mktemp -d)"
	REPO="$ROOT/repo"
	WT="$ROOT/wt"
	mkdir -p "$REPO"
	git -C "$REPO" init -q -b main
	git -C "$REPO" config user.email t@example.com
	git -C "$REPO" config user.name Test

	printf 'tracked\n' >"$REPO/README.md"
	printf '.env\nsecret.json\nbulk/\n' >"$REPO/.gitignore"
	git -C "$REPO" add -A
	git -C "$REPO" commit -qm init

	printf 'REAL_SECRET=1\n' >"$REPO/.env"
	printf '{"k":"v"}\n' >"$REPO/secret.json"
	mkdir -p "$REPO/bulk"
	printf 'huge\n' >"$REPO/bulk/data.bin"

	git -C "$REPO" worktree add -q "$WT" -b wt-branch
}

teardown() { rm -rf "$ROOT"; }

run_hook() {
	HERDR_PLUGIN_CONTEXT_JSON="{\"worktree\":{\"repo_root\":\"$REPO\",\"checkout_path\":\"$WT\",\"is_linked_worktree\":true,\"repo_name\":\"repo\",\"repo_key\":\"$REPO/.git\"}}" \
	HERDR_PLUGIN_STATE_DIR="$ROOT/state" \
		bash "$SCRIPT"
}

# ---------------------------------------------------------------------------
echo "gitignored files matching a pattern are copied; tracked files never are"
setup
printf '.env\nsecret.json\nREADME.md\n' >"$REPO/.worktreeinclude"
run_hook
present  ".env"       "$WT" "gitignored .env copied"
present  "secret.json" "$WT" "gitignored secret.json copied"
contents ".env"       "$WT" "REAL_SECRET=1" "copied contents match the source"
# README.md is listed in .worktreeinclude but is TRACKED, so git put it there
# already. The rule is both-conditions: matched AND gitignored. Proving it was
# not the hook that placed it means proving the hook did not overwrite it.
contents "README.md"  "$WT" "tracked" "tracked file left as git checked it out"
teardown

# ---------------------------------------------------------------------------
echo
echo "an unlisted gitignored file is left behind"
setup
printf '.env\n' >"$REPO/.worktreeinclude"
run_hook
present ".env"        "$WT" ".env copied"
absent  "secret.json" "$WT" "gitignored but unlisted file not copied"
teardown

# ---------------------------------------------------------------------------
echo
echo "a wholly ignored directory is copied only when it is listed"
setup
printf '.env\n' >"$REPO/.worktreeinclude"
run_hook
absent "bulk" "$WT" "unlisted ignored directory skipped"
teardown

setup
printf 'bulk/\n' >"$REPO/.worktreeinclude"
run_hook
present "bulk/data.bin" "$WT" "listed ignored directory copied with its contents"
teardown

# ---------------------------------------------------------------------------
echo
echo "gitignore negation is honoured"
setup
printf '*.json\n!secret.json\n.env\n' >"$REPO/.worktreeinclude"
run_hook
present ".env"        "$WT" ".env copied"
absent  "secret.json" "$WT" "negated pattern excludes the file"
teardown

# ---------------------------------------------------------------------------
echo
echo "an existing file is never overwritten"
setup
printf '.env\n' >"$REPO/.worktreeinclude"
mkdir -p "$WT"
printf 'WORKTREE_LOCAL=1\n' >"$WT/.env"
run_hook
contents ".env" "$WT" "WORKTREE_LOCAL=1" "pre-existing worktree file preserved"
teardown

# ---------------------------------------------------------------------------
echo
echo "running twice changes nothing"
setup
printf '.env\n' >"$REPO/.worktreeinclude"
run_hook
printf 'EDITED=1\n' >"$WT/.env"
run_hook
contents ".env" "$WT" "EDITED=1" "second run leaves the worktree copy alone"
teardown

# ---------------------------------------------------------------------------
echo
echo "the source repository is never written to"
setup
printf '.env\n' >"$REPO/.worktreeinclude"
run_hook
contents ".env" "$REPO" "REAL_SECRET=1" "source .env untouched"
teardown

# ---------------------------------------------------------------------------
echo
echo "a repo with no .worktreeinclude is a no-op"
setup
run_hook
absent ".env" "$WT" "nothing copied without a .worktreeinclude"
teardown

# ---------------------------------------------------------------------------
echo
echo "the main checkout is refused as a seeding target"
setup
printf '.env\n' >"$REPO/.worktreeinclude"
HERDR_PLUGIN_CONTEXT_JSON="{\"worktree\":{\"repo_root\":\"$REPO\",\"checkout_path\":\"$REPO\",\"is_linked_worktree\":true,\"repo_name\":\"repo\",\"repo_key\":\"$REPO/.git\"}}" \
HERDR_PLUGIN_STATE_DIR="$ROOT/state" bash "$SCRIPT"
contents ".env" "$REPO" "REAL_SECRET=1" "refused to seed a repo root onto itself"
teardown

# ---------------------------------------------------------------------------
echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
