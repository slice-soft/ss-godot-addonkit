extends RefCounted
## Suggests autoloads and extra paths of an addon archive that declares none.
## Text matching only: addon code is never loaded or executed. Results are
## messages for the user; nothing detected is ever applied.

const Archive = preload("res://addons/addonkit/core/archive.gd")

const IGNORED_TOP := ["addons", ".github", "docs", "tests", "test", "project.godot"]
const IGNORED_TOP_PREFIX := ["README", "LICENSE", "CHANGELOG", "icon.svg", "."]
const MAX_HOPS := 8
const MAX_ARG_CHARS := 400
const MAX_CALLS := 200
const MAX_TEXT_BYTES := 1048576


static func _const_map(text: String) -> Dictionary:
	var out := {}
	var re := RegEx.new()
	re.compile("(?m)^[ \\t]*const\\s+(\\w+)\\s*(?::\\s*\\w+)?\\s*:?=\\s*\"([^\"\\n]*)\"")
	for m in re.search_all(text):
		out[m.get_string(1)] = m.get_string(2)
	return out


## Assignments `var x = <expr>` / `var x: T = <expr>` / `var x := <expr>` in the text.
static func _var_map(body: String) -> Dictionary:
	var out := {}
	var re := RegEx.new()
	re.compile("(?m)^[ \\t]*var\\s+(\\w+)\\s*(?::\\s*\\w+)?\\s*:?=\\s*(.+)$")
	for m in re.search_all(body):
		out[m.get_string(1)] = _strip_comment(m.get_string(2)).strip_edges()
	return out


## The line without a trailing `#` comment (a `#` inside a string stays).
static func _strip_comment(line: String) -> String:
	var in_str := false
	var i := 0
	while i < line.length():
		var c := line[i]
		if in_str:
			if c == "\\":
				i += 1
			elif c == "\"":
				in_str = false
		elif c == "\"":
			in_str = true
		elif c == "#":
			return line.substr(0, i)
		i += 1
	return line


## Splits call arguments (text after the opening paren) at top-level commas,
## up to the matching close paren. Returns [] when unbalanced.
static func _split_args(text: String, start: int) -> Array:
	var args: Array = []
	var depth := 0
	var cur := ""
	var in_str := false
	var i := start
	var stop := mini(text.length(), start + MAX_ARG_CHARS)
	while i < stop:
		var c := text[i]
		if in_str:
			cur += c
			if c == "\\" and i + 1 < text.length():
				i += 1
				cur += text[i]
			elif c == "\"":
				in_str = false
		elif c == "\"":
			in_str = true
			cur += c
		elif c == "(" or c == "[" or c == "{":
			depth += 1
			cur += c
		elif c == ")" or c == "]" or c == "}":
			if depth == 0:
				args.append(cur.strip_edges())
				return args
			depth -= 1
			cur += c
		elif c == "," and depth == 0:
			args.append(cur.strip_edges())
			cur = ""
		else:
			cur += c
		i += 1
	return []


static func _is_literal(expr: String) -> bool:
	return expr.length() >= 2 and expr.begins_with("\"") and expr.ends_with("\"") and not expr.substr(1, expr.length() - 2).contains("\"")


## The string an expression stands for, or "" when it cannot be read.
## text_to_id(x) keeps the uid text; get_id_path(x) resolves a uid through the callable.
static func _value(expr: String, consts: Dictionary, vars: Dictionary, resolve_uid: Callable, hops: int) -> String:
	expr = expr.strip_edges()
	if hops > MAX_HOPS or expr == "":
		return ""
	if _is_literal(expr):
		return expr.substr(1, expr.length() - 2)
	for fn in ["ResourceUID.get_id_path(", "ResourceUID.text_to_id("]:
		if expr.begins_with(fn) and expr.ends_with(")"):
			var inner := _value(expr.substr(fn.length(), expr.length() - fn.length() - 1), consts, vars, resolve_uid, hops + 1)
			if fn.begins_with("ResourceUID.get_id_path") and inner.begins_with("uid://"):
				return String(resolve_uid.call(inner))
			return inner
	var re := RegEx.new()
	re.compile("^\\w+$")
	if re.search(expr) != null:
		if vars.has(expr):
			return _value(String(vars[expr]), consts, vars, resolve_uid, hops + 1)
		if consts.has(expr):
			return String(consts[expr])
	return ""


static func autoloads(script_text: String, resolve_uid: Callable) -> Array:
	var out: Array = []
	var consts := _const_map(script_text)
	var call_re := RegEx.new()
	call_re.compile("add_autoload_singleton\\s*\\(")
	var func_re := RegEx.new()
	func_re.compile("(?m)^[ \\t]*(?:static\\s+)?func\\s")
	var func_starts: Array[int] = []
	for f in func_re.search_all(script_text):
		func_starts.append(f.get_start())
	var fi := -1 # index of the last function starting before the current call
	var calls := 0
	for m in call_re.search_all(script_text):
		calls += 1
		if calls > MAX_CALLS:
			break
		var line_start := script_text.rfind("\n", m.get_start()) + 1
		if script_text.substr(line_start, m.get_start() - line_start).strip_edges().begins_with("#"):
			continue
		if script_text.substr(line_start, m.get_start() - line_start).strip_edges().ends_with("func"):
			continue
		var args := _split_args(script_text, m.get_end())
		if args.size() != 2:
			continue
		while fi + 1 < func_starts.size() and func_starts[fi + 1] < m.get_start():
			fi += 1
		var fn_start: int = func_starts[fi] if fi >= 0 else 0
		var vars := _var_map(script_text.substr(fn_start, m.get_start() - fn_start))
		var name := _value(args[0], consts, vars, resolve_uid, 0)
		if name == "" or name.begins_with("uid://"):
			continue
		var path := _value(args[1], consts, vars, resolve_uid, 0)
		if path.begins_with("uid://"):
			path = String(resolve_uid.call(path))
		if path != "" and not path.begins_with("res://"):
			path = ""
		out.append({"name": name, "path": path})
	return out


static func extra_paths(top_entries: PackedStringArray, addon_texts: PackedStringArray, addon_folder: String) -> PackedStringArray:
	var out := PackedStringArray()
	for raw in top_entries:
		var entry := String(raw).get_slice("/", 0)
		if entry == "" or entry == addon_folder or IGNORED_TOP.has(entry) or out.has(entry):
			continue
		var skip := false
		for p in IGNORED_TOP_PREFIX:
			if entry.begins_with(p):
				skip = true
				break
		if skip:
			continue
		var folder_ref := "res://%s/" % entry
		var file_ref := "res://%s\"" % entry
		for t in addon_texts:
			if t.contains(folder_ref) or t.contains(file_ref):
				out.append(entry)
				break
	out.sort()
	return out


static func scan(zip_path: String, prefix: String, plugin_cfg_text: String, name: String) -> Dictionary:
	var root := Archive.root_of(zip_path)
	var entries := Archive.list(zip_path)
	var rel_prefix := prefix.trim_prefix(root)
	var cfg := ConfigFile.new()
	var script_rel := ""
	if cfg.parse(plugin_cfg_text) == OK:
		script_rel = String(cfg.get_value("plugin", "script", "")).strip_edges()
	var found_autoloads: Array = []
	if script_rel != "" and not script_rel.begins_with("/") and not ".." in script_rel.split("/"):
		var text := Archive.read_text(zip_path, prefix + script_rel)
		if text != "" and text.length() <= MAX_TEXT_BYTES:
			var resolver := func(uid: String) -> String:
				var rel := Archive.find_uid(zip_path, root, uid)
				if rel == "":
					return ""
				if (root + rel).begins_with(prefix):
					return "res://addons/%s/%s" % [name, (root + rel).substr(prefix.length())]
				return "res://" + rel
			found_autoloads = autoloads(text, resolver)
	var texts := PackedStringArray()
	var tops := PackedStringArray()
	for e in entries:
		if e.ends_with("/"):
			continue
		var under_addon := e.begins_with(prefix)
		if under_addon and (e.ends_with(".gd") or e.ends_with(".tscn") or e.ends_with(".tres")):
			var t := Archive.read_text(zip_path, e)
			if t.length() <= MAX_TEXT_BYTES:
				texts.append(t)
		if not e.begins_with(root) or (under_addon and rel_prefix == ""):
			continue
		tops.append(e.substr(root.length()))
	var addon_folder := ""
	if rel_prefix != "" and not rel_prefix.begins_with("addons/"):
		addon_folder = rel_prefix.get_slice("/", 0)
	return {"autoloads": found_autoloads, "extra_paths": extra_paths(tops, texts, addon_folder)}


static func messages(name: String, found: Dictionary, have_autoloads: bool, have_paths: bool) -> PackedStringArray:
	var out := PackedStringArray()
	if not have_autoloads:
		for a in found.get("autoloads", []):
			if String(a.path) != "":
				out.append("%s: plugin.gd seems to register autoload %s -> %s.\n  addonkit did not register it. To do so, add to its entry in addonkit.cfg:\n  \"autoloads\": {\"%s\": \"%s\"}" % [name, a.name, a.path, a.name, a.path])
			else:
				out.append("%s: plugin.gd seems to register autoload %s, but its path could not be read.\n  addonkit did not register it. Add \"autoloads\": {\"%s\": \"res://...\"} to its entry in addonkit.cfg." % [name, a.name, a.name])
	var paths: PackedStringArray = found.get("extra_paths", PackedStringArray())
	if not have_paths and not paths.is_empty():
		var entries := PackedStringArray()
		for p in paths:
			entries.append("\"%s\": \"managed\"" % p)
		out.append("%s: the archive has %s outside addons/, and the addon refers to it.\n  addonkit did not copy it. To do so, add to its entry in addonkit.cfg:\n  \"extra_paths\": {%s}\n  Use \"seed\" instead of \"managed\" for anything you edit (e.g. settings)." % [name, ", ".join(paths), ", ".join(entries)])
	return out
