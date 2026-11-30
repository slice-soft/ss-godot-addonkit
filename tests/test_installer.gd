extends "res://tests/suite.gd"

const Installer = preload("res://addons/addonkit/core/installer.gd")
const Archive = preload("res://addons/addonkit/core/archive.gd")
const FakeFetcher = preload("res://tests/fake_fetcher.gd")
const ZipBuilder = preload("res://tests/zip_builder.gd")

const URL := "https://example.com/foo.zip"


func _zip_bytes(dir: String, files: Dictionary) -> PackedByteArray:
	var p := dir + "/src.zip"
	ZipBuilder.build(p, files)
	return FileAccess.get_file_as_bytes(p)


func _setup(tag: String) -> Dictionary:
	var f := FakeFetcher.new()
	var root := tmp_dir(tag + "_addons")
	var staging := tmp_dir(tag + "_staging")
	var inst := Installer.new(f, root, staging)
	return {"f": f, "root": root, "staging": staging, "inst": inst, "src": tmp_dir(tag + "_src")}


func _v(files: Dictionary) -> Dictionary:
	var out := {}
	for k in files:
		out["foo/" + k] = files[k]
	out["foo/plugin.cfg"] = "[plugin]\nname=\"foo\"\n"
	return out


func test_fresh_install() -> void:
	var s := _setup("fresh")
	var bytes := _zip_bytes(s.src, _v({"a.gd": "A"}))
	s.f.routes[URL] = {"status": 200, "bytes": bytes}
	var r: Dictionary = await s.inst.install_one("foo", URL, "", "", false, {})
	check(r.ok, "ok " + str(r.error))
	check(FileAccess.file_exists(s.root + "/foo/a.gd"), "a.gd landed")
	check(FileAccess.file_exists(s.root + "/foo/plugin.cfg"), "plugin.cfg landed")
	check_eq(r.sha256, Archive.sha256_bytes(bytes), "sha")
	check_eq(r.path, "foo/", "prefix")
	check(not FileAccess.file_exists(s.staging + "/foo.zip"), "zip removed")
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(s.staging + "/foo.old")), "no .old left")


func test_upgrade_replaces_files() -> void:
	var s := _setup("upg")
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, _v({"old.gd": "1"}))}
	var r1: Dictionary = await s.inst.install_one("foo", URL, "", "", false, {})
	check(r1.ok, "v1 ok")
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, _v({"new.gd": "2"}))}
	var lock := {"foo": {"version": "1.0.0"}}
	var r2: Dictionary = await s.inst.install_one("foo", URL, "", "", false, lock)
	check(r2.ok, "v2 ok " + str(r2.error))
	check(FileAccess.file_exists(s.root + "/foo/new.gd"), "new.gd")
	check(not FileAccess.file_exists(s.root + "/foo/old.gd"), "old.gd gone")


func test_failed_download_leaves_previous_install() -> void:
	var s := _setup("faildl")
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, _v({"a.gd": "A"}))}
	await s.inst.install_one("foo", URL, "", "", false, {})
	s.f.routes[URL] = {"status": 403}
	var r: Dictionary = await s.inst.install_one("foo", URL, "", "", false, {"foo": {}})
	check(not r.ok, "failed")
	check(FileAccess.file_exists(s.root + "/foo/a.gd"), "v1 intact")
	check(String(r.error).contains(URL + " returned 403"), "plain 403 names the url")
	check(not String(r.error).contains("GITHUB_TOKEN"), "no token hint for a download")
	check(String(r.error).begins_with("foo: download failed: "), "prefix")


func test_unmanaged_folder_refused_without_adopt() -> void:
	var s := _setup("own")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(s.root + "/foo"))
	var f := FileAccess.open(s.root + "/foo/mine.gd", FileAccess.WRITE)
	f.store_string("mine")
	f.close()
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, _v({"a.gd": "A"}))}
	var r: Dictionary = await s.inst.install_one("foo", URL, "", "", false, {})
	check(not r.ok, "refused")
	check(String(r.error).contains("--adopt"), "mentions --adopt")
	check(String(r.error).contains("foo"), "names addon")
	check(String(r.error).contains(s.root + "/foo"), "names path")
	check(FileAccess.file_exists(s.root + "/foo/mine.gd"), "mine.gd intact")
	check_eq(s.f.calls.size(), 0, "nothing downloaded")
	var r2: Dictionary = await s.inst.install_one("foo", URL, "", "", true, {})
	check(r2.ok, "adopt ok " + str(r2.error))
	check(FileAccess.file_exists(s.root + "/foo/a.gd"), "a.gd")
	check(not FileAccess.file_exists(s.root + "/foo/mine.gd"), "mine.gd replaced")


func test_checksum_mismatch_writes_nothing() -> void:
	var s := _setup("sha")
	var bytes := _zip_bytes(s.src, _v({"a.gd": "A"}))
	s.f.routes[URL] = {"status": 200, "bytes": bytes}
	var r: Dictionary = await s.inst.install_one("foo", URL, "deadbeef", "", false, {})
	check(not r.ok, "failed")
	check(String(r.error).contains("foo"), "names addon")
	check(String(r.error).contains("deadbeef"), "expected sha")
	check(String(r.error).contains(Archive.sha256_bytes(bytes)), "actual sha")
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(s.root + "/foo")), "nothing written")
	check(not FileAccess.file_exists(s.staging + "/foo.zip"), "no zip in staging")
	var r2: Dictionary = await s.inst.install_one("foo", URL, Archive.sha256_bytes(bytes), "", false, {})
	check(r2.ok, "matching sha ok")


func test_corrupt_archive_leaves_live_folder_and_cleans_staging() -> void:
	var s := _setup("exfail")
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, _v({"a.gd": "A"}))}
	await s.inst.install_one("foo", URL, "", "", false, {})
	# A corrupt archive makes locate/extract fail after download.
	s.f.routes[URL] = {"status": 200, "bytes": PackedByteArray([1, 2, 3])}
	var r: Dictionary = await s.inst.install_one("foo", URL, "", "", false, {"foo": {}})
	check(not r.ok, "failed")
	check(FileAccess.file_exists(s.root + "/foo/a.gd"), "live intact")
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(s.staging + "/foo.new")), "no .new")
	check(not FileAccess.file_exists(s.staging + "/foo.zip"), "no zip")


func test_extract_write_error_reported() -> void:
	var dir := tmp_dir("exwrite")
	ZipBuilder.build(dir + "/a.zip", {"p/x.gd": "x"})
	# dest is a regular file, so folder creation / open must fail
	var f := FileAccess.open(dir + "/dest", FileAccess.WRITE)
	f.store_string("x")
	f.close()
	var r := Archive.extract(dir + "/a.zip", "p/", dir + "/dest")
	check(not r.ok, "extract fails")
	check(String(r.error).contains("x.gd"), "names file: " + str(r.error))


func test_uninstall() -> void:
	var s := _setup("uninst")
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, _v({"sub/a.gd": "A"}))}
	await s.inst.install_one("foo", URL, "", "", false, {})
	check_eq(s.inst.uninstall("foo"), OK, "uninstall ok")
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(s.root + "/foo")), "gone")
	check_eq(s.inst.uninstall("foo"), OK, "absent is ok")


func test_set_plugins_enabled() -> void:
	var root := tmp_dir("plug_addons")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(root + "/foo"))
	var f := FileAccess.open(root + "/foo/plugin.cfg", FileAccess.WRITE)
	f.store_string("[plugin]\n")
	f.close()
	var key := "editor_plugins/enabled"
	var had := ProjectSettings.has_setting(key)
	var original = ProjectSettings.get_setting(key, PackedStringArray())
	ProjectSettings.set_setting(key, PackedStringArray(["res://addons/user/plugin.cfg"]))
	Installer.set_plugins_enabled(PackedStringArray(["foo", "nocfg"]), root, false)
	Installer.set_plugins_enabled(PackedStringArray(["foo"]), root, false)
	var now: PackedStringArray = ProjectSettings.get_setting(key)
	check(now.has("res://addons/user/plugin.cfg"), "keeps existing")
	check(now.has(root + "/foo/plugin.cfg"), "adds foo")
	check(not now.has(root + "/nocfg/plugin.cfg"), "skips missing cfg")
	check_eq(now.size(), 2, "no duplicates")
	ProjectSettings.set_setting(key, original if had else null)


func test_zip_slip_extract_failure_cleans_up() -> void:
	var s := _setup("slip")
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, _v({"a.gd": "A"}))}
	await s.inst.install_one("foo", URL, "", "", false, {})
	s.f.routes[URL] = {"status": 200, "bytes": _zip_bytes(s.src, {
		"foo/plugin.cfg": "c", "foo/../../evil.gd": "evil"})}
	var r: Dictionary = await s.inst.install_one("foo", URL, "", "", false, {"foo": {}})
	check(not r.ok, "failed")
	check(String(r.error).contains("unsafe"), "extract branch: " + str(r.error))
	check(FileAccess.file_exists(s.root + "/foo/a.gd"), "live intact")
	check(not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(s.staging + "/foo.new")), "no .new")
	check(not FileAccess.file_exists(s.staging + "/foo.zip"), "no zip")


func _sentinel(path: String) -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string("s")
	f.close()


func test_invalid_names_rejected() -> void:
	var s := _setup("badname")
	var outer: String = s.root.get_base_dir()
	_sentinel(s.root + "/keep/k.gd")
	_sentinel(outer + "/outer_sentinel.txt")
	for bad in ["", ".", "..", "a/../..", "a/b", "a\\b", "c:x"]:
		check_eq(s.inst.uninstall(bad), ERR_INVALID_PARAMETER, "uninstall rejects '%s'" % bad)
	check(FileAccess.file_exists(s.root + "/keep/k.gd"), "addons root intact")
	check(FileAccess.file_exists(outer + "/outer_sentinel.txt"), "parent intact")
	for bad in ["", "../x", ".."]:
		var r: Dictionary = await s.inst.install_one(bad, URL, "", "", true, {})
		check(not r.ok, "install rejects '%s'" % bad)
		check(String(r.error).contains("not a valid addon name"), "error text")
	check_eq(s.f.calls.size(), 0, "no download")
	check(FileAccess.file_exists(s.root + "/keep/k.gd"), "root still intact")


func test_remove_tree_does_not_follow_symlink() -> void:
	var dir := tmp_dir("symlink")
	_sentinel(dir + "/target/t.gd")
	var link := ProjectSettings.globalize_path(dir + "/link")
	var out := []
	OS.execute("ln", ["-s", ProjectSettings.globalize_path(dir + "/target"), link], out)
	if not DirAccess.dir_exists_absolute(link):
		print("  skip (no symlink support)")
		return
	check_eq(Installer.remove_tree(dir + "/link"), OK, "remove link")
	check(FileAccess.file_exists(dir + "/target/t.gd"), "target intact")
	check(not DirAccess.dir_exists_absolute(link), "link removed")
