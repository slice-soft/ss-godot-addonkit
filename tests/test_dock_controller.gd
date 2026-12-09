extends "res://tests/suite.gd"
## The dock controller over the shared fake GitHub world, with a fake editor
## bridge. Never loads plugin.gd or dock/editor_bridge.gd.

const DockController = preload("res://addons/addonkit/dock/dock_controller.gd")
const KitWorld = preload("res://tests/kit_world.gd")
const FakeBridge = preload("res://tests/fake_bridge.gd")

const SRC := KitWorld.SRC
const ENABLED := "editor_plugins/enabled"
const SELF_ERROR := "addonkit cannot manage itself through addonkit.cfg; use \"Check updates\" in the dock footer."
const LISTED_ERROR := "addonkit is listed in addonkit.cfg or addonkit.lock; remove that entry by hand. addonkit updates itself from the dock footer, not through the lock."
const ConfigIO = preload("res://addons/addonkit/core/config_io.gd")
const Addonkit = preload("res://addons/addonkit/core/addonkit.gd")
const EffectsWorld = preload("res://tests/effects_world.gd")


## A kit that fails a remove after its before_remove hook ran, as the core
## does when a folder cannot be deleted.
class FailingKit:
	extends RefCounted
	var manage_plugins := true
	var manage_autoloads := true
	var addons_root := ""
	var before_remove: Callable

	func remove(_name: String) -> Dictionary:
		before_remove.call(PackedStringArray(["dialogue"]))
		await Engine.get_main_loop().process_frame
		return {"ok": false, "messages": PackedStringArray(), "error": "dialogue: cannot delete it.",
			"enable": PackedStringArray(), "disable": PackedStringArray(), "updated": PackedStringArray()}

	func status() -> Dictionary:
		return {"ok": true, "error": "", "rows": []}


## {w, bridge, ctl, tokens, kits, logs: [[text, is_error]], rows: [rows...],
##  busy: [bool...], restart: [names...]}
func _setup(id: String) -> Dictionary:
	var w := KitWorld.world(self, id)
	var tokens := []
	var kits := []
	var t := {"w": w, "bridge": FakeBridge.new(), "tokens": tokens, "kits": kits,
		"logs": [], "rows": [], "busy": [], "restart": []}
	# The lambdas capture the arrays, not t (t holds the controller: no cycle).
	var make := func(token: String):
		tokens.append(token)
		var ak = KitWorld.make_kit(w)
		# Would write project.godot if the controller left manage_plugins on.
		ak.save_project_settings = true
		kits.append(ak)
		return ak
	_wire(t, DockController.new(t.bridge, make))
	return t


func _wire(t: Dictionary, ctl) -> void:
	t["ctl"] = ctl
	var logs: Array = t.logs
	var rows: Array = t.rows
	var busy: Array = t.busy
	var restart: Array = t.restart
	ctl.log_line.connect(func(text: String, is_error: bool) -> void: logs.append([text, is_error]))
	ctl.rows_changed.connect(func(r: Array) -> void: rows.append(r))
	ctl.busy_changed.connect(func(b: bool) -> void: busy.append(b))
	ctl.restart_suggested.connect(func(names: PackedStringArray) -> void: restart.append(names))


func _errors(t: Dictionary) -> Array:
	var out: Array = []
	for l in t.logs:
		if l[1]:
			out.append(l[0])
	return out


func _exists(w: Dictionary, name: String) -> bool:
	return DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(w.root + "/addons/" + name))


func _project(w: Dictionary) -> String:
	var pg: String = w.root + "/project.godot"
	var f := FileAccess.open(pg, FileAccess.WRITE)
	f.store_string("config_version=5\n\n[editor_plugins]\n\nenabled=PackedStringArray(\"res://addons/user/plugin.cfg\")\n")
	f.close()
	return pg


## Installs dialogue ^1.0.0 (and event-bus) through the controller.
func _installed_world(id: String) -> Dictionary:
	var t := _setup(id)
	KitWorld.manifest(t.w, {"dialogue": "^1.0.0"})
	var r: Dictionary = await t.ctl.run("install")
	check(r.ok, "setup install ok " + str(r.get("error", "")))
	t.bridge.calls.clear()
	t.bridge.scans = 0
	t.logs.clear()
	t.rows.clear()
	t.busy.clear()
	return t


func test_add_enables_new_plugins_through_bridge() -> void:
	var t := _setup("dc_add")
	var pg := _project(t.w)
	var before := KitWorld.text(pg)
	var had := ProjectSettings.has_setting(ENABLED)
	var was = ProjectSettings.get_setting(ENABLED) if had else null
	ProjectSettings.set_setting(ENABLED, PackedStringArray(["x"]))
	t.bridge.token = " tok "
	var r: Dictionary = await t.ctl.run("add", ["dialogue", SRC, "^1.0.0", false])
	var now := PackedStringArray(ProjectSettings.get_setting(ENABLED, PackedStringArray()))
	ProjectSettings.set_setting(ENABLED, was if had else null)
	check(r.ok, "add ok " + str(r.get("error", "")))
	check_eq(t.bridge.scans, 1, "one scan")
	check_eq(t.bridge.sets(), [["dialogue", true], ["event-bus", true]], "bridge enabled both")
	check_eq(KitWorld.text(pg), before, "project.godot untouched")
	check_eq(now, PackedStringArray(["x"]), "ProjectSettings untouched")
	check_eq(t.kits[0].manage_plugins, false, "kit runs with manage_plugins off")
	check_eq(t.tokens, ["tok"], "token from the bridge, trimmed")
	check_eq(KitWorld.installed(t.w, "dialogue"), "1.0.0", "dialogue installed")
	check(t.logs.size() > 0 and t.logs[0] == ["installed dialogue 1.0.0", false], "messages logged: " + str(t.logs))
	check_eq(_errors(t), [], "no error lines")
	check_eq(t.busy, [true, false], "busy on then off")
	check_eq(t.rows.size(), 1, "rows refreshed once")
	check_eq(t.rows[0].size(), 2, "two rows")
	check_eq(t.restart, [], "no restart for new plugins")
	check_eq(t.ctl.busy, false, "not busy after")


func test_remove_disables_plugins_first() -> void:
	var t: Dictionary = await _installed_world("dc_rm")
	t.bridge.enabled = {"dialogue": true, "event-bus": true}
	var existed := {}
	var w: Dictionary = t.w
	t.bridge.on_set = func(name: String, on: bool) -> void:
		existed[name] = [on, _exists(w, name)]
	var r: Dictionary = await t.ctl.run("remove", ["dialogue"])
	check(r.ok, "remove ok " + str(r.get("error", "")))
	check_eq(t.bridge.sets(), [["dialogue", false], ["event-bus", false]], "both disabled, nothing re-enabled")
	check_eq(existed, {"dialogue": [false, true], "event-bus": [false, true]}, "folders existed when disabled")
	check(not _exists(t.w, "dialogue") and not _exists(t.w, "event-bus"), "folders gone after")
	check_eq(t.bridge.scans, 1, "scanned after")
	check_eq(t.rows, [[]], "table empty after")


func test_remove_leaves_disabled_plugins_alone() -> void:
	var t: Dictionary = await _installed_world("dc_rmoff")
	t.bridge.enabled = {"dialogue": false, "event-bus": true}
	var r: Dictionary = await t.ctl.run("remove", ["dialogue"])
	check(r.ok, "remove ok")
	check_eq(t.bridge.sets(), [["event-bus", false]], "only the enabled one disabled")


func test_update_of_enabled_plugin_suggests_restart() -> void:
	var t: Dictionary = await _installed_world("dc_updon")
	t.bridge.enabled = {"dialogue": true, "event-bus": true}
	var r: Dictionary = await t.ctl.run("update", ["dialogue"])
	check(r.ok, "update ok " + str(r.get("error", "")))
	check_eq(KitWorld.installed(t.w, "dialogue"), "1.1.0", "dialogue updated")
	check_eq(t.restart, [PackedStringArray(["dialogue"])], "restart suggested for dialogue")
	check_eq(t.bridge.restarts, 0, "never restarts on its own")
	check_eq(t.bridge.sets(), [], "nothing enabled or disabled")


func test_update_of_disabled_plugin_no_restart() -> void:
	var t: Dictionary = await _installed_world("dc_updoff")
	t.bridge.enabled = {"dialogue": false, "event-bus": true}
	var r: Dictionary = await t.ctl.run("update", [])
	check(r.ok, "update ok " + str(r.get("error", "")))
	check_eq(KitWorld.installed(t.w, "dialogue"), "1.1.0", "dialogue updated")
	check_eq(t.restart, [], "no restart suggested")
	check_eq(t.bridge.restarts, 0, "no restart")


func test_busy_refuses_second_command() -> void:
	var t := _setup("dc_busy")
	KitWorld.manifest(t.w, {"dialogue": "^1.0.0"})
	t.ctl.run("install")
	check_eq(t.ctl.busy, true, "busy while the first run is suspended")
	var logs: int = t.logs.size()
	var r: Dictionary = await t.ctl.run("install")
	check_eq(r.ok, false, "second run refused")
	check_eq(r.error, "busy", "error busy")
	check_eq(t.logs.size(), logs, "nothing logged for the refusal")
	while t.ctl.busy:
		await t.ctl.busy_changed
	check_eq(t.busy, [true, false], "busy toggled once")
	check_eq(t.kits.size(), 1, "only one kit made for the runs")
	check_eq(KitWorld.installed(t.w, "dialogue"), "1.0.0", "first run finished")
	check_eq(t.bridge.scans, 1, "one scan")


func test_refuses_addonkit_itself() -> void:
	var t := _setup("dc_self")
	var cases := [["add", ["addonkit", SRC, "", false]], ["update", ["addonkit"]], ["remove", ["addonkit"]],
		["remove", [" addonkit "]]]
	for c in cases:
		t.logs.clear()
		var r: Dictionary = await t.ctl.run(c[0], c[1])
		check_eq(r.ok, false, "%s addonkit refused" % c[0])
		check_eq(r.error, SELF_ERROR, "%s error text" % c[0])
		check_eq(t.logs, [[SELF_ERROR, true]], "%s logged as error" % c[0])
	check_eq(t.kits.size(), 0, "nothing run")
	check_eq(t.busy, [], "never busy")
	check(not FileAccess.file_exists(t.w.root + "/addonkit.cfg"), "nothing written")
	# The table never shows addonkit, even when the project lists it.
	KitWorld.manifest(t.w, {"addonkit": "^1.0.0", "dialogue": "^1.0.0"})
	t.ctl.refresh()
	check_eq(t.rows.size(), 1, "rows emitted")
	check_eq(t.rows[0].size(), 1, "one row")
	check_eq(t.rows[0][0].name, "dialogue", "addonkit omitted")


## A stand-in for the running addonkit folder.
func _self_folder(w: Dictionary) -> String:
	var dir: String = w.root + "/addons/addonkit"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
	var f := FileAccess.open(dir + "/marker.txt", FileAccess.WRITE)
	f.store_string("running")
	f.close()
	return dir + "/marker.txt"


func _check_listed_refusal(t: Dictionary, cmd: String, args: Array, marker: String) -> void:
	var cfg := KitWorld.text(t.w.root + "/addonkit.cfg")
	var lock := KitWorld.text(t.w.root + "/addonkit.lock")
	t.logs.clear()
	t.busy.clear()
	var r: Dictionary = await t.ctl.run(cmd, args)
	check_eq(r.ok, false, "%s refused" % cmd)
	check_eq(r.error, LISTED_ERROR, "%s error text" % cmd)
	check_eq(t.logs, [[LISTED_ERROR, true]], "%s logged as error" % cmd)
	check_eq(t.busy, [], "%s never busy" % cmd)
	check_eq(t.bridge.scans, 0, "%s no scan" % cmd)
	check_eq(KitWorld.text(marker), "running", "%s left addons/addonkit alone" % cmd)
	check_eq(KitWorld.text(t.w.root + "/addonkit.cfg"), cfg, "%s cfg unchanged" % cmd)
	check_eq(KitWorld.text(t.w.root + "/addonkit.lock"), lock, "%s lock unchanged" % cmd)


func test_refuses_when_addonkit_in_manifest() -> void:
	var t := _setup("dc_listed_cfg")
	KitWorld.manifest(t.w, {"addonkit": "^1.0.0", "dialogue": "^1.0.0"})
	var marker := _self_folder(t.w)
	await _check_listed_refusal(t, "update", [], marker)
	await _check_listed_refusal(t, "install", [], marker)
	await _check_listed_refusal(t, "add", ["dialogue", SRC, "^1.0.0", false], marker)
	var r: Dictionary = await t.ctl.run("why", ["dialogue"])
	check(r.error != LISTED_ERROR, "read-only commands still run")


func test_refuses_when_addonkit_in_lock() -> void:
	var t: Dictionary = await _installed_world("dc_listed_lock")
	var path: String = t.w.root + "/addonkit.lock"
	var entries: Dictionary = ConfigIO.read_lock(path).entries
	entries["addonkit"] = entries["event-bus"].duplicate()
	ConfigIO.write_lock(path, entries)
	var marker := _self_folder(t.w)
	# Removing dialogue would drop the unreferenced addonkit entry as an orphan.
	await _check_listed_refusal(t, "remove", ["dialogue"], marker)
	await _check_listed_refusal(t, "update", [], marker)


func test_missing_arguments_refused() -> void:
	var t := _setup("dc_args")
	var cases := [["remove", []], ["why", []], ["add", ["dialogue", SRC, "^1.0.0"]]]
	for c in cases:
		t.logs.clear()
		var r: Dictionary = await t.ctl.run(c[0], c[1])
		check_eq(r.ok, false, "%s refused" % c[0])
		check_eq(r.error, "missing arguments for %s" % c[0], "%s error text" % c[0])
		check_eq(t.logs, [["missing arguments for %s" % c[0], true]], "%s logged" % c[0])
	var r2: Dictionary = await t.ctl.run("nope")
	check_eq(r2.error, "unknown command: nope", "unknown command refused")
	check_eq(t.busy, [], "never busy")
	check_eq(t.ctl.busy, false, "not stuck busy")
	check_eq(t.kits.size(), 0, "no kit made")
	KitWorld.manifest(t.w, {"dialogue": "^1.0.0"})
	var r3: Dictionary = await t.ctl.run("install")
	check(r3.ok, "a later command still runs " + str(r3.get("error", "")))


func test_refresh_while_busy_does_nothing() -> void:
	var t := _setup("dc_refbusy")
	KitWorld.manifest(t.w, {"dialogue": "^1.0.0"})
	t.ctl.run("install")
	check_eq(t.ctl.busy, true, "busy")
	t.ctl.refresh()
	check_eq(t.rows.size(), 0, "no rows emitted mid-run")
	check_eq(t.kits.size(), 1, "no second kit mid-run")
	while t.ctl.busy:
		await t.ctl.busy_changed
	check_eq(t.rows.size(), 1, "the run refreshed once at the end")
	t.ctl.refresh()
	check_eq(t.rows.size(), 2, "refresh works when idle")


func test_pick_token() -> void:
	check_eq(DockController.pick_token(" t ", "e"), "t", "setting wins, trimmed")
	check_eq(DockController.pick_token("", " e "), "e", "env fallback, trimmed")
	check_eq(DockController.pick_token("", ""), "", "none")
	check_eq(DockController.pick_token("  ", "e"), "e", "blank setting falls back")


func test_error_is_logged() -> void:
	var t := _setup("dc_err")
	KitWorld.manifest(t.w, {"dialogue": "^1.0.0"})
	var lf := FileAccess.open(t.w.root + "/addonkit.lock", FileAccess.WRITE)
	lf.store_string("[dialogue]\nversion=\"1.0.0\"\n")
	lf.close()
	var r: Dictionary = await t.ctl.run("install")
	check_eq(r.ok, false, "install fails")
	var errs := _errors(t)
	check(errs.size() > 0 and String(errs[0]).contains("addonkit.lock"), "error logged: " + str(errs))
	check_eq(t.rows, [[]], "rows_changed([])")
	check_eq(t.ctl.busy, false, "not busy after failure")
	check_eq(t.busy, [true, false], "busy toggled")


func test_why_and_outdated_log_messages() -> void:
	var t: Dictionary = await _installed_world("dc_why")
	var r: Dictionary = await t.ctl.run("why", ["event-bus"])
	check(r.ok, "why ok " + str(r.get("error", "")))
	check(t.logs.size() > 0 and not t.logs[0][1], "why messages logged")
	check_eq(t.bridge.scans, 0, "why does not scan")
	t.logs.clear()
	r = await t.ctl.run("outdated")
	check(r.ok, "outdated ok")
	check_eq(t.logs, [["dialogue 1.0.0 -> 1.1.0", false]], "outdated line logged")
	check_eq(t.bridge.scans, 0, "outdated does not scan")


func test_failure_after_disabling_warns() -> void:
	var bridge := FakeBridge.new()
	bridge.enabled = {"dialogue": true}
	var t := {"bridge": bridge, "logs": [], "rows": [], "busy": [], "restart": []}
	# No plugin.cfg in this addons folder: the plugin cannot be enabled again.
	var kit := FailingKit.new()
	kit.addons_root = tmp_dir("dc_fail_nocfg")
	_wire(t, DockController.new(bridge, func(_token: String): return kit))
	var r: Dictionary = await t.ctl.run("remove", ["dialogue"])
	check_eq(r.ok, false, "remove failed")
	check_eq(bridge.sets(), [["dialogue", false]], "dialogue was disabled")
	check_eq(_errors(t), ["dialogue: cannot delete it.",
		"Some plugins may have been disabled; check Project Settings > Plugins."], "warning after the error")
	# A failure that disabled nothing does not warn.
	bridge.enabled = {"dialogue": false}
	t.logs.clear()
	r = await t.ctl.run("remove", ["dialogue"])
	check_eq(_errors(t), ["dialogue: cannot delete it."], "no warning when nothing was disabled")


func test_never_enables_addon_without_plugin_cfg() -> void:
	var t := _setup("dc_nocfg")
	KitWorld.ghost_run(t.w)
	t.bridge.enabled = {"ghost": true}
	var root: String = t.w.root
	# Disabling ghost happens in before_remove, after the swap and before the
	# enable list is built: event-bus loses its plugin.cfg right then.
	t.bridge.on_set = func(name: String, on: bool) -> void:
		if name == "ghost" and not on:
			DirAccess.remove_absolute(root + "/addons/event-bus/plugin.cfg")
	var r: Dictionary = await t.ctl.run("install")
	check(r.ok, "install ok " + str(r.get("error", "")))
	check_eq(t.bridge.sets(), [["ghost", false], ["dialogue", true]], "no set_plugin_enabled for event-bus")


func test_set_token_strips_and_reaches_bridge() -> void:
	var t := _setup("dc_settoken")
	t.ctl.env_token = func() -> String: return ""
	t.ctl.set_token("  ghp_secret123  ")
	check_eq(t.bridge.token, "ghp_secret123", "stripped token stored through the bridge")
	check_eq(t.logs, [["GitHub token saved in Editor Settings.", false]], "saved logged")
	t.ctl.set_token("   ")
	check_eq(t.bridge.token, "", "blank clears")
	check_eq(t.logs[-1], ["GitHub token cleared.", false], "cleared logged")
	for l in t.logs:
		check(not str(l[0]).contains("ghp_secret123"), "log never holds the token: " + str(l[0]))


func test_has_token() -> void:
	var t := _setup("dc_hastoken")
	var env := [""]
	t.ctl.env_token = func() -> String: return env[0]
	check_eq(t.ctl.has_token(), false, "no setting, no env")
	t.bridge.token = "  "
	check_eq(t.ctl.has_token(), false, "blank setting, no env")
	t.bridge.token = "tok"
	check_eq(t.ctl.has_token(), true, "setting set")
	t.bridge.token = ""
	env[0] = " e "
	check_eq(t.ctl.has_token(), true, "env set")
	env[0] = "  "
	check_eq(t.ctl.has_token(), false, "blank env")


func test_quiet_refresh_logs_a_repeated_error_once() -> void:
	var t := _setup("dc_quiet")
	var fa := FileAccess.open(t.w.root + "/addonkit.cfg", FileAccess.WRITE)
	fa.store_string("[dependencies\nbroken")
	fa.close()
	t.ctl.refresh(true)
	check_eq(t.logs.size(), 1, "first error logged")
	t.ctl.refresh(true)
	check_eq(t.logs.size(), 1, "same error not logged again on a quiet refresh")
	t.ctl.refresh()
	check_eq(t.logs.size(), 2, "a manual refresh always logs")
	KitWorld.manifest(t.w, {})
	DirAccess.remove_absolute(t.w.root + "/addonkit.cfg")
	t.ctl.refresh(true)
	check_eq(t.logs.size(), 2, "a good refresh logs nothing")
	fa = FileAccess.open(t.w.root + "/addonkit.cfg", FileAccess.WRITE)
	fa.store_string("[dependencies\nbroken")
	fa.close()
	t.ctl.refresh(true)
	check_eq(t.logs.size(), 3, "the error is logged again after a good refresh")


func test_env_token_feeds_kit() -> void:
	var t := _setup("dc_envtoken")
	t.ctl.env_token = func() -> String: return " from-env "
	t.ctl.refresh()
	check_eq(t.tokens, ["from-env"], "kit gets the injected env token")


func test_set_include_rc_reaches_bridge() -> void:
	var t := _setup("dc_rc")
	check_eq(t.ctl.include_rc(), false, "off by default")
	t.ctl.set_include_rc(true)
	check_eq(t.bridge.include_rc, true, "on through the bridge")
	check_eq(t.ctl.include_rc(), true, "read back")
	check_eq(t.logs, [["Release candidates included in addonkit updates.", false]], "on logged")
	t.ctl.set_include_rc(false)
	check_eq(t.bridge.include_rc, false, "off through the bridge")
	check_eq(t.logs[-1], ["Only stable addonkit releases are offered.", false], "off logged")


func test_failure_reenables_what_it_disabled() -> void:
	var bridge := FakeBridge.new()
	bridge.enabled = {"dialogue": true}
	var kit := FailingKit.new()
	kit.addons_root = tmp_dir("dc_fail_cfg")
	DirAccess.make_dir_recursive_absolute(kit.addons_root + "/dialogue")
	var f := FileAccess.open(kit.addons_root + "/dialogue/plugin.cfg", FileAccess.WRITE)
	f.store_string("[plugin]\nname=\"d\"\n")
	f.close()
	var t := {"bridge": bridge, "logs": [], "rows": [], "busy": [], "restart": []}
	_wire(t, DockController.new(bridge, func(_token: String): return kit))
	var r: Dictionary = await t.ctl.run("remove", ["dialogue"])
	check_eq(r.ok, false, "remove failed")
	check_eq(bridge.sets(), [["dialogue", false], ["dialogue", true]], "disabled then enabled again")
	check_eq(_errors(t), ["dialogue: cannot delete it."], "no disabled warning when re-enabled")


## A dock over the effects world with a fake bridge; the kit never writes
## project.godot (manage_plugins and manage_autoloads off).
func _fx(id: String) -> Dictionary:
	var w := EffectsWorld.world(self, id)
	var t := {"w": w, "bridge": FakeBridge.new(), "logs": [], "rows": [], "busy": [], "restart": []}
	var ctl := DockController.new(t.bridge, func(_token: String):
		var ak = Addonkit.new(w.f, w.root)
		ak.staging_root = w.staging
		ak.cache_root = w.cache
		ak.save_project_settings = true
		return ak)
	_wire(t, ctl)
	return t


func _has_log(t: Dictionary, needle: String) -> bool:
	for l in t.logs:
		if not l[1] and needle in l[0]:
			return true
	return false


func test_dock_applies_autoloads_before_enable() -> void:
	var t := _fx("dc_fx_apply")
	EffectsWorld.manifest(t.w, {"savekit": "^1.0.0"})
	var before := EffectsWorld.bytes(t.w.root + "/project.godot")
	var r: Dictionary = await t.ctl.run("install")
	check(r.ok, "install ok " + str(r.get("error", "")))
	var b = t.bridge
	var add: int = b.index_of_call("add_autoload", ["SaveManager", EffectsWorld.SAVEKIT_PATH])
	var en: int = b.index_of_call("set_plugin_enabled", ["savekit", true])
	check(add >= 0 and en >= 0 and add < en, "autoload added before the plugin is enabled: %d %d" % [add, en])
	check_eq(EffectsWorld.bytes(t.w.root + "/project.godot"), before, "project.godot unchanged")
	check_eq(b.autoloads, {"SaveManager": "*" + EffectsWorld.SAVEKIT_PATH}, "autoload present")


func test_dock_restores_after_plugin_overwrite() -> void:
	var t := _fx("dc_fx_over")
	EffectsWorld.manifest(t.w, {"savekit": "^1.0.0", "savestate": {"version": "^1.0.0", "autoloads": {}}})
	var b = t.bridge
	b.on_set = func(name: String, on: bool) -> void:
		if name == "savestate" and on:
			b.autoloads["SaveManager"] = "*" + EffectsWorld.SAVESTATE_PATH
	var r: Dictionary = await t.ctl.run("install")
	check(r.ok, "install ok " + str(r.get("error", "")))
	check_eq(b.autoloads.get("SaveManager"), "*" + EffectsWorld.SAVEKIT_PATH, "savekit's value is back")
	check(_has_log(t, "restored"), "restoration logged: " + str(t.logs))
	check(_has_log(t, "savestate registered autoload SaveManager on enable; restored savekit."), "copy: " + str(t.logs))


func test_dock_restores_after_disable_deletes_other() -> void:
	var t := _fx("dc_fx_del")
	EffectsWorld.manifest(t.w, {"savekit": "^1.0.0", "savestate": {"version": "^1.0.0", "autoloads": {}}})
	var r: Dictionary = await t.ctl.run("install")
	check(r.ok, "install ok " + str(r.get("error", "")))
	var b = t.bridge
	b.enabled = {"savekit": true, "savestate": true}
	b.on_set = func(name: String, on: bool) -> void:
		if name == "savestate" and not on:
			b.autoloads.erase("SaveManager")
	t.logs.clear()
	r = await t.ctl.run("remove", ["savestate"])
	check(r.ok, "remove ok " + str(r.get("error", "")))
	check_eq(b.autoloads.get("SaveManager"), "*" + EffectsWorld.SAVEKIT_PATH, "SaveManager is back")
	check(_has_log(t, "savestate removed autoload SaveManager on disable; restored savekit."), "copy: " + str(t.logs))


func test_dock_leaves_unrelated_autoload() -> void:
	var t := _fx("dc_fx_extra")
	EffectsWorld.manifest(t.w, {"savekit": "^1.0.0"})
	var b = t.bridge
	b.on_set = func(name: String, on: bool) -> void:
		if name == "savekit" and on:
			b.autoloads["Extra"] = "*res://x.gd"
	var r: Dictionary = await t.ctl.run("install")
	check(r.ok, "install ok " + str(r.get("error", "")))
	check_eq(b.autoloads.get("Extra"), "*res://x.gd", "Extra untouched")
	check_eq(b.autoloads.get("SaveManager"), "*" + EffectsWorld.SAVEKIT_PATH, "plan applied")


func test_dock_restores_snapshot_values() -> void:
	var t := _fx("dc_fx_snap")
	EffectsWorld.manifest(t.w, {"savekit": "^1.0.0"})
	var b = t.bridge
	b.autoloads = {"Mine": "*res://mine.gd", "Raw": "res://raw.gd"}
	b.on_set = func(name: String, on: bool) -> void:
		if name == "savekit" and on:
			b.autoloads.erase("Mine")
			b.autoloads["Raw"] = "*res://other.gd"
	var r: Dictionary = await t.ctl.run("install")
	check(r.ok, "install ok " + str(r.get("error", "")))
	check_eq(b.autoloads.get("Mine"), "*res://mine.gd", "starred value re-added")
	check_eq(b.autoloads.get("Raw"), "res://raw.gd", "raw value restored as is")
	check(b.index_of_call("set_autoload_raw", ["Raw", "res://raw.gd"]) >= 0, "raw restore through the bridge")


func test_dock_removed_plugin_cleans_its_own_undeclared_autoload() -> void:
	var t := _fx("dc_fx_own")
	EffectsWorld.manifest(t.w, {"plain": "^1.0.0"})
	var r: Dictionary = await t.ctl.run("install")
	check(r.ok, "install ok " + str(r.get("error", "")))
	var b = t.bridge
	b.enabled = {"plain": true}
	b.autoloads = {"PkgSingleton": "*res://addons/plain/s.gd"}
	b.on_set = func(name: String, on: bool) -> void:
		if name == "plain" and not on:
			b.autoloads.erase("PkgSingleton")
	r = await t.ctl.run("remove", ["plain"])
	check(r.ok, "remove ok " + str(r.get("error", "")))
	check(not b.autoloads.has("PkgSingleton"), "no dangling autoload: " + str(b.autoloads))


func test_dock_restore_runs_after_reenable() -> void:
	var bridge := FakeBridge.new()
	bridge.enabled = {"dialogue": true}
	bridge.autoloads = {"Mine": "*res://mine.gd"}
	var kit := FailingKit.new()
	kit.addons_root = tmp_dir("dc_fail_restore")
	DirAccess.make_dir_recursive_absolute(kit.addons_root + "/dialogue")
	var f := FileAccess.open(kit.addons_root + "/dialogue/plugin.cfg", FileAccess.WRITE)
	f.store_string("[plugin]\nname=\"d\"\n")
	f.close()
	bridge.on_set = func(name: String, on: bool) -> void:
		if name == "dialogue" and on:
			bridge.autoloads.erase("Mine")
	var t := {"bridge": bridge, "logs": [], "rows": [], "busy": [], "restart": []}
	_wire(t, DockController.new(bridge, func(_token: String): return kit))
	await t.ctl.run("remove", ["dialogue"])
	check_eq(bridge.autoloads.get("Mine"), "*res://mine.gd", "restored after the re-enable")


func test_dock_plugin_reregistering_a_removed_name_is_removed_again() -> void:
	var t := _fx("dc_fx_rereg")
	EffectsWorld.manifest(t.w, {"savekit": "^1.0.0", "plain": "^1.0.0"})
	var r: Dictionary = await t.ctl.run("install")
	check(r.ok, "install ok " + str(r.get("error", "")))
	var b = t.bridge
	check(b.autoloads.has("SaveManager"), "setup: SaveManager planned")
	# The editor saved it into project.godot, which the core reads to plan the removal.
	EffectsWorld.project(t.w, EffectsWorld.PROJECT + "\n[autoload]\n\nSaveManager=\"*" + EffectsWorld.SAVEKIT_PATH + "\"\n")
	# Disabling savekit through the hook re-registers its own name; the plan
	# removes it and a later enable of another plugin registers it once more.
	b.enabled = {"savekit": true}
	b.on_set = func(name: String, on: bool) -> void:
		if name == "savekit" and not on:
			b.autoloads["SaveManager"] = "*res://addons/other/x.gd"
	r = await t.ctl.run("remove", ["savekit"])
	check(r.ok, "remove ok " + str(r.get("error", "")))
	check(not b.autoloads.has("SaveManager"), "removed: " + str(b.autoloads))


func test_dock_logs_autoload_changes_like_the_cli() -> void:
	var t := _fx("dc_fx_logs")
	EffectsWorld.manifest(t.w, {"savekit": "^1.0.0"})
	var r: Dictionary = await t.ctl.run("install")
	check(r.ok, "install ok " + str(r.get("error", "")))
	check(_has_log(t, "autoload added SaveManager (savekit)"), "added logged: " + str(t.logs))
	check_eq(r.autoloads_plan.want, [{"name": "SaveManager", "path": EffectsWorld.SAVEKIT_PATH}], "plan carries want")
	EffectsWorld.project(t.w, EffectsWorld.PROJECT + "\n[autoload]\n\nSaveManager=\"*" + EffectsWorld.SAVEKIT_PATH + "\"\n")
	t.logs.clear()
	r = await t.ctl.run("install")
	check(r.ok, "reinstall ok " + str(r.get("error", "")))
	check(not _has_log(t, "autoload added"), "nothing added again: " + str(t.logs))
	r = await t.ctl.run("remove", ["savekit"])
	check(r.ok, "remove ok " + str(r.get("error", "")))
	check(_has_log(t, "autoload removed SaveManager (savekit)"), "removed logged: " + str(t.logs))
	check_eq(r.autoloads_plan.want, [], "nothing wanted")


func test_dock_orders_autoloads_like_the_plan() -> void:
	var t := _fx("dc_fx_order")
	var ggs := {"version": "^3.3.0", "autoloads": {"GGS": EffectsWorld.GGS_PATH}}
	EffectsWorld.manifest(t.w, {"savekit": "^1.0.0", "ggs": ggs})
	var b = t.bridge
	# Already registered (same values) but in the other order, after a user one.
	b.autoloads = {"SaveManager": "*" + EffectsWorld.SAVEKIT_PATH, "Mine": "*res://mine.gd", "GGS": "*" + EffectsWorld.GGS_PATH}
	var r: Dictionary = await t.ctl.run("install")
	check(r.ok, "install ok " + str(r.get("error", "")))
	check_eq(r.autoloads_plan.want, [{"name": "GGS", "path": EffectsWorld.GGS_PATH}, {"name": "SaveManager", "path": EffectsWorld.SAVEKIT_PATH}], "plan order")
	var owned := []
	for n in b.autoloads:
		if n != "Mine":
			owned.append(n)
	check_eq(owned, ["GGS", "SaveManager"], "final order matches the plan: " + str(b.autoloads.keys()))
	check(b.autoloads.has("Mine"), "user autoload kept")


func test_dock_keeps_plan_order_after_plugin_code() -> void:
	var t := _fx("dc_fx_order2")
	var ggs := {"version": "^3.3.0", "autoloads": {"GGS": EffectsWorld.GGS_PATH}}
	EffectsWorld.manifest(t.w, {"savekit": "^1.0.0", "ggs": ggs})
	var b = t.bridge
	# Enabling ggs drops its autoload; the restore appends it after SaveManager.
	b.on_set = func(name: String, on: bool) -> void:
		if name == "ggs" and on:
			b.autoloads.erase("GGS")
	var r: Dictionary = await t.ctl.run("install")
	check(r.ok, "install ok " + str(r.get("error", "")))
	check_eq(b.autoloads.keys(), ["GGS", "SaveManager"], "plan order restored")
