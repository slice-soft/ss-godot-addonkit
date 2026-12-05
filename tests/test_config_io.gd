extends "res://tests/suite.gd"

const ConfigIO = preload("res://addons/addonkit/core/config_io.gd")

const MANIFEST_TEXT := """[dependencies]
ss-gameforge-dialogue={"source": "github:slice-soft/ss-gameforge-godot", "version": "^1.4.0"}
gut={"source": "github:bitwes/Gut", "version": "^9.3.0"}
"""


func _write(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func _read(path: String) -> String:
	return FileAccess.get_file_as_string(path)


func test_constants() -> void:
	check_eq(ConfigIO.MANIFEST, "res://addonkit.cfg", "manifest path")
	check_eq(ConfigIO.LOCKFILE, "res://addonkit.lock", "lock path")


func test_read_manifest() -> void:
	var p := tmp_dir("cfg_read") + "/addonkit.cfg"
	_write(p, MANIFEST_TEXT)
	var r := ConfigIO.read_deps(p)
	check(r.ok, "ok")
	check_eq(r.error, "", "no error")
	check_eq(r.deps.size(), 2, "two deps")
	var d: Dictionary = r.deps["ss-gameforge-dialogue"]
	check_eq(d.version, "^1.4.0", "version")
	check_eq(d.source, "github:slice-soft/ss-gameforge-godot", "source")
	check_eq(d.tag_prefix, "", "default tag_prefix")
	check_eq(d.path, "", "default path")
	check_eq(d.asset, "", "default asset")


func test_default_version() -> void:
	var r := ConfigIO.read_deps_from_text('[dependencies]\nfoo={"source": "github:a/b"}\n')
	check(r.ok, "ok")
	check_eq(r.deps["foo"].version, "*", "default version")


func test_missing_file_is_empty() -> void:
	var r := ConfigIO.read_deps(tmp_dir("cfg_missing") + "/nope.cfg")
	check(r.ok, "ok")
	check_eq(r.deps, {}, "empty")
	check_eq(r.error, "", "no error")


func test_plugin_cfg_dependencies() -> void:
	var with_deps := '[plugin]\nname="X"\nversion="1.0.0"\n\n[dependencies]\ndep={"source": "github:o/r", "version": "^0.1.0"}\n'
	var r := ConfigIO.read_deps_from_text(with_deps)
	check(r.ok, "ok")
	check_eq(r.deps.size(), 1, "one dep")
	check_eq(r.deps["dep"].version, "^0.1.0", "version")
	var r2 := ConfigIO.read_deps_from_text('[plugin]\nname="X"\n')
	check(r2.ok, "ok no deps")
	check_eq(r2.deps, {}, "empty")


func test_bad_source_errors() -> void:
	var r := ConfigIO.read_deps_from_text('[dependencies]\nbad={"source": "gitlab:x/y"}\n')
	check(not r.ok, "not ok")
	check(r.error.contains("bad"), "error names key")
	check_eq(r.deps, {}, "deps empty on error")
	var r2 := ConfigIO.read_deps_from_text('[dependencies]\nnosrc={"version": "^1.0.0"}\n')
	check(not r2.ok and r2.error.contains("nosrc"), "missing source")
	var r3 := ConfigIO.read_deps_from_text('[dependencies]\nnotdict="github:a/b"\n')
	check(not r3.ok and r3.error.contains("notdict"), "non-dict value")


func test_parse_source() -> void:
	var s := ConfigIO.parse_source("github:slice-soft/ss-gameforge-godot")
	check(s.ok, "ok")
	check_eq(s.owner, "slice-soft", "owner")
	check_eq(s.repo, "ss-gameforge-godot", "repo")
	for bad in ["", "github:", "github:a", "github:a/", "github:/b", "github:a/b/c", "gitlab:a/b", "a/b"]:
		check(not ConfigIO.parse_source(bad).ok, "rejects '%s'" % bad)


func _entry(v: String, src: String, req: Array) -> Dictionary:
	return {
		"version": v, "source": src, "tag": "v" + v,
		"url": "https://example.com/" + v + ".zip", "sha256": "abc" + v,
		"path": "addons/x", "requested_by": req,
		"autoloads": {}, "files": [], "declared": {},
	}


func test_lock_roundtrip_sorted() -> void:
	var p := tmp_dir("cfg_lock") + "/addonkit.lock"
	var entries := {
		"b": _entry("2.0.0", "github:o/b", ["<root>"]),
		"a": _entry("1.0.0", "github:o/a", ["<root>", "b"]),
	}
	check_eq(ConfigIO.write_lock(p, entries), OK, "write ok")
	var text := _read(p)
	check(text.find("[a]") >= 0 and text.find("[a]") < text.find("[b]"), "a before b")
	var back := ConfigIO.read_lock(p)
	check(back.ok, "lock ok")
	check_eq(back.entries, entries, "roundtrip equal")
	check_eq(ConfigIO.write_lock(p, {}), OK, "write empty")
	var empty := ConfigIO.read_lock(p)
	check(empty.ok, "empty lock ok")
	check_eq(empty.entries, {}, "empty lock")
	var missing := ConfigIO.read_lock(tmp_dir("cfg_lock2") + "/none.lock")
	check(missing.ok, "missing lock ok")
	check_eq(missing.entries, {}, "missing lock entries")
	check_eq(missing.error, "", "missing lock no error")


func test_lock_incomplete_errors() -> void:
	var p := tmp_dir("cfg_lock3") + "/addonkit.lock"
	_write(p, '[a]\nversion="1.0.0"\nsource="github:o/a"\ntag="v1.0.0"\nurl="u"\npath="x"\nrequested_by=["<root>"]\n')
	var r := ConfigIO.read_lock(p)
	check(not r.ok, "missing sha256 rejected")
	check(r.error.contains("a") and r.error.contains("sha256"), "error names section and key")
	check_eq(r.entries, {}, "entries empty on error")
	_write(p, '[a]\nversion="1.0.0"\nsource="github:o/a"\ntag="v1.0.0"\nurl="https://example.com/a.zip"\nsha256="s"\npath="x"\nrequested_by="<root>"\n')
	var r2 := ConfigIO.read_lock(p)
	check(not r2.ok and r2.error.contains("requested_by"), "string requested_by rejected")


func test_manifest_add_remove() -> void:
	var p := tmp_dir("cfg_manifest") + "/addonkit.cfg"
	check_eq(ConfigIO.write_manifest_entry(p, "gut", {"source": "github:bitwes/Gut", "version": "^9.3.0"}), OK, "add creates file")
	check_eq(ConfigIO.write_manifest_entry(p, "other", {"source": "github:o/r", "tag_prefix": "v", "path": "addons/other", "asset": "other*.zip"}), OK, "add second")
	var r := ConfigIO.read_deps(p)
	check(r.ok, "readable")
	check_eq(r.deps.size(), 2, "two")
	check_eq(r.deps["gut"].version, "^9.3.0", "version")
	check_eq(r.deps["other"].version, "*", "default version")
	check_eq(r.deps["other"].tag_prefix, "v", "tag_prefix")
	check_eq(r.deps["other"].path, "addons/other", "path")
	check_eq(r.deps["other"].asset, "other*.zip", "asset")
	check(not _read(p).contains("tag_prefix=\"\""), "no empty keys")
	# overwrite replaces
	ConfigIO.write_manifest_entry(p, "gut", {"source": "github:bitwes/Gut", "version": "^9.4.0"})
	check_eq(ConfigIO.read_deps(p).deps["gut"].version, "^9.4.0", "replaced")
	check_eq(ConfigIO.remove_manifest_entry(p, "gut"), OK, "remove")
	check_eq(ConfigIO.read_deps(p).deps.size(), 1, "one left")
	check_eq(ConfigIO.remove_manifest_entry(p, "missing"), OK, "remove missing ok")


func test_manifest_bad_source_rejected() -> void:
	var p := tmp_dir("cfg_manifest_bad") + "/addonkit.cfg"
	check_eq(ConfigIO.write_manifest_entry(p, "x", {"source": "gitlab:a/b"}), ERR_INVALID_PARAMETER, "bad source")
	check(not FileAccess.file_exists(p), "nothing written")
	ConfigIO.write_manifest_entry(p, "ok", {"source": "github:a/b"})
	var before := _read(p)
	check_eq(ConfigIO.write_manifest_entry(p, "y", {"version": "^1.0.0"}), ERR_INVALID_PARAMETER, "missing source")
	check_eq(_read(p), before, "file unchanged")


func test_lock_url_must_be_https() -> void:
	var p := tmp_dir("cfg_lock_https") + "/addonkit.lock"
	for u in ["http://api.github.com?@127.0.0.1:8765/x", "http://codeload.github.com/o/a/zip/refs/tags/v1.0.0", "ftp://x/y.zip", "HTTPS://x/y.zip"]:
		_write(p, '[a]\nversion="1.0.0"\nsource="github:o/a"\ntag="v1.0.0"\nurl="%s"\nsha256="s"\npath="x"\nrequested_by=["<root>"]\n' % u)
		var r := ConfigIO.read_lock(p)
		check(not r.ok, "url %s rejected" % u)
		check(r.error.contains("[a]") and r.error.contains("url") and r.error.contains("https://"), "error names section, key and https: " + r.error)


func test_lock_empty_values_rejected() -> void:
	var p := tmp_dir("cfg_lock_empty") + "/addonkit.lock"
	var vals := {"version": "1.0.0", "source": "github:o/a", "tag": "v1.0.0", "url": "https://example.com/a.zip", "sha256": "s", "path": ""}
	for k in ["version", "source", "tag", "url", "sha256"]:
		var text := "[a]\n"
		for key in vals:
			text += "%s=\"%s\"\n" % [key, "" if key == k else vals[key]]
		text += "requested_by=[\"<root>\"]\n"
		_write(p, text)
		var r := ConfigIO.read_lock(p)
		check(not r.ok, "empty %s rejected" % k)
		check(r.error.contains("[a]") and r.error.contains("'%s'" % k) and r.error.contains("empty"), "error names section and key: " + r.error)
	var ok_text := "[a]\n"
	for key in vals:
		ok_text += "%s=\"%s\"\n" % [key, vals[key]]
	ok_text += "requested_by=[\"<root>\"]\n"
	_write(p, ok_text)
	var ok := ConfigIO.read_lock(p)
	check(ok.ok, "empty path (archive root) still allowed: " + ok.error)
	check_eq(ok.entries.a.path, "", "path kept empty")


const EFFECT_MANIFEST := """[dependencies]
savekit={"source": "github:x/savekit", "autoloads": {"SaveManager": "res://addons/savekit/m.gd"}, "extra_paths": {"ggs/x": "seed"}}
plain={"source": "github:x/plain"}
"""


func test_manifest_effect_keys() -> void:
	var r := ConfigIO.read_deps_from_text(EFFECT_MANIFEST)
	check(r.ok, "ok: " + r.error)
	check_eq(r.deps.savekit.autoloads, {"SaveManager": "res://addons/savekit/m.gd"}, "autoloads")
	check_eq(r.deps.savekit.extra_paths, {"ggs/x": "seed"}, "extra_paths")
	check(not r.deps.plain.has("autoloads"), "plain has no autoloads")
	check(not r.deps.plain.has("extra_paths"), "plain has no extra_paths")


func test_manifest_effect_key_types() -> void:
	for k in ["autoloads", "extra_paths"]:
		var r := ConfigIO.read_deps_from_text('[dependencies]\nsavekit={"source": "github:x/savekit", "%s": "x"}\n' % k)
		check(not r.ok, "%s string rejected" % k)
		check(r.error.contains('"%s" must be a dictionary' % k), "error: " + r.error)


func test_manifest_empty_autoloads_kept() -> void:
	var r := ConfigIO.read_deps_from_text('[dependencies]\nsavekit={"source": "github:x/savekit", "autoloads": {}}\n')
	check(r.ok, "ok")
	check(r.deps.savekit.has("autoloads"), "present")
	check_eq(r.deps.savekit.autoloads, {}, "empty")


func test_write_manifest_entry_keeps_effects() -> void:
	var p := tmp_dir("cfg_effects") + "/addonkit.cfg"
	var spec := {"source": "github:x/savekit", "autoloads": {"A": "res://addons/a/a.gd"}, "extra_paths": {"ggs/x": "managed"}}
	check_eq(ConfigIO.write_manifest_entry(p, "savekit", spec), OK, "written")
	var r := ConfigIO.read_deps(p)
	check(r.ok, "ok: " + r.error)
	check_eq(r.deps.savekit.autoloads, spec.autoloads, "autoloads kept")
	check_eq(r.deps.savekit.extra_paths, spec.extra_paths, "extra_paths kept")


func test_lock_effect_keys_roundtrip() -> void:
	var p := tmp_dir("lock_effects") + "/addonkit.lock"
	var e := {"version": "1.0.0", "source": "github:o/r", "tag": "v1.0.0", "url": "https://x/y.zip", "sha256": "abc", "path": "",
		"requested_by": ["<root>"],
		"autoloads": {"GGS": "res://addons/ggs/core/global_manager/global_manager.tscn"},
		"files": ["ggs/components"],
		"declared": {"autoloads": {"GGS": "core/global_manager/global_manager.tscn"}}}
	check_eq(ConfigIO.write_lock(p, {"ggs": e}), OK, "written")
	var r := ConfigIO.read_lock(p)
	check(r.ok, "ok: " + r.error)
	check_eq(r.entries.ggs.autoloads, e.autoloads, "autoloads")
	check_eq(r.entries.ggs.files, e.files, "files")
	check_eq(r.entries.ggs.declared, e.declared, "declared")


func test_lock_without_effect_keys() -> void:
	var p := tmp_dir("lock_noeffects") + "/addonkit.lock"
	_write(p, '[a]\nversion="1.0.0"\nsource="github:o/r"\ntag="v1.0.0"\nurl="https://x/y.zip"\nsha256="abc"\npath=""\nrequested_by=["<root>"]\n')
	var r := ConfigIO.read_lock(p)
	check(r.ok, "ok: " + r.error)
	check_eq(r.entries.a.autoloads, {}, "autoloads default")
	check_eq(r.entries.a.files, [], "files default")
	check_eq(r.entries.a.declared, {}, "declared default")
	check_eq(ConfigIO.write_lock(p, r.entries), OK, "rewritten")
	var text := _read(p)
	check(not text.contains("autoloads="), "no autoloads line")
	check(not text.contains("files="), "no files line")
	check(not text.contains("declared="), "no declared line")


const LOCK_HEAD := '[a]\nversion="1.0.0"\nsource="github:o/r"\ntag="v1.0.0"\nurl="https://x/y.zip"\nsha256="abc"\npath=""\nrequested_by=["<root>"]\n'


func test_lock_bad_files_rejected() -> void:
	var p := tmp_dir("lock_badfiles") + "/addonkit.lock"
	for bad in ["../x", "addons", "", ".git", "/etc", "a/../b", "res://x"]:
		_write(p, LOCK_HEAD + "files=[%s]\n" % JSON.stringify(bad))
		var r := ConfigIO.read_lock(p)
		check(not r.ok, "files %s rejected" % JSON.stringify(bad))
		check(r.error.contains("'files'") and r.error.contains("[a]"), "names the key and section: " + r.error)
	_write(p, LOCK_HEAD + 'files=["ggs/components", "ggs/x.tres"]\n')
	check(ConfigIO.read_lock(p).ok, "safe files accepted")


func test_lock_bad_autoloads_rejected() -> void:
	var p := tmp_dir("lock_badauto") + "/addonkit.lock"
	var bads := [
		'{"1bad": "res://addons/a/a.gd"}',
		'{"A": "addons/a/a.gd"}',
		'{"A": "res://addons/a/../../x.gd"}',
		'{"A": "res://addons//a.gd"}',
		'{"A": 3}',
	]
	for bad in bads:
		_write(p, LOCK_HEAD + "autoloads=%s\n" % bad)
		var r := ConfigIO.read_lock(p)
		check(not r.ok, "autoloads %s rejected" % bad)
		check(r.error.contains("'autoloads'") and r.error.contains("[a]"), "names the key and section: " + r.error)
	_write(p, LOCK_HEAD + 'autoloads={"SaveManager": "res://addons/a/m.gd"}\n')
	check(ConfigIO.read_lock(p).ok, "valid autoload accepted")
