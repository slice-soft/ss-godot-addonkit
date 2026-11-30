extends RefCounted
## UI-free logic of the editor dock: runs one core command at a time on a fresh
## facade and does the editor follow-up through an injected bridge.
##
## Bridge contract (duck-typed; dock/editor_bridge.gd in the editor, a fake in
## tests): get_token() -> String, scan() (awaitable), is_plugin_enabled(name),
## set_plugin_enabled(name, on), restart_editor().
##
## The kit runs with manage_plugins = false: plugins are enabled and disabled
## only through the bridge, from the result's enable list and the before_remove
## hook (which disables each enabled plugin before its folder is deleted).

signal busy_changed(busy: bool)
signal log_line(text: String, is_error: bool)
signal rows_changed(rows: Array)
signal restart_suggested(names: PackedStringArray)

const SELF_NAME := "addonkit"
const SELF_ERROR := "addonkit cannot manage itself from the dock; update it from the Asset Store or with the CLI."
const DISABLED_WARNING := "Some plugins may have been disabled; check Project Settings > Plugins."
const LISTED_ERROR := "addonkit is listed in addonkit.cfg or addonkit.lock; remove that entry by hand. addonkit updates itself from the dock footer, not through the lock."
const CHANGING := ["install", "add", "update", "remove"]
## cmd -> the minimum number of args it needs.
const MIN_ARGS := {"install": 0, "add": 4, "update": 0, "remove": 1, "why": 1, "outdated": 0}

var busy := false

var _bridge
var _make_kit: Callable
## Set by the before_remove hook when it disabled a plugin during this run.
var _disabled_any := false


## make_kit.call(token: String) returns a facade (core/addonkit.gd) instance.
func _init(bridge, make_kit: Callable) -> void:
	_bridge = bridge
	_make_kit = make_kit


## The editor setting when set, else the environment variable; both trimmed.
static func pick_token(setting: String, env: String) -> String:
	var s := setting.strip_edges()
	return s if s != "" else env.strip_edges()


## Reloads the table from status(); addonkit itself is never listed. Does
## nothing while a command runs (the run refreshes when it ends).
func refresh() -> void:
	if busy:
		return
	_refresh(_new_kit())


func _refresh(kit) -> void:
	var st: Dictionary = kit.status()
	if not st.get("ok", false):
		log_line.emit(str(st.get("error", "")), true)
		rows_changed.emit([])
		return
	var rows: Array = []
	for row in st.get("rows", []):
		if row.name != SELF_NAME:
			rows.append(row)
	rows_changed.emit(rows)


## cmd: install [frozen], add [name, source, range, adopt], update [name] or [],
## remove [name], why [name], outdated []. Returns the facade's result.
func run(cmd: String, args: Array = []) -> Dictionary:
	if busy:
		return _result("busy")
	if not MIN_ARGS.has(cmd):
		return _refuse("unknown command: %s" % cmd)
	if args.size() < MIN_ARGS[cmd]:
		return _refuse("missing arguments for %s" % cmd)
	if cmd in ["add", "update", "remove"] and not args.is_empty() and str(args[0]).strip_edges() == SELF_NAME:
		return _refuse(SELF_ERROR)
	var kit = _new_kit()
	# Any install/add/update/remove rewrites every locked addon and drops
	# orphans, so an addonkit entry in the cfg or lock would replace or delete
	# the running plugin. status() is offline and writes nothing.
	if cmd in CHANGING:
		for row in kit.status().get("rows", []):
			if row.name == SELF_NAME:
				return _refuse(LISTED_ERROR)
	busy = true
	busy_changed.emit(true)
	_disabled_any = false
	var r: Dictionary
	match cmd:
		"install":
			r = await kit.install(bool(args[0]) if args.size() > 0 else false)
		"add":
			r = await kit.add(str(args[0]), str(args[1]), str(args[2]), bool(args[3]))
		"update":
			r = await kit.update(str(args[0]) if args.size() > 0 else "")
		"remove":
			r = await kit.remove(str(args[0]))
		"why":
			r = await kit.why(str(args[0]))
		"outdated":
			r = await kit.outdated()
	for m in r.get("messages", []):
		log_line.emit(str(m), false)
	if not r.get("ok", false):
		log_line.emit(str(r.get("error", "")), true)
		if _disabled_any:
			log_line.emit(DISABLED_WARNING, true)
	if cmd in CHANGING:
		await _bridge.scan()
		for n in r.get("enable", PackedStringArray()):
			_bridge.set_plugin_enabled(n, true)
		var stale := PackedStringArray()
		for n in r.get("updated", PackedStringArray()):
			if _bridge.is_plugin_enabled(n):
				stale.append(n)
		if not stale.is_empty():
			restart_suggested.emit(stale)
	_refresh(kit)
	busy = false
	busy_changed.emit(false)
	return r


## Asks the editor to restart (the dock's "Restart editor" button). Never
## called on the controller's own initiative.
func restart_editor() -> void:
	_bridge.restart_editor()


func _new_kit():
	var kit = _make_kit.call(pick_token(_bridge.get_token(), OS.get_environment("GITHUB_TOKEN")))
	kit.manage_plugins = false
	kit.before_remove = _disable_enabled
	return kit


func _disable_enabled(names: PackedStringArray) -> void:
	for n in names:
		if _bridge.is_plugin_enabled(n):
			_bridge.set_plugin_enabled(n, false)
			_disabled_any = true


## Logs error and returns it as a failed result; nothing runs.
func _refuse(error: String) -> Dictionary:
	log_line.emit(error, true)
	return _result(error)


static func _result(error: String) -> Dictionary:
	return {"ok": false, "messages": PackedStringArray(), "error": error,
		"enable": PackedStringArray(), "disable": PackedStringArray(), "updated": PackedStringArray()}
