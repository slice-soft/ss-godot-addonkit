extends "res://tests/suite.gd"
## End to end over a fake GitHub monorepo acme/kit:
##   dialogue 1.0.0 (codeload), dialogue 1.1.0 (release asset), event-bus 0.1.0
##   (codeload); dialogue declares event-bus ^0.1.0.

const Addonkit = preload("res://addons/addonkit/core/addonkit.gd")
const ConfigIO = preload("res://addons/addonkit/core/config_io.gd")
const Installer = preload("res://addons/addonkit/core/installer.gd")
const FakeFetcher = preload("res://tests/fake_fetcher.gd")
const ZipBuilder = preload("res://tests/zip_builder.gd")

const API := "https://api.github.com/repos/acme/kit/"
const SRC := "github:acme/kit"
const CODELOAD := "https://codeload.github.com/acme/kit/zip/refs/tags/"
const ASSET_URL := "https://github.com/acme/kit/releases/download/dialogue-v1.1.0/dialogue-v1.1.0.zip"
const DIALOGUE_DEPS := "[dependencies]\nevent-bus={\"source\": \"github:acme/kit\", \"version\": \"^0.1.0\"}\n"
const TAGS := ["dialogue-v1.0.0", "dialogue-v1.1.0", "event-bus-v0.1.0"]
const ENABLED := "editor_plugins/enabled"


func _plugin(name: String, deps: String) -> String:
	return "[plugin]\nname=\"%s\"\nscript=\"plugin.gd\"\n\n%s" % [name, deps]


func _zip(path: String, files: Dictionary) -> PackedByteArray:
	ZipBuilder.build(path, files)
	return FileAccess.get_file_as_bytes(path)


## A codeload snapshot of the monorepo at `tag`: both addons, the tagged one at
## `version`. version.txt tells the tests which version got installed.
func _snapshot(dir: String, tag: String) -> PackedByteArray:
	var top := "kit-%s/" % tag
	var dv := tag.trim_prefix("dialogue-v") if tag.begins_with("dialogue-v") else "1.0.0"
	var ev := tag.trim_prefix("event-bus-v") if tag.begins_with("event-bus-v") else "0.1.0"
	return _zip(dir + "/" + tag + ".zip", {
		top + "README.md": "kit",
		top + "addons/dialogue/plugin.cfg": _plugin("dialogue", DIALOGUE_DEPS),
		top + "addons/dialogue/version.txt": dv,
		top + "addons/event-bus/plugin.cfg": _plugin("event-bus", ""),
		top + "addons/event-bus/version.txt": ev,
	})


func _world(id: String, extra_tags: Array = []) -> Dictionary:
	var root := tmp_dir("ak_" + id)
	var src := tmp_dir("ak_" + id + "_src")
	var f := FakeFetcher.new()
	var tags: Array = TAGS + extra_tags
	var listed := []
	for t in tags:
		listed.append({"name": t})
		f.routes[CODELOAD + t] = {"status": 200, "bytes": _snapshot(src, t)}
	f.routes[API + "tags?per_page=100&page=1"] = {"status": 200, "data": listed}
	f.routes[API + "releases/tags/dialogue-v1.1.0"] = {"status": 200, "data": {"assets": [
		{"name": "dialogue-v1.1.0.zip", "browser_download_url": ASSET_URL}]}}
	f.routes[ASSET_URL] = {"status": 200, "bytes": _zip(src + "/asset.zip", {
		"dialogue/plugin.cfg": _plugin("dialogue", DIALOGUE_DEPS),
		"dialogue/version.txt": "1.1.0",
	})}
	var ak = Addonkit.new(f, root)
	ak.staging_root = tmp_dir("ak_" + id + "_staging")
	ak.cache_root = tmp_dir("ak_" + id + "_cache")
	ak.save_project_settings = false
	return {"f": f, "root": root, "ak": ak}


func _manifest(w: Dictionary, deps: Dictionary) -> void:
	for n in deps:
		ConfigIO.write_manifest_entry(w.root + "/addonkit.cfg", n, {"source": SRC, "version": deps[n]})


func _installed(w: Dictionary, name: String) -> String:
	var p: String = w.root + "/addons/" + name + "/version.txt"
	return FileAccess.get_file_as_string(p) if FileAccess.file_exists(p) else "<none>"


func _lock(w: Dictionary) -> Dictionary:
	return ConfigIO.read_lock(w.root + "/addonkit.lock").entries


func _text(path: String) -> String:
	return FileAccess.get_file_as_string(path) if FileAccess.file_exists(path) else "<absent>"


func _count(f, url: String) -> int:
	var n := 0
	for c in f.calls:
		if c == url:
			n += 1
	return n


func _has_msg(res: Dictionary, needle: String) -> bool:
	for m in res.messages:
		if String(m).contains(needle):
			return true
	return false


## Remembers editor_plugins/enabled so every test restores it.
var _enabled_had := false
var _enabled_was = null


func _save_enabled() -> void:
	_enabled_had = ProjectSettings.has_setting(ENABLED)
	_enabled_was = ProjectSettings.get_setting(ENABLED) if _enabled_had else null


func _restore_enabled() -> void:
	ProjectSettings.set_setting(ENABLED, _enabled_was if _enabled_had else null)


func _install(w: Dictionary, frozen: bool = false) -> Dictionary:
	_save_enabled()
	var r: Dictionary = await w.ak.install(frozen)
	_restore_enabled()
	return r


func test_install_resolves_subdependency() -> void:
	var w := _world("sub")
	_manifest(w, {"dialogue": "^1.0.0"})
	var r: Dictionary = await _install(w)
	check(r.ok, "ok " + str(r.error))
	check_eq(_installed(w, "dialogue"), "1.0.0", "dialogue 1.0.0")
	check_eq(_installed(w, "event-bus"), "0.1.0", "event-bus 0.1.0")
	var lock := _lock(w)
	check_eq(lock.keys().size(), 2, "two lock entries")
	check_eq(lock.dialogue.version, "1.0.0", "locked dialogue")
	check_eq(lock.dialogue.requested_by, ["<root>"], "dialogue requested_by")
	check_eq(lock["event-bus"].requested_by, ["dialogue"], "event-bus requested_by")
	check_eq(lock.dialogue.url, CODELOAD + "dialogue-v1.0.0", "codeload url")
	check_eq(lock.dialogue.path, "kit-dialogue-v1.0.0/addons/dialogue/", "in-zip path")
	check_eq(lock.dialogue.source, SRC, "source")
	check(String(lock.dialogue.sha256).length() == 64, "sha256 recorded")
	check(_has_msg(r, "installed dialogue 1.0.0"), "message installed dialogue")
	check(_has_msg(r, "installed event-bus 0.1.0"), "message installed event-bus")
	var again: Dictionary = await _install(w)
	check(again.ok, "second install ok")
	check(_has_msg(again, "dialogue 1.0.0 up to date"), "up to date message")


func test_install_from_lock_is_exact() -> void:
	var w := _world("exact")
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	var r: Dictionary = await _install(w)
	check(r.ok, "ok")
	check_eq(_installed(w, "dialogue"), "1.0.0", "still 1.0.0 although 1.1.0 exists")
	# A lock at 1.1.0 must be honored even though min mode would pick 1.0.0.
	await w.ak.update("dialogue")
	Installer.remove_tree(w.root + "/addons")
	w.f.calls.clear()
	r = await _install(w)
	check(r.ok, "reinstall from lock ok " + str(r.error))
	check_eq(_installed(w, "dialogue"), "1.1.0", "lock's 1.1.0 installed")
	check_eq(_installed(w, "event-bus"), "0.1.0", "event-bus restored")
	check_eq(_count(w.f, API + "tags?per_page=100&page=1"), 0, "no resolution (no tag listing)")


func test_update_moves_within_range() -> void:
	var w := _world("upd")
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	_save_enabled()
	var r: Dictionary = await w.ak.update()
	_restore_enabled()
	check(r.ok, "ok " + str(r.error))
	check_eq(_installed(w, "dialogue"), "1.1.0", "dialogue 1.1.0")
	check_eq(_lock(w).dialogue.version, "1.1.0", "locked 1.1.0")
	check_eq(_lock(w).dialogue.url, ASSET_URL, "release asset url")
	check_eq(_lock(w).dialogue.path, "dialogue/", "asset path")
	check(_has_msg(r, "updated dialogue 1.0.0 -> 1.1.0"), "updated message")


func test_remove_drops_orphans() -> void:
	var w := _world("rm")
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	var r: Dictionary = await w.ak.remove("dialogue")
	check(r.ok, "ok " + str(r.error))
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(w.root + "/addons/dialogue")), "dialogue gone")
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(w.root + "/addons/event-bus")), "event-bus gone")
	check_eq(_lock(w).size(), 0, "lock empty")
	check(FileAccess.file_exists(w.root + "/addonkit.lock"), "lock still written")
	check(_has_msg(r, "removed event-bus"), "removed message")
	check(not ConfigIO.read_deps(w.root + "/addonkit.cfg").deps.has("dialogue"), "manifest entry gone")


func test_remove_keeps_required_and_rejects_unknown() -> void:
	var w := _world("rmreq")
	_manifest(w, {"dialogue": "^1.0.0", "event-bus": "^0.1.0"})
	await _install(w)
	check_eq(_lock(w)["event-bus"].requested_by, ["<root>", "dialogue"], "both request event-bus")
	var r: Dictionary = await w.ak.remove("event-bus")
	check(r.ok, "ok " + str(r.error))
	check(_has_msg(r, "event-bus is still required by dialogue"), "still required message")
	check_eq(_installed(w, "event-bus"), "0.1.0", "event-bus kept")
	check_eq(_lock(w)["event-bus"].requested_by, ["dialogue"], "only dialogue now")
	r = await w.ak.remove("nope")
	check(not r.ok, "unknown fails")
	check(r.error.contains("nope") and r.error.contains("dialogue"), "names it and lists manifest: " + r.error)
	_manifest(w, {"event-bus": "^0.1.0"})
	var man := _text(w.root + "/addonkit.cfg")
	w.f.routes[API + "tags?per_page=100&page=1"] = {"status": 500}
	r = await w.ak.remove("dialogue")
	check(not r.ok, "remove fails when GitHub is down")
	check_eq(_text(w.root + "/addonkit.cfg"), man, "manifest entry restored")
	check_eq(_installed(w, "dialogue"), "1.0.0", "dialogue still installed")


func test_why() -> void:
	var w := _world("why")
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	var r: Dictionary = await w.ak.why("event-bus")
	check(r.ok, "ok")
	check(_has_msg(r, "dialogue") and _has_msg(r, "<root>"), "mentions dialogue and <root>")
	check_eq(r.messages, PackedStringArray(["<root> -> dialogue -> event-bus"]), "chain")
	r = await w.ak.why("ghost")
	check(not r.ok and r.error.contains("ghost"), "unknown name errors")


func test_outdated() -> void:
	var w := _world("outd")
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	var before := _text(w.root + "/addonkit.lock")
	w.f.byte_calls.clear()
	var r: Dictionary = await w.ak.outdated()
	check(r.ok, "ok " + str(r.error))
	check_eq(r.messages, PackedStringArray(["dialogue 1.0.0 -> 1.1.0"]), "dialogue outdated")
	check_eq(w.f.byte_calls.size(), 0, "outdated downloads nothing")
	check_eq(_text(w.root + "/addonkit.lock"), before, "read-only")
	await w.ak.update()
	r = await w.ak.outdated()
	check_eq(r.messages, PackedStringArray(["all addons are up to date"]), "up to date")


func test_outdated_reads_tags_only() -> void:
	var w := _world("outdtags", ["dialogue-v2.0.0", "event-bus-v0.1.1"])
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	# Drop every archive so a download would fail the command.
	for url in w.f.routes.keys():
		if not String(url).begins_with(API):
			w.f.routes.erase(url)
	Installer.remove_tree(w.ak.cache_root)
	w.f.byte_calls.clear()
	var r: Dictionary = await w.ak.outdated()
	check(r.ok, "ok " + str(r.error))
	check_eq(r.messages, PackedStringArray([
		"dialogue 1.0.0 -> 1.1.0 (latest 2.0.0, outside range ^1.0.0)",
		"event-bus 0.1.0 -> 0.1.1"]), "wanted, latest and transitive lines")
	check_eq(w.f.byte_calls.size(), 0, "zero downloads")


func test_frozen_rejects_checksum_mismatch() -> void:
	var w := _world("frzsha")
	_manifest(w, {"dialogue": "^1.0.0"})
	var missing: Dictionary = await _install(w, true)
	check(not missing.ok, "missing lock fails")
	check(missing.error.contains("addonkit.lock not found"), "missing lock message")
	check(not FileAccess.file_exists(w.root + "/addonkit.lock"), "no lock written")
	await _install(w)
	var cfg := ConfigFile.new()
	cfg.load(w.root + "/addonkit.lock")
	cfg.set_value("event-bus", "sha256", "".lpad(64, "0"))
	cfg.save(w.root + "/addonkit.lock")
	var lock_before := _text(w.root + "/addonkit.lock")
	var marker: String = w.root + "/addons/dialogue/marker.txt"
	var mf := FileAccess.open(marker, FileAccess.WRITE)
	mf.store_string("m")
	mf.close()
	var r: Dictionary = await _install(w, true)
	check(not r.ok, "fails")
	check(r.error.contains("event-bus") and r.error.contains("checksum"), "names addon and checksum: " + r.error)
	check(FileAccess.file_exists(marker), "dialogue folder untouched")
	check_eq(_installed(w, "event-bus"), "0.1.0", "event-bus untouched")
	check_eq(_text(w.root + "/addonkit.lock"), lock_before, "lock unchanged")


func test_frozen_rejects_manifest_drift() -> void:
	var w := _world("frzdrift")
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	_manifest(w, {"dialogue": "^1.1.0"})
	var before := _text(w.root + "/addonkit.lock")
	var r: Dictionary = await _install(w, true)
	check(not r.ok, "fails")
	check(r.error.contains("dialogue") and r.error.contains("without --frozen"), "names drift and next step: " + r.error)
	check_eq(_text(w.root + "/addonkit.lock"), before, "lock unchanged")
	check_eq(_installed(w, "dialogue"), "1.0.0", "folder unchanged")


func test_plugins_enabled() -> void:
	var w := _world("plug")
	_manifest(w, {"dialogue": "^1.0.0"})
	_save_enabled()
	var r: Dictionary = await w.ak.install()
	var now := PackedStringArray(ProjectSettings.get_setting(ENABLED, PackedStringArray()))
	_restore_enabled()
	check(r.ok, "ok")
	check(now.has(w.root + "/addons/dialogue/plugin.cfg"), "dialogue enabled")
	check(now.has(w.root + "/addons/event-bus/plugin.cfg"), "event-bus enabled")


func test_add_installs_and_failure_restores_manifest() -> void:
	var w := _world("add")
	var r: Dictionary = await w.ak.add("dialogue", SRC, "^1.0.0", false)
	check(r.ok, "add ok " + str(r.error))
	check_eq(_installed(w, "event-bus"), "0.1.0", "subdependency installed")
	check_eq(ConfigIO.read_deps(w.root + "/addonkit.cfg").deps.dialogue.version, "^1.0.0", "manifest entry")
	var man := _text(w.root + "/addonkit.cfg")
	var lock := _text(w.root + "/addonkit.lock")
	r = await w.ak.add("ghost", SRC, "^1.0.0", false)
	check(not r.ok, "ghost fails")
	check(r.error.contains("ghost"), "names ghost")
	check_eq(_text(w.root + "/addonkit.cfg"), man, "manifest restored")
	check_eq(_text(w.root + "/addonkit.lock"), lock, "lock unchanged")
	r = await w.ak.add("dialogue", SRC, "^9.0.0", false)
	check(not r.ok, "bad range for existing entry fails")
	check_eq(_text(w.root + "/addonkit.cfg"), man, "previous entry restored")
	for bad in ["../x", "a/b", ""]:
		r = await w.ak.add(bad, SRC, "*", false)
		check(not r.ok, "invalid name '%s' rejected" % bad)
	r = await w.ak.add("x", "gitlab:a/b", "*", false)
	check(not r.ok and r.error.contains("github:"), "invalid source rejected")
	check_eq(_text(w.root + "/addonkit.cfg"), man, "manifest untouched by rejects")


func test_add_without_range_uses_latest() -> void:
	var w := _world("add_latest")
	var r: Dictionary = await w.ak.add("dialogue", SRC, "", false)
	check(r.ok, "add ok " + str(r.error))
	check_eq(ConfigIO.read_deps(w.root + "/addonkit.cfg").deps.dialogue.version, "^1.1.0", "manifest locks ^latest")
	check_eq(_installed(w, "dialogue"), "1.1.0", "latest installed")


func test_add_without_range_no_release() -> void:
	var w := _world("add_norelease")
	w.f.routes[API + "tags?per_page=100&page=1"] = {"status": 200, "data": [{"name": "pre-v1.0.0-beta.1"}]}
	var r: Dictionary = await w.ak.add("pre", SRC, "", false)
	check(not r.ok, "fails")
	check(r.error.contains("no released version"), "error: " + str(r.error))
	check(not FileAccess.file_exists(w.root + "/addonkit.cfg"), "no manifest written")


func test_add_unmanaged_folder_needs_adopt() -> void:
	var w := _world("adopt")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(w.root + "/addons/event-bus"))
	var f := FileAccess.open(w.root + "/addons/event-bus/mine.gd", FileAccess.WRITE)
	f.store_string("mine")
	f.close()
	var r: Dictionary = await w.ak.add("dialogue", SRC, "^1.0.0", false)
	check(not r.ok, "refused")
	check(r.error.contains("event-bus") and r.error.contains("--adopt"), "names folder and next step: " + r.error)
	check_eq(_installed(w, "dialogue"), "<none>", "nothing installed")
	check(FileAccess.file_exists(w.root + "/addons/event-bus/mine.gd"), "user folder intact")
	check(not FileAccess.file_exists(w.root + "/addonkit.lock"), "no lock")
	check_eq(_text(w.root + "/addonkit.cfg"), "<absent>", "manifest restored to absent")
	r = await w.ak.add("event-bus", SRC, "^0.1.0", true)
	check(r.ok, "adopt ok " + str(r.error))
	check_eq(_installed(w, "event-bus"), "0.1.0", "adopted")
	check(not FileAccess.file_exists(w.root + "/addons/event-bus/mine.gd"), "replaced")


func test_update_one_keeps_others() -> void:
	var w := _world("upd1", ["event-bus-v0.1.1"])
	_manifest(w, {"dialogue": "^1.0.0", "event-bus": "^0.1.0"})
	await _install(w)
	check_eq(_installed(w, "event-bus"), "0.1.0", "event-bus min")
	var r: Dictionary = await w.ak.update("event-bus")
	check(r.ok, "ok " + str(r.error))
	check_eq(_installed(w, "event-bus"), "0.1.1", "event-bus updated")
	check_eq(_installed(w, "dialogue"), "1.0.0", "dialogue not upgraded")
	r = await w.ak.update("dialogue")
	check(r.ok, "ok " + str(r.error))
	check_eq(_installed(w, "dialogue"), "1.1.0", "dialogue updated")
	check_eq(_lock(w)["event-bus"].version, "0.1.1", "event-bus not downgraded")
	check(_has_msg(r, "event-bus 0.1.1 up to date"), "unchanged pick is skipped: " + str(r.messages))
	r = await w.ak.update("nope")
	check(not r.ok and r.error.contains("nope"), "unknown name errors")


func test_corrupt_lock_fails_everything() -> void:
	var w := _world("corrupt")
	_manifest(w, {"dialogue": "^1.0.0"})
	var lf := FileAccess.open(w.root + "/addonkit.lock", FileAccess.WRITE)
	lf.store_string("[dialogue]\nversion=\"1.0.0\"\n")
	lf.close()
	var man := _text(w.root + "/addonkit.cfg")
	var lock := _text(w.root + "/addonkit.lock")
	var results: Array = [
		await _install(w), await _install(w, true), await w.ak.update(), await w.ak.update("dialogue"),
		await w.ak.add("event-bus", SRC, "^0.1.0", false), await w.ak.remove("dialogue"),
		await w.ak.why("dialogue"), await w.ak.outdated()]
	for i in results.size():
		check(not results[i].ok, "command %d fails" % i)
		check(String(results[i].error).contains("missing key"), "command %d reports lock error: %s" % [i, results[i].error])
	check_eq(_text(w.root + "/addonkit.cfg"), man, "manifest unchanged")
	check_eq(_text(w.root + "/addonkit.lock"), lock, "lock unchanged")
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(w.root + "/addons")), "no addons written")
	check_eq(w.f.calls.size(), 0, "no network")


func test_bytes_downloaded_once_per_url() -> void:
	var w := _world("once")
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	check_eq(_count(w.f, CODELOAD + "dialogue-v1.0.0"), 1, "dialogue zip once")
	check_eq(_count(w.f, CODELOAD + "event-bus-v0.1.0"), 1, "event-bus zip once")
	w.ak.cache_root = tmp_dir("ak_once_cache2")
	w.f.calls.clear()
	await w.ak.update()
	check_eq(_count(w.f, ASSET_URL), 1, "asset zip once in update")


func test_phase2_failure_names_swapped_and_command() -> void:
	var w := _world("p2", ["event-bus-v0.1.1"])
	_manifest(w, {"dialogue": "^1.0.0", "event-bus": "^0.1.0"})
	await _install(w)
	# event-bus 0.1.1 has a readable plugin.cfg (resolve and verify pass) but an
	# unsafe entry, so its extract fails after dialogue was already swapped.
	var top := "kit-event-bus-v0.1.1/"
	w.f.routes[CODELOAD + "event-bus-v0.1.1"] = {"status": 200, "bytes": _zip(w.root + "_src/bad.zip", {
		top + "addons/event-bus/plugin.cfg": _plugin("event-bus", ""),
		top + "addons/event-bus/../../evil.gd": "evil",
	})}
	var lock := _text(w.root + "/addonkit.lock")
	_save_enabled()
	var r: Dictionary = await w.ak.update()
	_restore_enabled()
	check(not r.ok, "fails")
	check(r.error.contains("event-bus"), "names the failing addon: " + r.error)
	check(r.error.contains("Kept from this run: dialogue 1.1.0."), "names the swapped addon: " + r.error)
	check(r.error.count("swapped") <= 1, "no repeated 'swapped': " + r.error)
	check(r.error.contains("re-run `update`"), "names the command")
	check_eq(_text(w.root + "/addonkit.lock"), lock, "lock unchanged")
	check_eq(_installed(w, "dialogue"), "1.1.0", "dialogue swapped")
	check_eq(_installed(w, "event-bus"), "0.1.0", "event-bus intact")


func test_add_locked_transitive_becomes_root() -> void:
	var w := _world("addtrans")
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	var r: Dictionary = await w.ak.add("event-bus", SRC, "^0.1.0", false)
	check(r.ok, "ok " + str(r.error))
	check_eq(_lock(w)["event-bus"].requested_by, ["<root>", "dialogue"], "<root> recorded")
	r = await w.ak.why("event-bus")
	check_eq(r.messages, PackedStringArray(["<root> -> dialogue -> event-bus", "<root> -> event-bus"]), "why shows both paths")


func _project(w: Dictionary, enabled: Array) -> String:
	var pg: String = w.root + "/project.godot"
	var f := FileAccess.open(pg, FileAccess.WRITE)
	f.store_string("; keep\nconfig_version=5\n\n[application]\n\nconfig/name=\"t\"\n\n[editor_plugins]\n\nenabled=%s\n" % var_to_str(PackedStringArray(enabled)))
	f.close()
	return pg


func test_fresh_clone_leaves_project_file() -> void:
	var w := _world("clone")
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	Installer.remove_tree(w.root + "/addons")
	var listed := [w.root + "/addons/dialogue/plugin.cfg", w.root + "/addons/event-bus/plugin.cfg"]
	var pg := _project(w, listed)
	var before := _text(pg)
	w.ak.save_project_settings = true
	_save_enabled()
	ProjectSettings.set_setting(ENABLED, PackedStringArray())
	var r: Dictionary = await w.ak.install()
	var now := PackedStringArray(ProjectSettings.get_setting(ENABLED, PackedStringArray()))
	_restore_enabled()
	check(r.ok, "ok " + str(r.error))
	check_eq(_installed(w, "dialogue"), "1.0.0", "dialogue files restored")
	check_eq(_installed(w, "event-bus"), "0.1.0", "event-bus files restored")
	check_eq(_text(pg), before, "project.godot byte-identical")
	check_eq(now, PackedStringArray(), "locked addons not enabled in memory either")


func test_disabled_plugin_stays_disabled() -> void:
	var w := _world("plugoff")
	var pg := _project(w, ["res://addons/user/plugin.cfg"])
	w.ak.save_project_settings = true
	_manifest(w, {"dialogue": "^1.0.0"})
	var r: Dictionary = await _install(w)
	check(r.ok, "first install ok " + str(r.error))
	var eb: String = w.root + "/addons/event-bus/plugin.cfg"
	var dl: String = w.root + "/addons/dialogue/plugin.cfg"
	check(_text(pg).contains(dl) and _text(pg).contains(eb), "new addons enabled on first install")
	# The user disables dialogue.
	_project(w, ["res://addons/user/plugin.cfg", eb])
	var disabled := _text(pg)
	Installer.remove_tree(w.root + "/addons/dialogue")
	_save_enabled()
	ProjectSettings.set_setting(ENABLED, PackedStringArray(["res://addons/user/plugin.cfg", eb]))
	r = await w.ak.install()
	var now := PackedStringArray(ProjectSettings.get_setting(ENABLED, PackedStringArray()))
	_restore_enabled()
	check(r.ok and _has_msg(r, "installed dialogue 1.0.0"), "reinstall ok " + str(r.error))
	check_eq(_text(pg), disabled, "install keeps dialogue disabled")
	check(not now.has(dl), "not enabled in memory after install")
	_save_enabled()
	ProjectSettings.set_setting(ENABLED, PackedStringArray(["res://addons/user/plugin.cfg", eb]))
	r = await w.ak.update()
	now = PackedStringArray(ProjectSettings.get_setting(ENABLED, PackedStringArray()))
	_restore_enabled()
	check(r.ok and _has_msg(r, "updated dialogue 1.0.0 -> 1.1.0"), "update ok " + str(r.error))
	check_eq(_text(pg), disabled, "update keeps dialogue disabled")
	check(not now.has(dl), "not enabled in memory after update")


func test_update_download_403_keeps_install() -> void:
	var w := _world("u403")
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	var lock := _text(w.root + "/addonkit.lock")
	w.f.routes[ASSET_URL] = {"status": 403}
	var r: Dictionary = await w.ak.update()
	check(not r.ok, "fails")
	check(r.error.contains(ASSET_URL + " returned 403"), "plain 403 names the url: " + r.error)
	check(not r.error.contains("GITHUB_TOKEN"), "no token hint for a download: " + r.error)
	check_eq(_installed(w, "dialogue"), "1.0.0", "old folder intact")
	check_eq(_text(w.root + "/addonkit.lock"), lock, "lock unchanged")


func test_plugin_list_in_project_file() -> void:
	var w := _world("plugfile")
	var pg: String = w.root + "/project.godot"
	var original := "; Engine configuration file.\n; keep this comment\nconfig_version=5\n\n[application]\n\nconfig/name=\"t\"\nconfig/features=PackedStringArray(\"4.3\")\n\n[editor_plugins]\n\nenabled=PackedStringArray(\"res://addons/user/plugin.cfg\")\n\n[rendering]\n\nrenderer/rendering_method=\"gl_compatibility\"\n"
	var f := FileAccess.open(pg, FileAccess.WRITE)
	f.store_string(original)
	f.close()
	w.ak.save_project_settings = true
	_manifest(w, {"dialogue": "^1.0.0"})
	_save_enabled()
	var r: Dictionary = await w.ak.install()
	_restore_enabled()
	check(r.ok, "install ok " + str(r.error))
	var after := _text(pg)
	var expected := original.replace("enabled=PackedStringArray(\"res://addons/user/plugin.cfg\")",
		"enabled=PackedStringArray(\"res://addons/user/plugin.cfg\", \"%s/addons/dialogue/plugin.cfg\", \"%s/addons/event-bus/plugin.cfg\")" % [w.root, w.root])
	check_eq(after, expected, "only editor_plugins/enabled changed (features, comments kept)")
	_save_enabled()
	r = await w.ak.install()
	_restore_enabled()
	check(r.ok and _has_msg(r, "up to date"), "second install up to date")
	check_eq(_text(pg), after, "no write when nothing changed")
	_save_enabled()
	r = await w.ak.remove("dialogue")
	_restore_enabled()
	check(r.ok, "remove ok " + str(r.error))
	check_eq(_text(pg), original, "removed addons dropped from the plugin list, user entry kept")


func test_removed_plugins_dropped_in_memory() -> void:
	var w := _world("plugmem")
	_manifest(w, {"dialogue": "^1.0.0"})
	_save_enabled()
	ProjectSettings.set_setting(ENABLED, PackedStringArray(["res://addons/user/plugin.cfg"]))
	await w.ak.install()
	var r: Dictionary = await w.ak.remove("dialogue")
	var now := PackedStringArray(ProjectSettings.get_setting(ENABLED, PackedStringArray()))
	_restore_enabled()
	check(r.ok, "remove ok " + str(r.error))
	check_eq(now, PackedStringArray(["res://addons/user/plugin.cfg"]), "orphans dropped, user entry kept")


func test_phase2_failure_removes_addons_new_to_lock() -> void:
	var w := _world("p2new")
	_manifest(w, {"dialogue": "^1.0.0"})
	# event-bus 0.1.0 resolves (readable plugin.cfg) but cannot be extracted, so
	# it fails after dialogue, which is new to the lock, was already swapped in.
	var good: Dictionary = w.f.routes[CODELOAD + "event-bus-v0.1.0"]
	var top := "kit-event-bus-v0.1.0/"
	w.f.routes[CODELOAD + "event-bus-v0.1.0"] = {"status": 200, "bytes": _zip(w.root + "_src/bad.zip", {
		top + "addons/event-bus/plugin.cfg": _plugin("event-bus", ""),
		top + "addons/event-bus/../../evil.gd": "evil",
	})}
	var r: Dictionary = await _install(w)
	check(not r.ok, "fails")
	check(r.error.contains("event-bus"), "names the failing addon: " + r.error)
	check(r.error.contains("Removed again (new in this run): dialogue 1.0.0."), "names the rolled back addon: " + r.error)
	check(r.error.contains("re-run `install`"), "names the command: " + r.error)
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(w.root + "/addons/dialogue")), "new dialogue folder removed")
	check(not FileAccess.file_exists(w.root + "/addonkit.lock"), "no lock written")
	w.f.routes[CODELOAD + "event-bus-v0.1.0"] = good
	w.ak.cache_root = tmp_dir("ak_p2new_cache2")
	r = await _install(w)
	check(r.ok, "re-running the same command succeeds without --adopt: " + str(r.error))
	check_eq(_installed(w, "dialogue"), "1.0.0", "dialogue installed")
	check_eq(_installed(w, "event-bus"), "0.1.0", "event-bus installed")


func test_phase2_failure_keeps_adopted_folder() -> void:
	var w := _world("p2adopt")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(w.root + "/addons/dialogue"))
	var top := "kit-event-bus-v0.1.0/"
	w.f.routes[CODELOAD + "event-bus-v0.1.0"] = {"status": 200, "bytes": _zip(w.root + "_src/bad.zip", {
		top + "addons/event-bus/plugin.cfg": _plugin("event-bus", ""),
		top + "addons/event-bus/../../evil.gd": "evil",
	})}
	_save_enabled()
	var r: Dictionary = await w.ak.add("dialogue", SRC, "^1.0.0", true)
	_restore_enabled()
	check(not r.ok, "fails")
	check(r.error.contains("Kept from this run: dialogue 1.0.0."), "adopted addon is kept, not deleted: " + r.error)
	check_eq(_installed(w, "dialogue"), "1.0.0", "adopted folder holds the new files")


func test_invalid_dependency_name_from_upstream() -> void:
	for bad in ["../evil", "a/b", ".."]:
		var w := _world("baddep")
		var top := "kit-dialogue-v1.0.0/"
		w.f.routes[CODELOAD + "dialogue-v1.0.0"] = {"status": 200, "bytes": _zip(w.root + "_src/baddep.zip", {
			top + "addons/dialogue/plugin.cfg": _plugin("dialogue", "[dependencies]\n%s={\"source\": \"github:acme/kit\", \"version\": \"*\"}\n" % bad),
			top + "addons/dialogue/version.txt": "1.0.0",
		})}
		_manifest(w, {"dialogue": "^1.0.0"})
		var r: Dictionary = await _install(w)
		check(not r.ok, "%s: fails" % bad)
		check(r.error.contains("dialogue@1.0.0") and r.error.contains("\"%s\"" % bad), "%s: names requester@version and the bad name: %s" % [bad, r.error])
		check(r.error.contains("upstream"), "%s: points at the addon's plugin.cfg, not the user's files: %s" % [bad, r.error])
		check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(w.root + "/addons")), "%s: no folder changed" % bad)
		check(not FileAccess.file_exists(w.root + "/addonkit.lock"), "%s: no lock" % bad)


func _cache_file(w: Dictionary, url: String) -> String:
	return w.ak.cache_root.path_join(url.sha256_text() + ".zip")


func test_corrupt_cached_zip_is_downloaded_again() -> void:
	var w := _world("badcache")
	_manifest(w, {"dialogue": "^1.0.0"})
	var r: Dictionary = await _install(w)
	check(r.ok, "first install ok " + str(r.error))
	# Without a lock nothing knows the sha256, so the cache is read blind.
	DirAccess.remove_absolute(ProjectSettings.globalize_path(w.root + "/addonkit.lock"))
	Installer.remove_tree(w.root + "/addons")
	for url in [CODELOAD + "dialogue-v1.0.0", CODELOAD + "event-bus-v0.1.0"]:
		var path := _cache_file(w, url)
		var good := FileAccess.get_file_as_bytes(path)
		check(good.size() > 40, "cached zip present")
		var f := FileAccess.open(path, FileAccess.WRITE)
		f.store_buffer(good.slice(0, 40))
		f.close()
	w.f.calls.clear()
	r = await _install(w)
	check(r.ok, "install succeeds over a truncated cache: " + str(r.error))
	check_eq(_installed(w, "dialogue"), "1.0.0", "dialogue installed")
	check_eq(_installed(w, "event-bus"), "0.1.0", "event-bus installed")
	check_eq(_count(w.f, CODELOAD + "dialogue-v1.0.0"), 1, "dialogue downloaded once more")
	check_eq(_count(w.f, CODELOAD + "event-bus-v0.1.0"), 1, "event-bus downloaded once more")
	# A fresh download that is still bad fails with the normal error.
	DirAccess.remove_absolute(ProjectSettings.globalize_path(w.root + "/addonkit.lock"))
	Installer.remove_tree(w.root + "/addons")
	Installer.remove_tree(w.ak.cache_root)
	w.f.routes[CODELOAD + "dialogue-v1.0.0"] = {"status": 200, "bytes": "not a zip".to_utf8_buffer()}
	r = await _install(w)
	check(not r.ok and r.error.contains("cannot open archive"), "bad download still fails: " + str(r.error))


func test_prune_drops_cache_files_not_in_lock() -> void:
	var w := _world("prune")
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	var cache: String = w.ak.cache_root
	var junk := {"deadbeef.zip": "x", "notes.txt": "keep"}
	for n in junk:
		var f := FileAccess.open(cache.path_join(n), FileAccess.WRITE)
		f.store_string(junk[n])
		f.close()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(cache.path_join("sub")))
	var sf := FileAccess.open(cache.path_join("sub/x.zip"), FileAccess.WRITE)
	sf.store_string("x")
	sf.close()
	_save_enabled()
	var r: Dictionary = await w.ak.update()
	_restore_enabled()
	check(r.ok, "update ok " + str(r.error))
	check(FileAccess.file_exists(_cache_file(w, ASSET_URL)), "locked dialogue asset kept")
	check(FileAccess.file_exists(_cache_file(w, CODELOAD + "event-bus-v0.1.0")), "locked event-bus kept")
	check(not FileAccess.file_exists(_cache_file(w, CODELOAD + "dialogue-v1.0.0")), "replaced dialogue zip pruned")
	check(not FileAccess.file_exists(cache.path_join("deadbeef.zip")), "stale zip pruned")
	check(FileAccess.file_exists(cache.path_join("notes.txt")), "non-zip kept")
	check(FileAccess.file_exists(cache.path_join("sub/x.zip")), "no recursion")


func test_remove_deletes_folder_with_hidden_files() -> void:
	var w := _world("rmhidden")
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	for rel in [".DS_Store", ".hidden/x.txt", ".hidden/.DS_Store"]:
		var p: String = w.root + "/addons/dialogue/" + rel
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(p).get_base_dir())
		var f := FileAccess.open(p, FileAccess.WRITE)
		f.store_string("h")
		f.close()
	_save_enabled()
	var r: Dictionary = await w.ak.remove("dialogue")
	_restore_enabled()
	check(r.ok, "remove ok " + str(r.error))
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(w.root + "/addons/dialogue")), "dialogue folder gone")


func _edit_lock(w: Dictionary, name: String, keys: Dictionary) -> void:
	var cfg := ConfigFile.new()
	cfg.load(w.root + "/addonkit.lock")
	for k in keys:
		cfg.set_value(name, k, keys[k])
	cfg.save(w.root + "/addonkit.lock")


func test_outdated_locked_prerelease_is_not_downgraded() -> void:
	var w := _world("outdpre", ["dialogue-v2.0.0-rc.1"])
	_manifest(w, {"dialogue": "^2.0.0-rc.1"})
	var r: Dictionary = await _install(w)
	check(r.ok and _lock(w).dialogue.version == "2.0.0-rc.1", "root locked at the prerelease " + str(r.error))
	# A transitive dep locked at a prerelease the tag list has no release above.
	_edit_lock(w, "event-bus", {"version": "0.2.0-rc.1", "tag": "event-bus-v0.2.0-rc.1"})
	r = await w.ak.outdated()
	check(r.ok, "ok " + str(r.error))
	check_eq(r.messages, PackedStringArray(["all addons are up to date"]), "no no-op or downgrade lines")


func test_outdated_missing_tag_is_not_downgraded() -> void:
	var w := _world("outdmiss")
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	_edit_lock(w, "dialogue", {"version": "1.5.0", "tag": "dialogue-v1.5.0"})
	_edit_lock(w, "event-bus", {"version": "0.1.5", "tag": "event-bus-v0.1.5"})
	var r: Dictionary = await w.ak.outdated()
	check(r.ok, "ok " + str(r.error))
	check_eq(r.messages, PackedStringArray(["all addons are up to date"]), "a deleted upstream tag never suggests a downgrade")


func test_outdated_reports_listing_failure_and_continues() -> void:
	var w := _world("outdfail")
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	var cfg := ConfigFile.new()
	cfg.load(w.root + "/addonkit.lock")
	for k in cfg.get_section_keys("event-bus"):
		cfg.set_value("aaa", k, cfg.get_value("event-bus", k))
	cfg.set_value("aaa", "source", "github:acme/other")
	cfg.save(w.root + "/addonkit.lock")
	w.f.routes["https://api.github.com/repos/acme/other/tags?per_page=100&page=1"] = {"status": 500}
	var r: Dictionary = await w.ak.outdated()
	check(not r.ok, "fails overall")
	check_eq(r.messages.size(), 2, "one line per addon: " + str(r.messages))
	check(r.messages.size() == 2 and r.messages[0].begins_with("aaa: ") and r.messages[0].contains("500"), "names the failing addon first: " + str(r.messages))
	check(r.messages.size() == 2 and r.messages[1] == "dialogue 1.0.0 -> 1.1.0", "keeps going: " + str(r.messages))
	check(r.error.contains("aaa"), "error names it: " + r.error)


func test_adopt_keeps_plugin_state() -> void:
	var w := _world("adoptplug")
	var pg := _project(w, ["res://addons/user/plugin.cfg"])
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(w.root + "/addons/event-bus"))
	w.ak.save_project_settings = true
	var before := _text(pg)
	_save_enabled()
	ProjectSettings.set_setting(ENABLED, PackedStringArray(["res://addons/user/plugin.cfg"]))
	var r: Dictionary = await w.ak.add("event-bus", SRC, "^0.1.0", true)
	var now := PackedStringArray(ProjectSettings.get_setting(ENABLED, PackedStringArray()))
	_restore_enabled()
	check(r.ok, "adopt ok " + str(r.error))
	check_eq(_text(pg), before, "project.godot untouched")
	check_eq(now, PackedStringArray(["res://addons/user/plugin.cfg"]), "not enabled in memory")


func test_update_enables_new_transitive_dep() -> void:
	var w := _world("updnew", ["dialogue-v1.2.0", "extra-v1.0.0"])
	var top := "kit-dialogue-v1.2.0/"
	w.f.routes[CODELOAD + "dialogue-v1.2.0"] = {"status": 200, "bytes": _zip(w.root + "_src/d12.zip", {
		top + "addons/dialogue/plugin.cfg": _plugin("dialogue", DIALOGUE_DEPS + "extra={\"source\": \"github:acme/kit\", \"version\": \"^1.0.0\"}\n"),
		top + "addons/dialogue/version.txt": "1.2.0",
		})}
	w.f.routes[CODELOAD + "extra-v1.0.0"] = {"status": 200, "bytes": _zip(w.root + "_src/x.zip", {
		"kit-extra-v1.0.0/addons/extra/plugin.cfg": _plugin("extra", ""),
		})}
	var pg := _project(w, ["res://addons/user/plugin.cfg"])
	w.ak.save_project_settings = true
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	var eb: String = w.root + "/addons/event-bus/plugin.cfg"
	_project(w, ["res://addons/user/plugin.cfg", eb])
	_save_enabled()
	var r: Dictionary = await w.ak.update()
	_restore_enabled()
	check(r.ok and _has_msg(r, "installed extra 1.0.0"), "update ok " + str(r.messages) + str(r.error))
	var after := _text(pg)
	check(after.contains(w.root + "/addons/extra/plugin.cfg"), "new transitive dep enabled")
	check(not after.contains(w.root + "/addons/dialogue/plugin.cfg"), "disabled dialogue stays disabled")
	check(after.contains(eb), "event-bus kept")


func test_manage_plugins_off_leaves_project_alone() -> void:
	var w := _world("mgoff")
	var pg := _project(w, ["res://addons/user/plugin.cfg"])
	var before := _text(pg)
	w.ak.save_project_settings = true
	w.ak.manage_plugins = false
	_save_enabled()
	ProjectSettings.set_setting(ENABLED, PackedStringArray(["x"]))
	var r: Dictionary = await w.ak.add("dialogue", SRC, "", false)
	var now := PackedStringArray(ProjectSettings.get_setting(ENABLED, PackedStringArray()))
	_restore_enabled()
	check(r.ok, "add ok " + str(r.error))
	check_eq(_text(pg), before, "project.godot byte-identical")
	check_eq(now, PackedStringArray(["x"]), "ProjectSettings unchanged")
	check_eq(r.enable, PackedStringArray(["dialogue", "event-bus"]), "enable lists new addons")
	check_eq(r.disable, PackedStringArray(), "disable empty")
	check_eq(r.updated, PackedStringArray(), "updated empty")


func test_before_remove_called_before_delete() -> void:
	var w := _world("brm")
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	var seen := {"calls": 0, "names": PackedStringArray(), "existed": []}
	var root: String = w.root
	w.ak.before_remove = func(names: PackedStringArray) -> void:
		seen.calls += 1
		seen.names = names
		for n in names:
			seen.existed.append(DirAccess.dir_exists_absolute(root + "/addons/" + n))
	_save_enabled()
	var r: Dictionary = await w.ak.remove("dialogue")
	_restore_enabled()
	check(r.ok, "remove ok " + str(r.error))
	check_eq(seen.calls, 1, "called once")
	check_eq(seen.names, PackedStringArray(["dialogue", "event-bus"]), "names")
	check_eq(seen.existed, [true, true], "folders existed at call time")
	check_eq(_installed(w, "dialogue"), "<none>", "deleted after")
	check_eq(r.disable, PackedStringArray(["dialogue", "event-bus"]), "disable lists removed")


func test_result_lists_updated() -> void:
	var w := _world("updlist")
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	_save_enabled()
	var r: Dictionary = await w.ak.update("dialogue")
	_restore_enabled()
	check(r.ok, "ok " + str(r.error))
	check_eq(r.updated, PackedStringArray(["dialogue"]), "updated")
	check_eq(r.enable, PackedStringArray(), "enable empty")
	check_eq(r.disable, PackedStringArray(), "disable empty")


func _row(st: Dictionary, name: String) -> Dictionary:
	for r in st.rows:
		if r.name == name:
			return r
	return {}


func test_status_empty_project() -> void:
	var w := _world("st_empty")
	var st: Dictionary = w.ak.status()
	check(st.ok, "ok")
	check_eq(st.rows.size(), 0, "no rows")
	check_eq(w.f.calls.size(), 0, "no network")
	check(not FileAccess.file_exists(w.root + "/addonkit.cfg"), "nothing written")


func test_status_after_install() -> void:
	var w := _world("st_inst")
	_manifest(w, {"dialogue": "^1.0.0"})
	var r: Dictionary = await _install(w)
	check(r.ok, "install ok " + str(r.error))
	var calls: int = w.f.calls.size()
	var st: Dictionary = w.ak.status()
	check(st.ok, "ok")
	check_eq(st.rows.size(), 2, "two rows")
	check_eq(st.rows[0].name, "dialogue", "sorted: dialogue first")
	var d := _row(st, "dialogue")
	check_eq(d.range, "^1.0.0", "dialogue range")
	check_eq(d.locked, "1.0.0", "dialogue locked (minimal version)")
	check_eq(d.source, SRC, "dialogue source")
	check_eq(d.state, "installed", "dialogue state")
	check_eq(d.requested_by, PackedStringArray(), "dialogue requested_by drops <root>")
	var e := _row(st, "event-bus")
	check_eq(e.range, "", "transitive range empty")
	check_eq(e.requested_by, PackedStringArray(["dialogue"]), "event-bus requested_by")
	check_eq(e.state, "installed", "event-bus state")
	check_eq(w.f.calls.size(), calls, "status makes no network calls")


func test_status_missing_folder() -> void:
	var w := _world("st_missing")
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	_rm_dir(w.root + "/addons/event-bus")
	var st: Dictionary = w.ak.status()
	check_eq(_row(st, "event-bus").state, "missing", "event-bus missing")
	check_eq(_row(st, "dialogue").state, "installed", "dialogue installed")


func _rm_dir(p: String) -> void:
	_remove_recursive(ProjectSettings.globalize_path(p))


func test_status_manifest_only() -> void:
	var w := _world("st_manonly")
	_manifest(w, {"dialogue": "^1.0.0"})
	var st: Dictionary = w.ak.status()
	check(st.ok, "ok")
	check_eq(st.rows.size(), 1, "one row")
	var d := _row(st, "dialogue")
	check_eq(d.state, "needs install", "needs install")
	check_eq(d.locked, "", "not locked")
	check_eq(d.range, "^1.0.0", "range")
	check_eq(d.source, SRC, "source from manifest")


func test_status_unused_lock_entry() -> void:
	var w := _world("st_unused")
	_manifest(w, {"dialogue": "^1.0.0"})
	await _install(w)
	ConfigIO.remove_manifest_entry(w.root + "/addonkit.cfg", "dialogue")
	var st: Dictionary = w.ak.status()
	check_eq(_row(st, "dialogue").state, "unused", "dialogue unused")
	check_eq(_row(st, "event-bus").state, "unused", "event-bus unused")


func test_status_corrupt_lock() -> void:
	var w := _world("st_corrupt")
	_manifest(w, {"dialogue": "^1.0.0"})
	var lf := FileAccess.open(w.root + "/addonkit.lock", FileAccess.WRITE)
	lf.store_string("[dialogue]\nversion=\"1.0.0\"\n")
	lf.close()
	var lock := _text(w.root + "/addonkit.lock")
	var st: Dictionary = w.ak.status()
	check(not st.ok, "not ok")
	check(String(st.error).contains("addonkit.lock"), "error mentions addonkit.lock: " + st.error)
	check_eq(st.rows.size(), 0, "no rows")
	check_eq(_text(w.root + "/addonkit.lock"), lock, "lock unchanged")
