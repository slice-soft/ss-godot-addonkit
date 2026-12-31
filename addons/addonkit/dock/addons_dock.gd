@tool
extends VBoxContainer
## The "Addons" editor dock, built in code. All logic lives in the controller
## (dock/dock_controller.gd); this view only forwards button presses to it and
## shows what its signals report. Uses no editor singletons, so it also runs
## headless in tests.

const ROOT := "<root>"
const HINT := "No addons yet. Use Add to install one from GitHub."
const REMOVE_TEXT := "Remove %s? Its folder res://addons/%s and any dependencies nothing else needs will be deleted."
const RESTART_TEXT := "Restart the editor to load the new version of: %s"
const CHECK_SELF_TEXT := "Check updates"
const SELF_UPDATE_TEXT := "Update to %s"
const TOKEN_SET_TEXT := "Token: set"
const TOKEN_UNSET_TEXT := "Token: not set"
const TOKEN_HELP := "A GitHub token raises GitHub's limit from 60 to 5000 requests per hour. For that it needs no permissions: create a classic token with no scopes selected. To install from private repositories, use a token that can read them (fine-grained with Contents: read, or classic with the repo scope). It is stored in Editor Settings on this computer, never in the project."
const REGISTRY_HELP := "A credential is only sent to its own host. Leave it empty to remove the one saved for that host. They are stored in Editor Settings on this computer, never in the project."
const TOKEN_URL := "https://github.com/settings/tokens/new?description=addonkit&scopes="
const INCLUDE_RC_TEXT := "Include RCs"
const INCLUDE_RC_WARNING := "Release candidates are previews of the next addonkit version. They are tested less than stable releases and may break the dock. Include them in updates?"
const SHARE_TEXT := "Help addon authors? addonkit can share which public GitHub addons you install, with their version and the addonkit and Godot versions. Nothing about you, this project or private addons."
const SHARE_URL := "https://github.com/slice-soft/ss-godot-addonkit#sharing-installs"
const SELF_DIALOG_TEXT := "Update addonkit from %s to %s? Its folder res://addons/addonkit is replaced (addonkit.cfg and addonkit.lock are not touched); restart the editor afterwards."

var _ctl
var _busy := false
## True when an error was logged since the last refresh or run started; the
## empty-state hint stays hidden then (the log explains the empty table).
var _had_error := false
var _remove_name := ""
## The newer release the last check found; "" when there is none.
var _self_latest := ""

var _toolbar_buttons: Array[Button] = []
var _row_buttons: Array[Button] = []
var _table: Tree
var _hint: Label
var _log: RichTextLabel
var _restart_bar: HBoxContainer
var _restart_label: Label
var _restart_button: Button
var _restart_names := PackedStringArray()
var _add_dialog: ConfirmationDialog
var _name_edit: LineEdit
var _source_edit: LineEdit
var _range_edit: LineEdit
var _adopt_check: CheckBox
var _remove_dialog: ConfirmationDialog
var _why_dialog: AcceptDialog
var _why_tree: Tree
var _version_label: Label
var _check_self_button: Button
var _self_update_button: Button
var _self_update_dialog: ConfirmationDialog
var _token_button: Button
var _token_dialog: ConfirmationDialog
var _token_edit: LineEdit
var _registry_button: Button
var _registry_dialog: ConfirmationDialog
var _registry_host_edit: LineEdit
var _registry_token_edit: LineEdit
var _registry_hosts: Label
var _include_rc_check: CheckBox
var _include_rc_dialog: ConfirmationDialog
var _share_check: CheckBox
var _share_bar: HFlowContainer


func _init() -> void:
	name = "Addons"
	_build()


## Connects the controller's signals and loads the table.
func setup(controller) -> void:
	_ctl = controller
	_ctl.busy_changed.connect(_on_busy)
	_ctl.log_line.connect(_on_log)
	_ctl.rows_changed.connect(_on_rows)
	_ctl.restart_suggested.connect(_on_restart_suggested)
	_ctl.share_question.connect(_share_bar.show)
	_busy = _ctl.busy
	_show_version(_ctl.self_version())
	_show_token()
	_include_rc_check.set_pressed_no_signal(_ctl.include_rc())
	_share_check.set_pressed_no_signal(_ctl.shares_installs())
	_update_buttons()
	_refresh()


## Fills `tree` with one branch per why path ("<root> -> a -> b"), under a
## hidden root, sharing common prefixes. Lines that are not paths (notes such as
## "... (more paths omitted)") become single top items.
static func build_why_tree(tree: Tree, paths: PackedStringArray) -> void:
	tree.clear()
	tree.hide_root = true
	var top := tree.create_item()
	for p in paths:
		var parts := p.split(" -> ")
		var start := 1 if parts.size() > 1 and parts[0] == ROOT else 0
		var parent := top
		for i in range(start, parts.size()):
			var found: TreeItem = null
			for c in parent.get_children():
				if c.get_text(0) == parts[i]:
					found = c
					break
			if found == null:
				found = tree.create_item(parent)
				found.set_text(0, parts[i])
			parent = found


# --- building -----------------------------------------------------------------

func _build() -> void:
	var toolbar := HFlowContainer.new()
	toolbar.name = "Toolbar"
	add_child(toolbar)
	_toolbar_buttons = [
		_button(toolbar, "InstallButton", "Install", "Install the versions in addonkit.lock (resolving what is missing).", _on_install),
		_button(toolbar, "UpdateAllButton", "Update all", "Update every addon to the newest version its range allows.", _on_update_all),
		_button(toolbar, "OutdatedButton", "Outdated", "List addons with newer versions available.", _on_outdated),
		_button(toolbar, "AddButton", "Add", "Add an addon from GitHub.", _on_add),
		_button(toolbar, "RefreshButton", "Refresh", "Reload the table from addonkit.cfg and addonkit.lock.", _refresh),
	]

	_table = Tree.new()
	_table.name = "Table"
	_table.columns = 4
	_table.column_titles_visible = true
	_table.hide_root = true
	_table.select_mode = Tree.SELECT_ROW
	_table.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_table.custom_minimum_size = Vector2(0, 140)
	for i in 4:
		_table.set_column_title(i, ["Name", "Range", "Locked", "Status"][i])
		_table.set_column_expand(i, true)
		_table.set_column_custom_minimum_width(i, 40)
		_table.set_column_clip_content(i, true)
	_table.item_selected.connect(_update_buttons)
	_table.nothing_selected.connect(_on_nothing_selected)
	add_child(_table)

	_hint = Label.new()
	_hint.name = "EmptyHint"
	_hint.text = HINT
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint.visible = false
	add_child(_hint)

	var row_bar := HBoxContainer.new()
	row_bar.name = "RowBar"
	add_child(row_bar)
	_row_buttons = [
		_button(row_bar, "UpdateButton", "Update", "Update the selected addon.", _on_update),
		_button(row_bar, "RemoveButton", "Remove", "Remove the selected addon.", _on_remove),
		_button(row_bar, "WhyButton", "Why?", "Show why the selected addon is installed.", _on_why),
	]

	_restart_bar = HBoxContainer.new()
	_restart_bar.name = "RestartBar"
	_restart_bar.visible = false
	add_child(_restart_bar)
	_restart_label = Label.new()
	_restart_label.name = "RestartLabel"
	_restart_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_restart_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_restart_bar.add_child(_restart_label)
	_restart_button = _button(_restart_bar, "RestartButton", "Restart editor", "Save and restart the editor.", _on_restart)

	_build_share_question()

	_log = RichTextLabel.new()
	_log.name = "Log"
	_log.bbcode_enabled = false
	_log.scroll_following = true
	_log.selection_enabled = true
	_log.custom_minimum_size = Vector2(0, 100)
	add_child(_log)

	_build_self_update_bar()
	_build_add_dialog()
	_remove_dialog = ConfirmationDialog.new()
	_remove_dialog.name = "RemoveDialog"
	_remove_dialog.title = "Remove addon"
	_remove_dialog.confirmed.connect(_on_remove_confirmed)
	add_child(_remove_dialog)

	_why_dialog = AcceptDialog.new()
	_why_dialog.name = "WhyDialog"
	_why_tree = Tree.new()
	_why_tree.name = "WhyTree"
	_why_tree.hide_root = true
	_why_tree.custom_minimum_size = Vector2(320, 200)
	_why_dialog.add_child(_why_tree)
	add_child(_why_dialog)
	_update_buttons()


## Footer: the installed addonkit version and its self-update (no network call
## until the check button is pressed).
func _build_self_update_bar() -> void:
	var bar := HFlowContainer.new()
	bar.name = "SelfUpdateBar"
	add_child(bar)
	_version_label = Label.new()
	_version_label.name = "VersionLabel"
	bar.add_child(_version_label)
	_show_version("")
	_check_self_button = _button(bar, "CheckSelfButton", CHECK_SELF_TEXT, "Look for a newer addonkit release on GitHub.", _on_check_self)
	_self_update_button = _button(bar, "SelfUpdateButton", "", "Replace res://addons/addonkit with the newer release.", _on_self_update)
	_self_update_button.visible = false
	_self_update_dialog = ConfirmationDialog.new()
	_self_update_dialog.name = "SelfUpdateDialog"
	_self_update_dialog.title = "Update addonkit"
	_self_update_dialog.confirmed.connect(_on_self_update_confirmed)
	add_child(_self_update_dialog)
	_build_include_rc(bar)
	_build_token(bar)
	_build_registries(bar)
	_share_check = CheckBox.new()
	_share_check.name = "ShareCheck"
	_share_check.text = "Share installs"
	_share_check.tooltip_text = "Share which public GitHub addons you install, with their version and the addonkit and Godot versions. Nothing about you, this project or private addons."
	_share_check.toggled.connect(_on_share_chosen)
	bar.add_child(_share_check)


## The question about sharing installs. It blocks nothing and is shown until
## answered; closing the editor leaves sharing off.
func _build_share_question() -> void:
	_share_bar = HFlowContainer.new()
	_share_bar.name = "ShareBar"
	_share_bar.visible = false
	add_child(_share_bar)
	var label := Label.new()
	label.text = SHARE_TEXT
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.custom_minimum_size = Vector2(240, 0)
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_share_bar.add_child(label)
	_button(_share_bar, "ShareYesButton", "Share", "You can turn it off at any time in the footer.", _on_share_chosen.bind(true))
	_button(_share_bar, "ShareNoButton", "No, thanks", "addonkit does not ask again.", _on_share_chosen.bind(false))
	var link := LinkButton.new()
	link.text = "What is sent?"
	link.uri = SHARE_URL
	_share_bar.add_child(link)


## The footer's release-candidate opt-in. Turning it on asks first (with a
## warning); turning it off does not.
func _build_include_rc(bar: HFlowContainer) -> void:
	_include_rc_check = CheckBox.new()
	_include_rc_check.name = "IncludeRcCheck"
	_include_rc_check.text = INCLUDE_RC_TEXT
	_include_rc_check.tooltip_text = "Also offer addonkit release candidates (previews) when checking for updates."
	_include_rc_check.toggled.connect(_on_include_rc_toggled)
	bar.add_child(_include_rc_check)
	_include_rc_dialog = ConfirmationDialog.new()
	_include_rc_dialog.name = "IncludeRcDialog"
	_include_rc_dialog.title = "Include release candidates"
	_include_rc_dialog.dialog_text = INCLUDE_RC_WARNING
	_include_rc_dialog.dialog_autowrap = true
	_include_rc_dialog.confirmed.connect(_on_include_rc_confirmed)
	add_child(_include_rc_dialog)


## The footer's token button and its dialog (explanation, link to create a
## token, secret field). The value only goes to the controller, never the log.
func _build_token(bar: HFlowContainer) -> void:
	_token_button = _button(bar, "TokenButton", TOKEN_UNSET_TEXT, "Set the GitHub token addonkit uses for GitHub API calls.", _on_token)
	_token_dialog = ConfirmationDialog.new()
	_token_dialog.name = "TokenDialog"
	_token_dialog.title = "GitHub token"
	_token_dialog.ok_button_text = "Save"
	_token_dialog.confirmed.connect(_on_token_confirmed)
	var box := VBoxContainer.new()
	_token_dialog.add_child(box)
	var help := Label.new()
	help.text = TOKEN_HELP
	help.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	help.custom_minimum_size = Vector2(360, 0)
	box.add_child(help)
	var link := LinkButton.new()
	link.name = "TokenLink"
	link.text = "Create a token on GitHub"
	link.uri = TOKEN_URL
	box.add_child(link)
	_token_edit = LineEdit.new()
	_token_edit.name = "TokenEdit"
	_token_edit.secret = true
	_token_edit.placeholder_text = "ghp_\u2026 (leave empty to clear)"
	box.add_child(_token_edit)
	add_child(_token_dialog)


## The footer's registry credentials: one host at a time. Values are never shown.
func _build_registries(bar: HFlowContainer) -> void:
	_registry_button = _button(bar, "RegistryButton", "Registries", "Set the credentials of registries that need them.", _on_registries)
	_registry_dialog = ConfirmationDialog.new()
	_registry_dialog.name = "RegistryDialog"
	_registry_dialog.title = "Registry credentials"
	_registry_dialog.ok_button_text = "Save"
	_registry_dialog.confirmed.connect(_on_registry_confirmed)
	var box := VBoxContainer.new()
	_registry_dialog.add_child(box)
	var help := Label.new()
	help.text = REGISTRY_HELP
	help.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	help.custom_minimum_size = Vector2(360, 0)
	box.add_child(help)
	_registry_hosts = Label.new()
	_registry_hosts.name = "RegistryHosts"
	_registry_hosts.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(_registry_hosts)
	var grid := GridContainer.new()
	grid.columns = 2
	box.add_child(grid)
	_registry_host_edit = _edit(grid, "RegistryHostEdit", "Host", "example.com")
	_registry_token_edit = _edit(grid, "RegistryTokenEdit", "Credential", "token, or user:password")
	_registry_token_edit.secret = true
	add_child(_registry_dialog)


func _build_add_dialog() -> void:
	_add_dialog = ConfirmationDialog.new()
	_add_dialog.name = "AddDialog"
	_add_dialog.title = "Add addon"
	_add_dialog.confirmed.connect(_on_add_confirmed)
	var grid := GridContainer.new()
	grid.columns = 2
	_add_dialog.add_child(grid)
	_name_edit = _edit(grid, "NameEdit", "Name", "my-addon")
	_source_edit = _edit(grid, "SourceEdit", "Source", "github:owner/repo or registry:https://\u2026")
	_range_edit = _edit(grid, "RangeEdit", "Version range", "latest")
	grid.add_child(Control.new())
	_adopt_check = CheckBox.new()
	_adopt_check.name = "AdoptCheck"
	_adopt_check.text = "Adopt an existing res://addons/<name> folder"
	grid.add_child(_adopt_check)
	add_child(_add_dialog)


func _button(parent: Node, node_name: String, text: String, tip: String, on_press: Callable) -> Button:
	var b := Button.new()
	b.name = node_name
	b.text = text
	b.tooltip_text = tip
	b.pressed.connect(on_press)
	parent.add_child(b)
	return b


func _edit(grid: GridContainer, node_name: String, label: String, placeholder: String) -> LineEdit:
	var l := Label.new()
	l.text = label
	grid.add_child(l)
	var e := LineEdit.new()
	e.name = node_name
	e.placeholder_text = placeholder
	e.custom_minimum_size = Vector2(260, 0)
	e.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_child(e)
	return e


# --- controller signals ---------------------------------------------------------

func _on_busy(busy: bool) -> void:
	_busy = busy
	if busy:
		_had_error = false
	_update_buttons()


func _on_log(text: String, is_error: bool) -> void:
	if is_error:
		_had_error = true
		_hint.visible = false
		_log.push_color(_error_color())
		_log.add_text(text)
		_log.pop()
	else:
		_log.add_text(text)
	_log.newline()


func _on_rows(rows: Array) -> void:
	var selected := _selected_name()
	_table.clear()
	var top := _table.create_item()
	var reselect: TreeItem = null
	for row in rows:
		var item := _table.create_item(top)
		item.set_text(0, str(row.name))
		if selected != "" and str(row.name) == selected:
			reselect = item
		var by: PackedStringArray = row.get("requested_by", PackedStringArray())
		var range_text := str(row.get("range", ""))
		if range_text == "" and not by.is_empty():
			range_text = "via " + ", ".join(by)
		item.set_text(1, range_text)
		item.set_text(2, str(row.get("locked", "")))
		item.set_text(3, str(row.get("state", "")))
	# A refresh keeps the selected addon selected while it is still listed.
	if reselect != null:
		reselect.select(0)
	_hint.visible = rows.is_empty() and not _had_error
	_update_buttons()


## Merges the names into the ones already shown while the bar is visible (a
## restart is still pending for all of them), sorted and without duplicates.
func _on_restart_suggested(names: PackedStringArray) -> void:
	var all := {}
	if _restart_bar.visible:
		for n in _restart_names:
			all[n] = true
	for n in names:
		all[n] = true
	var sorted := PackedStringArray(all.keys())
	sorted.sort()
	_restart_names = sorted
	_restart_label.text = RESTART_TEXT % ", ".join(sorted)
	_restart_bar.visible = true


# --- buttons ---------------------------------------------------------------------

func _refresh() -> void:
	if _ctl == null or _busy:
		return
	_had_error = false
	_ctl.refresh()


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_IN:
		_refresh_on_focus()


## Follows changes made outside the dock (the CLI in a terminal, a hand-edited
## addonkit.cfg, a git pull) when the editor window gets focus back. status()
## is offline and writes nothing; skipped while a command runs.
func _refresh_on_focus() -> void:
	if _ctl == null or _busy or not is_inside_tree():
		return
	_ctl.refresh(true)


func _on_install() -> void:
	_run("install", [false])


func _on_update_all() -> void:
	_run("update", [])


func _on_outdated() -> void:
	_run("outdated", [])


func _on_add() -> void:
	if _busy:
		return
	_name_edit.text = ""
	_source_edit.text = ""
	_range_edit.text = ""
	_adopt_check.button_pressed = false
	_add_dialog.popup_centered()


func _on_add_confirmed() -> void:
	_run("add", [_name_edit.text.strip_edges(), _source_edit.text.strip_edges(),
		_range_edit.text.strip_edges(), _adopt_check.button_pressed])


func _on_update() -> void:
	var n := _selected_name()
	if n != "":
		_run("update", [n])


func _on_remove() -> void:
	var n := _selected_name()
	if n == "" or _busy:
		return
	_remove_name = n
	_remove_dialog.dialog_text = REMOVE_TEXT % [n, n]
	_remove_dialog.popup_centered()


func _on_remove_confirmed() -> void:
	if _remove_name != "":
		_run("remove", [_remove_name])


func _on_why() -> void:
	var n := _selected_name()
	if n == "" or _ctl == null or _busy:
		return
	var r: Dictionary = await _ctl.run("why", [n])
	if not r.get("ok", false) or not is_inside_tree():
		return
	build_why_tree(_why_tree, PackedStringArray(r.get("messages", PackedStringArray())))
	_why_dialog.title = "Why is %s installed?" % n
	_why_dialog.popup_centered()


func _on_restart() -> void:
	if _ctl != null and not _busy:
		_ctl.restart_editor()


func _on_check_self() -> void:
	if _ctl == null or _busy:
		return
	var r: Dictionary = await _ctl.check_self_update()
	if not is_inside_tree() or r.get("error", "") == "busy":
		return
	_self_latest = str(r.latest) if r.get("ok", false) and r.get("newer", false) else ""
	_self_update_button.text = SELF_UPDATE_TEXT % _self_latest
	_self_update_button.visible = _self_latest != ""


func _on_self_update() -> void:
	if _ctl == null or _busy or _self_latest == "":
		return
	var cur: String = _ctl.self_version()
	_self_update_dialog.dialog_text = SELF_DIALOG_TEXT % [cur if cur != "" else "an unknown version", _self_latest]
	_self_update_dialog.popup_centered()


func _on_self_update_confirmed() -> void:
	if _ctl == null or _busy or _self_latest == "":
		return
	var r: Dictionary = await _ctl.apply_self_update(_self_latest)
	if not r.get("ok", false) or not is_inside_tree():
		return
	_self_latest = ""
	_self_update_button.visible = false
	_show_version(_ctl.self_version())


## Turning on stays unchecked until the dialog is confirmed (cancel or close
## leaves it off); turning off applies at once.
func _on_include_rc_toggled(on: bool) -> void:
	if _ctl == null or _busy:
		_include_rc_check.set_pressed_no_signal(not on)
		return
	if on:
		_include_rc_check.set_pressed_no_signal(false)
		_include_rc_dialog.popup_centered(Vector2i(420, 0))
	else:
		_ctl.set_include_rc(false)


func _on_include_rc_confirmed() -> void:
	if _ctl == null:
		return
	_ctl.set_include_rc(true)
	_include_rc_check.set_pressed_no_signal(true)


func _on_token() -> void:
	if _ctl == null or _busy:
		return
	_token_edit.text = ""
	_token_dialog.popup_centered()
	_token_edit.grab_focus()


func _on_token_confirmed() -> void:
	if _ctl == null:
		return
	_ctl.set_token(_token_edit.text)
	_token_edit.text = ""
	_show_token()


func _on_share_chosen(on: bool) -> void:
	_share_bar.hide()
	_share_check.set_pressed_no_signal(on)
	if _ctl != null:
		_ctl.set_share_installs(on)


func _on_registries() -> void:
	if _ctl == null or _busy:
		return
	var hosts: PackedStringArray = _ctl.registry_hosts()
	_registry_hosts.text = "Saved: " + (", ".join(hosts) if not hosts.is_empty() else "none")
	_registry_host_edit.text = ""
	_registry_token_edit.text = ""
	_registry_dialog.popup_centered()
	_registry_host_edit.grab_focus()


func _on_registry_confirmed() -> void:
	if _ctl == null:
		return
	_ctl.set_registry_token(_registry_host_edit.text, _registry_token_edit.text)
	_registry_token_edit.text = ""


func _on_nothing_selected() -> void:
	_table.deselect_all()
	_update_buttons()


# --- helpers -----------------------------------------------------------------------

## Starts a command; the controller refuses it while another one runs.
func _run(cmd: String, args: Array) -> void:
	if _ctl == null or _busy:
		return
	_ctl.run(cmd, args)


func _selected_name() -> String:
	var item := _table.get_selected()
	return item.get_text(0) if item != null else ""


func _update_buttons() -> void:
	var none := _table == null or _table.get_selected() == null
	for b in _toolbar_buttons:
		b.disabled = _busy
	for b in _row_buttons:
		b.disabled = _busy or none
	for b in [_restart_button, _check_self_button, _self_update_button, _token_button, _registry_button, _include_rc_check]:
		if b != null:
			b.disabled = _busy


func _show_token() -> void:
	_token_button.text = TOKEN_SET_TEXT if _ctl != null and _ctl.has_token() else TOKEN_UNSET_TEXT


func _show_version(v: String) -> void:
	_version_label.text = "addonkit " + (v if v != "" else "(version unknown)")


func _error_color() -> Color:
	if has_theme_color("error_color", "Editor"):
		return get_theme_color("error_color", "Editor")
	return Color.RED
