extends RefCounted
## Shared fake GitHub world for facade-level tests: monorepo acme/kit with
##   dialogue 1.0.0 (codeload), dialogue 1.1.0 (release asset), event-bus 0.1.0
##   (codeload); dialogue declares event-bus ^0.1.0.
## Usage: var w := KitWorld.world(self, "id") from a suite test; w has
## {f: FakeFetcher, root, staging, cache, ak: facade}.

const Addonkit = preload("res://addons/addonkit/core/addonkit.gd")
const ConfigIO = preload("res://addons/addonkit/core/config_io.gd")
const FakeFetcher = preload("res://tests/fake_fetcher.gd")
const ZipBuilder = preload("res://tests/zip_builder.gd")

const API := "https://api.github.com/repos/acme/kit/"
const SRC := "github:acme/kit"
const CODELOAD := "https://codeload.github.com/acme/kit/zip/refs/tags/"
const ASSET_URL := "https://github.com/acme/kit/releases/download/dialogue-v1.1.0/dialogue-v1.1.0.zip"
const DIALOGUE_DEPS := "[dependencies]\nevent-bus={\"source\": \"github:acme/kit\", \"version\": \"^0.1.0\"}\n"
const TAGS := ["dialogue-v1.0.0", "dialogue-v1.1.0", "event-bus-v0.1.0"]


static func plugin(name: String, deps: String) -> String:
	return "[plugin]\nname=\"%s\"\nscript=\"plugin.gd\"\n\n%s" % [name, deps]


static func zip(path: String, files: Dictionary) -> PackedByteArray:
	ZipBuilder.build(path, files)
	return FileAccess.get_file_as_bytes(path)


## A codeload snapshot of the monorepo at `tag`: both addons, the tagged one at
## `version`. version.txt tells the tests which version got installed.
static func snapshot(dir: String, tag: String) -> PackedByteArray:
	var top := "kit-%s/" % tag
	var dv := tag.trim_prefix("dialogue-v") if tag.begins_with("dialogue-v") else "1.0.0"
	var ev := tag.trim_prefix("event-bus-v") if tag.begins_with("event-bus-v") else "0.1.0"
	return zip(dir + "/" + tag + ".zip", {
		top + "README.md": "kit",
		top + "addons/dialogue/plugin.cfg": plugin("dialogue", DIALOGUE_DEPS),
		top + "addons/dialogue/version.txt": dv,
		top + "addons/event-bus/plugin.cfg": plugin("event-bus", ""),
		top + "addons/event-bus/version.txt": ev,
	})


## suite: the running test suite (for tmp_dir).
static func world(suite, id: String, extra_tags: Array = []) -> Dictionary:
	var root: String = suite.tmp_dir("ak_" + id)
	var src: String = suite.tmp_dir("ak_" + id + "_src")
	var f := FakeFetcher.new()
	var tags: Array = TAGS + extra_tags
	var listed := []
	for t in tags:
		listed.append({"name": t})
		f.routes[CODELOAD + t] = {"status": 200, "bytes": snapshot(src, t)}
	f.routes[API + "tags?per_page=100&page=1"] = {"status": 200, "data": listed}
	f.routes[API + "releases/tags/dialogue-v1.1.0"] = {"status": 200, "data": {"assets": [
		{"name": "dialogue-v1.1.0.zip", "browser_download_url": ASSET_URL}]}}
	f.routes[ASSET_URL] = {"status": 200, "bytes": zip(src + "/asset.zip", {
		"dialogue/plugin.cfg": plugin("dialogue", DIALOGUE_DEPS),
		"dialogue/version.txt": "1.1.0",
	})}
	var w := {"f": f, "root": root,
		"staging": suite.tmp_dir("ak_" + id + "_staging"), "cache": suite.tmp_dir("ak_" + id + "_cache")}
	w["ak"] = make_kit(w)
	return w


## A fresh facade over the world's fetcher, project root, staging and cache.
static func make_kit(w: Dictionary):
	var ak = Addonkit.new(w.f, w.root)
	ak.staging_root = w.staging
	ak.cache_root = w.cache
	ak.save_project_settings = false
	return ak


static func manifest(w: Dictionary, deps: Dictionary) -> void:
	for n in deps:
		ConfigIO.write_manifest_entry(w.root + "/addonkit.cfg", n, {"source": SRC, "version": deps[n]})


static func installed(w: Dictionary, name: String) -> String:
	var p: String = w.root + "/addons/" + name + "/version.txt"
	return FileAccess.get_file_as_string(p) if FileAccess.file_exists(p) else "<none>"


static func text(path: String) -> String:
	return FileAccess.get_file_as_string(path) if FileAccess.file_exists(path) else "<absent>"


## Sets up a run that removes and installs at once: addonkit.lock manages only
## "ghost" (a folder with a plugin.cfg) and the manifest asks for dialogue, so
## the next install swaps in dialogue + event-bus, then calls before_remove
## with ["ghost"] before the enable list is built. Tests use that hook to make
## a freshly installed folder lose its plugin.cfg.
static func ghost_run(w: Dictionary) -> void:
	var dir: String = w.root + "/addons/ghost"
	DirAccess.make_dir_recursive_absolute(dir)
	var f := FileAccess.open(dir + "/plugin.cfg", FileAccess.WRITE)
	f.store_string(plugin("ghost", ""))
	f.close()
	ConfigIO.write_lock(w.root + "/addonkit.lock", {"ghost": {
		"version": "1.0.0", "source": SRC, "tag": "ghost-v1.0.0",
		"url": "https://codeload.github.com/acme/kit/zip/refs/tags/ghost-v1.0.0",
		"sha256": "00", "path": "", "requested_by": ["root"]}})
	manifest(w, {"dialogue": "^1.0.0"})
