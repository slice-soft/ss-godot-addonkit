# addonkit core + headless CLI Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build addonkit's UI-free core and headless CLI. With them, `godot --headless -s res://addons/addonkit/cli.gd -- install` resolves the dependencies in `addonkit.cfg` (and subdependencies declared in `plugin.cfg`) from GitHub, installs them safely into `res://addons/`, and writes `addonkit.lock`.

**Architecture:** Small GDScript units under `addons/addonkit/core/`, each loaded with `preload`, and none of them using `class_name`:
- semver
- config I/O
- fetcher
- GitHub source
- archive
- resolver
- installer
- a facade
- the CLI

All network access goes through a `Fetcher` with a fake implementation, so every test runs offline. Fixture zips are built inside the tests with `ZIPPacker`. One opt-in live test hits the real gameforge repository.

**Tech Stack:** GDScript, Godot ≥ 4.3 (`ZIPReader`, `ZIPPacker`, `HashingContext`, `HTTPRequest`, `ConfigFile`, `JSON`), GitHub REST API, GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-11-30-addonkit-design.md`. Read it first; this plan argues from it.

**Out of scope here (follow-up plans):**
- (2) the editor dock and the `plugin.gd` UI
- (3) the release pipeline, the Asset Store listing and the gameforge `[dependencies]` PR

## Global Constraints

- Pure GDScript, with no external binaries or tools (no git, .NET or Python) at runtime.
- Minimum Godot **4.3**. CI runs the suite on 4.3 and on the latest stable.
- **No `class_name` in addon code.** Every unit is loaded with `preload("res://addons/addonkit/core/<file>.gd")`. This keeps the user's global class namespace clean, and lets `-s` scripts run on a fresh checkout with no global class cache.
- Files addonkit may write:
  - `res://addons/<managed>/`
  - `res://addonkit.cfg`
  - `res://addonkit.lock`
  - `editor_plugins/enabled` in `project.godot`
  - anything under `user://addonkit/`
- Manifest `res://addonkit.cfg`, section `[dependencies]`, keyed by the addon name. The value is a Dictionary with:
  - `source` (`"github:<owner>/<repo>"`, required)
  - `version` (a range string, default `"*"`)
  - optional `tag_prefix`, `path` and `asset`
- An addon declares its dependencies in the same format, in a `[dependencies]` section of its `plugin.cfg`.
- Lockfile `res://addonkit.lock` has one section per addon, with the keys:
  - `version`, `source`, `tag`, `url`, `sha256`, `path`
  - `requested_by` (Array of strings; `"<root>"` means the manifest)
- Ranges:
  - `^X.Y.Z` (plain `X.Y.Z` means the same thing)
  - `~X.Y.Z`
  - `=X.Y.Z`
  - `*`
  - `^0.Y.Z` stays within `0.Y.x`, as in npm
  - Prereleases match only when the range itself has a prerelease with the same `X.Y.Z`.
- Resolution: minimal version selection. Each addon is resolved to the highest of the minimums requested for it, and that version must satisfy every range. `update` picks the highest available version within the range instead.
- Tag prefix, auto mode, tried in order: `<name>-v`, `v`, `""`. Tags that do not parse as semver are ignored.
- Download order:
  1. a `.zip` asset on the tag's release that matches `asset`, or else a `<name>*.zip` asset
  2. otherwise `https://codeload.github.com/<owner>/<repo>/zip/refs/tags/<tag>`
- Locate order inside the zip:
  1. `path` when given
  2. otherwise the folder holding `plugin.cfg` at `addons/<name>/`, then `<name>/`, then the archive root
  3. each of those is also tried under the zip's single top-level folder, if there is one
  - More than one match, or none, is an error that lists the candidates.
- GitHub token: `GITHUB_TOKEN` env var (headless), or the EditorSettings key `addonkit/github_token`. It is never written to the project.
- CLI exit code is `0` on success and `1` on any error. Every error message names the addon and the next step.
- Tests are committed (this is addonkit's own repo) and live in `tests/`. They use the headless SceneTree style:
  - `extends` the shared suite
  - `test_*` methods are run in order
  - the last line printed is `RESULT: PASS (0 failures)`
  - the exit code is the number of failures, capped at 1
- Git: `feature/<issue#>-<kebab>` branches, PRs into `release`, PR titles in Conventional Commits ending with ` (#<issue>)`.

## Review Focus

1. **A network or HTTP failure halfway through an install** (rate limit 403, timeout, a 404 asset): the previous `res://addons/<name>/` stays intact, `addonkit.lock` is unchanged, and the error says what failed and points to `GITHUB_TOKEN` on a 403. *Test: Task 7, `test_failed_download_leaves_previous_install`.*
2. **Monorepo tags of other components, or non-semver tags** (`ss-gameforge-wired-v2.1.0`, `nightly`, `v1`) in the same repo: these are ignored when listing versions for `ss-gameforge-dialogue`. *Test: Task 4, `test_versions_ignore_other_components_and_junk`.*
3. **An archive with more than one `plugin.cfg` for the name** (a repo shipping `addons/x/` plus a demo copy at `demo/addons/x/`): locate picks `addons/x/` by the priority order. Only ties at the same priority are errors. *Test: Task 5, `test_locate_prefers_addons_dir_over_nested_copy`.*
4. **`res://addons/<name>/` already exists and is not in the lockfile:** `add` and `install` refuse with an error that mentions `--adopt`, and the files stay untouched. *Test: Task 7, `test_unmanaged_folder_refused_without_adopt`.*
5. **`install --frozen` when the downloaded sha256 differs from the lock, or the manifest and lock disagree:** the command fails, nothing is written, and the exit code is 1. *Test: Task 8, `test_frozen_rejects_checksum_mismatch` and `test_frozen_rejects_manifest_drift`.*

---

### Task 0: Repo scaffold, test suite base, CI

**Files:**
- Create:
  - `project.godot`: minimal, `config/name="addonkit"`, features `"4.3"`.
  - `addons/addonkit/plugin.cfg`: name `"addonkit"`, version `"0.0.0"` wrapped in the `x-release-please-start/end-version` comments, `script="plugin.gd"`.
  - `addons/addonkit/plugin.gd`: `@tool extends EditorPlugin`, empty for now.
  - `tests/suite.gd`
  - `tests/run_all.sh`
  - `.github/workflows/tests.yml`
  - `.gitignore`: `.godot/` and `tests/tmp/`.
  - `.gitattributes`: `*.zip binary`.

**Interfaces:**
- Produces: `tests/suite.gd` (extends `SceneTree`) with:
  - `func check(ok: bool, msg: String) -> void`: prints `  ok   <msg>` or `  FAIL <msg>` and counts failures.
  - `func check_eq(a, b, msg: String) -> void`
  - `func tmp_dir(name: String) -> String`: wipes and returns `res://tests/tmp/<name>`.
  - auto-run of `test_*` methods, `await`ed, in declaration order, followed by the `RESULT:` line and `quit(code)`.
  - Every test file is `extends "res://tests/suite.gd"`.

- [ ] **Step 1:** Create an issue in `slice-soft/ss-godot-addonkit`: "feat: addonkit core and headless CLI". Then branch `feature/<n>-core-headless-cli` from `release`.
- [ ] **Step 2:** Write `tests/test_smoke.gd`, which checks `check(true, "suite runs")` and that `preload("res://addons/addonkit/plugin.gd")` loads.
- [ ] **Step 3:** Write `tests/run_all.sh`, which runs `godot --headless --path . -s res://tests/<f>` for every `tests/test_*.gd` and exits non-zero if any of them fails.
- [ ] **Step 4:** Run `bash tests/run_all.sh`. Expected: `test_smoke.gd … RESULT: PASS (0 failures)`, exit 0.
- [ ] **Step 5:** Write `.github/workflows/tests.yml`. It runs on `pull_request` to `release` and `main`, with a matrix over Godot `4.3-stable` and the latest stable. It downloads the official Linux headless editor from `github.com/godotengine/godot-builds/releases`, then runs `godot --headless --path . --import || true` and `bash tests/run_all.sh`.
- [ ] **Step 6:** Commit with `chore: scaffold addonkit project, test suite and CI (#<n>)`, including the spec and this plan under `docs/superpowers/`, which arrive uncommitted.

### Task 1: semver

**Files:**
- Create: `addons/addonkit/core/semver.gd`
- Test: `tests/test_semver.gd`

**Interfaces:**
- Produces (`const Semver = preload("res://addons/addonkit/core/semver.gd")`):
  - `static func parse(s: String) -> Dictionary`: returns `{ok, major, minor, patch, pre: Array}`. A leading `v` is allowed. `pre` is the dot-separated list from after the `-`.
  - `static func compare(a: Dictionary, b: Dictionary) -> int`: returns -1, 0 or 1 using semver 2.0 precedence (a release is greater than its prereleases, numeric identifiers compare as numbers).
  - `static func to_str(v: Dictionary) -> String`
  - `static func parse_range(s: String) -> Dictionary`: returns `{ok, op: "^"|"~"|"="|"*", min: Dictionary}`. Empty or `*` gives op `*`, and a bare version gives op `^`.
  - `static func satisfies(v: Dictionary, r: Dictionary) -> bool`
  - `static func range_min(r: Dictionary) -> Dictionary`: the range's lower bound (`0.0.0` for `*`).

- [ ] **Step 1: Write the failing tests**
  - `test_parse`: `parse("v1.4.0-rc.2")` → major 1, minor 4, patch 0, pre `["rc","2"]`. `parse("1.4")` → `ok == false`.
  - `test_compare`:
    - `1.4.0 > 1.4.0-rc.9`
    - `1.4.0-rc.10 > 1.4.0-rc.9`
    - `2.0.0 > 1.99.99`
    - equal versions → 0
  - `test_caret`:
    - `^1.4.0` accepts `1.4.0` and `1.9.3`, and rejects `2.0.0` and `1.3.9`.
    - `^0.1.0` accepts `0.1.5` and rejects `0.2.0`.
    - The bare `1.4.0` behaves like `^1.4.0`.
  - `test_tilde`: `~1.4.0` accepts `1.4.7` and rejects `1.5.0`.
  - `test_exact_and_star`: `=1.4.0` accepts only `1.4.0`. `*` accepts `0.0.1` and `9.0.0`.
  - `test_prerelease_rule`:
    - `^2.1.0` rejects `2.1.0-rc.4`.
    - `^2.1.0-rc.1` accepts `2.1.0-rc.4` and `2.1.0`, and rejects `2.2.0-rc.1`.
- [ ] **Step 2:** Run `godot --headless --path . -s res://tests/test_semver.gd`. Expected: FAIL, because the preload fails.
- [ ] **Step 3:** Implement `semver.gd` with the signatures above. Ranges desugar to `[min, upper)`:
  - `^`: upper = next major. If major is 0, upper = next minor.
  - `~`: upper = next minor.
  - Prerelease gate: a version with `pre` matches only if `r.min.pre` is non-empty and has the same major, minor and patch.
- [ ] **Step 4:** Run the test. Expected: `RESULT: PASS (0 failures)`.
- [ ] **Step 5:** Commit with `feat(core): semver versions and ranges (#<n>)`.

### Task 2: Config I/O (manifest, lockfile, plugin.cfg dependencies)

**Files:**
- Create: `addons/addonkit/core/config_io.gd`
- Test: `tests/test_config_io.gd`

**Interfaces:**
- Consumes: nothing.
- Produces (`const ConfigIO = preload(…/config_io.gd)`):
  - `const MANIFEST := "res://addonkit.cfg"` and `const LOCKFILE := "res://addonkit.lock"`
  - `static func read_deps(path: String) -> Dictionary`: reads the `[dependencies]` section of any ConfigFile (manifest or `plugin.cfg`). Returns `{ok, deps: {name: {source, version, tag_prefix, path, asset}}, error}`. Missing file or section gives `ok` with empty `deps`. A value without `source`, or with a source that is not `github:o/r`, gives `ok == false`, and the error names the key.
  - `static func read_deps_from_text(text: String) -> Dictionary`: same, from a string (for a `plugin.cfg` read out of a zip).
  - `static func write_manifest_entry(path: String, name: String, spec: Dictionary) -> int` and `static func remove_manifest_entry(path: String, name: String) -> int`: return an Error.
  - `static func read_lock(path: String) -> Dictionary`: `{name: {version, source, tag, url, sha256, path, requested_by}}`, or `{}`.
  - `static func write_lock(path: String, entries: Dictionary) -> int`: sections sorted by name, so diffs stay stable.
  - `static func parse_source(s: String) -> Dictionary`: `{ok, owner, repo}`.

- [ ] **Step 1: Write the failing tests**
  - `test_read_manifest`: a temp cfg with the spec's two-entry example → `deps["ss-gameforge-dialogue"].version == "^1.4.0"` and `source == "github:slice-soft/ss-gameforge-godot"`.
  - `test_missing_file_is_empty`
  - `test_plugin_cfg_dependencies`: text with `[plugin]` plus `[dependencies]` gives one dep. Text with only `[plugin]` gives `{}`.
  - `test_bad_source_errors`: `source="gitlab:x/y"` → `ok == false`, and the error contains the key name.
  - `test_lock_roundtrip_sorted`: write `{b:…, a:…}` and read it back equal. The file text shows `[a]` before `[b]`.
  - `test_manifest_add_remove`
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3:** Implement with `ConfigFile` (`load`, `parse`, `get_value`, `set_value`, `save`). Defaults: `version` is `"*"`, and `tag_prefix`, `path` and `asset` are `""`, which means auto. `write_lock` builds the ConfigFile in sorted order.
- [ ] **Step 4:** Run the tests. Expected: PASS.
- [ ] **Step 5:** Commit with `feat(core): manifest, lockfile and plugin.cfg dependencies (#<n>)`.

### Task 3: Fetcher (real HTTP + fake)

**Files:**
- Create: `addons/addonkit/core/fetcher.gd`, `addons/addonkit/core/http_fetcher.gd`, `tests/fake_fetcher.gd`
- Test: `tests/test_fetcher.gd`

**Interfaces:**
- Produces:
  - `fetcher.gd` (`extends RefCounted`), the base contract:
    - `func get_json(url: String) -> Dictionary`: async; returns `{ok, status: int, data: Variant, headers: Dictionary, error: String}`.
    - `func get_bytes(url: String) -> Dictionary`: async; returns `{ok, status, bytes: PackedByteArray, error}`.
    - The base versions return `ok == false` with the error "not implemented".
  - `http_fetcher.gd` extends the base:
    - `func _init(parent: Node, token: String = "")`. It adds a fresh `HTTPRequest` to `parent` for each request (`max_redirects = 8`, `timeout = 60`) and frees it afterwards.
    - Headers: `Accept: application/vnd.github+json`, `User-Agent: addonkit`, and `Authorization: Bearer <token>` when a token is set. The token header is **sent only to `api.github.com`**.
    - Any status other than 2xx gives `ok == false`. On a 403 or 429, the error says the GitHub rate limit was hit and to set `GITHUB_TOKEN` or the `addonkit/github_token` editor setting.
  - `tests/fake_fetcher.gd` extends the base:
    - `var routes: Dictionary` maps a url to `{status, data}` or `{status, bytes}`.
    - `var calls: Array[String]`
    - An unknown url gives 404.

- [ ] **Step 1: Write the failing tests**
  - `test_fake_routes`: a known url returns its data; an unknown url returns `ok == false` with status 404; `calls` records both.
  - `test_http_headers`: call `HttpFetcher._headers_for(url, token)`, a pure static helper. The `api.github.com` url gets the `Authorization` header; the `codeload.github.com` url does not.
  - `test_rate_limit_message`: `HttpFetcher._error_for(403, "api.github.com")` contains `GITHUB_TOKEN`.
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3:** Implement. The HTTP path uses `HTTPRequest.request(...)` and `await request_completed`.
- [ ] **Step 4:** Run the tests. Expected: PASS.
- [ ] **Step 5:** Commit with `feat(core): fetcher contract, HTTP fetcher and test fake (#<n>)`.

### Task 4: GitHub source (tags, versions, download URL)

**Files:**
- Create: `addons/addonkit/core/source_github.gd`
- Test: `tests/test_source_github.gd`

**Interfaces:**
- Consumes:
  - `Semver.parse` and `Semver.compare`
  - `ConfigIO.parse_source`
  - `Fetcher.get_json`
- Produces:
  - `func _init(fetcher)`
  - `func list_versions(name: String, spec: Dictionary) -> Dictionary`: async; returns `{ok, versions: Array[{version: Dictionary, tag: String}], error}`, sorted ascending, de-duplicated by version.
    - It reads `GET https://api.github.com/repos/<o>/<r>/tags?per_page=100&page=N` until a page has fewer than 100 entries.
    - Results are cached per `<o>/<r>` for the object's lifetime.
    - With `spec.tag_prefix` set, only that prefix is used. Otherwise it tries `<name>-v`, then `v`, then `""`, and the **first prefix that yields at least one semver tag wins**.
  - `func download_url(name: String, spec: Dictionary, tag: String) -> Dictionary`: async; returns `{ok, url}`.
    - It reads `GET …/releases/tags/<tag>`, and on 200 picks the first `.zip` asset whose name matches `spec.asset` (with `String.match`), or else `<name>*.zip`. The result is the asset's `browser_download_url`.
    - On a 404, or when no asset matches, it returns `https://codeload.github.com/<o>/<r>/zip/refs/tags/<tag>`.

- [ ] **Step 1: Write the failing tests** (all against `FakeFetcher`)
  - `test_versions_monorepo_prefix`: tags `ss-gameforge-dialogue-v1.4.0`, `ss-gameforge-dialogue-v1.3.0` and `ss-gameforge-wired-v2.1.0` → for `ss-gameforge-dialogue`, the versions are `[1.3.0, 1.4.0]` with the right tags.
  - `test_versions_ignore_other_components_and_junk` *(Review Focus 2)*: the same tags plus `nightly` and `v1` → the dialogue versions are unchanged.
  - `test_versions_v_prefix_fallback`: tags `v1.0.0` and `v1.1.0` for name `gut` → two versions.
  - `test_explicit_tag_prefix`
  - `test_pagination`: page 1 has 100 tags and page 2 has 3 → 103 entries are read, and `calls` shows 2 tag requests.
  - `test_download_prefers_release_asset`: the release has `ss-gameforge-dialogue-v1.4.0.zip` → its `browser_download_url`.
  - `test_download_falls_back_to_codeload`: the release returns 404 → the codeload url.
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3:** Implement with the signatures above.
- [ ] **Step 4:** Run the tests. Expected: PASS.
- [ ] **Step 5:** Commit with `feat(core): GitHub source with monorepo tag prefixes (#<n>)`.

### Task 5: Archive (locate, safe extract, sha256)

**Files:**
- Create: `addons/addonkit/core/archive.gd`, `tests/zip_builder.gd`
- Test: `tests/test_archive.gd`

**Interfaces:**
- Produces:
  - `static func sha256_bytes(b: PackedByteArray) -> String`: lowercase hex.
  - `static func locate(zip_path: String, name: String, path_hint: String) -> Dictionary`: returns `{ok, prefix: String, plugin_cfg_text: String, error}`. `prefix` is the in-zip folder that holds `plugin.cfg`, with a trailing `/`.
  - `static func extract(zip_path: String, prefix: String, dest_dir: String) -> Dictionary`: returns `{ok, files: int, error}`. It writes every entry under `prefix` into `dest_dir`, keeping the relative paths.
  - `tests/zip_builder.gd`: `static func build(path: String, files: Dictionary) -> void`, which maps an in-zip path to its text, using `ZIPPacker`.

- [ ] **Step 1: Write the failing tests**
  - `test_locate_release_zip`: entries `ss-gameforge-dialogue/plugin.cfg` and `…/core/x.gd` → prefix `ss-gameforge-dialogue/`.
  - `test_locate_codeload_zip`: `repo-tag/addons/foo/plugin.cfg` → prefix `repo-tag/addons/foo/`.
  - `test_locate_root_addon`: `repo-tag/plugin.cfg` (a repo that is the addon itself) → prefix `repo-tag/`.
  - `test_locate_prefers_addons_dir_over_nested_copy` *(Review Focus 3)*: `repo-tag/addons/foo/plugin.cfg` plus `repo-tag/demo/addons/foo/plugin.cfg` → `repo-tag/addons/foo/`.
  - `test_locate_none_lists_candidates`: there is no `foo`, but `bar/plugin.cfg` exists → `ok == false`, and the error mentions `bar/`.
  - `test_locate_path_hint`
  - `test_extract_rejects_zip_slip`: an entry `foo/../../evil.gd` → `ok == false`, and nothing is written outside `dest_dir`.
  - `test_sha256_known`: `sha256_bytes("abc".to_utf8_buffer()) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"`.
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3:** Implement with `ZIPReader` and `HashingContext`.
  - Locate collects the folders whose `plugin.cfg` exists. It tries `path_hint`, then `addons/<name>/`, then `<name>/`, then root, each one both at the zip root and under the single top-level folder (if there is one).
  - Extract normalizes each relative path (`simplify_path`) and rejects any path that contains `..` or starts with `/`.
- [ ] **Step 4:** Run the tests. Expected: PASS.
- [ ] **Step 5:** Commit with `feat(core): locate addons in archives, safe extract, sha256 (#<n>)`.

### Task 6: Resolver (minimal version selection)

**Files:**
- Create: `addons/addonkit/core/resolver.gd`
- Test: `tests/test_resolver.gd`

**Interfaces:**
- Consumes:
  - `Semver`
  - a provider object with:
    - `func versions(name: String, spec: Dictionary) -> Dictionary`, returning `{ok, versions: Array[{version, tag}], error}` (async)
    - `func deps_of(name: String, spec: Dictionary, tag: String) -> Dictionary`, returning `{ok, deps, error}` (async)
- Produces:
  - `func resolve(root_deps: Dictionary, provider, mode: String = "min") -> Dictionary`: async; `mode` is `"min"` or `"latest"`. Returns `{ok, picks: {name: {version: Dictionary, tag, spec, requested_by: Array[String]}}, error}`.
  - Algorithm, breadth-first:
    1. Collect every (requester, range) pair for each name.
    2. Choose:
       - `min` mode: the smallest available version ≥ the highest of the range minimums that satisfies **all** the ranges.
       - `latest` mode: the highest available version that satisfies all the ranges.
    3. Fetch that pick's deps and add them to the queue.
    4. When a name's set of ranges changes, re-pick it and re-walk from it.
    5. Repeat until stable, keeping a visited set of (name, tag).
  - The `spec` used for a name is the first one seen: the manifest wins over transitive requests. If two specs name different `source`s, that is an error naming both requesters.
  - Conflict error format: `"<name>: no version satisfies <range> (from <requester>) and <range> (from <requester>)"`.

- [ ] **Step 1: Write the failing tests** (an in-memory provider dictionary)
  - `test_single_root`: root `a ^1.0.0` with versions 1.0.0, 1.2.0 and 2.0.0 → min mode picks 1.0.0, latest mode picks 1.2.0.
  - `test_transitive`: `a@1.0.0` depends on `b ^0.1.0` → picks `a` and `b`, with `b.requested_by == ["a"]`.
  - `test_mvs_max_of_minimums`: root needs `b ^1.1.0`, and `a` needs `b ^1.3.0` → `b` = 1.3.0, not the newest 1.9.0.
  - `test_conflict_names_both`: root needs `b ^1.0.0`, and `a` needs `b ^2.0.0` → `ok == false`, and the error contains `b`, `^1.0.0`, `<root>`, `^2.0.0` and `a`.
  - `test_cycle`: `a` → `b` → `a` → terminates, with both picked.
  - `test_source_mismatch_errors`
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3:** Implement as described.
- [ ] **Step 4:** Run the tests. Expected: PASS.
- [ ] **Step 5:** Commit with `feat(core): minimal version selection resolver (#<n>)`.

### Task 7: Installer (staging, swap, ownership, plugins)

**Files:**
- Create: `addons/addonkit/core/installer.gd`
- Test: `tests/test_installer.gd`

**Interfaces:**
- Consumes:
  - `Archive.locate`, `Archive.extract` and `Archive.sha256_bytes`
  - `Fetcher.get_bytes`
  - `ConfigIO.read_lock`
- Produces:
  - `func _init(fetcher, addons_root: String = "res://addons", staging_root: String = "user://addonkit/staging")`
  - `func install_one(name: String, url: String, expected_sha: String, path_hint: String, adopt: bool, lock: Dictionary) -> Dictionary`: async; returns `{ok, sha256, path: String (in-zip prefix), error}`.
    - It refuses when `<addons_root>/<name>` exists, `name` is not in `lock` and `adopt` is false. The error contains `--adopt`.
    - Steps:
      1. Download.
      2. When `expected_sha` is non-empty, compare checksums; a mismatch is an error and nothing is written.
      3. Write the zip into staging, locate and extract into `staging/<name>.new`.
      4. Rename the old `<addons_root>/<name>` to `staging/<name>.old`, move `.new` into place, and delete `.old`. If moving `.new` fails, restore `.old`.
  - `func uninstall(name: String) -> int`
  - `static func set_plugins_enabled(names: PackedStringArray) -> void`: adds `res://addons/<name>/plugin.cfg` to `editor_plugins/enabled` for every name whose `plugin.cfg` exists. It never removes plugins the user enabled, and it saves `ProjectSettings`. (The editor dock will call `EditorInterface.set_plugin_enabled` instead, in plan 2.)

- [ ] **Step 1: Write the failing tests** (`addons_root` = `tmp_dir("addons")`, plus `FakeFetcher` and `ZipBuilder`)
  - `test_fresh_install`: the files land in `<root>/foo/`, and the returned sha equals `Archive.sha256_bytes` of the zip bytes.
  - `test_upgrade_replaces_files`: v1 has `old.gd`, v2 has `new.gd` → afterwards only `new.gd` exists.
  - `test_failed_download_leaves_previous_install` *(Review Focus 1)*: install v1, then point the route at status 403 → `ok == false`, the v1 files are intact, and the error contains `GITHUB_TOKEN`.
  - `test_unmanaged_folder_refused_without_adopt` *(Review Focus 4)*: a pre-existing `<root>/foo/mine.gd` that is not in the lock → error with `--adopt`, and `mine.gd` is still there. With `adopt = true`, the install replaces it.
  - `test_checksum_mismatch_writes_nothing`
  - `test_uninstall`
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3:** Implement with `DirAccess` (`make_dir_recursive_absolute`, `rename_absolute`, and recursive removal) and `FileAccess`.
- [ ] **Step 4:** Run the tests. Expected: PASS.
- [ ] **Step 5:** Commit with `feat(core): safe installer with staging, swap and ownership checks (#<n>)`.

### Task 8: Facade (install / add / update / remove / why / outdated)

**Files:**
- Create: `addons/addonkit/core/addonkit.gd`, `addons/addonkit/core/github_provider.gd`
- Test: `tests/test_addonkit.gd`

**Interfaces:**
- Consumes: every unit above.
- Produces:
  - `github_provider.gd`:
    - `func _init(source, fetcher)` (source is a `source_github.gd` instance)
    - `versions(name, spec)`: delegates to `source.list_versions`.
    - `deps_of(name, spec, tag)`:
      1. Gets the download URL and downloads the bytes. The bytes are cached by tag inside `user://addonkit/cache/` so the install step does not download them twice.
      2. Locates the addon and parses `plugin_cfg_text` with `ConfigIO.read_deps_from_text`.
    - `func url_for(name, spec, tag) -> Dictionary` (async)
    - `func bytes_for(url) -> Dictionary` (async, cached)
  - `addonkit.gd`:
    - `func _init(fetcher, project_root: String = "res://")`
    - Commands, all async and returning `{ok, messages: PackedStringArray, error}`:
      - `func install(frozen: bool = false)`
        - When a lockfile exists and covers the manifest, install exactly what it lists, verifying each sha256.
        - Otherwise resolve in `min` mode, install, and write the lock.
        - `frozen`: fail when the manifest has a name or range that the lock does not satisfy, or when the lock is missing. Never write the lock.
      - `func add(name, source, range_str, adopt)`: writes the manifest entry, then runs the same steps as `install`.
      - `func update(name: String = "")`: resolves in `latest` mode, either for `name` or for everything.
      - `func remove(name)`: removes it from the manifest, re-resolves, and uninstalls every locked name that is no longer picked.
      - `func why(name)`: returns the chain of `requested_by`.
      - `func outdated()`: lists each locked version next to the latest version within its range.
    - After any change: write the lock and call `Installer.set_plugins_enabled` for newly installed names.

- [ ] **Step 1: Write the failing tests** (an end-to-end fake GitHub served by `FakeFetcher`: tags, releases and zips built with `ZipBuilder`. Use a monorepo `acme/kit` with `dialogue` v1.0.0 and v1.1.0, where `dialogue` declares `event-bus ^0.1.0`, and `event-bus` v0.1.0)
  - `test_install_resolves_subdependency`: the manifest has only `dialogue ^1.0.0` → both folders are installed, and the lock has both, with `event-bus.requested_by == ["dialogue"]`.
  - `test_install_from_lock_is_exact`: lock `dialogue` at 1.0.0 while 1.1.0 exists → after `install()`, version 1.0.0 is still installed.
  - `test_update_moves_within_range`: `update()` → 1.1.0.
  - `test_remove_drops_orphans`: `remove("dialogue")` → both folders are gone, and the lock is empty.
  - `test_why`: the result for `event-bus` contains `dialogue` and `<root>`.
  - `test_frozen_rejects_checksum_mismatch` *(Review Focus 5)*: tamper with `sha256` in the lock → `install(true)` fails, and no folder changes.
  - `test_frozen_rejects_manifest_drift` *(Review Focus 5)*: the manifest says `^1.1.0` and the lock says 1.0.0 → it fails, and the lock is unchanged.
  - `test_plugins_enabled`: after install, `editor_plugins/enabled` contains both `plugin.cfg` paths. Restore `ProjectSettings` in teardown.
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3:** Implement as described.
- [ ] **Step 4:** Run the tests. Expected: PASS.
- [ ] **Step 5:** Commit with `feat(core): install, add, update, remove, why and outdated (#<n>)`.

### Task 9: Headless CLI + live check + PR

**Files:**
- Create: `addons/addonkit/cli.gd`, `tests/live_gameforge.gd` (run only when `ADDONKIT_LIVE=1`), `README.md` (replaced)
- Test: `tests/test_cli.gd`

**Interfaces:**
- Consumes: the `addonkit.gd` facade and `HttpFetcher`.
- Produces:
  - `cli.gd`:
    - `extends SceneTree`. It reads `OS.get_cmdline_user_args()` (the arguments after `--`).
    - Commands:
      - `install [--frozen]`
      - `add <name> <github:o/r> [range] [--adopt]`
      - `update [name]`
      - `remove <name>`
      - `why <name>`
      - `outdated`
      - `help`
    - It prints `messages`, and on error it prints `addonkit: error: <error>` to stderr and calls `quit(1)`.
    - The token comes from `OS.get_environment("GITHUB_TOKEN")`.
  - `static func parse_args(args: PackedStringArray) -> Dictionary`: returns `{ok, cmd, positional: Array, flags: Dictionary, error}`, so it can be tested without running a command.

- [ ] **Step 1: Write the failing tests**
  - `test_parse_install_frozen`
  - `test_parse_add_defaults_range_star`
  - `test_parse_unknown_command_errors`: the error lists the valid commands.
  - `test_parse_add_missing_source_errors`
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3:** Implement `cli.gd`.
- [ ] **Step 4:** Run `bash tests/run_all.sh`. Expected: every file reports `RESULT: PASS (0 failures)`.
- [ ] **Step 5: Live check.** In a throwaway copy of the project, write a manifest with `ss-gameforge-dialogue={"source":"github:slice-soft/ss-gameforge-godot","version":"^1.4.0"}` and run `ADDONKIT_LIVE=1 godot --headless --path <copy> -s res://addons/addonkit/cli.gd -- install`. Expected:
  - exit 0
  - `addons/ss-gameforge-dialogue/plugin.cfg` exists
  - the lock shows version `1.4.0`, the tag `ss-gameforge-dialogue-v1.4.0`, and a url ending in `ss-gameforge-dialogue-v1.4.0.zip`
  
  `tests/live_gameforge.gd` scripts this; `run_all.sh` skips it unless `ADDONKIT_LIVE=1`.
- [ ] **Step 6:** Write `README.md`: what addonkit is, the manifest example, the `plugin.cfg` `[dependencies]` example, CLI usage, the token note, and the minimum Godot 4.3.
- [ ] **Step 7:** Commit with `feat(cli): headless addonkit CLI (#<n>)`. Push and open a PR into `release` titled `feat: addonkit core and headless CLI (#<n>)`. **Do not merge it.** The user reviews and merges every PR into `release`.
