#!/usr/bin/env bash
#
# Copy gitignored files into a newly created Herdr worktree, following the
# repository's .worktreeinclude.
#
# A worktree is a fresh checkout, so files git never tracked — .env and friends —
# do not travel with it. Claude Code solves this with .worktreeinclude; Herdr has
# no equivalent, so this hook reads the same file and applies the same rule:
#
#   a file is copied only if it BOTH matches a pattern in .worktreeinclude AND
#   is gitignored in the source repository.
#
# The second half is what keeps tracked files from being duplicated — those come
# from git itself, and a copy of one would shadow the checkout.
#
# Written for bash 3.2 so it runs on a stock macOS shell: no mapfile, no
# associative arrays, no ${var,,}.

set -uo pipefail

STATE_DIR="${HERDR_PLUGIN_STATE_DIR:-${TMPDIR:-/tmp}}"
mkdir -p "$STATE_DIR" 2>/dev/null || true
LOG="$STATE_DIR/seed.log"

log() { printf '%s  %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*" >>"$LOG" 2>/dev/null || true; }

# Never let a seeding failure look like a worktree failure. The worktree is
# already created and usable by the time this runs; the worst outcome here is a
# missing .env, which is recoverable and logged.
die() {
	log "ERROR: $*"
	exit 0
}

# --------------------------------------------------------------------------
# 1. Where did the event happen?
# --------------------------------------------------------------------------
# HERDR_PLUGIN_CONTEXT_JSON carries .worktree = { repo_root, checkout_path,
# is_linked_worktree, repo_name, repo_key }. repo_root is the main checkout —
# the source — and checkout_path is the worktree just created.

CONTEXT="${HERDR_PLUGIN_CONTEXT_JSON:-}"
[ -n "$CONTEXT" ] || die "no HERDR_PLUGIN_CONTEXT_JSON; is this running as a Herdr event hook?"

read_context() {
	if command -v jq >/dev/null 2>&1; then
		printf '%s' "$CONTEXT" | jq -r '
			(.worktree // {}) |
			[ .repo_root // "", .checkout_path // "",
			  (if .is_linked_worktree then "true" else "false" end) ] | .[]'
	elif command -v python3 >/dev/null 2>&1; then
		printf '%s' "$CONTEXT" | python3 -c '
import json, sys
w = (json.load(sys.stdin) or {}).get("worktree") or {}
print(w.get("repo_root", ""))
print(w.get("checkout_path", ""))
print("true" if w.get("is_linked_worktree") else "false")
'
	else
		return 1
	fi
}

REPO_ROOT=""; CHECKOUT=""; IS_LINKED=""
{ read -r REPO_ROOT; read -r CHECKOUT; read -r IS_LINKED; } < <(read_context) \
	|| die "need jq or python3 to read the event context; neither is on PATH"

[ -n "$REPO_ROOT" ] && [ -n "$CHECKOUT" ] || die "context has no worktree information"
[ "$IS_LINKED" = "true" ] || die "not a linked worktree, nothing to seed: $CHECKOUT"

# Guard against ever writing into the source. Herdr should never report the main
# checkout as a linked worktree, but a copy that overwrote the developer's real
# .env would be an expensive way to find out it can.
[ "$REPO_ROOT" != "$CHECKOUT" ] || die "refusing to seed a worktree that is its own repo root"
[ -d "$CHECKOUT" ] || die "worktree path does not exist: $CHECKOUT"

INCLUDE="$REPO_ROOT/.worktreeinclude"
if [ ! -f "$INCLUDE" ]; then
	log "no .worktreeinclude in $REPO_ROOT, nothing to do"
	exit 0
fi

command -v git >/dev/null 2>&1 || die "git is not on PATH"

# --------------------------------------------------------------------------
# 2. Which files are candidates?
# --------------------------------------------------------------------------
# Everything gitignored in the source repo. `--directory` collapses a wholly
# ignored directory into one entry, which is the difference between listing 15
# paths and listing every file under node_modules and a multi-gigabyte data
# archive. Individually ignored files such as apps/web/.env are still listed
# one by one, so the collapse costs nothing for the cases that matter.

CANDIDATES="$(mktemp)" || die "cannot create temp file"
MATCHED="$(mktemp)" || die "cannot create temp file"
SCRATCH="$(mktemp -d)" || die "cannot create temp dir"
trap 'rm -f "$CANDIDATES" "$MATCHED"; rm -rf "$SCRATCH"' EXIT

git -C "$REPO_ROOT" ls-files --others --ignored --exclude-standard --directory -z \
	>"$CANDIDATES" 2>/dev/null || die "could not list ignored files in $REPO_ROOT"

[ -s "$CANDIDATES" ] || { log "no gitignored files in $REPO_ROOT"; exit 0; }

# --------------------------------------------------------------------------
# 3. Which candidates does .worktreeinclude select?
# --------------------------------------------------------------------------
# .worktreeinclude is gitignore syntax, so rather than reimplement gitignore
# matching — negation, directory patterns, anchoring, character classes — hand
# the job to the implementation that defines it. A throwaway repo with
# .worktreeinclude installed as its .gitignore turns "does this path match?"
# into a `git check-ignore` call.
#
# core.excludesFile is pinned to /dev/null so a developer's GLOBAL gitignore
# cannot silently widen the selection: without it, a global rule ignoring .env
# would make .env "match" a .worktreeinclude that never mentioned it.

git -C "$SCRATCH" init -q 2>/dev/null || die "could not create scratch repo for pattern matching"
cp "$INCLUDE" "$SCRATCH/.gitignore" || die "could not read $INCLUDE"

git -C "$SCRATCH" -c core.excludesFile=/dev/null \
	check-ignore -z --stdin --no-index <"$CANDIDATES" >"$MATCHED" 2>/dev/null

# check-ignore exits 1 when nothing matched, which is a normal outcome.
[ -s "$MATCHED" ] || { log "nothing in $INCLUDE matched a gitignored file"; exit 0; }

# --------------------------------------------------------------------------
# 4. Copy, without ever clobbering
# --------------------------------------------------------------------------

copied=0
skipped=0
failed=0

while IFS= read -r -d '' rel; do
	[ -n "$rel" ] || continue
	rel="${rel%/}"                       # ls-files marks directories with a trailing slash
	src="$REPO_ROOT/$rel"
	dst="$CHECKOUT/$rel"

	[ -e "$src" ] || continue

	# An existing destination is left alone. Re-running the hook on a worktree,
	# or a file git did place there, must never be overwritten by this.
	if [ -e "$dst" ]; then
		skipped=$((skipped + 1))
		continue
	fi

	parent="$(dirname "$dst")"
	mkdir -p "$parent" 2>/dev/null || { failed=$((failed + 1)); log "mkdir failed: $parent"; continue; }

	if [ -d "$src" ]; then
		cp -R "$src" "$dst" 2>/dev/null || { failed=$((failed + 1)); log "copy failed: $rel"; continue; }
	else
		cp -p "$src" "$dst" 2>/dev/null || { failed=$((failed + 1)); log "copy failed: $rel"; continue; }
	fi

	copied=$((copied + 1))
	log "copied $rel"
done <"$MATCHED"

log "seeded $CHECKOUT from $REPO_ROOT — $copied copied, $skipped already present, $failed failed"
exit 0
