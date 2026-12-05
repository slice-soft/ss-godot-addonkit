extends SceneTree
## Installs a small declared-effects world (autoload from author metadata, GGS-like
## addon with consumer autoload and extra paths) into the project dir given after
## `--`, with the fake fetcher. tests/headless_boot.sh then boots that project.
## Usage: godot --headless --path . -s res://tests/boot_fixture.gd -- <abs project dir>

const Addonkit = preload("res://addons/addonkit/core/addonkit.gd")
const EffectsWorld = preload("res://tests/effects_world.gd")
const FakeFetcher = preload("res://tests/fake_fetcher.gd")
const ZipBuilder = preload("res://tests/zip_builder.gd")

const SAVE_MANAGER := "extends Node\n\n\nfunc _ready() -> void:\n\tprint(\"boot-fixture: SaveManager ready\")\n"
const GGS_SCRIPT := """extends Node


func _ready() -> void:
	if load("res://ggs/scripts/s.gd") != null:
		print("boot-fixture: GGS ready")
	else:
		print("boot-fixture: GGS FAILED to load res://ggs/scripts/s.gd")
"""
const GGS_SCENE := """[gd_scene load_steps=2 format=3]

[ext_resource type="Script" path="res://addons/ggs/core/global_manager/global_manager.gd" id="1"]

[node name="GlobalManager" type="Node"]
script = ExtResource("1")
"""


func _initialize() -> void:
	var failures: int = await _run()
	if failures == 0:
		print("RESULT: PASS (0 failures)")
	else:
		print("RESULT: FAIL (%d failures)" % failures)
	quit(1 if failures > 0 else 0)


func _fail(msg: String) -> int:
	print("  FAIL ", msg)
	return 1


func _run() -> int:
	var args := OS.get_cmdline_user_args()
	if args.is_empty():
		return _fail("usage: -- <absolute project dir>")
	var root := String(args[0])
	var work := root.path_join(".ak")
	var src := work.path_join("src")

	var f := FakeFetcher.new()
	var listed := []
	for t in ["savekit-v1.0.0", "ggs-v3.3.0"]:
		listed.append({"name": t})
		var files := {"fx-%s/README.md" % t: "fx"}
		var inner := EffectsWorld.files_for(t)
		if t.begins_with("savekit"):
			inner["addons/savekit/save_manager.gd"] = SAVE_MANAGER
		else:
			inner["addons/ggs/core/global_manager/global_manager.gd"] = GGS_SCRIPT
			inner["addons/ggs/core/global_manager/global_manager.tscn"] = GGS_SCENE
		for k in inner:
			files["fx-%s/%s" % [t, k]] = inner[k]
		f.routes[EffectsWorld.CODELOAD + t] = {"status": 200, "bytes": EffectsWorld.zip(src.path_join(t + ".zip"), files)}
	f.routes[EffectsWorld.API + "tags?per_page=100&page=1"] = {"status": 200, "data": listed}

	var w := {"root": root}
	# A main scene is needed to boot; the autoloads are what the check looks at.
	EffectsWorld.project(w, EffectsWorld.PROJECT + "run/main_scene=\"res://main.tscn\"\n")
	var main := FileAccess.open(root.path_join("main.tscn"), FileAccess.WRITE)
	main.store_string("[gd_scene format=3]\n\n[node name=\"Main\" type=\"Node\"]\n")
	main.close()
	EffectsWorld.manifest(w, {
		"savekit": "^1.0.0",
		"ggs": {"version": "^3.3.0",
			"autoloads": {"GGS": EffectsWorld.GGS_PATH},
			"extra_paths": {"ggs/components": "managed", "ggs/scripts": "managed",
				"ggs/game_settings": "seed", "ggs/plugin_settings.tres": "seed"}},
	})

	var ak = Addonkit.new(f, root)
	ak.staging_root = work.path_join("staging")
	ak.cache_root = work.path_join("cache")
	ak.save_project_settings = true
	ak.manage_plugins = false  # editor plugins are not loaded by a headless run
	var res: Dictionary = await ak.install(false)
	if not res.ok:
		return _fail("install failed: " + String(res.error))
	print("  ok   installed")
	return 0

