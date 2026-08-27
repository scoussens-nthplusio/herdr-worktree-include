# Herdr plugin UI surfaces, and what Worktree Include should do with them

Research notes, 2026-08-27. Target: Herdr **0.8.0**, the version pinned by our
`min_herdr_version`, installed at
`/home/linuxbrew/.linuxbrew/Cellar/herdr/0.8.0/bin/herdr`.

Herdr's full Rust source is public at `github.com/herdrdev/herdr`, and the repo
carries a `v0.8.0` tag. That makes almost every question here answerable from the
definition rather than from a doc's prose or a binary's string table, so this
document cites source files at that tag by preference and falls back to the docs,
the CLI, or `strings` only where the source does not settle it. Where nothing
settled a question, it says so.

A note on which docs to read: `herdr.dev/docs/plugins/` serves the *latest*
version (0.8.2 as of writing), and the site's own version picker links each page
back to `docs/versions/<v>/website/src/content/docs/plugins.mdx` in the repo. The
0.8.0 text is therefore
[`docs/versions/0.8.0/website/src/content/docs/plugins.mdx`](https://raw.githubusercontent.com/herdrdev/herdr/master/docs/versions/0.8.0/website/src/content/docs/plugins.mdx),
cited below as **plugins.mdx**. Reading the live page instead would have been
reading about a version we do not run.

---

## 1. The manifest is the whole UI surface, and it has exactly six sections

The single most useful sentence in the reference is a statement of what is *not*
there:

> Runtime action registration and native non-terminal plugin UI are not part of
> plugin v1. Actions, event hooks, panes, and link handlers are all declared in
> the manifest.
>
> — plugins.mdx, lines 32–34

So there is no widget API, no status-line contribution, no sidebar item, no
custom modal. A plugin's entire vocabulary is *declare an entrypoint in TOML and
Herdr will run your argv when something happens*. Everything a plugin renders, it
renders as text inside a terminal pane it was given.

That the six sections below are the complete list is not an inference from
reading prose. `RawPluginManifest` is the deserialiser, and it has exactly twelve
fields — six scalars and six section arrays:

```rust
// src/app/api/plugins/manifest.rs:12-34 @ v0.8.0
struct RawPluginManifest {
    id: String,
    name: String,
    version: String,
    #[serde(default)] min_herdr_version: Option<String>,
    #[serde(default)] description: Option<String>,
    #[serde(default)] platforms: Option<Vec<RawPlatform>>,
    #[serde(default)] build: Vec<RawPluginManifestBuild>,
    #[serde(default)] startup: Vec<RawPluginManifestStartup>,
    #[serde(default)] actions: Vec<RawPluginManifestAction>,
    #[serde(default)] events: Vec<RawPluginManifestEventHook>,
    #[serde(default)] panes: Vec<RawPluginManifestPane>,
    #[serde(default)] link_handlers: Vec<RawPluginManifestLinkHandler>,
}
```

The installed 0.8.0 binary corroborates this independently: its serde-generated
type names include `struct RawPluginManifest with 12 elements`, alongside
`RawPluginManifestBuild/Startup/Action/EventHook/Pane/LinkHandler` and nothing
else (`strings herdr | grep -o "struct RawPluginManifest[A-Za-z]* with [0-9]*
element"`). A seventh section would have to appear as a thirteenth field, and it
does not.

### 1.1 `[[actions]]` — a named command a user can bind a key to

```rust
// src/app/api/plugins/manifest.rs:49-60 @ v0.8.0
struct RawPluginManifestAction {
    id: String,
    title: String,
    #[serde(default)] description: Option<String>,
    #[serde(default)] contexts: Vec<crate::api::schema::PluginActionContext>,
    #[serde(default)] platforms: Option<Vec<RawPlatform>>,
    command: Vec<String>,
}
```

| Field | Type | Required | Notes |
|---|---|---|---|
| `id` | string | yes | ASCII letters, digits, colon, underscore, hyphen — **no dots**; unique among actions (plugins.mdx 107–111) |
| `title` | string | yes | |
| `description` | string | no | **Undocumented.** Absent from plugins.mdx; present in the struct |
| `contexts` | array | no — `#[serde(default)]` | plugins.mdx implies it is required; the source defaults it to empty |
| `platforms` | array | no | overrides top-level |
| `command` | argv array | yes | not run through a shell (plugins.mdx 118–120) |

**`contexts` has exactly five valid values**, which no documentation page
enumerates:

```rust
// src/api/schema/plugins.rs:353-361 @ v0.8.0
#[serde(rename_all = "snake_case")]
pub enum PluginActionContext { Global, Workspace, Tab, Pane, Selection }
```

→ `"global"`, `"workspace"`, `"tab"`, `"pane"`, `"selection"`.

**But `contexts` currently gates nothing.** In 0.8.0 the field is only ever
copied into the listing payload (`src/app/api/plugins/mod.rs:685`,
`contexts: action.contexts.clone()`), and the keybinding invocation path
(`invoke_plugin_action_from_keybind`, `mod.rs:225-250`) checks that the plugin is
enabled and that the platform matches — never the contexts. A GitHub code search
across the repo for `PluginActionContext::Global` returns no hits at all, meaning
no consumer constructs or matches on a variant. Declaring `contexts` is therefore
forward-looking metadata: honest documentation of where an action is meant to be
used, and presumably the hook for a future picker, but not a runtime constraint
today. Treat it as a promise about intent, not a guard.

### 1.2 `[[panes]]` — a terminal the plugin gets to paint

```rust
// src/app/api/plugins/manifest.rs:70-82 @ v0.8.0
struct RawPluginManifestPane {
    id: String,
    title: String,
    #[serde(default)] description: Option<String>,
    #[serde(default)] platforms: Option<Vec<RawPlatform>>,
    #[serde(default)] placement: PluginPanePlacement,
    #[serde(default)] width: Option<PopupSize>,
    #[serde(default)] height: Option<PopupSize>,
    command: Vec<String>,
}
```

`description` is again present in the struct and absent from the docs.

**`placement` has exactly five values, and defaults to `overlay`:**

```rust
// src/api/schema/plugins.rs:444-452 @ v0.8.0
pub enum PluginPanePlacement {
    #[default] Overlay, Popup, Split, Tab, Zoomed,
}
```

What each one means, per plugins.mdx 296–325:

- **`overlay`** (default) — a temporary zoomed overlay over the active pane;
  restores the previous focus and zoom when it closes.
- **`popup`** — session-modal floating terminal that does not disturb the tiled
  layout. Takes all terminal input *including Escape*, and closes when the
  command exits. It "is a singleton session resource rather than a Herdr pane: it
  has no pane ID, does not change plugin focus context, emits no pane lifecycle
  events, and does not participate in pane, layout, persistence, or agent APIs."
  Its process does **not** receive `HERDR_PANE_ID`. Opening one returns `ui_busy`
  if Settings or Copy mode is already up.
- **`split` / `tab` / `zoomed`** — become ordinary Herdr panes once open, and
  respond to `pane.move`, `pane.swap`, `pane.resize`, `pane.zoom`.

`width`/`height` accept a number (outer terminal cells) or a percentage string
like `"80%"`, and are **popup-only**. The binary carries the exact rejection
message: `width and height are only supported when placement is popup`, sitting
beside `overlay and popup plugin panes target the active pane`, `tab plugin panes
support workspace_id but not target_pane_id or direction`, and `split and zoomed
plugin panes target an existing pane; use target_pane_id` (all from `strings` on
the installed binary). Undersized dimensions are clamped to a minimum
(plugins.mdx 305–309).

Our current `[[panes]]` block — `placement = "popup"`, `width = "80%"`,
`height = "60%"` — is valid on every count.

**A discrepancy worth knowing about.** `herdr plugin pane open --help` reports
`--placement <PLACEMENT> [possible values: overlay, split, tab, zoomed]`,
omitting `popup`. That help text is wrong. Probed directly against the installed
binary, using a plugin id that does not exist so nothing could be opened:

```
$ herdr plugin pane open --plugin zz.nonexistent --entrypoint nope --placement bogus
invalid pane placement: bogus
$ herdr plugin pane open --plugin zz.nonexistent --entrypoint nope --placement popup
{"error":{"code":"plugin_not_found","message":"plugin not found"},"id":"cli:plugin"}
```

`bogus` is rejected at parse; `popup` sails past validation and fails later, at
plugin lookup — so it is accepted. This matters because it is exactly how
worktrunk's `open.sh` opens its picker (`args+=(--placement popup)`), and reading
only `--help` would suggest that code is broken. It is not.

### 1.3 `[[events]]` — the hook we already use

```rust
// src/app/api/plugins/manifest.rs:62-68 @ v0.8.0
struct RawPluginManifestEventHook {
    on: String,
    #[serde(default)] platforms: Option<Vec<RawPlatform>>,
    command: Vec<String>,
}
```

Three fields — `on`, `platforms`, `command` — and nothing else. No filter, no
debounce, no ordering control.

**The complete subscribable list is 22 events.** `on` is a free `String`, and
`normalize_manifest_event` only requires it to be non-empty
(`manifest.rs:445-456`). Validation against the known set happens separately and
produces a **warning, not an error**:

```rust
// src/app/api/plugins/manifest.rs:328-335 @ v0.8.0
fn validate_event_names(events: &[PluginManifestEventHook]) -> Vec<String> {
    let known = crate::api::schema::plugin_hook_event_names();
    events.iter()
        .filter(|hook| !known.contains(&hook.on.as_str()))
        .map(|hook| format!("unknown event '{}'", hook.on))
        .collect()
}
```

So a typo in `on` links successfully and simply never fires — worth remembering,
because it fails silently and looks identical to an event that never occurred.
The known set is `PLUGIN_HOOK_EVENT_KINDS` (`src/api/schema/events.rs:286-309`),
mapped to strings by `EventKind::dot_name` (`events.rs:224-253`):

| Group | Events |
|---|---|
| workspace | `workspace.created`, `workspace.updated`, `workspace.closed`, `workspace.renamed`, `workspace.moved`, `workspace.reordered`, `workspace.focused` |
| worktree | `worktree.created`, `worktree.opened`, `worktree.removed` |
| tab | `tab.created`, `tab.closed`, `tab.renamed`, `tab.moved`, `tab.focused` |
| pane | `pane.created`, `pane.closed`, `pane.focused`, `pane.moved`, `pane.exited`, `pane.agent_detected`, `pane.agent_status_changed` |

**`layout.updated` is NOT hookable**, despite existing as an `EventKind`. Four
high-volume events are deliberately withheld from plugins, and the source says so
in a comment and pins it with a test:

```rust
// src/api/schema/events.rs:320-322, 350-358 @ v0.8.0
/// Event names that manifest `[[events]] on` hooks can reference. This is
/// intentionally narrower than `EventKind` until high-volume output-change hook
/// semantics are implemented.
...
fn plugin_hook_event_names_exclude_high_volume_events() {
    assert!(!names.contains(&"pane.output_changed"));
    assert!(!names.contains(&"layout.updated"));
    assert!(!names.contains(&"workspace.metadata_updated"));
    assert!(!names.contains(&"pane.updated"));
}
```

That corrects a claim in the brief that framed `layout.updated` as available.

### 1.4 `[[link_handlers]]` — Ctrl-click on a URL runs an action

Five fields: `id`, `title`, `pattern`, `action`, `platforms`
(`manifest.rs:86-93`). `pattern` is a Rust regex matched against a clicked
terminal URL; `action` must name an action in the same plugin, and that is
enforced at load (`validate_link_handler_actions`, `manifest.rs:201`).

The modifier is **Control on every platform, macOS included**, "because captured
terminal mouse reports do not expose Command/Super separately from a plain click"
(plugins.mdx 341–345). Handlers are tried in manifest order within a plugin. The
invoked action additionally receives `invocation_source = "link_click"`,
`clicked_url` and `link_handler_id` in its context, plus the env shortcuts
`HERDR_PLUGIN_CLICKED_URL` and `HERDR_PLUGIN_LINK_HANDLER_ID`.

Nothing our plugin does involves URLs, so this is noted for completeness.

### 1.5 `[[startup]]` and `[[build]]` — not UI, but part of the surface

`[[startup]]` (`command`, `platforms`) runs once per enabled plugin after Herdr
restores the session and the API socket is ready, and again when a new server
takes over during live handoff — but *not* on client attach, config reload, or
plugin link/enable. It runs asynchronously, its failure does not stop the server,
and it receives `HERDR_PLUGIN_EVENT=startup`. The docs are firm that it is "a
one-shot initialization command, not a supervised daemon" (plugins.mdx 236–255).

`[[build]]` (`command`, `platforms`) runs only during GitHub `plugin install`,
before registration, and aborts the install on failure. `plugin link` does not run
it. Build commands get **no** runtime plugin context and no socket env
(plugins.mdx 219–234).

### 1.6 What does not exist

Asked directly: there are **no** keybinding declarations, menu entries,
status-line contributions, or notification declarations in the manifest. The
twelve-field struct forecloses all of them.

Two near-misses deserve naming, because both look like plugin UI and neither is:

- **Keybindings are the *user's*, not the plugin's.** A plugin cannot ship a
  binding. The user writes one in their own `config.toml` (see §2).
- **`herdr notification show` is a CLI command, not a manifest surface.** A
  plugin absolutely *can* post a toast — not by declaring anything, but by
  executing `herdr notification show`, because "the entire Herdr CLI is the
  plugin API" (plugins.mdx 24–26). Verified signature:
  `herdr notification show [--body <TEXT>] [--position top-left|top-right|bottom-left|bottom-right] [--sound none|done|request] <TITLE>`.
  This is the one way a plugin puts pixels on screen without occupying a pane,
  and it is genuinely useful to us (§6).

---

## 2. How a user actually triggers an action

**A keybinding in the user's own `config.toml` is the only in-app route in
0.8.0.** The verified form, from
[`docs/versions/0.8.0/.../configuration.mdx`](https://raw.githubusercontent.com/herdrdev/herdr/master/docs/versions/0.8.0/website/src/content/docs/configuration.mdx)
lines 201–212:

```toml
[[keys.command]]
key = "prefix+l"
type = "plugin_action"
command = "example.layout.apply"
description = "apply layout"
```

`command` is the action id, qualified as `plugin.id.action` when ids are not
globally unique — and Herdr "qualifies action ids as `plugin.id.action` when it
needs a globally unique name" (plugins.mdx 111). The optional `description`
"is displayed in the keybind help panel (opened with `prefix+?`) in place of the
default `'custom command'` label" — which is the *only* place a plugin action
becomes discoverable in the running UI, and only after the user has bound it.

The binary agrees on the shape: `CommandKeybindType` carries the variants
`shell`, `popup`, `plugin_action`, and `CommandKeybindConfig` carries `command`,
`description`, `width`, `height` (contiguous in the string table).

The three remaining routes are outside the TUI or outside the user's hands:

1. `herdr plugin action invoke <ACTION_ID> [--plugin <ID>]` from any shell.
2. A link handler's Ctrl-click (§1.4).
3. The socket API directly.

**There is no command palette or menu listing plugin actions.** This is an
inference, but a well-supported one, and I want to be explicit that it *is* an
inference rather than a quoted denial: neither the 0.8.0 nor the 0.7.5 plugins
doc mentions a launcher, menu, or palette in connection with actions (the only
match for "launcher" in either file is `Windows pane launcher`, about pane
spawning); the only two call sites for action invocation in the source are
`src/app/input/navigate.rs` and `src/app/api/plugins/mod.rs`; and `contexts` —
the field that would drive such a picker — is inert (§1.1). I could not find a
positive statement in any primary source saying "there is no palette", so this
rests on the absence of any mechanism rather than on documentation of the
absence.

**The practical consequence for us: an action nobody has bound is an action
nobody can reach.** Any action we ship must come with a README snippet the user
pastes into their config. That is a real adoption cost and it should shape how
many actions we add.

---

## 3. Per-plugin config: the directory is official, the file format is ours

Herdr creates and locates the directory; it takes no interest in what goes in it.

> Put user-editable config such as `.env` files under `HERDR_PLUGIN_CONFIG_DIR`,
> and put local runtime state under `HERDR_PLUGIN_STATE_DIR`. Herdr creates those
> directories and seeds `HERDR_PLUGIN_CONFIG_DIR` from the legacy plugin config
> locations when present, but it does not validate, sync, or delete their
> contents. **The plugin owns the file format and lifecycle.**
>
> — plugins.mdx 275–281 (emphasis added)

And on storage generally: "There is no Herdr-managed plugin storage API in v1"
(plugins.mdx 359–361).

So there is no official config *mechanism* — only an official *location*, handed
over as `HERDR_PLUGIN_CONFIG_DIR` and printed by `herdr plugin config-dir <id>`.
On this machine `herdr plugin list` reports ours as:

```
config: /home/scoussens/.config/herdr/plugins/config/scoussens.worktree-include
```

Worktrunk's `config.sh` is therefore one plugin's convention, not a standard: it
reads `$HERDR_PLUGIN_CONFIG_DIR/config.toml` with a single `sed -nE` that pulls
`key = value`, accepting both quoted strings and bare scalars, and defaults hard
whenever the file or key is missing. It is a deliberately shallow TOML reader —
no tables, no arrays — and each caller validates its own key and warns on an
unrecognised value rather than failing.

Worth noting how cleanly that pattern would fit our constraints if we ever need
config: it is bash 3.2, dependency-free, and every unknown value degrades to a
default rather than an error, which is the same "never fail loudly" posture
`seed-worktree.sh` already takes. We do not need config today.

`HERDR_PLUGIN_STATE_DIR` — where `show-log.sh` finds `seed.log` — is the sibling
of this directory and is correctly *not* what `plugin config-dir` prints. The
comment at `show-log.sh:6-9` already says so, and it is right.

---

## 4. `worktree.opened` carries the same `.worktree` block. Settled from source.

The brief flagged this as possibly needing an empirical test. It does not — the
source is unambiguous, and the two events are handled by the *same match arm*:

```rust
// src/app/api/plugins/context.rs:44-51 @ v0.8.0
match &event.data {
    EventData::WorkspaceCreated { workspace }
    | EventData::WorkspaceUpdated { workspace }
    | EventData::WorkspaceMetadataUpdated { workspace }
    | EventData::WorktreeCreated { workspace, .. }
    | EventData::WorktreeOpened { workspace, .. } => {
        self.plugin_context_for_workspace_info(workspace, correlation_id)
    }
```

Both payloads are structurally identical to begin with
(`src/api/schema/events.rs:455-462`): `WorktreeCreated { workspace, worktree }`
and `WorktreeOpened { workspace, worktree, already_open }`. They resolve through
the same function, which fills `context.worktree` from the workspace
(`context.rs:228`, `context.rs:368`).

The block itself is `WorkspaceWorktreeInfo`
(`src/api/schema/workspaces.rs`), five fields, all non-optional:

```rust
pub struct WorkspaceWorktreeInfo {
    pub repo_key: String,
    pub repo_name: String,
    pub repo_root: String,
    pub checkout_path: String,
    pub is_linked_worktree: bool,
}
```

Exactly what `seed-worktree.sh:38-50` already reads.

**The same is true of actions.** An action invoked from a workspace gets its
context from `plugin_context_from_parts`, which sets `worktree:
workspace.worktree` verbatim (`context.rs:347-380`). So an action running in a
worktree workspace sees the identical `.worktree` block, with `repo_root` = the
main checkout and `checkout_path` = the worktree.

That single fact is what makes the recommendation in §6 cheap: **`seed-worktree.sh`
needs no changes at all to work as an action.** Its context reader, its
`is_linked_worktree` guard, its `repo_root != checkout_path` guard, and its
never-overwrite rule are all already correct for that invocation.

Two caveats on the same finding:

- `worktree.opened` fires on *every* open, not only the first —
  `emit_worktree_opened_event` takes an `already_open: bool` and emits
  regardless (`src/app/api/worktrees.rs:157, 622-636`). The flag reaches
  `HERDR_PLUGIN_EVENT_JSON` but, per the arm above, is discarded before the
  *context* is built. A hook on `worktree.opened` would therefore re-run on every
  switch back to an existing worktree.
- `worktree.removed` takes a different arm and may carry only
  `workspace_id`/`workspace_label`/`workspace_cwd` when the workspace snapshot is
  gone (`context.rs:81-97`) — so `.worktree` is not reliably present there.

---

## 5. Should we adopt worktrunk's architecture? Mostly no — and the reason matters

Worktrunk's shape is: four `[[actions]]` with `contexts = ["workspace"]`, each
shelling to `open.sh`, which resolves a cwd and then re-enters Herdr via `herdr
plugin pane open --entrypoint <picker>` to launch an fzf UI in a `[[panes]]`
entrypoint. Verified from its `herdr-plugin.toml`, `open.sh`, `picker.sh`,
`config.sh` and `helpers.sh` (via `gh api repos/devashish2203/herdr-worktrunk`).

The two-step — action opens pane, pane runs the UI — is not ceremony. An action's
command runs detached with no terminal; only a pane entrypoint gets a TTY. So any
plugin wanting an interactive UI *must* bounce through a pane, and worktrunk's
`open.sh` exists to carry the invocation context across that boundary (it passes
`--cwd`, and `--env HERDR_WORKSPACE_ID=...` because a popup is given no workspace
id of its own — the reason being §1.2's "a popup has no pane ID and does not
change plugin focus context").

**Why it does not transfer wholesale.** Worktrunk is a *chooser*: its whole
purpose is asking a human which branch, so an fzf pane is the product. Worktree
Include is a *reflex* — it should fire on its own and stay invisible, and the
README's own scope section commits to that. An interactive picker over worktrees
would be inventing a job we do not have. Adding fzf would also break our
dependency rule outright (git + jq/python3, nothing else), and worktrunk's own
`picker.sh` shows the cost of avoiding that: a `read -r` fallback for when fzf is
absent.

**The one idea that does transfer** is the modest half: an on-demand action for
the case the event hook cannot cover. Note the gap is real and already known —
worktrunk opens worktrees via `herdr worktree open`, which emits
`worktree.opened`, so our `worktree.created` hook never fires for a
worktrunk-created checkout. Nor does it fire for `git worktree add` or for a
worktree that existed before the plugin was installed. In all three cases the
user has a worktree with no `.env` and, today, no way to fix it from inside
Herdr.

A dry-run/preview mode is the weaker idea. `seed.log` already records every
decision — including the runs that copy nothing, which `show-log.sh:37-39` leans
on — and because seeding never overwrites, running it *is* very nearly a dry run.
A preview would duplicate the matching logic for little gain.

---

## 6. Recommendation for Worktree Include

**Add one action. Do not add a picker, and do not add a dry run.**

The action is `seed`, pointing at the script we already have. Per §4 the context
is identical, so this is a manifest-only change:

```toml
# Seeding normally happens on its own, from the worktree.created hook above.
# This action covers the worktrees that hook cannot see: one made by `git
# worktree add`, one opened by another plugin (which emits worktree.opened, not
# worktree.created), or one that predates this plugin. The script is unchanged —
# an action invoked in a worktree workspace receives the same .worktree block the
# event hook does, so the same guards apply and the same log line gets written.
[[actions]]
id = "seed"
title = "Seed this worktree from .worktreeinclude"
description = "Copy gitignored files listed in .worktreeinclude into the current worktree"
contexts = ["workspace"]
command = ["bash", "seed-worktree.sh"]
```

This holds every invariant without touching a line of bash. Never overwrites —
the `[ -e "$dst" ]` skip at `seed-worktree.sh:144` already makes re-running safe,
which is precisely what a manually triggered action needs. Every exit path
returns 0 — `die()` exits 0 by design (`:30-33`). Never writes to the source —
the `repo_root != checkout_path` guard (`:74`) and the `is_linked_worktree` guard
(`:69`) both still apply, and the latter is what makes running this in a non-worktree
workspace a harmless logged no-op rather than an error. Every run logs a line
(`:162`). Bash 3.2, git + jq/python3 only — unchanged.

`contexts = ["workspace"]` is declarative today (§1.1) but states the intent
correctly and costs nothing.

**Then tell the user how to reach it**, because per §2 an unbound action is
unreachable from the UI. The README needs the config snippet:

```toml
[[keys.command]]
key = "prefix+w"
type = "plugin_action"
command = "scoussens.worktree-include.seed"
description = "seed worktree from .worktreeinclude"
```

...noting that `description` is what appears in `prefix+?` keybind help, and that
`herdr plugin action invoke scoussens.worktree-include.seed` works from any shell
without binding anything.

### Worth considering, deliberately kept separate

**A toast on completion.** `herdr notification show` (§1.6) would turn a silent
manual action into one with visible feedback — `herdr notification show "Worktree
Include" --body "seeded 3 files" --sound done`. Tempting, but it needs care: the
event hook fires on *every* worktree creation, so an unconditional toast would be
noise on the common path where the user already knows what happened. If we do it,
it should be conditional on `invocation_source` (available in the context JSON as
`"keybinding"`, `"api"`, or `"link_click"` — see `context.rs:243` and
`context.rs:375`), so only the manually triggered run announces itself. That is a
script change, so it does not belong in the same step as the manifest-only action
above.

**Explicitly not recommended:**

- A `worktree.opened` hook. It would close the worktrunk gap automatically, and
  §4 confirms the context is right — but it fires on every switch to an existing
  worktree (`already_open` is discarded before the context is built), so it turns
  a once-per-worktree operation into a once-per-focus-change one. The skip path
  is cheap but not free: `git ls-files --others --ignored` over the whole repo,
  plus a scratch `git init`, every time you switch. The action gets the same
  coverage at a moment the user chose.
- A worktree picker pane. Not our job (§5), and it would cost us the
  no-dependencies rule.
- A dry-run entrypoint. `seed.log` plus never-overwrite already covers it (§5).
- Anything in `[[startup]]`. Nothing here needs restoring after a restart.

---

## 7. Things I could not verify from a primary source

Flagged plainly, per the brief:

1. **That no command palette or menu lists plugin actions.** Argued from absence
   in §2 — no doc mentions one, only two invocation call sites exist, and
   `contexts` is inert — but I found no primary source *stating* the absence.
   Labelled inference.
2. **Whether `description` on `[[actions]]`/`[[panes]]` is surfaced anywhere.**
   The field exists in the 0.8.0 structs and is undocumented; I confirmed it
   deserialises and is carried into `PluginActionInfo`, but did not trace it to
   any renderer. It may be dead weight today. Harmless either way.
3. **Whether `contexts` gates anything in 0.8.2.** I verified inertness at
   `v0.8.0` only. If we ever raise `min_herdr_version`, re-check.
4. **The `ui_busy` behaviour of popups**, and the popup minimum-size clamp, are
   quoted from plugins.mdx and not tested here.
5. **`herdr api schema --json`** (protocol 19) turned out to describe only the
   socket envelope — five schemas, `error_response` and friends — and contains no
   plugin-manifest schema. Recording that so nobody re-runs it hoping otherwise.
   The repo does carry `docs/next/api/herdr-api.schema.json`, which does include
   plugin types, but "next" is post-0.8.0 and I did not rely on it.

Nothing in §§1–4 is inference: each is either a quoted line of `v0.8.0` source, a
quoted line of the 0.8.0 doc, or a command run against the installed binary and
its output pasted above.
