# Worktree Include

A [Herdr](https://herdr.dev) plugin that copies gitignored files — `.env` and friends — into new worktrees, following the repository's `.worktreeinclude`.

It reads the same file, with the same rules, that [Claude Code](https://code.claude.com/docs/en/worktrees#copy-gitignored-files-into-worktrees) already uses. One list per repository, honoured by both.

## The problem

A worktree is a fresh checkout, so anything git never tracked stays behind. Usually that is exactly what you want. Then it isn't: the new worktree has no `.env`, and how that fails depends entirely on how the app reads it.

The failure that prompted this plugin was a Vite app whose env module throws at import time when a required variable is missing. The result was a blank page with an empty console — no error, no clue, because the throw happened before anything rendered. The fix was one file that git had deliberately not copied.

Claude Code solves this with `.worktreeinclude`. Herdr has no equivalent: `[worktrees]` in `config.toml` exposes only `directory`, and `worktree create` takes no copy flags. This plugin fills that gap rather than inventing a second mechanism.

## Install

```bash
herdr plugin install scoussens-nthplusio/herdr-worktree-include
```

Then add a `.worktreeinclude` to the root of any repository you make worktrees from:

```gitignore
.env
.env.local
config/secrets.json
```

That is the whole setup. The next worktree Herdr creates gets those files.

## The rule

`.worktreeinclude` uses `.gitignore` syntax, and a file is copied only if it

1. **matches a pattern** in `.worktreeinclude`, **and**
2. **is gitignored** in the source repository.

The second condition is the important one. Tracked files come from git itself, so copying one on top would shadow the checkout — listing `README.md` does nothing, by design.

Because the syntax is gitignore's, so is everything else about it. Negation works:

```gitignore
*.env
!.env.production     # never leaves the main checkout
```

So do directory patterns, anchoring, and character classes. This is not an approximation of gitignore matching — see [How it works](#how-it-works).

## What it does not do

- **Overwrite.** A file already present in the worktree is left alone, so re-running is safe and a worktree-local `.env` survives.
- **Copy wholly-ignored directories you did not ask for.** `node_modules/` and build output are skipped unless a pattern names them. A directory is copied only when it matches, and then with its contents.
- **Write to the source.** The main checkout is read-only here, and seeding a repo root onto itself is refused outright.
- **Break worktree creation.** The worktree exists and is usable before this runs. Every failure path exits `0` and writes to the log; the worst case is a missing file, not a failed worktree.

## Seeding on demand

Some worktrees never fire the event — see [Scope](#scope). For those, the same seeding runs as an action:

```bash
herdr plugin action invoke scoussens.worktree-include.seed
```

Firing it repeatedly is safe. Nothing is overwritten, so a second run reports every file as already present and changes nothing; running it in a workspace that is not a linked worktree is a logged no-op rather than an error.

**Herdr has no menu or palette listing plugin actions**, so an action nobody has bound is an action nobody can reach from the UI. To trigger it with a key, add to your own `config.toml`:

```toml
[[keys.command]]
key = "prefix+shift+s"
type = "plugin_action"
command = "scoussens.worktree-include.seed"
description = "seed worktree from .worktreeinclude"
```

That `description` is what the keybind help panel shows under `prefix+?` in place of the default `custom command` label, and is the one place the action becomes visible in the running UI.

`prefix+shift+s` is free in Herdr's default keymap and sits with the other worktree- and workspace-scoped bindings — `prefix+shift+g` creates a worktree, `prefix+shift+n` a workspace. Plain `prefix+s` is Settings, so it is not available. If you have customised your keymap, check the key is still free: `herdr --default-config` lists every default binding, and `prefix+?` shows what is active in your session.

## How it works

Herdr emits `worktree.created` with a `HERDR_PLUGIN_CONTEXT_JSON` that already contains both ends of the copy:

```json
{
  "worktree": {
    "repo_root": "/home/you/Source/project",
    "checkout_path": "/home/you/.herdr/worktrees/project/feature-x",
    "is_linked_worktree": true,
    "repo_name": "project",
    "repo_key": "/home/you/Source/project/.git"
  }
}
```

`repo_root` is the source, `checkout_path` is the destination. No call back into the CLI is needed.

Two details are worth knowing if you write something similar:

**Candidates are enumerated with `--directory`.**

```bash
git ls-files --others --ignored --exclude-standard --directory -z
```

This collapses a wholly-ignored directory into a single entry. On the repository this was built for, that is the difference between considering 15 paths and walking a `node_modules` plus a multi-gigabyte data archive. Individually-ignored files such as `apps/web/.env` are still listed one by one, so the collapse costs nothing for the cases that matter.

**Matching is delegated to git.** Rather than reimplement gitignore semantics, the plugin creates a throwaway repository with `.worktreeinclude` installed as its `.gitignore` and asks `git check-ignore` whether each candidate matches. Negation, directory patterns and anchoring then work because they are git's, not a reimplementation's.

That scratch repo pins `core.excludesFile=/dev/null`. Without it, a developer's **global** gitignore would silently widen the selection — a global rule ignoring `.env` would make `.env` "match" a `.worktreeinclude` that never mentioned it.

## Requirements

- Herdr 0.8.0 or later (for the `worktree.created` event and its context)
- `git`
- `jq` **or** `python3`, for reading the event JSON
- Linux or macOS. The script is written for bash 3.2, so a stock macOS shell works.

## Logs

The plugin ships a viewer, because the log's location is otherwise undiscoverable — it lives in `HERDR_PLUGIN_STATE_DIR`, which no CLI command prints, and which is **not** the tree `herdr plugin config-dir` returns.

Open it with:

```bash
herdr plugin pane open --plugin scoussens.worktree-include --entrypoint log
```

It prints the resolved path, tails the log, and follows it — so leaving it open shows each worktree being seeded as it happens. Herdr hands the state directory to anything it runs, so this is correct on every platform without the README having to name a path per operating system.

If you would rather tail it yourself, on Linux it is:

```bash
tail -f ~/.local/state/herdr/plugins/scoussens.worktree-include/seed.log
```

A run looks like this:

```
2026-08-11T20:15:26Z  copied apps/web/.env
2026-08-11T20:15:26Z  seeded /home/you/.herdr/worktrees/project/feature-x from /home/you/Source/project — 1 copied, 0 already present, 0 failed
```

Every exit path writes a line, including the ones that do nothing, so an empty log means the hook never ran rather than that it ran and found nothing.

## Troubleshooting

**A file did not get copied.** Work through the two conditions in order.

Is it actually gitignored in the source repo? A tracked file is never copied, by design:

```bash
git -C /path/to/repo check-ignore -v the/file    # no output = not ignored, so not a candidate
```

No output means the file is not ignored — either git tracks it, or nothing in your `.gitignore` covers it. Either way the plugin will not touch it.

Does it match a pattern? Ask git the same way the plugin does — a throwaway repo holding your `.worktreeinclude` as its `.gitignore`:

```bash
tmp=$(mktemp -d) && git -C "$tmp" init -q
cp /path/to/repo/.worktreeinclude "$tmp/.gitignore"
echo "the/file" | git -C "$tmp" -c core.excludesFile=/dev/null check-ignore --stdin --no-index
```

Output means it matches; no output means it does not.

**Nothing was copied at all.** Open the **Seeding log** and look. If it is empty, the hook never fired — confirm the plugin is installed and enabled with `herdr plugin list`, and that the worktree was created by Herdr rather than by `git worktree add`, worktrunk, or Claude Code. Every run writes a line even when it copies nothing, so an empty log distinguishes "never ran" from "ran and found nothing". Whatever the cause, [seeding on demand](#seeding-on-demand) fixes the worktree you are standing in.

**The log says `need jq or python3`.** Install either one; the hook reads its event context as JSON and will not guess at it with string manipulation.

**A wholly-ignored directory was skipped.** That is deliberate — `node_modules/` and build output stay behind unless a pattern names the directory explicitly. Add `bulk/` (with the trailing slash) to copy one.

**The file in the worktree is stale.** Nothing is ever overwritten. Delete it in the worktree and create the worktree again, or copy it across by hand.

## Scope

The event hook covers worktrees **Herdr itself** creates. Claude Code handles its own — `--worktree`, `EnterWorktree`, `isolation: worktree` subagents, and desktop parallel sessions — natively from the same file.

Nothing else fires it. A worktree made by hand with `git worktree add` emits no Herdr event at all, and one made by another plugin usually emits the wrong one: [worktrunk](https://github.com/devashish2203/herdr-worktrunk) lets `wt` create the checkout and then registers it with `herdr worktree open`, which emits `worktree.opened` rather than `worktree.created`.

Subscribing to `worktree.opened` as well would close that gap automatically, and was rejected deliberately. That event fires on every open, not only the first — it carries an `already_open` flag, but Herdr discards it before building the hook's context, so the hook cannot tell a new worktree from a return visit. Seeding would then re-run a full `git ls-files --others --ignored` sweep and a scratch `git init` every time you switched worktrees, to do nothing on all but the first. [Seeding on demand](#seeding-on-demand) covers the same ground at a moment you chose.

## Tests

```bash
./test.sh
```

Nineteen assertions covering the both-conditions rule, negation, directory patterns, the no-overwrite guarantee, idempotency, the refusal to write to the source, and both behaviours the on-demand action depends on. They drive the hook by handing it the context Herdr would, so Herdr does not need to be running.

## Licence

MIT
