extends RefCounted
## UI-free logic of the editor dock: runs one core command at a time on a fresh
## facade and does the editor follow-up through an injected bridge.
##
## Bridge contract (duck-typed; dock/editor_bridge.gd in the editor, a fake in
## tests): get_token() -> String, set_token(token), get_include_rc() -> bool,
## set_include_rc(on), get_share() -> "ask" | "yes" | "no", set_share(value), scan() (awaitable),
## is_plugin_enabled(name), set_plugin_enabled(name, on), restart_editor(),
## get_autoloads() -> {name: value}, add_autoload(name, path),
## remove_autoload(name), set_autoload_raw(name, value).
##
## The kit runs with manage_plugins = false and manage_autoloads = false:
## plugins are enabled and disabled, and autoloads applied, only through the
## bridge, from the result's enable list, its autoloads_plan and the
## before_remove hook (which disables each enabled plugin before its folder is
## deleted). Plugin code runs on every enable/disable and may change autoloads;
## after each one the planned state wins (_restore_autoloads).

signal busy_changed(busy: bool)
signal log_line(text: String, is_error: bool)
signal rows_changed(rows: Array)
signal restart_suggested(names: PackedStringArray)
## After the first install that could be shared, while the user has not chosen.
signal share_question()

const Semver = preload("res://addons/addonkit/core/semver.gd")
const Installer = preload("res://addons/addonkit/core/installer.gd")
const Credentials = preload("res://addons/addonkit/core/credentials.gd")

const InstallShare = preload("res://addons/addonkit/dock/install_share.gd")

const SELF_NAME := "addonkit"
const SELF_ERROR := "addonkit cannot manage itself through addonkit.cfg; use \"Check updates\" in the dock footer."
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
var _send_report: Callable
## The last status() error refresh() saw ("" after a good one).
var _last_refresh_error := ""
## Set by the before_remove hook when it disabled a plugin during this run.
var _disabled_any := false
## The plugins disabled by the before_remove hook in this run, in order.
var _disabled: PackedStringArray = PackedStringArray()
## The autoloads before the kit ran, and the plan to keep over plugin code
## (empty until the kit returns).
var _snapshot: Dictionary = {}
var _plan: Dictionary = {"set": {}, "remove": PackedStringArray(), "want": [], "owners": {}}


## make_kit.call(token: String) returns a facade (core/addonkit.gd) instance;
## make_self_updater.call(token: String), when given, a dock/self_update.gd
## instance for addonkit's own update; send_report.call(body: Dictionary), when
## given, sends a report of shared installs without waiting for it.
func _init(bridge, make_kit: Callable, make_self_updater: Callable = Callable(), send_report: Callable = Callable()) -> void:
	_send_report = send_report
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


## Hosts with a credential saved in Editor Settings, sorted.
func registry_hosts() -> PackedStringArray:
	var hosts := PackedStringArray(Credentials.parse(_bridge.get_registry_tokens()).keys())
	hosts.sort()
	return hosts


## Saves the credential of a registry host (a url is accepted too); empty
## removes it. The log names the host, never the value.
func set_registry_token(host: String, credential: String) -> bool:
	var h := host.strip_edges()
	h = Credentials.host_of(h if h.contains("://") else "https://" + h)
	var value := credential.strip_edges()
	if h == "" or value.contains("\n"):
		log_line.emit("Registry credential not saved: write a host such as example.com or example.com:8443.", true)
		return false
	var tokens := Credentials.parse(_bridge.get_registry_tokens())
	if value == "":
		tokens.erase(h)
	else:
		tokens[h] = value
	_bridge.set_registry_tokens(Credentials.to_text(tokens))
	log_line.emit(("Credential for %s saved in Editor Settings." if value != "" else "Credential for %s cleared.") % h, false)
	return true


## True when addonkit's self-update offers release candidates too (the
## addonkit/self_update_include_rc editor setting).
func include_rc() -> bool:
	return bool(_bridge.get_include_rc())


## Stores whether the self-update offers release candidates, through the bridge.
func set_include_rc(on: bool) -> void:
	_bridge.set_include_rc(on)
	log_line.emit("Release candidates included in addonkit updates." if on else "Only stable addonkit releases are offered.", false)


## True when the user chose to share installs of public addons.
func shares_installs() -> bool:
	return _bridge.get_share() == "yes"


func set_share_installs(on: bool) -> void:
	_bridge.set_share("yes" if on else "no")
	log_line.emit("Installs of public addons are shared from now on. Thank you!" if on else "Installs are not shared.", false)


## Sends what a run installed when the user turned it on; otherwise asks once,
## and that first run is never sent.
func _share(installed: Array) -> void:
	if not _send_report.is_valid() or _bridge.get_share() == "no":
		return
	var body := InstallShare.report(installed, self_version())
	if body.is_empty():
		return
	if _bridge.get_share() != "yes":
		share_question.emit()
		return
	log_line.emit("Shared: " + ", ".join(body.installs.map(func(i): return "%s %s" % [i.addon, i.version])), false)
	_send_report.call(body)


func _token() -> String:
	return pick_token(_bridge.get_token(), str(env_token.call()))


## Reloads the table from status(); addonkit itself is never listed. Does
## nothing while a command runs (the run refreshes when it ends). quiet (the
## dock's refresh on focus) logs a status error only when it differs from the
## last one, so the same broken addonkit.cfg is not logged on every focus.
func refresh(quiet := false) -> void:
	if busy:
		return
	_refresh(_new_kit(), quiet)


func _refresh(kit, quiet := false) -> void:
	var st: Dictionary = kit.status()
	if not st.get("ok", false):
		var error := str(st.get("error", ""))
		if not quiet or error != _last_refresh_error:
			log_line.emit(error, true)
		_last_refresh_error = error
		rows_changed.emit([])
		return
	_last_refresh_error = ""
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
	_disabled = PackedStringArray()
	_plan = {"set": {}, "remove": PackedStringArray(), "want": [], "owners": {}}
	_snapshot = _bridge.get_autoloads() if cmd in CHANGING else {}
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
	if cmd in CHANGING:
		await _bridge.scan()
		if r.get("ok", false):
			_plan = r.get("autoloads_plan", _plan)
			_apply_plan()
		elif _disabled_any:
			_reenable_disabled(kit)
		for n in r.get("enable", PackedStringArray()):
			_bridge.set_plugin_enabled(n, true)
			_restore_autoloads("enable", n)
		# A restore after plugin code appends; put the plan's order back.
		_order_autoloads()
		var stale := PackedStringArray()
		for n in r.get("updated", PackedStringArray()):
			if _bridge.is_plugin_enabled(n):
				stale.append(n)
		if not stale.is_empty():
			restart_suggested.emit(stale)
	_refresh(kit)
	busy = false
	busy_changed.emit(false)
	if r.get("ok", false):
		_share(r.get("installed", []))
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
		restart_suggested.emit(PackedStringArray([SELF_NAME]))
	else:
		log_line.emit(str(r.get("error", "")), true)
	_set_busy(false)
	if r.get("ok", false):
		# The scan reloads addonkit's own (just replaced) scripts, and Godot
		# cancels every suspended coroutine of a reloaded script. So nothing may
		# await it: it starts deferred, after this call and the dock's caller
		# have finished.
		_bridge.request_scan.call_deferred()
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
	kit.manage_autoloads = false
	kit.before_remove = _disable_enabled
	return kit


func _disable_enabled(names: PackedStringArray) -> void:
	for n in names:
		if _bridge.is_plugin_enabled(n):
			_bridge.set_plugin_enabled(n, false)
			_disabled_any = true
			_disabled.append(n)
			_restore_autoloads("disable", n, names)


## After a failed run (the core rolled the folders back): enables again exactly
## the plugins this run disabled. Warns when one cannot be (no plugin.cfg).
func _reenable_disabled(kit) -> void:
	var stuck := false
	for n in _disabled:
		if Installer.has_plugin_cfg(str(kit.addons_root), n):
			_bridge.set_plugin_enabled(n, true)
			_restore_autoloads("enable", n)
			log_line.emit("Enabled %s again." % n, false)
		else:
			stuck = true
	if stuck:
		log_line.emit(DISABLED_WARNING, true)


## Applies the plan through the bridge: removals first, then additions in the
## plan's order, then the order of the planned names (_order_autoloads). Logs
## each change with the CLI's wording.
func _apply_plan() -> void:
	var cur: Dictionary = _bridge.get_autoloads()
	var owners: Dictionary = _plan.get("owners", {})
	for n in _plan.get("remove", PackedStringArray()):
		if cur.has(n):
			_bridge.remove_autoload(n)
			log_line.emit("autoload removed %s (%s)" % [n, owners.get(n, "?")], false)
	for w in _planned():
		if str(cur.get(w.name, "")) != "*" + str(w.path):
			_bridge.add_autoload(w.name, str(w.path))
			log_line.emit("autoload added %s (%s)" % [w.name, owners.get(w.name, "?")], false)
	_order_autoloads()


## The planned autoloads [{name, path}] in their final order: the plan's
## `want`, or its `set` when a result carries no `want`.
func _planned() -> Array:
	if _plan.has("want"):
		return _plan.want
	var out: Array = []
	for n in _plan.get("set", {}):
		out.append({"name": n, "path": str(_plan.set[n])})
	return out


## Makes the planned names that are registered appear in the plan's order:
## from the first one out of place on, each is removed and added again
## (adding appends), so the relative order matches `want`. Other names stay.
func _order_autoloads() -> void:
	var want: Array = []
	var planned := {}
	for w in _planned():
		want.append(str(w.name))
		planned[str(w.name)] = str(w.path)
	var cur: Dictionary = _bridge.get_autoloads()
	var have: Array = []
	for n in cur:
		if planned.has(n):
			have.append(n)
	var expected: Array = []
	for n in want:
		if cur.has(n):
			expected.append(n)
	var first := -1
	for i in expected.size():
		if have[i] != expected[i]:
			first = i
			break
	if first < 0:
		return
	for i in range(first, expected.size()):
		var n: String = expected[i]
		_bridge.remove_autoload(n)
		_bridge.add_autoload(n, planned[n])


## Puts the planned state back after plugin code ran on `phase` ("enable" or
## "disable") of plugin `plugin`: plan names get their planned value, removed
## names stay removed, other names the pre-run snapshot knew get that value
## back; anything else is left alone. `doomed` (the before_remove hook only):
## packages whose folders are about to be deleted; their own autoloads are not
## restored, the plugin's cleanup wins for its own files. Each correction is logged.
func _restore_autoloads(phase: String, plugin: String, doomed: PackedStringArray = PackedStringArray()) -> void:
	var cur: Dictionary = _bridge.get_autoloads()
	var names := {}
	for n in _plan.get("set", {}):
		names[n] = true
	for n in _plan.get("remove", PackedStringArray()):
		names[n] = true
	for n in _snapshot:
		names[n] = true
	for n in names:
		var had: bool = cur.has(n)
		var now := str(cur.get(n, ""))
		var owner := "the previous value"
		if _plan.get("set", {}).has(n):
			var path := str(_plan.set[n])
			if now == "*" + path:
				continue
			_bridge.add_autoload(n, path)
			var pkg := _package_of(path)
			if pkg != "":
				owner = pkg
		elif _plan.get("remove", PackedStringArray()).has(n):
			if not had:
				continue
			_bridge.remove_autoload(n)
		else:
			var want := str(_snapshot[n])
			if _package_of(want.trim_prefix("*")) in doomed:
				continue
			if had and now == want:
				continue
			if want.begins_with("*"):
				_bridge.add_autoload(n, want.substr(1))
				var held := _package_of(want.substr(1))
				if held != "":
					owner = held
			else:
				_bridge.set_autoload_raw(n, want)
		var verb := "removed" if not had else ("registered" if phase == "enable" else "changed")
		log_line.emit("%s %s autoload %s on %s; restored %s." % [plugin, verb, n, phase, owner], false)


## "savekit" for res://addons/savekit/x.gd, "" for any other path.
static func _package_of(path: String) -> String:
	var prefix := "res://addons/"
	if not path.begins_with(prefix):
		return ""
	return path.substr(prefix.length()).get_slice("/", 0)


## Logs error and returns it as a failed result; nothing runs.
func _refuse(error: String) -> Dictionary:
	log_line.emit(error, true)
	return _result(error)


static func _result(error: String) -> Dictionary:
	return {"ok": false, "messages": PackedStringArray(), "error": error,
		"enable": PackedStringArray(), "disable": PackedStringArray(), "updated": PackedStringArray()}
