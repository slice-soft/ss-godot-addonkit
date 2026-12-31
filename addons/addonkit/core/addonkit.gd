extends RefCounted
## Facade: the commands the CLI and the editor dock call. Every command is async
## and returns {ok, messages: PackedStringArray, error}.
##
## Flow shared by install / add / update / remove:
##   1. read manifest + lock (any error -> fail, nothing written)
##   2. build a target {name: {version, tag, url, sha256, path_hint, source,
##      requested_by}} from the lock (when it covers the manifest) or a resolve
##   3. phase 1: download + verify everything to install; any failure aborts
##      before a folder changes. Then the declared effects (autoloads and extra
##      paths) of the whole target are merged (addonkit.cfg over the addon's
##      plugin.cfg; an unchanged addon's plugin.cfg metadata comes from the
##      lock's `declared`), checked against the archives, project.godot and the
##      file system, and planned (Effects.plan). Any conflict rejects the run
##      with every conflict listed and nothing written. Addons without metadata
##      get detection suggestions in messages (never applied). --frozen also
##      fails when the planned ownership differs from the lock's
##      autoloads/files.
##   4. phase 2 (extra paths are first extracted to staging): 0. move the
##      managed paths that leave aside; 1. swap each addon folder, then the
##      managed paths of changed addons; 2. copy missing seed paths; 3. one
##      text edit of project.godot: enable the plugins of addons new to the
##      lock in this run (not an adopted folder), drop the removed ones from
##      editor_plugins/enabled, and rewrite the [autoload] lines addonkit owns;
##      4. write the lock; 5. delete the removed addons' folders. Everything
##      replaced in 0-1 stays in staging (.old) until the lock is written: any
##      failure up to the lock write restores the folders, extra paths,
##      project.godot and addonkit.lock. Addons already in the lock
##      (reinstalled or updated) and an adopted folder keep whatever enabled
##      state project.godot has.
##      Every command result also carries enable / disable / updated (sorted
##      names: new to the lock, removed, and re-swapped addons that were
##      already locked), empty when nothing applies or on failure, and
##      autoloads_plan {set: {name: path}, remove: PackedStringArray,
##      want: [{name, path}], owners: {name: package}} (the [autoload] entries
##      addonkit wants, the owned ones it drops, the wanted ones in their final
##      order, and the package owning each name in set or remove; empty on
##      failure).
##   5. after success, cached zips of urls no longer in the lock are pruned

const ConfigIO = preload("res://addons/addonkit/core/config_io.gd")
const Semver = preload("res://addons/addonkit/core/semver.gd")
const Resolver = preload("res://addons/addonkit/core/resolver.gd")
const Installer = preload("res://addons/addonkit/core/installer.gd")
const Archive = preload("res://addons/addonkit/core/archive.gd")
const Sources = preload("res://addons/addonkit/core/sources.gd")
const GithubProvider = preload("res://addons/addonkit/core/github_provider.gd")
const LockPlan = preload("res://addons/addonkit/core/lock_plan.gd")
const Effects = preload("res://addons/addonkit/core/effects.gd")
const Detect = preload("res://addons/addonkit/core/detect.gd")
const ProjectText = preload("res://addons/addonkit/core/project_text.gd")

const ROOT := "<root>"

var staging_root := "user://addonkit/staging"
var cache_root := "user://addonkit/cache"
var save_project_settings := true
## When false, the core never touches editor_plugins/enabled (neither
## ProjectSettings nor project.godot); the editor dock enables and disables
## plugins itself, using the enable / disable lists of the result.
var manage_plugins := true
## When false, the core never edits [autoload] in project.godot; the editor
## dock applies the result's autoloads_plan itself. Planning and the conflict
## checks run either way.
var manage_autoloads := true
## Optional hook: called once, synchronously, with the names about to be
## uninstalled, after the new addons and extra paths are in place and before
## project.godot is edited and the first addon folder is deleted.
var before_remove: Callable

## Returns the project's global script classes (as
## ProjectSettings.get_global_class_list()); tests replace it. An autoload may
## not be named like one of them.
var global_classes: Callable = func() -> Array: return ProjectSettings.get_global_class_list()

## Tests only: replaces Installer.swap_in for extra paths (see _swap_path).
var _swap_hook: Callable

var project_root: String
var manifest_path: String
var lock_path: String
var addons_root: String
## Its [editor_plugins] enabled line and [autoload] lines are edited when
## save_project_settings is on.
var project_file: String
var _fetcher


## Serves Installer downloads from the provider's byte cache.
class _CachedFetcher:
	extends RefCounted
	var _provider

	func _init(provider) -> void:
		_provider = provider

	func get_bytes(url: String) -> Dictionary:
		return await _provider.bytes_for(url)


func _init(fetcher, project_root: String = "res://") -> void:
	_fetcher = fetcher
	self.project_root = project_root
	manifest_path = project_root.path_join("addonkit.cfg")
	lock_path = project_root.path_join("addonkit.lock")
	addons_root = project_root.path_join("addons")
	project_file = project_root.path_join("project.godot")


# --- commands ---------------------------------------------------------------

func install(frozen: bool = false) -> Dictionary:
	return await _install(frozen, "", "install --frozen" if frozen else "install")


func add(name: String, source: String, range_str: String, adopt: bool) -> Dictionary:
	if not Installer.valid_name(name):
		return _fail("\"%s\": not a valid addon name; use a plain folder name such as my-addon." % name)
	if not ConfigIO.parse_source(source).ok:
		return _fail("%s: invalid source '%s'; use %s." % [name, source, ConfigIO.SOURCE_FORMS])
	if range_str != "" and not Semver.parse_range(range_str).ok:
		return _fail("%s: invalid version range '%s'; use ^X.Y.Z, ~X.Y.Z, =X.Y.Z or *." % [name, range_str])
	var st := _load()
	if not st.ok:
		return _fail(st.error)
	var spec: Dictionary = {}
	var prev: Dictionary = st.manifest.get(name, {})
	if str(prev.get("source", "")) == source:
		spec = prev.duplicate()
	spec["source"] = source
	if range_str == "":
		var listed: Dictionary = await _provider().versions(name, spec)
		if not listed.get("ok", false):
			return _fail("%s: %s" % [name, str(listed.get("error", "could not list versions"))])
		var best: Dictionary = Resolver.highest(listed.get("versions", []), [Semver.parse_range("*")])
		if best.is_empty():
			return _fail("%s: no released version found in %s; pass a range explicitly." % [name, source])
		range_str = "^" + Semver.to_str(best.version)
	spec["version"] = range_str
	var saved = _save_manifest()
	var err := ConfigIO.write_manifest_entry(manifest_path, name, spec)
	if err != OK:
		_restore_manifest(saved)
		return _fail("%s: cannot write %s (%s)." % [name, manifest_path, error_string(err)])
	var cmd := "add %s %s %s%s" % [name, source, range_str, " --adopt" if adopt else ""]
	var r: Dictionary = await _install(false, name if adopt else "", cmd)
	if not r.ok:
		_restore_manifest(saved)
		r.error += " addonkit.cfg was left as it was."
	return r


func update(name: String = "") -> Dictionary:
	if name != "" and not Installer.valid_name(name):
		return _fail("\"%s\": not a valid addon name." % name)
	var st := _load()
	if not st.ok:
		return _fail(st.error)
	if name != "" and not st.lock.has(name):
		return _fail("%s is not in addonkit.lock; add it with `add` or run `install` first." % name)
	var provider = _provider()
	var opts := {}
	if name != "":
		opts = {"floors": LockPlan.floors(st.lock), "latest": {name: true}}
	var plan: Dictionary = await _resolve_target(st, provider, "latest" if name == "" else "min", opts)
	if not plan.ok:
		return _fail(plan.error)
	return await _apply(st, provider, plan.target, false, "", "update %s" % name if name != "" else "update")


func remove(name: String) -> Dictionary:
	if not Installer.valid_name(name):
		return _fail("\"%s\": not a valid addon name." % name)
	var st := _load()
	if not st.ok:
		return _fail(st.error)
	if not st.manifest.has(name):
		var listed: Array = st.manifest.keys()
		listed.sort()
		return _fail("%s is not in addonkit.cfg; it lists: %s." % [name, ", ".join(listed) if not listed.is_empty() else "nothing"])
	var saved = _save_manifest()
	var err := ConfigIO.remove_manifest_entry(manifest_path, name)
	if err != OK:
		return _fail("%s: cannot write %s (%s)." % [name, manifest_path, error_string(err)])
	st.manifest.erase(name)
	var provider = _provider()
	var plan: Dictionary = await _resolve_target(st, provider, "min", {"floors": LockPlan.floors(st.lock)})
	var r: Dictionary
	if not plan.ok:
		r = _fail(plan.error)
	else:
		r = await _apply(st, provider, plan.target, false, "", "remove %s" % name)
	if not r.ok:
		_restore_manifest(saved)
		r.error += " addonkit.cfg was left as it was."
		return r
	if plan.target.has(name):
		r.messages.append("%s is still required by %s" % [name, ", ".join(plan.target[name].requested_by)])
	return r


func why(name: String) -> Dictionary:
	if not Installer.valid_name(name):
		return _fail("\"%s\": not a valid addon name." % name)
	var st := _load()
	if not st.ok:
		return _fail(st.error)
	if not st.lock.has(name):
		return _fail("%s is not in addonkit.lock; run `install` or check the name." % name)
	return {"ok": true, "messages": LockPlan.why_paths(st.lock, name), "error": ""}


## Synchronous and offline: one row per manifest or lock name, sorted by name,
## for the editor dock's table. {ok, error, rows}; each row is
## {name, range, source, locked, requested_by, state}. range is the manifest
## range ("" for a transitive dependency); locked is the lock version or "".
## state: "unused" (locked, nothing reaches it), "needs install" (the manifest
## wants it and the lock does not cover it), "missing" (locked but its folder is
## gone), else "installed". Writes nothing.
func status() -> Dictionary:
	var st := _load()
	if not st.ok:
		return {"ok": false, "error": st.error, "rows": []}
	var drifting := {}
	for line in LockPlan.drift(st.manifest, st.lock):
		drifting[line.get_slice(" (", 0)] = true
	var names := {}
	for name in st.manifest:
		names[name] = true
	for name in st.lock:
		names[name] = true
	var rows: Array = []
	for name in _sorted(names):
		var spec: Dictionary = st.manifest.get(name, {})
		var e: Dictionary = st.lock.get(name, {})
		var by := PackedStringArray()
		for r in e.get("requested_by", []):
			if r != ROOT:
				by.append(r)
		var state := "installed"
		if drifting.has(name):
			state = "needs install" if st.manifest.has(name) else "unused"
		elif not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(addons_root.path_join(name))):
			state = "missing"
		rows.append({
			"name": name,
			"range": str(spec.get("version", "")) if st.manifest.has(name) else "",
			"source": str(spec.get("source", e.get("source", ""))),
			"locked": str(e.get("version", "")),
			"requested_by": by,
			"state": state,
		})
	return {"ok": true, "error": "", "rows": rows}


## Reads only tag lists (no archive downloads). For each locked addon:
## "name current -> wanted", wanted being the highest version its manifest
## range allows (latest for a transitive dependency), plus
## "(latest X, outside range R)" when a newer version exists beyond the range.
## Never suggests a version below the locked one (a locked prerelease, or a
## tag deleted upstream). An addon whose tags cannot be listed gets a
## "name: error" line; the others are still reported and ok is false.
func outdated() -> Dictionary:
	var st := _load()
	if not st.ok:
		return _fail(st.error)
	var provider = _provider()
	var any := Semver.parse_range("*")
	var msgs := PackedStringArray()
	var failed := PackedStringArray()
	for name in _sorted(st.lock):
		var e: Dictionary = st.lock[name]
		var spec: Dictionary = st.manifest[name] if st.manifest.has(name) else _transitive_spec(e)
		var listed: Dictionary = await provider.versions(name, spec)
		if not listed.get("ok", false):
			var err := str(listed.get("error", "could not list versions"))
			msgs.append(err if err.begins_with(name + ": ") else "%s: %s" % [name, err])
			failed.append(name)
			continue
		var available: Array = listed.get("versions", [])
		var current := Semver.parse(e.version)
		var range_s := ""
		var top := Resolver.highest(available, [any])
		var wanted: Dictionary = top.get("version", {})
		if st.manifest.has(name):
			range_s = str(spec.get("version", "*"))
			wanted = Resolver.highest(available, [Semver.parse_range(range_s)]).get("version", {})
		if not _newer(wanted, current):
			wanted = current
		var latest: Dictionary = top.get("version", {})
		if not _newer(latest, wanted):
			latest = wanted
		if not _newer(wanted, current) and not _newer(latest, current):
			continue
		var line := "%s %s -> %s" % [name, e.version, Semver.to_str(wanted)]
		if _newer(latest, wanted):
			line += " (latest %s, outside range %s)" % [Semver.to_str(latest), range_s]
		msgs.append(line)
	if not failed.is_empty():
		return _fail("could not list versions for %s; check the source and network, then re-run `outdated`." % ", ".join(failed), msgs)
	if msgs.is_empty():
		msgs.append("all addons are up to date")
	return {"ok": true, "messages": msgs, "error": ""}


## True when a and b are parsed versions and a > b.
static func _newer(a: Dictionary, b: Dictionary) -> bool:
	return a.get("ok", false) and b.get("ok", false) and Semver.compare(a, b) > 0


## The spec a transitive lock entry was resolved with, as far as the lock
## records it: its source, and the tag prefix its locked tag implies.
static func _transitive_spec(e: Dictionary) -> Dictionary:
	var spec := {"source": e.source}
	var tag: String = e.tag
	var version: String = e.version
	if tag.ends_with(version) and tag.length() > version.length():
		spec["tag_prefix"] = tag.substr(0, tag.length() - version.length())
	return spec


# --- shared flow ------------------------------------------------------------

## cmd: the command line to re-run after a partial failure.
func _install(frozen: bool, adopt_name: String, cmd: String) -> Dictionary:
	var st := _load()
	if not st.ok:
		return _fail(st.error)
	var drift := LockPlan.drift(st.manifest, st.lock)
	if frozen:
		if not st.lock_exists:
			return _fail("addonkit.lock not found; run install without --frozen to create it.")
		if not drift.is_empty():
			return _fail("addonkit.lock is out of date for %s; run `install` (or `update`) without --frozen to refresh it." % ", ".join(drift))
	var provider = _provider()
	if drift.is_empty():
		return await _apply(st, provider, LockPlan.target_from_lock(st.lock), frozen, adopt_name, cmd)
	var plan: Dictionary = await _resolve_target(st, provider, "min", {"floors": LockPlan.floors(st.lock)})
	if not plan.ok:
		return _fail(plan.error)
	return await _apply(st, provider, plan.target, false, adopt_name, cmd)


## Resolves the manifest and turns the picks into a target with download urls.
## An unchanged pick (same tag, url and source as the lock) keeps the locked
## sha256, so it is verified when reinstalled and skipped when already present.
## A new pick from a registry is verified against the sha256 of its index.
func _resolve_target(st: Dictionary, provider, mode: String, opts: Dictionary) -> Dictionary:
	var res: Dictionary = await Resolver.new().resolve(st.manifest, provider, mode, opts)
	if not res.ok:
		return {"ok": false, "target": {}, "error": res.error}
	var target := {}
	for name in _sorted(res.picks):
		var pick: Dictionary = res.picks[name]
		var u: Dictionary = await provider.url_for(name, pick.spec, pick.tag)
		if not u.ok:
			return {"ok": false, "target": {}, "error": u.error}
		var source := str(pick.spec.get("source", ""))
		var old: Dictionary = st.lock.get(name, {})
		var same: bool = not old.is_empty() and old.tag == pick.tag and old.url == u.url and old.source == source
		target[name] = {
			"version": Semver.to_str(pick.version), "tag": pick.tag, "url": u.url,
			"sha256": old.sha256 if same else str(u.get("sha256", "")), "path_hint": str(pick.spec.get("path", "")),
			"source": source, "requested_by": pick.requested_by,
		}
	return {"ok": true, "target": target, "error": ""}


func _apply(st: Dictionary, provider, target: Dictionary, frozen: bool, adopt_name: String, cmd: String) -> Dictionary:
	var old: Dictionary = st.lock
	var msgs := PackedStringArray()
	var names := _sorted(target)
	var todo: Array = []
	var info := {} # name -> _probe() result, for the addons swapped in this run
	# Phase 1: everything that could fail before a folder changes.
	for name in names:
		var t: Dictionary = target[name]
		var o: Dictionary = old.get(name, {})
		var exists := DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(addons_root.path_join(name)))
		var current: bool = exists and not o.is_empty() and o.tag == t.tag and t.sha256 != "" and o.sha256 == t.sha256
		if exists and not old.has(name) and name != adopt_name:
			return _fail("%s: %s already exists and is not managed by addonkit. Re-run `add %s` with --adopt to take it over (its files will be replaced), or move it away." % [
				name, addons_root.path_join(name), name], msgs)
		if current and not frozen:
			continue
		var b: Dictionary = await provider.bytes_for(t.url, t.sha256)
		if not b.ok:
			return _fail("%s: download failed: %s" % [name, b.error], msgs)
		var got := Archive.sha256_bytes(b.bytes)
		if t.sha256 != "" and got != t.sha256:
			return _fail("%s: checksum mismatch (expected %s, got %s). The download may be corrupt or the release changed; run `update %s` to refresh addonkit.lock." % [
				name, t.sha256, got, name], msgs)
		if not current:
			todo.append(name)
			var probe := _probe(name, t.path_hint, b.bytes, _consumer(st.manifest, name))
			if not probe.ok:
				return _fail("%s Nothing was changed." % probe.error, msgs)
			info[name] = probe
			msgs.append_array(probe.messages)
	# Declared effects of the whole target, checked before anything is written.
	var eff := _plan_effects(st, target, info, adopt_name)
	if not eff.ok:
		return _fail("%s Nothing was changed." % "\n".join(eff.conflicts), msgs)
	msgs.append_array(eff.warnings)
	if frozen:
		var stale := PackedStringArray()
		for name in names:
			var own: Dictionary = eff.owned.get(name, {"autoloads": {}, "files": []})
			var o: Dictionary = old.get(name, {})
			if own.autoloads != o.get("autoloads", {}) or _sorted_list(own.files) != _sorted_list(o.get("files", [])):
				stale.append("%s (autoloads or extra paths changed)" % name)
		if not stale.is_empty():
			return _fail("addonkit.lock is out of date for %s; run `install` (or `update`) without --frozen to refresh it." % ", ".join(stale), msgs)
	# Extra-path sources, extracted to staging before anything in the project
	# changes (leftovers of an interrupted run are cleaned first). A run whose
	# roll back failed left copies only staging holds: refuse until the user
	# recovered them.
	var staging := ProjectSettings.globalize_path(staging_root)
	var marker := staging.path_join(Installer.RESTORE_FAILED)
	if FileAccess.file_exists(marker):
		return _fail("A previous run could not restore everything; the copies it lists are still in %s:\n%s\nRecover them by hand, then delete %s and re-run `%s`. Nothing was changed." % [
			staging_root, FileAccess.get_file_as_string(marker).strip_edges(), marker, cmd], msgs)
	Installer.clean_staging(staging_root)
	var paths_dir := staging.path_join(Installer.PATHS_DIR)
	var prep: Dictionary = await _extract_paths(provider, target, todo, old, eff, paths_dir)
	if not prep.ok:
		Installer.clean_staging(staging_root)
		return _fail("%s Nothing was changed." % prep.error, msgs)
	var doomed := PackedStringArray()
	for name in _sorted(old):
		if not target.has(name):
			doomed.append(name)
	# Phase 2. Steps 0-3 (and the lock write) record what they replace in `rb`;
	# any failure there puts everything back (_roll_back).
	var rb := {"journal": [], "project": null, "project_written": false, "lock": null, "lock_written": false,
		"project_saved": staging.path_join(Installer.PROJECT_SAVED), "lock_saved": staging.path_join(Installer.LOCK_SAVED)}
	# The restore copies live in staging, which nothing else may have created
	# yet (a run that installs nothing). A failure surfaces when saving.
	DirAccess.make_dir_recursive_absolute(staging)
	if FileAccess.file_exists(project_file):
		rb.project = FileAccess.get_file_as_bytes(project_file)
	if FileAccess.file_exists(lock_path):
		rb.lock = FileAccess.get_file_as_bytes(lock_path)
	# 0. Remove the managed paths that leave (moved aside, not deleted).
	var n_old := 0
	for e in eff.paths_remove:
		var live := _rel_abs(e.rel)
		if not Installer.exists_any(live):
			continue
		var old_abs := paths_dir.path_join("%s.old" % e.owner).path_join(str(n_old))
		n_old += 1
		if _swap_path("", live, old_abs) != OK:
			return _fail(_roll_back(rb, "%s: cannot move %s aside." % [e.owner, e.rel], cmd), msgs)
		rb.journal.append({"live": live, "old": old_abs, "label": "res://" + e.rel})
	# 1. Swap addon folders, then the managed paths of each changed package.
	var inst = Installer.new(_CachedFetcher.new(provider), addons_root, staging_root)
	var new_lock := {}
	var addons_abs := ProjectSettings.globalize_path(addons_root)
	if not todo.is_empty():
		_note_mkdir(rb, addons_abs)
	for name in names:
		var t: Dictionary = target[name]
		var own: Dictionary = eff.owned.get(name, {})
		var entry := {"version": t.version, "source": t.source, "tag": t.tag, "url": t.url,
			"sha256": t.sha256, "path": t.path_hint, "requested_by": t.requested_by,
			"autoloads": own.get("autoloads", {}), "files": own.get("files", []),
			"declared": info[name].declared if info.has(name) else old.get(name, {}).get("declared", {})}
		if todo.has(name):
			var r: Dictionary = await inst.install_one(name, t.url, t.sha256, t.path_hint, name == adopt_name, old, Callable(), true)
			if not r.ok:
				return _fail(_roll_back(rb, r.error, cmd), msgs)
			rb.journal.append({"live": addons_abs.path_join(name), "old": r.old_dir, "label": addons_root.path_join(name)})
			entry.sha256 = r.sha256
			entry.path = r.path
			if old.has(name) and old[name].version != t.version:
				msgs.append("updated %s %s -> %s" % [name, old[name].version, t.version])
			else:
				msgs.append("installed %s %s" % [name, t.version])
		else:
			entry.path = old[name].path
			msgs.append("%s %s up to date" % [name, t.version])
		new_lock[name] = entry
	for e in eff.paths_swap:
		var src := paths_dir.path_join("%s.new" % e.owner).path_join(e.rel)
		if not prep.extracted.has(src):
			continue # unchanged package, path already in place
		var live := _rel_abs(e.rel)
		var old_abs := paths_dir.path_join("%s.old" % e.owner).path_join(str(n_old))
		n_old += 1
		var had := Installer.exists_any(live)
		_note_mkdir(rb, live.get_base_dir())
		if _swap_path(src, live, old_abs) != OK:
			return _fail(_roll_back(rb, "%s: cannot move %s into place." % [e.owner, e.rel], cmd), msgs)
		rb.journal.append({"live": live, "old": old_abs if had else "", "label": "res://" + e.rel})
	# 2. Seeds, only where nothing exists now.
	for e in eff.paths_seed:
		var live := _rel_abs(e.rel)
		if Installer.exists_any(live):
			continue
		var src := paths_dir.path_join("%s.new" % e.owner).path_join(e.rel)
		_note_mkdir(rb, live.get_base_dir())
		if _swap_path(src, live, "") != OK:
			return _fail(_roll_back(rb, "%s: cannot copy %s into place." % [e.owner, e.rel], cmd), msgs)
		rb.journal.append({"live": live, "old": "", "label": "res://" + e.rel})
		msgs.append("copied %s (seed)" % e.rel)
	if not doomed.is_empty() and before_remove.is_valid():
		before_remove.call(doomed)
	# Only addons new to the lock whose folder did not exist before are enabled,
	# and only when the folder has a plugin.cfg (a library addon has no editor
	# plugin to enable; the dock enables every name listed here).
	# Addons the lock already managed, and an adopted folder, keep whatever
	# state project.godot gives them (the user may have disabled them, or a
	# fresh clone already lists them).
	var enable := PackedStringArray()
	var updated := PackedStringArray()
	for name in todo:
		if not old.has(name) and name != adopt_name:
			if Installer.has_plugin_cfg(addons_root, name):
				enable.append(name)
		elif old.has(name):
			updated.append(name)
	# 3. One text edit of project.godot: the plugin list and [autoload].
	var plugins_change := manage_plugins and (not enable.is_empty() or not doomed.is_empty())
	var pw := _write_project(rb, plugins_change, enable, doomed, eff, old)
	if not pw.ok:
		return _fail(_roll_back(rb, pw.error, cmd), msgs)
	msgs.append_array(pw.messages)
	# 4. The lock.
	var wrote_lock := false
	if not frozen and (st.lock_exists or not new_lock.is_empty()):
		if rb.lock != null and not _put_bytes(rb.lock_saved, rb.lock):
			return _fail(_roll_back(rb, "cannot write %s." % rb.lock_saved, cmd), msgs)
		rb.lock_written = true
		var err := ConfigIO.write_lock(lock_path, new_lock)
		if err != OK:
			return _fail(_roll_back(rb, "cannot write %s (%s)." % [lock_path, error_string(err)], cmd), msgs)
		wrote_lock = true
	if plugins_change:
		Installer.update_plugin_list(enable, doomed, addons_root, "")
	_drop_saved(rb)
	Installer.clean_staging(staging_root)
	# 5. Orphans' folders.
	var removed := PackedStringArray()
	for name in doomed:
		if inst.uninstall(name) != OK:
			return _fail("%s: cannot delete %s; remove the folder by hand." % [name, addons_root.path_join(name)], msgs)
		removed.append(name)
		msgs.append("removed %s" % name)
	if wrote_lock:
		var keep: Array = []
		for name in new_lock:
			keep.append(new_lock[name].url)
		provider.prune(keep)
	var installed := []
	for name in todo:
		installed.append({"name": name, "source": target[name].source, "version": target[name].version, "url": target[name].url})
	var owners := {}
	for n in eff.set:
		owners[n] = _owner_of(eff.owned, n)
	for n in eff.remove:
		owners[n] = _owner_of(old, n)
	return {"ok": true, "messages": msgs, "error": "", "enable": enable, "disable": removed, "updated": updated, "installed": installed,
		"autoloads_plan": {"set": eff.set, "remove": eff.remove, "want": eff.want, "owners": owners}}


## Absolute path of a project-relative path.
func _rel_abs(rel: String) -> String:
	return ProjectSettings.globalize_path(project_root.path_join(rel))


## Records the topmost missing folder of `abs_dir` (created by the next move),
## so a roll back removes it again when it is left empty.
static func _note_mkdir(rb: Dictionary, abs_dir: String) -> void:
	var top := ""
	var d := abs_dir
	while d != "" and not DirAccess.dir_exists_absolute(d):
		top = d
		var up := d.get_base_dir()
		if up == d:
			break
		d = up
	if top != "":
		rb.journal.append({"mkdir": top})


## Extracts, from each package's verified archive, the extra paths phase 2
## places: every managed path of a package swapped in this run, the managed
## paths an unchanged package does not have in place yet (new to its lock
## `files` or missing on disk), and every seed path. Each goes to
## <paths_dir>/<owner>.new/<rel>. {ok, error, extracted: {abs src: true}}
func _extract_paths(provider, target: Dictionary, todo: Array, old: Dictionary, eff: Dictionary, paths_dir: String) -> Dictionary:
	var out := {"ok": false, "error": "", "extracted": {}}
	var rels := {} # owner -> PackedStringArray
	for e in eff.paths_swap:
		var prev: Array = old.get(e.owner, {}).get("files", [])
		if not todo.has(e.owner) and prev.has(e.rel) and Installer.exists_any(_rel_abs(e.rel)):
			continue
		if not rels.has(e.owner):
			rels[e.owner] = PackedStringArray()
		rels[e.owner].append(e.rel)
	for e in eff.paths_seed:
		if not rels.has(e.owner):
			rels[e.owner] = PackedStringArray()
		rels[e.owner].append(e.rel)
	for owner in _sorted(rels):
		var t: Dictionary = target[owner]
		var b: Dictionary = await provider.bytes_for(t.url, t.sha256)
		if not b.ok:
			out.error = "%s: download failed: %s" % [owner, b.error]
			return out
		if t.sha256 != "" and Archive.sha256_bytes(b.bytes) != t.sha256:
			out.error = "%s: checksum mismatch (expected %s, got %s). Run `update %s` to refresh addonkit.lock." % [
				owner, t.sha256, Archive.sha256_bytes(b.bytes), owner]
			return out
		if DirAccess.make_dir_recursive_absolute(paths_dir) != OK:
			out.error = "%s: cannot create staging folder %s." % [owner, paths_dir]
			return out
		var zip_path := paths_dir.path_join(owner + ".zip")
		var f := FileAccess.open(zip_path, FileAccess.WRITE)
		if f == null:
			out.error = "%s: cannot write %s." % [owner, zip_path]
			return out
		f.store_buffer(b.bytes)
		var werr := f.get_error()
		f.close()
		var dest := paths_dir.path_join(owner + ".new")
		var ex := {"ok": false, "error": "cannot write %s" % zip_path}
		if werr == OK:
			ex = Archive.extract_paths(zip_path, Archive.root_of(zip_path), rels[owner], dest)
		DirAccess.remove_absolute(zip_path)
		if not ex.ok:
			out.error = "%s: cannot extract its extra paths: %s." % [owner, ex.error]
			return out
		for rel in rels[owner]:
			out.extracted[dest.path_join(rel)] = true
	out.ok = true
	return out


## Step 3: edits project.godot once, as text: the plugin list (when
## `plugins_change`) and [autoload] (when manage_autoloads, and some autoload
## is wanted now or was owned before). Written only when
## save_project_settings is on and the text changed; the write is recorded in
## `rb`. {ok, error, messages}
func _write_project(rb: Dictionary, plugins_change: bool, enable: PackedStringArray, disable: PackedStringArray, eff: Dictionary, old: Dictionary) -> Dictionary:
	var out := {"ok": true, "error": "", "messages": PackedStringArray()}
	if not save_project_settings or not FileAccess.file_exists(project_file):
		return out
	# Nothing declared now and nothing owned before: [autoload] is not ours to
	# read or edit (a project without declared autoloads behaves as in 0.1.0).
	var autoloads_change: bool = manage_autoloads and not (eff.want.is_empty() and eff.owned_before.is_empty())
	if not plugins_change and not autoloads_change:
		return out
	var text := FileAccess.get_file_as_string(project_file)
	var edited := text
	if plugins_change:
		var sp := ProjectText.splice_plugins(edited, enable, disable, addons_root)
		if sp.parse:
			out.ok = false
			out.error = "cannot parse %s; fix it, then re-run." % project_file
			return out
		if not sp.ok:
			out.ok = false
			out.error = "cannot safely edit the plugin list in %s%s." % [project_file, " (%s)" % sp.error if sp.error != "" else ""]
			return out
		edited = sp.text
	if autoloads_change:
		# Owned names that are neither kept nor removed (changed by hand) stay.
		var owned := PackedStringArray()
		for n in eff.owned_before:
			if eff.set.has(n) or eff.remove.has(n):
				owned.append(n)
		var before := {}
		var ra := ProjectText.read_autoloads(edited)
		if ra.ok:
			for e in ra.entries:
				before[e[0]] = e[1]
		var sa := ProjectText.splice_autoloads(edited, eff.want, owned)
		if not sa.ok:
			out.ok = false
			out.error = "cannot safely edit [autoload] in %s (%s)." % [project_file, sa.error]
			return out
		edited = sa.text
		var after := {}
		var rafter := ProjectText.read_autoloads(edited)
		if rafter.ok:
			for e in rafter.entries:
				after[e[0]] = e[1]
		for w in eff.want:
			if before.get(w.name, "") != "*" + str(w.path):
				out.messages.append("autoload added %s (%s)" % [w.name, _owner_of(eff.owned, w.name)])
		for n in eff.remove:
			if before.has(n) and not after.has(n):
				out.messages.append("autoload removed %s (%s)" % [n, _owner_of(old, n)])
	if edited == text:
		return out
	if not _put_bytes(rb.project_saved, rb.project):
		out.ok = false
		out.error = "cannot write %s." % rb.project_saved
		return out
	var f := FileAccess.open(project_file, FileAccess.WRITE)
	if f == null:
		out.ok = false
		out.error = "cannot write %s (%s)." % [project_file, error_string(FileAccess.get_open_error())]
		return out
	rb.project_written = true
	f.store_string(edited)
	var err := f.get_error()
	f.close()
	if err != OK:
		out.ok = false
		out.error = "cannot write %s (%s)." % [project_file, error_string(err)]
	return out


## The package owning autoload `autoload_name` in `owned` ({pkg: {autoloads}},
## as in Effects.plan's `owned` or a lock), "?" when none.
static func _owner_of(owned: Dictionary, autoload_name: String) -> String:
	for p in owned:
		if owned[p].get("autoloads", {}).has(autoload_name):
			return p
	return "?"


## The consumer metadata of a manifest (direct) entry: only the effect keys it
## sets. Transitive dependencies have none.
static func _consumer(manifest: Dictionary, name: String) -> Dictionary:
	var c := {}
	if manifest.has(name):
		for k in ConfigIO.EFFECT_KEYS:
			if manifest[name].has(k):
				c[k] = manifest[name][k]
	return c


## Reads a verified archive before anything is installed: writes the bytes to
## <staging>/<name>.probe.zip, locates the addon, parses the author metadata
## of its plugin.cfg, lists the entries and, for metadata neither source
## declares, runs detection. The probe zip is always deleted.
## {ok, error, declared, root, prefix, entries, messages}
func _probe(name: String, path_hint: String, bytes: PackedByteArray, consumer: Dictionary) -> Dictionary:
	var out := {"ok": false, "error": "", "declared": {}, "root": "", "prefix": "",
		"entries": PackedStringArray(), "messages": PackedStringArray()}
	var staging := ProjectSettings.globalize_path(staging_root)
	if DirAccess.make_dir_recursive_absolute(staging) != OK:
		out.error = "%s: cannot create staging folder %s." % [name, staging_root]
		return out
	var zip_path := staging.path_join(name + ".probe.zip")
	var f := FileAccess.open(zip_path, FileAccess.WRITE)
	if f == null:
		out.error = "%s: cannot write %s." % [name, zip_path]
		return out
	f.store_buffer(bytes)
	var err := f.get_error()
	f.close()
	if err != OK:
		DirAccess.remove_absolute(zip_path)
		out.error = "%s: cannot write %s." % [name, zip_path]
		return out
	var loc := Archive.locate(zip_path, name, path_hint)
	if not loc.ok:
		DirAccess.remove_absolute(zip_path)
		out.error = loc.error
		return out
	out.prefix = loc.prefix
	out.root = Archive.root_of(zip_path)
	out.entries = Archive.list(zip_path)
	var pa := Effects.parse_author(loc.plugin_cfg_text)
	if pa.ok:
		out.declared = pa.declared
	else:
		out.messages.append("%s: %s; its [autoloads] and [extra_paths] were ignored." % [name, pa.error])
	var have_autoloads: bool = consumer.has("autoloads") or out.declared.has("autoloads")
	var have_paths: bool = consumer.has("extra_paths") or out.declared.has("extra_paths")
	if not (have_autoloads and have_paths):
		var found := Detect.scan(zip_path, loc.prefix, loc.plugin_cfg_text, name)
		out.messages.append_array(Detect.messages(name, found, have_autoloads, have_paths))
	DirAccess.remove_absolute(zip_path)
	out.ok = true
	return out


## Merges the metadata of every target addon and runs Effects.plan against
## project.godot, the lock and the file system. Adds the merge errors, the
## files missing from swapped archives and the autoload files of unchanged
## packages missing on disk to the plan's conflicts (ok false then).
func _plan_effects(st: Dictionary, target: Dictionary, info: Dictionary, adopt_name: String) -> Dictionary:
	var old: Dictionary = st.lock
	var lines := PackedStringArray()
	var packages := {}
	var any_autoloads := false
	var classes := {}
	for c in global_classes.call():
		classes[str(c.get("class", ""))] = true
	for name in _sorted(target):
		var declared: Dictionary = info[name].declared if info.has(name) else old.get(name, {}).get("declared", {})
		var m := Effects.merge(name, _consumer(st.manifest, name), declared)
		if not m.ok:
			lines.append("%s. Fix its entry in addonkit.cfg (a key set there replaces the addon's plugin.cfg one; {} turns it off)." % m.error)
			packages[name] = {"autoloads": {}, "extra_paths": {}, "adopt": name == adopt_name}
			continue
		var clash := false
		for an in _sorted(m.autoloads):
			if classes.has(an):
				lines.append("%s: autoload '%s' collides with a global script class (class_name). Fix its entry in addonkit.cfg (a key set there replaces the addon's plugin.cfg one; {} turns it off)." % [name, an])
				clash = true
		if clash:
			packages[name] = {"autoloads": {}, "extra_paths": {}, "adopt": name == adopt_name}
			continue
		packages[name] = {"autoloads": m.autoloads, "extra_paths": m.extra_paths, "adopt": name == adopt_name}
		any_autoloads = any_autoloads or not m.autoloads.is_empty()
		if info.has(name):
			lines.append_array(_missing_in_archive(name, target[name].version, info[name], m))
		else:
			lines.append_array(_missing_on_disk(name, target[name].version, old.get(name, {}).get("files", []), m))
	for name in old:
		any_autoloads = any_autoloads or not old[name].get("autoloads", {}).is_empty()
	var project := []
	if FileAccess.file_exists(project_file):
		var ra := ProjectText.read_autoloads(FileAccess.get_file_as_string(project_file))
		if ra.ok:
			project = ra.entries
		elif any_autoloads:
			lines.append("cannot parse %s; fix it, then re-run (addonkit needs its [autoload] section)." % project_file)
	var root := project_root
	var exists := func(rel: String) -> bool:
		var g := ProjectSettings.globalize_path(root.path_join(rel))
		return DirAccess.dir_exists_absolute(g) or FileAccess.file_exists(g)
	var eff := Effects.plan({"packages": packages, "order": _dep_order(target), "lock": old,
		"project": project, "exists": exists})
	lines.append_array(eff.conflicts)
	eff.conflicts = lines
	eff.ok = lines.is_empty()
	return eff


## Conflict lines for declared extra paths and autoload files that the
## verified archive of `name` does not contain.
static func _missing_in_archive(name: String, version: String, probe: Dictionary, m: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	var entries: PackedStringArray = probe.entries
	var managed := []
	var rels: Array = m.extra_paths.keys()
	rels.sort()
	for rel in rels:
		if m.extra_paths[rel] == "managed":
			managed.append(rel)
		if not _in_archive(entries, probe.root + rel):
			out.append("%s: extra path %s is not in the archive of %s %s. Fix \"extra_paths\" for %s in addonkit.cfg (it replaces the addon's plugin.cfg one)." % [
				name, rel, name, version, name])
	var addon := "res://addons/%s/" % name
	var names: Array = m.autoloads.keys()
	names.sort()
	for n in names:
		var path: String = m.autoloads[n]
		if not Effects.owns_path(name, managed, path):
			continue # Effects.plan reports it
		var entry: String = probe.prefix + path.substr(addon.length()) if path.begins_with(addon) else probe.root + path.trim_prefix("res://")
		if not entries.has(entry):
			out.append("%s: autoload %s points at %s, which is not in the archive of %s %s. Fix \"autoloads\" for %s in addonkit.cfg (it replaces the addon's plugin.cfg one)." % [
				name, n, path, name, version, name])
	return out


## Conflict lines for the autoload files of an unchanged (not swapped)
## package that are not on disk: in its addon folder, or in a managed extra
## path it already owns (in its lock `files`) that is in place. A file inside
## a managed path extracted in this run is not checked here.
func _missing_on_disk(name: String, version: String, files: Array, m: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	var managed := []
	for rel in m.extra_paths:
		if m.extra_paths[rel] == "managed":
			managed.append(rel)
	var names: Array = m.autoloads.keys()
	names.sort()
	for n in names:
		var path: String = m.autoloads[n]
		if not Effects.owns_path(name, managed, path):
			continue # Effects.plan reports it
		var rel := path.trim_prefix("res://")
		if not path.begins_with("res://addons/%s/" % name):
			var in_place := false
			for mrel in managed:
				if (rel == mrel or rel.begins_with(mrel + "/")) and files.has(mrel) and Installer.exists_any(_rel_abs(mrel)):
					in_place = true
			if not in_place:
				continue
		if not FileAccess.file_exists(_rel_abs(rel)):
			out.append("%s: autoload %s points at %s, which is not in %s %s as installed. Fix \"autoloads\" for %s in addonkit.cfg (it replaces the addon's plugin.cfg one)." % [
				name, n, path, name, version, name])
	return out


## True when `full` is an entry of the archive, or a folder with entries.
static func _in_archive(entries: PackedStringArray, full: String) -> bool:
	if entries.has(full):
		return true
	for e in entries:
		if e.begins_with(full + "/"):
			return true
	return false


## Target names with every addon after the addons it requests (from
## requested_by; "<root>" ignored), ties by name. A cycle is broken by name.
static func _dep_order(target: Dictionary) -> Array:
	var needs := {} # name -> {dependency: true}
	for n in target:
		needs[n] = {}
	for n in target:
		for r in target[n].get("requested_by", []):
			if r != ROOT and r != n and target.has(r):
				needs[r][n] = true
	var names := _sorted(target)
	var out := []
	var placed := {}
	while out.size() < names.size():
		var pick := ""
		for n in names:
			if placed.has(n):
				continue
			var ready := true
			for d in needs[n]:
				if not placed.has(d):
					ready = false
					break
			if ready:
				pick = n
				break
		if pick == "":
			for n in names:
				if not placed.has(n):
					pick = n
					break
		out.append(pick)
		placed[pick] = true
	return out


static func _sorted_list(a: Array) -> Array:
	var out := a.duplicate()
	out.sort()
	return out


## After a failure in phase 2 before the lock is in place: puts back
## everything `rb` recorded, newest first (new content removed, the .old
## copies moved back, created folders removed when empty, project.godot and
## addonkit.lock rewritten with their saved bytes). Returns the error message.
func _roll_back(rb: Dictionary, error: String, cmd: String) -> String:
	var stuck := PackedStringArray()
	if rb.project_written and not _put_bytes(project_file, rb.project):
		stuck.append("%s (its previous copy is in %s)" % [project_file, rb.project_saved] if rb.project != null else project_file)
	if rb.lock_written and not _put_bytes(lock_path, rb.lock):
		stuck.append("%s (its previous copy is in %s)" % [lock_path, rb.lock_saved] if rb.lock != null else lock_path)
	var j: Array = rb.journal
	for i in range(j.size() - 1, -1, -1):
		var e: Dictionary = j[i]
		if e.has("mkdir"):
			_remove_empty_dirs(e.mkdir)
		elif Installer.restore(e.live, e.old) != OK:
			stuck.append("%s (its previous copy is in %s)" % [e.label, e.old] if e.old != "" else e.label)
	if not stuck.is_empty():
		var staging := ProjectSettings.globalize_path(staging_root)
		DirAccess.make_dir_recursive_absolute(staging)
		var marker := staging.path_join(Installer.RESTORE_FAILED)
		var msg := "%s Could not restore %s; check it by hand before re-running `%s`." % [error, ", ".join(stuck), cmd]
		if not _put_bytes(marker, ("\n".join(stuck) + "\n").to_utf8_buffer()):
			msg += " Could not write %s either, so the next run may clean the copies listed above; recover them first." % marker
		return msg
	_drop_saved(rb)
	Installer.clean_staging(staging_root)
	return "%s Rolled back: the addons, extra paths, project.godot and addonkit.lock are as they were. Fix the problem and re-run `%s`." % [error, cmd]


## Deletes the saved copies of project.godot and addonkit.lock.
static func _drop_saved(rb: Dictionary) -> void:
	for k in ["project_saved", "lock_saved"]:
		if FileAccess.file_exists(rb[k]):
			DirAccess.remove_absolute(rb[k])


## Moves an extra path (Installer.swap_in); `_swap_hook`, when set (tests
## only), is called instead with the same arguments.
func _swap_path(new_abs: String, live_abs: String, old_abs: String) -> int:
	if _swap_hook.is_valid():
		return _swap_hook.call(new_abs, live_abs, old_abs)
	return Installer.swap_in(new_abs, live_abs, old_abs)


## Writes `saved` (bytes, or null = the file did not exist) back to `path`.
static func _put_bytes(path: String, saved) -> bool:
	if saved == null:
		return not FileAccess.file_exists(path) or DirAccess.remove_absolute(ProjectSettings.globalize_path(path)) == OK
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_buffer(saved)
	var err := f.get_error()
	f.close()
	return err == OK


## Removes `abs_dir` and its sub-folders when they hold no files.
static func _remove_empty_dirs(abs_dir: String) -> void:
	var da := DirAccess.open(abs_dir)
	if da == null:
		return
	da.include_hidden = true
	for d in da.get_directories():
		if not da.is_link(abs_dir.path_join(d)):
			_remove_empty_dirs(abs_dir.path_join(d))
	DirAccess.remove_absolute(abs_dir) # fails, harmlessly, when not empty


# --- helpers ----------------------------------------------------------------

## {ok, error, manifest, lock, lock_exists}
func _load() -> Dictionary:
	var m := ConfigIO.read_deps(manifest_path)
	if not m.ok:
		return {"ok": false, "error": "%s. Fix addonkit.cfg and re-run." % m.error}
	var l := ConfigIO.read_lock(lock_path)
	if not l.ok:
		return {"ok": false, "error": "%s. Fix addonkit.lock (or restore it from version control) and re-run; it was not changed." % l.error}
	for name in m.deps:
		if not Installer.valid_name(name):
			return {"ok": false, "error": "\"%s\": not a valid addon name. Fix the key in addonkit.cfg." % name}
	for name in l.entries:
		if not Installer.valid_name(name):
			return {"ok": false, "error": "\"%s\": not a valid addon name. Fix the section in addonkit.lock." % name}
	return {"ok": true, "error": "", "manifest": m.deps, "lock": l.entries, "lock_exists": FileAccess.file_exists(lock_path)}


func _provider():
	return GithubProvider.new(Sources.new(_fetcher), _fetcher, cache_root)


## The manifest file's bytes, or null when it does not exist.
func _save_manifest():
	return FileAccess.get_file_as_bytes(manifest_path) if FileAccess.file_exists(manifest_path) else null


func _restore_manifest(saved) -> void:
	if saved == null:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(manifest_path))
		return
	var f := FileAccess.open(manifest_path, FileAccess.WRITE)
	if f != null:
		f.store_buffer(saved)
		f.close()


static func _sorted(d: Dictionary) -> Array:
	var out := d.keys()
	out.sort()
	return out


static func _fail(error: String, messages: PackedStringArray = PackedStringArray()) -> Dictionary:
	return {"ok": false, "messages": messages, "error": error,
		"enable": PackedStringArray(), "disable": PackedStringArray(), "updated": PackedStringArray(), "installed": [],
		"autoloads_plan": {"set": {}, "remove": PackedStringArray(), "want": [], "owners": {}}}
