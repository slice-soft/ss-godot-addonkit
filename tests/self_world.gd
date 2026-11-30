extends RefCounted
## Fake GitHub world for addonkit's self-update: repo slice-soft/ss-godot-addonkit
## with releases addonkit-v0.1.0, addonkit-v0.2.0 and a prerelease
## addonkit-v0.3.0-rc.1 (no release assets: downloads go to codeload). The
## project (a tmp root) has addonkit 0.1.0 installed plus a sibling
## addonkit.cfg / addonkit.lock that the self-update must never touch.
## Usage: var w := SelfWorld.world(suite, "id") -> {f, root, addons, staging, su}.

const SelfUpdate = preload("res://addons/addonkit/dock/self_update.gd")
const FakeFetcher = preload("res://tests/fake_fetcher.gd")
const ZipBuilder = preload("res://tests/zip_builder.gd")

const API := "https://api.github.com/repos/slice-soft/ss-godot-addonkit/"
const TAGS_URL := API + "tags?per_page=100&page=1"
const CODELOAD := "https://codeload.github.com/slice-soft/ss-godot-addonkit/zip/refs/tags/"
const TAGS := ["addonkit-v0.1.0", "addonkit-v0.2.0", "addonkit-v0.3.0-rc.1"]
const CFG_TEXT := "[dependencies]\ndialogue={\"source\": \"github:acme/kit\", \"version\": \"^1.0.0\"}\n"
const LOCK_TEXT := "[dialogue]\nversion=\"1.0.0\"\n"


## A fake fetcher that, with delay on, waits a frame before answering (so a
## command is still running when a test tries a second one).
class DelayFetcher:
	extends "res://tests/fake_fetcher.gd"
	var delay := false

	func get_json(url: String) -> Dictionary:
		if delay:
			await Engine.get_main_loop().process_frame
		return super.get_json(url)


static func plugin_cfg(version: String) -> String:
	return "[plugin]\n\nname=\"addonkit\"\nversion=\"%s\"\nscript=\"plugin.gd\"\n" % version


## A codeload snapshot of the repo at `tag`, with addons/addonkit at `version`.
static func snapshot(dir: String, tag: String, version: String) -> PackedByteArray:
	var top := "ss-godot-addonkit-%s/" % tag
	var path := dir + "/" + tag + ".zip"
	ZipBuilder.build(path, {
		top + "README.md": "addonkit",
		top + "project.godot": "config_version=5\n",
		top + "addons/addonkit/plugin.cfg": plugin_cfg(version),
		top + "addons/addonkit/plugin.gd": "extends EditorPlugin\n",
		top + "addons/addonkit/version.txt": version,
	})
	return FileAccess.get_file_as_bytes(path)


## A zip with no plugin.cfg anywhere.
static func bad_zip(dir: String) -> PackedByteArray:
	var path := dir + "/bad.zip"
	ZipBuilder.build(path, {"ss-godot-addonkit/README.md": "broken"})
	return FileAccess.get_file_as_bytes(path)


## A zip of arbitrary {in-zip path: text} entries; returns its bytes.
static func zip_of(dir: String, file: String, files: Dictionary) -> PackedByteArray:
	var path := dir + "/" + file
	ZipBuilder.build(path, files)
	return FileAccess.get_file_as_bytes(path)


static func world(suite, id: String) -> Dictionary:
	var root: String = suite.tmp_dir("su_" + id)
	var src: String = suite.tmp_dir("su_" + id + "_src")
	var f := DelayFetcher.new()
	var listed := []
	for t in TAGS:
		listed.append({"name": t})
		f.routes[CODELOAD + t] = {"status": 200, "bytes": snapshot(src, t, t.trim_prefix("addonkit-v"))}
	f.routes[TAGS_URL] = {"status": 200, "data": listed}
	var addons := root + "/addons"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(addons + "/addonkit"))
	_write(addons + "/addonkit/plugin.cfg", plugin_cfg("0.1.0"))
	_write(addons + "/addonkit/version.txt", "0.1.0")
	_write(addons + "/addonkit/old_only.txt", "only in 0.1.0")
	_write(root + "/addonkit.cfg", CFG_TEXT)
	_write(root + "/addonkit.lock", LOCK_TEXT)
	_write(root + "/project.godot", "config_version=5\n")
	var w := {"f": f, "root": root, "addons": addons, "src": src,
		"staging": suite.tmp_dir("su_" + id + "_staging")}
	w["su"] = make(w, f)
	return w


static func make(w: Dictionary, fetcher):
	return SelfUpdate.new(fetcher, w.addons, w.staging)


static func text(path: String) -> String:
	return FileAccess.get_file_as_string(path) if FileAccess.file_exists(path) else "<absent>"


static func _write(path: String, content: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(content)
	f.close()
