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
