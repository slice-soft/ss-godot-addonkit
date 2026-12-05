extends RefCounted
## Locates an addon folder inside a zip, extracts it safely, hashes bytes.


static func sha256_bytes(b: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(b)
	return ctx.finish().hex_encode()


static func _fail(msg: String) -> Dictionary:
	return {"ok": false, "prefix": "", "plugin_cfg_text": "", "error": msg}


## True for macOS archive metadata: anything under __MACOSX/, .DS_Store files
## and AppleDouble "._*" files. They are never located or extracted.
## Note: every entry whose last segment starts with "._" is treated as an
## AppleDouble file (resource fork / extended attributes written by macOS
## Archive Utility), so a real file named like that is never installed.
static func is_mac_metadata(entry: String) -> bool:
	if entry.begins_with("__MACOSX/"):
		return true
	var last := entry.trim_suffix("/").get_file()
	return last == ".DS_Store" or last.begins_with("._")


## The zip's entries without macOS metadata.
static func _entries(zr: ZIPReader) -> PackedStringArray:
	var out := PackedStringArray()
	for e in zr.get_files():
		if not is_mac_metadata(e):
			out.append(e)
	return out


static func _top_folder(entries: PackedStringArray) -> String:
	var top := ""
	for e in entries:
		var i := e.find("/")
		if i <= 0:
			return ""
		var t := e.substr(0, i + 1)
		if top == "":
			top = t
		elif top != t:
			return ""
	return top


## True when the file at zip_path opens as a zip archive.
static func opens(zip_path: String) -> bool:
	var zr := ZIPReader.new()
	if zr.open(zip_path) != OK:
		return false
	zr.close()
	return true


static func locate(zip_path: String, name: String, path_hint: String) -> Dictionary:
	var zr := ZIPReader.new()
	if zr.open(zip_path) != OK:
		return _fail("%s: cannot open archive %s. Re-run the install; the download may be corrupt." % [name, zip_path])
	var entries := _entries(zr)
	var candidates: Array[String] = []
	for e in entries:
		if e == "plugin.cfg":
			candidates.append("")
		elif e.ends_with("/plugin.cfg"):
			candidates.append(e.trim_suffix("plugin.cfg"))
	var top := _top_folder(entries)
	var hint := path_hint.strip_edges().replace("\\", "/")
	while hint.begins_with("./"):
		hint = hint.substr(2)
	hint = hint.trim_prefix("/")
	if hint != "" and not hint.ends_with("/"):
		hint += "/"
	var levels: Array[String] = []
	if hint != "":
		levels.append(hint)
	else:
		levels.append("addons/%s/" % name)
		levels.append("%s/" % name)
		levels.append("")
	for lvl in levels:
		var found: Array[String] = []
		var variants: Array[String] = [lvl]
		if top != "":
			variants.append(top + lvl)
		for v in variants:
			if candidates.has(v) and not found.has(v):
				found.append(v)
		if found.size() > 1:
			zr.close()
			return _fail("%s: more than one plugin.cfg matches (%s). Set `path` in addonkit.cfg to pick one." % [name, ", ".join(found)])
		if found.size() == 1:
			var text := zr.read_file(found[0] + "plugin.cfg").get_string_from_utf8()
			zr.close()
			return {"ok": true, "prefix": found[0], "plugin_cfg_text": text, "error": ""}
	zr.close()
	var listing := "none of the folders contain a plugin.cfg"
	if not candidates.is_empty():
		var shown: Array[String] = []
		for c in candidates:
			shown.append(c if c != "" else "(archive root)")
		listing = "found plugin.cfg in: " + ", ".join(shown)
	var what := "`path` \"%s\" not found" % path_hint if hint != "" else "no addon folder found"
	return _fail("%s: %s; %s. Set `path` in addonkit.cfg to the addon folder." % [name, what, listing])


static func _bad_path(p: String) -> bool:
	if p.begins_with("/") or p.contains("\\"):
		return true
	if p.length() >= 2 and p[1] == ":":
		return true
	return ".." in p.split("/")


static func extract(zip_path: String, prefix: String, dest_dir: String) -> Dictionary:
	var zr := ZIPReader.new()
	if zr.open(zip_path) != OK:
		return {"ok": false, "files": 0, "error": "cannot open archive %s" % zip_path}
	var todo: Array[String] = []
	for e in _entries(zr):
		if e.ends_with("/") or not e.begins_with(prefix):
			continue
		var rel := e.substr(prefix.length())
		if _bad_path(rel) or _bad_path(e):
			zr.close()
			return {"ok": false, "files": 0, "error": "unsafe path in archive: %s. Refusing to extract." % e}
		todo.append(e)
	for e in todo:
		var target := dest_dir.path_join(e.substr(prefix.length()))
		var dir_err := DirAccess.make_dir_recursive_absolute(target.get_base_dir())
		if dir_err != OK:
			zr.close()
			return {"ok": false, "files": 0, "error": "cannot write %s (cannot create folder, error %d)" % [target, dir_err]}
		var f := FileAccess.open(target, FileAccess.WRITE)
		if f == null:
			zr.close()
			return {"ok": false, "files": 0, "error": "cannot write %s (open error %d)" % [target, FileAccess.get_open_error()]}
		var data := zr.read_file(e)
		f.store_buffer(data)
		var write_err := f.get_error()
		f.close()
		if write_err != OK:
			zr.close()
			return {"ok": false, "files": 0, "error": "cannot write %s (write failed)" % target}
	zr.close()
	return {"ok": true, "files": todo.size(), "error": ""}


## The single top folder of the archive with a trailing "/", or "" (flat zip,
## several top folders, or the zip does not open).
static func root_of(zip_path: String) -> String:
	var zr := ZIPReader.new()
	if zr.open(zip_path) != OK:
		return ""
	var top := _top_folder(_entries(zr))
	zr.close()
	return top


## UTF-8 text of one entry, "" when the zip or the entry is missing.
static func read_text(zip_path: String, entry: String) -> String:
	var zr := ZIPReader.new()
	if zr.open(zip_path) != OK:
		return ""
	var text := ""
	if zr.file_exists(entry):
		text = zr.read_file(entry).get_string_from_utf8()
	zr.close()
	return text


## The zip's entries without macOS metadata.
static func list(zip_path: String) -> PackedStringArray:
	var zr := ZIPReader.new()
	if zr.open(zip_path) != OK:
		return PackedStringArray()
	var out := _entries(zr)
	zr.close()
	return out


## Extracts each rel (a file, or a folder with everything under it) taken from
## `root + rel` to `dest_dir/rel`. Entries are written as plain files from
## their bytes (symlinks are never created or followed). Unsafe paths are
## refused like in extract(). A rel with no entries lands in `missing`.
static func extract_paths(zip_path: String, root: String, rels: PackedStringArray, dest_dir: String) -> Dictionary:
	var zr := ZIPReader.new()
	if zr.open(zip_path) != OK:
		return {"ok": false, "error": "cannot open archive %s" % zip_path, "missing": PackedStringArray()}
	var entries := _entries(zr)
	var todo: Array[Array] = [] # [entry, rel path of the file]
	var missing := PackedStringArray()
	for rel in rels:
		var clean := String(rel).trim_suffix("/")
		if clean == "" or _bad_path(clean):
			zr.close()
			return {"ok": false, "error": "unsafe path in archive: %s. Refusing to extract." % rel, "missing": PackedStringArray()}
		var file_entry := root + clean
		var folder := file_entry + "/"
		var found := false
		for e in entries:
			var target_rel := ""
			if e == file_entry:
				target_rel = clean
			elif e.begins_with(folder) and not e.ends_with("/"):
				target_rel = e.substr(root.length())
			else:
				continue
			found = true
			if _bad_path(e) or _bad_path(target_rel):
				zr.close()
				return {"ok": false, "error": "unsafe path in archive: %s. Refusing to extract." % e, "missing": PackedStringArray()}
			todo.append([e, target_rel])
		if not found:
			missing.append(clean)
	for item in todo:
		var target := dest_dir.path_join(String(item[1]))
		var dir_err := DirAccess.make_dir_recursive_absolute(target.get_base_dir())
		if dir_err != OK:
			zr.close()
			return {"ok": false, "error": "cannot write %s (cannot create folder, error %d)" % [target, dir_err], "missing": missing}
		var f := FileAccess.open(target, FileAccess.WRITE)
		if f == null:
			zr.close()
			return {"ok": false, "error": "cannot write %s (open error %d)" % [target, FileAccess.get_open_error()], "missing": missing}
		f.store_buffer(zr.read_file(String(item[0])))
		var write_err := f.get_error()
		f.close()
		if write_err != OK:
			zr.close()
			return {"ok": false, "error": "cannot write %s (write failed)" % target, "missing": missing}
	zr.close()
	if not missing.is_empty():
		return {"ok": false, "error": "%s: not found in the archive" % ", ".join(missing), "missing": missing}
	return {"ok": true, "error": "", "missing": missing}


## Rel path (from root) of the file carrying `uid`: a `<file>.uid` sidecar
## whose text equals it, else a .tscn/.tres whose first line has uid="<uid>".
static func find_uid(zip_path: String, root: String, uid: String) -> String:
	if uid == "":
		return ""
	var zr := ZIPReader.new()
	if zr.open(zip_path) != OK:
		return ""
	var entries := _entries(zr)
	var result := ""
	for e in entries:
		if e.ends_with("/") or not e.begins_with(root) or not e.ends_with(".uid"):
			continue
		if zr.read_file(e).get_string_from_utf8().strip_edges() == uid:
			result = e.trim_suffix(".uid").substr(root.length())
			break
	if result == "":
		var needle := "uid=\"%s\"" % uid
		for e in entries:
			if not e.begins_with(root) or not (e.ends_with(".tscn") or e.ends_with(".tres")):
				continue
			var first := zr.read_file(e).get_string_from_utf8().get_slice("\n", 0)
			if first.contains(needle):
				result = e.substr(root.length())
				break
	zr.close()
	return result
