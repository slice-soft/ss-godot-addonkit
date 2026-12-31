extends "res://tests/suite.gd"

const Credentials = preload("res://addons/addonkit/core/credentials.gd")
const ConfigIO = preload("res://addons/addonkit/core/config_io.gd")
const HttpFetcher = preload("res://addons/addonkit/core/http_fetcher.gd")
const IndexWriter = preload("res://addons/addonkit/core/index_writer.gd")
const Sources = preload("res://addons/addonkit/core/sources.gd")
const SourceRegistry = preload("res://addons/addonkit/core/source_registry.gd")
const FakeFetcher = preload("res://tests/fake_fetcher.gd")
const ZipBuilder = preload("res://tests/zip_builder.gd")

const BASE := "https://reg.example/godot/hud"
const SPEC := {"source": "registry:" + BASE}
const SHA := "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"


## Answers from a table and records what would be sent.
class CaptureFetcher:
	extends "res://addons/addonkit/core/http_fetcher.gd"
	var sent: Array = []
	var answers: Dictionary = {}

	func _init(tokens: Dictionary) -> void:
		super._init(null, "gh", tokens)

	func _request(url: String, headers: PackedStringArray, _timeout: float, max_redirects: int = MAX_REDIRECTS) -> Dictionary:
		var auth := ""
		for h in headers:
			if h.begins_with("Authorization: "):
				auth += h.trim_prefix("Authorization: ")
		sent.append([url, auth, max_redirects])
		var a: Dictionary = answers.get(url, {"status": 200})
		var good: bool = a.status < 300
		return {"ok": good, "status": a.status, "headers": a.get("headers", {}), "body": "{}".to_utf8_buffer(), "error": "" if good else _error_for(a.status, url)}


func _index(versions: Dictionary) -> Dictionary:
	return {"status": 200, "data": {"format": 1.0, "name": "hud", "versions": versions}}


func test_parse_source() -> void:
	check_eq(ConfigIO.parse_source("registry:https://h.io/a/b/").base, "https://h.io/a/b", "trailing slash dropped")
	check_eq(ConfigIO.parse_source("registry:https://h.io:8443/a").kind, "registry", "port allowed")
	for bad in ["registry:http://h.io/a", "registry:h.io/a", "registry:https://", "registry:https://u@h.io/a", "registry:https://u:p@h.io/a",
			"registry:https://h.io/a?token=x", "registry:https://h.io/a#x", "registry:https://h.io/../a", "registry:https://h.io/a//b", "registry:https://h.io\\@evil/a", "registry:https://h.io/a b"]:
		check(not ConfigIO.parse_source(bad).ok, "refused: " + bad)


func test_credentials_match_whole_host() -> void:
	var t := Credentials.parse("empresa.jfrog.io=abc=\n h.io:8443 = u:p \nbroken\n=x\nh2.io=\nu@h3.io=x")
	check_eq(t, {"empresa.jfrog.io": "abc=", "h.io:8443": "u:p"}, "parsed")
	check_eq(Credentials.parse(Credentials.to_text(t)), t, "round trip")
	check_eq(Credentials.header("abc"), "Authorization: Bearer abc", "token")
	check_eq(Credentials.header("u:p"), "Authorization: Basic dTpw", "user:password")
	check_eq(Credentials.host_of("https://H.io:443/x"), "h.io", "case and default port")


func test_credential_only_goes_to_its_host() -> void:
	var f := CaptureFetcher.new({"empresa.jfrog.io": "abc"})
	await f.get_json("https://empresa.jfrog.io/x/index.json")
	check_eq(f.sent[0].slice(1), ["Bearer abc", 0], "sent, and redirects are not left to HTTPRequest")
	for u in ["https://empresa-jfrog.io/x", "https://empresa.jfrog.io.evil.example/x", "https://empresa.jfrog.io:8443/x", "https://eu.empresa.jfrog.io/x",
			"https://empresa.jfrog.io@evil.example/x", "https://empresa.jfrog.io\\@evil.example/x", "https://evil.example/empresa.jfrog.io/x"]:
		f.sent.clear()
		await f.get_bytes(u)
		await f.get_json(u)
		check(f.sent.size() == 2 and f.sent[0][1] == "" and f.sent[1][1] == "", "nothing sent to " + u)


func test_redirects() -> void:
	var f := CaptureFetcher.new({"reg.example": "abc", "other.example": "xyz"})
	var url := BASE + "/a.zip"
	f.answers[url] = {"status": 302, "headers": {"location": "https://cdn.example/a?sig=secret"}}
	check((await f.get_bytes(url)).ok, "followed")
	check_eq(f.sent[1].slice(0, 2), ["https://cdn.example/a?sig=secret", ""], "no credential for the other host")
	f.sent.clear()
	f.answers[url] = {"status": 307, "headers": {"location": "/moved/a.zip"}}
	await f.get_bytes(url)
	check_eq(f.sent[1].slice(0, 2), ["https://reg.example/moved/a.zip", "Bearer abc"], "same host keeps it")
	f.sent.clear()
	f.answers[url] = {"status": 302, "headers": {"location": "//cdn.example/a"}}
	check(not (await f.get_bytes(url)).ok and f.sent.size() == 1, "address without https:// refused")


func test_credential_errors() -> void:
	var f := CaptureFetcher.new({"reg.example": "abc"})
	f.answers[BASE + "/index.json"] = {"status": 403}
	f.answers["https://open.example/index.json"] = {"status": 401}
	var wrong: Dictionary = await f.get_json(BASE + "/index.json")
	check(wrong.error.contains("wrong credentials") and wrong.error.contains("reg.example") and not wrong.error.contains("abc"), wrong.error)
	var none: Dictionary = await f.get_json("https://open.example/index.json")
	check(none.error.contains("it needs credentials") and none.error.contains(Credentials.ENV), none.error)


func test_versions_and_url() -> void:
	var f := FakeFetcher.new()
	f.routes[BASE + "/index.json"] = _index({"1.10.0": {"file": "b.zip", "sha256": SHA}, "1.2.0": {"file": "old/a.zip", "sha256": SHA}, "2.0.0-rc.1": {"file": "c.zip", "sha256": SHA}})
	var s := Sources.new(f)
	var res: Dictionary = await s.list_versions("hud", SPEC)
	check_eq(res.versions.map(func(v): return v.tag), ["1.2.0", "1.10.0", "2.0.0-rc.1"], "ascending")
	var dl: Dictionary = await s.download_url("hud", SPEC, "1.2.0")
	check_eq([dl.url, dl.sha256], [BASE + "/old/a.zip", SHA], "url and sha256")
	check_eq(f.calls.size(), 1, "index read once")
	check(not (await s.download_url("hud", SPEC, "9.0.0")).ok, "unknown version")
	var other: Dictionary = await s.list_versions("menu", SPEC)
	check(not other.ok and other.error.contains("hud"), "names the addon of the index: " + other.error)


func test_bad_index() -> void:
	for data in [null, [], {}, {"format": 1, "name": "hud"}, {"format": 2, "name": "hud", "versions": {}},
			{"format": 1, "name": "hud", "versions": {"new": {"file": "a.zip", "sha256": SHA}}},
			{"format": 1, "name": "hud", "versions": {"1.0.0": {"file": "a.zip"}}},
			{"format": 1, "name": "hud", "versions": {"1.0.0": {"file": "a.zip", "sha256": "abc"}}}]:
		check(SourceRegistry.index_error(data) != "", "refused: %s" % var_to_str(data).left(90))
	for file in ["https://evil.example/a.zip", "../a.zip", "a/../../b.zip", "/a.zip", "a b.zip", "a.zip?x", "", "//evil.example/a", "a\\b.zip"]:
		check(not SourceRegistry.valid_file(file), "file refused: '%s'" % file)


func test_index_writer() -> void:
	var dir := "res://tests/tmp/registry_index/hud"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
	for old in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(dir.path_join(old)))
	check(not IndexWriter.write(dir).ok, "empty folder")
	check(not IndexWriter.write("some/relative").ok, "relative folder")
	_zip(dir + "/hud-1.10.0.zip", "1.10.0", "a")
	_zip(dir + "/hud-1.9.0.zip", "1.9.0", "b")
	var r := IndexWriter.write(dir)
	check(r.ok, "written: " + str(r.error))
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(dir + "/index.json"))
	check_eq(SourceRegistry.index_error(data), "", "valid")
	check_eq(data.versions.keys(), ["1.9.0", "1.10.0"], "sorted by version")
	check_eq(data.versions["1.9.0"].sha256, FileAccess.get_sha256(dir + "/hud-1.9.0.zip"), "sha256")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(dir + "/hud-1.9.0.zip"))
	_zip(dir + "/hud-2.0.0.zip", "2.0.0", "c")
	check(IndexWriter.write(dir).ok, "second run")
	data = JSON.parse_string(FileAccess.get_file_as_string(dir + "/index.json"))
	check_eq(data.versions.keys(), ["1.9.0", "1.10.0", "2.0.0"], "versions whose file is not here stay")
	_zip(dir + "/hud-2.0.0.zip", "2.0.0", "changed")
	var changed := IndexWriter.write(dir)
	check(not changed.ok and changed.error.contains("Publish a new version"), "a published version cannot change: " + changed.error)
	check(not IndexWriter.write(dir, "menu").ok, "another addon's folder")


func _zip(path: String, version: String, body: String) -> void:
	ZipBuilder.build(path, {"addons/hud/plugin.cfg": "[plugin]\nname=\"hud\"\nversion=\"%s\"\nscript=\"p.gd\"\n" % version, "addons/hud/p.gd": "# " + body})
