extends RefCounted
## Reads and writes addonkit.cfg (manifest), addonkit.lock and the [dependencies]
## section of plugin.cfg. All functions are static; load with preload().

const MANIFEST := "res://addonkit.cfg"
const LOCKFILE := "res://addonkit.lock"

const LOCK_KEYS := ["version", "source", "tag", "url", "sha256", "path"]
const OPTIONAL_KEYS := ["tag_prefix", "path", "asset"]


static func parse_source(s: String) -> Dictionary:
	if not s.begins_with("github:"):
		return {"ok": false}
	var parts := s.substr("github:".length()).split("/")
	if parts.size() != 2 or parts[0] == "" or parts[1] == "":
		return {"ok": false}
	return {"ok": true, "owner": parts[0], "repo": parts[1]}


static func read_deps(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return _deps_result(true, {}, "")
	var cfg := ConfigFile.new()
	var err := cfg.load(path)
	if err != OK:
		return _deps_result(false, {}, "%s: cannot parse (%s)" % [path, error_string(err)])
	return _deps_from_cfg(cfg, path)


static func read_deps_from_text(text: String) -> Dictionary:
	var cfg := ConfigFile.new()
	var err := cfg.parse(text)
	if err != OK:
		return _deps_result(false, {}, "cannot parse config text (%s)" % error_string(err))
	return _deps_from_cfg(cfg, "config text")


static func _deps_result(ok: bool, deps: Dictionary, error: String) -> Dictionary:
	return {"ok": ok, "deps": deps, "error": error}


static func _deps_from_cfg(cfg: ConfigFile, where: String) -> Dictionary:
	var deps := {}
	if not cfg.has_section("dependencies"):
		return _deps_result(true, deps, "")
	for key in cfg.get_section_keys("dependencies"):
		var value = cfg.get_value("dependencies", key)
		if typeof(value) != TYPE_DICTIONARY:
			return _deps_result(false, {}, "%s: dependency '%s' must be a dictionary with a \"source\"" % [where, key])
		var src = value.get("source", "")
		if typeof(src) != TYPE_STRING or not parse_source(src).ok:
			return _deps_result(false, {}, "%s: dependency '%s' needs source=\"github:<owner>/<repo>\" (got %s)" % [where, key, var_to_str(src)])
		var dep := {"source": src, "version": "*", "tag_prefix": "", "path": "", "asset": ""}
		if value.has("version"):
			dep["version"] = str(value["version"])
		for k in OPTIONAL_KEYS:
			if value.has(k):
				dep[k] = str(value[k])
		deps[String(key)] = dep
	return _deps_result(true, deps, "")


static func write_manifest_entry(path: String, name: String, spec: Dictionary) -> int:
	var cfg := ConfigFile.new()
	if FileAccess.file_exists(path):
		var err := cfg.load(path)
		if err != OK:
			return err
	var entry := {"source": spec.get("source", "")}
	var version := str(spec.get("version", "*"))
	if version != "*" or spec.has("version"):
		entry["version"] = version
	for k in OPTIONAL_KEYS:
		var v := str(spec.get(k, ""))
		if v != "":
			entry[k] = v
	cfg.set_value("dependencies", name, entry)
	return cfg.save(path)


static func remove_manifest_entry(path: String, name: String) -> int:
	if not FileAccess.file_exists(path):
		return OK
	var cfg := ConfigFile.new()
	var err := cfg.load(path)
	if err != OK:
		return err
	if not cfg.has_section_key("dependencies", name):
		return OK
	cfg.erase_section_key("dependencies", name)
	return cfg.save(path)


static func read_lock(path: String) -> Dictionary:
	var out := {}
	if not FileAccess.file_exists(path):
		return out
	var cfg := ConfigFile.new()
	if cfg.load(path) != OK:
		return out
	for section in cfg.get_sections():
		var e := {}
		for k in LOCK_KEYS:
			e[k] = str(cfg.get_value(section, k, ""))
		var req := []
		for r in cfg.get_value(section, "requested_by", []):
			req.append(str(r))
		e["requested_by"] = req
		out[String(section)] = e
	return out


static func write_lock(path: String, entries: Dictionary) -> int:
	var cfg := ConfigFile.new()
	var names := entries.keys()
	names.sort()
	for name in names:
		var e: Dictionary = entries[name]
		for k in LOCK_KEYS:
			cfg.set_value(name, k, str(e.get(k, "")))
		var req := []
		for r in e.get("requested_by", []):
			req.append(str(r))
		cfg.set_value(name, "requested_by", req)
	return cfg.save(path)
