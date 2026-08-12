#!/usr/bin/env bash
#
# Show the seeding log.
#
# This exists because the log's location is otherwise undiscoverable. It lives
# in HERDR_PLUGIN_STATE_DIR, which no CLI command prints — `herdr plugin
# config-dir` points at a different tree — so documenting the path meant naming
# one per platform and getting macOS wrong. Herdr passes the state directory to
# anything it runs, so the entrypoint that needs the path is simply handed it.

set -uo pipefail

STATE_DIR="${HERDR_PLUGIN_STATE_DIR:-}"

if [ -z "$STATE_DIR" ]; then
	echo "HERDR_PLUGIN_STATE_DIR is not set."
	echo
	echo "This script is meant to be opened by Herdr:"
	echo "  herdr plugin pane open --plugin scoussens.worktree-include --entrypoint log"
	exit 1
fi

LOG="$STATE_DIR/seed.log"
mkdir -p "$STATE_DIR" 2>/dev/null || true
[ -e "$LOG" ] || : >"$LOG"

printf 'Worktree Include — seeding log\n'
printf '%s\n' "$LOG"
printf -- '─%.0s' $(seq 1 "${COLUMNS:-72}") 2>/dev/null || printf -- '----------------------------------------'
printf '\n'

if [ ! -s "$LOG" ]; then
	cat <<'EMPTY'

The log is empty, which means the hook has not run yet.

Every run writes at least one line — including the runs that copy nothing — so
an empty log is evidence the event never fired, rather than that it fired and
found nothing to do. Worth checking:

  · herdr plugin list          is the plugin installed and enabled?
  · was the worktree created by Herdr, rather than by `git worktree add`
    or by Claude Code, which seeds its own?

Waiting for the next worktree. Ctrl-C to close.

EMPTY
fi

# -F rather than -f so the view survives the file being created or rotated
# underneath it.
exec tail -n 200 -F "$LOG"
