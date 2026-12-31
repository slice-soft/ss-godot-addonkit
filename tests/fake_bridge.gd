extends RefCounted
## Test double for the dock's editor bridge (the real one is
## dock/editor_bridge.gd). Records every call in order as [method, args].

var token := ""
var registry_tokens := ""
var include_rc := false
var share := "ask"
var scans := 0
var restarts := 0
## name -> bool; set the starting state before a run.
var enabled: Dictionary = {}
var calls: Array = []
## name -> value as in ProjectSettings autoload/<name>; on_set may mutate it to
## simulate plugin code.
var autoloads: Dictionary = {}
## Optional: called as on_set.call(name, on) inside set_plugin_enabled, before
## the state changes (lets a test look at the disk at that moment).
var on_set: Callable


func get_token() -> String:
	calls.append(["get_token", []])
	return token


func set_token(value: String) -> void:
	calls.append(["set_token", ["<redacted>"]])
	token = value


func get_registry_tokens() -> String:
	return registry_tokens


func set_registry_tokens(text: String) -> void:
	calls.append(["set_registry_tokens", ["<redacted>"]])
	registry_tokens = text


func get_share() -> String:
	return share


func set_share(value: String) -> void:
	share = value


func get_include_rc() -> bool:
	calls.append(["get_include_rc", []])
	return include_rc


func set_include_rc(on: bool) -> void:
	calls.append(["set_include_rc", [on]])
	include_rc = on


func scan() -> void:
	calls.append(["scan", []])
	scans += 1
	await Engine.get_main_loop().process_frame


## Not awaited by the caller; counts as a scan.
func request_scan() -> void:
	calls.append(["request_scan", []])
	scans += 1


func is_plugin_enabled(name: String) -> bool:
	calls.append(["is_plugin_enabled", [name]])
	return enabled.get(name, false)


func set_plugin_enabled(name: String, on: bool) -> void:
	calls.append(["set_plugin_enabled", [name, on]])
	if on_set.is_valid():
		on_set.call(name, on)
	enabled[name] = on


func restart_editor() -> void:
	calls.append(["restart_editor", []])
	restarts += 1


## The [name, on] pairs passed to set_plugin_enabled, in order.
func sets() -> Array:
	var out: Array = []
	for c in calls:
		if c[0] == "set_plugin_enabled":
			out.append(c[1])
	return out


func get_autoloads() -> Dictionary:
	calls.append(["get_autoloads", []])
	return autoloads.duplicate()


func add_autoload(name: String, path: String) -> void:
	calls.append(["add_autoload", [name, path]])
	autoloads[name] = "*" + path


func remove_autoload(name: String) -> void:
	calls.append(["remove_autoload", [name]])
	autoloads.erase(name)


func set_autoload_raw(name: String, value: String) -> void:
	calls.append(["set_autoload_raw", [name, value]])
	autoloads[name] = value


## Index in calls of the first call to `method` whose args equal `args`, -1 if none.
func index_of_call(method: String, args: Array) -> int:
	for i in calls.size():
		if calls[i][0] == method and calls[i][1] == args:
			return i
	return -1
