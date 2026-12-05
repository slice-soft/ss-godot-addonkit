extends RefCounted
## Fake GitHub world for declared-effects tests: monorepo acme/fx, every tag a
## codeload snapshot holding only the tagged addon:
##   savekit 1.0.0   author [autoloads] SaveManager="save_manager.gd"
##   savestate 1.0.0 author [autoloads] SaveManager="manager.gd" (same name)
##   ggs 3.3.0/3.4.0 GGS-like: real GGS plugin.gd (registers GGS through a uid
##                   const), top-level ggs/ folder referenced by the addon,
##                   an unreferenced demo/ folder; no metadata
##   plain 1.0.0     no metadata
## w.root gets a project.godot (LF, or CRLF with crlf = true).
## Usage: var w := EffectsWorld.world(self, "id") -> {f, root, staging, cache, ak}.

const Addonkit = preload("res://addons/addonkit/core/addonkit.gd")
const ConfigIO = preload("res://addons/addonkit/core/config_io.gd")
const FakeFetcher = preload("res://tests/fake_fetcher.gd")
const ZipBuilder = preload("res://tests/zip_builder.gd")

const API := "https://api.github.com/repos/acme/fx/"
const SRC := "github:acme/fx"
const CODELOAD := "https://codeload.github.com/acme/fx/zip/refs/tags/"
const TAGS := ["savekit-v1.0.0", "savestate-v1.0.0", "ggs-v3.3.0", "ggs-v3.4.0", "plain-v1.0.0"]

const SAVEKIT_PATH := "res://addons/savekit/save_manager.gd"
const SAVESTATE_PATH := "res://addons/savestate/manager.gd"
const GGS_PATH := "res://addons/ggs/core/global_manager/global_manager.tscn"

const GGS_PLUGIN := """@tool
extends EditorPlugin

const _MANAGER_NAME: String = "GGS"
const _MANAGER_UID: String = "uid://esw7j7or7gpd"


func _enter_tree() -> void:
	if ProjectSettings.has_setting("autoload/" + _MANAGER_NAME):
		return

	var manager_id: int = ResourceUID.text_to_id(_MANAGER_UID)
	var manager_path: String = ResourceUID.get_id_path(manager_id)
	add_autoload_singleton(_MANAGER_NAME, manager_path)
"""

const GGS_MANAGER := """[gd_scene load_steps=2 format=3 uid="uid://esw7j7or7gpd"]

[ext_resource type="Resource" path="res://ggs/plugin_settings.tres" id="1"]

[node name="GlobalManager" type="Node"]
"""

const PROJECT := "; Engine configuration file.\n\nconfig_version=5\n\n[application]\n\nconfig/name=\"fx\"\n"


static func zip(path: String, files: Dictionary) -> PackedByteArray:
	ZipBuilder.build(path, files)
	return FileAccess.get_file_as_bytes(path)


static func _cfg(name: String, extra: String) -> String:
	return "[plugin]\nname=\"%s\"\nscript=\"plugin.gd\"\n\n%s" % [name, extra]


## The files of the snapshot at `tag` (without the top folder).
static func files_for(tag: String) -> Dictionary:
	var name := tag.get_slice("-v", 0)
	var version := tag.get_slice("-v", 1)
	var a := "addons/%s/" % name
	var out := {a + "version.txt": version}
	match name:
		"savekit":
			out[a + "plugin.cfg"] = _cfg(name, "[autoloads]\nSaveManager=\"save_manager.gd\"\n")
			out[a + "plugin.gd"] = "@tool\nextends EditorPlugin\n"
			out[a + "save_manager.gd"] = "extends Node\n"
		"savestate":
			out[a + "plugin.cfg"] = _cfg(name, "[autoloads]\nSaveManager=\"manager.gd\"\n")
			out[a + "plugin.gd"] = "@tool\nextends EditorPlugin\n"
			out[a + "manager.gd"] = "extends Node\n"
		"ggs":
			out[a + "plugin.cfg"] = _cfg(name, "")
			out[a + "plugin.gd"] = GGS_PLUGIN
			out[a + "core/global_manager/global_manager.tscn"] = GGS_MANAGER
			out["ggs/components/c.gd"] = "extends Node\n"
			out["ggs/scripts/s.gd"] = "# scripts %s\n" % version
			out["ggs/game_settings/g.tres"] = "[gd_resource format=3]\n; settings %s\n" % version
			out["ggs/plugin_settings.tres"] = "[gd_resource format=3]\n"
			out["demo/x.gd"] = "extends Node\n"
		_:
			out[a + "plugin.cfg"] = _cfg(name, "")
			out[a + "plugin.gd"] = "@tool\nextends EditorPlugin\n"
	return out


static func snapshot(dir: String, tag: String) -> PackedByteArray:
	var top := "fx-%s/" % tag
	var files := {top + "README.md": "fx"}
	var inner := files_for(tag)
	for k in inner:
		files[top + k] = inner[k]
	return zip(dir + "/" + tag + ".zip", files)


static func world(suite, id: String, crlf: bool = false) -> Dictionary:
	var root: String = suite.tmp_dir("fx_" + id)
	var src: String = suite.tmp_dir("fx_" + id + "_src")
	var f := FakeFetcher.new()
	var listed := []
	for t in TAGS:
		listed.append({"name": t})
		f.routes[CODELOAD + t] = {"status": 200, "bytes": snapshot(src, t)}
	f.routes[API + "tags?per_page=100&page=1"] = {"status": 200, "data": listed}
	var w := {"f": f, "root": root,
		"staging": suite.tmp_dir("fx_" + id + "_staging"), "cache": suite.tmp_dir("fx_" + id + "_cache")}
	project(w, PROJECT.replace("\n", "\r\n") if crlf else PROJECT)
	var ak = Addonkit.new(f, root)
	ak.staging_root = w.staging
	ak.cache_root = w.cache
	ak.save_project_settings = true
	w["ak"] = ak
	return w


static func project(w: Dictionary, text: String) -> void:
	var fa := FileAccess.open(w.root + "/project.godot", FileAccess.WRITE)
	fa.store_string(text)
	fa.close()


## deps: name -> version range, or name -> {version, autoloads?, extra_paths?}.
static func manifest(w: Dictionary, deps: Dictionary) -> void:
	for n in deps:
		var spec := {"source": SRC}
		if typeof(deps[n]) == TYPE_DICTIONARY:
			spec.merge(deps[n])
		else:
			spec["version"] = deps[n]
		ConfigIO.write_manifest_entry(w.root + "/addonkit.cfg", n, spec)


static func bytes(path: String) -> PackedByteArray:
	return FileAccess.get_file_as_bytes(path) if FileAccess.file_exists(path) else PackedByteArray()
