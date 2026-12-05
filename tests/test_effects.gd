extends "res://tests/suite.gd"

const Effects = preload("res://addons/addonkit/core/effects.gd")


func test_parse_author_sections() -> void:
	var text := "[plugin]\nname=\"x\"\n[autoloads]\nSaveManager=\"save_manager.gd\"\n[extra_paths]\nggs/components=\"managed\"\n"
	var r := Effects.parse_author(text)
	check(r.ok, "ok")
	check_eq(r.declared, {"autoloads": {"SaveManager": "save_manager.gd"}, "extra_paths": {"ggs/components": "managed"}}, "declared")
	var r2 := Effects.parse_author("[plugin]\nname=\"x\"\n")
	check(r2.ok, "ok without sections")
	check_eq(r2.declared, {}, "no sections")


func test_path_error_rules() -> void:
	for bad in ["", "/etc", "res://x", "a\\b", "c:/x", "a//b", "a/./b", "../x", "addons/x", ".godot/x", ".git", "project.godot", "addonkit.lock", ".gitignore", "addons", ".import/x", "addonkit.cfg", "export_presets.cfg", "Addons/x", "PROJECT.GODOT", ".GIT", ".Godot/x", "AddonKit.Lock"]:
		check(Effects.path_error(bad) != "", "rejects '%s'" % bad)
	for good in ["ggs/components", "ggs/plugin_settings.tres"]:
		check_eq(Effects.path_error(good), "", "accepts '%s'" % good)


func test_merge_priority() -> void:
	var declared := {"autoloads": {"B": "b.gd"}, "extra_paths": {"p/x": "managed"}}
	var r := Effects.merge("p", {"autoloads": {"A": "res://addons/p/a.gd"}}, declared)
	check(r.ok, "ok: %s" % r.error)
	check_eq(r.autoloads, {"A": "res://addons/p/a.gd"}, "consumer autoloads win")
	check_eq(r.extra_paths, {"p/x": "managed"}, "author extra_paths kept")
	var r2 := Effects.merge("p", {"autoloads": {}}, declared)
	check(r2.ok, "ok 2")
	check_eq(r2.autoloads, {}, "empty consumer disables")


func test_merge_relative_author_path() -> void:
	var r := Effects.merge("ggs", {}, {"autoloads": {"GGS": "core/m.tscn"}})
	check(r.ok, "ok")
	check_eq(r.autoloads, {"GGS": "res://addons/ggs/core/m.tscn"}, "resolved")
	var r2 := Effects.merge("ggs", {}, {"autoloads": {"GGS": "res://addons/ggs/m.gd"}})
	check_eq(r2.autoloads, {"GGS": "res://addons/ggs/m.gd"}, "res path kept")


func test_merge_rejects() -> void:
	var cases := [
		["p", {}, {"autoloads": {"2bad": "a.gd"}}],
		["p", {}, {"autoloads": {"Node": "a.gd"}}],
		["p", {}, {"autoloads": {"A": "res://x.png"}}],
		["p", {}, {"autoloads": {"A": "res://addons/p/../../x.gd"}}],
		["p", {"autoloads": {"A": "res://addons/p/./a.gd"}}, {}],
		["p", {"autoloads": {"A": "res://addons//a.gd"}}, {}],
		["p", {"autoloads": {"A": "m.gd"}}, {}],
		["p", {}, {"extra_paths": {"a/b": "copy"}}],
		["p", {}, {"extra_paths": {"../x": "managed"}}],
	]
	for c in cases:
		var r := Effects.merge(c[0], c[1], c[2])
		check(not r.ok, "rejects %s" % str(c))
		check(r.error.begins_with("%s: " % c[0]), "error prefix: %s" % r.error)


func test_owns_path() -> void:
	check(Effects.owns_path("ggs", ["ggs/scripts"], "res://ggs/scripts/a.gd"), "managed child")
	check(Effects.owns_path("ggs", ["ggs/scripts"], "res://ggs/scripts"), "managed equal")
	check(not Effects.owns_path("ggs", ["ggs/scripts"], "res://ggs/game_settings/a.tres"), "other")
	check(Effects.owns_path("ggs", [], "res://addons/ggs/x.gd"), "addon dir")
	check(not Effects.owns_path("ggs", [], "res://addons/ggsx/x.gd"), "sibling prefix")


func test_owns_path_rejects_dot_segments() -> void:
	check(not Effects.owns_path("p", [], "res://addons/p/../../x.gd"), "dotdot")
	check(not Effects.owns_path("p", ["a"], "res://a/../b"), "dotdot managed")
	check(not Effects.owns_path("p", [], "res://addons/p//x.gd"), "empty segment")
