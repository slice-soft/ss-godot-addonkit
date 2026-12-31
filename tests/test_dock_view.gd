extends "res://tests/suite.gd"
## The Addons dock view, driven headless by pressing its buttons and emitting
## its dialogs' confirmed signals. Controller over the shared fake GitHub world
## with a fake editor bridge. Never loads plugin.gd or dock/editor_bridge.gd.

const AddonsDock = preload("res://addons/addonkit/dock/addons_dock.gd")
const DockController = preload("res://addons/addonkit/dock/dock_controller.gd")
const KitWorld = preload("res://tests/kit_world.gd")
const FakeBridge = preload("res://tests/fake_bridge.gd")
const SelfWorld = preload("res://tests/self_world.gd")
const ConfigIO = preload("res://addons/addonkit/core/config_io.gd")

const SRC := KitWorld.SRC
const HINT := "No addons yet. Use Add to install one from GitHub."
const ACTIONS := ["InstallButton", "UpdateAllButton", "OutdatedButton", "AddButton", "RefreshButton",
	"UpdateButton", "RemoveButton", "WhyButton", "RestartButton", "CheckSelfButton", "SelfUpdateButton", "TokenButton", "IncludeRcCheck"]


## {w, bridge, ctl}; the dock is not built yet (see _dock).
func _world(id: String) -> Dictionary:
	var w := KitWorld.world(self, id)
	var bridge := FakeBridge.new()
	var ctl = DockController.new(bridge, func(_token: String): return KitWorld.make_kit(w))
	return {"w": w, "bridge": bridge, "ctl": ctl}


## Builds the dock under the SceneTree root and sets it up on t.ctl.
func _dock(t: Dictionary) -> Control:
	var dock: Control = AddonsDock.new()
	root.add_child(dock)
	dock.setup(t.ctl)
	await process_frame
	t["dock"] = dock
	return dock


func _n(dock: Node, name: String) -> Node:
	return dock.find_child(name, true, false)


func _wait(t: Dictionary) -> void:
	while t.ctl.busy:
		await t.ctl.busy_changed


func _rows(dock: Node) -> Array:
	var out: Array = []
	var tree: Tree = _n(dock, "Table")
	var top := tree.get_root()
	if top == null:
		return out
	for item in top.get_children():
		out.append([item.get_text(0), item.get_text(1), item.get_text(2), item.get_text(3)])
	return out


func _select(dock: Node, name: String) -> void:
	var tree: Tree = _n(dock, "Table")
	for item in tree.get_root().get_children():
		if item.get_text(0) == name:
			item.select(0)
			return
	check(false, "row %s to select" % name)


func _installed(id: String) -> Dictionary:
	var t := _world(id)
	KitWorld.manifest(t.w, {"dialogue": "^1.0.0"})
	var r: Dictionary = await t.ctl.run("install")
	check(r.ok, "setup install ok " + str(r.get("error", "")))
	return t


func test_table_rows_after_install() -> void:
	var t: Dictionary = await _installed("dv_rows")
	var dock: Control = await _dock(t)
	check_eq(dock.name, StringName("Addons"), "dock title")
	var tree: Tree = _n(dock, "Table")
	check(tree is Tree, "Table is a Tree")
	check_eq(tree.columns, 4, "4 columns")
	var titles := []
	for i in 4:
		titles.append(tree.get_column_title(i))
	check_eq(titles, ["Name", "Range", "Locked", "Status"], "column titles")
	check_eq(_rows(dock), [["dialogue", "^1.0.0", "1.0.0", "installed"],
		["event-bus", "via dialogue", "0.1.0", "installed"]], "row texts")
	check_eq(_n(dock, "EmptyHint").visible, false, "no hint with rows")
	dock.free()


func test_focus_in_refreshes_table() -> void:
	var t := _world("dv_focus")
	var dock: Control = await _dock(t)
	check_eq(_rows(dock), [], "empty at first")
	# Changed outside the dock, as the CLI would.
	KitWorld.manifest(t.w, {"dialogue": "^1.0.0"})
	check_eq(_rows(dock), [], "nothing until the editor gets focus")
	dock.notification(NOTIFICATION_APPLICATION_FOCUS_IN)
	check_eq(_rows(dock), [["dialogue", "^1.0.0", "", "needs install"]], "refreshed on focus")
	dock.free()


func test_focus_in_skipped_while_busy() -> void:
	var t := _world("dv_focus_busy")
	var dock: Control = await _dock(t)
	KitWorld.manifest(t.w, {"dialogue": "^1.0.0"})
	dock._busy = true
	dock.notification(NOTIFICATION_APPLICATION_FOCUS_IN)
	check_eq(_rows(dock), [], "no refresh while a command runs")
	dock._busy = false
	dock.free()


func test_refresh_keeps_selection() -> void:
	var t: Dictionary = await _installed("dv_keep_sel")
	var dock: Control = await _dock(t)
	_select(dock, "event-bus")
	dock.notification(NOTIFICATION_APPLICATION_FOCUS_IN)
	var sel: TreeItem = (_n(dock, "Table") as Tree).get_selected()
	check(sel != null and sel.get_text(0) == "event-bus", "selection kept after a refresh")
	check_eq(_n(dock, "RemoveButton").disabled, false, "row buttons still enabled")
	dock.free()


func test_narrow_dock_wraps_controls() -> void:
	var t := _world("dv_narrow")
	var dock: Control = await _dock(t)
	var tree: Tree = _n(dock, "Table")
	dock._on_rows([{"name": "a-very-long-addon-name-that-should-be-clipped",
		"range": "a-very-long-version-range", "locked": "1.2.3", "state": "installed"}])
	_n(dock, "SelfUpdateButton").text = "Update to 0.2.0"
	_n(dock, "SelfUpdateButton").visible = true
	t.ctl.restart_suggested.emit(PackedStringArray(["dialogue", "event-bus"]))
	dock.size = Vector2(280, 800)
	await process_frame
	await process_frame
	check(dock.get_combined_minimum_size().x <= 280, "dock minimum width fits 280 px")
	check(dock.size.x <= 280, "dock can be resized to 280 px")
	for bar_name in ["Toolbar", "SelfUpdateBar"]:
		var bar: Control = _n(dock, bar_name)
		check(bar is HFlowContainer, bar_name + " wraps controls")
		var first_y: float = bar.get_child(0).position.y
		var wrapped := false
		for child in bar.get_children():
			if child is Control and child.visible:
				check(child.position.x + child.size.x <= bar.size.x + 0.1, child.name + " fits in " + bar_name)
				wrapped = wrapped or child.position.y > first_y
		check(wrapped, bar_name + " uses multiple rows at 280 px")
	for i in 4:
		check(tree.is_column_clipping_content(i), "column %d clips long content" % i)
	dock.free()


func test_empty_project_shows_hint() -> void:
	var t := _world("dv_empty")
	var dock: Control = await _dock(t)
	var hint: Label = _n(dock, "EmptyHint")
	check(hint is Label, "EmptyHint is a Label")
	check_eq(hint.text, HINT, "hint text")
	check_eq(hint.visible, true, "hint visible")
	check_eq(_rows(dock), [], "no rows")
	check(not FileAccess.file_exists(t.w.root + "/addonkit.cfg"), "nothing written")
	dock.free()


func test_buttons_disabled_while_busy() -> void:
	var t: Dictionary = await _installed("dv_busy")
	var dock: Control = await _dock(t)
	for n in ["UpdateButton", "RemoveButton", "WhyButton"]:
		check_eq(_n(dock, n).disabled, true, n + " disabled before a selection")
	_select(dock, "dialogue")
	for n in ["UpdateButton", "RemoveButton", "WhyButton"]:
		check_eq(_n(dock, n).disabled, false, n + " enabled after selecting")
	_n(dock, "InstallButton").pressed.emit()
	check_eq(t.ctl.busy, true, "install running")
	for n in ACTIONS:
		check_eq(_n(dock, n).disabled, true, n + " disabled while busy")
	# A second click while busy is ignored (the button is disabled and the
	# controller refuses re-entry).
	_n(dock, "InstallButton").pressed.emit()
	await _wait(t)
	for n in ["InstallButton", "UpdateAllButton", "OutdatedButton", "AddButton", "RefreshButton"]:
		check_eq(_n(dock, n).disabled, false, n + " enabled after")
	dock.free()


func test_add_dialog_runs_add() -> void:
	var t := _world("dv_add")
	var dock: Control = await _dock(t)
	_n(dock, "AddButton").pressed.emit()
	var dlg: ConfirmationDialog = _n(dock, "AddDialog")
	check(dlg is ConfirmationDialog, "AddDialog is a ConfirmationDialog")
	check_eq(_n(dock, "SourceEdit").placeholder_text, "github:owner/repo or registry:https://\u2026", "source placeholder")
	check_eq(_n(dock, "RangeEdit").placeholder_text, "latest", "range placeholder")
	check(_n(dock, "AdoptCheck") is CheckBox, "AdoptCheck is a CheckBox")
	_n(dock, "NameEdit").text = "dialogue"
	_n(dock, "SourceEdit").text = SRC
	_n(dock, "RangeEdit").text = ""
	dlg.confirmed.emit()
	await _wait(t)
	var names := []
	for r in _rows(dock):
		names.append(r[0])
	check_eq(names, ["dialogue", "event-bus"], "table has dialogue")
	check_eq(_rows(dock)[0][1], "^1.1.0", "empty range = latest")
	check_eq(t.bridge.sets(), [["dialogue", true], ["event-bus", true]], "plugins enabled through the bridge")
	dock.free()


func test_remove_needs_confirmation() -> void:
	var t: Dictionary = await _installed("dv_rm")
	var dock: Control = await _dock(t)
	_select(dock, "dialogue")
	_n(dock, "RemoveButton").pressed.emit()
	await process_frame
	var dlg: ConfirmationDialog = _n(dock, "RemoveDialog")
	check(dlg is ConfirmationDialog, "RemoveDialog is a ConfirmationDialog")
	check_eq(dlg.dialog_text, "Remove dialogue? Its folder res://addons/dialogue and any dependencies nothing else needs will be deleted.", "remove text")
	check_eq(t.ctl.busy, false, "nothing running yet")
	check_eq(KitWorld.installed(t.w, "dialogue"), "1.0.0", "still installed before confirming")
	dlg.confirmed.emit()
	await _wait(t)
	check_eq(KitWorld.installed(t.w, "dialogue"), "<none>", "removed after confirming")
	check_eq(_rows(dock), [], "table empty")
	check_eq(_n(dock, "RemoveButton").disabled, true, "no selection after the refresh")
	dock.free()


func test_build_why_tree() -> void:
	var tree := Tree.new()
	AddonsDock.build_why_tree(tree, PackedStringArray(["<root> -> a -> c", "<root> -> b -> c"]))
	check_eq(tree.hide_root, true, "root hidden")
	var top: Array = tree.get_root().get_children()
	check_eq(top.size(), 2, "two top items")
	check_eq([top[0].get_text(0), top[1].get_text(0)], ["a", "b"], "top items a and b")
	for item in top:
		var kids: Array = item.get_children()
		check_eq(kids.size(), 1, item.get_text(0) + " has one child")
		check_eq(kids[0].get_text(0), "c", item.get_text(0) + " -> c")
	# Common prefixes are shared.
	AddonsDock.build_why_tree(tree, PackedStringArray(["<root> -> a -> b -> d", "<root> -> a -> c -> d"]))
	top = tree.get_root().get_children()
	check_eq(top.size(), 1, "rebuilt: one top item")
	check_eq(top[0].get_child_count(), 2, "a has b and c")
	tree.free()


func test_why_button_fills_why_tree() -> void:
	var t: Dictionary = await _installed("dv_why")
	var dock: Control = await _dock(t)
	_select(dock, "event-bus")
	_n(dock, "WhyButton").pressed.emit()
	await _wait(t)
	var dlg = _n(dock, "WhyDialog")
	check(dlg is AcceptDialog, "WhyDialog is an AcceptDialog")
	var tree: Tree = _n(dock, "WhyTree")
	var top: Array = tree.get_root().get_children()
	check_eq(top.size(), 1, "one top item")
	check_eq(top[0].get_text(0), "dialogue", "dialogue at the top")
	check_eq(top[0].get_child(0).get_text(0), "event-bus", "event-bus under it")
	dock.free()


func test_table_omits_addonkit() -> void:
	var t: Dictionary = await _installed("dv_self")
	var path: String = t.w.root + "/addonkit.lock"
	var entries: Dictionary = ConfigIO.read_lock(path).entries
	entries["addonkit"] = entries["event-bus"].duplicate()
	ConfigIO.write_lock(path, entries)
	var dock: Control = await _dock(t)
	var names := []
	for r in _rows(dock):
		names.append(r[0])
	check_eq(names, ["dialogue", "event-bus"], "addonkit omitted")
	dock.free()


func test_restart_bar_shows_on_signal() -> void:
	var t := _world("dv_restart")
	var dock: Control = await _dock(t)
	var bar: HBoxContainer = _n(dock, "RestartBar")
	check(bar is HBoxContainer, "RestartBar is an HBoxContainer")
	check_eq(bar.visible, false, "hidden at first")
	t.ctl.restart_suggested.emit(PackedStringArray(["dialogue", "event-bus"]))
	check_eq(bar.visible, true, "shown on restart_suggested")
	var found := false
	for c in bar.get_children():
		if c is Label and c.text == "Restart the editor to load the new version of: dialogue, event-bus":
			found = true
	check(found, "restart label text")
	check_eq(t.bridge.restarts, 0, "never restarts on its own")
	_n(dock, "RestartButton").pressed.emit()
	check_eq(t.bridge.restarts, 1, "RestartButton restarts through the bridge")
	dock.free()


func test_restart_bar_merges_names() -> void:
	var t := _world("dv_restart_merge")
	var dock: Control = await _dock(t)
	t.ctl.restart_suggested.emit(PackedStringArray(["event-bus"]))
	t.ctl.restart_suggested.emit(PackedStringArray(["addonkit", "event-bus"]))
	t.ctl.restart_suggested.emit(PackedStringArray(["dialogue"]))
	check_eq(_n(dock, "RestartLabel").text,
		"Restart the editor to load the new version of: addonkit, dialogue, event-bus",
		"every name since the bar appeared, sorted, once each")
	dock.free()


func test_error_goes_to_log() -> void:
	var t := _world("dv_err")
	KitWorld.manifest(t.w, {"dialogue": "^1.0.0"})
	var lf := FileAccess.open(t.w.root + "/addonkit.lock", FileAccess.WRITE)
	lf.store_string("[dialogue]\nversion=\"1.0.0\"\n")
	lf.close()
	var dock: Control = await _dock(t)
	var log: RichTextLabel = _n(dock, "Log")
	check(log is RichTextLabel, "Log is a RichTextLabel")
	check(log.get_parsed_text().contains("addonkit.lock"), "error in the log: " + log.get_parsed_text())
	check_eq(_rows(dock), [], "table empty")
	check_eq(_n(dock, "EmptyHint").visible, false, "no hint when there is an error")
	dock.free()


func test_messages_go_to_log() -> void:
	var t: Dictionary = await _installed("dv_msg")
	var dock: Control = await _dock(t)
	_n(dock, "OutdatedButton").pressed.emit()
	await _wait(t)
	check(_n(dock, "Log").get_parsed_text().contains("dialogue 1.0.0 -> 1.1.0"), "outdated line logged")
	dock.free()


func test_self_update_button_flow() -> void:
	var sw := SelfWorld.world(self, "dv_selfup")
	var bridge := FakeBridge.new()
	var ctl = DockController.new(bridge, func(_token: String): return KitWorld.make_kit(KitWorld.world(self, "dv_selfup_kit")),
		func(_token: String): return SelfWorld.make(sw, sw.f))
	var t := {"ctl": ctl, "bridge": bridge}
	var dock: Control = await _dock(t)
	var bar: HFlowContainer = _n(dock, "SelfUpdateBar")
	check(bar is HFlowContainer, "SelfUpdateBar is an HFlowContainer")
	check_eq(_n(dock, "VersionLabel").text, "addonkit 0.1.0", "version label")
	var check_btn: Button = _n(dock, "CheckSelfButton")
	check_eq(check_btn.text, "Check updates", "check button text")
	var up: Button = _n(dock, "SelfUpdateButton")
	check_eq(up.visible, false, "update button hidden at first")
	check_eq(sw.f.calls, [] as Array[String], "no network call on startup")
	check_btn.pressed.emit()
	await _wait(t)
	check_eq(up.visible, true, "update button shown when a newer release exists")
	check_eq(up.text, "Update to 0.2.0", "update button text")
	check(_n(dock, "Log").get_parsed_text().contains("addonkit 0.2.0 is available"), "check logged")
	up.pressed.emit()
	await process_frame
	var dlg: ConfirmationDialog = _n(dock, "SelfUpdateDialog")
	check(dlg is ConfirmationDialog, "SelfUpdateDialog is a ConfirmationDialog")
	check(dlg.dialog_text.contains("0.2.0"), "dialog names the version: " + dlg.dialog_text)
	check_eq(SelfWorld.SelfUpdate.installed_version(sw.addons), "0.1.0", "nothing applied before confirming")
	dlg.confirmed.emit()
	await _wait(t)
	# The view's handler resumes after the controller returns (one frame on).
	await process_frame
	check_eq(SelfWorld.SelfUpdate.installed_version(sw.addons), "0.2.0", "applied after confirming")
	check_eq(_n(dock, "RestartBar").visible, true, "restart bar shown")
	check(_n(dock, "RestartLabel").text.ends_with(": addonkit"), "restart bar names addonkit: " + _n(dock, "RestartLabel").text)
	check_eq(up.visible, false, "update button hidden again")
	check_eq(_n(dock, "VersionLabel").text, "addonkit 0.2.0", "version label updated")
	check_eq(bridge.restarts, 0, "never restarts on its own")
	dock.free()


func test_self_update_up_to_date_hides_button() -> void:
	var sw := SelfWorld.world(self, "dv_selfsame")
	SelfWorld._write(sw.addons + "/addonkit/plugin.cfg", SelfWorld.plugin_cfg("0.2.0"))
	var bridge := FakeBridge.new()
	var ctl = DockController.new(bridge, func(_token: String): return KitWorld.make_kit(KitWorld.world(self, "dv_selfsame_kit")),
		func(_token: String): return SelfWorld.make(sw, sw.f))
	var t := {"ctl": ctl, "bridge": bridge}
	var dock: Control = await _dock(t)
	_n(dock, "CheckSelfButton").pressed.emit()
	await _wait(t)
	check_eq(_n(dock, "SelfUpdateButton").visible, false, "no button when up to date")
	check(_n(dock, "Log").get_parsed_text().contains("up to date"), "up to date logged")
	dock.free()


func test_token_button_and_dialog() -> void:
	var t := _world("dv_token")
	t.ctl.env_token = func() -> String: return ""
	var dock: Control = await _dock(t)
	var btn: Button = _n(dock, "TokenButton")
	check(btn is Button, "TokenButton is a Button")
	check_eq(btn.get_parent().name, StringName("SelfUpdateBar"), "TokenButton sits in the footer")
	check_eq(btn.text, "Token: not set", "not set at first")
	var dlg: ConfirmationDialog = _n(dock, "TokenDialog")
	check(dlg is ConfirmationDialog, "TokenDialog is a ConfirmationDialog")
	check_eq(dlg.ok_button_text, "Save", "OK says Save")
	var link: LinkButton = _n(dock, "TokenLink")
	check(link is LinkButton, "TokenLink is a LinkButton")
	check_eq(link.text, "Create a token on GitHub", "link text")
	check_eq(link.uri, "https://github.com/settings/tokens/new?description=addonkit&scopes=", "link uri")
	var edit: LineEdit = _n(dock, "TokenEdit")
	check(edit is LineEdit, "TokenEdit is a LineEdit")
	check_eq(edit.secret, true, "TokenEdit is secret")
	check_eq(edit.placeholder_text, "ghp_\u2026 (leave empty to clear)", "placeholder")
	var found := false
	for l in dlg.find_children("*", "Label", true, false):
		if (l as Label).text == "A GitHub token raises GitHub's limit from 60 to 5000 requests per hour. For that it needs no permissions: create a classic token with no scopes selected. To install from private repositories, use a token that can read them (fine-grained with Contents: read, or classic with the repo scope). It is stored in Editor Settings on this computer, never in the project.":
			found = true
			check((l as Label).autowrap_mode != TextServer.AUTOWRAP_OFF, "explanation wraps")
	check(found, "explanation label")
	edit.text = "leftover"
	btn.pressed.emit()
	await process_frame
	check_eq(edit.text, "", "opening empties TokenEdit")
	edit.text = "  ghp_abc  "
	dlg.confirmed.emit()
	check_eq(t.bridge.token, "ghp_abc", "confirm saves through the bridge")
	check_eq(btn.text, "Token: set", "button shows set")
	check(not _n(dock, "Log").get_parsed_text().contains("ghp_abc"), "token never logged")
	btn.pressed.emit()
	await process_frame
	check_eq(edit.text, "", "reopening empties TokenEdit")
	dlg.confirmed.emit()
	check_eq(t.bridge.token, "", "empty confirm clears")
	check_eq(btn.text, "Token: not set", "button shows not set")
	dlg.hide()
	dock.free()


func test_token_button_set_at_start() -> void:
	var t := _world("dv_token_set")
	t.ctl.env_token = func() -> String: return ""
	t.bridge.token = "tok"
	var dock: Control = await _dock(t)
	check_eq(_n(dock, "TokenButton").text, "Token: set", "set from the start")
	dock.free()


func test_include_rc_check_and_dialog() -> void:
	var t := _world("dv_rc")
	var dock: Control = await _dock(t)
	var box: CheckBox = _n(dock, "IncludeRcCheck")
	check(box is CheckBox, "IncludeRcCheck is a CheckBox")
	check_eq(box.get_parent().name, StringName("SelfUpdateBar"), "IncludeRcCheck sits in the footer")
	check_eq(box.text, "Include RCs", "text")
	check_eq(box.button_pressed, false, "off by default")
	var dlg: ConfirmationDialog = _n(dock, "IncludeRcDialog")
	check(dlg is ConfirmationDialog, "IncludeRcDialog is a ConfirmationDialog")
	# Turning it on asks first; cancel leaves it off.
	box.button_pressed = true
	await process_frame
	check_eq(dlg.visible, true, "turning on opens the dialog")
	check_eq(dlg.dialog_text, "Release candidates are previews of the next addonkit version. They are tested less than stable releases and may break the dock. Include them in updates?", "warning text")
	check_eq(t.bridge.include_rc, false, "not on before confirming")
	dlg.canceled.emit()
	dlg.hide()
	check_eq(box.button_pressed, false, "cancel: unchecked")
	check_eq(t.bridge.include_rc, false, "cancel: still off")
	# Confirm turns it on.
	box.button_pressed = true
	await process_frame
	check_eq(dlg.visible, true, "dialog again")
	dlg.confirmed.emit()
	dlg.hide()
	check_eq(box.button_pressed, true, "confirm: checked")
	check_eq(t.bridge.include_rc, true, "confirm: on")
	check(_n(dock, "Log").get_parsed_text().contains("Release candidates included in addonkit updates."), "on logged")
	# Turning it off needs no confirmation.
	box.button_pressed = false
	await process_frame
	check_eq(dlg.visible, false, "no dialog when turning off")
	check_eq(t.bridge.include_rc, false, "off at once")
	check(_n(dock, "Log").get_parsed_text().contains("Only stable addonkit releases are offered."), "off logged")
	dock.free()


func test_include_rc_check_reflects_setting() -> void:
	var t := _world("dv_rc_set")
	t.bridge.include_rc = true
	var dock: Control = await _dock(t)
	var box: CheckBox = _n(dock, "IncludeRcCheck")
	check_eq(box.button_pressed, true, "checked from the start")
	check_eq(_n(dock, "IncludeRcDialog").visible, false, "no dialog for the stored state")
	check_eq(t.bridge.calls.filter(func(c): return c[0] == "set_include_rc"), [], "showing the state writes nothing")
	dock.free()


func test_registry_dialog() -> void:
	var t := _world("dv_registry")
	var dock: Control = await _dock(t)
	var btn: Button = _n(dock, "RegistryButton")
	var dlg: ConfirmationDialog = _n(dock, "RegistryDialog")
	var host: LineEdit = _n(dock, "RegistryHostEdit")
	var value: LineEdit = _n(dock, "RegistryTokenEdit")
	check_eq(value.secret, true, "credential is secret")
	btn.pressed.emit()
	await process_frame
	check_eq(_n(dock, "RegistryHosts").text, "Saved: none", "none at first")
	host.text = " https://Empresa.jfrog.io/artifactory/godot "
	value.text = " me:s3cret "
	dlg.confirmed.emit()
	check_eq(t.bridge.registry_tokens, "empresa.jfrog.io=me:s3cret", "saved by host")
	check_eq(value.text, "", "field emptied")
	host.text = "h.io:8443"
	value.text = "tok"
	dlg.confirmed.emit()
	btn.pressed.emit()
	await process_frame
	check_eq(_n(dock, "RegistryHosts").text, "Saved: empresa.jfrog.io, h.io:8443", "hosts listed, not values")
	host.text = "not a host"
	value.text = "zzz"
	dlg.confirmed.emit()
	host.text = "h.io:8443"
	value.text = ""
	dlg.confirmed.emit()
	check_eq(t.bridge.registry_tokens, "empresa.jfrog.io=me:s3cret", "bad host ignored, empty removes one")
	check_eq(t.bridge.token, "", "the GitHub token is not touched")
	var log_text: String = _n(dock, "Log").get_parsed_text()
	check(not log_text.contains("s3cret") and not log_text.contains("zzz"), "credentials never logged")
	dlg.hide()
	dock.free()
