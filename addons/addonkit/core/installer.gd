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


## verify, when valid, is called as verify.call(loc) with the located addon
## ({prefix, plugin_cfg_text}) before anything is extracted; a non-empty
## returned String refuses the archive. A refused archive (no matching addon
## folder, or verify said no) fails with "rejected": true and nothing changed.
func install_one(name: String, url: String, expected_sha: String, path_hint: String, adopt: bool, lock: Dictionary, verify: Callable = Callable()) -> Dictionary:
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
	var sp := _splice_enabled(text, want)
	if not sp.ok:
		return {"ok": false, "error": "cannot safely edit the plugin list in %s (%s); it was not changed. Enable or disable the plugins in Project Settings > Plugins." % [project_file, sp.error]}
	var out: String = sp.text
	if not _only_enabled_changed(text, out, sp, want):
		return {"ok": false, "error": "cannot safely edit the plugin list in %s; it was not changed. Enable or disable the plugins in Project Settings > Plugins." % project_file}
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
		if has_plugin_cfg(addons_root, n) and not out.has(cfg) and not drop.has(cfg):
			out.append(cfg)
	return out


## Replaces (or adds) the `enabled=` line of [editor_plugins], leaving every
## other line as it was and keeping the file's line ending. Returns
## {ok, text, error, mode: "replace"|"insert"|"append", index}.
static func _splice_enabled(text: String, list: PackedStringArray) -> Dictionary:
	var cr := "\r" if text.contains("\r\n") else ""
	var line := "enabled=" + var_to_str(list)
	var lines := text.split("\n")
	var header := -1
	for i in lines.size():
		if _strip_comment(lines[i]) == "[editor_plugins]":
			header = i
			break
	if header == -1:
		var base := text
		if base != "" and not base.ends_with("\n"):
			base += cr + "\n"
		var eol := cr + "\n"
		return {"ok": true, "text": base + eol + "[editor_plugins]" + eol + eol + line + eol, "error": "", "mode": "append", "index": base.length()}
	var i := header + 1
	while i < lines.size() and not _strip_comment(lines[i]).begins_with("["):
		var eq := lines[i].find("=")
		if eq > 0 and lines[i].substr(0, eq).strip_edges() == "enabled":
			if not _complete_value(lines[i].substr(eq + 1)):
				return {"ok": false, "text": "", "error": "its enabled= value spans several lines", "mode": "", "index": -1}
			lines[i] = line + ("\r" if lines[i].ends_with("\r") else "")
			return {"ok": true, "text": "\n".join(lines), "error": "", "mode": "replace", "index": i}
		i += 1
	var at := header + 1
	if at < lines.size() and lines[at].strip_edges() == "":
		at += 1
	lines.insert(at, line + cr)
	return {"ok": true, "text": "\n".join(lines), "error": "", "mode": "insert", "index": at}


## The line without a trailing `;` comment and surrounding whitespace (a `;`
## inside quotes is kept).
static func _strip_comment(line: String) -> String:
	var in_str := false
	var esc := false
	for i in line.length():
		var c := line[i]
		if esc:
			esc = false
		elif c == "\\":
			esc = in_str
		elif c == "\"":
			in_str = not in_str
		elif c == ";" and not in_str:
			return line.substr(0, i).strip_edges()
	return line.strip_edges()


## True when `rhs` is a complete value on its own: brackets balanced and no
## string left open (stops at a `;` comment outside quotes).
static func _complete_value(rhs: String) -> bool:
	var v := _strip_comment(rhs)
	if v == "":
		return false
	var depth := 0
	var in_str := false
	var esc := false
	for i in v.length():
		var c := v[i]
		if esc:
			esc = false
		elif in_str:
			if c == "\\":
				esc = true
			elif c == "\"":
				in_str = false
		elif c == "\"":
			in_str = true
		elif c in ["(", "[", "{"]:
			depth += 1
		elif c in [")", "]", "}"]:
			depth -= 1
			if depth < 0:
				return false
	return depth == 0 and not in_str


## Text-level check: apart from the one replaced or inserted `enabled=` line
## (or the appended [editor_plugins] section) every line of `before` is
## byte-identical in `after`; `after` parses and its enabled list is `want`.
static func _only_enabled_changed(before: String, after: String, sp: Dictionary, want: PackedStringArray) -> bool:
	match sp.mode:
		"append":
			if not after.begins_with(before):
				return false
		"replace", "insert":
			var a := before.split("\n")
			var b := after.split("\n")
			var idx: int = sp.index
			if not b[idx].strip_edges().begins_with("enabled="):
				return false
			b.remove_at(idx)
			if sp.mode == "replace":
				a.remove_at(idx)
			if a != b:
				return false
		_:
			return false
	var cfg := ConfigFile.new()
	if cfg.parse(after) != OK:
		return false
	return PackedStringArray(cfg.get_value("editor_plugins", "enabled", PackedStringArray())) == want
