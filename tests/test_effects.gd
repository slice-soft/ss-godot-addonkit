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


# ---- plan ----

const GGS_GM := "res://addons/ggs/core/global_manager/global_manager.tscn"


func _pkg(autoloads := {}, extra := {}, adopt := false) -> Dictionary:
	return {"autoloads": autoloads, "extra_paths": extra, "adopt": adopt}


func _input(packages: Dictionary, lock := {}, project := [], existing := [], order := []) -> Dictionary:
	var ex: Array = existing
	return {
		"packages": packages,
		"order": order if not order.is_empty() else packages.keys(),
		"lock": lock,
		"project": project,
		"exists": func(rel: String) -> bool: return rel in ex,
	}


func _conflicts(r: Dictionary) -> String:
	return "\n".join(r.conflicts)


func test_plan_add_new() -> void:
	var r := Effects.plan(_input({"a": _pkg({"A": "res://addons/a/a.gd"})}))
	check(r.ok, "ok")
	check_eq(r.want, [{"name": "A", "path": "res://addons/a/a.gd"}], "want")
	check_eq(r.set, {"A": "res://addons/a/a.gd"}, "set")
	check_eq(r.owned.a.autoloads, {"A": "res://addons/a/a.gd"}, "owned")
	check_eq(r.owned_before.size(), 0, "none before")


func test_plan_keep_idempotent() -> void:
	var lock := {"a": {"autoloads": {"A": "res://addons/a/a.gd"}}}
	var r := Effects.plan(_input({"a": _pkg({"A": "res://addons/a/a.gd"})}, lock, [["A", "*res://addons/a/a.gd"]]))
	check(r.ok, "ok")
	check_eq(r.warnings.size(), 0, "no warnings")
	check_eq(r.remove.size(), 0, "no remove")
	check_eq(r.set, {"A": "res://addons/a/a.gd"}, "set")


func test_plan_update_moved_path() -> void:
	var lock := {"a": {"autoloads": {"A": "res://addons/a/old.gd"}}}
	var r := Effects.plan(_input({"a": _pkg({"A": "res://addons/a/new.gd"})}, lock, [["A", "*res://addons/a/old.gd"]]))
	check(r.ok, "ok")
	check_eq(r.warnings.size(), 0, "silent")
	check_eq(r.set, {"A": "res://addons/a/new.gd"}, "moved")


func test_plan_hand_changed_declared_is_reset() -> void:
	var lock := {"a": {"autoloads": {"A": "res://addons/a/a.gd"}}}
	var r := Effects.plan(_input({"a": _pkg({"A": "res://addons/a/a.gd"})}, lock, [["A", "res://other.gd"]]))
	check(r.ok, "ok")
	check_eq(r.set, {"A": "res://addons/a/a.gd"}, "reset")
	check_eq(r.warnings, PackedStringArray(["autoload A: changed by hand; reset to res://addons/a/a.gd."]), "warning")


func test_plan_missing_line_readded() -> void:
	var lock := {"a": {"autoloads": {"A": "res://addons/a/a.gd"}}}
	var r := Effects.plan(_input({"a": _pkg({"A": "res://addons/a/a.gd"})}, lock, []))
	check(r.ok, "ok")
	check_eq(r.warnings.size(), 0, "silent")
	check_eq(r.set, {"A": "res://addons/a/a.gd"}, "re-added")


func test_plan_conflict_two_packages() -> void:
	var r := Effects.plan(_input({
		"savekit": _pkg({"SaveManager": "res://addons/savekit/save_manager.gd"}),
		"savestate": _pkg({"SaveManager": "res://addons/savestate/manager.gd"}),
	}))
	check(not r.ok, "not ok")
	check_eq(r.conflicts.size(), 1, "one line")
	check_eq(r.conflicts[0], "autoload SaveManager: declared by savekit (res://addons/savekit/save_manager.gd) and by savestate (res://addons/savestate/manager.gd). Remove one of them, or set \"autoloads\": {} on one entry in addonkit.cfg if you register it yourself.", "copy")


func test_plan_conflict_other_owner_stays() -> void:
	var lock := {"a": {"autoloads": {"X": "res://addons/a/x.gd"}}}
	var r := Effects.plan(_input({"a": _pkg({"X": "res://addons/a/x.gd"}), "b": _pkg({"X": "res://addons/b/x.gd"})}, lock, [["X", "*res://addons/a/x.gd"]]))
	check(not r.ok, "not ok")
	check(_conflicts(r).contains("autoload X: declared by a (res://addons/a/x.gd) and by b (res://addons/b/x.gd)"), _conflicts(r))


func test_plan_takeover_leaving_owner() -> void:
	var lock := {"a": {"autoloads": {"X": "res://addons/a/x.gd"}}}
	var r := Effects.plan(_input({"b": _pkg({"X": "res://addons/b/x.gd"})}, lock, [["X", "*res://addons/a/x.gd"]]))
	check(r.ok, _conflicts(r))
	check_eq(r.set, {"X": "res://addons/b/x.gd"}, "taken over")
	check_eq(r.remove.size(), 0, "not removed")
	check_eq(r.owned.b.autoloads, {"X": "res://addons/b/x.gd"}, "owned by b")
	check_eq(r.owned_before, PackedStringArray(["X"]), "owned before")


func test_plan_adopt_identical_unowned() -> void:
	var r := Effects.plan(_input({"ggs": _pkg({"GGS": GGS_GM})}, {"ggs": {}}, [["GGS", "*" + GGS_GM]]))
	check(r.ok, _conflicts(r))
	check(r.owned.ggs.autoloads.has("GGS"), "adopted")
	check_eq(r.conflicts.size(), 0, "no conflicts")


func test_plan_conflict_user_entry() -> void:
	var r := Effects.plan(_input({"a": _pkg({"A": "res://addons/a/a.gd"})}, {}, [["A", "*res://mine.gd"]]))
	check(not r.ok, "not ok")
	check_eq(r.conflicts[0], "autoload A: already in project.godot as *res://mine.gd (user). Remove it from Project Settings > Autoload, or set \"autoloads\": {} on a in addonkit.cfg.", "copy")
	var r2 := Effects.plan(_input({"a": _pkg({"A": "res://addons/a/a.gd"})}, {}, [["A", "res://addons/a/a.gd"]]))
	check(not r2.ok, "no star is not identical")


func test_plan_remove_dropped_owned() -> void:
	var lock := {"a": {"autoloads": {"A": "res://addons/a/a.gd"}}, "b": {"autoloads": {"B": "res://addons/b/b.gd"}}}
	var r := Effects.plan(_input({"a": _pkg()}, lock, [["A", "*res://addons/a/a.gd"], ["B", "*res://addons/b/b.gd"]]))
	check(r.ok, "ok")
	check_eq(r.remove, PackedStringArray(["A", "B"]), "both removed")
	check_eq(r.set, {}, "nothing set")


func test_plan_hand_changed_left_with_warning() -> void:
	var lock := {"a": {"autoloads": {"A": "res://addons/a/a.gd"}}}
	var r := Effects.plan(_input({"a": _pkg()}, lock, [["A", "*res://mine.gd"]]))
	check(r.ok, "ok")
	check_eq(r.remove.size(), 0, "left")
	check_eq(r.warnings, PackedStringArray(["autoload A: changed by hand; left as it is."]), "warning")


func test_plan_order_deps_first() -> void:
	var r := Effects.plan(_input({
		"a": _pkg({"A1": "res://addons/a/1.gd", "A2": "res://addons/a/2.gd"}),
		"b": _pkg({"B": "res://addons/b/b.gd"}),
	}, {}, [], [], ["b", "a"]))
	check(r.ok, "ok")
	var names := []
	for w in r.want:
		names.append(w.name)
	check_eq(names, ["B", "A1", "A2"], "order")


func test_plan_path_outside_package() -> void:
	var r := Effects.plan(_input({"p": _pkg({"A": "res://ggs/seed/a.gd"}, {"ggs/seed": "seed"})}))
	check(not r.ok, "not ok")
	check_eq(r.conflicts[0], "autoload A: res://ggs/seed/a.gd is not inside p's files (its addon folder or a managed extra path)", "copy")
	var r2 := Effects.plan(_input({"p": _pkg({"A": "res://ggs/m/a.gd"}, {"ggs/m": "managed"})}))
	check(r2.ok, "managed ok")


func test_plan_path_create() -> void:
	var r := Effects.plan(_input({"p": _pkg({}, {"ggs/c": "managed"})}))
	check(r.ok, "ok")
	check_eq(r.paths_swap, [{"owner": "p", "rel": "ggs/c"}], "swap")
	check_eq(r.owned.p.files, ["ggs/c"], "files")


func test_plan_path_replace_owned() -> void:
	var lock := {"p": {"files": ["ggs/c"]}}
	var r := Effects.plan(_input({"p": _pkg({}, {"ggs/c": "managed"})}, lock, [], ["ggs/c"]))
	check(r.ok, _conflicts(r))
	check_eq(r.paths_swap, [{"owner": "p", "rel": "ggs/c"}], "swap")
	check_eq(r.paths_remove.size(), 0, "no remove")


func test_plan_path_overlap_two_packages() -> void:
	var r := Effects.plan(_input({"a": _pkg({}, {"ggs": "managed"}), "b": _pkg({}, {"ggs/scripts": "managed"})}))
	check(not r.ok, "not ok")
	check_eq(r.conflicts.size(), 1, "one")
	check_eq(r.conflicts[0], "path ggs/scripts: declared by a and by b.", "copy")
	var r2 := Effects.plan(_input({"a": _pkg({}, {"ggsx": "managed"}), "b": _pkg({}, {"ggs": "managed"})}))
	check(r2.ok, "sibling prefix is not overlap")


func test_plan_path_overlap_other_owner_stays() -> void:
	var lock := {"a": {"files": ["ggs"]}}
	var r := Effects.plan(_input({"a": _pkg({}, {"ggs": "managed"}), "b": _pkg({}, {"ggs/scripts": "managed"})}, lock, [], ["ggs"]))
	check(not r.ok, "not ok")
	check(_conflicts(r).contains("path ggs/scripts: declared by a and by b."), _conflicts(r))


func test_plan_path_takeover_leaving_owner() -> void:
	var lock := {"a": {"files": ["ggs/c"]}}
	var r := Effects.plan(_input({"b": _pkg({}, {"ggs/c": "managed"})}, lock, [], ["ggs/c"]))
	check(r.ok, _conflicts(r))
	check_eq(r.paths_swap, [{"owner": "b", "rel": "ggs/c"}], "swap")
	check_eq(r.paths_remove.size(), 0, "taken over, not removed")


func test_plan_path_unowned_conflict() -> void:
	var r := Effects.plan(_input({"p": _pkg({}, {"ggs/c": "managed"})}, {}, [], ["ggs/c"]))
	check(not r.ok, "not ok")
	check_eq(r.conflicts[0], "path ggs/c: already exists and is not managed by addonkit. Move it away, or re-run `add p` with --adopt.", "copy")


func test_plan_path_unowned_adopt() -> void:
	var r := Effects.plan(_input({"p": _pkg({}, {"ggs/c": "managed"}, true)}, {}, [], ["ggs/c"]))
	check(r.ok, _conflicts(r))
	check_eq(r.paths_swap, [{"owner": "p", "rel": "ggs/c"}], "swap")
	check_eq(r.owned.p.files, ["ggs/c"], "owned")


func test_plan_seed_exists_skipped() -> void:
	var r := Effects.plan(_input({"p": _pkg({}, {"s/a": "seed", "s/b": "seed"})}, {}, [], ["s/a"]))
	check(r.ok, "ok")
	check_eq(r.paths_seed, [{"owner": "p", "rel": "s/b"}], "only absent seeded")
	check_eq(r.owned.p.files, [], "seeds not owned")


func test_plan_seed_overlaps_managed_conflict() -> void:
	var r := Effects.plan(_input({"a": _pkg({}, {"ggs": "managed"}), "b": _pkg({}, {"ggs/s": "seed"})}))
	check(not r.ok, "not ok")
	check(_conflicts(r).contains("path ggs/s: declared by"), _conflicts(r))
	var r2 := Effects.plan(_input({"a": _pkg({}, {"ggs/s": "seed"}), "b": _pkg({}, {"ggs": "managed"})}))
	check(not r2.ok, "order independent")


func test_plan_remove_leaving_package_paths() -> void:
	var lock := {"a": {"files": ["x/one", "x/two"]}, "c": {"files": ["y"]}}
	var r := Effects.plan(_input({"a": _pkg({}, {"x/one": "managed"})}, lock))
	check(r.ok, "ok")
	check_eq(r.paths_remove, [{"owner": "a", "rel": "x/two"}, {"owner": "c", "rel": "y"}], "removed")


func test_plan_wider_path_over_user_files_conflicts() -> void:
	var lock := {"p": {"files": ["ggs/c"]}}
	var r := Effects.plan(_input({"p": _pkg({}, {"ggs": "managed"})}, lock, [], ["ggs", "ggs/c"]))
	check(not r.ok, "not ok")
	check(_conflicts(r).contains("path ggs: already exists and is not managed by addonkit"), _conflicts(r))
	var r2 := Effects.plan(_input({"p": _pkg({}, {"ggs": "managed"}, true)}, lock, [], ["ggs", "ggs/c"]))
	check(r2.ok, "adopt allows it")
	var lock2 := {"a": {"files": ["ggs/c"]}}
	var r3 := Effects.plan(_input({"b": _pkg({}, {"ggs": "managed"})}, lock2, [], ["ggs"]))
	check(not r3.ok, "leaving owner's child does not own the wider path")


func test_plan_released_name_and_path_taken_over() -> void:
	var lock := {"a": {"autoloads": {"X": "res://addons/a/x.gd"}, "files": ["ggs/c"]}}
	var r := Effects.plan(_input({"a": _pkg(), "b": _pkg({"X": "res://addons/b/x.gd"}, {"ggs/c": "managed"})}, lock, [["X", "*res://addons/a/x.gd"]], ["ggs/c"]))
	check(r.ok, _conflicts(r))
	check_eq(r.set, {"X": "res://addons/b/x.gd"}, "taken over")
	check_eq(r.paths_swap, [{"owner": "b", "rel": "ggs/c"}], "path taken over")
	check_eq(r.paths_remove.size(), 0, "not removed")


func test_plan_takeover_hand_changed_warns() -> void:
	var lock := {"a": {"autoloads": {"X": "res://addons/a/x.gd"}}}
	var r := Effects.plan(_input({"b": _pkg({"X": "res://addons/b/x.gd"})}, lock, [["X", "*res://mine.gd"]]))
	check(r.ok, "ok")
	check_eq(r.warnings, PackedStringArray(["autoload X: changed by hand; reset to res://addons/b/x.gd."]), "warning")


func test_plan_conflicts_not_duplicated() -> void:
	var lock := {"a": {"files": ["ggs/a", "ggs/b"]}}
	var r := Effects.plan(_input({"a": _pkg({}, {"ggs": "managed"}), "b": _pkg({}, {"ggs/scripts": "managed"})}, lock, [], ["ggs"]))
	var seen := {}
	for c in r.conflicts:
		check(not seen.has(c), "unique: %s" % c)
		seen[c] = true


func test_plan_overlap_within_one_package() -> void:
	var r := Effects.plan(_input({"p": _pkg({}, {"ggs": "managed", "ggs/s": "seed"})}))
	check(not r.ok, "not ok")
	check_eq(r.conflicts[0], "path ggs/s: declared twice by p (overlaps ggs).", "copy")


func test_plan_exists_callable_missing_fails_closed() -> void:
	var r := Effects.plan({"packages": {"p": _pkg({}, {"a": "managed"})}, "order": ["p"], "lock": {}, "project": []})
	check(not r.ok, "not ok")
	check_eq(r.conflicts[0], "internal: exists callable missing", "copy")


func test_plan_adopt_has_no_effect_on_autoloads() -> void:
	var r := Effects.plan(_input({"a": _pkg({"A": "res://addons/a/a.gd"}, {}, true)}, {}, [["A", "*res://mine.gd"]]))
	check(not r.ok, "user entry still conflicts with adopt")


func test_plan_identical_value_outside_package_files_conflicts() -> void:
	var r := Effects.plan(_input({"a": _pkg({"A": "res://elsewhere/a.gd"})}, {}, [["A", "*res://elsewhere/a.gd"]]))
	check(not r.ok, "not ok")
	check(_conflicts(r).contains("autoload A: res://elsewhere/a.gd is not inside a's files"), _conflicts(r))


func test_merge_rejects_builtin_type_names() -> void:
	for n in ["Vector2", "String", "int", "PackedByteArray", "Dictionary"]:
		var r := Effects.merge("p", {}, {"autoloads": {n: "a.gd"}})
		check(not r.ok, "rejects %s" % n)
		check(r.error.contains("built-in type"), "says why: " + r.error)


func test_plan_seed_inside_removed_path_warns() -> void:
	var lock := {"old": {"autoloads": {}, "files": ["ggs"]}}
	var r := Effects.plan(_input({"p": _pkg({}, {"ggs/settings": "seed", "other": "seed"})}, lock, [], ["ggs", "ggs/settings", "other"]))
	check(r.ok, "ok " + _conflicts(r))
	check_eq(r.paths_seed, [], "nothing seeded now")
	check_eq(r.paths_remove, [{"owner": "old", "rel": "ggs"}], "ggs removed")
	check_eq(r.warnings, PackedStringArray(["path ggs/settings: will be copied on the next install (it sits inside ggs, removed in this run)."]), "warns once: " + str(r.warnings))
