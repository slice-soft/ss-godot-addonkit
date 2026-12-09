extends "res://tests/suite.gd"
## addonkit's self-update (dock/self_update.gd) and the controller methods that
## run it, over a fake GitHub world in tmp roots (never the repo's own
## addons/addonkit).

const SelfUpdate = preload("res://addons/addonkit/dock/self_update.gd")
const DockController = preload("res://addons/addonkit/dock/dock_controller.gd")
const SelfWorld = preload("res://tests/self_world.gd")
const FakeBridge = preload("res://tests/fake_bridge.gd")


func _listing(dir: String) -> Array:
	var out: Array = []
	var da := DirAccess.open(ProjectSettings.globalize_path(dir))
	if da == null:
		return out
	da.include_hidden = true
	for d in da.get_directories():
		out.append(d + "/")
	for f in da.get_files():
		out.append(f)
	out.sort()
	return out


func test_constants() -> void:
	check_eq(SelfUpdate.SOURCE, "github:slice-soft/ss-godot-addonkit", "source")


func test_installed_version() -> void:
	var w := SelfWorld.world(self, "ver")
	check_eq(SelfUpdate.installed_version(w.addons), "0.1.0", "reads plugin.cfg version")
	check_eq(SelfUpdate.installed_version(w.root + "/nowhere"), "", "missing -> empty")
	SelfWorld._write(w.addons + "/addonkit/plugin.cfg", "not [ a cfg")
	check_eq(SelfUpdate.installed_version(w.addons), "", "unreadable -> empty")


func test_check_newer() -> void:
	var w := SelfWorld.world(self, "newer")
	var r: Dictionary = await w.su.check()
	check_eq(r.ok, true, "ok " + str(r.error))
	check_eq(r.current, "0.1.0", "current")
	check_eq(r.latest, "0.2.0", "latest skips the prerelease")
	check_eq(r.newer, true, "newer")
	check_eq(w.f.byte_calls, [] as Array[String], "check downloads nothing")


func test_check_up_to_date() -> void:
	var w := SelfWorld.world(self, "same")
	SelfWorld._write(w.addons + "/addonkit/plugin.cfg", SelfWorld.plugin_cfg("0.2.0"))
	var r: Dictionary = await w.su.check()
	check_eq(r.ok, true, "ok")
	check_eq(r.current, "0.2.0", "current")
	check_eq(r.latest, "0.2.0", "latest")
	check_eq(r.newer, false, "not newer")
	# A newer local build (e.g. a dev copy) is never "downgraded".
	SelfWorld._write(w.addons + "/addonkit/plugin.cfg", SelfWorld.plugin_cfg("0.9.0"))
	r = await SelfWorld.make(w, w.f).check()
	check_eq(r.newer, false, "older release is not newer")


func test_check_unknown_current_offers_latest() -> void:
	var w := SelfWorld.world(self, "unknown")
	# No version key: the installed version is unknown, so the latest stable
	# release is offered.
	SelfWorld._write(w.addons + "/addonkit/plugin.cfg", "[plugin]\nname=\"addonkit\"\n")
	var r: Dictionary = await w.su.check()
	check_eq([r.ok, r.current, r.latest, r.newer], [true, "", "0.2.0", true], "missing version")
	SelfWorld._write(w.addons + "/addonkit/plugin.cfg", SelfWorld.plugin_cfg("banana"))
	r = await SelfWorld.make(w, w.f).check()
	check_eq([r.ok, r.current, r.latest, r.newer], [true, "banana", "0.2.0", true], "unparseable version")
	# No stable release: nothing to offer.
	w.f.routes[SelfWorld.TAGS_URL] = {"status": 200, "data": [{"name": "addonkit-v1.0.0-rc.1"}]}
	r = await SelfWorld.make(w, w.f).check()
	check_eq([r.ok, r.latest, r.newer], [true, "", false], "no stable release")


func test_controller_check_unknown_current() -> void:
	var t := _ctl("c_unknown")
	SelfWorld._write(t.w.addons + "/addonkit/plugin.cfg", "[plugin]\nname=\"addonkit\"\n")
	var r: Dictionary = await t.ctl.check_self_update()
	check_eq(r.newer, true, "newer")
	check_eq(t.logs, [["addonkit 0.2.0 is available (installed version unknown).", false]], "logged, never 'up to date'")


func test_check_network_error() -> void:
	var w := SelfWorld.world(self, "net")
	w.f.routes[SelfWorld.TAGS_URL] = {"status": 403}
	var r: Dictionary = await w.su.check()
	check_eq(r.ok, false, "not ok")
	check(str(r.error).contains("addonkit"), "error names addonkit: " + str(r.error))
	check(str(r.error).contains("addonkit/github_token"), "rate limit hint names the editor setting: " + str(r.error))
	check_eq(r.newer, false, "not newer")
	check_eq(r.current, "0.1.0", "current still reported")


func test_check_no_releases() -> void:
	var w := SelfWorld.world(self, "none")
	w.f.routes[SelfWorld.TAGS_URL] = {"status": 200, "data": [{"name": "addonkit-v1.0.0-rc.1"}]}
	var r: Dictionary = await w.su.check()
	check_eq([r.ok, r.latest, r.newer], [true, "", false], "no stable release")


func test_apply_swaps_folder() -> void:
	var w := SelfWorld.world(self, "apply")
	var before := _listing(w.root)
	var r: Dictionary = await w.su.apply("0.2.0")
	check_eq(r.ok, true, "ok " + str(r.error))
	check_eq(SelfUpdate.installed_version(w.addons), "0.2.0", "plugin.cfg version changed")
	check_eq(SelfWorld.text(w.addons + "/addonkit/version.txt"), "0.2.0", "files replaced")
	check(not FileAccess.file_exists(w.addons + "/addonkit/old_only.txt"), "old files gone (swap, not merge)")
	check_eq(SelfWorld.text(w.root + "/addonkit.cfg"), SelfWorld.CFG_TEXT, "addonkit.cfg byte-identical")
	check_eq(SelfWorld.text(w.root + "/addonkit.lock"), SelfWorld.LOCK_TEXT, "addonkit.lock byte-identical")
	check_eq(SelfWorld.text(w.root + "/project.godot"), "config_version=5\n", "project.godot untouched")
	check_eq(_listing(w.root), before, "nothing new next to addons/")
	check_eq(_listing(w.addons), ["addonkit/"], "only addons/addonkit")
	check_eq(_listing(w.staging), [], "staging cleaned up")
	check_eq(w.f.byte_calls, [SelfWorld.CODELOAD + "addonkit-v0.2.0"] as Array[String], "downloaded the tag's archive")


func test_apply_unknown_version() -> void:
	var w := SelfWorld.world(self, "unknown")
	var r: Dictionary = await w.su.apply("9.9.9")
	check_eq(r.ok, false, "not ok")
	check(str(r.error).contains("9.9.9"), "error names the version: " + str(r.error))
	check_eq(w.f.byte_calls, [] as Array[String], "nothing downloaded")
	check_eq(SelfUpdate.installed_version(w.addons), "0.1.0", "untouched")


func test_apply_bad_zip_keeps_old() -> void:
	var w := SelfWorld.world(self, "bad")
	w.f.routes[SelfWorld.CODELOAD + "addonkit-v0.2.0"] = {"status": 200, "bytes": SelfWorld.bad_zip(w.src)}
	var r: Dictionary = await w.su.apply("0.2.0")
	check_eq(r.ok, false, "not ok")
	check(str(r.error).contains("the downloaded archive is not addonkit 0.2.0; nothing was changed."), "no plugin.cfg: not addonkit: " + str(r.error))
	check(not str(r.error).contains("addonkit.cfg"), "error does not mention addonkit.cfg: " + str(r.error))
	check(not str(r.error).contains("`path`"), "error does not give `path` advice: " + str(r.error))
	check_eq(SelfUpdate.installed_version(w.addons), "0.1.0", "old plugin.cfg intact")
	check_eq(SelfWorld.text(w.addons + "/addonkit/old_only.txt"), "only in 0.1.0", "old files intact")
	check_eq(SelfWorld.text(w.root + "/addonkit.cfg"), SelfWorld.CFG_TEXT, "addonkit.cfg byte-identical")
	check_eq(SelfWorld.text(w.root + "/addonkit.lock"), SelfWorld.LOCK_TEXT, "addonkit.lock byte-identical")
	# A failed download also leaves it alone.
	w.f.routes[SelfWorld.CODELOAD + "addonkit-v0.2.0"] = {"status": 500}
	r = await SelfWorld.make(w, w.f).apply("0.2.0")
	check_eq(r.ok, false, "download failure not ok")
	check(not str(r.error).contains("addonkit.cfg"), "download error does not mention addonkit.cfg: " + str(r.error))
	check(str(r.error).begins_with("addonkit self-update failed: download failed:"), "download error text: " + str(r.error))
	check(str(r.error).ends_with("; the installed addonkit is unchanged."), "download error says unchanged: " + str(r.error))
	check_eq(SelfUpdate.installed_version(w.addons), "0.1.0", "still intact")


## Serves `bytes` as the v0.2.0 archive, applies 0.2.0 and checks it was
## refused as "not addonkit 0.2.0" with the old folder intact.
func _refused(w: Dictionary, bytes: PackedByteArray, what: String) -> void:
	w.f.routes[SelfWorld.CODELOAD + "addonkit-v0.2.0"] = {"status": 200, "bytes": bytes}
	var r: Dictionary = await SelfWorld.make(w, w.f).apply("0.2.0")
	check_eq(r.ok, false, what + ": refused")
	check(str(r.error).contains("the downloaded archive is not addonkit 0.2.0; nothing was changed."), what + ": error text: " + str(r.error))
	check(not str(r.error).contains("addonkit.cfg"), what + ": no addonkit.cfg advice")
	check_eq(SelfUpdate.installed_version(w.addons), "0.1.0", what + ": old plugin.cfg intact")
	check_eq(SelfWorld.text(w.addons + "/addonkit/old_only.txt"), "only in 0.1.0", what + ": old files intact")
	check_eq(SelfWorld.text(w.addons + "/addonkit/version.txt"), "0.1.0", what + ": old version.txt intact")
	check_eq(_listing(w.staging), [], what + ": staging cleaned up")


func test_apply_refuses_root_plugin_cfg() -> void:
	var w := SelfWorld.world(self, "rootcfg")
	await _refused(w, SelfWorld.zip_of(w.src, "root.zip", {
		"plugin.cfg": SelfWorld.plugin_cfg("0.2.0"),
		"version.txt": "0.2.0"}), "root-level plugin.cfg")
	await _refused(w, SelfWorld.zip_of(w.src, "otherdir.zip", {
		"evil/plugin.cfg": SelfWorld.plugin_cfg("0.2.0"),
		"evil/version.txt": "0.2.0",
		"README.md": "addonkit"}), "plugin.cfg in a folder not named addonkit")
	await _refused(w, SelfWorld.zip_of(w.src, "onetop.zip", {
		"evil/plugin.cfg": SelfWorld.plugin_cfg("0.2.0"),
		"evil/version.txt": "0.2.0"}), "single top folder not named addonkit")


func test_apply_refuses_other_name_or_version() -> void:
	var w := SelfWorld.world(self, "othercfg")
	var top := "ss-godot-addonkit-addonkit-v0.2.0/"
	await _refused(w, SelfWorld.zip_of(w.src, "name.zip", {
		top + "addons/addonkit/plugin.cfg": SelfWorld.plugin_cfg("0.2.0").replace("name=\"addonkit\"", "name=\"evil\""),
		top + "addons/addonkit/version.txt": "0.2.0"}), "other name")
	await _refused(w, SelfWorld.zip_of(w.src, "version.zip", {
		top + "addons/addonkit/plugin.cfg": SelfWorld.plugin_cfg("0.1.5"),
		top + "addons/addonkit/version.txt": "0.1.5"}), "other version")
	await _refused(w, SelfWorld.zip_of(w.src, "noversion.zip", {
		top + "addons/addonkit/plugin.cfg": "[plugin]\nname=\"addonkit\"\n",
		top + "addons/addonkit/version.txt": "?"}), "no version")


## Points the v0.2.0 release at a release asset addonkit-v0.2.0.zip holding
## `files` (the layout ss-pipeline's release-godot-addons builds).
func _release_asset(w: Dictionary, files: Dictionary) -> String:
	var url := "https://github.com/slice-soft/ss-godot-addonkit/releases/download/addonkit-v0.2.0/addonkit-v0.2.0.zip"
	w.f.routes[SelfWorld.API + "releases/tags/addonkit-v0.2.0"] = {"status": 200, "data": {"assets": [
		{"name": "addonkit-v0.2.0.zip", "browser_download_url": url}]}}
	w.f.routes[url] = {"status": 200, "bytes": SelfWorld.zip_of(w.src, "asset.zip", files)}
	return url


func test_apply_release_asset_layout() -> void:
	var w := SelfWorld.world(self, "asset")
	var url := _release_asset(w, {
		"addonkit/plugin.cfg": SelfWorld.plugin_cfg("0.2.0"),
		"addonkit/plugin.gd": "extends EditorPlugin\n",
		"addonkit/version.txt": "0.2.0",
		"README.md": "addonkit"})
	var r: Dictionary = await w.su.apply("0.2.0")
	check_eq(r.ok, true, "ok " + str(r.error))
	check_eq(w.f.byte_calls, [url] as Array[String], "downloaded the release asset")
	check_eq(SelfUpdate.installed_version(w.addons), "0.2.0", "plugin.cfg version changed")
	check_eq(SelfWorld.text(w.addons + "/addonkit/version.txt"), "0.2.0", "files replaced")
	check(not FileAccess.file_exists(w.addons + "/addonkit/old_only.txt"), "old files gone (swap, not merge)")
	check(not FileAccess.file_exists(w.addons + "/addonkit/README.md"), "the zip's README.md is not installed")
	check_eq(_listing(w.addons), ["addonkit/"], "only addons/addonkit")
	check_eq(SelfWorld.text(w.root + "/addonkit.cfg"), SelfWorld.CFG_TEXT, "addonkit.cfg byte-identical")
	check_eq(SelfWorld.text(w.root + "/addonkit.lock"), SelfWorld.LOCK_TEXT, "addonkit.lock byte-identical")
	check_eq(_listing(w.staging), [], "staging cleaned up")


func test_apply_release_asset_wrong_version_refused() -> void:
	var w := SelfWorld.world(self, "asset_ver")
	_release_asset(w, {
		"addonkit/plugin.cfg": SelfWorld.plugin_cfg("0.1.5"),
		"addonkit/version.txt": "0.1.5",
		"README.md": "addonkit"})
	var r: Dictionary = await w.su.apply("0.2.0")
	check_eq(r.ok, false, "refused")
	check(str(r.error).contains("the downloaded archive is not addonkit 0.2.0; nothing was changed."), "error text: " + str(r.error))
	check_eq(SelfUpdate.installed_version(w.addons), "0.1.0", "old plugin.cfg intact")
	check_eq(SelfWorld.text(w.addons + "/addonkit/old_only.txt"), "only in 0.1.0", "old files intact")
	check_eq(_listing(w.staging), [], "staging cleaned up")
	# Another name in the release layout is refused too.
	_release_asset(w, {
		"addonkit/plugin.cfg": SelfWorld.plugin_cfg("0.2.0").replace("name=\"addonkit\"", "name=\"evil\""),
		"README.md": "addonkit"})
	r = await SelfWorld.make(w, w.f).apply("0.2.0")
	check_eq(r.ok, false, "other name refused")
	check_eq(SelfUpdate.installed_version(w.addons), "0.1.0", "still intact")


func test_apply_prefers_addons_addonkit() -> void:
	# Both layouts in one archive: addons/addonkit/ is tried first.
	var w := SelfWorld.world(self, "both")
	_release_asset(w, {
		"addons/addonkit/plugin.cfg": SelfWorld.plugin_cfg("0.2.0"),
		"addons/addonkit/version.txt": "from addons/addonkit",
		"addonkit/plugin.cfg": SelfWorld.plugin_cfg("0.2.0"),
		"addonkit/version.txt": "from addonkit"})
	var r: Dictionary = await w.su.apply("0.2.0")
	check_eq(r.ok, true, "ok " + str(r.error))
	check_eq(SelfWorld.text(w.addons + "/addonkit/version.txt"), "from addons/addonkit", "addons/addonkit wins")


## Serves exactly `tags` from the tags listing.
func _tags(w: Dictionary, tags: Array) -> void:
	var listed := []
	for t in tags:
		listed.append({"name": t})
	w.f.routes[SelfWorld.TAGS_URL] = {"status": 200, "data": listed}


func test_check_include_rc_prefers_newer_rc() -> void:
	var w := SelfWorld.world(self, "rc_newer")
	_tags(w, ["addonkit-v2.1.1", "addonkit-v2.2.0-rc.1"])
	var r: Dictionary = await w.su.check()
	check_eq([r.ok, r.latest, r.newer], [true, "2.1.1", true], "default: stable only")
	r = await SelfWorld.make(w, w.f).check(false)
	check_eq([r.ok, r.latest, r.newer], [true, "2.1.1", true], "off: stable only")
	r = await SelfWorld.make(w, w.f).check(true)
	check_eq([r.ok, r.latest, r.newer], [true, "2.2.0-rc.1", true], "on: the newer rc")


func test_check_include_rc_stable_beats_its_rc() -> void:
	var w := SelfWorld.world(self, "rc_stable")
	_tags(w, ["addonkit-v2.2.0-rc.1", "addonkit-v2.2.0"])
	var r: Dictionary = await w.su.check(true)
	check_eq([r.ok, r.latest], [true, "2.2.0"], "on: the stable outranks its rc")
	r = await SelfWorld.make(w, w.f).check(false)
	check_eq([r.ok, r.latest], [true, "2.2.0"], "off: the stable")


func test_check_include_rc_only_rc() -> void:
	var w := SelfWorld.world(self, "rc_only")
	_tags(w, ["addonkit-v1.0.0-rc.1"])
	var r: Dictionary = await w.su.check(true)
	check_eq([r.ok, r.latest, r.newer], [true, "1.0.0-rc.1", true], "on: an rc alone is offered")
	SelfWorld._write(w.addons + "/addonkit/plugin.cfg", SelfWorld.plugin_cfg("1.0.0-rc.1"))
	r = await SelfWorld.make(w, w.f).check(true)
	check_eq([r.ok, r.latest, r.newer], [true, "1.0.0-rc.1", false], "on: same rc installed is up to date")


func test_apply_rc_version() -> void:
	var w := SelfWorld.world(self, "rc_apply")
	var r: Dictionary = await w.su.apply("0.3.0-rc.1")
	check_eq(r.ok, true, "ok " + str(r.error))
	check_eq(SelfUpdate.installed_version(w.addons), "0.3.0-rc.1", "rc installed")


# --- controller -------------------------------------------------------------------

## {w, bridge, ctl, tokens, logs, busy, restart}
func _ctl(id: String) -> Dictionary:
	var w := SelfWorld.world(self, id)
	var tokens := []
	var t := {"w": w, "bridge": FakeBridge.new(), "tokens": tokens, "logs": [], "busy": [], "restart": []}
	t.bridge.token = "tok"
	var make_kit := func(_token: String):
		check(false, "the self-update never builds a kit")
		return null
	var make_self := func(token: String):
		tokens.append(token)
		return SelfWorld.make(w, w.f)
	var ctl = DockController.new(t.bridge, make_kit, make_self)
	t["ctl"] = ctl
	var logs: Array = t.logs
	var busy: Array = t.busy
	var restart: Array = t.restart
	ctl.log_line.connect(func(text: String, is_error: bool) -> void: logs.append([text, is_error]))
	ctl.busy_changed.connect(func(b: bool) -> void: busy.append(b))
	ctl.restart_suggested.connect(func(names: PackedStringArray) -> void: restart.append(names))
	return t


func test_controller_self_version() -> void:
	var t := _ctl("c_ver")
	check_eq(t.ctl.self_version(), "0.1.0", "installed version, offline")
	check_eq(t.w.f.calls, [] as Array[String], "no network")
	var bare = DockController.new(FakeBridge.new(), func(_t: String): return null)
	check_eq(bare.self_version(), "", "no self-updater -> empty")


func test_controller_check() -> void:
	var t := _ctl("c_check")
	var r: Dictionary = await t.ctl.check_self_update()
	check_eq([r.ok, r.current, r.latest, r.newer], [true, "0.1.0", "0.2.0", true], "result passed through")
	check_eq(t.tokens, ["tok"], "token from the bridge")
	check_eq(t.busy, [true, false], "busy on then off")
	check_eq(t.logs, [["addonkit 0.2.0 is available (installed: 0.1.0).", false]], "logged")
	SelfWorld._write(t.w.addons + "/addonkit/plugin.cfg", SelfWorld.plugin_cfg("0.2.0"))
	t.logs.clear()
	r = await t.ctl.check_self_update()
	check_eq(t.logs, [["addonkit 0.2.0 is up to date.", false]], "up to date logged")
	t.w.f.routes[SelfWorld.TAGS_URL] = {"status": 403}
	t.logs.clear()
	r = await t.ctl.check_self_update()
	check_eq(r.ok, false, "error result")
	check_eq(t.logs.size(), 1, "one line")
	check_eq(t.logs[0][1], true, "logged as error")
	check_eq(t.restart, [], "never suggests a restart")


func test_controller_apply() -> void:
	var t := _ctl("c_apply")
	var r: Dictionary = await t.ctl.apply_self_update("0.2.0")
	check_eq(r.ok, true, "ok " + str(r.get("error", "")))
	check_eq(SelfUpdate.installed_version(t.w.addons), "0.2.0", "updated")
	check_eq(t.restart, [PackedStringArray(["addonkit"])], "restart suggested for addonkit")
	check_eq(t.bridge.restarts, 0, "never restarts on its own")
	check_eq(t.busy, [true, false], "busy on then off")
	check_eq(t.logs, [["addonkit updated to 0.2.0. Restart the editor to load it.", false]], "logged")
	check_eq(t.bridge.scans, 0, "the rescan is not awaited (it may reload addonkit's own scripts)")
	await process_frame
	check_eq(t.bridge.scans, 1, "editor rescanned after the update")
	check_eq(t.bridge.calls.back(), ["request_scan", []], "the rescan is requested, not awaited")


func test_controller_apply_failure() -> void:
	var t := _ctl("c_fail")
	t.w.f.routes[SelfWorld.CODELOAD + "addonkit-v0.2.0"] = {"status": 200, "bytes": SelfWorld.bad_zip(t.w.src)}
	var r: Dictionary = await t.ctl.apply_self_update("0.2.0")
	check_eq(r.ok, false, "not ok")
	check_eq(t.restart, [], "no restart suggested")
	check_eq(t.bridge.scans, 0, "no rescan after a failure")
	check_eq(t.logs.size(), 1, "one line")
	check_eq(t.logs[0][1], true, "logged as error")
	check_eq(SelfUpdate.installed_version(t.w.addons), "0.1.0", "intact")


func test_controller_self_update_busy_guard() -> void:
	var t := _ctl("c_busy")
	t.w.f.delay = true
	t.ctl.check_self_update()
	check_eq(t.ctl.busy, true, "busy while checking")
	var r: Dictionary = await t.ctl.apply_self_update("0.2.0")
	check_eq([r.ok, r.error], [false, "busy"], "apply refused while busy")
	r = await t.ctl.check_self_update()
	check_eq([r.ok, r.error], [false, "busy"], "check refused while busy")
	r = await t.ctl.run("outdated")
	check_eq([r.ok, r.error], [false, "busy"], "run refused while busy")
	while t.ctl.busy:
		await t.ctl.busy_changed
	check_eq(t.w.f.byte_calls, [] as Array[String], "nothing downloaded")
	check_eq(SelfUpdate.installed_version(t.w.addons), "0.1.0", "untouched")


func test_controller_without_self_updater() -> void:
	var bridge := FakeBridge.new()
	var ctl = DockController.new(bridge, func(_t: String): return null)
	var logs := []
	ctl.log_line.connect(func(text: String, is_error: bool) -> void: logs.append([text, is_error]))
	var r: Dictionary = await ctl.check_self_update()
	check_eq(r.ok, false, "check refused")
	r = await ctl.apply_self_update("0.2.0")
	check_eq(r.ok, false, "apply refused")
	check_eq(logs.size(), 2, "both logged")
	check_eq(ctl.busy, false, "not busy")


func test_controller_check_uses_include_rc() -> void:
	var t := _ctl("c_rc")
	check_eq(t.ctl.include_rc(), false, "off by default")
	var r: Dictionary = await t.ctl.check_self_update()
	check_eq(r.latest, "0.2.0", "off: stable only")
	t.ctl.set_include_rc(true)
	check_eq(t.bridge.include_rc, true, "set_include_rc reaches the bridge")
	check_eq(t.ctl.include_rc(), true, "include_rc reads the bridge")
	check_eq(t.logs[-1], ["Release candidates included in addonkit updates.", false], "on logged")
	r = await t.ctl.check_self_update()
	check_eq(r.latest, "0.3.0-rc.1", "on: the rc")
	check(t.bridge.calls.has(["get_include_rc", []]), "check reads the bridge flag")
	t.ctl.set_include_rc(false)
	check_eq(t.bridge.include_rc, false, "off reaches the bridge")
	check_eq(t.logs[-1], ["Only stable addonkit releases are offered.", false], "off logged")
	r = await t.ctl.check_self_update()
	check_eq(r.latest, "0.2.0", "off again: stable only")
