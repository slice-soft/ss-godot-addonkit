# addonkit — declared effects (autoloads and extra paths)

Covers issues #19 (AK-001, register autoloads during headless install), #20 (AK-002,
detect autoload name collisions) and #21 (AK-003, addon distributions with additional
resource paths). Source: Checkpoint 002.1 technical validation, 2026-12-05.

## Intent

addonkit 0.1.0 puts files in exactly one place, `res://addons/<name>/`, and changes one
line of `project.godot`, `editor_plugins/enabled`. Real third-party addons need more
than that:

- **Autoloads.** SaveKit, SaveState and EasyStore register singletons from their
  `EditorPlugin._enable_plugin()`. Godot calls `_enable_plugin()` only when a plugin is
  switched on *from the editor* (`set_addon_plugin_enabled(..., p_config_changed=true)`,
  which `EditorInterface.set_plugin_enabled` uses). At startup the editor loads the
  plugins already listed in `project.godot` with `p_config_changed=false`, so
  `_enable_plugin()` never runs (verified in Godot 4.3 `editor/editor_node.cpp`,
  `add_editor_plugin`). Result: the dock install registers autoloads, but the CLI
  install never does, not even after the editor is opened later. The two surfaces
  leave the project in different states.
- **Collisions.** SaveKit and SaveState both register `SaveManager`. Today the second
  one silently overwrites the first, or the user's own entry.
- **Extra paths.** GGS (`zijcht/godot-game-settings`) ships `addons/ggs/` plus a
  top-level `ggs/` folder that its code loads by `res://ggs/...`. addonkit installs
  only the first, so the game fails with missing GGS resources.

The goal is that `install` (CLI or dock) leaves a project that boots headless with
everything its addons declare, without ever running third-party code, and that it
never overwrites what belongs to the user or to another package.

## Goals

- Declarative metadata for an addon's **autoloads** and **extra paths**, from three
  sources (see Metadata).
- Apply that metadata during install, update and remove, identically from the CLI and
  the dock, and idempotently.
- Record in the lockfile what each package owns, so uninstall removes only that.
- Preflight every effect before any write; a rejected run leaves the project, the
  addons folder, the manifest and the lockfile unchanged.
- Report conflicts with names, paths and owners.
- Suggest metadata (detection) when an addon seems to need it and none was declared.

## Non-goals

- Executing any third-party code to discover effects (anti-goal, see below).
- Renaming or aliasing an autoload to resolve a collision. Addon code references the
  singleton by name, so a renamed singleton breaks it. Collisions are rejected.
- Other `project.godot` side effects (input map actions, custom project settings,
  global script classes, export presets). Possible later with the same model.
- A command that writes detected metadata into `addonkit.cfg` for the user
  (`--accept-detected`). v1 only prints the suggestion with a ready-to-paste snippet.
- Merging user edits into seed files on upgrade.

## Anti-goals (a failure even if it "works")

- Running `plugin.gd` (or any addon script) to find out what it registers.
- Writing a guessed (detected) autoload or path into `project.godot` or the project.
- Overwriting or deleting a file or autoload that addonkit did not create for that
  package.
- An update that wipes data the user edited (e.g. GGS's `res://ggs/game_settings/`).
- The CLI and the dock producing different projects from the same manifest.

## Constraints

- Pure GDScript, Godot 4.3+ (newer APIs only through runtime feature detection).
- addonkit stays independent: no dependency on GameForge or a hosted registry.
- The core keeps editing `project.godot` **as text** (only the lines it owns), never via
  `ProjectSettings.save()`, as in 0.1.0.
- Inside the editor, `project.godot` is owned by the running editor; changes there go
  through the editor bridge (see Surfaces).

## Approaches considered

- **A. New `core/effects.gd` module (chosen).** Merges the metadata of the three
  sources, preflights it against `project.godot`, the lockfile and the file system, and
  produces a plan that `_apply` executes inside its existing transaction. `installer.gd`
  keeps its promise of never writing outside `addons/<name>/`. Effects are tested in
  isolation, and the CLI and the dock run the same planning code.
- **B. Inline steps in `_apply` and `installer.gd`.** Fewer files, but `_apply` is
  already ~120 lines with rollback, two more kinds of effects there would be hard to
  test, and `installer.gd` would lose its single-folder guarantee. Rejected.
- **Let the plugin's own `_enable_plugin()` register autoloads (status quo for the
  dock).** Does not work headless, which is the bug in #19. Rejected.

The user picked A.

## Metadata

### Three sources, in priority order (user decision)

1. **Consumer: `addonkit.cfg`.** The game project that installs the addon. Always wins
   over the other two, per addon and per key (`autoloads`, `extra_paths`): if the
   consumer sets `autoloads` for an addon, the author's `[autoloads]` is ignored for
   that addon entirely (no per-name merge), so the consumer can also *remove* an entry
   by declaring an empty dictionary.
2. **Author: the addon's `plugin.cfg`.** For addons that adopt addonkit (GameForge
   first). Same idea as the existing `[dependencies]` section.
3. **Detection.** Only produces suggestions (messages). Never applied.

When no source declares anything, the addon installs as in 0.1.0 (no autoloads, no
extra paths), plus any detection messages.

### Consumer syntax (`addonkit.cfg`)

New optional keys in a dependency entry:

```ini
[dependencies]
savekit={"source": "github:x/savekit", "version": "^1.2.0",
  "autoloads": {"SaveManager": "res://addons/savekit/save_manager.gd"}}
ggs={"source": "github:zijcht/godot-game-settings", "version": "^3.3.0",
  "autoloads": {"GGS": "res://addons/ggs/core/global_manager/global_manager.tscn"},
  "extra_paths": {
    "ggs/components": "managed",
    "ggs/scripts": "managed",
    "ggs/default_glyph_db.tres": "managed",
    "ggs/default_text_db.tres": "managed",
    "ggs/game_settings": "seed",
    "ggs/plugin_settings.tres": "seed"}}
```

Consumer metadata is allowed only on direct dependencies (manifest entries). To
override a transitive dependency's metadata, the consumer lists it in the manifest
(that already works for pinning versions).

### Author syntax (`plugin.cfg`)

```ini
[autoloads]
SaveManager="save_manager.gd"

[extra_paths]
ggs/components="managed"
ggs/game_settings="seed"
```

Read from the located `plugin.cfg` text (already available from `Archive.locate` as
`plugin_cfg_text`), so it is known before anything is extracted.

### Value rules

- **Autoload name:** a valid GDScript identifier (`is_valid_identifier()`), not a
  built-in class or global name (`ClassDB.class_exists`, `Engine.has_singleton`).
- **Autoload path:** a script or scene (`.gd`, `.tscn`, `.scn`). In `addonkit.cfg` it
  is a `res://` path that must point inside the package's own files (its addon folder
  or one of its *managed* extra paths). In `plugin.cfg` it may also be relative to the
  addon folder (`save_manager.gd` → `res://addons/<name>/save_manager.gd`). It must
  exist in the extracted files; otherwise the run is rejected in preflight.
- Autoloads are always written as singletons (`"*res://..."`), matching
  `EditorPlugin.add_autoload_singleton`.
- **Extra path key:** a path relative to the archive root (after the GitHub top folder,
  if the zip has one). It is also the destination under `res://`; the source and the
  destination are the same relative path. A file or a folder.
- **Extra path mode:**
  - `managed`: belongs to the package. Replaced on every install/update of the
    package, removed with it, tracked in the lockfile.
  - `seed`: a template for the user. Copied only when the destination does not exist.
    After that it belongs to the user: never overwritten, never removed, not owned.
- **Path safety** (rejected in preflight, in either source): absolute paths, `\`,
  drive letters, `..` segments, empty or `.` segments; anything under `addons/`,
  `.godot/`, `.import/`, `.git/`; `project.godot`, `addonkit.cfg`, `addonkit.lock`,
  `export_presets.cfg`, `.gitignore`. Symlinks in the archive are never followed (same
  as the existing extract).

The issue asks for "source-to-destination mappings". v1 uses the same relative path for
both (my call): every real case so far (GGS) needs exactly that, and it keeps the
author syntax a one-liner. A later `{"from": ..., "to": ...}` value form can be added
without breaking this one.

## Detection (suggestions only)

During phase 1, for each package being installed:

- **Autoloads:** read the `script=` file named in its `plugin.cfg` from the archive, as
  text, and match `add_autoload_singleton(<name>, <path>)` calls, in any method (GGS
  calls it from `_enter_tree`, not `_enable_plugin`). Each argument resolves when it is
  a string literal or a `const` of the same file assigned a string literal. A path
  that is a `uid://` literal or const, possibly passed through
  `ResourceUID.get_id_path(ResourceUID.text_to_id(...))`, resolves by finding the
  archive file whose `.uid` sidecar, or `.tscn`/`.tres` header, holds that uid. Real
  case: GGS registers `GGS` via `const _MANAGER_NAME` and `const _MANAGER_UID` →
  `addons/ggs/core/global_manager/global_manager.tscn`. When the name resolves but the
  path does not, the suggestion names the autoload and says the path must be filled
  in by hand.
- **Extra paths:** list the archive's top-level entries (after the GitHub top folder)
  other than `addons/`, the addon folder itself and common repo files (README*,
  LICENSE*, CHANGELOG*, `.github/`, `project.godot`, `icon.svg*`, docs, tests). Only
  folders/files referenced as `res://<entry>` by text in the addon's `.gd`/`.tscn`/
  `.tres` files are suggested (avoids suggesting a repo's demo folder).

When a package has detected items and **no** metadata of that kind from sources 1 or 2,
the result gets a message with a ready-to-paste `addonkit.cfg` value, e.g.

```
savekit: plugin.gd seems to register autoload SaveManager -> res://addons/savekit/save_manager.gd.
  addonkit did not register it. To do so, add to its entry in addonkit.cfg:
  "autoloads": {"SaveManager": "res://addons/savekit/save_manager.gd"}
```

Detection never fails a run and never writes. Extra paths are suggested as `managed`;
the message says to switch user-edited ones to `seed`.

## Ownership in the lockfile

Two new optional keys per lock entry:

```ini
[ggs]
version="3.3.0"
...
requested_by=["<root>"]
autoloads={"GGS": "res://addons/ggs/core/global_manager/global_manager.tscn"}
files=["ggs/components", "ggs/scripts", "ggs/default_glyph_db.tres", "ggs/default_text_db.tres"]
```

- `autoloads`: the entries addonkit wrote into `[autoload]` for this package (name →
  path, without `*`).
- `files`: the package's **managed** extra paths. Seed paths are not recorded (they
  are the user's).
- `declared`: the author metadata read from the verified archive's `plugin.cfg`
  (`{"autoloads": {...}, "extra_paths": {...}}`, raw as declared; absent when the
  author declares nothing). It lets an unchanged package's effects be recomputed
  without its archive, see Preflight.
- Absent keys = empty. `read_lock` already ignores unknown keys, so 0.1.0 can read a
  0.2.0 lock; 0.1.0 *rewriting* it drops these keys. The README states that a project
  using extra paths or autoloads needs addonkit ≥ 0.2.0 on every machine and in CI.
- `--frozen`: the effects computed from the metadata must equal the lock's
  `autoloads`/`files`; otherwise frozen fails with "addonkit.lock is out of date"
  (same as version drift). Integrity: the existing archive `sha256` already covers
  every file extracted, extra paths included.

## Preflight and conflict rules (#20)

Phase 1 downloads and verifies the archives of the packages being swapped, as today.
It now also builds the full effects plan for the **target** state: every package in the
target, not only the swapped ones. Where each package's metadata comes from:

- A package being swapped: from its verified archive (author) and the manifest
  (consumer).
- An unchanged package (folder present, sha256 matches, skipped today): the manifest
  (consumer) plus the author metadata recorded in the lock's `declared` key, without
  downloading. *(My call: keeps no-op and offline installs working as in 0.1.0, and
  covers every mix of consumer and author metadata.)*

Then it checks:

**Autoloads**, for each declared `Name → path` of package P:

| Current state | Result |
|---|---|
| Not in `[autoload]` | add, owned by P |
| In P's lock `autoloads`, same path | keep (idempotent) |
| In P's lock `autoloads`, different path | update (upgrade moved it) |
| Same name declared by another package in the target | **conflict** |
| In another package's lock `autoloads`, and that package stays in the target | **conflict** |
| In another package's lock `autoloads`, and that package leaves the target in this run | take over: owned by P |
| In `[autoload]`, not owned by anyone, value equal to `*` + path, path inside P's files | adopt: owned by P (covers 0.1.0 dock installs, where the plugin registered it) |
| In `[autoload]`, not owned by anyone, any other value | **conflict** (user's entry) |

Owned autoloads of P that P no longer declares (or of a removed P) are removed, but
only if their value in `project.godot` still equals what addonkit wrote; if the user
changed it, it is left and a warning names it.

**Extra paths**, for each managed path of P:

| Current state | Result |
|---|---|
| Does not exist | create, owned by P |
| In P's lock `files` | replace |
| In or under another package's `files`, or overlapping one (prefix either way), and that package stays | **conflict** |
| Owned by a package that leaves the target in this run | take over: replaced, owned by P |
| Exists, not owned | **conflict** unless P is being `--adopt`ed |
| Two packages in the target declare overlapping paths | **conflict** |

Seed paths: created when absent, otherwise skipped silently (they are the user's). A
seed path overlapping another package's managed path is a conflict.

A conflict rejects the whole run before any write. The error lists every conflict, one
per line, with name/path, the two owners ("user" for unowned entries) and how to fix
it, e.g.

```
autoload SaveManager: declared by savekit (res://addons/savekit/save_manager.gd)
  and by savestate (res://addons/savestate/manager.gd). Remove one of them, or set
  "autoloads": {} on one entry in addonkit.cfg if you register it yourself.
```

The manifest, the lock, `project.godot` and the file system are unchanged.

## Applying (phase 2)

Order inside `_apply`:

0. Remove the effects of packages leaving the target (their owned autoloads and
   managed paths), so a package that takes them over in the same run (replacing
   savekit with savestate) can write them. *(My call: takeover is allowed for both
   autoloads and paths when the previous owner leaves in the same run.)*
1. Swap addon folders (existing step), then swap managed extra paths of each changed package, with the same `.new`/`.old`
   staging and rollback as addon folders (move aside, move in, delete old).
2. Create missing seed paths.
3. One text edit of `project.godot` covering `[autoload]` and `editor_plugins/enabled`
   together (CLI), using the existing "edit only my lines" approach. Autoloads are
   kept in dependency order (a package's dependencies before the package), then
   declaration order, because Godot loads singletons in file order. addonkit may move
   **its own** lines to keep that order (for example when a dependency gains an
   autoload in an upgrade); lines it does not own are never moved, and its block goes
   after them. *(My call.)*
4. Write the lock (with `autoloads` and `files`).
5. Remove orphans: removed packages' managed paths and owned autoloads.

Before step 0, the bytes of `project.godot` are saved, and every folder or path that
step 0 or 1 replaces or removes is moved aside to staging (`.old`) instead of deleted.
Any failure in steps 0–3 is a real restore: new content is removed, the `.old` copies
are moved back, and `project.godot` gets its saved bytes. The run then reports that
nothing changed. The `.old` copies are deleted only after the lock is written. This
replaces the 0.1.0 `_roll_back_new` behaviour (which kept new files of already-locked
addons), so a failure can no longer leave `addons/ggs` at one version and `res://ggs/`
at another. *(My call.)* A failure after the lock is written keeps today's behaviour
(report and ask to re-run). Re-running the same command finishes the job (idempotent).

## Surfaces

- **CLI** (`manage_plugins = true`): the core writes `[autoload]` by text, as above.
- **Dock** (`manage_plugins = false`): a new `manage_autoloads` flag, false in the dock.
  The core plans and checks autoloads exactly as in the CLI, does not touch
  `project.godot`, and returns `autoloads_add` (`[{name, path}]`, in order) and
  `autoloads_remove` (names) in the result. The dock applies them through the bridge
  **before** enabling plugins, using the plugin's `add_autoload_singleton` /
  `remove_autoload_singleton` (addonkit's own `plugin.gd` is an `EditorPlugin`), so the
  editor's Autoload tab updates and its own save keeps them.
- **Plugin code in the dock (user decision: the plan wins).** Enabling or disabling a
  plugin through the bridge runs its `_enable_plugin()` / `_disable_plugin()` (and
  `_enter_tree()`), which may add, change or remove autoloads against the plan: e.g.
  `"autoloads": {}` on savestate, whose code still registers `SaveManager` over
  savekit's; a consumer path the plugin rewrites; or `before_remove` disabling a
  plugin whose `_disable_plugin()` deletes an autoload owned by another package or the
  user. After every enable/disable the dock does through the bridge (including the
  `before_remove` hook), it re-reads the `autoload/*` project settings and restores the
  planned state for every name the plan or the pre-run snapshot covers: names the plan
  owns get their planned value back, names owned by others (user or another package)
  get their pre-run value back, names the plan removes stay removed. Each correction
  adds a warning, e.g. `savestate registered autoload SaveManager on enable; restored
  savekit's (res://addons/savekit/save_manager.gd).` Names that neither the plan nor
  the snapshot know (a plugin adding an unrelated autoload with no metadata) are left
  as they are, as in 0.1.0. Result: the dock ends with the same `[autoload]` as the
  CLI for everything addonkit manages.
- Result messages list `autoload added SaveManager (savekit)`,
  `autoload removed ...`, `copied ggs/game_settings (seed)`, and detection suggestions.
- The dock table needs no new column in v1; messages are shown as today.

## Architecture

| Unit | Change |
|---|---|
| `core/effects.gd` (new) | Parse/validate metadata from both sources, merge by priority, detection, build the plan for the target, preflight against `project.godot` text + lock + file system, return conflicts or `{autoloads_add, autoloads_remove, paths_swap, paths_seed, paths_remove, lock_effects}`. Pure functions where possible; no editor APIs. |
| `core/config_io.gd` | Read/write `autoloads`/`extra_paths` in manifest entries and `autoloads`/`files` in lock entries. |
| `core/archive.gd` | Read `[autoloads]`/`[extra_paths]` from `plugin_cfg_text`; read a file's text from the zip; list top-level entries; extract a given subpath (extra paths). |
| `core/installer.gd` | `[autoload]` text edit next to the existing `enabled=` edit; staging/swap helpers reused for extra paths. Addon-folder install unchanged. |
| `core/addonkit.gd` | Phase 1 builds and preflights the plan; phase 2 applies it in the order above; `manage_autoloads`; frozen check includes effects. |
| `dock/dock_controller.gd`, `dock/editor_bridge.gd`, `plugin.gd` | Apply `autoloads_add/remove` through the bridge. |

## Tests

Offline, with the existing fake fetcher and zip builder:

- Clean install of a package with author autoloads → `[autoload]` has it, lock owns it;
  consumer override replaces author metadata; `"autoloads": {}` disables it.
- Frozen install: matching lock passes; lock without the effects fails.
- Upgrade that moves an autoload path; upgrade that drops one.
- Uninstall: owned autoload removed; user-changed value left with a warning.
- Idempotent re-install: no changes to `project.godot` bytes.
- Two packages declaring the same name → rejected, nothing written (manifest, lock,
  `project.godot`, folders byte-identical). User-owned entry → rejected. Identical
  unowned entry pointing inside the package → adopted.
- Multi-directory fixture (GGS-like): managed paths created and replaced on upgrade;
  seed created once, kept with user edits across upgrade, kept after uninstall; managed
  paths removed on uninstall; overlap between two packages rejected; unsafe paths
  rejected (each rule).
- Detection: literal `add_autoload_singleton` found and suggested; no suggestion when
  metadata exists; non-literal call ignored; top-level `res://ggs` reference suggested,
  unreferenced demo folder not.
- Dock controller (fake bridge): autoload add/remove calls happen before plugin enable,
  and the core does not touch `project.godot`. A fake plugin whose enable overwrites a
  planned autoload, and one whose disable deletes another owner's autoload: both are
  restored, with a warning; an unrelated autoload added by a plugin is left.

Headless boot (in `tests/run_all.sh` or `editor_smoke.sh`): install a fixture with an
autoload whose `_ready()` prints a marker and a GGS-like `res://` reference, then run
`godot --headless --quit` on that project and assert the marker and no load errors.

## Release

All three issues ship in one minor version (0.2.0): the manifest and lock gain new
keys. #19 is titled `fix:` but adds a schema, so its commits are `feat:` (release-please
bumps minor either way, because #20/#21 are `feat:`).

## Left to the builder

- Exact regexes and the list of ignored top-level repo entries for detection.
- How the `[autoload]` text edit handles comments and blank lines (follow the existing
  `enabled=` editor's conventions).
- Message wording beyond the examples above.
- Whether `effects.gd` is split further (e.g. a separate `detect.gd`) if it grows.
- How to get the addonkit `EditorPlugin` instance into the bridge.
