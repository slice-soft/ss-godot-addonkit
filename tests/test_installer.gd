extends "res://tests/suite.gd"

const Installer = preload("res://addons/addonkit/core/installer.gd")
const Archive = preload("res://addons/addonkit/core/archive.gd")
const FakeFetcher = preload("res://tests/fake_fetcher.gd")
const ZipBuilder = preload("res://tests/zip_builder.gd")

const URL := "https://example.com/foo.zip"


func _zip_bytes(dir: String, files: Dictionary) -> PackedByteArray:
	var p := dir + "/src.zip"
	ZipBuilder.build(p, files)
	return FileAccess.get_file_as_bytes(p)


func _setup(tag: String) -> Dictionary:
	var f := FakeFetcher.new()
	var root := tmp_dir(tag + "_addons")
	var staging := tmp_dir(tag + "_staging")
	var inst := Installer.new(f, root, staging)
	return {"f": f, "root": root, "staging": staging, "inst": inst, "src": tmp_dir(tag + "_src")}


func _v(files: Dictionary) -> Dictionary:
	var out := {}
	for k in files:
		out["foo/" + k] = files[k]
	out["foo/plugin.cfg"] = "[plugin]\nname=\"foo\"\n"
	return out


func test_fresh_install() -> void:
	var s := _setup("fresh")
	var bytes := _zip_bytes(s.src, _v({"a.gd": "A"}))
	s.f.routes[URL] = {"status": 200, "bytes": bytes}
	var r: Dictionary = await s.inst.install_one("foo", URL, "", "", false, {})
	check(r.ok, "ok " + str(r.error))
	check(FileAccess.file_exists(s.root + "/foo/a.gd"), "a.gd landed")
	check(FileAccess.file_exists(s.root + "/foo/plugin.cfg"), "plugin.cfg landed")
	check_eq(r.sha256, Archive.sha256_bytes(bytes), "sha")
	check_eq(r.path, "foo/", "prefix")
	check(not FileAccess.file_exists(s.staging + "/foo.zip"), "zip removed")
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(s.staging + "/foo.old")), "no .old left")


func test_upgrade_replaces_files() -> void:
	var s := _setup("upg")
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, _v({"old.gd": "1"}))}
	var r1: Dictionary = await s.inst.install_one("foo", URL, "", "", false, {})
	check(r1.ok, "v1 ok")
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, _v({"new.gd": "2"}))}
	var lock := {"foo": {"version": "1.0.0"}}
	var r2: Dictionary = await s.inst.install_one("foo", URL, "", "", false, lock)
	check(r2.ok, "v2 ok " + str(r2.error))
	check(FileAccess.file_exists(s.root + "/foo/new.gd"), "new.gd")
	check(not FileAccess.file_exists(s.root + "/foo/old.gd"), "old.gd gone")


func test_failed_download_leaves_previous_install() -> void:
	var s := _setup("faildl")
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, _v({"a.gd": "A"}))}
	await s.inst.install_one("foo", URL, "", "", false, {})
	s.f.routes[URL] = {"status": 403}
	var r: Dictionary = await s.inst.install_one("foo", URL, "", "", false, {"foo": {}})
	check(not r.ok, "failed")
	check(FileAccess.file_exists(s.root + "/foo/a.gd"), "v1 intact")
	check(String(r.error).contains(URL + " returned 403"), "plain 403 names the url")
	check(not String(r.error).contains("GITHUB_TOKEN"), "no token hint for a download")
	check(String(r.error).begins_with("foo: download failed: "), "prefix")


func test_unmanaged_folder_refused_without_adopt() -> void:
	var s := _setup("own")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(s.root + "/foo"))
	var f := FileAccess.open(s.root + "/foo/mine.gd", FileAccess.WRITE)
	f.store_string("mine")
	f.close()
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, _v({"a.gd": "A"}))}
	var r: Dictionary = await s.inst.install_one("foo", URL, "", "", false, {})
	check(not r.ok, "refused")
	check(String(r.error).contains("--adopt"), "mentions --adopt")
	check(String(r.error).contains("foo"), "names addon")
	check(String(r.error).contains(s.root + "/foo"), "names path")
	check(FileAccess.file_exists(s.root + "/foo/mine.gd"), "mine.gd intact")
	check_eq(s.f.calls.size(), 0, "nothing downloaded")
	var r2: Dictionary = await s.inst.install_one("foo", URL, "", "", true, {})
	check(r2.ok, "adopt ok " + str(r2.error))
	check(FileAccess.file_exists(s.root + "/foo/a.gd"), "a.gd")
	check(not FileAccess.file_exists(s.root + "/foo/mine.gd"), "mine.gd replaced")


func test_checksum_mismatch_writes_nothing() -> void:
	var s := _setup("sha")
	var bytes := _zip_bytes(s.src, _v({"a.gd": "A"}))
	s.f.routes[URL] = {"status": 200, "bytes": bytes}
	var r: Dictionary = await s.inst.install_one("foo", URL, "deadbeef", "", false, {})
	check(not r.ok, "failed")
	check(String(r.error).contains("foo"), "names addon")
	check(String(r.error).contains("deadbeef"), "expected sha")
	check(String(r.error).contains(Archive.sha256_bytes(bytes)), "actual sha")
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(s.root + "/foo")), "nothing written")
	check(not FileAccess.file_exists(s.staging + "/foo.zip"), "no zip in staging")
	var r2: Dictionary = await s.inst.install_one("foo", URL, Archive.sha256_bytes(bytes), "", false, {})
	check(r2.ok, "matching sha ok")


func test_corrupt_archive_leaves_live_folder_and_cleans_staging() -> void:
	var s := _setup("exfail")
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, _v({"a.gd": "A"}))}
	await s.inst.install_one("foo", URL, "", "", false, {})
	# A corrupt archive makes locate/extract fail after download.
	s.f.routes[URL] = {"status": 200, "bytes": PackedByteArray([1, 2, 3])}
	var r: Dictionary = await s.inst.install_one("foo", URL, "", "", false, {"foo": {}})
	check(not r.ok, "failed")
	check(FileAccess.file_exists(s.root + "/foo/a.gd"), "live intact")
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(s.staging + "/foo.new")), "no .new")
	check(not FileAccess.file_exists(s.staging + "/foo.zip"), "no zip")


func test_extract_write_error_reported() -> void:
	var dir := tmp_dir("exwrite")
	ZipBuilder.build(dir + "/a.zip", {"p/x.gd": "x"})
	# dest is a regular file, so folder creation / open must fail
	var f := FileAccess.open(dir + "/dest", FileAccess.WRITE)
	f.store_string("x")
	f.close()
	var r := Archive.extract(dir + "/a.zip", "p/", dir + "/dest")
	check(not r.ok, "extract fails")
	check(String(r.error).contains("x.gd"), "names file: " + str(r.error))


func test_uninstall() -> void:
	var s := _setup("uninst")
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, _v({"sub/a.gd": "A"}))}
	await s.inst.install_one("foo", URL, "", "", false, {})
	check_eq(s.inst.uninstall("foo"), OK, "uninstall ok")
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(s.root + "/foo")), "gone")
	check_eq(s.inst.uninstall("foo"), OK, "absent is ok")


const PROJECT_HEAD := """; Engine configuration file.
; It's best edited using the editor UI and not directly,
; since the parameters that go here are not all obvious.
;
; Format:
;   [section] ; section goes between []
;   param=value ; assign values to parameters

config_version=5

[application]

config/name="t"
config/features=PackedStringArray("4.3")
"""
const PROJECT_TAIL := """
[rendering]

; keep me
renderer/rendering_method="gl_compatibility"
"""
const USER_CFG := "res://addons/user/plugin.cfg"
const ENABLED := "editor_plugins/enabled"


func _plugins_world(tag: String) -> Dictionary:
	var dir := tmp_dir(tag)
	var root := dir + "/addons"
	for n in ["foo", "bar"]:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(root + "/" + n))
		var f := FileAccess.open(root + "/" + n + "/plugin.cfg", FileAccess.WRITE)
		f.store_string("[plugin]\n")
		f.close()
	return {"root": root, "project": dir + "/project.godot"}


func _write_text(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func _plugins_line(list: Array) -> String:
	return "enabled=" + var_to_str(PackedStringArray(list))


func test_plugin_list_memory_only() -> void:
	var w := _plugins_world("plug_mem")
	var had := ProjectSettings.has_setting(ENABLED)
	var original = ProjectSettings.get_setting(ENABLED) if had else null
	ProjectSettings.set_setting(ENABLED, PackedStringArray([USER_CFG]))
	var r: Dictionary = Installer.update_plugin_list(PackedStringArray(["foo", "nocfg"]), PackedStringArray(), w.root, "")
	check(r.ok, "ok " + str(r.error))
	Installer.update_plugin_list(PackedStringArray(["foo"]), PackedStringArray(), w.root, "")
	var now: PackedStringArray = ProjectSettings.get_setting(ENABLED)
	check(now.has(USER_CFG), "keeps existing")
	check(now.has(w.root + "/foo/plugin.cfg"), "adds foo")
	check(not now.has(w.root + "/nocfg/plugin.cfg"), "skips missing cfg")
	check_eq(now.size(), 2, "no duplicates")
	Installer.update_plugin_list(PackedStringArray(), PackedStringArray(["foo", "nocfg"]), w.root, "")
	check_eq(PackedStringArray(ProjectSettings.get_setting(ENABLED)), PackedStringArray([USER_CFG]), "foo dropped, user entry kept")
	check(not FileAccess.file_exists(w.project), "no project file written")
	ProjectSettings.set_setting(ENABLED, original)


func test_plugin_list_edits_only_enabled_line() -> void:
	var w := _plugins_world("plug_file")
	var had := ProjectSettings.has_setting(ENABLED)
	var original = ProjectSettings.get_setting(ENABLED) if had else null
	var section := "\n[editor_plugins]\n\n%s\n" % _plugins_line([USER_CFG])
	_write_text(w.project, PROJECT_HEAD + section + PROJECT_TAIL)
	var foo: String = w.root + "/foo/plugin.cfg"
	var bar: String = w.root + "/bar/plugin.cfg"
	var r: Dictionary = Installer.update_plugin_list(PackedStringArray(["foo", "bar"]), PackedStringArray(), w.root, w.project)
	check(r.ok, "ok " + str(r.error))
	var expected := PROJECT_HEAD + "\n[editor_plugins]\n\n%s\n" % _plugins_line([USER_CFG, foo, bar]) + PROJECT_TAIL
	check_eq(FileAccess.get_file_as_string(w.project), expected, "only the enabled line changed")
	# Same list, different spelling: a write would normalize it, so equality proves no write.
	var odd := PROJECT_HEAD + "\n[editor_plugins]\n\nenabled=PackedStringArray( \"%s\", \"%s\", \"%s\" )\n" % [USER_CFG, foo, bar] + PROJECT_TAIL
	_write_text(w.project, odd)
	r = Installer.update_plugin_list(PackedStringArray(["foo"]), PackedStringArray(["nocfg"]), w.root, w.project)
	check(r.ok, "unchanged ok")
	check_eq(FileAccess.get_file_as_string(w.project), odd, "no write when the list is unchanged")
	r = Installer.update_plugin_list(PackedStringArray(), PackedStringArray(["foo"]), w.root, w.project)
	check(r.ok, "disable ok")
	expected = PROJECT_HEAD + "\n[editor_plugins]\n\n%s\n" % _plugins_line([USER_CFG, bar]) + PROJECT_TAIL
	check_eq(FileAccess.get_file_as_string(w.project), expected, "foo dropped, others kept")
	ProjectSettings.set_setting(ENABLED, original)


func test_plugin_list_adds_missing_section() -> void:
	var w := _plugins_world("plug_nosec")
	var had := ProjectSettings.has_setting(ENABLED)
	var original = ProjectSettings.get_setting(ENABLED) if had else null
	_write_text(w.project, PROJECT_HEAD + PROJECT_TAIL)
	var r: Dictionary = Installer.update_plugin_list(PackedStringArray(["foo"]), PackedStringArray(), w.root, w.project)
	check(r.ok, "ok " + str(r.error))
	var text := FileAccess.get_file_as_string(w.project)
	check(text.begins_with(PROJECT_HEAD + PROJECT_TAIL), "existing text kept byte for byte")
	var cfg := ConfigFile.new()
	check_eq(cfg.parse(text), OK, "still parses")
	check_eq(PackedStringArray(cfg.get_value("editor_plugins", "enabled", PackedStringArray())), PackedStringArray([w.root + "/foo/plugin.cfg"]), "section added")
	check_eq(cfg.get_value("application", "config/features"), PackedStringArray(["4.3"]), "features kept")
	r = Installer.update_plugin_list(PackedStringArray(), PackedStringArray(["bar"]), w.root, w.project)
	check_eq(FileAccess.get_file_as_string(w.project), text, "removing an absent entry writes nothing")
	ProjectSettings.set_setting(ENABLED, original)


func test_zip_slip_extract_failure_cleans_up() -> void:
	var s := _setup("slip")
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, _v({"a.gd": "A"}))}
	await s.inst.install_one("foo", URL, "", "", false, {})
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, {
		"foo/plugin.cfg": "c", "foo/../../evil.gd": "evil"})}
	var r: Dictionary = await s.inst.install_one("foo", URL, "", "", false, {"foo": {}})
	check(not r.ok, "failed")
	check(String(r.error).contains("unsafe"), "extract branch: " + str(r.error))
	check(FileAccess.file_exists(s.root + "/foo/a.gd"), "live intact")
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(s.staging + "/foo.new")), "no .new")
	check(not FileAccess.file_exists(s.staging + "/foo.zip"), "no zip")


func _sentinel(path: String) -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string("s")
	f.close()


func test_invalid_names_rejected() -> void:
	var s := _setup("badname")
	var outer: String = s.root.get_base_dir()
	_sentinel(s.root + "/keep/k.gd")
	_sentinel(outer + "/outer_sentinel.txt")
	for bad in ["", ".", "..", "a/../..", "a/b", "a\\b", "c:x"]:
		check_eq(s.inst.uninstall(bad), ERR_INVALID_PARAMETER, "uninstall rejects '%s'" % bad)
	check(FileAccess.file_exists(s.root + "/keep/k.gd"), "addons root intact")
	check(FileAccess.file_exists(outer + "/outer_sentinel.txt"), "parent intact")
	for bad in ["", "../x", ".."]:
		var r: Dictionary = await s.inst.install_one(bad, URL, "", "", true, {})
		check(not r.ok, "install rejects '%s'" % bad)
		check(String(r.error).contains("not a valid addon name"), "error text")
	check_eq(s.f.calls.size(), 0, "no download")
	check(FileAccess.file_exists(s.root + "/keep/k.gd"), "root still intact")


func test_remove_tree_does_not_follow_symlink() -> void:
	var dir := tmp_dir("symlink")
	_sentinel(dir + "/target/t.gd")
	var link := ProjectSettings.globalize_path(dir + "/link")
	var out := []
	OS.execute("ln", ["-s", ProjectSettings.globalize_path(dir + "/target"), link], out)
	if not DirAccess.dir_exists_absolute(link):
		print("  skip (no symlink support)")
		return
	check_eq(Installer.remove_tree(dir + "/link"), OK, "remove link")
	check(FileAccess.file_exists(dir + "/target/t.gd"), "target intact")
	check(not DirAccess.dir_exists_absolute(link), "link removed")


const INPUT_SECTION := """
[input]

; jump on space
jump={
"deadzone": 0.5,
"events": [Object(InputEventKey,"resource_local_to_scene":false,"resource_name":"","device":-1,"window_id":0,"alt_pressed":false,"shift_pressed":false,"ctrl_pressed":false,"meta_pressed":false,"pressed":false,"keycode":0,"physical_keycode":32,"key_label":0,"unicode":32,"location":0,"echo":false,"script":null)
]
}
"""


func test_plugin_list_with_input_map() -> void:
	var w := _plugins_world("plug_input")
	var original = ProjectSettings.get_setting(ENABLED) if ProjectSettings.has_setting(ENABLED) else null
	var before := PROJECT_HEAD + INPUT_SECTION + "\n[editor_plugins]\n\n%s\n" % _plugins_line([USER_CFG]) + PROJECT_TAIL
	_write_text(w.project, before)
	var r: Dictionary = Installer.update_plugin_list(PackedStringArray(["foo"]), PackedStringArray(), w.root, w.project)
	check(r.ok, "input map project ok: " + str(r.error))
	var expected := before.replace(_plugins_line([USER_CFG]), _plugins_line([USER_CFG, w.root + "/foo/plugin.cfg"]))
	check_eq(FileAccess.get_file_as_string(w.project), expected, "every other line byte-identical")
	ProjectSettings.set_setting(ENABLED, original)


func test_plugin_list_multiline_enabled_refused() -> void:
	var w := _plugins_world("plug_multi")
	var original = ProjectSettings.get_setting(ENABLED) if ProjectSettings.has_setting(ENABLED) else null
	var before := PROJECT_HEAD + "\n[editor_plugins]\n\nenabled=PackedStringArray(\"%s\",\n\"res://addons/other/plugin.cfg\")\n" % USER_CFG + PROJECT_TAIL
	_write_text(w.project, before)
	var r: Dictionary = Installer.update_plugin_list(PackedStringArray(["foo"]), PackedStringArray(), w.root, w.project)
	check(not r.ok, "multi-line enabled refused")
	check(String(r.error).contains(w.project), "error names the file: " + str(r.error))
	check_eq(FileAccess.get_file_as_string(w.project), before, "file unchanged")
	ProjectSettings.set_setting(ENABLED, original)


func test_plugin_list_header_with_comment() -> void:
	var w := _plugins_world("plug_hdrc")
	var original = ProjectSettings.get_setting(ENABLED) if ProjectSettings.has_setting(ENABLED) else null
	var before := PROJECT_HEAD + "\n[editor_plugins] ; mine\n\n%s\n" % _plugins_line([USER_CFG]) + PROJECT_TAIL
	_write_text(w.project, before)
	var r: Dictionary = Installer.update_plugin_list(PackedStringArray(["foo"]), PackedStringArray(), w.root, w.project)
	check(r.ok, "ok " + str(r.error))
	var after := FileAccess.get_file_as_string(w.project)
	check_eq(after.count("[editor_plugins]"), 1, "no duplicate section")
	check_eq(after, before.replace(_plugins_line([USER_CFG]), _plugins_line([USER_CFG, w.root + "/foo/plugin.cfg"])), "enabled line replaced in place")
	ProjectSettings.set_setting(ENABLED, original)


func test_plugin_list_keeps_crlf() -> void:
	var original = ProjectSettings.get_setting(ENABLED) if ProjectSettings.has_setting(ENABLED) else null
	var foo := "/foo/plugin.cfg"
	for with_section in [true, false]:
		var w := _plugins_world("plug_crlf")
		var lf := PROJECT_HEAD + ("\n[editor_plugins]\n\n%s\n" % _plugins_line([USER_CFG]) if with_section else "") + PROJECT_TAIL
		_write_text(w.project, lf.replace("\n", "\r\n"))
		var r: Dictionary = Installer.update_plugin_list(PackedStringArray(["foo"]), PackedStringArray(), w.root, w.project)
		check(r.ok, "crlf ok " + str(r.error))
		var after := FileAccess.get_file_as_string(w.project)
		check_eq(after.replace("\r\n", "").count("\n"), 0, "every line still CRLF (section existed: %s)" % with_section)
		check(after.contains(w.root + foo), "foo enabled")
	ProjectSettings.set_setting(ENABLED, original)


func _dotfiles(dir: String) -> void:
	_sentinel(dir + "/.DS_Store")
	_sentinel(dir + "/.hidden/inner.txt")
	_sentinel(dir + "/.hidden/.DS_Store")
	_sentinel(dir + "/sub/.DS_Store")


func test_remove_tree_removes_hidden() -> void:
	var dir := tmp_dir("hidden_rm")
	_sentinel(dir + "/foo/a.gd")
	_dotfiles(dir + "/foo")
	check_eq(Installer.remove_tree(dir + "/foo"), OK, "remove ok")
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(dir + "/foo")), "folder gone")


func test_copy_tree_keeps_hidden() -> void:
	var dir := tmp_dir("hidden_cp")
	_sentinel(dir + "/from/a.gd")
	_dotfiles(dir + "/from")
	var from := ProjectSettings.globalize_path(dir + "/from")
	var to := ProjectSettings.globalize_path(dir + "/to")
	check_eq(Installer._copy_tree(from, to), OK, "copy ok")
	for rel in ["a.gd", ".DS_Store", ".hidden/inner.txt", ".hidden/.DS_Store", "sub/.DS_Store"]:
		check(FileAccess.file_exists(dir + "/to/" + rel), "copied " + rel)


func test_upgrade_swaps_folder_with_hidden_files() -> void:
	var s := _setup("hidden_upg")
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, _v({"old.gd": "1"}))}
	var r1: Dictionary = await s.inst.install_one("foo", URL, "", "", false, {})
	check(r1.ok, "v1 ok")
	_dotfiles(s.root + "/foo")
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, _v({"new.gd": "2"}))}
	var r2: Dictionary = await s.inst.install_one("foo", URL, "", "", false, {"foo": {"version": "1.0.0"}})
	check(r2.ok, "v2 ok " + str(r2.error))
	check(FileAccess.file_exists(s.root + "/foo/new.gd"), "new.gd")
	check(not FileAccess.file_exists(s.root + "/foo/old.gd"), "old.gd gone")
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(s.staging + "/foo.old")), "no .old left")
	check_eq(s.inst.uninstall("foo"), OK, "uninstall ok")
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(s.root + "/foo")), "gone")


func test_copy_tree_does_not_follow_symlink() -> void:
	var dir := tmp_dir("hidden_cplink")
	_sentinel(dir + "/target/t.gd")
	_sentinel(dir + "/from/a.gd")
	var link := ProjectSettings.globalize_path(dir + "/from/.link")
	var out := []
	OS.execute("ln", ["-s", ProjectSettings.globalize_path(dir + "/target"), link], out)
	if not DirAccess.dir_exists_absolute(link):
		print("  skip (no symlink support)")
		return
	var to := ProjectSettings.globalize_path(dir + "/to")
	check_eq(Installer._copy_tree(ProjectSettings.globalize_path(dir + "/from"), to), OK, "copy ok")
	check(FileAccess.file_exists(dir + "/to/a.gd"), "regular file copied")
	check(not DirAccess.dir_exists_absolute(to.path_join(".link")), "symlinked folder not followed")
	check_eq(Installer.remove_tree(dir + "/from"), OK, "remove with hidden symlink ok")
	check(FileAccess.file_exists(dir + "/target/t.gd"), "target intact")


func test_verify_refuses_before_swap() -> void:
	var s := _setup("verify")
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, _v({"old.gd": "1"}))}
	check((await s.inst.install_one("foo", URL, "", "", false, {})).ok, "v1 ok")
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, _v({"new.gd": "2"}))}
	var seen := []
	var r: Dictionary = await s.inst.install_one("foo", URL, "", "", true, {},
		func(loc: Dictionary) -> String:
			seen.append([loc.prefix, loc.plugin_cfg_text])
			return "nope")
	check_eq([r.ok, r.error, r.get("rejected", false)], [false, "nope", true], "refused by verify")
	check_eq(seen, [["foo/", "[plugin]\nname=\"foo\"\n"]], "verify saw the located plugin.cfg")
	check(FileAccess.file_exists(s.root + "/foo/old.gd"), "old files kept")
	check(not FileAccess.file_exists(s.root + "/foo/new.gd"), "nothing new")
	check(not FileAccess.file_exists(s.staging + "/foo.zip"), "zip removed")
	r = await s.inst.install_one("foo", URL, "", "", true, {}, func(_loc: Dictionary) -> String: return "")
	check(r.ok and FileAccess.file_exists(s.root + "/foo/new.gd"), "accepted by verify")
	check_eq(r.get("rejected", false), false, "not rejected")
