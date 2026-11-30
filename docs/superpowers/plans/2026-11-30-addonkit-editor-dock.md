# addonkit editor dock Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An "Addons" dock inside the Godot editor that does everything the headless CLI does (install, add, update, update all, remove, why, outdated) on the same core, with a dependency table, an error view, a GitHub token editor setting, and plugin enabling done through the editor.

**Architecture:** The core facade (`core/addonkit.gd`, plan 1) gets three small editor hooks and a `status()` read. A UI-free controller (`dock/dock_controller.gd`) runs commands and does the editor follow-up through an injected *bridge* object. The real bridge wraps `EditorInterface` and is loaded only by `plugin.gd`; tests use a fake one. The view (`dock/addons_dock.gd`) is built in code (no `.tscn`) and is tested headless by pressing its buttons. One editor smoke script starts the real editor headless with the plugin enabled.

**Tech Stack:** GDScript, Godot ≥ 4.3 (`EditorPlugin`, `EditorInterface`, `EditorSettings`, `Tree`, `ConfirmationDialog`, `RichTextLabel`), GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-11-30-addonkit-design.md` (sections "Surfaces", "GitHub API limits and tokens", "Architecture", "Anti-goals"). Plan 1: `docs/superpowers/plans/2026-11-30-addonkit-core-cli.md`.

**User decisions (2026-11-30):** `add` without a range installs the latest release (Task 1). The dock omits addonkit from its own table and never manages it through the lock; addonkit updates itself in a separate, independent way (Task 7).

**Out of scope:** release pipeline, Asset Store, gameforge `[dependencies]` PR (plan 3); private sources (issue #3).

## Global Constraints

- Pure GDScript, minimum Godot **4.3**; no API newer than 4.3 (use a newer one only behind a runtime check with a 4.3 fallback). CI runs 4.3-stable and 4.7.2-stable.
- **No `class_name`**; every unit is loaded with `preload("res://addons/addonkit/...")`. Commit the `.gd.uid` files Godot generates.
- **The core never touches the editor UI.** Nothing under `core/` may reference `EditorInterface`, `EditorPlugin` or `EditorSettings`. Only `plugin.gd` and `dock/editor_bridge.gd` may.
- Tests (`tests/test_*.gd`) are headless SceneTree scripts on `tests/suite.gd`; they must not load `plugin.gd` or `dock/editor_bridge.gd` (editor classes do not exist under `-s`).
- In the editor, plugins are enabled/disabled **only** through `EditorInterface.set_plugin_enabled(<folder name>, bool)`. The dock's kit runs with `manage_plugins = false`, so the core never edits `project.godot` or `ProjectSettings` there. `ProjectSettings.save()` is never called.
- Token: EditorSettings key **`addonkit/github_token`** (String, password hint). When empty, fall back to the `GITHUB_TOKEN` environment variable. Read fresh for every command. Never written inside the project.
- Files addonkit may write are unchanged from plan 1: `res://addons/<managed>/`, `res://addonkit.cfg`, `res://addonkit.lock`, the `editor_plugins/enabled` list, `user://addonkit/`.
- Branch `feature/5-editor-dock` from `origin/release`; commit subjects are Conventional Commits ending in ` (#5)`; PR into `release`.

## Review Focus

1. **Clicking while a command runs** (double-click Install, Remove during Update): ignored; every action button is disabled while busy and the controller refuses re-entry. → Task 4 `test_busy_refuses_second_command`, Task 5 `test_buttons_disabled_while_busy`.
2. **Removing an addon whose plugin is enabled** (and orphans removed with it): each plugin is disabled through the bridge *before* its folder is deleted. → Task 2 `test_before_remove_called_before_delete`, Task 4 `test_remove_disables_plugins_first`.
3. **Updating an enabled plugin's files**: the running plugin is stale, so the dock offers "Restart editor"; it never restarts on its own. → Task 4 `test_update_of_enabled_plugin_suggests_restart`.
4. **Project with no `addonkit.cfg`, or a corrupt cfg/lock**: the dock opens, the table is empty, the error (or an empty-state hint) shows in the log; nothing is written. → Task 3 `test_status_*`, Task 5 `test_empty_project_shows_hint`.
5. **addonkit itself in the project's deps** (`add addonkit …` from the dock, or an `addonkit` entry in the cfg/lock): the table omits it and the controller refuses to add/update/remove it, because that would replace the running plugin's scripts through the lock. addonkit updates itself only through the separate self-update of Task 7. → Task 4 `test_refuses_addonkit_itself`, Task 5 `test_table_omits_addonkit`.
6. **Self-update with no network, no newer release, or a broken download**: the dock says so in the log and the installed `addons/addonkit` is untouched (staging + swap). → Task 7 tests.

---

### Task 1: `add` without a range picks the latest version

Today `add <name> <source>` defaults the range to `*`, and minimal version selection then installs the **oldest** tag. Like `npm install x` / `go get x`, a missing range must mean "newest release, compatible updates allowed".

**Files:**
- Modify: `addons/addonkit/core/addonkit.gd` (`add`)
- Modify: `addons/addonkit/cli.gd` (`parse_args`: no `"*"` default; usage text)
- Modify: `README.md` (commands table)
- Test: `tests/test_addonkit.gd`, `tests/test_cli.gd`

**Interfaces:**
- Produces: `add(name: String, source: String, range_str: String, adopt: bool) -> Dictionary`, where `range_str == ""` means: list versions, take the highest non-prerelease (`Resolver.highest(available, [Semver.parse_range("*")])`), write `"^" + Semver.to_str(v)` as the manifest `version`, then install. No stable version → fail `"<name>: no released version found in <source>; pass a range explicitly."`, manifest untouched.

- [ ] **Step 1: Write the failing tests** — in `test_addonkit.gd`, `test_add_without_range_uses_latest`: world tags dialogue 1.0.0 and 1.1.0; `add("dialogue", SRC, "", false)` → ok; manifest `version == "^1.1.0"`; `addons/dialogue/version.txt == "1.1.0"`. `test_add_without_range_no_release`: only a prerelease tag → not ok, error contains `"no released version"`, `addonkit.cfg` does not exist. In `test_cli.gd`: `parse_args(["add","x","github:a/b"])` gives `positional == ["x","github:a/b",""]`.
- [ ] **Step 2: Run** `GODOT=… bash tests/run_all.sh` → the new checks FAIL.
- [ ] **Step 3: Implement** in `add`: when `range_str == ""`, resolve the range first via `_provider().versions(name, {"source": source})` (keep any existing `tag_prefix`/`path` from the previous manifest spec when the source matches), then continue with the found range. CLI appends `""` instead of `"*"`; usage says `[range] (default: ^latest)`.
- [ ] **Step 4: Run the suite** → PASS.
- [ ] **Step 5: Commit** `feat(core): add without a range locks to the latest release (#5)`

---

### Task 2: Editor hooks in the facade

**Files:**
- Modify: `addons/addonkit/core/addonkit.gd` (`_apply`, header comment)
- Test: `tests/test_addonkit.gd`

**Interfaces:**
- Produces on the facade:
  - `var manage_plugins := true` — when false, `_apply` never calls `Installer.update_plugin_list` (no `ProjectSettings` and no `project.godot` change).
  - `var before_remove: Callable` — when valid, called as `before_remove.call(names: PackedStringArray)` once, synchronously, with every addon `_apply` is about to uninstall, before the first folder is deleted.
  - Every successful command result (`install`/`add`/`update`/`remove`) also carries `enable: PackedStringArray` (addons new to the lock whose folder did not exist before — the same rule as plan 1), `disable: PackedStringArray` (removed addons) and `updated: PackedStringArray` (addons already in the old lock whose files were swapped). These three keys are present (possibly empty) on every result of those commands, success or failure; `why`/`outdated` results don't need them.

- [ ] **Step 1: Write the failing tests** — `test_manage_plugins_off_leaves_project_alone`: `manage_plugins = false`, `add` dialogue → `project.godot` byte-identical and `ProjectSettings.get_setting("editor_plugins/enabled")` unchanged; result `enable == ["dialogue","event-bus"]` (sorted). `test_before_remove_called_before_delete`: callable records `names` and whether `addons/<n>` still existed at call time; after `remove("dialogue")` it was called once with `["dialogue","event-bus"]` and both folders existed then. `test_result_lists_updated`: install at 1.0.0, then `update("dialogue")` → `updated == ["dialogue"]`, `enable` empty.
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement** — compute the removal list before the uninstall loop and call `before_remove` there; build the three lists in `_apply`; add them to `_fail` results as empty arrays where not known yet.
- [ ] **Step 4: Run the suite** → PASS (existing plan-1 tests keep `manage_plugins = true` behaviour).
- [ ] **Step 5: Commit** `feat(core): editor hooks for plugin handling and changed-addon lists (#5)`

---

### Task 3: `status()` for the dependency table

**Files:**
- Modify: `addons/addonkit/core/addonkit.gd` (new `status()`)
- Test: `tests/test_addonkit.gd`

**Interfaces:**
- Produces: `status() -> Dictionary` — synchronous, no network: `{ok, error, rows: Array}`; each row `{name: String, range: String, source: String, locked: String, requested_by: PackedStringArray, state: String}`, sorted by name, over the union of manifest and lock names.
  - `range`: the manifest `version` for manifest names, `""` for transitive ones.
  - `locked`: lock `version` or `""`.
  - `requested_by`: lock `requested_by` minus `"<root>"`.
  - `state`, first match wins (drift lines from `LockPlan.drift` are `"<name> (<reason>)"`): `"unused"` (lock-only name with a drift line: nothing reaches it), `"needs install"` (manifest name with a drift line), `"missing"` (locked but `addons/<name>` folder absent), `"installed"`.
  - Corrupt cfg/lock → `{ok: false, error: <the _load error>, rows: []}`. No `addonkit.cfg` and no lock → `{ok: true, rows: []}`.

- [ ] **Step 1: Write the failing tests** — `test_status_empty_project`, `test_status_after_install` (dialogue `range "^1.0.0"`, `state "installed"`; event-bus `range ""`, `requested_by ["dialogue"]`), `test_status_missing_folder` (delete `addons/event-bus` → `"missing"`), `test_status_manifest_only` (cfg entry, no lock → `"needs install"`, `locked ""`), `test_status_corrupt_lock` (`ok == false`, error mentions `addonkit.lock`).
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement `status()`** using `_load()` and `LockPlan.drift`.
- [ ] **Step 4: Run the suite** → PASS.
- [ ] **Step 5: Commit** `feat(core): status rows for the editor dock (#5)`

---

### Task 4: Dock controller

**Files:**
- Create: `addons/addonkit/dock/dock_controller.gd` (extends `RefCounted`)
- Create: `tests/fake_bridge.gd`
- Test: `tests/test_dock_controller.gd`

**Interfaces:**
- Consumes: facade `install/add/update/remove/why/outdated/status`, `manage_plugins`, `before_remove`, result keys `enable/disable/updated` (Tasks 1-3).
- Bridge contract (duck-typed; real one in Task 6, fake here): `get_token() -> String`, `scan() -> void` (may be awaited), `is_plugin_enabled(name: String) -> bool`, `set_plugin_enabled(name: String, on: bool) -> void`, `restart_editor() -> void`.
- Produces:
  - `func _init(bridge, make_kit: Callable)` — `make_kit.call(token: String)` returns a facade instance; the controller sets `kit.manage_plugins = false` and `kit.before_remove` (disables each enabled one through the bridge) on every kit it makes.
  - `signal busy_changed(busy: bool)`, `signal log_line(text: String, is_error: bool)`, `signal rows_changed(rows: Array)`, `signal restart_suggested(names: PackedStringArray)`
  - `var busy := false`
  - `func refresh() -> void` — `status()` → `rows_changed(rows)`; on error `log_line(error, true)` and `rows_changed([])`.
  - `func run(cmd: String, args: Array = []) -> Dictionary` — cmd ∈ `install` (args `[frozen: bool]` optional), `add` (`[name, source, range, adopt]`), `update` (`[name]` or `[]`), `remove` (`[name]`), `why` (`[name]`), `outdated` (`[]`). While `busy`, returns `{ok: false, error: "busy"}` immediately and logs nothing. Otherwise sets busy (emits), takes the token via `pick_token(bridge.get_token(), OS.get_environment("GITHUB_TOKEN"))`, runs the command on a fresh kit, logs each message (`is_error = false`) and the error (`true`), then for install/add/update/remove: `await bridge.scan()`, `set_plugin_enabled(n, true)` for each `enable`, and when any name in `updated` is enabled → `restart_suggested(those names)`. Finally `refresh()`, clears busy (emits), returns the result.
  - `static func pick_token(setting: String, env: String) -> String` — `setting.strip_edges()` if not empty, else `env.strip_edges()`.
  - `rows_changed` never includes a row named `"addonkit"` (filter `status()` rows).
  - Refuses `add`/`update`/`remove` with name `"addonkit"`: result `{ok: false, error: "addonkit cannot manage itself from the dock; update it from the Asset Store or with the CLI."}`, logged as error, nothing run.

- [ ] **Step 1: Write `tests/fake_bridge.gd`** — records `scans: int`, `enabled: Dictionary` (name → bool, start state settable), `calls: Array` of `[method, args]` in order, `restarts: int`, `token: String`.
- [ ] **Step 2: Write the failing tests** (reuse the fake GitHub world from `test_addonkit.gd`; copy its helpers into a shared `tests/kit_world.gd` if that keeps both files short): `test_add_enables_new_plugins_through_bridge` (after `run("add", ["dialogue", SRC, "^1.0.0", false])`: `scans == 1`, bridge enabled dialogue and event-bus, `project.godot` untouched), `test_remove_disables_plugins_first` (both enabled; `run("remove", ["dialogue"])` → bridge saw `set_plugin_enabled(dialogue,false)` while `addons/dialogue` still existed), `test_update_of_enabled_plugin_suggests_restart` (signal fires with `["dialogue"]`; `restarts == 0`), `test_update_of_disabled_plugin_no_restart`, `test_busy_refuses_second_command` (start `run("install")` without awaiting, call `run("install")` again → `error == "busy"`), `test_refuses_addonkit_itself`, `test_pick_token` (`(" t ", "e") -> "t"`, `("", " e ") -> "e"`, `("", "") -> ""`), `test_error_is_logged` (corrupt lock → a `log_line` with `is_error == true` and `rows_changed([])`).
- [ ] **Step 3: Run** `… -s res://tests/test_dock_controller.gd` → FAIL.
- [ ] **Step 4: Implement `dock_controller.gd`.**
- [ ] **Step 5: Run the suite** → PASS.
- [ ] **Step 6: Commit** `feat(dock): controller that runs commands and drives the editor bridge (#5)`

---

### Task 5: Dock view

**Files:**
- Create: `addons/addonkit/dock/addons_dock.gd` (`@tool`, extends `VBoxContainer`, built in code)
- Test: `tests/test_dock_view.gd`

**Interfaces:**
- Consumes: controller (Task 4) and its signals.
- Produces:
  - `func setup(controller) -> void` — connects signals, calls `controller.refresh()`.
  - `name = "Addons"` (the dock tab title).
  - Child nodes reachable by these names (tests use `find_child(<name>, true, false)`): toolbar buttons `InstallButton`, `UpdateAllButton`, `OutdatedButton`, `AddButton`, `RefreshButton`; row buttons `UpdateButton`, `RemoveButton`, `WhyButton` (disabled until a row is selected); `Table` (`Tree`, 4 columns: Name, Range, Locked, Status; column titles exactly those); `Log` (`RichTextLabel`, errors in the editor's error color, messages plain); `EmptyHint` (`Label`, visible when there are no rows and no error: "No addons yet. Use Add to install one from GitHub."); `AddDialog` (`ConfirmationDialog` with `LineEdit`s `NameEdit`, `SourceEdit` (placeholder `github:owner/repo`), `RangeEdit` (placeholder `latest`, empty = latest), `CheckBox` `AdoptCheck`); `RemoveDialog` (`ConfirmationDialog`, text `"Remove <name>? Its folder res://addons/<name> and any dependencies nothing else needs will be deleted."`); `WhyDialog` (`AcceptDialog` holding a `Tree` named `WhyTree`); `RestartBar` (`HBoxContainer`, hidden until `restart_suggested`; label `"Restart the editor to load the new version of: <names>"` and a `RestartButton` that calls `bridge.restart_editor()` via the controller — add `func restart_editor()` to the controller for this).
  - Transitive rows show Range as `"via " + ", ".join(requested_by)`.
  - `static func build_why_tree(tree: Tree, paths: PackedStringArray) -> void` — each path `"<root> -> a -> b"` becomes a branch under a hidden root, sharing common prefixes (two paths `<root> -> a -> c` and `<root> -> b -> c` give top items `a` and `b`, each with child `c`).
  - Every action button is disabled while `busy_changed(true)`.

- [ ] **Step 1: Write the failing tests** — add the dock to the SceneTree root with a controller built on the fake bridge + fake world: `test_table_rows_after_install` (2 rows, column texts), `test_empty_project_shows_hint`, `test_buttons_disabled_while_busy`, `test_add_dialog_runs_add` (fill the edits, `AddDialog.confirmed.emit()`, await → table has dialogue), `test_remove_needs_confirmation` (`RemoveButton.pressed.emit()` → nothing removed until `RemoveDialog.confirmed.emit()`), `test_build_why_tree` (the two-path example above), `test_table_omits_addonkit` (a lock with an `addonkit` entry shows no such row), `test_restart_bar_shows_on_signal`, `test_error_goes_to_log` (corrupt lock → `Log.get_parsed_text()` contains the error).
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement `addons_dock.gd`.** Use `EditorInterface`-free theme lookups only (`get_theme_color("error_color", "Editor")` falls back to `Color.RED` when the theme item is missing, so it works headless).
- [ ] **Step 4: Run the suite** → PASS.
- [ ] **Step 5: Commit** `feat(dock): Addons dock with table, dialogs, log and why tree (#5)`

---

### Task 6: Editor wiring, token setting, smoke test, docs

**Files:**
- Create: `addons/addonkit/dock/editor_bridge.gd` (extends `RefCounted`, implements the bridge contract on `EditorInterface`)
- Modify: `addons/addonkit/plugin.gd`
- Create: `tests/editor_smoke.sh`
- Modify: `.github/workflows/tests.yml`, `README.md`

**Interfaces:**
- Consumes: Tasks 4-5.
- `editor_bridge.gd`: `get_token()` reads `EditorInterface.get_editor_settings().get_setting("addonkit/github_token")` (`""` when unset); `scan()` calls `EditorInterface.get_resource_filesystem().scan()` and awaits its `filesystem_changed` signal, but never longer than 30 s (use a `SceneTreeTimer` race); `is_plugin_enabled` / `set_plugin_enabled` / `restart_editor(true)` map to `EditorInterface`.
- `plugin.gd` `_enter_tree`: register `addonkit/github_token` if missing (`set_setting(key, "")`, `set_initial_value(key, "", false)`, `add_property_info({"name": key, "type": TYPE_STRING, "hint": PROPERTY_HINT_PASSWORD})`); build the dock, `setup(controller)` with `make_kit = func(token): return Addonkit.new(HttpFetcher.new(dock, token), "res://")`; `add_control_to_dock(DOCK_SLOT_RIGHT_UL, dock)`; `print("addonkit: dock ready")`. `_exit_tree`: `remove_control_from_docks(dock)`, `dock.queue_free()`. The setting is left in EditorSettings on exit.

- [ ] **Step 1: Write `tests/editor_smoke.sh`** — copies `addons/addonkit` into a temp project whose `project.godot` has `config/features=PackedStringArray("4.3")` and `[editor_plugins] enabled=PackedStringArray("res://addons/addonkit/plugin.cfg")`, runs `"$GODOT" --headless --editor --path <tmp> --quit-after 300`, and fails unless the output contains `addonkit: dock ready` and contains none of `SCRIPT ERROR`, `Parse Error`, `Failed to load script`.
- [ ] **Step 2: Run it** → FAIL (no dock yet).
- [ ] **Step 3: Implement** `editor_bridge.gd` and `plugin.gd`.
- [ ] **Step 4: Run** `GODOT=… bash tests/editor_smoke.sh` → PASS on the local Godot; the full suite still passes.
- [ ] **Step 5: CI** — add a step `Editor smoke` running `bash tests/editor_smoke.sh` after the tests, on both matrix versions.
- [ ] **Step 6: README** — an "Editor dock" section (what each button does, the restart bar, that `add` without a range means latest) and the token section rewritten: Editor Settings → `addonkit/github_token` (stored in the editor's settings, outside the project), `GITHUB_TOKEN` for the CLI and as the dock's fallback; still only sent to `https://api.github.com/`.
- [ ] **Step 7: Manual check in the real editor** (recorded in the PR): open a scratch project with the addon enabled, add `ss-gameforge-dialogue` from `github:slice-soft/ss-gameforge-godot` with an empty range, confirm the table, plugins enabled under Project Settings > Plugins, Why tree, Remove.
- [ ] **Step 8: Commit** `feat(dock): wire the dock into the editor with the GitHub token setting (#5)` and `ci: start the editor headless with the plugin enabled (#5)`.

---

### Task 7: addonkit self-update, independent of the lock

addonkit never appears in its own table and is never in `addonkit.cfg`/`addonkit.lock` through the dock. It updates itself from its own GitHub releases instead.

**Files:**
- Create: `addons/addonkit/dock/self_update.gd` (extends `RefCounted`, UI-free; no `EditorInterface`)
- Modify: `addons/addonkit/dock/dock_controller.gd`, `addons/addonkit/dock/addons_dock.gd`
- Test: `tests/test_self_update.gd`, `tests/test_dock_view.gd`

**Interfaces:**
- Consumes: `SourceGithub` (`list_versions("addonkit", {"source": "github:slice-soft/ss-godot-addonkit"})` — its default prefixes `addonkit-v`, `v`, bare cover release-please tags), `Installer`, `Semver`, `Resolver.highest`.
- Produces in `self_update.gd`:
  - `const SOURCE := "github:slice-soft/ss-godot-addonkit"`
  - `func _init(fetcher, addons_root: String = "res://addons", staging_root: String = "user://addonkit/staging")`
  - `static func installed_version(addons_root: String) -> String` — `version` from `<addons_root>/addonkit/plugin.cfg` `[plugin]`, `""` when unreadable.
  - `func check() -> Dictionary` — `{ok, error, current: String, latest: String, newer: bool}`; `latest` = highest non-prerelease tag; `newer` only when both parse and latest > current.
  - `func apply(version: String) -> Dictionary` — `{ok, error}`: download that tag's archive (`download_url`), `Installer.install_one("addonkit", url, "", "", true, {})` (staging + swap, adopt because the folder is ours), never touches `addonkit.cfg`, `addonkit.lock` or `project.godot`.
- Controller: `func check_self_update() -> Dictionary` and `func apply_self_update(version: String) -> Dictionary` (busy-guarded like `run`; on success `restart_suggested(["addonkit"])`).
- View: a footer `SelfUpdateBar` (`HBoxContainer`) with `VersionLabel` (`"addonkit <current>"`), `CheckSelfButton` ("Check for addonkit updates"; no automatic network call on startup), and `SelfUpdateButton` (hidden until `check` finds a newer one; text `"Update addonkit to <latest>"`; asks in a `ConfirmationDialog` named `SelfUpdateDialog` before `apply`).

- [ ] **Step 1: Write the failing tests** with the fake fetcher serving tags of `slice-soft/ss-godot-addonkit` and a release zip containing `addons/addonkit/plugin.cfg` with the new version: `test_check_newer`, `test_check_up_to_date` (`newer == false`), `test_check_network_error` (`ok == false`, readable error), `test_apply_swaps_folder` (plugin.cfg version changes; a sibling `addonkit.cfg`/`addonkit.lock` stay byte-identical), `test_apply_bad_zip_keeps_old` (zip without plugin.cfg → `ok == false`, old files intact); in `test_dock_view.gd`: `test_self_update_button_flow` (check → button visible with the version → confirm → restart bar shows `addonkit`).
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement** `self_update.gd`, controller methods, footer.
- [ ] **Step 4: Run the suite** → PASS.
- [ ] **Step 5: README** — "Updating addonkit" paragraph: the footer button, or replace the folder by hand / from the Asset Store.
- [ ] **Step 6: Commit** `feat(dock): self-update addonkit from its own releases (#5)`
