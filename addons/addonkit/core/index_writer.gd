extends RefCounted
## Writes the index.json of a registry folder from the .zip files in it.

const Archive = preload("res://addons/addonkit/core/archive.gd")
const Semver = preload("res://addons/addonkit/core/semver.gd")
const SourceRegistry = preload("res://addons/addonkit/core/source_registry.gd")


## Adds every .zip in folder to its index.json. Versions already listed stay,
## even when their file is not here, so CI can add one release to a downloaded
## index. A listed version never changes: its file is in other people's locks.
## name "" means the name of the folder. Returns {ok, messages, error}.
static func write(folder: String, name: String = "") -> Dictionary:
	if not folder.is_absolute_path():
		return _fail("%s: use an absolute path or res://" % folder)
	var dir := ProjectSettings.globalize_path(folder).simplify_path().trim_suffix("/")
	var da := DirAccess.open(dir)
	if da == null:
		return _fail("cannot open folder %s" % dir)
	if name == "":
		name = dir.get_file()
	var path := dir.path_join(SourceRegistry.INDEX)
	var versions := {}
	if FileAccess.file_exists(path):
		var old = JSON.parse_string(FileAccess.get_file_as_string(path))
		var bad := SourceRegistry.index_error(old)
		if bad != "":
			return _fail("%s: %s" % [path, bad])
		if old.name != name:
			return _fail("%s is for the addon \"%s\", not \"%s\"" % [path, old.name, name])
		versions = old.versions
	var messages := PackedStringArray()
	var seen := {}
	var files := da.get_files()
	files.sort()
	for f in files:
		if not f.ends_with(".zip"):
			continue
		if not SourceRegistry.valid_file(f):
			return _fail("%s: rename it with only letters, digits and . _ + -" % f)
		var loc := Archive.locate(dir.path_join(f), name, "")
		if not loc.ok:
			return _fail("%s: no addon \"%s\" inside. Name the folder after the addon, or run `index <folder> <name>`." % [f, name])
		var cfg := ConfigFile.new()
		var version := ""
		if cfg.parse(loc.plugin_cfg_text) == OK:
			version = str(cfg.get_value("plugin", "version", ""))
		if not Semver.parse(version).ok:
			return _fail("%s: its plugin.cfg has version \"%s\", which is not X.Y.Z" % [f, version])
		if seen.has(version):
			return _fail("%s and %s are both version %s" % [seen[version], f, version])
		seen[version] = f
		var sha := Archive.sha256_bytes(FileAccess.get_file_as_bytes(dir.path_join(f)))
		if versions.has(version):
			if versions[version].sha256 != sha:
				return _fail("%s: version %s is already in the index with other contents. Publish a new version instead." % [f, version])
			if versions[version].file == f:
				continue
		messages.append("%s %s (%s)" % [name, version, f])
		versions[version] = {"file": f, "sha256": sha}
	if versions.is_empty():
		return _fail("no .zip files in %s" % dir)
	var keys := versions.keys()
	keys.sort_custom(func(a, b): return Semver.compare(Semver.parse(a), Semver.parse(b)) < 0)
	var sorted := {}
	for k in keys:
		sorted[k] = versions[k]
	var out := FileAccess.open(path, FileAccess.WRITE)
	if out == null:
		return _fail("cannot write %s" % path)
	out.store_string(JSON.stringify({"format": SourceRegistry.FORMAT, "name": name, "versions": sorted}, "\t", false) + "\n")
	var err := out.get_error()
	out.close()
	if err != OK:
		return _fail("cannot write %s" % path)
	messages.append("wrote %s (%d versions)" % [path, sorted.size()])
	return {"ok": true, "messages": messages, "error": ""}


static func _fail(error: String) -> Dictionary:
	return {"ok": false, "messages": PackedStringArray(), "error": error}
