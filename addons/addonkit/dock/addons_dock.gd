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

var _ctl
var _busy := false
## True when an error was logged since the last refresh or run started; the
## empty-state hint stays hidden then (the log explains the empty table).
var _had_error := false
var _remove_name := ""

var _toolbar_buttons: Array[Button] = []
var _row_buttons: Array[Button] = []
var _table: Tree
var _hint: Label
var _log: RichTextLabel
var _restart_bar: HBoxContainer
var _restart_label: Label
var _restart_button: Button
var _add_dialog: ConfirmationDialog
var _name_edit: LineEdit
var _source_edit: LineEdit
var _range_edit: LineEdit
var _adopt_check: CheckBox
var _remove_dialog: ConfirmationDialog
var _why_dialog: AcceptDialog
var _why_tree: Tree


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
	_busy = _ctl.busy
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
	var toolbar := HBoxContainer.new()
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

	_log = RichTextLabel.new()
	_log.name = "Log"
	_log.bbcode_enabled = false
	_log.scroll_following = true
	_log.selection_enabled = true
	_log.custom_minimum_size = Vector2(0, 100)
	add_child(_log)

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


func _build_add_dialog() -> void:
	_add_dialog = ConfirmationDialog.new()
	_add_dialog.name = "AddDialog"
	_add_dialog.title = "Add addon"
	_add_dialog.confirmed.connect(_on_add_confirmed)
	var grid := GridContainer.new()
	grid.columns = 2
	_add_dialog.add_child(grid)
	_name_edit = _edit(grid, "NameEdit", "Name", "my-addon")
	_source_edit = _edit(grid, "SourceEdit", "Source", "github:owner/repo")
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
	_table.clear()
	var top := _table.create_item()
	for row in rows:
		var item := _table.create_item(top)
		item.set_text(0, str(row.name))
		var by: PackedStringArray = row.get("requested_by", PackedStringArray())
		var range_text := str(row.get("range", ""))
		if range_text == "" and not by.is_empty():
			range_text = "via " + ", ".join(by)
		item.set_text(1, range_text)
		item.set_text(2, str(row.get("locked", "")))
		item.set_text(3, str(row.get("state", "")))
	_hint.visible = rows.is_empty() and not _had_error
	_update_buttons()


func _on_restart_suggested(names: PackedStringArray) -> void:
	_restart_label.text = RESTART_TEXT % ", ".join(names)
	_restart_bar.visible = true


# --- buttons ---------------------------------------------------------------------

func _refresh() -> void:
	if _ctl == null or _busy:
		return
	_had_error = false
	_ctl.refresh()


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
	if _restart_button != null:
		_restart_button.disabled = _busy


func _error_color() -> Color:
	if has_theme_color("error_color", "Editor"):
		return get_theme_color("error_color", "Editor")
	return Color.RED
