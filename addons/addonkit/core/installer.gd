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


static func set_plugins_enabled(names: PackedStringArray, addons_root: String = "res://addons", save: bool = true) -> void:
	var enabled: PackedStringArray = PackedStringArray(ProjectSettings.get_setting("editor_plugins/enabled", PackedStringArray()))
	var changed := false
	for n in names:
		var cfg := addons_root.path_join(n).path_join("plugin.cfg")
		if FileAccess.file_exists(cfg) and not enabled.has(cfg):
			enabled.append(cfg)
			changed = true
	if changed:
		ProjectSettings.set_setting("editor_plugins/enabled", enabled)
	if save:
		ProjectSettings.save()
