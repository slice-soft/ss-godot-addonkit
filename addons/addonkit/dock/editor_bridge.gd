@tool
extends RefCounted
## The dock controller's bridge to the running editor (tests use
## tests/fake_bridge.gd instead). Only this file and plugin.gd touch the editor.

const TOKEN_SETTING := "addonkit/github_token"
## Registry credentials, as text (core/credentials.gd).
const REGISTRY_TOKENS_SETTING := "addonkit/registry_tokens"
## Whether addonkit's self-update offers release candidates (default false).
const INCLUDE_RC_SETTING := "addonkit/self_update_include_rc"
## Whether installs of public addons are shared: "ask", "yes" or "no".
const SHARE_SETTING := "addonkit/share_installs"
## Longest scan() waits for the filesystem before giving up.
const SCAN_TIMEOUT := 30.0


## Resolves on whichever of two signals fires first; the other is disconnected.
class FirstOf:
	extends RefCounted
	signal done
	var fired := false
	var _a: Signal
	var _b: Signal

	func _init(a: Signal, b: Signal) -> void:
		_a = a
		_b = b
		_a.connect(_fire, CONNECT_ONE_SHOT)
		_b.connect(_fire, CONNECT_ONE_SHOT)

	func _fire() -> void:
		if fired:
			return
		fired = true
		for s in [_a, _b]:
			if s.is_connected(_fire):
				s.disconnect(_fire)
		done.emit()

	## Returns once either signal has fired (at once if one already has).
	func wait() -> void:
		if not fired:
			await done

var plugin: EditorPlugin


func _init(editor_plugin: EditorPlugin) -> void:
	plugin = editor_plugin


## The GitHub token from Editor Settings, "" when unset.
func get_token() -> String:
	var es := EditorInterface.get_editor_settings()
	if not es.has_setting(TOKEN_SETTING):
		return ""
	return str(es.get_setting(TOKEN_SETTING))


## Stores the GitHub token in Editor Settings ("" clears it).
func set_token(token: String) -> void:
	EditorInterface.get_editor_settings().set_setting(TOKEN_SETTING, token)


## The registry credentials from Editor Settings, "" when unset.
func get_registry_tokens() -> String:
	var es := EditorInterface.get_editor_settings()
	if not es.has_setting(REGISTRY_TOKENS_SETTING):
		return ""
	return str(es.get_setting(REGISTRY_TOKENS_SETTING))


func set_registry_tokens(text: String) -> void:
	EditorInterface.get_editor_settings().set_setting(REGISTRY_TOKENS_SETTING, text)


## True when the self-update should offer release candidates; false when unset.
func get_include_rc() -> bool:
	var es := EditorInterface.get_editor_settings()
	if not es.has_setting(INCLUDE_RC_SETTING):
		return false
	return bool(es.get_setting(INCLUDE_RC_SETTING))


func set_include_rc(on: bool) -> void:
	EditorInterface.get_editor_settings().set_setting(INCLUDE_RC_SETTING, on)


## "yes" or "no" once the user chose, "ask" until then.
func get_share() -> String:
	var es := EditorInterface.get_editor_settings()
	var v := str(es.get_setting(SHARE_SETTING)) if es.has_setting(SHARE_SETTING) else ""
	return v if v in ["yes", "no"] else "ask"


func set_share(value: String) -> void:
	EditorInterface.get_editor_settings().set_setting(SHARE_SETTING, value)


## Rescans res:// and waits for filesystem_changed, at most SCAN_TIMEOUT
## seconds. A scan already running is awaited the same way.
func scan() -> void:
	var fs := EditorInterface.get_resource_filesystem()
	var timer: SceneTreeTimer = (Engine.get_main_loop() as SceneTree).create_timer(SCAN_TIMEOUT)
	# Connect before scan(): a scan can finish (and emit) synchronously.
	var race := FirstOf.new(fs.filesystem_changed, timer.timeout)
	if not fs.is_scanning():
		fs.scan()
	await race.wait()


## Starts a filesystem scan without waiting for it (for when the scan may
## reload the caller's own scripts).
func request_scan() -> void:
	var fs := EditorInterface.get_resource_filesystem()
	if not fs.is_scanning():
		fs.scan()


func is_plugin_enabled(name: String) -> bool:
	return EditorInterface.is_plugin_enabled(name)


func set_plugin_enabled(name: String, on: bool) -> void:
	EditorInterface.set_plugin_enabled(name, on)


## Saves the open scenes and restarts the editor.
func restart_editor() -> void:
	EditorInterface.restart_editor(true)


## Every autoload/<name> project setting: name -> value ("*" + path when it is
## a singleton).
func get_autoloads() -> Dictionary:
	var out := {}
	for p in ProjectSettings.get_property_list():
		var key := str(p.name)
		if key.begins_with("autoload/"):
			out[key.substr("autoload/".length())] = str(ProjectSettings.get_setting(key))
	return out


func add_autoload(name: String, path: String) -> void:
	plugin.add_autoload_singleton(name, path)


func remove_autoload(name: String) -> void:
	plugin.remove_autoload_singleton(name)


## Restores a value that is not a "*" singleton as it was; the editor owns
## project.godot here, so it is saved through ProjectSettings.
## ProjectSettings.save() writes the whole in-memory project, which is
## acceptable here because the editor's own save would write the same state.
func set_autoload_raw(name: String, value: String) -> void:
	ProjectSettings.set_setting("autoload/" + name, value)
	ProjectSettings.save()
