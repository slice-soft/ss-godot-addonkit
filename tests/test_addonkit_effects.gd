extends "res://tests/suite.gd"
## Facade-level declared effects (autoloads and extra paths) over the fake
## acme/fx monorepo of tests/effects_world.gd.

const Addonkit = preload("res://addons/addonkit/core/addonkit.gd")
const ConfigIO = preload("res://addons/addonkit/core/config_io.gd")
const EffectsWorld = preload("res://tests/effects_world.gd")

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
	check_eq(r.autoloads_plan, {"set": {}, "remove": PackedStringArray()}, "empty plan on failure")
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
	check_eq(r.autoloads_plan, {"set": {}, "remove": PackedStringArray()}, "detected never applied")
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
