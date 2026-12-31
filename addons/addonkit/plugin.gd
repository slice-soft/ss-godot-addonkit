@tool
extends EditorPlugin
## Adds the "Addons" dock and registers its editor settings (the GitHub token,
## the registry credentials, sharing installs and the self-update's release-candidate opt-in).

const AddonsDock = preload("res://addons/addonkit/dock/addons_dock.gd")
const DockController = preload("res://addons/addonkit/dock/dock_controller.gd")
const EditorBridge = preload("res://addons/addonkit/dock/editor_bridge.gd")
const Addonkit = preload("res://addons/addonkit/core/addonkit.gd")
const HttpFetcher = preload("res://addons/addonkit/core/http_fetcher.gd")
const Credentials = preload("res://addons/addonkit/core/credentials.gd")
const InstallShare = preload("res://addons/addonkit/dock/install_share.gd")
const SelfUpdate = preload("res://addons/addonkit/dock/self_update.gd")

var _dock: Control


func _enter_tree() -> void:
	_register_secret(EditorBridge.TOKEN_SETTING)
	_register_secret(EditorBridge.REGISTRY_TOKENS_SETTING)
	_register_include_rc_setting()
	_register_share_setting()
	var dock := AddonsDock.new()
	_dock = dock
	var bridge := EditorBridge.new(self)
	var make_kit := func(token: String):
		var registries := Credentials.from_env()
		registries.merge(Credentials.parse(bridge.get_registry_tokens()), true)
		return Addonkit.new(HttpFetcher.new(dock, token, registries), "res://")
	var make_self_updater := func(token: String):
		return SelfUpdate.new(HttpFetcher.new(dock, token))
	var send_report := func(body: Dictionary) -> void:
		InstallShare.send(dock, body)
	dock.setup(DockController.new(bridge, make_kit, make_self_updater, send_report))
	add_control_to_dock(DOCK_SLOT_RIGHT_UL, dock)
	print("addonkit: dock ready")


func _exit_tree() -> void:
	# The settings stay in Editor Settings.
	if _dock != null:
		remove_control_from_docks(_dock)
		_dock.queue_free()
		_dock = null


func _register_secret(key: String) -> void:
	var es := EditorInterface.get_editor_settings()
	if not es.has_setting(key):
		es.set_setting(key, "")
	es.set_initial_value(key, "", false)
	es.add_property_info({"name": key, "type": TYPE_STRING, "hint": PROPERTY_HINT_PASSWORD})


func _register_include_rc_setting() -> void:
	var key := EditorBridge.INCLUDE_RC_SETTING
	var es := EditorInterface.get_editor_settings()
	if not es.has_setting(key):
		es.set_setting(key, false)
	es.set_initial_value(key, false, false)
	es.add_property_info({"name": key, "type": TYPE_BOOL})


func _register_share_setting() -> void:
	var key := EditorBridge.SHARE_SETTING
	var es := EditorInterface.get_editor_settings()
	if not es.has_setting(key):
		es.set_setting(key, "ask")
	es.set_initial_value(key, "ask", false)
	es.add_property_info({"name": key, "type": TYPE_STRING, "hint": PROPERTY_HINT_ENUM, "hint_string": "ask,yes,no"})
