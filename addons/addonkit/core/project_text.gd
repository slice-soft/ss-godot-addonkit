extends RefCounted
## Text-level edits of project.godot: the [editor_plugins] enabled= line and
## the [autoload] lines addonkit owns. Every other line stays byte for byte and
## the file's line ending is kept. Never touches ProjectSettings.


## The enabled-plugin list after enabling `enable` (only those whose plugin.cfg
## exists) and disabling `disable`. Other entries are never touched.
static func edit_list(list: PackedStringArray, enable: PackedStringArray, disable: PackedStringArray, addons_root: String) -> PackedStringArray:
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


## The file part of the plugin-list update. Returns {ok, text, changed, error,
## parse}: `parse` is true when `text` does not parse; `error` is the reason a
## splice was refused ("" when the final safety check failed).
static func splice_plugins(text: String, enable: PackedStringArray, disable: PackedStringArray, addons_root: String) -> Dictionary:
	var before := ConfigFile.new()
	if before.parse(text) != OK:
		return {"ok": false, "text": text, "changed": false, "error": "", "parse": true}
	var cur := PackedStringArray(before.get_value("editor_plugins", "enabled", PackedStringArray()))
	var want := edit_list(cur, enable, disable, addons_root)
	if want == cur:
		return {"ok": true, "text": text, "changed": false, "error": "", "parse": false}
	var sp := _splice_enabled(text, want)
	if not sp.ok:
		return {"ok": false, "text": text, "changed": false, "error": sp.error, "parse": false}
	var out: String = sp.text
	if not _only_enabled_changed(text, out, sp, want):
		return {"ok": false, "text": text, "changed": false, "error": "", "parse": false}
	return {"ok": true, "text": out, "changed": out != text, "error": "", "parse": false}


## [[name, value], ...] of [autoload] in file order, values as written.
static func read_autoloads(text: String) -> Dictionary:
	var cfg := ConfigFile.new()
	if cfg.parse(text) != OK:
		return {"ok": false, "error": "project.godot does not parse", "entries": []}
	var entries := []
	if cfg.has_section("autoload"):
		for k in cfg.get_section_keys("autoload"):
			entries.append([k, str(cfg.get_value("autoload", k))])
	return {"ok": true, "error": "", "entries": entries}


static func _splice_fail(text: String, msg: String) -> Dictionary:
	return {"ok": false, "text": text, "changed": false, "error": msg}


## Removes the [autoload] lines of every name in `owned_before` or `want`, then
## writes `want` ([{name, path}], final order, path without "*") as
## Name="*path" lines right after the last remaining line of [autoload]
## (creating the section at the end when absent). Returns {ok, text, changed, error}.
static func splice_autoloads(text: String, want: Array, owned_before: PackedStringArray) -> Dictionary:
	var pre := ConfigFile.new()
	if pre.parse(text) != OK:
		return _splice_fail(text, "cannot parse project.godot")
	var cr := "\r" if text.contains("\r\n") else ""
	var eol := cr + "\n"
	var touched := {}
	for n in owned_before:
		touched[n] = true
	var new_lines := PackedStringArray()
	var expect := {}
	for w in want:
		touched[w.name] = true
		new_lines.append("%s=\"*%s\"" % [w.name, w.path])
		expect[w.name] = "*" + str(w.path)
	var lines := text.split("\n")
	var header := -1
	for i in lines.size():
		if _strip_comment(lines[i]) == "[autoload]":
			header = i
			break
	var out := ""
	if header == -1:
		if want.is_empty():
			return {"ok": true, "text": text, "changed": false, "error": ""}
		var base := text
		if base != "" and not base.ends_with("\n"):
			base += eol
		out = base + eol + "[autoload]" + eol + eol + eol.join(new_lines) + eol
		if not out.begins_with(text):
			return _splice_fail(text, "cannot safely edit [autoload]")
	else:
		var last := header
		var removed := []
		for i in range(header + 1, lines.size()):
			if _strip_comment(lines[i]).begins_with("["):
				break
			var eq := lines[i].find("=")
			if eq > 0 and touched.has(lines[i].substr(0, eq).strip_edges().trim_prefix("\"").trim_suffix("\"")):
				if not _complete_value(lines[i].substr(eq + 1)):
					return _splice_fail(text, "the value of %s in [autoload] spans several lines" % lines[i].substr(0, eq).strip_edges())
				removed.append(i)
			elif lines[i].strip_edges() != "" and not lines[i].strip_edges().begins_with(";"):
				last = i
		# Only owned lines in the section: they go back where the first one was
		# (after the blank and comment lines below the header), so re-splicing
		# the same entries changes nothing.
		if last == header and not removed.is_empty():
			for i in range(header + 1, removed[0]):
				last = i
		var kept := PackedStringArray()
		var at := 0
		for i in lines.size():
			if i in removed:
				continue
			kept.append(lines[i])
			if i == last:
				at = kept.size()
		var no_final_eol := last == lines.size() - 1
		if no_final_eol and cr != "" and not new_lines.is_empty():
			kept[at - 1] += cr
		var ins := PackedStringArray()
		for j in new_lines.size():
			ins.append(new_lines[j] + cr)
		if no_final_eol and not ins.is_empty():
			ins[ins.size() - 1] = new_lines[new_lines.size() - 1]
		for j in ins.size():
			kept.insert(at + j, ins[j])
		out = "\n".join(kept)
		# Untouched lines must be byte-identical.
		var rest := Array(out.split("\n"))
		for j in ins.size():
			rest.remove_at(at)
		var orig := Array(lines)
		if no_final_eol and cr != "" and not new_lines.is_empty():
			orig[orig.size() - 1] += cr
		for k in range(removed.size() - 1, -1, -1):
			orig.remove_at(removed[k])
		if rest != orig:
			return _splice_fail(text, "cannot safely edit [autoload]")
	if out == text:
		return {"ok": true, "text": text, "changed": false, "error": ""}
	var cfg := ConfigFile.new()
	if cfg.parse(out) != OK:
		return _splice_fail(text, "the edited [autoload] would not parse")
	for w in want:
		if str(cfg.get_value("autoload", w.name, "")) != expect[w.name]:
			return _splice_fail(text, "cannot safely edit [autoload]")
	for n in owned_before:
		if not expect.has(n) and cfg.has_section_key("autoload", n):
			return _splice_fail(text, "cannot safely edit [autoload]")
	return {"ok": true, "text": out, "changed": true, "error": ""}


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
