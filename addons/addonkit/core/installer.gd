extends RefCounted
## Installs one addon: download, verify, extract into staging, swap into place.
## Never writes outside <addons_root>/<name> and the staging root.

const Archive = preload("res://addons/addonkit/core/archive.gd")

var _fetcher
var _addons_root: String
var _staging_root: String


func _init(fetcher, addons_root: String = "res://addons", staging_root: String = "user://addonkit/staging") -> void:
	_fetcher = fetcher
	_addons_root = addons_root
	_staging_root = staging_root


static func _abs(p: String) -> String:
	return ProjectSettings.globalize_path(p)


static func _fail(msg: String) -> Dictionary:
	return {"ok": false, "sha256": "", "path": "", "error": msg}


## True when `name` is a safe single folder name (no path tricks).
static func valid_name(name: String) -> bool:
	if name == "" or name == "." or name == "..":
		return false
	for bad in ["/", "\\", ":"]:
		if name.contains(bad):
			return false
	if ".." in name.split("/"):
		return false
	return name.is_valid_filename()


## Recursive delete of a folder (absolute or virtual path). OK if absent.
static func remove_tree(path: String) -> int:
	var p := _abs(path)
	if not DirAccess.dir_exists_absolute(p):
		return OK
	var parent := DirAccess.open(p.get_base_dir())
	if parent != null and parent.is_link(p):
		return DirAccess.remove_absolute(p)
	for d in DirAccess.get_directories_at(p):
		var e := remove_tree(p.path_join(d))
		if e != OK:
			return e
	for f in DirAccess.get_files_at(p):
		var e := DirAccess.remove_absolute(p.path_join(f))
		if e != OK:
			return e
	return DirAccess.remove_absolute(p)


static func _copy_tree(from: String, to: String) -> int:
	var e := DirAccess.make_dir_recursive_absolute(to)
	if e != OK:
		return e
	for d in DirAccess.get_directories_at(from):
		e = _copy_tree(from.path_join(d), to.path_join(d))
		if e != OK:
			return e
	for f in DirAccess.get_files_at(from):
		var data := FileAccess.get_file_as_bytes(from.path_join(f))
		var out := FileAccess.open(to.path_join(f), FileAccess.WRITE)
		if out == null:
			return FileAccess.get_open_error()
		out.store_buffer(data)
		e = out.get_error()
		out.close()
		if e != OK:
			return e
	return OK


## Rename, falling back to copy + delete when roots sit on different filesystems.
static func _move(from: String, to: String) -> int:
	var a := _abs(from)
	var b := _abs(to)
	if DirAccess.rename_absolute(a, b) == OK:
		return OK
	var e := _copy_tree(a, b)
	if e != OK:
		remove_tree(b)
		return e
	remove_tree(a)
	return OK


func install_one(name: String, url: String, expected_sha: String, path_hint: String, adopt: bool, lock: Dictionary) -> Dictionary:
	if not valid_name(name):
		return _fail("\"%s\": not a valid addon name. Fix the key in addonkit.cfg / addonkit.lock." % name)
	var live := _addons_root.path_join(name)
	var live_exists := DirAccess.dir_exists_absolute(_abs(live))
	if live_exists and not lock.has(name) and not adopt:
		return _fail("%s: %s already exists and is not managed by addonkit. Re-run with --adopt to take it over (its files will be replaced), or move it away." % [name, live])

	var res: Dictionary = await _fetcher.get_bytes(url)
	if not res.ok:
		return _fail("%s: download failed: %s" % [name, res.error])
	var bytes: PackedByteArray = res.bytes
	var sha := Archive.sha256_bytes(bytes)
	if expected_sha != "" and sha != expected_sha:
		return _fail("%s: checksum mismatch (expected %s, got %s). The download may be corrupt or the release changed; run `update` to refresh the lockfile." % [name, expected_sha, sha])

	var staging := _abs(_staging_root)
	var zip_path := staging.path_join(name + ".zip")
	var new_dir := staging.path_join(name + ".new")
	var old_dir := staging.path_join(name + ".old")
	if DirAccess.make_dir_recursive_absolute(staging) != OK:
		return _fail("%s: cannot create staging folder %s." % [name, _staging_root])
	remove_tree(new_dir)
	remove_tree(old_dir)
	var zf := FileAccess.open(zip_path, FileAccess.WRITE)
	if zf == null:
		return _fail("%s: cannot write %s." % [name, zip_path])
	zf.store_buffer(bytes)
	var zerr := zf.get_error()
	zf.close()
	if zerr != OK:
		DirAccess.remove_absolute(zip_path)
		return _fail("%s: cannot write %s." % [name, zip_path])

	var loc := Archive.locate(zip_path, name, path_hint)
	if not loc.ok:
		DirAccess.remove_absolute(zip_path)
		return _fail(loc.error)
	var ex := Archive.extract(zip_path, loc.prefix, new_dir)
	DirAccess.remove_absolute(zip_path)
	if not ex.ok:
		remove_tree(new_dir)
		return _fail("%s: extract failed: %s" % [name, ex.error])

	if DirAccess.make_dir_recursive_absolute(_abs(_addons_root)) != OK:
		remove_tree(new_dir)
		return _fail("%s: cannot create %s." % [name, _addons_root])
	var had_old := DirAccess.dir_exists_absolute(_abs(live))
	if had_old and _move(live, old_dir) != OK:
		remove_tree(new_dir)
		remove_tree(old_dir)
		return _fail("%s: cannot move the existing %s aside; it is unchanged." % [name, live])
	if _move(new_dir, live) != OK:
		remove_tree(live)
		if had_old:
			_move(old_dir, live)
		remove_tree(new_dir)
		return _fail("%s: cannot move the new files into %s; the previous version was restored." % [name, live])
	remove_tree(old_dir)
	return {"ok": true, "sha256": sha, "path": loc.prefix, "error": ""}


func uninstall(name: String) -> int:
	if not valid_name(name):
		return ERR_INVALID_PARAMETER
	return remove_tree(_addons_root.path_join(name))


const ENABLED_SETTING := "editor_plugins/enabled"


## Edits the editor plugin list: adds "<addons_root>/<n>/plugin.cfg" for each
## name in `enable` whose plugin.cfg exists, and drops it for each name in
## `disable`. Other entries are never touched. Updates ProjectSettings in
## memory, and when `project_file` is not "" also edits that file, changing
## only the `enabled=` line of [editor_plugins] (comments, config/features and
## every other line stay byte for byte). Nothing is written when the list does
## not change. Never calls ProjectSettings.save(). Returns {ok, error}.
static func update_plugin_list(enable: PackedStringArray, disable: PackedStringArray, addons_root: String, project_file: String) -> Dictionary:
	var mem := PackedStringArray(ProjectSettings.get_setting(ENABLED_SETTING, PackedStringArray()))
	var mem_new := _edit_list(mem, enable, disable, addons_root)
	if mem_new != mem:
		ProjectSettings.set_setting(ENABLED_SETTING, mem_new)
	if project_file == "" or not FileAccess.file_exists(project_file):
		return {"ok": true, "error": ""}
	var text := FileAccess.get_file_as_string(project_file)
	var before := ConfigFile.new()
	if before.parse(text) != OK:
		return {"ok": false, "error": "cannot parse %s; the plugin list was not changed" % project_file}
	var cur := PackedStringArray(before.get_value("editor_plugins", "enabled", PackedStringArray()))
	var want := _edit_list(cur, enable, disable, addons_root)
	if want == cur:
		return {"ok": true, "error": ""}
	var out := _splice_enabled(text, want)
	if not _only_enabled_changed(before, out, want):
		return {"ok": false, "error": "cannot safely edit the plugin list in %s; it was not changed" % project_file}
	var f := FileAccess.open(project_file, FileAccess.WRITE)
	if f == null:
		return {"ok": false, "error": "cannot write %s (%s)" % [project_file, error_string(FileAccess.get_open_error())]}
	f.store_string(out)
	var err := f.get_error()
	f.close()
	if err != OK:
		return {"ok": false, "error": "cannot write %s (%s)" % [project_file, error_string(err)]}
	return {"ok": true, "error": ""}


static func _edit_list(list: PackedStringArray, enable: PackedStringArray, disable: PackedStringArray, addons_root: String) -> PackedStringArray:
	var out := PackedStringArray()
	var drop := {}
	for n in disable:
		drop[addons_root.path_join(n).path_join("plugin.cfg")] = true
	for e in list:
		if not drop.has(e):
			out.append(e)
	for n in enable:
		var cfg := addons_root.path_join(n).path_join("plugin.cfg")
		if FileAccess.file_exists(cfg) and not out.has(cfg) and not drop.has(cfg):
			out.append(cfg)
	return out


## Replaces (or adds) the `enabled=` line of [editor_plugins], leaving every
## other line as it was.
static func _splice_enabled(text: String, list: PackedStringArray) -> String:
	var line := "enabled=" + var_to_str(list)
	var lines := text.split("\n")
	var header := -1
	for i in lines.size():
		if lines[i].strip_edges() == "[editor_plugins]":
			header = i
			break
	if header == -1:
		var base := text
		if base != "" and not base.ends_with("\n"):
			base += "\n"
		return base + "\n[editor_plugins]\n\n" + line + "\n"
	var i := header + 1
	while i < lines.size() and not lines[i].strip_edges().begins_with("["):
		var key := lines[i].get_slice("=", 0).strip_edges()
		if lines[i].contains("=") and key == "enabled":
			lines[i] = line
			return "\n".join(lines)
		i += 1
	var at := header + 1
	if at < lines.size() and lines[at].strip_edges() == "":
		at += 1
	lines.insert(at, line)
	return "\n".join(lines)


## True when `text` parses to the same sections and values as `before`, except
## editor_plugins/enabled, which must equal `want`.
static func _only_enabled_changed(before: ConfigFile, text: String, want: PackedStringArray) -> bool:
	var after := ConfigFile.new()
	if after.parse(text) != OK:
		return false
	if PackedStringArray(after.get_value("editor_plugins", "enabled", PackedStringArray())) != want:
		return false
	for cfg in [before, after]:
		var other: ConfigFile = after if cfg == before else before
		for sec in cfg.get_sections():
			for key in cfg.get_section_keys(sec):
				if sec == "editor_plugins" and key == "enabled":
					continue
				if not other.has_section_key(sec, key):
					return false
				var a = cfg.get_value(sec, key)
				var b = other.get_value(sec, key)
				if typeof(a) != typeof(b) or a != b:
					return false
	return true
