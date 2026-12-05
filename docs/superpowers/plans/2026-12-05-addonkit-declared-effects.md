# addonkit declared effects Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `install`/`add`/`update`/`remove` (CLI and dock) register declared autoloads and copy declared extra paths, track what each package owns in the lock, and reject collisions before any write (#19, #20, #21).

**Architecture:** Metadata parsing, merging and the preflight/plan live in a new pure module `core/effects.gd`; detection (suggestions only) in `core/detect.gd`; `project.godot` text edits in `core/project_text.gd`. `addonkit.gd` builds the plan in phase 1 and applies it in phase 2 with a real restore on failure. The dock applies autoload changes through the editor bridge and restores the plan after plugin code runs.

**Tech Stack:** GDScript, Godot 4.3+ (CI also runs 4.7.2). Tests: headless `extends "res://tests/suite.gd"` files run by `tests/run_all.sh`.

**Spec:** `docs/superpowers/specs/2026-12-05-addonkit-declared-effects-design.md`

## Global Constraints

- Pure GDScript; Godot 4.3 minimum; newer APIs only behind runtime feature detection.
- Never execute third-party code (no `load()`/`instantiate()` of addon scripts, no `Expression`) to discover effects.
- `project.godot` is edited as text, only the lines addonkit owns; never `ProjectSettings.save()` in the core. Autoload edits never touch `ProjectSettings` in memory (only the file text); the plugin list keeps its current in-memory update.
- Detected metadata is never applied; it only produces messages.
- Autoload values are always written as `"*" + path`.
- Consumer (`addonkit.cfg`) metadata wins over author (`plugin.cfg`) metadata **per key** (`autoloads`, `extra_paths`): a consumer key replaces the author key entirely; `{}` disables it. Consumer metadata only on manifest (direct) entries.
- Extra path modes: exactly `"managed"` and `"seed"`.
- Lock entry keys added: `autoloads` (Dictionary name → path without `*`), `files` (Array of managed rel paths), `declared` (Dictionary with optional `autoloads`/`extra_paths`, raw from the author's `plugin.cfg`). All optional; absent = empty.
- Every command result keeps `{ok, messages, error, enable, disable, updated}` and adds `autoloads_plan: {set: Dictionary name→path, remove: PackedStringArray}`.
- Commits: conventional, `feat:` (also for #19). Branch `feature/19-declared-effects` off `origin/release`; PR into `release` titled `feat: declared autoloads and extra paths (#19)`, body says it closes #19, #20, #21 (close by hand after merge; keywords don't fire into `release`). Never merge; the user reviews.
- Run one test file: `godot --headless --path . -s res://tests/<file>.gd` → last line `RESULT: PASS (0 failures)` and no `SCRIPT ERROR`/`Parse Error`. Full suite: `bash tests/run_all.sh && bash tests/editor_smoke.sh`.

## Review Focus

1. `project.godot` with CRLF line endings, `;` comments inside `[autoload]`, and user autoloads without `*` (plain nodes): every non-owned line survives byte for byte. Test in Task 3.
2. A declared extra path missing from the archive (e.g. a release-asset zip that only carries `addons/x/`): rejected in preflight with the path named, not silently skipped. Test in Task 7.
3. A lock written by 0.1.0 (no `autoloads`/`files`/`declared`) whose project already has the plugin's autoload (dock install): upgrading adopts it instead of reporting a conflict. Test in Task 7.
4. Leftover `.new`/`.old` staging folders from an interrupted run: the next run cleans them and succeeds. Test in Task 8.
5. A consumer autoload path that points into a *seed* path or outside the package: rejected (must be inside the addon folder or a managed path). Test in Task 6.

---

### Task 1: Branch, manifest and lock keys (`config_io.gd`)

**Files:**
- Modify: `addons/addonkit/core/config_io.gd`
- Test: `tests/test_config_io.gd`

**Interfaces:**
- Produces: `read_deps` entries carry `autoloads` (Dictionary, only when the manifest has the key) and `extra_paths` (Dictionary, only when present); presence is meaningful (key absent ≠ `{}`).
- Produces: `write_manifest_entry(path, name, spec)` writes `autoloads`/`extra_paths` from `spec` when present (as Dictionaries, not `str()`).
- Produces: `read_lock` entries carry `autoloads: Dictionary`, `files: Array`, `declared: Dictionary` (defaults `{}`, `[]`, `{}`); `write_lock` writes each only when non-empty.

- [ ] **Step 1:** `git fetch origin && git switch -c feature/19-declared-effects origin/release`; add the spec and this plan; commit `docs: declared effects design and plan (#19)`.
- [ ] **Step 2: Failing tests** in `tests/test_config_io.gd`:
  - `test_manifest_effect_keys`: manifest text with `savekit={"source": "github:x/savekit", "autoloads": {"SaveManager": "res://addons/savekit/m.gd"}, "extra_paths": {"ggs/x": "seed"}}` and `plain={"source": "github:x/plain"}` → `deps.savekit.autoloads == {"SaveManager": "res://addons/savekit/m.gd"}`, `deps.savekit.extra_paths == {"ggs/x": "seed"}`, `not deps.plain.has("autoloads")`, `not deps.plain.has("extra_paths")`.
  - `test_manifest_effect_key_types`: `"autoloads": "x"` → `ok == false`, error contains `"autoloads" must be a dictionary`; same for `extra_paths`.
  - `test_manifest_empty_autoloads_kept`: `"autoloads": {}` → `deps.savekit.autoloads == {}` (present, empty).
  - `test_write_manifest_entry_keeps_effects`: write a spec with both keys, read back equal.
  - `test_lock_effect_keys_roundtrip`: `write_lock` with `autoloads={"GGS": "res://addons/ggs/core/global_manager/global_manager.tscn"}`, `files=["ggs/components"]`, `declared={"autoloads": {"GGS": "core/global_manager/global_manager.tscn"}}` → `read_lock` returns them equal.
  - `test_lock_without_effect_keys`: a 0.1.0 lock text → entries have `autoloads == {}`, `files == []`, `declared == {}`; `write_lock` of such an entry writes no `autoloads=`/`files=`/`declared=` line.
- [ ] **Step 3:** Run `godot --headless --path . -s res://tests/test_config_io.gd` → new tests FAIL.
- [ ] **Step 4:** Implement in `config_io.gd`. Type checks only here (Dictionary/Array); value rules live in `effects.gd` (Task 2).
- [ ] **Step 5:** Run → PASS; `bash tests/run_all.sh` all PASS.
- [ ] **Step 6:** Commit `feat(config): manifest and lock keys for declared effects (#19)`.

### Task 2: Metadata parsing, validation and merge (`effects.gd`, part 1)

**Files:**
- Create: `addons/addonkit/core/effects.gd`
- Test: `tests/test_effects.gd`

**Interfaces:**
- Produces (all `static`):
  - `parse_author(plugin_cfg_text: String) -> Dictionary` → `{ok, error, declared: Dictionary}`; `declared` has `autoloads` and/or `extra_paths` only when the sections `[autoloads]` / `[extra_paths]` exist; values as strings.
  - `path_error(rel: String) -> String`: `""` when safe, else the reason. Rejects: empty, absolute (`/…`, `res://`), `\`, drive letter (`x:`), empty/`.`/`..` segments, first segment in `["addons", ".godot", ".import", ".git"]`, exact `project.godot`, `addonkit.cfg`, `addonkit.lock`, `export_presets.cfg`, `.gitignore`.
  - `merge(name: String, consumer: Dictionary, declared: Dictionary) -> Dictionary` → `{ok, error, autoloads: Dictionary name→"res://…", extra_paths: Dictionary rel→mode}`. Per key: consumer key present → it; else author key. Validates: name `is_valid_identifier()`, not `ClassDB.class_exists(name)`, not `Engine.has_singleton(name)`; path ext in `["gd", "tscn", "scn"]`; author relative path → `"res://addons/<name>/" + p`; consumer paths must start with `res://`; extra path rel passes `path_error`; mode in `["managed", "seed"]`. Errors start with `"<name>: "` and name the key and value.
  - `owns_path(name: String, managed: Array, res_path: String) -> bool`: true when `res_path` is under `res://addons/<name>/` or under `res://<m>` (equal or `<m>/…`) for a managed `m`.

- [ ] **Step 1: Failing tests** in new `tests/test_effects.gd`:
  - `test_parse_author_sections`: `[plugin]…\n[autoloads]\nSaveManager="save_manager.gd"\n[extra_paths]\nggs/components="managed"` → `declared == {"autoloads": {"SaveManager": "save_manager.gd"}, "extra_paths": {"ggs/components": "managed"}}`; text without sections → `declared == {}`.
  - `test_path_error_rules`: each of `""`, `"/etc"`, `"res://x"`, `"a\\b"`, `"c:/x"`, `"a//b"`, `"a/./b"`, `"../x"`, `"addons/x"`, `".godot/x"`, `".git"`, `"project.godot"`, `"addonkit.lock"`, `".gitignore"` → non-empty; `"ggs/components"`, `"ggs/plugin_settings.tres"` → `""`.
  - `test_merge_priority`: consumer `{autoloads: {"A": "res://addons/p/a.gd"}}`, declared `{autoloads: {"B": "b.gd"}, extra_paths: {"p/x": "managed"}}` → autoloads `{"A": …}` only, extra_paths `{"p/x": "managed"}`; consumer `{autoloads: {}}` → autoloads `{}`.
  - `test_merge_relative_author_path`: declared `{autoloads: {"GGS": "core/m.tscn"}}`, name `ggs` → `{"GGS": "res://addons/ggs/core/m.tscn"}`.
  - `test_merge_rejects`: name `"2bad"`, name `"Node"` (class), path `"res://x.png"`, consumer relative path `"m.gd"`, mode `"copy"`, extra path `"../x"` → `ok == false`, error starts with `"p: "`.
  - `test_owns_path`: `owns_path("ggs", ["ggs/scripts"], "res://ggs/scripts/a.gd")` true; `"res://ggs/game_settings/a.tres"` false; `"res://addons/ggs/x.gd"` true; `"res://addons/ggsx/x.gd"` false.
- [ ] **Step 2:** Run `godot --headless --path . -s res://tests/test_effects.gd` → FAIL (file missing).
- [ ] **Step 3:** Implement in `effects.gd` (`extends RefCounted`, static only, `preload` style like the other core files).
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `feat(effects): parse, validate and merge declared effects (#19)`.

### Task 3: `project.godot` text edits (`project_text.gd`)

**Files:**
- Create: `addons/addonkit/core/project_text.gd`
- Modify: `addons/addonkit/core/installer.gd:190-358` (move `_splice_enabled`, `_strip_comment`, `_complete_value`, `_only_enabled_changed`, `_edit_list` into `project_text.gd`; `update_plugin_list` keeps its signature and behaviour and calls `ProjectText.splice_plugins`)
- Test: `tests/test_project_text.gd` (new); `tests/test_installer.gd` stays green unchanged.

**Interfaces:**
- Produces (static):
  - `splice_plugins(text: String, enable: PackedStringArray, disable: PackedStringArray, addons_root: String) -> Dictionary` → `{ok, text, changed: bool, error}` (the file part of today's `update_plugin_list`, same safety check).
  - `read_autoloads(text: String) -> Dictionary` → `{ok, error, entries: Array}` of `[name, value]` in file order (value as written, e.g. `"*res://a.gd"`).
  - `splice_autoloads(text: String, want: Array, owned_before: PackedStringArray) -> Dictionary` → `{ok, text, changed, error}`. `want`: Array of `{name, path}` in final order. Removes the lines of every name in `owned_before` or in `want`, then writes the `want` lines `Name="*path"` as one block right after the last remaining line of `[autoload]` (creating `[autoload]` at the end of the file when absent; dropping nothing else). Refuses (`ok=false`, nothing changed) when a touched line's value spans lines. Verifies: every untouched line byte-identical, result parses, `autoload/<name>` values equal `want`, removed names gone. Keeps the file's line ending.

- [ ] **Step 1: Failing tests** in `tests/test_project_text.gd`:
  - `test_read_autoloads_order`: `[autoload]\nB="*res://b.gd"\n; c\nA="res://a.tscn"` → entries `[["B", "*res://b.gd"], ["A", "res://a.tscn"]]`.
  - `test_splice_autoloads_appends_after_user_lines`: user `U="*res://u.gd"`; want `[{X, res://addons/p/x.gd}]` → `[autoload]` lines in order `U`, `X="*res://addons/p/x.gd"`.
  - `test_splice_autoloads_reorders_only_owned`: lines `X`, `U`, `Y` with owned_before `["X", "Y"]`, want `[Y, X]` → order `U`, `Y`, `X`.
  - `test_splice_autoloads_removes_owned`: owned_before `["X"]`, want `[]` → `X` gone, `U` byte-identical, header kept.
  - `test_splice_autoloads_creates_section`: no `[autoload]` → appended section with the want lines; text before is a prefix of the result.
  - `test_splice_autoloads_crlf_and_comments` (Review Focus 1): CRLF file with `; note` inside `[autoload]` and `N="res://n.tscn"` (no `*`) → comment and `N` line byte-identical, CRLF kept on new lines.
  - `test_splice_autoloads_noop`: want equals current owned lines in order → `changed == false`, `text == input`.
  - `test_splice_plugins_same_as_before`: one case each of replace/insert/append matching today's `test_installer` expectations.
- [ ] **Step 2:** Run → FAIL.
- [ ] **Step 3:** Implement `project_text.gd`; refactor `installer.gd` to use it.
- [ ] **Step 4:** Run `test_project_text.gd` and `test_installer.gd` → PASS.
- [ ] **Step 5:** Commit `feat(project): text edits for [autoload] (#19)`.

### Task 4: Archive helpers (`archive.gd`)

**Files:**
- Modify: `addons/addonkit/core/archive.gd`
- Test: `tests/test_archive.gd`

**Interfaces:**
- Produces (static):
  - `root_of(zip_path: String) -> String`: the single top folder with trailing `/` (as `_top_folder`), or `""`; `""` too when the zip does not open.
  - `read_text(zip_path: String, entry: String) -> String`: UTF-8 text of one entry, `""` when missing.
  - `list(zip_path: String) -> PackedStringArray`: entries without macOS metadata (public wrapper of `_entries`).
  - `extract_paths(zip_path: String, root: String, rels: PackedStringArray, dest_dir: String) -> Dictionary` → `{ok, error, missing: PackedStringArray}`: for each rel, extracts entry `root + rel` (file) or every entry under `root + rel + "/"` (folder) to `dest_dir/rel…`; unsafe entries refused as in `extract`; a rel with no entries goes to `missing` and makes `ok=false` with error `"<rel>: not found in the archive"`.
  - `find_uid(zip_path: String, root: String, uid: String) -> String`: rel path (from `root`) of the file whose `<file>.uid` entry text (stripped) equals `uid`, else of a `.tscn`/`.tres` whose first line contains `uid="<uid>"`; `""` when none.

- [ ] **Step 1: Failing tests** in `tests/test_archive.gd` using `ZipBuilder`: a GitHub-style zip `ggs-3.3.0/addons/ggs/plugin.cfg`, `ggs-3.3.0/addons/ggs/core/global_manager/global_manager.tscn` (first line `[gd_scene format=3 uid="uid://esw7j7or7gpd"]`), `ggs-3.3.0/ggs/scripts/a.gd`, `ggs-3.3.0/ggs/plugin_settings.tres`:
  - `test_root_of`: `"ggs-3.3.0/"`; flat zip → `""`.
  - `test_read_text`: plugin.cfg text; missing → `""`.
  - `test_extract_paths`: rels `["ggs/scripts", "ggs/plugin_settings.tres"]` → files at `dest/ggs/scripts/a.gd`, `dest/ggs/plugin_settings.tres`; rel `"ggs/nope"` → `ok == false`, `missing == ["ggs/nope"]`.
  - `test_find_uid`: `"uid://esw7j7or7gpd"` → `"addons/ggs/core/global_manager/global_manager.tscn"`; also via a `x.gd.uid` sidecar entry → `"…/x.gd"`; unknown → `""`.
- [ ] **Step 2:** Run → FAIL. **Step 3:** Implement. **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `feat(archive): read, list and extract extra paths (#21)`.

### Task 5: Detection (`detect.gd`)

**Files:**
- Create: `addons/addonkit/core/detect.gd`
- Test: `tests/test_detect.gd`

**Interfaces:**
- Consumes: `Archive.read_text`, `Archive.list`, `Archive.find_uid`, `Archive.root_of` (Task 4).
- Produces (static):
  - `autoloads(script_text: String, resolve_uid: Callable) -> Array` of `{name: String, path: String}` (`path` `""` when unresolved). Finds `add_autoload_singleton(<a>, <b>)` in any method. An argument resolves when it is a string literal or the name of a `const` in the same text assigned a string literal. `<b>` may be wrapped in `ResourceUID.get_id_path(ResourceUID.text_to_id(<x>))` or be a variable assigned that expression in the same function; a `uid://…` value resolves through `resolve_uid.call(uid) -> String` (`"res://…"` or `""`). Calls whose name does not resolve are skipped.
  - `extra_paths(top_entries: PackedStringArray, addon_texts: PackedStringArray, addon_folder: String) -> PackedStringArray`: top-level entry names (first segment, rel to root) other than `addons`, `addon_folder`, `.github`, `docs`, `tests`, `test`, `project.godot`, and names starting with `README`, `LICENSE`, `CHANGELOG`, `icon.svg`, `.`; kept only when some text contains `"res://<entry>/"` or `"res://<entry>\""`. Sorted.
  - `scan(zip_path: String, prefix: String, plugin_cfg_text: String, name: String) -> Dictionary` → `{autoloads: Array, extra_paths: PackedStringArray}` (reads the `script=` file, the addon's `.gd/.tscn/.tres` texts, wires `find_uid`).
  - `messages(name: String, found: Dictionary, have_autoloads: bool, have_paths: bool) -> PackedStringArray`, exact copy:
    - autoload with path: `"%s: plugin.gd seems to register autoload %s -> %s.\n  addonkit did not register it. To do so, add to its entry in addonkit.cfg:\n  \"autoloads\": {\"%s\": \"%s\"}"`
    - autoload without path: `"%s: plugin.gd seems to register autoload %s, but its path could not be read.\n  addonkit did not register it. Add \"autoloads\": {\"%s\": \"res://...\"} to its entry in addonkit.cfg."`
    - paths: `"%s: the archive has %s outside addons/, and the addon refers to it.\n  addonkit did not copy it. To do so, add to its entry in addonkit.cfg:\n  \"extra_paths\": {%s}\n  Use \"seed\" instead of \"managed\" for anything you edit (e.g. settings)."` with each path as `"<p>": "managed"`.
    - nothing when the kind already has metadata.

- [ ] **Step 1: Failing tests** in `tests/test_detect.gd`:
  - `test_literal_call`: `add_autoload_singleton("SaveManager", "res://addons/savekit/m.gd")` → `[{name: "SaveManager", path: "res://addons/savekit/m.gd"}]`.
  - `test_ggs_style`: the GGS `plugin.gd` text (constants `_MANAGER_NAME := "GGS"`, `_MANAGER_UID := "uid://esw7j7or7gpd"`, `manager_path` from `ResourceUID.get_id_path(ResourceUID.text_to_id(_MANAGER_UID))`, call in `_enter_tree`) with a resolver returning `res://addons/ggs/core/global_manager/global_manager.tscn` → that `{name: "GGS", path: …}`; resolver returning `""` → path `""`.
  - `test_non_literal_skipped`: `add_autoload_singleton(name_var, "res://x.gd")` with `name_var` a function parameter → `[]`.
  - `test_extra_paths_referenced_only`: tops `["addons", "ggs", "demo", "README.md", "LICENSE"]`, texts containing `res://ggs/scripts/a.gd` → `["ggs"]`.
  - `test_messages_copy`: exact strings for each case; empty when `have_autoloads`/`have_paths`.
- [ ] **Step 2:** Run → FAIL. **Step 3:** Implement. **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `feat(detect): suggest autoloads and extra paths (#19)`.

### Task 6: Preflight and plan (`effects.gd`, part 2)

**Files:**
- Modify: `addons/addonkit/core/effects.gd`
- Test: `tests/test_effects.gd`

**Interfaces:**
- Consumes: `merge`, `owns_path` (Task 2).
- Produces: `static func plan(input: Dictionary) -> Dictionary`.
  - `input`: `{packages: {name: {autoloads: Dictionary, extra_paths: Dictionary, adopt: bool}}` (merged, validated; the **target** set), `order: Array` (names, dependencies first), `lock: Dictionary` (old lock entries), `project: Array` (`read_autoloads` entries), `exists: Callable` (`rel -> bool`, under the project root)}.
  - output: `{ok, conflicts: PackedStringArray, warnings: PackedStringArray, want: Array ({name, path} owned autoloads in final order), owned_before: PackedStringArray (all names owned in the old lock), set: Dictionary (name→path of `want`), remove: PackedStringArray (owned names not in `want`, still equal to what addonkit wrote), paths_swap: Array ({owner, rel}), paths_seed: Array ({owner, rel}), paths_remove: Array ({owner, rel}), owned: {name: {autoloads: Dictionary, files: Array}}}`.
  - Rules exactly as the spec's two tables (autoloads, extra paths), plus: takeover when the previous owner is not in `packages`; adoption of an unowned identical `"*"+path` entry only when `owns_path(P, managed_of_P, path)`; autoload path must satisfy `owns_path` (else conflict `"autoload <N>: <path> is not inside <P>'s files (its addon folder or a managed extra path)"`); an owned autoload whose current value differs from what the lock says addonkit wrote → not removed, warning `"autoload <N>: changed by hand; left as it is."`; seed path that exists → skipped; seed overlapping a managed path of another package → conflict. `want` order: `order`, then declaration order within a package.
  - Conflict copy: `"autoload %s: declared by %s (%s) and by %s (%s). Remove one of them, or set \"autoloads\": {} on one entry in addonkit.cfg if you register it yourself."` (two packages); `"autoload %s: already in project.godot as %s (user). Remove it from Project Settings > Autoload, or set \"autoloads\": {} on %s in addonkit.cfg."` (user entry); `"path %s: declared by %s and by %s."` (overlap); `"path %s: already exists and is not managed by addonkit. Move it away, or re-run `add %s` with --adopt."` (unowned).

- [ ] **Step 1: Failing tests** (one per table row and rule; builders for `input` in the test file):
  - autoloads: `test_plan_add_new`, `test_plan_keep_idempotent`, `test_plan_update_moved_path`, `test_plan_conflict_two_packages` (savekit/savestate `SaveManager` → `ok == false`, one conflict line naming both), `test_plan_conflict_other_owner_stays`, `test_plan_takeover_leaving_owner`, `test_plan_adopt_identical_unowned` (Review Focus 3: old lock without `autoloads`, project has `GGS="*res://addons/ggs/core/global_manager/global_manager.tscn"` → `owned.ggs.autoloads.has("GGS")`, nothing in `conflicts`), `test_plan_conflict_user_entry`, `test_plan_remove_dropped_owned`, `test_plan_hand_changed_left_with_warning`, `test_plan_order_deps_first`, `test_plan_path_outside_package` (Review Focus 5: consumer path into a seed path → conflict).
  - paths: `test_plan_path_create`, `test_plan_path_replace_owned`, `test_plan_path_overlap_two_packages` (`ggs` vs `ggs/scripts`), `test_plan_path_overlap_other_owner_stays`, `test_plan_path_takeover_leaving_owner`, `test_plan_path_unowned_conflict`, `test_plan_path_unowned_adopt`, `test_plan_seed_exists_skipped`, `test_plan_seed_overlaps_managed_conflict`, `test_plan_remove_leaving_package_paths`.
- [ ] **Step 2:** Run → FAIL. **Step 3:** Implement `plan`. **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `feat(effects): preflight conflicts and build the effects plan (#20)`.

### Task 7: Facade phase 1 — metadata, detection, preflight, frozen (`addonkit.gd`)

**Files:**
- Modify: `addons/addonkit/core/addonkit.gd`, `addons/addonkit/core/installer.gd` (`install_one` also returns `root` = `Archive.root_of` and `declared` = `Effects.parse_author(loc.plugin_cfg_text).declared`)
- Create: `tests/effects_world.gd` (fake world, see below)
- Test: `tests/test_addonkit_effects.gd` (new; keeps `test_addonkit.gd` focused)

**Interfaces:**
- Consumes: Tasks 1–6.
- Produces: `var manage_autoloads := true` on the facade; result key `autoloads_plan: {set, remove}` on every result (empty on failure); phase 1 returns `_fail` with all conflict lines joined by `"\n"` and the suffix `" Nothing was changed."`.
- `tests/effects_world.gd`: like `kit_world.gd`, repo `acme/fx` with codeload tags `savekit-v1.0.0` (autoload declared in `plugin.cfg` `[autoloads]`), `savestate-v1.0.0` (author `SaveManager` too), `ggs-v3.3.0` (GGS-like: `addons/ggs/` with the real GGS `plugin.gd` text, `global_manager.tscn` with `uid://esw7j7or7gpd`, top-level `ggs/components/c.gd`, `ggs/scripts/s.gd`, `ggs/game_settings/g.tres`, `ggs/plugin_settings.tres`, `demo/x.gd`), `ggs-v3.4.0` (changed `ggs/scripts/s.gd` and `ggs/game_settings/g.tres` contents), `plain-v1.0.0` (no metadata). `w.root` gets a `project.godot` (CRLF variant available); `ak.save_project_settings = true`.

- [ ] **Step 1: Failing tests** in `tests/test_addonkit_effects.gd`:
  - `test_conflict_rejects_and_changes_nothing`: manifest savekit + savestate → `ok == false`, error contains both names and `"Nothing was changed."`; `addonkit.cfg`, `addonkit.lock` (absent), `project.godot` byte-identical; no `addons/savekit`.
  - `test_add_conflicting_restores_manifest`: savekit installed, then `add savestate …` → `ok == false`, `addonkit.cfg` byte-identical to before.
  - `test_missing_extra_path_rejected` (Review Focus 2): consumer `extra_paths {"ggs/nope": "managed"}` → `ok == false`, error contains `ggs/nope`.
  - `test_detection_message_ggs`: ggs with no metadata → `ok`, messages contain the exact autoload suggestion with `GGS -> res://addons/ggs/core/global_manager/global_manager.tscn` and the paths suggestion listing `"ggs": "managed"`; not `demo`.
  - `test_no_detection_when_declared`: savekit (author metadata) → no `seems to register` message.
  - `test_unchanged_package_offline`: after a successful install, a second `install` with `f.routes` cleared and the cache emptied → `ok`, plan computed from lock `declared`.
  - `test_frozen_needs_effects_in_lock`: lock rewritten without `autoloads` for savekit → `install(true)` fails with `"addonkit.lock is out of date"`.
  - `test_adopt_0_1_0_dock_autoload` (Review Focus 3, facade level): lock without effect keys, project with the identical `GGS` line, consumer autoloads for ggs → `ok`, lock now owns `GGS`.
- [ ] **Step 2:** Run `godot --headless --path . -s res://tests/test_addonkit_effects.gd` → FAIL.
- [ ] **Step 3:** Implement in `_apply` phase 1: for every target package, the merged metadata (swapped: `declared` from the verified archive via `Archive.locate` + `parse_author`; unchanged: lock `declared`), `Detect.scan` for swapped packages without metadata, `Archive.extract_paths` dry check (rels exist) for swapped packages, `Effects.plan` against `ProjectText.read_autoloads(project.godot text)`; frozen: plan's `owned` must equal lock `autoloads`/`files` for every package. Dependency `order` from `requested_by` (a package after everything it requests; ties by name).
- [ ] **Step 4:** Run → PASS; `bash tests/run_all.sh` all PASS.
- [ ] **Step 5:** Commit `feat(core): preflight declared effects before installing (#19 #20 #21)`.

### Task 8: Facade phase 2 — apply with real restore

**Files:**
- Modify: `addons/addonkit/core/addonkit.gd` (replace `_roll_back_new`), `addons/addonkit/core/installer.gd`
- Test: `tests/test_addonkit_effects.gd`; update `tests/test_addonkit.gd:399`, `:549`, `:573` expectations to the new copy.

**Interfaces:**
- Produces in `installer.gd`: `install_one(…, keep_old: bool = false)` → when true, the previous folder stays at `staging/<name>.old` and the result has `old_dir`; `static func swap_in(new_abs: String, live_abs: String, old_abs: String) -> int` and `static func restore(live_abs: String, old_abs: String) -> int` used for addon folders and extra paths; `static func clean_staging(staging_root: String) -> void` removes leftover `*.new`/`*.old`/`*.zip` before phase 2.
- Restore copy (replaces "Kept from this run…"/"Removed again…"): `"%s Rolled back: the addons, extra paths, project.godot and addonkit.lock are as they were. Fix the problem and re-run `%s`."`; when a restore step itself fails: `"%s Could not restore %s; check it by hand before re-running `%s`."`

- [ ] **Step 1: Failing tests**:
  - `test_install_registers_autoload_cli`: savekit → `project.godot` has `SaveManager="*res://addons/savekit/save_manager.gd"` in `[autoload]`; lock `autoloads` has it; result `autoloads_plan.set` has it.
  - `test_reinstall_idempotent`: second `install` → `project.godot` bytes unchanged.
  - `test_ggs_managed_and_seed`: consumer metadata per spec example → `res://ggs/components`, `ggs/scripts`, `ggs/game_settings`, `ggs/plugin_settings.tres` exist; lock `files` lists only the managed ones.
  - `test_upgrade_keeps_seed_edits`: edit `ggs/game_settings/g.tres`, update to 3.4.0 → `ggs/scripts/s.gd` has the 3.4.0 content, `g.tres` keeps the edit.
  - `test_remove_ggs`: managed paths and the `GGS` autoload removed, seed paths still there, user autoload line untouched.
  - `test_remove_hand_changed_autoload_warns`: change `SaveManager` value by hand, `remove savekit` → line kept, message contains `"changed by hand"`.
  - `test_replace_savekit_with_savestate`: manifest swaps savekit for savestate in one `install` → `SaveManager` points at savestate's path, no conflict.
  - `test_failure_restores_everything`: make the `project.godot` write fail (read-only file) during an `update` of ggs → `ok == false`, error contains `"Rolled back"`, `addons/ggs/version.txt` and `ggs/scripts/s.gd` have the old contents, lock unchanged.
  - `test_leftover_staging_cleaned` (Review Focus 4): create `staging/ggs.old/` and `staging/ggs.new/` before `install` → `ok`.
  - `test_manage_autoloads_false_writes_nothing`: `ak.manage_autoloads = false` → `project.godot` unchanged, `autoloads_plan.set` has `SaveManager`.
- [ ] **Step 2:** Run → FAIL.
- [ ] **Step 3:** Implement phase 2 order from the spec (step 0 remove leaving effects → 1 swap folders and managed paths, all with `keep_old` → 2 seeds → 3 one `project.godot` write: `ProjectText.splice_plugins` (when `manage_plugins`) then `splice_autoloads(text, plan.want, plan.owned_before)` (when `manage_autoloads`), written once if changed and `save_project_settings` → 4 lock with `autoloads`/`files`/`declared` → delete `.old` copies → 5 orphans' folders). Keep the in-memory plugin-list update of `Installer.update_plugin_list`.
- [ ] **Step 4:** Run → PASS; `bash tests/run_all.sh` all PASS.
- [ ] **Step 5:** Commit `feat(core): apply autoloads and extra paths with full rollback (#19 #21)`.

### Task 9: Dock — bridge autoloads and restore the plan

**Files:**
- Modify: `addons/addonkit/dock/editor_bridge.gd`, `addons/addonkit/dock/dock_controller.gd`, `addons/addonkit/plugin.gd` (`EditorBridge.new(self)`), `tests/fake_bridge.gd`
- Test: `tests/test_dock_controller.gd`

**Interfaces:**
- Produces in the bridge (and fake): `get_autoloads() -> Dictionary` (name → value as in `ProjectSettings` `autoload/<name>`), `add_autoload(name: String, path: String) -> void` (calls `plugin.add_autoload_singleton`), `remove_autoload(name: String) -> void` (`plugin.remove_autoload_singleton`). `EditorBridge._init(plugin: EditorPlugin)`. Fake: `autoloads: Dictionary` state, records calls, optional `on_set` may mutate `autoloads` to simulate plugin code.
- Controller: `_new_kit()` also sets `kit.manage_autoloads = false`. In `run()` for changing commands: snapshot `get_autoloads()` before the kit runs; after success and `scan()`, apply `autoloads_plan` (remove then add in `set` order) **before** enabling plugins; after every `set_plugin_enabled` (enable loop and `_disable_enabled`) call `_restore_autoloads(plan, snapshot)`: names in `set` → value `"*"+path`; names in `remove` → absent; other snapshot names → snapshot value (re-added or removed back); other names untouched. Each correction logs (not error) `"%s registered autoload %s on enable; restored %s."` / `"… on disable; restored %s."` with the owner or `"the previous value"`.

- [ ] **Step 1: Failing tests** in `tests/test_dock_controller.gd` (an effects world from `tests/effects_world.gd`):
  - `test_dock_applies_autoloads_before_enable`: install savekit → `add_autoload(SaveManager, …)` call index < first `set_plugin_enabled(savekit, true)` index; world `project.godot` bytes unchanged.
  - `test_dock_restores_after_plugin_overwrite`: savekit + savestate with `"autoloads": {}` on savestate; fake `on_set` sets `SaveManager` to savestate's path on enable → final `autoloads.SaveManager == "*res://addons/savekit/save_manager.gd"`, a log line contains `"restored"`.
  - `test_dock_restores_after_disable_deletes_other`: `remove savestate` whose fake disable deletes `SaveManager` → it is back.
  - `test_dock_leaves_unrelated_autoload`: fake enable adds `Extra` (no metadata anywhere) → `Extra` still present.
- [ ] **Step 2:** Run `godot --headless --path . -s res://tests/test_dock_controller.gd` → FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run → PASS; `bash tests/run_all.sh && bash tests/editor_smoke.sh` PASS (the smoke test proves `EditorBridge.new(self)` loads).
- [ ] **Step 5:** Commit `feat(dock): apply declared autoloads and keep the plan over plugin code (#19 #20)`.

### Task 10: Headless boot check, docs, PR

**Files:**
- Create: `tests/boot_fixture.gd` (`extends SceneTree`; reads the target dir from `OS.get_cmdline_user_args()`; installs the effects world's savekit (autoload whose `_ready()` prints `boot-fixture: SaveManager ready`) and ggs (consumer metadata; `global_manager.tscn` root script prints `boot-fixture: GGS ready` and `load("res://ggs/scripts/s.gd") != null`) into that dir with the fake fetcher and `save_project_settings = true`; prints `RESULT: PASS`/`FAIL`)
- Create: `tests/headless_boot.sh` (mktemp project like `editor_smoke.sh`; run `boot_fixture.gd` with `-- <tmp>`; then `"$GODOT" --headless --path "$tmp" --quit-after 10`; pass when the output has both markers and no `SCRIPT ERROR|Parse Error|Failed to load|Cannot open file`)
- Modify: `tests/run_all.sh` (call `bash tests/headless_boot.sh` at the end and fold its exit into `fail`), `README.md` (Manifest: `autoloads`, `extra_paths`, modes, priority, `{}`; a "For addon authors" note on `[autoloads]`/`[extra_paths]` in `plugin.cfg`; Lockfile: new keys and "requires addonkit ≥ 0.2.0 on every machine and in CI"; detection messages)

- [ ] **Step 1:** Write `boot_fixture.gd` + `headless_boot.sh`; run `bash tests/headless_boot.sh` → PASS (it passes only with Tasks 7–8 in place; to prove the check bites, temporarily set `manage_autoloads = false` in the fixture → FAIL, then revert).
- [ ] **Step 2:** README sections; `bash tests/run_all.sh && bash tests/editor_smoke.sh` → all PASS on 4.7.2. If a Godot 4.3 binary is available locally, run the suite with `GODOT=<4.3>` too; otherwise CI covers it.
- [ ] **Step 3:** Commit `docs: declared autoloads and extra paths (#19 #20 #21)`; push; open the PR into `release` (title `feat: declared autoloads and extra paths (#19)`, body: summary, closes #19 #20 #21 by hand after merge, decisions beyond the spec). Do not merge.
