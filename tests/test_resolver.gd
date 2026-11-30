extends "res://tests/suite.gd"

const Semver = preload("res://addons/addonkit/core/semver.gd")
const Resolver = preload("res://addons/addonkit/core/resolver.gd")


## In-memory provider. graph: name -> {version_string: deps_dict}; a key
## "<source>#<name>" overrides that name for that source only.
## Tags are "v<version>". versions_calls / deps_calls count fetches.
class FakeProvider:
	extends RefCounted

	var graph: Dictionary = {}
	var fail_versions: Dictionary = {} # name -> error
	var versions_calls := 0
	var deps_calls := 0

	func _init(g: Dictionary) -> void:
		graph = g

	func _repo(name: String, spec: Dictionary) -> Dictionary:
		return graph.get(String(spec.get("source", "")) + "#" + name, graph.get(name, {}))

	func versions(name: String, spec: Dictionary) -> Dictionary:
		versions_calls += 1
		if fail_versions.has(name):
			return {"ok": false, "versions": [], "error": fail_versions[name]}
		var out: Array = []
		for v in _repo(name, spec).keys():
			out.append({"version": Semver.parse(v), "tag": "v" + v})
		out.sort_custom(func(a, b): return Semver.compare(a.version, b.version) < 0)
		return {"ok": true, "versions": out, "error": ""}

	func deps_of(name: String, spec: Dictionary, tag: String) -> Dictionary:
		deps_calls += 1
		var v := tag.substr(1)
		return {"ok": true, "deps": _repo(name, spec).get(v, {}), "error": ""}


func _spec(name: String, range_s: String) -> Dictionary:
	return {"source": "github:o/" + name, "version": range_s}


func _ver(res: Dictionary, name: String) -> String:
	if not res.picks.has(name):
		return "<missing>"
	return Semver.to_str(res.picks[name].version)


func test_single_root() -> void:
	var p := FakeProvider.new({"a": {"1.0.0": {}, "1.2.0": {}, "2.0.0": {}}})
	var root := {"a": _spec("a", "^1.0.0")}
	var res: Dictionary = await Resolver.new().resolve(root, p, "min")
	check(res.ok, "min ok")
	check_eq(_ver(res, "a"), "1.0.0", "min picks 1.0.0")
	check_eq(res.picks.a.tag, "v1.0.0", "tag")
	check_eq(res.picks.a.spec, root.a, "spec kept")
	check_eq(res.picks.a.requested_by, ["<root>"], "requested_by root")
	res = await Resolver.new().resolve(root, p, "latest")
	check(res.ok, "latest ok")
	check_eq(_ver(res, "a"), "1.2.0", "latest picks 1.2.0")


func test_transitive() -> void:
	var p := FakeProvider.new({
		"a": {"1.0.0": {"b": _spec("b", "^0.1.0")}},
		"b": {"0.1.0": {}, "0.1.4": {}, "0.2.0": {}},
	})
	var res: Dictionary = await Resolver.new().resolve({"a": _spec("a", "^1.0.0")}, p)
	check(res.ok, "ok")
	check_eq(res.picks.keys().size(), 2, "two picks")
	check_eq(_ver(res, "a"), "1.0.0", "a")
	check_eq(_ver(res, "b"), "0.1.0", "b")
	check_eq(res.picks.b.requested_by, ["a"], "b requested_by a")


func test_mvs_max_of_minimums() -> void:
	var p := FakeProvider.new({
		"a": {"1.0.0": {"b": _spec("b", "^1.3.0")}},
		"b": {"1.0.0": {}, "1.1.0": {}, "1.3.0": {}, "1.9.0": {}},
	})
	var root := {"b": _spec("b", "^1.1.0"), "a": _spec("a", "^1.0.0")}
	var res: Dictionary = await Resolver.new().resolve(root, p)
	check(res.ok, "ok")
	check_eq(_ver(res, "b"), "1.3.0", "b is max of minimums")
	check_eq(res.picks.b.requested_by, ["<root>", "a"], "b requested_by both")


func test_conflict_names_both() -> void:
	var p := FakeProvider.new({
		"a": {"1.0.0": {"b": _spec("b", "^2.0.0")}},
		"b": {"1.0.0": {}, "2.0.0": {}},
	})
	var root := {"b": _spec("b", "^1.0.0"), "a": _spec("a", "^1.0.0")}
	var res: Dictionary = await Resolver.new().resolve(root, p)
	check(not res.ok, "conflict fails")
	for needle in ["b", "^1.0.0", "<root>", "^2.0.0", "a"]:
		check(res.error.contains(needle), "error mentions " + needle)
	check_eq(res.error, "b: no version satisfies ^1.0.0 (from <root>) and ^2.0.0 (from a)", "exact format")


func test_cycle() -> void:
	var p := FakeProvider.new({
		"a": {"1.0.0": {"b": _spec("b", "^1.0.0")}},
		"b": {"1.0.0": {"a": _spec("a", "^1.0.0")}},
	})
	var res: Dictionary = await Resolver.new().resolve({"a": _spec("a", "^1.0.0")}, p)
	check(res.ok, "cycle ok")
	check_eq(_ver(res, "a"), "1.0.0", "a")
	check_eq(_ver(res, "b"), "1.0.0", "b")
	check_eq(res.picks.a.requested_by, ["<root>", "b"], "a requested_by root and b")
	check_eq(p.versions_calls, 2, "versions fetched once per name")
	check_eq(p.deps_calls, 2, "deps fetched once per tag")


func test_source_mismatch_errors() -> void:
	var p := FakeProvider.new({
		"a": {"1.0.0": {"b": {"source": "github:other/b", "version": "^1.0.0"}}},
		"b": {"1.0.0": {}},
	})
	var root := {"b": _spec("b", "^1.0.0"), "a": _spec("a", "^1.0.0")}
	var res: Dictionary = await Resolver.new().resolve(root, p)
	check(not res.ok, "mismatch fails")
	for needle in ["b", "<root>", "a", "github:o/b", "github:other/b"]:
		check(res.error.contains(needle), "error mentions " + needle)
	check_eq(res.error, "b: conflicting sources: github:o/b (from <root>) and github:other/b (from a); make both point at the same repository", "exact message")


func test_retraction() -> void:
	var p := FakeProvider.new({
		"a": {"1.0.0": {"c": _spec("c", "^1.0.0")}, "1.1.0": {}},
		"b": {"1.0.0": {"a": _spec("a", "^1.1.0")}},
		"c": {"1.0.0": {}},
	})
	var root := {"a": _spec("a", "^1.0.0"), "b": _spec("b", "^1.0.0")}
	var res: Dictionary = await Resolver.new().resolve(root, p)
	check(res.ok, "ok")
	check_eq(_ver(res, "a"), "1.1.0", "a bumped by b")
	check(not res.picks.has("c"), "c retracted")
	check_eq(res.picks.a.requested_by, ["<root>", "b"], "a requested_by")


func test_no_version_for_range() -> void:
	var p := FakeProvider.new({"a": {"1.0.0": {}, "1.2.0": {}}})
	var res: Dictionary = await Resolver.new().resolve({"a": _spec("a", "^3.0.0")}, p)
	check(not res.ok, "fails")
	check_eq(res.error, "a: no version satisfies ^3.0.0 (from <root>); available: 1.0.0, 1.2.0", "message")
	p = FakeProvider.new({})
	res = await Resolver.new().resolve({"z": _spec("z", "*")}, p)
	check_eq(res.error, "z: no version satisfies * (from <root>); available: none", "none available")


func test_provider_error() -> void:
	var p := FakeProvider.new({"a": {"1.0.0": {}}})
	p.fail_versions["a"] = "a: GitHub rate limit; set GITHUB_TOKEN"
	var res: Dictionary = await Resolver.new().resolve({"a": _spec("a", "*")}, p)
	check(not res.ok, "fails")
	check_eq(res.error, "a: GitHub rate limit; set GITHUB_TOKEN", "error passed through")


func test_default_range_and_three_way_conflict() -> void:
	var p := FakeProvider.new({
		"a": {"1.0.0": {"x": _spec("x", "^2.0.0")}},
		"b": {"1.0.0": {"x": _spec("x", "^3.0.0")}},
		"x": {"1.0.0": {}, "2.0.0": {}, "3.0.0": {}},
	})
	var root := {"x": {"source": "github:o/x"}}
	var res: Dictionary = await Resolver.new().resolve(root, p)
	check(res.ok, "missing version means *")
	check_eq(_ver(res, "x"), "1.0.0", "* min picks lowest")
	root = {"x": _spec("x", "^1.0.0"), "a": _spec("a", "*"), "b": _spec("b", "*")}
	res = await Resolver.new().resolve(root, p)
	check_eq(res.error, "x: no version satisfies ^1.0.0 (from <root>) and ^2.0.0 (from a) and ^3.0.0 (from b)", "three-way")


func test_cache_keyed_by_source() -> void:
	var p := FakeProvider.new({
		"a": {
			"1.0.0": {"x": {"source": "github:old/x", "version": "^1.0.0"}},
			"1.1.0": {"x": {"source": "github:new/x", "version": "^2.0.0"}},
		},
		"b": {"1.0.0": {"a": _spec("a", "^1.1.0")}},
		"github:old/x#x": {"1.0.0": {}, "2.0.0": {}},
		"github:new/x#x": {"2.5.0": {}},
	})
	var root := {"a": _spec("a", "^1.0.0"), "b": _spec("b", "^1.0.0")}
	var res: Dictionary = await Resolver.new().resolve(root, p)
	check(res.ok, "ok")
	check_eq(_ver(res, "a"), "1.1.0", "a bumped")
	check_eq(_ver(res, "x"), "2.5.0", "x from NEW's list")
	check_eq(res.picks.x.tag, "v2.5.0", "x tag from NEW")
	check_eq(res.picks.x.spec.source, "github:new/x", "x spec from NEW")


func test_oscillating_graph_converges() -> void:
	var p := FakeProvider.new({
		"a": {"1.0.0": {"b": _spec("b", "^1.5.0")}, "1.1.0": {}},
		"b": {"1.0.0": {}, "1.5.0": {"a": _spec("a", "^1.1.0")}},
	})
	var root := {"a": _spec("a", "^1.0.0"), "b": _spec("b", "^1.0.0")}
	var res: Dictionary = await Resolver.new().resolve(root, p)
	check(res.ok, "ok: " + res.error)
	check_eq(_ver(res, "a"), "1.1.0", "a = 1.1.0")
	check_eq(_ver(res, "b"), "1.5.0", "b = 1.5.0")
	check_eq(res.picks.a.requested_by, ["<root>", "b"], "a requested_by live")
	check_eq(res.picks.b.requested_by, ["<root>"], "b requested_by live (a@1.0.0 retracted)")


func test_requested_by_root_first() -> void:
	var p := FakeProvider.new({
		"3d": {"1.0.0": {"x": _spec("x", "*")}},
		"m": {"1.0.0": {"x": _spec("x", "*")}},
		"x": {"1.0.0": {}},
	})
	var root := {"m": _spec("m", "*"), "3d": _spec("3d", "*"), "x": _spec("x", "*")}
	var res: Dictionary = await Resolver.new().resolve(root, p)
	check_eq(res.picks.x.requested_by, ["<root>", "3d", "m"], "<root> first, then by name")


func _floor(v: String) -> Dictionary:
	return Semver.parse(v)


func test_opts_floors_min_mode() -> void:
	var p := FakeProvider.new({"a": {"1.0.0": {}, "1.1.0": {}, "1.2.0": {}}})
	var root := {"a": _spec("a", "^1.0.0")}
	var res: Dictionary = await Resolver.new().resolve(root, p, "min", {"floors": {"a": _floor("1.1.0")}})
	check(res.ok, "ok")
	check_eq(_ver(res, "a"), "1.1.0", "floor raises min pick")
	res = await Resolver.new().resolve(root, p, "min", {"floors": {"a": _floor("2.0.0")}})
	check_eq(_ver(res, "a"), "1.0.0", "unsatisfiable floor is ignored")
	res = await Resolver.new().resolve({"a": _spec("a", "^1.2.0")}, p, "min", {"floors": {"a": _floor("1.0.0")}})
	check_eq(_ver(res, "a"), "1.2.0", "range min above floor wins")
	res = await Resolver.new().resolve(root, p, "latest", {"floors": {"a": _floor("1.1.0")}})
	check_eq(_ver(res, "a"), "1.2.0", "latest mode ignores floors")


func test_opts_latest_per_name() -> void:
	var p := FakeProvider.new({
		"a": {"1.0.0": {}, "1.1.0": {}, "1.2.0": {}},
		"b": {"1.0.0": {}, "1.1.0": {}, "1.2.0": {}},
	})
	var root := {"a": _spec("a", "^1.0.0"), "b": _spec("b", "^1.0.0")}
	var opts := {"floors": {"a": _floor("1.0.0"), "b": _floor("1.1.0")}, "latest": {"a": true}}
	var res: Dictionary = await Resolver.new().resolve(root, p, "min", opts)
	check(res.ok, "ok")
	check_eq(_ver(res, "a"), "1.2.0", "a uses latest rule")
	check_eq(_ver(res, "b"), "1.1.0", "b stays at its floor")
	res = await Resolver.new().resolve(root, p, "min", {})
	check_eq(_ver(res, "a"), "1.0.0", "empty opts unchanged (a)")
	check_eq(_ver(res, "b"), "1.0.0", "empty opts unchanged (b)")
