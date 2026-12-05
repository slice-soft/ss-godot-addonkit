extends "res://tests/suite.gd"

const Detect = preload("res://addons/addonkit/core/detect.gd")
const ZipBuilder = preload("res://tests/zip_builder.gd")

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

const GGS_PATH := "res://addons/ggs/core/global_manager/global_manager.tscn"


func _res(path: String) -> Callable:
	return func(_uid: String) -> String: return path


func test_literal_call() -> void:
	var t := "func _enable_plugin():\n\tadd_autoload_singleton(\"SaveManager\", \"res://addons/savekit/m.gd\")\n"
	var r := Detect.autoloads(t, _res(""))
	check_eq(r.size(), 1, "one")
	check_eq(r[0].name, "SaveManager", "name")
	check_eq(r[0].path, "res://addons/savekit/m.gd", "path")


func test_ggs_style() -> void:
	var r := Detect.autoloads(GGS_PLUGIN, _res(GGS_PATH))
	check_eq(r.size(), 1, "one")
	check_eq(r[0].name, "GGS", "name")
	check_eq(r[0].path, GGS_PATH, "path")
	var r2 := Detect.autoloads(GGS_PLUGIN, _res(""))
	check_eq(r2.size(), 1, "one unresolved")
	check_eq(r2[0].path, "", "empty path")


func test_const_inferred_and_nested_call() -> void:
	var t := "const N := \"A\"\nconst U := \"uid://abc\"\nfunc f():\n\tadd_autoload_singleton(N, ResourceUID.get_id_path(ResourceUID.text_to_id(U)))\n"
	var r := Detect.autoloads(t, _res("res://addons/a/a.gd"))
	check_eq(r.size(), 1, "one")
	check_eq(r[0].path, "res://addons/a/a.gd", "path")


func test_non_literal_skipped() -> void:
	var t := "func f(name_var):\n\tadd_autoload_singleton(name_var, \"res://x.gd\")\n"
	check_eq(Detect.autoloads(t, _res("")).size(), 0, "skipped")


func test_extra_paths_referenced_only() -> void:
	var tops := PackedStringArray(["addons", "ggs", "demo", "README.md", "LICENSE"])
	var texts := PackedStringArray(["var p = \"res://ggs/scripts/a.gd\""])
	check_eq(Detect.extra_paths(tops, texts, ""), PackedStringArray(["ggs"]), "ggs only")
	check_eq(Detect.extra_paths(tops, texts, "ggs"), PackedStringArray(), "addon folder skipped")


func test_messages_copy() -> void:
	var found := {"autoloads": [{"name": "A", "path": "res://a.gd"}, {"name": "B", "path": ""}], "extra_paths": PackedStringArray(["ggs", "x"])}
	var m := Detect.messages("k", found, false, false)
	check_eq(m.size(), 3, "three")
	check_eq(m[0], "k: plugin.gd seems to register autoload A -> res://a.gd.\n  addonkit did not register it. To do so, add to its entry in addonkit.cfg:\n  \"autoloads\": {\"A\": \"res://a.gd\"}", "with path")
	check_eq(m[1], "k: plugin.gd seems to register autoload B, but its path could not be read.\n  addonkit did not register it. Add \"autoloads\": {\"B\": \"res://...\"} to its entry in addonkit.cfg.", "without path")
	check_eq(m[2], "k: the archive has ggs, x outside addons/, and the addon refers to it.\n  addonkit did not copy it. To do so, add to its entry in addonkit.cfg:\n  \"extra_paths\": {\"ggs\": \"managed\", \"x\": \"managed\"}\n  Use \"seed\" instead of \"managed\" for anything you edit (e.g. settings).", "paths")
	check_eq(Detect.messages("k", found, true, true).size(), 0, "none with metadata")


func test_scan_zip() -> void:
	var dir := tmp_dir("detect_scan")
	var z := dir + "/a.zip"
	ZipBuilder.build(z, {
		"repo-1/addons/ggs/plugin.cfg": "[plugin]\nscript=\"plugin.gd\"\n",
		"repo-1/addons/ggs/plugin.gd": GGS_PLUGIN + "\nvar x = \"res://ggs/a.gd\"\n",
		"repo-1/addons/ggs/core/global_manager/global_manager.tscn": "[gd_scene format=3 uid=\"uid://esw7j7or7gpd\"]\n",
		"repo-1/ggs/a.gd": "x",
		"repo-1/demo/d.gd": "x",
		"repo-1/README.md": "r",
	})
	var cfg := "[plugin]\nscript=\"plugin.gd\"\n"
	var r := Detect.scan(z, "repo-1/addons/ggs/", cfg, "ggs")
	check_eq(r.autoloads.size(), 1, "autoload")
	check_eq(r.autoloads[0].path, GGS_PATH, "mapped path")
	check_eq(r.extra_paths, PackedStringArray(["ggs"]), "extra")


func test_cyclic_var_terminates() -> void:
	var t := "func f():\n\tvar a = b\n\tvar b = a\n\tadd_autoload_singleton(\"N\", a)\n"
	var r := Detect.autoloads(t, _res(""))
	check_eq(r.size(), 1, "one")
	check_eq(r[0].path, "", "empty path")


func test_unbalanced_large_input_is_fast() -> void:
	var t := ""
	for i in 2000:
		t += "add_autoload_singleton(\"X\", (\n"
	var start := Time.get_ticks_msec()
	var r := Detect.autoloads(t, _res(""))
	var elapsed := Time.get_ticks_msec() - start
	check(elapsed < 2000, "fast (%d ms)" % elapsed)
	check_eq(r.size(), 0, "nothing found")


func test_commented_call_ignored() -> void:
	var t := "func f():\n\t# add_autoload_singleton(\"X\", \"res://x.gd\")\n\tpass\n"
	check_eq(Detect.autoloads(t, _res("")).size(), 0, "ignored")


func test_var_from_other_function_not_used() -> void:
	var t := "func a():\n\tvar p = \"res://x.gd\"\n\nfunc b():\n\tadd_autoload_singleton(\"N\", p)\n"
	var r := Detect.autoloads(t, _res(""))
	check_eq(r.size(), 1, "one")
	check_eq(r[0].path, "", "path not borrowed")


func test_call_on_func_line_found_definition_skipped() -> void:
	var t := "func _e(): add_autoload_singleton(\"X\", \"res://x.gd\")\nfunc add_autoload_singleton(a, b):\n\tpass\n"
	var r := Detect.autoloads(t, _res(""))
	check_eq(r.size(), 1, "one")
	check_eq(r[0].path, "res://x.gd", "path")


func test_trailing_comment_on_var_line() -> void:
	var t := "func f():\n\tvar p = \"res://x.gd\" # the script\n\tadd_autoload_singleton(\"N\", p)\n"
	var r := Detect.autoloads(t, _res(""))
	check_eq(r[0].path, "res://x.gd", "comment stripped")


func test_scan_unresolved_uid() -> void:
	var z := tmp_dir("detect_unres") + "/a.zip"
	ZipBuilder.build(z, {
		"repo-1/addons/ggs/plugin.cfg": "[plugin]\nscript=\"plugin.gd\"\n",
		"repo-1/addons/ggs/plugin.gd": GGS_PLUGIN,
	})
	var r := Detect.scan(z, "repo-1/addons/ggs/", "[plugin]\nscript=\"plugin.gd\"\n", "ggs")
	check_eq(r.autoloads.size(), 1, "one")
	check_eq(r.autoloads[0].path, "", "unresolved")


func test_scan_uid_outside_addon() -> void:
	var z := tmp_dir("detect_outside") + "/a.zip"
	ZipBuilder.build(z, {
		"repo-1/addons/ggs/plugin.cfg": "[plugin]\nscript=\"plugin.gd\"\n",
		"repo-1/addons/ggs/plugin.gd": GGS_PLUGIN,
		"repo-1/shared/m.tscn": "[gd_scene format=3 uid=\"uid://esw7j7or7gpd\"]\n",
	})
	var r := Detect.scan(z, "repo-1/addons/ggs/", "[plugin]\nscript=\"plugin.gd\"\n", "ggs")
	check_eq(r.autoloads[0].path, "res://shared/m.tscn", "res:// of rel from root")


func test_extra_paths_file_reference() -> void:
	var tops := PackedStringArray(["data.json", "other.json"])
	var texts := PackedStringArray(["load(\"res://data.json\")"])
	check_eq(Detect.extra_paths(tops, texts, ""), PackedStringArray(["data.json"]), "file ref")


func test_extra_paths_ignore_list() -> void:
	var names := ["addons", ".github", "docs", "tests", "test", "project.godot", "README.md", "LICENSE", "CHANGELOG.md", "icon.svg", "icon.svg.import", ".hidden"]
	var tops := PackedStringArray(names)
	var texts := PackedStringArray()
	for n in names:
		texts.append("res://%s/ res://%s\"" % [n, n])
	check_eq(Detect.extra_paths(tops, texts, ""), PackedStringArray(), "all ignored")
