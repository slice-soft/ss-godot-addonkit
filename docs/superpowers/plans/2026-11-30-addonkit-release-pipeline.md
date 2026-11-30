# addonkit release pipeline Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** addonkit gets real versions: the shared slice-soft workflow set (CI, validations, release-please rc flow, release zips) calling `slice-soft/ss-pipeline@v0` unchanged; self-update that works with those release zips and can opt in to release candidates; and a written Asset Store publishing process.

**Architecture:** Only caller workflows and release-please config are added to this repo. `ss-pipeline` is **not modified**, so every other repo that calls `@v0` is unaffected. Self-update keeps its strict checks but accepts the release-zip layout (`addonkit/` at the zip root) as well as the tag-archive layout (`<top>/addons/addonkit/`).

**Tech Stack:** GitHub Actions reusable workflows (`ss-pipeline@v0`: `ci-godot`, `create-release`, `release-godot-addons`, `validate-gitflow-pr`, `validate-pr`, `validate-release-source`, `promote-release`), release-please v4 (manifest mode), GDScript (Godot ≥ 4.3).

**Spec:** `docs/superpowers/specs/2026-11-30-addonkit-design.md` ("Repository and release", Asset Store deliverable). Plans 1-2 in the same folder.

**Out of scope:** private sources (#3, later: enterprise feature); the gameforge `[dependencies]` PR (other repo, separate session); unifying the other repos' workflows (noted in their local memory).

## Global Constraints

- **Do not modify `slice-soft/ss-pipeline`.** Use its `@v0` workflows as they are. If something seems to need a pipeline change, stop and report it: any change there must stay compatible with every Godot repo that calls `@v0` (gameforge, shader-studio, chajiri).
- Workflow set and shapes follow gameforge (`release.yml`, `validate-gitflow-pr.yml` with `dev_branch: ""`/`qa_branch: ""`, `requeriments.yml`) and shader-studio (`ci.yml` via `ci-godot.yml`, `promote-release.yml`, `validate-release-source.yml`), as of their `origin/main` on 2026-11-30.
- release-please: one package `addons/addonkit`, `release-type: simple`, `component: addonkit` (tags `addonkit-v<version>`, zip `addonkit-v<version>.zip` with `addonkit/` at its root plus `README.md`), `extra-files: ["plugin.cfg"]`. rc config: `versioning: prerelease`, `prerelease: true`, `prerelease-type: "rc.1"`, `changelog-path: CHANGELOG-rc.md`, `initial-version: "0.1.0-rc.1"`; stable config: `initial-version: "0.1.0"`, `changelog-path: CHANGELOG.md`. Both manifests start at `"addons/addonkit": "0.0.0"`. Do not pre-create CHANGELOG files.
- `plugin.cfg` keeps `;` comment markers (`; x-release-please-start-version` / `; x-release-please-end`); `#` is not a comment in Godot's ConfigFile.
- GDScript: Godot ≥ 4.3 APIs, no `class_name`, preload, commit `.gd.uid`; core never references editor classes; tests headless, never load `plugin.gd`/`dock/editor_bridge.gd`; `tests/run_all.sh` (fails on SCRIPT ERROR) and `tests/editor_smoke.sh` stay green.
- Branch `feature/8-release-pipeline` from `origin/release`; commits end in ` (#8)`; PR into `release`. The required-check names are not pinned by the rulesets in ss-github-iac (`rc_rulesets_addonkit`), so renaming the CI workflow is safe.

## Review Focus

1. **The real release zip layout** (`addonkit/plugin.cfg` at the zip root, plus `README.md`): self-update must accept it, and still refuse a zip whose addonkit folder has another name or version. → Task 1 tests.
2. **rc opt-in with a newer stable out**: stable 2.1.1 and rc 2.2.0-rc.1 → on: offer 2.2.0-rc.1; off: offer 2.1.1. Stable 2.2.0 and rc 2.2.0-rc.1 → on: offer 2.2.0 (semver ranks the stable higher). → Task 1 tests.
3. **ci-godot on 4.3**: the reusable workflow downloads `Godot_v<version>-stable_linux.x86_64.zip` from `godotengine/godot` releases; both 4.3 and 4.7.2 must resolve, and `tests/editor_smoke.sh` must find `godot` on PATH (`GODOT` defaults to `godot`). → Task 2, checked on the PR's CI run.
4. **First release numbers**: the rc config must produce `addonkit-v0.1.0-rc.1`, not `1.0.0`. → Task 2 dry-run step.
5. **Turning the rc option on by accident**: the setting defaults to off, and turning it on in the dock asks for confirmation with a warning. → Task 1 view test.

---

### Task 1: Self-update accepts release zips and can opt in to release candidates

**Files:**
- Modify: `addons/addonkit/dock/self_update.gd`, `addons/addonkit/dock/dock_controller.gd`, `addons/addonkit/dock/addons_dock.gd`, `addons/addonkit/dock/editor_bridge.gd`, `addons/addonkit/plugin.gd`, `README.md`
- Test: `tests/test_self_update.gd`, `tests/test_dock_controller.gd`, `tests/test_dock_view.gd`, `tests/fake_bridge.gd`

**Interfaces:**
- `self_update.gd`:
  - `check(include_rc: bool = false) -> Dictionary` — unchanged keys `{ok, error, current, latest, newer}`. `include_rc == false`: latest = highest non-prerelease (today's behaviour). `include_rc == true`: latest = highest of all versions, prereleases included, by `Semver.compare` (so 2.2.0-rc.1 > 2.1.1, and 2.2.0 > 2.2.0-rc.1). Check how `Semver.satisfies`/`parse_range("*")` treat prereleases and pick candidates accordingly; don't change semver rules for dependencies.
  - `apply(version)` accepts the addonkit folder at `addons/addonkit/` (tag archives) **or** `addonkit/` (release asset), in that order, keeping the plugin.cfg name/version verification and "nothing was changed" on any refusal.
- Bridge contract gains `get_include_rc() -> bool` and `set_include_rc(on: bool) -> void` (EditorSettings key **`addonkit/self_update_include_rc`**, bool, default `false`, registered in `plugin.gd` like the token). FakeBridge stores it.
- Controller: `check_self_update()` passes `bridge.get_include_rc()`; `func include_rc() -> bool`; `func set_include_rc(on: bool) -> void` (logs "Release candidates included in addonkit updates." / "Only stable addonkit releases are offered.").
- Dock footer: `CheckBox` named `IncludeRcCheck`, text "Include release candidates", reflects the setting. Turning it **on** opens `IncludeRcDialog` (ConfirmationDialog) with text exactly: "Release candidates are previews of the next addonkit version. They are tested less than stable releases and may break the dock. Include them in updates?" — confirm sets it on, cancel leaves it off (checkbox unchecked). Turning it off needs no confirmation. Disabled while busy.

- [ ] **Step 1: Write the failing tests** — `test_self_update.gd`: `test_check_include_rc_prefers_newer_rc` (tags `addonkit-v2.1.1`, `addonkit-v2.2.0-rc.1`; off → latest `"2.1.1"`, on → `"2.2.0-rc.1"`), `test_check_include_rc_stable_beats_its_rc` (`2.2.0` and `2.2.0-rc.1`, on → `"2.2.0"`), `test_apply_release_asset_layout` (zip with `addonkit/plugin.cfg` (version matching) + `README.md` at the root → ok, files swapped), `test_apply_release_asset_wrong_version_refused`. Controller: `check_self_update` uses the bridge flag; `set_include_rc` reaches the bridge. View: checkbox reflects state; turning on → dialog; cancel → still off; confirm → on; turning off → no dialog.
- [ ] **Step 2: Run** `GODOT=… bash tests/run_all.sh` → new checks FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the suite and `tests/editor_smoke.sh` → PASS.
- [ ] **Step 5: README** — "Updating addonkit": the release-candidate option and its warning.
- [ ] **Step 6: Commit** `feat(dock): self-update accepts release zips and can include release candidates (#8)`

---

### Task 2: Workflows and release-please

**Files:**
- Delete: `.github/workflows/tests.yml`
- Create: `.github/workflows/ci.yml`, `.github/workflows/release.yml`, `.github/workflows/validate-gitflow-pr.yml`, `.github/workflows/requeriments.yml`, `.github/workflows/promote-release.yml`, `.github/workflows/validate-release-source.yml`
- Create: `release-please-config.json`, `release-please-config.rc.json`, `.release-please-manifest.json`, `.release-please-manifest.rc.json`
- Modify: `addons/addonkit/plugin.cfg` only if its markers differ from the Global Constraints; `README.md` (a "Releases" section: rc on `release`, stable on `main`, zips on GitHub Releases)

**Interfaces / exact content:**
- `ci.yml`: `on: pull_request: branches: [main, release]`; `permissions: contents: read`; two jobs, `test-4-3` and `test-4-7`, each `uses: slice-soft/ss-pipeline/.github/workflows/ci-godot.yml@v0` with `godot-version: "4.3"` / `"4.7.2"` and `test-command: bash tests/run_all.sh && bash tests/editor_smoke.sh`.
- `release.yml`: gameforge's, with only the `release` and `release-addons` jobs (`include-root-docs: README.md`), no landing/docs jobs.
- `validate-gitflow-pr.yml`: gameforge's, verbatim (including the `edited` type and the `dev_branch: ""`, `qa_branch: ""` comments).
- `requeriments.yml`: gameforge's, verbatim. `promote-release.yml` and `validate-release-source.yml`: shader-studio's, verbatim.
- release-please files: exactly as in Global Constraints (rc `pull-request-title-pattern: "chore(release): release ${version}"`, stable `"chore(main): release ${version}"`, `$schema` line as in gameforge).

- [ ] **Step 1: Write the files** (copy the referenced workflows from `../ss-gameforge-godot` and `../ss-godot-shader-studio` at `origin/main` — `git show origin/main:<path>` — not from possibly stale working trees).
- [ ] **Step 2: Lint** — `npx --yes actionlint@latest` if available, otherwise `python3 -c "import yaml,sys; [yaml.safe_load(open(f)) for f in sys.argv[1:]]" .github/workflows/*.yml`; and `jq . release-please-config*.json .release-please-manifest*.json`.
- [ ] **Step 3: Dry-run release-please for the rc channel** — `npx --yes release-please@17 release-pr --dry-run --repo-url slice-soft/ss-godot-addonkit --target-branch release --config-file release-please-config.rc.json --manifest-file .release-please-manifest.rc.json --token "$(gh auth token)"`. Expected: a proposed release `0.1.0-rc.1` for component `addonkit` that bumps `addons/addonkit/plugin.cfg`. (Dry-run reads the remote branch, so run it again after the PR merges if the config only exists locally; record what it printed either way.)
- [ ] **Step 4: Commit** `ci: shared slice-soft workflows and release-please rc flow (#8)`
- [ ] **Step 5: Verify on the PR** — after pushing, the PR shows the CI jobs for 4.3 and 4.7.2, the gitflow and requirements checks, all green.

---

### Task 3: Asset Store publishing process

**Files:**
- Create: `docs/asset-store.md`

- [ ] **Step 1: Research** the current Godot Asset Store (the new store that replaces the Asset Library) from its official pages and docs: account setup, how an asset is created and what metadata/media it needs, how versions are uploaded (zip from a GitHub Release vs. repository link), review/approval, how updates are published, any limits (license, size, Godot version field). Also note the classic Asset Library flow briefly in case it is still the practical channel. Cite each source URL.
- [ ] **Step 2: Write `docs/asset-store.md`** — the step-by-step publishing checklist for addonkit using the release zip `addonkit-v<version>.zip` from GitHub Releases, what to fill in (description from the README, icon, screenshots of the dock, license, minimum Godot 4.3), how to publish an update after each stable release, and open questions the author must decide. Mark anything unverified as such.
- [ ] **Step 3: Commit** `docs: how to publish addonkit on the Godot Asset Store (#8)`
