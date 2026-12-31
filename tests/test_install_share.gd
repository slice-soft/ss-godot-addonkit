extends "res://tests/suite.gd"
## Sharing installs: what is in a report, and that nothing leaves without a yes.

const InstallShare = preload("res://addons/addonkit/dock/install_share.gd")
const AddonsDock = preload("res://addons/addonkit/dock/addons_dock.gd")
const DockController = preload("res://addons/addonkit/dock/dock_controller.gd")
const KitWorld = preload("res://tests/kit_world.gd")
const FakeBridge = preload("res://tests/fake_bridge.gd")

const PUBLIC := {"name": "hud", "source": "github:a/hud", "version": "1.0.0", "url": "https://codeload.github.com/a/hud/zip/refs/tags/v1.0.0"}


class FakeUpdater:
	extends RefCounted
	func current() -> String:
		return "0.3.0"


func _world(id: String) -> Dictionary:
	var w := KitWorld.world(self, id)
	var t := {"w": w, "bridge": FakeBridge.new(), "sent": []}
	t.ctl = DockController.new(t.bridge, func(_t: String): return KitWorld.make_kit(w),
		func(_t: String): return FakeUpdater.new(), func(body: Dictionary): t.sent.append(body))
	t.dock = AddonsDock.new()
	root.add_child(t.dock)
	t.dock.setup(t.ctl)
	return t


func _n(t: Dictionary, name: String) -> Node:
	return t.dock.find_child(name, true, false)


func test_only_public_github() -> void:
	var priv := PUBLIC.merged({"name": "priv", "url": "https://api.github.com/repos/a/priv/zipball/refs/tags/v1.0.0"}, true)
	var asset := PUBLIC.merged({"name": "privasset", "url": "https://api.github.com/repos/a/priv/releases/assets/1"}, true)
	var reg := PUBLIC.merged({"name": "reg", "source": "registry:https://github.com/x", "url": "https://github.com/x/a.zip"}, true)
	var body := InstallShare.report([priv, PUBLIC, asset, reg], "0.3.0")
	check_eq(body.installs, [{"addon": "hud", "source": "github:a/hud", "version": "1.0.0"}], "private and registry addons left out")
	var keys := body.keys()
	keys.sort()
	check_eq(keys, ["addonkit", "godot", "installs"], "nothing else")
	check_eq(InstallShare.report([priv, asset, reg], "0.3.0"), {}, "nothing public, no report")
	check_eq(InstallShare.report([PUBLIC], ""), {}, "unknown addonkit version, no report")


func test_asks_once_and_sends_nothing_before() -> void:
	var t := _world("share_ask")
	KitWorld.manifest(t.w, {"dialogue": "1.0.0"})
	check((await t.ctl.run("outdated")).ok, "outdated")
	check(not _n(t, "ShareBar").visible, "no question without an install")
	check((await t.ctl.run("install")).ok, "installed")
	check(_n(t, "ShareBar").visible, "asked after the first install")
	check_eq(t.sent, [], "nothing sent before the answer")
	check(not _n(t, "ShareCheck").button_pressed, "off by default")
	_n(t, "ShareYesButton").pressed.emit()
	check_eq(t.sent, [], "the install before the answer is not sent")
	check(not _n(t, "ShareBar").visible and _n(t, "ShareCheck").button_pressed, "answered")
	KitWorld.manifest(t.w, {"dialogue": "^1.0.0"})
	check((await t.ctl.run("update")).ok, "updated")
	check_eq(t.sent.size(), 1, "one report")
	if t.sent.size() == 1:
		check_eq(t.sent[0].installs, [{"addon": "dialogue", "source": KitWorld.SRC, "version": "1.1.0"}], "only what changed")
	check(_n(t, "Log").get_parsed_text().contains("Shared: dialogue 1.1.0"), "shown in the log")
	check((await t.ctl.run("install")).ok, "nothing to do")
	check((await t.ctl.run("remove", ["dialogue"])).ok, "removed")
	check_eq(t.sent.size(), 1, "no report when nothing is installed")
	_n(t, "ShareCheck").button_pressed = false
	check_eq(t.bridge.share, "no", "turned off in the footer")
	KitWorld.manifest(t.w, {"dialogue": "^1.0.0"})
	check((await t.ctl.run("install")).ok, "installed again")
	check_eq(t.sent.size(), 1, "off means off")
	t.dock.free()


func test_no_is_remembered() -> void:
	var t := _world("share_no")
	KitWorld.manifest(t.w, {"dialogue": "1.0.0"})
	await t.ctl.run("install")
	_n(t, "ShareNoButton").pressed.emit()
	check_eq(t.bridge.share, "no", "saved")
	KitWorld.manifest(t.w, {"dialogue": "^1.0.0"})
	await t.ctl.run("update")
	check(not _n(t, "ShareBar").visible, "not asked again")
	check_eq(t.sent, [], "nothing sent")
	t.dock.free()


func test_failed_run_sends_nothing() -> void:
	var t := _world("share_fail")
	t.bridge.share = "yes"
	KitWorld.manifest(t.w, {"dialogue": "^9.0.0"})
	check(not (await t.ctl.run("install")).ok, "fails")
	check_eq(t.sent, [], "nothing sent")
	t.dock.free()


func test_cli_and_core_never_share() -> void:
	for path in ["res://addons/addonkit/cli.gd", "res://addons/addonkit/core/addonkit.gd"]:
		var text := FileAccess.get_file_as_string(path)
		check(not text.contains("install_share") and not text.contains("telemetry"), path)
