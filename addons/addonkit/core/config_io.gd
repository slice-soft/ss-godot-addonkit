extends RefCounted
## Reads and writes addonkit.cfg (manifest), addonkit.lock and the [dependencies]
## section of plugin.cfg. All functions are static; load with preload().

const Effects = preload("res://addons/addonkit/core/effects.gd")
const Credentials = preload("res://addons/addonkit/core/credentials.gd")

const SOURCE_FORMS := "github:<owner>/<repo> or registry:https://<host>/<folder>"

const MANIFEST := "res://addonkit.cfg"
const LOCKFILE := "res://addonkit.lock"

const LOCK_KEYS := ["version", "source", "tag", "url", "sha256", "path"]
## Lock keys that may not be "". `path` may: "" is the archive root.
const REQUIRED_LOCK_VALUES := ["version", "source", "tag", "url", "sha256"]
const OPTIONAL_KEYS := ["tag_prefix", "path", "asset"]
## Manifest keys holding Dictionaries. Presence is meaningful: absent != {}.
const EFFECT_KEYS := ["autoloads", "extra_paths"]


## {ok, kind: "github", owner, repo} or {ok, kind: "registry", base} (the folder's
## url, without a trailing "/").
static func parse_source(s: String) -> Dictionary:
	if s.begins_with("registry:"):
		var base := s.substr("registry:".length()).trim_suffix("/")
		if Credentials.host_of(base) == "" or Effects.has_dot_segments(base.trim_prefix("https://")):
			return {"ok": false}
		for c in ["?", "#", "\\", " ", "\t", "\n", "\r"]:
			if base.contains(c):
				return {"ok": false}
		return {"ok": true, "kind": "registry", "base": base}
	if not s.begins_with("github:"):
		return {"ok": false}
	var parts := s.substr("github:".length()).split("/")
	if parts.size() != 2 or parts[0] == "" or parts[1] == "":
		return {"ok": false}
	return {"ok": true, "kind": "github", "owner": parts[0], "repo": parts[1]}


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
			return _deps_result(false, {}, "%s: dependency '%s' needs source=\"github:<owner>/<repo>\" or \"registry:https://<host>/<folder>\" (got %s)" % [where, key, var_to_str(src)])
		var dep := {"source": src, "version": "*", "tag_prefix": "", "path": "", "asset": ""}
		if value.has("version"):
			dep["version"] = str(value["version"])
		for k in OPTIONAL_KEYS:
			if value.has(k):
				dep[k] = str(value[k])
		for k in EFFECT_KEYS:
			if value.has(k):
				if typeof(value[k]) != TYPE_DICTIONARY:
					return _deps_result(false, {}, "%s: dependency '%s' key \"%s\" must be a dictionary" % [where, key, k])
				dep[k] = (value[k] as Dictionary).duplicate(true)
		deps[String(key)] = dep
	return _deps_result(true, deps, "")


static func write_manifest_entry(path: String, name: String, spec: Dictionary) -> int:
	if not parse_source(str(spec.get("source", ""))).ok:
		return ERR_INVALID_PARAMETER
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
	for k in EFFECT_KEYS:
		if spec.has(k) and typeof(spec[k]) == TYPE_DICTIONARY:
			entry[k] = (spec[k] as Dictionary).duplicate(true)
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
	if not FileAccess.file_exists(path):
		return _lock_result(true, {}, "")
	var cfg := ConfigFile.new()
	var err := cfg.load(path)
	if err != OK:
		return _lock_result(false, {}, "%s: cannot parse lockfile (%s)" % [path, error_string(err)])
	var out := {}
	for section in cfg.get_sections():
		var e := {}
		for k in LOCK_KEYS:
			if not cfg.has_section_key(section, k):
				return _lock_result(false, {}, "%s: [%s] is missing key '%s'" % [path, section, k])
			var v = cfg.get_value(section, k)
			if typeof(v) != TYPE_STRING:
				return _lock_result(false, {}, "%s: [%s] key '%s' must be a string" % [path, section, k])
			e[k] = v
		for k in REQUIRED_LOCK_VALUES:
			if String(e[k]) == "":
				return _lock_result(false, {}, "%s: [%s] key '%s' is empty" % [path, section, k])
		if not String(e.url).begins_with("https://"):
			return _lock_result(false, {}, "%s: [%s] key 'url' must start with https:// (got \"%s\")" % [path, section, e.url])
		if not cfg.has_section_key(section, "requested_by"):
			return _lock_result(false, {}, "%s: [%s] is missing key 'requested_by'" % [path, section])
		var rb = cfg.get_value(section, "requested_by")
		if typeof(rb) != TYPE_ARRAY and typeof(rb) != TYPE_PACKED_STRING_ARRAY:
			return _lock_result(false, {}, "%s: [%s] key 'requested_by' must be an array of strings" % [path, section])
		var req := []
		for r in rb:
			if typeof(r) != TYPE_STRING:
				return _lock_result(false, {}, "%s: [%s] key 'requested_by' must be an array of strings" % [path, section])
			req.append(r)
		e["requested_by"] = req
		for k in ["autoloads", "declared"]:
			var d = cfg.get_value(section, k, {})
			if typeof(d) != TYPE_DICTIONARY:
				return _lock_result(false, {}, "%s: [%s] key '%s' must be a dictionary" % [path, section, k])
			e[k] = (d as Dictionary).duplicate(true)
		for an in e.autoloads:
			var ap = e.autoloads[an]
			if typeof(an) != TYPE_STRING or not String(an).is_valid_identifier():
				return _lock_result(false, {}, "%s: [%s] key 'autoloads' has name %s, which is not a valid identifier" % [path, section, var_to_str(an)])
			if typeof(ap) != TYPE_STRING or not String(ap).begins_with("res://") or Effects.has_dot_segments(ap):
				return _lock_result(false, {}, "%s: [%s] key 'autoloads' has %s=%s; paths must start with res:// and have no empty, '.' or '..' segment" % [path, section, an, var_to_str(ap)])
		var files = cfg.get_value(section, "files", [])
		if typeof(files) != TYPE_ARRAY and typeof(files) != TYPE_PACKED_STRING_ARRAY:
			return _lock_result(false, {}, "%s: [%s] key 'files' must be an array of strings" % [path, section])
		var file_list := []
		for f in files:
			if typeof(f) != TYPE_STRING:
				return _lock_result(false, {}, "%s: [%s] key 'files' must be an array of strings" % [path, section])
			var pe := Effects.path_error(f)
			if pe != "":
				return _lock_result(false, {}, "%s: [%s] key 'files' has \"%s\": %s" % [path, section, f, pe])
			file_list.append(f)
		e["files"] = file_list
		out[String(section)] = e
	return _lock_result(true, out, "")


static func _lock_result(ok: bool, entries: Dictionary, error: String) -> Dictionary:
	return {"ok": ok, "entries": entries, "error": error}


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
		for k in ["autoloads", "declared"]:
			var d = e.get(k, {})
			if typeof(d) == TYPE_DICTIONARY and not d.is_empty():
				cfg.set_value(name, k, d)
		var files := []
		for f in e.get("files", []):
			files.append(str(f))
		if not files.is_empty():
			cfg.set_value(name, "files", files)
	return cfg.save(path)
