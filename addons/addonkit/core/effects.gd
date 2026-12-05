extends RefCounted
## Declared effects of an addon (autoloads and extra paths): parse the author's
## plugin.cfg, validate, and merge with the consumer's addonkit.cfg metadata.
## Pure and static; never executes addon code.

const AUTOLOAD_EXTS := ["gd", "tscn", "scn"]
const MODES := ["managed", "seed"]
const RESERVED_FIRST := ["addons", ".godot", ".import", ".git"]
const RESERVED_EXACT := ["project.godot", "addonkit.cfg", "addonkit.lock", "export_presets.cfg", ".gitignore"]


static func parse_author(plugin_cfg_text: String) -> Dictionary:
	var cfg := ConfigFile.new()
	var err := cfg.parse(plugin_cfg_text)
	if err != OK:
		return {"ok": false, "error": "cannot parse plugin.cfg (%s)" % error_string(err), "declared": {}}
	var declared := {}
	for section in ["autoloads", "extra_paths"]:
		if not cfg.has_section(section):
			continue
		var d := {}
		for key in cfg.get_section_keys(section):
			d[key] = str(cfg.get_value(section, key))
		declared[section] = d
	return {"ok": true, "error": "", "declared": declared}


## "" when `rel` is a safe project-relative path, else the reason.
static func path_error(rel: String) -> String:
	if rel == "":
		return "path is empty"
	if rel.begins_with("/") or rel.begins_with("res://"):
		return "path must be relative to res://"
	if rel.contains("\\"):
		return "path must not contain backslashes"
	if rel.length() >= 2 and rel[1] == ":":
		return "path must not start with a drive letter"
	var segs := rel.split("/")
	for s in segs:
		if s == "" or s == "." or s == "..":
			return "path has an empty, '.' or '..' segment"
	if segs[0].to_lower() in RESERVED_FIRST:
		return "path may not be under '%s'" % segs[0]
	if rel.to_lower() in RESERVED_EXACT:
		return "path '%s' is reserved" % rel
	return ""


static func merge(name: String, consumer: Dictionary, declared: Dictionary) -> Dictionary:
	var out := {"ok": false, "error": "", "autoloads": {}, "extra_paths": {}}
	var autoloads := {}
	var from_consumer := consumer.has("autoloads")
	var src: Dictionary = consumer["autoloads"] if from_consumer else declared.get("autoloads", {})
	for an in src:
		var an_s := str(an)
		var p := str(src[an])
		if not an_s.is_valid_identifier():
			return _fail(out, name, "autoload '%s' is not a valid identifier" % an_s)
		if ClassDB.class_exists(an_s) or Engine.has_singleton(an_s):
			return _fail(out, name, "autoload '%s' collides with a built-in class or singleton" % an_s)
		if is_builtin_type(an_s):
			return _fail(out, name, "autoload '%s' collides with a built-in type" % an_s)
		if not from_consumer and not p.begins_with("res://"):
			var pe_rel := path_error(p)
			if pe_rel != "":
				return _fail(out, name, "autoload '%s' path '%s': %s" % [an_s, p, pe_rel])
			p = "res://addons/%s/%s" % [name, p]
		if not p.begins_with("res://"):
			return _fail(out, name, "autoload '%s' path '%s' must start with res://" % [an_s, p])
		if has_dot_segments(p):
			return _fail(out, name, "autoload '%s' path '%s' has an empty, '.' or '..' segment" % [an_s, p])
		if p.get_extension() not in AUTOLOAD_EXTS:
			return _fail(out, name, "autoload '%s' path '%s' must be a .gd, .tscn or .scn file" % [an_s, p])
		autoloads[an_s] = p
	var extra := {}
	var esrc: Dictionary = consumer["extra_paths"] if consumer.has("extra_paths") else declared.get("extra_paths", {})
	for rel in esrc:
		var rel_s := str(rel)
		var mode := str(esrc[rel])
		var pe := path_error(rel_s)
		if pe != "":
			return _fail(out, name, "extra path '%s': %s" % [rel_s, pe])
		if mode not in MODES:
			return _fail(out, name, "extra path '%s' has mode '%s'; use \"managed\" or \"seed\"" % [rel_s, mode])
		extra[rel_s] = mode
	out.ok = true
	out.autoloads = autoloads
	out.extra_paths = extra
	return out


## True when `n` names a Variant type (int, String, Vector2, ...).
static func is_builtin_type(n: String) -> bool:
	for i in range(TYPE_MAX):
		if type_string(i) == n:
			return true
	return false


static func owns_path(name: String, managed: Array, res_path: String) -> bool:
	if has_dot_segments(res_path):
		return false
	if res_path.begins_with("res://addons/%s/" % name):
		return true
	for m in managed:
		var full := "res://" + str(m)
		if res_path == full or res_path.begins_with(full + "/"):
			return true
	return false


static func _plan_empty() -> Dictionary:
	return {"ok": true, "conflicts": PackedStringArray(), "warnings": PackedStringArray(), "want": [], "owned_before": PackedStringArray(), "set": {}, "remove": PackedStringArray(), "paths_swap": [], "paths_seed": [], "paths_remove": [], "owned": {}}


## Preflight for the whole target state. Pure: no file system, no project access
## except through `input.exists` (rel -> bool). See the design spec, "Preflight and
## conflict rules (#20)". Collects every conflict; `ok` is false iff there is one.
## Contract: every `paths_remove` entry is applied BEFORE `paths_swap` and
## `paths_seed` (the applier relies on it). A seed path that exists at plan time
## inside a path being removed in this run is skipped, with a warning that the
## next install copies it.
static func plan(input: Dictionary) -> Dictionary:
	var packages: Dictionary = input.get("packages", {})
	var order: Array = input.get("order", [])
	var lock: Dictionary = input.get("lock", {})
	var exists: Callable = input.get("exists", Callable())
	if not exists.is_valid():
		var fail := _plan_empty()
		fail.ok = false
		fail.conflicts = PackedStringArray(["internal: exists callable missing"])
		return fail
	var project := {}
	for e in input.get("project", []):
		if not project.has(e[0]):
			project[e[0]] = str(e[1])

	# Lock ownership: autoload name -> [owner, path]; owned names in lock order.
	var lock_autoload := {}
	var owned_before := PackedStringArray()
	for q in lock:
		var la: Dictionary = lock[q].get("autoloads", {})
		for n in la:
			if not lock_autoload.has(n):
				lock_autoload[n] = [str(q), str(la[n])]
				owned_before.append(str(n))

	var conflicts := PackedStringArray()
	var warnings := PackedStringArray()
	var accepted := {} # pkg -> {name: true}
	var claimed_autoloads := {} # name -> [pkg, path]
	var claimed_paths := [] # {rel, owner, mode}
	var paths_swap := []
	var paths_seed := []
	var files_of := {} # pkg -> Array of rels (owned managed)
	var owned := {}
	var skipped_seeds := [] # seed rels that exist now

	for p in order:
		if not packages.has(p):
			continue
		var pk: Dictionary = packages[p]
		var autoloads: Dictionary = pk.get("autoloads", {})
		var extra: Dictionary = pk.get("extra_paths", {})
		var adopt: bool = pk.get("adopt", false)
		var managed := []
		for rel in extra:
			if extra[rel] == "managed":
				managed.append(str(rel))
		accepted[p] = {}
		files_of[p] = []
		owned[p] = {"autoloads": {}, "files": files_of[p]}

		var an: Array = autoloads.keys()
		an.sort()
		for n in an:
			var path := str(autoloads[n])
			if not owns_path(p, managed, path):
				conflicts.append("autoload %s: %s is not inside %s's files (its addon folder or a managed extra path)" % [n, path, p])
				continue
			if claimed_autoloads.has(n):
				var c: Array = claimed_autoloads[n]
				conflicts.append("autoload %s: declared by %s (%s) and by %s (%s). Remove one of them, or set \"autoloads\": {} on one entry in addonkit.cfg if you register it yourself." % [n, c[0], c[1], p, path])
				continue
			claimed_autoloads[n] = [p, path]
			var cur = project.get(n)
			var want_value := "*" + path
			if lock_autoload.has(n):
				var lo: Array = lock_autoload[n]
				if lo[0] == p:
					if cur != null and cur != "*" + lo[1] and cur != want_value:
						warnings.append("autoload %s: changed by hand; reset to %s." % [n, path])
				else:
					# The previous owner leaves, or stays but no longer declares the
					# name (released): take over. A staying owner that still declares
					# it is reported as a declaration conflict when it is reached.
					if cur != null and cur != "*" + lo[1] and cur != want_value:
						warnings.append("autoload %s: changed by hand; reset to %s." % [n, path])
			elif cur != null and cur != want_value:
				conflicts.append("autoload %s: already in project.godot as %s (user). Remove it from Project Settings > Autoload, or set \"autoloads\": {} on %s in addonkit.cfg." % [n, cur, p])
				continue
			accepted[p][n] = true
			owned[p].autoloads[n] = path

		var ep: Array = extra.keys()
		ep.sort()
		for rel_v in ep:
			var rel := str(rel_v)
			var mode := str(extra[rel_v])
			var clash := false
			for c in claimed_paths:
				if c.owner == p and _overlap(c.rel, rel):
					conflicts.append("path %s: declared twice by %s (overlaps %s)." % [rel, p, c.rel])
					clash = true
					break
				if c.owner != p and _overlap(c.rel, rel) and (mode == "managed" or c.mode == "managed"):
					conflicts.append("path %s: declared by %s and by %s." % [rel, c.owner, p])
					clash = true
					break
			if clash:
				continue
			claimed_paths.append({"rel": rel, "owner": p, "mode": mode})
			if mode == "seed":
				if exists.call(rel):
					skipped_seeds.append(rel)
					continue
				paths_seed.append({"owner": p, "rel": rel})
				continue
			# Owned only when `rel` is a lock file or inside one (any owner: the
			# same package, a leaving one, or one that stays but dropped it). A
			# lock file merely inside `rel` does not make the wider path ours.
			var own := false
			for q in lock:
				for f in lock[q].get("files", []):
					var fs := str(f)
					if rel == fs or rel.begins_with(fs + "/"):
						own = true
			if not own and exists.call(rel) and not adopt:
				conflicts.append("path %s: already exists and is not managed by addonkit. Move it away, or re-run `add %s` with --adopt." % [rel, p])
				continue
			paths_swap.append({"owner": p, "rel": rel})
			files_of[p].append(rel)

	var want := []
	var set := {}
	for p in order:
		if not packages.has(p):
			continue
		for n in packages[p].get("autoloads", {}):
			if accepted[p].has(n):
				want.append({"name": n, "path": str(packages[p].autoloads[n])})
				set[n] = str(packages[p].autoloads[n])

	var remove := PackedStringArray()
	for n in owned_before:
		if set.has(n):
			continue
		if not project.has(n):
			continue
		if project[n] == "*" + lock_autoload[n][1]:
			remove.append(n)
		else:
			warnings.append("autoload %s: changed by hand; left as it is." % n)

	var new_managed := {}
	for s in paths_swap:
		new_managed[s.rel] = true
	var paths_remove := []
	for q in lock:
		for f in lock[q].get("files", []):
			if not new_managed.has(str(f)):
				paths_remove.append({"owner": str(q), "rel": str(f)})
	for rel in skipped_seeds:
		for e in paths_remove:
			if rel == e.rel or rel.begins_with(e.rel + "/"):
				warnings.append("path %s: will be copied on the next install (it sits inside %s, removed in this run)." % [rel, e.rel])
				break

	return {
		"ok": conflicts.is_empty(),
		"conflicts": conflicts,
		"warnings": warnings,
		"want": want,
		"owned_before": owned_before,
		"set": set,
		"remove": remove,
		"paths_swap": paths_swap,
		"paths_seed": paths_seed,
		"paths_remove": paths_remove,
		"owned": owned,
	}


## Equal, or one is a prefix of the other followed by "/".
static func _overlap(a: String, b: String) -> bool:
	return a == b or a.begins_with(b + "/") or b.begins_with(a + "/")


static func _fail(out: Dictionary, name: String, msg: String) -> Dictionary:
	out.ok = false
	out.error = "%s: %s" % [name, msg]
	return out


## True when a res:// path has an empty, "." or ".." segment after the scheme.
static func has_dot_segments(res_path: String) -> bool:
	var rest := res_path.trim_prefix("res://")
	for s in rest.split("/"):
		if s == "" or s == "." or s == "..":
			return true
	return false
