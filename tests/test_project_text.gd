extends "res://tests/suite.gd"

const ProjectText = preload("res://addons/addonkit/core/project_text.gd")


func _autoload_lines(text: String) -> Array:
	var out := []
	var in_sec := false
	for l in text.split("\n"):
		var s := l.strip_edges()
		if s.begins_with("["):
			in_sec = s == "[autoload]"
			continue
		if in_sec and s != "":
			out.append(l)
	return out


func test_read_autoloads_order() -> void:
	var r := ProjectText.read_autoloads("[autoload]\nB=\"*res://b.gd\"\n; c\nA=\"res://a.tscn\"\n")
	check(r.ok, "ok")
	check_eq(r.entries, [["B", "*res://b.gd"], ["A", "res://a.tscn"]], "entries in order")


func test_splice_autoloads_appends_after_user_lines() -> void:
	var text := "config_version=5\n\n[autoload]\n\nU=\"*res://u.gd\"\n\n[display]\nx=1\n"
	var r := ProjectText.splice_autoloads(text, [{"name": "X", "path": "res://addons/p/x.gd"}], PackedStringArray())
	check(r.ok, "ok " + str(r.error))
	check(r.changed, "changed")
	check_eq(_autoload_lines(r.text), ["U=\"*res://u.gd\"", "X=\"*res://addons/p/x.gd\""], "order")
	check(r.text.contains("\n\n[display]\nx=1\n"), "next section kept")


func test_splice_autoloads_reorders_only_owned() -> void:
	var text := "[autoload]\nX=\"*res://x.gd\"\nU=\"*res://u.gd\"\nY=\"*res://y.gd\"\n"
	var want := [{"name": "Y", "path": "res://y.gd"}, {"name": "X", "path": "res://x.gd"}]
	var r := ProjectText.splice_autoloads(text, want, PackedStringArray(["X", "Y"]))
	check(r.ok, "ok " + str(r.error))
	check_eq(_autoload_lines(r.text), ["U=\"*res://u.gd\"", "Y=\"*res://y.gd\"", "X=\"*res://x.gd\""], "order")


func test_splice_autoloads_removes_owned() -> void:
	var text := "[autoload]\nX=\"*res://x.gd\"\nU=\"*res://u.gd\"\n"
	var r := ProjectText.splice_autoloads(text, [], PackedStringArray(["X"]))
	check(r.ok, "ok " + str(r.error))
	check_eq(r.text, "[autoload]\nU=\"*res://u.gd\"\n", "X gone, U and header kept")
	check(r.changed, "changed")


func test_splice_autoloads_creates_section() -> void:
	var text := "config_version=5\n\n[application]\nname=\"x\"\n"
	var r := ProjectText.splice_autoloads(text, [{"name": "X", "path": "res://x.gd"}], PackedStringArray())
	check(r.ok, "ok " + str(r.error))
	check(r.text.begins_with(text), "prefix kept")
	check_eq(_autoload_lines(r.text), ["X=\"*res://x.gd\""], "lines")
	check(r.text.contains("[autoload]"), "section created")
	var rr := ProjectText.read_autoloads(r.text)
	check_eq(rr.entries, [["X", "*res://x.gd"]], "parses")


func test_splice_autoloads_crlf_and_comments() -> void:
	var text := "[autoload]\r\n; note\r\nN=\"res://n.tscn\"\r\n\r\n[display]\r\nx=1\r\n"
	var r := ProjectText.splice_autoloads(text, [{"name": "X", "path": "res://x.gd"}], PackedStringArray())
	check(r.ok, "ok " + str(r.error))
	check(r.text.begins_with("[autoload]\r\n; note\r\nN=\"res://n.tscn\"\r\n"), "comment and N byte-identical")
	check(r.text.contains("X=\"*res://x.gd\"\r\n"), "new line has CRLF")
	check(not r.text.replace("\r\n", "").contains("\n"), "no bare LF")


func test_splice_autoloads_noop() -> void:
	var text := "[autoload]\nU=\"*res://u.gd\"\nX=\"*res://x.gd\"\nY=\"*res://y.gd\"\n"
	var want := [{"name": "X", "path": "res://x.gd"}, {"name": "Y", "path": "res://y.gd"}]
	var r := ProjectText.splice_autoloads(text, want, PackedStringArray(["X", "Y"]))
	check(r.ok, "ok")
	check(not r.changed, "unchanged")
	check_eq(r.text, text, "text identical")


func test_splice_autoloads_noop_owned_only_section() -> void:
	# The layout splice_autoloads itself creates: only owned lines, after a
	# blank line (and a comment) below the header.
	for text in ["config_version=5\n\n[autoload]\n\nX=\"*res://x.gd\"\nY=\"*res://y.gd\"\n",
			"[autoload]\r\n; mine\r\n\r\nX=\"*res://x.gd\"\r\nY=\"*res://y.gd\"\r\n\r\n[display]\r\nx=1\r\n"]:
		var want := [{"name": "X", "path": "res://x.gd"}, {"name": "Y", "path": "res://y.gd"}]
		var r := ProjectText.splice_autoloads(text, want, PackedStringArray(["X", "Y"]))
		check(r.ok, "ok " + str(r.error))
		check(not r.changed, "unchanged")
		check_eq(r.text, text, "text identical")


func test_splice_autoloads_refuses_multiline() -> void:
	var text := "[autoload]\nX={\n\"a\": 1\n}\n"
	var r := ProjectText.splice_autoloads(text, [{"name": "X", "path": "res://x.gd"}], PackedStringArray())
	check(not r.ok, "refused")
	check_eq(r.text, text, "text unchanged")
	check(not r.changed, "not changed")


func test_splice_autoloads_unparsable_input() -> void:
	var text := "[autoload\nX=\n"
	var r := ProjectText.splice_autoloads(text, [{"name": "X", "path": "res://x.gd"}], PackedStringArray())
	check(not r.ok, "refused")
	check_eq(r.error, "cannot parse project.godot", "error")
	check_eq(r.text, text, "text unchanged")


func test_splice_autoloads_trailing_comment_stays_with_next_section() -> void:
	var text := "[autoload]\nU=\"*res://u.gd\"\n\n; display settings\n[display]\nx=1\n"
	var r := ProjectText.splice_autoloads(text, [{"name": "X", "path": "res://x.gd"}], PackedStringArray())
	check(r.ok, "ok " + str(r.error))
	check_eq(r.text, "[autoload]\nU=\"*res://u.gd\"\nX=\"*res://x.gd\"\n\n; display settings\n[display]\nx=1\n", "inserted right after U")


func test_splice_autoloads_no_final_newline_crlf() -> void:
	var r := ProjectText.splice_autoloads("[autoload]\r\nU=\"*res://u.gd\"", [{"name": "X", "path": "res://x.gd"}], PackedStringArray())
	check(r.ok, "ok " + str(r.error))
	check_eq(r.text, "[autoload]\r\nU=\"*res://u.gd\"\r\nX=\"*res://x.gd\"", "old last line gains CRLF")


func test_splice_plugins_same_as_before() -> void:
	var root := tmp_dir("pt_addons")
	DirAccess.make_dir_recursive_absolute(root + "/foo")
	var f := FileAccess.open(root + "/foo/plugin.cfg", FileAccess.WRITE)
	f.store_string("[plugin]\n")
	f.close()
	var en := PackedStringArray(["foo"])
	var none := PackedStringArray()
	# append
	var r := ProjectText.splice_plugins("config_version=5\n", en, none, root)
	check(r.ok and r.changed, "append ok")
	check(r.text.ends_with("[editor_plugins]\n\nenabled=PackedStringArray(\"%s/foo/plugin.cfg\")\n" % root), "append text " + r.text)
	# insert
	r = ProjectText.splice_plugins("[editor_plugins]\n\n[x]\na=1\n", en, none, root)
	check(r.ok and r.changed, "insert ok")
	check(r.text.begins_with("[editor_plugins]\n\nenabled=PackedStringArray(\"%s/foo/plugin.cfg\")\n" % root), "insert text " + r.text)
	# replace, then disable
	var t: String = r.text
	r = ProjectText.splice_plugins(t, none, en, root)
	check(r.ok and r.changed, "replace ok")
	check(r.text.contains("enabled=PackedStringArray()"), "replaced " + r.text)
	r = ProjectText.splice_plugins(t, en, none, root)
	check(r.ok and not r.changed and r.text == t, "noop")


func test_splice_autoloads_no_final_newline() -> void:
	var r := ProjectText.splice_autoloads("[autoload]\nU=\"*res://u.gd\"", [{"name": "X", "path": "res://x.gd"}], PackedStringArray())
	check(r.ok, "ok " + str(r.error))
	check_eq(r.text, "[autoload]\nU=\"*res://u.gd\"\nX=\"*res://x.gd\"", "no trailing newline added")
