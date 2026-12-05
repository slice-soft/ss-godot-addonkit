extends "res://tests/suite.gd"

const Archive = preload("res://addons/addonkit/core/archive.gd")
const ZipBuilder = preload("res://tests/zip_builder.gd")


func _zip(dir: String, files: Dictionary) -> String:
	var p := dir + "/a.zip"
	ZipBuilder.build(p, files)
	return p


func test_locate_release_zip() -> void:
	var z := _zip(tmp_dir("arc_release"), {
		"ss-gameforge-dialogue/plugin.cfg": "[plugin]\nname=\"D\"\n",
		"ss-gameforge-dialogue/core/x.gd": "x",
	})
	var r := Archive.locate(z, "ss-gameforge-dialogue", "")
	check(r.ok, "ok")
	check_eq(r.prefix, "ss-gameforge-dialogue/", "prefix")
	check(String(r.plugin_cfg_text).contains("name=\"D\""), "cfg text")


func test_locate_codeload_zip() -> void:
	var z := _zip(tmp_dir("arc_codeload"), {
		"repo-tag/addons/foo/plugin.cfg": "c",
		"repo-tag/README.md": "r",
	})
	var r := Archive.locate(z, "foo", "")
	check(r.ok, "ok")
	check_eq(r.prefix, "repo-tag/addons/foo/", "prefix")


func test_locate_root_addon() -> void:
	var z := _zip(tmp_dir("arc_root"), {
		"repo-tag/plugin.cfg": "c",
		"repo-tag/a.gd": "a",
	})
	var r := Archive.locate(z, "foo", "")
	check(r.ok, "ok")
	check_eq(r.prefix, "repo-tag/", "prefix")


func test_locate_prefers_addons_dir_over_nested_copy() -> void:
	var z := _zip(tmp_dir("arc_nested"), {
		"repo-tag/addons/foo/plugin.cfg": "c",
		"repo-tag/demo/addons/foo/plugin.cfg": "d",
	})
	var r := Archive.locate(z, "foo", "")
	check(r.ok, "ok")
	check_eq(r.prefix, "repo-tag/addons/foo/", "prefix")


func test_locate_none_lists_candidates() -> void:
	var z := _zip(tmp_dir("arc_none"), {
		"bar/plugin.cfg": "c",
		"README.md": "r",
	})
	var r := Archive.locate(z, "foo", "")
	check(not r.ok, "not ok")
	check(String(r.error).contains("bar/"), "lists bar/")
	check(String(r.error).contains("foo"), "names addon")
	check(String(r.error).contains("path"), "suggests path")
	var z2 := _zip(tmp_dir("arc_none2"), {"x/readme.txt": "r"})
	var r2 := Archive.locate(z2, "foo", "")
	check(not r2.ok, "no cfg not ok")
	check(String(r2.error).contains("plugin.cfg"), "mentions plugin.cfg")


func test_locate_path_hint() -> void:
	var z := _zip(tmp_dir("arc_hint"), {
		"repo-tag/addons/foo/plugin.cfg": "a",
		"repo-tag/custom/dir/plugin.cfg": "h",
	})
	var r := Archive.locate(z, "foo", "custom/dir")
	check(r.ok, "ok")
	check_eq(r.prefix, "repo-tag/custom/dir/", "prefix")
	check_eq(r.plugin_cfg_text, "h", "cfg text")
	var r2 := Archive.locate(z, "foo", "nope/")
	check(not r2.ok, "missing hint is error")
	check(String(r2.error).contains("custom/dir/"), "lists candidates")


func test_extract_writes_files() -> void:
	var d := tmp_dir("arc_extract")
	var z := _zip(d, {
		"p/plugin.cfg": "c",
		"p/core/x.gd": "x",
		"other/y.gd": "y",
	})
	var r := Archive.extract(z, "p/", d + "/out")
	check(r.ok, "ok")
	check_eq(r.files, 2, "count")
	check_eq(FileAccess.get_file_as_string(d + "/out/core/x.gd"), "x", "content")
	check(not FileAccess.file_exists(d + "/out/y.gd"), "outside prefix skipped")


func test_extract_rejects_zip_slip() -> void:
	var d := tmp_dir("arc_slip")
	var z := _zip(d, {
		"foo/plugin.cfg": "c",
		"foo/../../evil.gd": "evil",
	})
	var r := Archive.extract(z, "foo/", d + "/out")
	check(not r.ok, "rejected")
	check(not FileAccess.file_exists(d + "/evil.gd"), "no evil outside")
	check(not FileAccess.file_exists(d + "/out/plugin.cfg"), "nothing written at all")
	var z2 := _zip(d, {"foo/a\\b.gd": "x"})
	check(not Archive.extract(z2, "foo/", d + "/out2").ok, "backslash rejected")
	var z3 := _zip(d, {"/abs/a.gd": "x"})
	check(not Archive.extract(z3, "/abs/", d + "/out3").ok, "absolute rejected")


func test_sha256_known() -> void:
	check_eq(Archive.sha256_bytes("abc".to_utf8_buffer()),
		"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "sha256 abc")


func test_mac_metadata_ignored() -> void:
	var d := tmp_dir("arc_mac")
	var z := _zip(d, {
		"foo/plugin.cfg": "c",
		"foo/x.gd": "x",
		"foo/.DS_Store": "ds",
		"foo/._x.gd": "apple",
		".DS_Store": "ds",
		"__MACOSX/foo/._plugin.cfg": "apple",
		"__MACOSX/foo/plugin.cfg": "fake",
	})
	var r := Archive.locate(z, "bar", "")
	check(r.ok, "single top folder despite mac metadata: " + str(r.error))
	check_eq(r.prefix, "foo/", "prefix")
	check_eq(r.plugin_cfg_text, "c", "real plugin.cfg")
	var ex := Archive.extract(z, "foo/", d + "/out")
	check(ex.ok, "extract ok")
	check_eq(ex.files, 2, "only real files extracted")
	check(not FileAccess.file_exists(d + "/out/.DS_Store"), ".DS_Store not extracted")
	check(not FileAccess.file_exists(d + "/out/._x.gd"), "AppleDouble not extracted")
	var whole := Archive.extract(z, "", d + "/out_all")
	check(whole.ok, "whole extract ok")
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(d + "/out_all/__MACOSX")), "__MACOSX not extracted")
	check(not FileAccess.file_exists(d + "/out_all/.DS_Store"), "root .DS_Store not extracted")


func _ggs_zip(d: String) -> String:
	return _zip(d, {
		"ggs-3.3.0/addons/ggs/plugin.cfg": "[plugin]\nname=\"GGS\"\n",
		"ggs-3.3.0/addons/ggs/core/global_manager/global_manager.tscn": "[gd_scene format=3 uid=\"uid://esw7j7or7gpd\"]\n\n[node name=\"X\" type=\"Node\"]\n",
		"ggs-3.3.0/addons/ggs/core/x.gd": "extends Node\n",
		"ggs-3.3.0/addons/ggs/core/x.gd.uid": "uid://abc123\n",
		"ggs-3.3.0/ggs/scripts/a.gd": "a",
		"ggs-3.3.0/ggs/plugin_settings.tres": "s",
	})


func test_root_of() -> void:
	var d := tmp_dir("arc_root")
	check_eq(Archive.root_of(_ggs_zip(d)), "ggs-3.3.0/", "github top folder")
	var flat := _zip(tmp_dir("arc_root_flat"), {"plugin.cfg": "c", "x.gd": "x"})
	check_eq(Archive.root_of(flat), "", "flat zip")
	check_eq(Archive.root_of(d + "/missing.zip"), "", "unopenable")


func test_read_text_and_list() -> void:
	var z := _ggs_zip(tmp_dir("arc_read"))
	check(Archive.read_text(z, "ggs-3.3.0/addons/ggs/plugin.cfg").contains("name=\"GGS\""), "plugin.cfg text")
	check_eq(Archive.read_text(z, "ggs-3.3.0/nope"), "", "missing entry")
	check_eq(Archive.read_text(tmp_dir("arc_read2") + "/missing.zip", "x"), "", "unopenable")
	check(Archive.list(z).has("ggs-3.3.0/ggs/scripts/a.gd"), "list has entry")


func test_extract_paths() -> void:
	var d := tmp_dir("arc_paths")
	var z := _ggs_zip(d)
	var r := Archive.extract_paths(z, "ggs-3.3.0/", PackedStringArray(["ggs/scripts", "ggs/plugin_settings.tres"]), d + "/dest")
	check(r.ok, "ok: " + str(r.error))
	check_eq(FileAccess.get_file_as_string(d + "/dest/ggs/scripts/a.gd"), "a", "folder file")
	check_eq(FileAccess.get_file_as_string(d + "/dest/ggs/plugin_settings.tres"), "s", "single file")
	var m := Archive.extract_paths(z, "ggs-3.3.0/", PackedStringArray(["ggs/nope"]), d + "/dest2")
	check(not m.ok, "missing fails")
	check_eq(m.missing, PackedStringArray(["ggs/nope"]), "missing list")
	check_eq(m.error, "ggs/nope: not found in the archive", "missing error")


func test_extract_paths_refuses_unsafe() -> void:
	var d := tmp_dir("arc_paths_bad")
	var z := _zip(d, {"r/ggs/../evil.txt": "x", "r/ggs/ok.txt": "y"})
	var r := Archive.extract_paths(z, "r/", PackedStringArray(["ggs"]), d + "/dest")
	check(not r.ok, "unsafe refused")
	check(String(r.error).contains("unsafe path"), "error names unsafe path")
	var r2 := Archive.extract_paths(z, "r/", PackedStringArray(["../x"]), d + "/dest3")
	check(not r2.ok, "unsafe rel refused")


func test_find_uid() -> void:
	var z := _ggs_zip(tmp_dir("arc_uid"))
	check_eq(Archive.find_uid(z, "ggs-3.3.0/", "uid://esw7j7or7gpd"), "addons/ggs/core/global_manager/global_manager.tscn", "scene header")
	check_eq(Archive.find_uid(z, "ggs-3.3.0/", "uid://abc123"), "addons/ggs/core/x.gd", "sidecar")
	check_eq(Archive.find_uid(z, "ggs-3.3.0/", "uid://nope"), "", "unknown")
