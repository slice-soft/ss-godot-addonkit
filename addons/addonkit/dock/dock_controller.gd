extends RefCounted
## UI-free logic of the editor dock: runs one core command at a time on a fresh
## facade and does the editor follow-up through an injected bridge.
##
## Bridge contract (duck-typed; dock/editor_bridge.gd in the editor, a fake in
## tests): get_token() -> String, set_token(token), get_include_rc() -> bool,
## set_include_rc(on), scan() (awaitable),
## is_plugin_enabled(name), set_plugin_enabled(name, on), restart_editor().
##
## The kit runs with manage_plugins = false: plugins are enabled and disabled
## only through the bridge, from the result's enable list and the before_remove
## hook (which disables each enabled plugin before its folder is deleted).

signal busy_changed(busy: bool)
signal log_line(text: String, is_error: bool)
signal rows_changed(rows: Array)
signal restart_suggested(names: PackedStringArray)

const Semver = preload("res://addons/addonkit/core/semver.gd")

const SELF_NAME := "addonkit"
const SELF_ERROR := "addonkit cannot manage itself through addonkit.cfg; use \"Check for addonkit updates\" in the dock footer."
const NO_SELF_UPDATER := "addonkit self-update is not available here."
const DISABLED_WARNING := "Some plugins may have been disabled; check Project Settings > Plugins."
const LISTED_ERROR := "addonkit is listed in addonkit.cfg or addonkit.lock; remove that entry by hand. addonkit updates itself from the dock footer, not through the lock."
const CHANGING := ["install", "add", "update", "remove"]
## cmd -> the minimum number of args it needs.
const MIN_ARGS := {"install": 0, "add": 4, "update": 0, "remove": 1, "why": 1, "outdated": 0}

var busy := false
## Returns the GITHUB_TOKEN environment variable; tests replace it so they never
## depend on the machine's environment.
var env_token: Callable = func() -> String: return OS.get_environment("GITHUB_TOKEN")

var _bridge
var _make_kit: Callable
var _make_self_updater: Callable
## Set by the before_remove hook when it disabled a plugin during this run.
var _disabled_any := false


## make_kit.call(token: String) returns a facade (core/addonkit.gd) instance;
## make_self_updater.call(token: String), when given, a dock/self_update.gd
## instance for addonkit's own update.
func _init(bridge, make_kit: Callable, make_self_updater: Callable = Callable()) -> void:
	_bridge = bridge
	_make_kit = make_kit
	_make_self_updater = make_self_updater


## The editor setting when set, else the environment variable; both trimmed.
static func pick_token(setting: String, env: String) -> String:
	var s := setting.strip_edges()
	return s if s != "" else env.strip_edges()


## True when a token is available: the editor setting or the environment
## variable, non-empty after trimming.
func has_token() -> bool:
	return _token() != ""


## Saves token (trimmed; empty clears it) in Editor Settings through the bridge.
## The log names what happened, never the value.
func set_token(token: String) -> void:
	var t := token.strip_edges()
	_bridge.set_token(t)
	log_line.emit("GitHub token saved in Editor Settings." if t != "" else "GitHub token cleared.", false)


## True when addonkit's self-update offers release candidates too (the
## addonkit/self_update_include_rc editor setting).
func include_rc() -> bool:
	return bool(_bridge.get_include_rc())


## Stores whether the self-update offers release candidates, through the bridge.
func set_include_rc(on: bool) -> void:
	_bridge.set_include_rc(on)
	log_line.emit("Release candidates included in addonkit updates." if on else "Only stable addonkit releases are offered.", false)


func _token() -> String:
	return pick_token(_bridge.get_token(), str(env_token.call()))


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


## The installed addonkit version, offline; "" when unknown.
func self_version() -> String:
	if not _make_self_updater.is_valid():
		return ""
	return _make_self_updater.call("").current()


## Looks for a newer addonkit release (release candidates too when the bridge
## says so). Returns the updater's check() result ({ok, error, current,
## latest, newer}); never installs anything.
func check_self_update() -> Dictionary:
	if busy:
		return _self_result("busy")
	if not _make_self_updater.is_valid():
		return _self_refuse(NO_SELF_UPDATER)
	var su = _new_self_updater()
	_set_busy(true)
	var r: Dictionary = await su.check(include_rc())
	if not r.get("ok", false):
		log_line.emit(str(r.get("error", "")), true)
	elif r.get("newer", false):
		var cur := str(r.get("current", ""))
		var installed := "installed: %s" % cur if Semver.parse(cur).ok else "installed version unknown"
		log_line.emit("addonkit %s is available (%s)." % [r.latest, installed], false)
	elif str(r.get("latest", "")) == "":
		log_line.emit("No addonkit releases found.", false)
	else:
		log_line.emit("addonkit %s is up to date." % (r.current if r.current != "" else r.latest), false)
	_set_busy(false)
	return r


## Replaces res://addons/addonkit with release `version`; addonkit.cfg and
## addonkit.lock are never read or written. Suggests a restart on success.
func apply_self_update(version: String) -> Dictionary:
	if busy:
		return _self_result("busy")
	if not _make_self_updater.is_valid():
		return _self_refuse(NO_SELF_UPDATER)
	var su = _new_self_updater()
	_set_busy(true)
	var r: Dictionary = await su.apply(version)
	if r.get("ok", false):
		log_line.emit("addonkit updated to %s. Restart the editor to load it." % version, false)
		await _bridge.scan()
		restart_suggested.emit(PackedStringArray([SELF_NAME]))
	else:
		log_line.emit(str(r.get("error", "")), true)
	_set_busy(false)
	return r


## Asks the editor to restart (the dock's "Restart editor" button). Never
## called on the controller's own initiative.
func restart_editor() -> void:
	_bridge.restart_editor()


func _new_self_updater():
	return _make_self_updater.call(_token())


func _set_busy(on: bool) -> void:
	busy = on
	busy_changed.emit(on)


func _self_refuse(error: String) -> Dictionary:
	log_line.emit(error, true)
	return _self_result(error)


static func _self_result(error: String) -> Dictionary:
	return {"ok": false, "error": error, "current": "", "latest": "", "newer": false}


func _new_kit():
	var kit = _make_kit.call(_token())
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
