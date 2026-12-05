extends "res://tests/suite.gd"
## Facade-level declared effects (autoloads and extra paths) over the fake
## acme/fx monorepo of tests/effects_world.gd.

const Addonkit = preload("res://addons/addonkit/core/addonkit.gd")
const ConfigIO = preload("res://addons/addonkit/core/config_io.gd")
const EffectsWorld = preload("res://tests/effects_world.gd")
const ProjectText = preload("res://addons/addonkit/core/project_text.gd")
const Installer = preload("res://addons/addonkit/core/installer.gd")

const SRC := EffectsWorld.SRC
const ENABLED := "editor_plugins/enabled"

var _enabled_had := false
var _enabled_was = null


func _save_enabled() -> void:
	_enabled_had = ProjectSettings.has_setting(ENABLED)
	_enabled_was = ProjectSettings.get_setting(ENABLED) if _enabled_had else null


func _restore_enabled() -> void:
	ProjectSettings.set_setting(ENABLED, _enabled_was if _enabled_had else null)


func _install(w: Dictionary, frozen: bool = false) -> Dictionary:
	_save_enabled()
	var r: Dictionary = await w.ak.install(frozen)
	_restore_enabled()
	return r


func _lock(w: Dictionary) -> Dictionary:
	return ConfigIO.read_lock(w.root + "/addonkit.lock").entries


func _has_msg(res: Dictionary, needle: String) -> bool:
	for m in res.messages:
		if String(m).contains(needle):
			return true
	return false


func _dir(w: Dictionary, rel: String) -> bool:
	return DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(w.root.path_join(rel)))


func test_conflict_rejects_and_changes_nothing() -> void:
	var w := EffectsWorld.world(self, "conflict")
	EffectsWorld.manifest(w, {"savekit": "^1.0.0", "savestate": "^1.0.0"})
	var cfg := EffectsWorld.bytes(w.root + "/addonkit.cfg")
	var proj := EffectsWorld.bytes(w.root + "/project.godot")
	var r: Dictionary = await _install(w)
	check(not r.ok, "rejected")
	check(r.error.contains("savekit") and r.error.contains("savestate"), "names both: " + r.error)
	check(r.error.contains("autoload SaveManager"), "names the autoload")
	check(r.error.ends_with(" Nothing was changed."), "says nothing changed")
	check(EffectsWorld.bytes(w.root + "/addonkit.cfg") == cfg, "manifest identical")
	check(EffectsWorld.bytes(w.root + "/project.godot") == proj, "project.godot identical")
	check(not FileAccess.file_exists(w.root + "/addonkit.lock"), "no lock")
	check(not _dir(w, "addons/savekit") and not _dir(w, "addons/savestate"), "no addon folders")
	check_eq(r.autoloads_plan, {"set": {}, "remove": PackedStringArray(), "want": [], "owners": {}}, "empty plan on failure")
	check(not FileAccess.file_exists(w.staging + "/savekit.probe.zip"), "probe zip deleted")


func test_add_conflicting_restores_manifest() -> void:
	var w := EffectsWorld.world(self, "addconf")
	EffectsWorld.manifest(w, {"savekit": "^1.0.0"})
	var first: Dictionary = await _install(w)
	check(first.ok, "savekit ok " + str(first.error))
	var cfg := EffectsWorld.bytes(w.root + "/addonkit.cfg")
	var lock := EffectsWorld.bytes(w.root + "/addonkit.lock")
	_save_enabled()
	var r: Dictionary = await w.ak.add("savestate", SRC, "^1.0.0", false)
	_restore_enabled()
	check(not r.ok, "rejected")
	check(r.error.contains("Nothing was changed."), "nothing changed: " + r.error)
	check(EffectsWorld.bytes(w.root + "/addonkit.cfg") == cfg, "manifest identical")
	check(EffectsWorld.bytes(w.root + "/addonkit.lock") == lock, "lock identical")
	check(not _dir(w, "addons/savestate"), "no savestate folder")


func test_missing_extra_path_rejected() -> void:
	var w := EffectsWorld.world(self, "missing")
	EffectsWorld.manifest(w, {"ggs": {"version": "^3.3.0", "extra_paths": {"ggs/nope": "managed", "ggs/scripts": "managed"}}})
	var r: Dictionary = await _install(w)
	check(not r.ok, "rejected")
	check(r.error.contains("ggs/nope"), "names the path: " + r.error)
	check(not r.error.contains("ggs/scripts"), "existing path not named")
	check(not _dir(w, "addons/ggs"), "nothing installed")


func test_missing_autoload_file_rejected() -> void:
	var w := EffectsWorld.world(self, "missauto")
	EffectsWorld.manifest(w, {"savekit": {"version": "^1.0.0", "autoloads": {"Nope": "res://addons/savekit/nope.gd"}}})
	var r: Dictionary = await _install(w)
	check(not r.ok, "rejected")
	check(r.error.contains("res://addons/savekit/nope.gd"), "names the path: " + r.error)


func test_detection_message_ggs() -> void:
	var w := EffectsWorld.world(self, "detect")
	EffectsWorld.manifest(w, {"ggs": "^3.3.0"})
	var r: Dictionary = await _install(w)
	check(r.ok, "ok " + str(r.error))
	check(_has_msg(r, "ggs: plugin.gd seems to register autoload GGS -> %s." % EffectsWorld.GGS_PATH), "autoload suggestion")
	check(_has_msg(r, "\"autoloads\": {\"GGS\": \"%s\"}" % EffectsWorld.GGS_PATH), "ready-to-paste autoload")
	check(_has_msg(r, "\"extra_paths\": {\"ggs\": \"managed\"}"), "paths suggestion")
	check(not _has_msg(r, "demo"), "demo not suggested")
	check_eq(r.autoloads_plan, {"set": {}, "remove": PackedStringArray(), "want": [], "owners": {}}, "detected never applied")
	check_eq(_lock(w).ggs.autoloads, {}, "lock owns nothing")


func test_no_detection_when_declared() -> void:
	var w := EffectsWorld.world(self, "nodetect")
	EffectsWorld.manifest(w, {"savekit": "^1.0.0"})
	var r: Dictionary = await _install(w)
	check(r.ok, "ok " + str(r.error))
	check(not _has_msg(r, "seems to register"), "no suggestion")
	check_eq(r.autoloads_plan.set, {"SaveManager": EffectsWorld.SAVEKIT_PATH}, "plan sets SaveManager")
	var e: Dictionary = _lock(w).savekit
	check_eq(e.autoloads, {"SaveManager": EffectsWorld.SAVEKIT_PATH}, "lock owns SaveManager")
	check_eq(e.declared, {"autoloads": {"SaveManager": "save_manager.gd"}}, "lock records declared")


func test_consumer_overrides_author() -> void:
	var w := EffectsWorld.world(self, "override")
	EffectsWorld.manifest(w, {"savekit": {"version": "^1.0.0", "autoloads": {}}})
	var r: Dictionary = await _install(w)
	check(r.ok, "ok " + str(r.error))
	check_eq(r.autoloads_plan.set, {}, "consumer {} disables the author autoload")
	check_eq(_lock(w).savekit.autoloads, {}, "lock owns nothing")
	check_eq(_lock(w).savekit.declared, {"autoloads": {"SaveManager": "save_manager.gd"}}, "declared still recorded")


func test_unchanged_package_offline() -> void:
	var w := EffectsWorld.world(self, "offline")
	EffectsWorld.manifest(w, {"savekit": "^1.0.0"})
	var first: Dictionary = await _install(w)
	check(first.ok, "first ok " + str(first.error))
	w.f.routes.clear()
	remove_dir(w.cache)
	w.f.byte_calls.clear()
	var r: Dictionary = await _install(w)
	check(r.ok, "offline ok " + str(r.error))
	check_eq(w.f.byte_calls.size(), 0, "no download")
	check_eq(r.autoloads_plan.set, {"SaveManager": EffectsWorld.SAVEKIT_PATH}, "plan from lock declared")
	check_eq(_lock(w).savekit.autoloads, {"SaveManager": EffectsWorld.SAVEKIT_PATH}, "lock keeps ownership")


func test_frozen_needs_effects_in_lock() -> void:
	var w := EffectsWorld.world(self, "frozen")
	EffectsWorld.manifest(w, {"savekit": "^1.0.0"})
	var first: Dictionary = await _install(w)
	check(first.ok, "first ok " + str(first.error))
	var ok_frozen: Dictionary = await _install(w, true)
	check(ok_frozen.ok, "frozen ok with a matching lock " + str(ok_frozen.error))
	var lock := _lock(w)
	lock.savekit.erase("autoloads")
	ConfigIO.write_lock(w.root + "/addonkit.lock", lock)
	var r: Dictionary = await _install(w, true)
	check(not r.ok, "frozen fails")
	check(r.error.contains("addonkit.lock is out of date") and r.error.contains("savekit"), "out of date names savekit: " + r.error)


func test_adopt_0_1_0_dock_autoload() -> void:
	var w := EffectsWorld.world(self, "adopt010")
	EffectsWorld.manifest(w, {"ggs": "^3.3.0"})
	var first: Dictionary = await _install(w)
	check(first.ok, "0.1.0-style install ok " + str(first.error))
	check_eq(_lock(w).ggs.autoloads, {}, "no effect keys yet")
	EffectsWorld.project(w, EffectsWorld.PROJECT + "\n[autoload]\n\nGGS=\"*%s\"\n" % EffectsWorld.GGS_PATH)
	EffectsWorld.manifest(w, {"ggs": {"version": "^3.3.0", "autoloads": {"GGS": EffectsWorld.GGS_PATH}}})
	var r: Dictionary = await _install(w)
	check(r.ok, "ok " + str(r.error))
	check_eq(_lock(w).ggs.autoloads, {"GGS": EffectsWorld.GGS_PATH}, "lock owns GGS")


func test_user_autoload_conflict() -> void:
	var w := EffectsWorld.world(self, "userauto", true)
	EffectsWorld.project(w, EffectsWorld.PROJECT.replace("\n", "\r\n") + "\r\n[autoload]\r\n\r\nSaveManager=\"*res://mine.gd\"\r\n")
	EffectsWorld.manifest(w, {"savekit": "^1.0.0"})
	var proj := EffectsWorld.bytes(w.root + "/project.godot")
	var r: Dictionary = await _install(w)
	check(not r.ok, "rejected")
	check(r.error.contains("(user)"), "names the user as owner: " + r.error)
	check(EffectsWorld.bytes(w.root + "/project.godot") == proj, "project.godot identical")


func test_dependency_order() -> void:
	var target := {
		"app": {"requested_by": ["<root>"]},
		"lib": {"requested_by": ["app", "zed"]},
		"zed": {"requested_by": ["<root>"]},
		"base": {"requested_by": ["lib"]},
	}
	check_eq(Addonkit._dep_order(target), ["base", "lib", "app", "zed"], "dependencies first, ties by name")


func remove_dir(path: String) -> void:
	_remove_recursive(ProjectSettings.globalize_path(path))


# --- phase 2: applying the plan -----------------------------------------------

const GGS_META := {
	"autoloads": {"GGS": EffectsWorld.GGS_PATH},
	"extra_paths": {
		"ggs/components": "managed",
		"ggs/scripts": "managed",
		"ggs/game_settings": "seed",
		"ggs/plugin_settings.tres": "seed",
	},
}


func _ggs(w: Dictionary, range_str: String = "^3.3.0") -> void:
	var spec := GGS_META.duplicate(true)
	spec["version"] = range_str
	EffectsWorld.manifest(w, {"ggs": spec})


func _autoloads(w: Dictionary) -> Dictionary:
	var out := {}
	for e in ProjectText.read_autoloads(FileAccess.get_file_as_string(w.root + "/project.godot")).entries:
		out[e[0]] = e[1]
	return out


func _file(w: Dictionary, rel: String) -> String:
	var p: String = w.root.path_join(rel)
	return FileAccess.get_file_as_string(p) if FileAccess.file_exists(p) else "<none>"


func _write(w: Dictionary, rel: String, text: String) -> void:
	var f := FileAccess.open(w.root.path_join(rel), FileAccess.WRITE)
	f.store_string(text)
	f.close()


func test_install_registers_autoload_cli() -> void:
	var w := EffectsWorld.world(self, "regcli")
	EffectsWorld.manifest(w, {"savekit": "^1.0.0"})
	var r: Dictionary = await _install(w)
	check(r.ok, "ok " + str(r.error))
	check(_file(w, "project.godot").contains("[autoload]\n\nSaveManager=\"*%s\"\n" % EffectsWorld.SAVEKIT_PATH), "[autoload] has SaveManager: " + _file(w, "project.godot"))
	check_eq(_lock(w).savekit.autoloads, {"SaveManager": EffectsWorld.SAVEKIT_PATH}, "lock owns it")
	check_eq(r.autoloads_plan.set, {"SaveManager": EffectsWorld.SAVEKIT_PATH}, "plan sets it")
	check(_has_msg(r, "autoload added SaveManager (savekit)"), "message names it: " + str(r.messages))


func test_reinstall_idempotent() -> void:
	var w := EffectsWorld.world(self, "idem")
	EffectsWorld.manifest(w, {"savekit": "^1.0.0"})
	_ggs(w)
	var first: Dictionary = await _install(w)
	check(first.ok, "first ok " + str(first.error))
	var proj := EffectsWorld.bytes(w.root + "/project.godot")
	var lock := EffectsWorld.bytes(w.root + "/addonkit.lock")
	var r: Dictionary = await _install(w)
	check(r.ok, "second ok " + str(r.error))
	check(EffectsWorld.bytes(w.root + "/project.godot") == proj, "project.godot bytes unchanged")
	check(EffectsWorld.bytes(w.root + "/addonkit.lock") == lock, "lock bytes unchanged")
	check(not _has_msg(r, "autoload added"), "nothing added again")


func test_ggs_managed_and_seed() -> void:
	var w := EffectsWorld.world(self, "ggsms")
	_ggs(w)
	var r: Dictionary = await _install(w)
	check(r.ok, "ok " + str(r.error))
	for rel in ["ggs/components/c.gd", "ggs/scripts/s.gd", "ggs/game_settings/g.tres", "ggs/plugin_settings.tres"]:
		check(FileAccess.file_exists(w.root.path_join(rel)), rel + " exists")
	check(not _dir(w, "demo"), "undeclared demo not copied")
	check_eq(_sorted_list(_lock(w).ggs.files), ["ggs/components", "ggs/scripts"], "lock lists only managed paths")
	check_eq(_autoloads(w), {"GGS": "*" + EffectsWorld.GGS_PATH}, "GGS registered")
	check(_has_msg(r, "copied ggs/game_settings (seed)"), "seed message: " + str(r.messages))
	check(_dir_empty(w.staging), "staging empty after success")


func test_upgrade_keeps_seed_edits() -> void:
	var w := EffectsWorld.world(self, "upseed")
	_ggs(w)
	var first: Dictionary = await _install(w)
	check(first.ok, "first ok " + str(first.error))
	check_eq(_file(w, "ggs/scripts/s.gd"), "# scripts 3.3.0\n", "3.3.0 scripts")
	_write(w, "ggs/game_settings/g.tres", "mine\n")
	_save_enabled()
	var r: Dictionary = await w.ak.update("ggs")
	_restore_enabled()
	check(r.ok, "update ok " + str(r.error))
	check_eq(_file(w, "addons/ggs/version.txt"), "3.4.0", "addon updated")
	check_eq(_file(w, "ggs/scripts/s.gd"), "# scripts 3.4.0\n", "managed path replaced")
	check_eq(_file(w, "ggs/game_settings/g.tres"), "mine\n", "seed edit kept")
	check(not _has_msg(r, "copied ggs/game_settings"), "seed not copied again")


func test_remove_ggs() -> void:
	var w := EffectsWorld.world(self, "rmggs")
	EffectsWorld.project(w, EffectsWorld.PROJECT + "\n[autoload]\n\nMine=\"*res://mine.gd\"\n")
	_ggs(w)
	EffectsWorld.manifest(w, {"plain": "^1.0.0"})
	var first: Dictionary = await _install(w)
	check(first.ok, "first ok " + str(first.error))
	check_eq(_autoloads(w), {"Mine": "*res://mine.gd", "GGS": "*" + EffectsWorld.GGS_PATH}, "GGS after the user line")
	_save_enabled()
	var r: Dictionary = await w.ak.remove("ggs")
	_restore_enabled()
	check(r.ok, "remove ok " + str(r.error))
	check(not _dir(w, "ggs/components") and not _dir(w, "ggs/scripts"), "managed paths removed")
	check(_dir(w, "ggs/game_settings") and FileAccess.file_exists(w.root + "/ggs/plugin_settings.tres"), "seed paths kept")
	check(not _dir(w, "addons/ggs"), "addon folder removed")
	check_eq(_autoloads(w), {"Mine": "*res://mine.gd"}, "GGS removed, user line kept")
	check(_file(w, "project.godot").contains("[autoload]\n\nMine=\"*res://mine.gd\"\n"), "user line byte for byte")
	check_eq(r.autoloads_plan.remove, PackedStringArray(["GGS"]), "plan removes GGS")
	check(_has_msg(r, "autoload removed GGS (ggs)"), "message: " + str(r.messages))
	check(not _lock(w).has("ggs"), "lock drops ggs")
	check(_dir_empty(w.staging), "staging empty after success")


func test_remove_hand_changed_autoload_warns() -> void:
	var w := EffectsWorld.world(self, "rmhand")
	EffectsWorld.manifest(w, {"savekit": "^1.0.0"})
	var first: Dictionary = await _install(w)
	check(first.ok, "first ok " + str(first.error))
	var text := _file(w, "project.godot").replace("SaveManager=\"*%s\"" % EffectsWorld.SAVEKIT_PATH, "SaveManager=\"*res://mine.gd\"")
	EffectsWorld.project(w, text)
	_save_enabled()
	var r: Dictionary = await w.ak.remove("savekit")
	_restore_enabled()
	check(r.ok, "remove ok " + str(r.error))
	check_eq(_autoloads(w), {"SaveManager": "*res://mine.gd"}, "hand-changed line kept")
	check(_has_msg(r, "changed by hand"), "warns: " + str(r.messages))
	check(not _has_msg(r, "autoload removed"), "no removal reported for a line that stays")


func test_replace_savekit_with_savestate() -> void:
	var w := EffectsWorld.world(self, "replace")
	EffectsWorld.manifest(w, {"savekit": "^1.0.0"})
	var first: Dictionary = await _install(w)
	check(first.ok, "first ok " + str(first.error))
	ConfigIO.remove_manifest_entry(w.root + "/addonkit.cfg", "savekit")
	EffectsWorld.manifest(w, {"savestate": "^1.0.0"})
	var r: Dictionary = await _install(w)
	check(r.ok, "ok, no conflict " + str(r.error))
	check_eq(_autoloads(w), {"SaveManager": "*" + EffectsWorld.SAVESTATE_PATH}, "SaveManager points at savestate")
	check_eq(_lock(w).savestate.autoloads, {"SaveManager": EffectsWorld.SAVESTATE_PATH}, "savestate owns it")
	check(not _lock(w).has("savekit") and not _dir(w, "addons/savekit"), "savekit removed")


func test_failure_restores_everything() -> void:
	var w := EffectsWorld.world(self, "restore")
	_ggs(w)
	var first: Dictionary = await _install(w)
	check(first.ok, "first ok " + str(first.error))
	# An owned line deleted by hand is re-added, so the update has to write
	# project.godot, and that write fails.
	var pg: String = w.root + "/project.godot"
	EffectsWorld.project(w, _file(w, "project.godot").replace("GGS=\"*%s\"\n" % EffectsWorld.GGS_PATH, ""))
	var proj := EffectsWorld.bytes(pg)
	var lock := EffectsWorld.bytes(w.root + "/addonkit.lock")
	check(_read_only(pg, true), "project.godot made read-only")
	_save_enabled()
	var r: Dictionary = await w.ak.update("ggs")
	_restore_enabled()
	_read_only(pg, false)
	check(not r.ok, "fails")
	check(r.error.contains("Rolled back: the addons, extra paths, project.godot and addonkit.lock are as they were."), "rolled back: " + r.error)
	check(r.error.contains("re-run `update ggs`"), "names the command: " + r.error)
	check_eq(_file(w, "addons/ggs/version.txt"), "3.3.0", "addon folder restored")
	check_eq(_file(w, "ggs/scripts/s.gd"), "# scripts 3.3.0\n", "managed path restored")
	check(EffectsWorld.bytes(w.root + "/addonkit.lock") == lock, "lock unchanged")
	check(EffectsWorld.bytes(pg) == proj, "project.godot unchanged")
	check(_dir_empty(w.staging), "staging empty after the restore")


func test_failure_removes_new_paths_and_restores_removed() -> void:
	# ggs stops managing ggs/components (moved aside in step 0), then the
	# project.godot write fails: the dropped path comes back.
	var w := EffectsWorld.world(self, "restore2")
	_ggs(w)
	var first: Dictionary = await _install(w)
	check(first.ok, "first ok " + str(first.error))
	_write(w, "ggs/game_settings/g.tres", "mine\n")
	var spec := GGS_META.duplicate(true)
	spec["version"] = "^3.3.0"
	spec.extra_paths = {"ggs/scripts": "managed", "ggs/game_settings": "seed", "ggs/plugin_settings.tres": "seed"}
	EffectsWorld.manifest(w, {"ggs": spec})
	var pg: String = w.root + "/project.godot"
	EffectsWorld.project(w, _file(w, "project.godot").replace("GGS=\"*%s\"\n" % EffectsWorld.GGS_PATH, ""))
	check(_read_only(pg, true), "project.godot made read-only")
	var r: Dictionary = await _install(w)
	_read_only(pg, false)
	check(not r.ok, "fails")
	check(r.error.contains("Rolled back"), "rolled back: " + r.error)
	check(_dir(w, "ggs/components") and FileAccess.file_exists(w.root + "/ggs/components/c.gd"), "dropped managed path restored")
	check_eq(_file(w, "ggs/game_settings/g.tres"), "mine\n", "seed untouched")


func test_leftover_staging_cleaned() -> void:
	var w := EffectsWorld.world(self, "leftover")
	for d in ["ggs.old/x", "ggs.new/addons", "paths/ggs.new/ggs/scripts", "paths/ggs.old/0"]:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(w.staging.path_join(d)))
	var f := FileAccess.open(w.staging.path_join("ggs.zip"), FileAccess.WRITE)
	f.store_string("junk")
	f.close()
	_ggs(w)
	var r: Dictionary = await _install(w)
	check(r.ok, "ok " + str(r.error))
	check_eq(_file(w, "ggs/scripts/s.gd"), "# scripts 3.3.0\n", "installed")
	check(_dir_empty(w.staging), "leftovers cleaned")


func test_manage_autoloads_false_writes_nothing() -> void:
	var w := EffectsWorld.world(self, "noauto")
	EffectsWorld.manifest(w, {"savekit": "^1.0.0"})
	w.ak.manage_autoloads = false
	w.ak.manage_plugins = false
	var proj := EffectsWorld.bytes(w.root + "/project.godot")
	var r: Dictionary = await _install(w)
	check(r.ok, "ok " + str(r.error))
	check(EffectsWorld.bytes(w.root + "/project.godot") == proj, "project.godot unchanged")
	check_eq(r.autoloads_plan.set, {"SaveManager": EffectsWorld.SAVEKIT_PATH}, "plan still sets SaveManager")
	var w2 := EffectsWorld.world(self, "noauto2")
	EffectsWorld.manifest(w2, {"savekit": "^1.0.0"})
	w2.ak.manage_autoloads = false
	var r2: Dictionary = await _install(w2)
	check(r2.ok, "plugins only ok " + str(r2.error))
	check_eq(_autoloads(w2), {}, "no [autoload] entries with plugins managed")
	check(_file(w2, "project.godot").contains("addons/savekit/plugin.cfg"), "plugin list still written")


static func _sorted_list(a: Array) -> Array:
	var out := a.duplicate()
	out.sort()
	return out


func _dir_empty(path: String) -> bool:
	var da := DirAccess.open(ProjectSettings.globalize_path(path))
	if da == null:
		return true
	da.include_hidden = true
	return da.get_files().is_empty() and da.get_directories().is_empty()


## chmod 444 (on) / 644 (off) on a project file; true when chmod exited 0.
## Callers turn it off right after the command, before any assertion, so a
## failing check never leaves a read-only file behind.
func _read_only(path: String, on: bool) -> bool:
	return OS.execute("chmod", ["444" if on else "644", ProjectSettings.globalize_path(path)]) == 0


func test_addon_named_like_paths_staging() -> void:
	# "ggs.paths" is a valid addon name; its install_one staging
	# (<staging>/ggs.paths.new|.old|.zip) must not touch ggs's extra paths.
	var w := EffectsWorld.world(self, "pathsname")
	var tag := "ggs.paths-v1.0.0"
	w.f.routes[EffectsWorld.API + "tags?per_page=100&page=1"].data.append({"name": tag})
	w.f.routes[EffectsWorld.CODELOAD + tag] = {"status": 200, "bytes": EffectsWorld.snapshot(w.root + "_src", tag)}
	_ggs(w)
	EffectsWorld.manifest(w, {"ggs.paths": "^1.0.0"})
	var r: Dictionary = await _install(w)
	check(r.ok, "ok " + str(r.error))
	check_eq(_file(w, "addons/ggs.paths/version.txt"), "1.0.0", "ggs.paths installed")
	check_eq(_file(w, "ggs/scripts/s.gd"), "# scripts 3.3.0\n", "ggs managed path in place")
	check(FileAccess.file_exists(w.root + "/ggs/components/c.gd"), "ggs components in place")
	check(_dir(w, "ggs/game_settings"), "ggs seed in place")
	check(_dir_empty(w.staging), "staging empty")


func test_restore_failed_marker_refuses() -> void:
	var w := EffectsWorld.world(self, "marker")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(w.staging.path_join("paths/ggs.old/0")))
	var f := FileAccess.open(w.staging.path_join("RESTORE_FAILED"), FileAccess.WRITE)
	f.store_string("res://ggs/scripts (its previous copy is in /x/paths/ggs.old/0)\n")
	f.close()
	_ggs(w)
	var proj := EffectsWorld.bytes(w.root + "/project.godot")
	var r: Dictionary = await _install(w)
	check(not r.ok, "refused")
	check(r.error.contains("could not restore everything") and r.error.contains("res://ggs/scripts"), "lists the copies: " + r.error)
	check(r.error.contains("RESTORE_FAILED") and r.error.contains("Nothing was changed."), "says how to go on: " + r.error)
	check(not _dir(w, "addons/ggs") and not _dir(w, "ggs"), "nothing installed")
	check(not FileAccess.file_exists(w.root + "/addonkit.lock"), "no lock")
	check(EffectsWorld.bytes(w.root + "/project.godot") == proj, "project.godot unchanged")
	check(DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(w.staging.path_join("paths/ggs.old/0"))), "old copies kept")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(w.staging.path_join("RESTORE_FAILED")))
	r = await _install(w)
	check(r.ok, "runs again once the marker is deleted " + str(r.error))


func test_failure_mid_step1_restores_swapped_paths() -> void:
	var w := EffectsWorld.world(self, "midswap")
	_ggs(w)
	var first: Dictionary = await _install(w)
	check(first.ok, "first ok " + str(first.error))
	_write(w, "ggs/components/mine.txt", "user file in a managed path\n")
	var proj := EffectsWorld.bytes(w.root + "/project.godot")
	var lock := EffectsWorld.bytes(w.root + "/addonkit.lock")
	# ggs/components is swapped first (paths in name order), ggs/scripts fails.
	w.ak._swap_hook = func(new_abs: String, live_abs: String, old_abs: String) -> int:
		if live_abs.ends_with("/ggs/scripts"):
			return ERR_CANT_CREATE
		return Installer.swap_in(new_abs, live_abs, old_abs)
	_save_enabled()
	var r: Dictionary = await w.ak.update("ggs")
	_restore_enabled()
	check(not r.ok, "fails")
	check(r.error.contains("cannot move ggs/scripts into place") and r.error.contains("Rolled back"), "rolled back: " + r.error)
	check_eq(_file(w, "ggs/components/mine.txt"), "user file in a managed path\n", "swapped path restored")
	check_eq(_file(w, "ggs/scripts/s.gd"), "# scripts 3.3.0\n", "scripts untouched")
	check_eq(_file(w, "addons/ggs/version.txt"), "3.3.0", "addon folder restored")
	check(EffectsWorld.bytes(w.root + "/addonkit.lock") == lock, "lock unchanged")
	check(EffectsWorld.bytes(w.root + "/project.godot") == proj, "project.godot unchanged")
	check(_dir_empty(w.staging), "staging empty after the restore")


func test_failure_removes_seeds_and_created_folders() -> void:
	var w := EffectsWorld.world(self, "seedrb")
	_ggs(w)
	var pg: String = w.root + "/project.godot"
	var proj := EffectsWorld.bytes(pg)
	check(_read_only(pg, true), "project.godot made read-only")
	var r: Dictionary = await _install(w)
	_read_only(pg, false)
	check(not r.ok, "fails")
	check(r.error.contains("Rolled back"), "rolled back: " + r.error)
	check(not _dir(w, "ggs"), "seeds, managed paths and the created ggs/ folder removed")
	check(not _dir(w, "addons"), "created addons/ folder removed")
	check(not FileAccess.file_exists(w.root + "/addonkit.lock"), "no lock")
	check(EffectsWorld.bytes(pg) == proj, "project.godot unchanged")
	check(_dir_empty(w.staging), "staging empty after the restore")
	var again: Dictionary = await _install(w)
	check(again.ok, "re-running succeeds " + str(again.error))


func test_no_staging_folder_remove_autoload() -> void:
	# remove installs nothing: staging is never created by install_one or the
	# extra-path extraction, yet the restore copies must still be saved.
	var w := EffectsWorld.world(self, "nostaging")
	EffectsWorld.manifest(w, {"savekit": "^1.0.0"})
	var first: Dictionary = await _install(w)
	check(first.ok, "first ok " + str(first.error))
	remove_dir(w.staging)
	_save_enabled()
	var r: Dictionary = await w.ak.remove("savekit")
	_restore_enabled()
	check(r.ok, "remove ok " + str(r.error))
	check_eq(_autoloads(w), {}, "SaveManager removed")
	check(_has_msg(r, "autoload removed SaveManager (savekit)"), "message: " + str(r.messages))
	check(_dir_empty(w.staging), "no saved copies left")


func test_bad_lock_files_touch_nothing() -> void:
	var w := EffectsWorld.world(self, "badfiles")
	EffectsWorld.manifest(w, {"savekit": "^1.0.0"})
	var first: Dictionary = await _install(w)
	check(first.ok, "first ok " + str(first.error))
	var victim: String = w.root.get_base_dir().path_join("fx_badfiles_victim")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(victim))
	_write(w, "../fx_badfiles_victim/keep.txt", "keep")
	for bad in ["../fx_badfiles_victim", "addons", ""]:
		var text := FileAccess.get_file_as_string(w.root + "/addonkit.lock") + "files=[%s]\n" % JSON.stringify(bad)
		var lf := FileAccess.open(w.root + "/addonkit.lock", FileAccess.WRITE)
		lf.store_string(text)
		lf.close()
		var lock := EffectsWorld.bytes(w.root + "/addonkit.lock")
		var r: Dictionary = await _install(w)
		check(not r.ok, "files %s rejected" % JSON.stringify(bad))
		check(r.error.contains("Fix addonkit.lock") and r.error.contains("it was not changed"), "lock wording: " + r.error)
		check(EffectsWorld.bytes(w.root + "/addonkit.lock") == lock, "lock untouched")
		check_eq(_file(w, "../fx_badfiles_victim/keep.txt"), "keep", "victim folder untouched")
		check(_dir(w, "addons/savekit"), "addons/savekit untouched")
		# restore the good lock for the next case
		lf = FileAccess.open(w.root + "/addonkit.lock", FileAccess.WRITE)
		lf.store_string(text.replace("files=[%s]\n" % JSON.stringify(bad), ""))
		lf.close()


func test_unchanged_package_wrong_autoload_path_rejected() -> void:
	var w := EffectsWorld.world(self, "unchnope")
	EffectsWorld.manifest(w, {"savekit": "^1.0.0"})
	var first: Dictionary = await _install(w)
	check(first.ok, "first ok " + str(first.error))
	EffectsWorld.manifest(w, {"savekit": {"version": "^1.0.0", "autoloads": {"Nope": "res://addons/savekit/nope.gd"}}})
	var proj := EffectsWorld.bytes(w.root + "/project.godot")
	var lock := EffectsWorld.bytes(w.root + "/addonkit.lock")
	var r: Dictionary = await _install(w)
	check(not r.ok, "rejected")
	check(r.error.contains("autoload Nope points at res://addons/savekit/nope.gd"), "names the path: " + r.error)
	check(r.error.contains("Fix \"autoloads\" for savekit in addonkit.cfg"), "says how to fix: " + r.error)
	check(EffectsWorld.bytes(w.root + "/project.godot") == proj, "project.godot identical")
	check(EffectsWorld.bytes(w.root + "/addonkit.lock") == lock, "lock identical")


func test_unchanged_package_autoload_in_owned_path_checked() -> void:
	var w := EffectsWorld.world(self, "unchggs")
	_ggs(w)
	var first: Dictionary = await _install(w)
	check(first.ok, "first ok " + str(first.error))
	var spec := GGS_META.duplicate(true)
	spec["version"] = "^3.3.0"
	spec["autoloads"] = {"GGS": EffectsWorld.GGS_PATH, "Comp": "res://ggs/components/c.gd", "Gone": "res://ggs/components/gone.gd"}
	EffectsWorld.manifest(w, {"ggs": spec})
	var r: Dictionary = await _install(w)
	check(not r.ok, "rejected")
	check(r.error.contains("autoload Gone points at res://ggs/components/gone.gd"), "names the missing one: " + r.error)
	check(not r.error.contains("autoload Comp"), "the present one passes: " + r.error)


func test_global_class_autoload_name_rejected() -> void:
	var w := EffectsWorld.world(self, "globalcls")
	EffectsWorld.manifest(w, {"savekit": "^1.0.0"})
	w.ak.global_classes = func() -> Array: return [{"class": "SaveManager", "path": "res://save_manager.gd"}]
	var proj := EffectsWorld.bytes(w.root + "/project.godot")
	var r: Dictionary = await _install(w)
	check(not r.ok, "rejected")
	check(r.error.contains("savekit: autoload 'SaveManager' collides with a global script class"), "names it: " + r.error)
	check(EffectsWorld.bytes(w.root + "/project.godot") == proj, "project.godot identical")
	check(not _dir(w, "addons/savekit"), "nothing installed")


func test_no_autoloads_leaves_unparseable_project_alone() -> void:
	var w := EffectsWorld.world(self, "noparse")
	EffectsWorld.manifest(w, {"plain": "^1.0.0"})
	var first: Dictionary = await _install(w)
	check(first.ok, "first ok " + str(first.error))
	EffectsWorld.project(w, "config_version=5\n[broken\nx=\"\n")
	var proj := EffectsWorld.bytes(w.root + "/project.godot")
	var r: Dictionary = await _install(w)
	check(r.ok, "reinstall ok as in 0.1.0 " + str(r.error))
	check(EffectsWorld.bytes(w.root + "/project.godot") == proj, "project.godot untouched")
	var w2 := EffectsWorld.world(self, "noparse2")
	EffectsWorld.manifest(w2, {"plain": "^1.0.0"})
	w2.ak.manage_plugins = false
	EffectsWorld.project(w2, "config_version=5\n[broken\nx=\"\n")
	var r2: Dictionary = await _install(w2)
	check(r2.ok, "first install without plugin edits ok " + str(r2.error))
