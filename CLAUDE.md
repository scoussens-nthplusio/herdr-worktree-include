# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

A [Herdr](https://herdr.dev) plugin — three bash scripts and a TOML manifest, no build step and no
dependencies beyond `git` and (`jq` or `python3`). It copies gitignored files (`.env` and friends)
from a repository's main checkout into worktrees Herdr creates, following that repository's
`.worktreeinclude` — the same file, with the same semantics, that Claude Code's own worktree
support reads.

`.worktreeinclude` belongs to the *consuming* repository, not to this one. This repo has none.

## Commands

```bash
./test.sh          # the whole suite — 19 assertions, exits non-zero on failure
```

There is no test filter, no linter, no formatter, and no CI. `./test.sh` is the entire gate.

**Running one case:** the suite is a flat script of `setup` → `run_hook` → assert → `teardown`
blocks separated by `# ---` rules. Isolate one by commenting out the others, or drive the hook
directly the way `run_hook()` (event context) and `run_action()` (action context) do — it needs only two environment variables, so Herdr never has
to be running:

```bash
HERDR_PLUGIN_CONTEXT_JSON='{"worktree":{"repo_root":"/src/repo","checkout_path":"/src/wt","is_linked_worktree":true,"repo_name":"repo","repo_key":"/src/repo/.git"}}' \
HERDR_PLUGIN_STATE_DIR=/tmp/state \
  bash seed-worktree.sh
```

Note the hook is silent on stdout — assert on the filesystem and on `$HERDR_PLUGIN_STATE_DIR/seed.log`.
If `HERDR_PLUGIN_STATE_DIR` is unset it falls back to `$TMPDIR`, so a stray `seed.log` in the repo
root means something ran with it pointing here (hence the `.gitignore` entry).

Viewing the log as a user would:

```bash
herdr plugin pane open --plugin scoussens.worktree-include --entrypoint log
```

## Architecture

Three files, each with one job:

| File | Role |
| --- | --- |
| `herdr-plugin.toml` | Manifest. Binds the `worktree.created` event **and** a `seed` action to `seed-worktree.sh`, and a popup pane (`Seeding log`) to `show-log.sh`. |
| `seed-worktree.sh` | The hook. Everything below happens here. |
| `show-log.sh` | Log viewer. Exists only because `HERDR_PLUGIN_STATE_DIR` is not printed by any CLI command, so the path cannot be documented without naming one per platform. |

`seed-worktree.sh` runs in four numbered sections, and the section comments carry the reasoning —
read them before changing a section.

1. **Read the event.** `HERDR_PLUGIN_CONTEXT_JSON` supplies `.worktree.repo_root` (source) and
   `.checkout_path` (destination), so no call back into the Herdr CLI is needed. Parsed by `jq`,
   falling back to `python3`.
2. **Enumerate candidates** — `git ls-files --others --ignored --exclude-standard --directory -z`
   over the source repo. `--directory` collapses a wholly-ignored directory to one entry, which is
   what keeps `node_modules` from being walked.
3. **Match.** See the invariant below.
4. **Copy**, skipping any destination that already exists.

### The rule the whole plugin encodes

A file is copied only if it **both** matches a pattern in `.worktreeinclude` **and** is gitignored
in the source repo. The second condition is what stops a tracked file from being copied over the
checkout git just made. `test.sh` pins this by listing `README.md` (tracked) in `.worktreeinclude`
and asserting the worktree copy still holds git's content.

### Matching is delegated to git, deliberately

Rather than reimplement gitignore semantics, section 3 inits a throwaway repo, installs
`.worktreeinclude` as its `.gitignore`, and asks `git check-ignore --stdin --no-index`. Negation,
anchoring, directory patterns and character classes then work because they are git's own.

**Do not replace this with glob or regex matching** — the negation and directory-pattern tests in
`test.sh` exist to catch exactly that regression.

`core.excludesFile=/dev/null` is pinned on that call and is load-bearing: without it a developer's
*global* gitignore leaks in and silently widens what counts as a match.

## Invariants — break these and the plugin becomes dangerous

- **Every exit path returns `0`.** `die()` logs and exits 0 by design. The worktree already exists
  and is usable by the time the hook runs; a seeding failure must never make a good worktree look
  like a failed one. Never introduce a non-zero exit.
- **Never overwrite.** An existing destination is counted as `skipped` and left alone. This is what
  makes re-running safe and what protects a worktree-local `.env`.
- **Never write to the source.** Seeding a repo root onto itself is refused outright
  (`repo_root == checkout_path`), and the suite asserts the source `.env` is untouched.
- **Every run logs at least one line**, including no-op runs. This is what lets an empty log prove
  the hook never fired rather than that it fired and found nothing — `show-log.sh`'s empty-state
  text and the README's troubleshooting both depend on it.
- **Bash 3.2.** Targets a stock macOS shell: no `mapfile`, no associative arrays, no `${var,,}`.
- **NUL-delimited throughout.** `ls-files -z` → `check-ignore -z` → `read -r -d ''`. Paths may
  contain spaces and newlines; keep the `-z`/`-d ''` pairing intact.

## The script has two entrypoints, and needs no branching for it

`seed-worktree.sh` is bound to both the `worktree.created` event and the `seed` action. It does not
know or care which fired it: Herdr builds an action's context through a different code path than an
event's, but both fill `.worktree` from the same workspace record, so the block the script reads is
byte-identical. An action context simply carries extra keys (`invocation_source`, `workspace_id`, …)
alongside it, which the script ignores.

**Do not add branching on `invocation_source` without a reason that survives this**: the guards that
make the event safe are exactly the guards that make the action safe. `is_linked_worktree` turns a
keypress in a non-worktree workspace into a logged no-op; never-overwrite makes a user mashing the
key harmless. Both are pinned by tests.

The action is unreachable in the UI until the user binds a key — Herdr has no menu or palette
listing plugin actions, and `contexts` is inert in 0.8.0 (it is copied into a listing payload and
never checked at invocation). So shipping an action means shipping a README snippet too. Full
findings, cited to Herdr's source at the `v0.8.0` tag, are in `docs/research/herdr-plugin-ui.md`.

## Prose and docs

The README carries most of the design rationale and is written to a deliberate standard — it
explains *why* rather than listing features, and the script comments do the same. Match that
register in both. Two things drift easily and must be updated together:

- `version` in `herdr-plugin.toml` on any behavioural change.
- The README's assertion count ("Fifteen assertions") whenever `test.sh` gains or loses one.

## Scope boundary

This plugin covers worktrees **Herdr** creates, via the `worktree.created` event. Claude Code seeds
its own worktrees natively from the same file.

Not covered: worktrees made by hand with `git worktree add`, and worktrees created by another tool
that makes the checkout itself and then registers it — notably the `herdr-worktrunk` plugin, which
calls `herdr worktree open` and so emits `worktree.opened`, a *different* event. Run
`seed-worktree.sh` directly for those. See `docs/research/herdr-plugin-ui.md` for why subscribing
to `worktree.opened` is not the fix.
