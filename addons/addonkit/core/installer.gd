extends RefCounted
## Installs one addon: download, verify, extract into staging, swap into place.
## Never writes outside <addons_root>/<name> and the staging root.

const Archive = preload("res://addons/addonkit/core/archive.gd")
const ProjectText = preload("res://addons/addonkit/core/project_text.gd")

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


## The DirAccess for an absolute folder, listing hidden entries too (dotfiles
## such as .DS_Store), or null when it cannot be opened.
static func _open_dir(p: String) -> DirAccess:
	var da := DirAccess.open(p)
	if da != null:
		da.include_hidden = true
	return da


## Recursive delete of a folder (absolute or virtual path), hidden entries
## included. A symlink is removed itself, never followed. OK if absent.
static func remove_tree(path: String) -> int:
	var p := _abs(path)
	if not DirAccess.dir_exists_absolute(p):
		return OK
	var parent := DirAccess.open(p.get_base_dir())
	if parent != null and parent.is_link(p):
		return DirAccess.remove_absolute(p)
	var da := _open_dir(p)
	if da == null:
		return DirAccess.get_open_error()
	for d in da.get_directories():
		var e := remove_tree(p.path_join(d))
		if e != OK:
			return e
	for f in da.get_files():
		var e := DirAccess.remove_absolute(p.path_join(f))
		if e != OK:
			return e
	return DirAccess.remove_absolute(p)


## Copies a folder tree, hidden entries included. Symlinks (to files or
## folders) are skipped, not copied and never followed, so a copy can never
## reach outside `from`. Only used by _move's cross-filesystem fallback.
static func _copy_tree(from: String, to: String) -> int:
	var e := DirAccess.make_dir_recursive_absolute(to)
	if e != OK:
		return e
	var da := _open_dir(from)
	if da == null:
		return DirAccess.get_open_error()
	for d in da.get_directories():
		if da.is_link(from.path_join(d)):
			continue
		e = _copy_tree(from.path_join(d), to.path_join(d))
		if e != OK:
			return e
	for f in da.get_files():
		if da.is_link(from.path_join(f)):
			continue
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


## Rename, falling back to copy + delete when roots sit on different
## filesystems. Works for a folder or a single file.
static func _move(from: String, to: String) -> int:
	var a := _abs(from)
	var b := _abs(to)
	if DirAccess.rename_absolute(a, b) == OK:
		return OK
	if FileAccess.file_exists(a):
		var data := FileAccess.get_file_as_bytes(a)
		var out := FileAccess.open(b, FileAccess.WRITE)
		if out == null:
			return FileAccess.get_open_error()
		out.store_buffer(data)
		var fe := out.get_error()
		out.close()
		if fe != OK:
			DirAccess.remove_absolute(b)
			return fe
		return DirAccess.remove_absolute(a)
	var e := _copy_tree(a, b)
	if e != OK:
		remove_tree(b)
		return e
	remove_tree(a)
	return OK


## True when an absolute path is a file or a folder.
static func exists_any(abs_path: String) -> bool:
	return FileAccess.file_exists(abs_path) or DirAccess.dir_exists_absolute(abs_path)


## Removes a file or a folder tree (absolute path). OK if absent.
static func remove_any(abs_path: String) -> int:
	if FileAccess.file_exists(abs_path):
		return DirAccess.remove_absolute(abs_path)
	return remove_tree(abs_path)


## Moves whatever is at `live_abs` (file or folder) aside to `old_abs`, then
## moves `new_abs` into place ("" = only move aside). Parent folders are
## created. If the second move fails, the previous content goes back to
## `live_abs`. Callers know whether something was moved aside by checking
## exists_any(live_abs) before. Returns OK or the error.
static func swap_in(new_abs: String, live_abs: String, old_abs: String) -> int:
	var had_old := exists_any(live_abs)
	if had_old:
		if remove_any(old_abs) != OK:
			return ERR_CANT_CREATE
		var e := DirAccess.make_dir_recursive_absolute(old_abs.get_base_dir())
		if e != OK:
			return e
		e = _move(live_abs, old_abs)
		if e != OK:
			return e
	if new_abs == "":
		return OK
	var err := DirAccess.make_dir_recursive_absolute(live_abs.get_base_dir())
	if err == OK:
		err = _move(new_abs, live_abs)
	if err != OK:
		remove_any(live_abs)
		if had_old:
			_move(old_abs, live_abs)
		return err
	return OK


## Undoes swap_in: removes what is at `live_abs`, then moves `old_abs` back
## ("" = nothing was there before). Returns OK or the error.
static func restore(live_abs: String, old_abs: String) -> int:
	var e := remove_any(live_abs)
	if e != OK:
		return e
	if old_abs == "":
		return OK
	if not exists_any(old_abs):
		return ERR_FILE_NOT_FOUND
	e = DirAccess.make_dir_recursive_absolute(live_abs.get_base_dir())
	if e != OK:
		return e
	return _move(old_abs, live_abs)


## Sub-folder of the staging root for extra paths (<owner>.new, <owner>.old,
## <owner>.zip). Addon names cannot contain "/", so install_one's
## <name>.new / <name>.old / <name>.zip can never reach it.
const PATHS_DIR := "paths"
## Written to the staging root when a roll back could not restore everything;
## lists where the previous copies are. While it exists nothing is cleaned.
const RESTORE_FAILED := "RESTORE_FAILED"
## Saved bytes of project.godot / addonkit.lock while a run may rewrite them.
const PROJECT_SAVED := "project.godot.saved"
const LOCK_SAVED := "addonkit.lock.saved"


## Removes the leftovers of an interrupted run in the staging folder: direct
## *.new and *.old folders or files, *.zip files (*.probe.zip included) and
## the extra-path folder PATHS_DIR. Anything else is left (the *.saved
## copies too). Does nothing while RESTORE_FAILED exists. Best effort.
static func clean_staging(staging_root: String) -> void:
	var p := _abs(staging_root)
	if FileAccess.file_exists(p.path_join(RESTORE_FAILED)):
		return
	var da := _open_dir(p)
	if da == null:
		return
	remove_tree(p.path_join(PATHS_DIR))
	for d in da.get_directories():
		if d.ends_with(".new") or d.ends_with(".old"):
			remove_tree(p.path_join(d))
	for f in da.get_files():
		if f.ends_with(".new") or f.ends_with(".old") or f.ends_with(".zip"):
			DirAccess.remove_absolute(p.path_join(f))


## verify, when valid, is called as verify.call(loc) with the located addon
## ({prefix, plugin_cfg_text}) before anything is extracted; a non-empty
## returned String refuses the archive. A refused archive (no matching addon
## folder, or verify said no) fails with "rejected": true and nothing changed.
## keep_old: the previous folder is left at <staging>/<name>.old instead of
## being deleted, and the result's `old_dir` names it ("" when there was no
## previous folder), so the caller can restore() it.
func install_one(name: String, url: String, expected_sha: String, path_hint: String, adopt: bool, lock: Dictionary, verify: Callable = Callable(), keep_old: bool = false) -> Dictionary:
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
	var why: String = loc.error if not loc.ok else (str(verify.call(loc)) if verify.is_valid() else "")
	if why != "":
		DirAccess.remove_absolute(zip_path)
		var rejected := _fail(why)
		rejected["rejected"] = true
		return rejected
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
	if not keep_old:
		remove_tree(old_dir)
	return {"ok": true, "sha256": sha, "path": loc.prefix, "error": "", "old_dir": old_dir if keep_old and had_old else ""}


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
	var mem_new := ProjectText.edit_list(mem, enable, disable, addons_root)
	if mem_new != mem:
		ProjectSettings.set_setting(ENABLED_SETTING, mem_new)
	if project_file == "" or not FileAccess.file_exists(project_file):
		return {"ok": true, "error": ""}
	var text := FileAccess.get_file_as_string(project_file)
	var sp := ProjectText.splice_plugins(text, enable, disable, addons_root)
	if sp.parse:
		return {"ok": false, "error": "cannot parse %s; the plugin list was not changed" % project_file}
	if not sp.ok:
		if sp.error == "":
			return {"ok": false, "error": "cannot safely edit the plugin list in %s; it was not changed. Enable or disable the plugins in Project Settings > Plugins." % project_file}
		return {"ok": false, "error": "cannot safely edit the plugin list in %s (%s); it was not changed. Enable or disable the plugins in Project Settings > Plugins." % [project_file, sp.error]}
	if not sp.changed:
		return {"ok": true, "error": ""}
	var out: String = sp.text
	var f := FileAccess.open(project_file, FileAccess.WRITE)
	if f == null:
		return {"ok": false, "error": "cannot write %s (%s)" % [project_file, error_string(FileAccess.get_open_error())]}
	f.store_string(out)
	var err := f.get_error()
	f.close()
	if err != OK:
		return {"ok": false, "error": "cannot write %s (%s)" % [project_file, error_string(err)]}
	return {"ok": true, "error": ""}


## True when <addons_root>/<name>/plugin.cfg exists (the addon has an editor
## plugin that can be enabled).
static func has_plugin_cfg(addons_root: String, name: String) -> bool:
	return FileAccess.file_exists(addons_root.path_join(name).path_join("plugin.cfg"))
