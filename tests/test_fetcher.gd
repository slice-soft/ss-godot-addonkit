extends "res://tests/suite.gd"

const Fetcher = preload("res://addons/addonkit/core/fetcher.gd")
const HttpFetcher = preload("res://addons/addonkit/core/http_fetcher.gd")
const FakeFetcher = preload("res://tests/fake_fetcher.gd")

const API := "https://api.github.com/repos/o/r/releases"
const CODELOAD := "https://codeload.github.com/o/r/zip/refs/tags/v1.0.0"


func test_base_not_implemented() -> void:
	var f := Fetcher.new()
	var j: Dictionary = await f.get_json("https://x")
	check(not j.ok, "base get_json not ok")
	check_eq(j.error, "not implemented", "base json error")
	var b: Dictionary = await f.get_bytes("https://x")
	check(not b.ok, "base get_bytes not ok")
	check_eq(b.error, "not implemented", "base bytes error")


func test_fake_routes() -> void:
	var f := FakeFetcher.new()
	f.routes[API] = {"status": 200, "data": [{"tag_name": "v1.0.0"}]}
	f.routes[CODELOAD] = {"status": 200, "bytes": PackedByteArray([1, 2, 3])}
	var j: Dictionary = await f.get_json(API)
	check(j.ok, "known json ok")
	check_eq(j.status, 200, "status 200")
	check_eq(j.data[0].tag_name, "v1.0.0", "data returned")
	var b: Dictionary = await f.get_bytes(CODELOAD)
	check(b.ok, "known bytes ok")
	check_eq(b.bytes, PackedByteArray([1, 2, 3]), "bytes returned")
	var missing: Dictionary = await f.get_json("https://nope.example/x")
	check(not missing.ok, "unknown not ok")
	check_eq(missing.status, 404, "unknown is 404")
	check(missing.error.contains("https://nope.example/x"), "error names url")
	var mb: Dictionary = await f.get_bytes("https://nope.example/y")
	check(not mb.ok and mb.status == 404, "unknown bytes 404")
	check_eq(f.calls, ["https://api.github.com/repos/o/r/releases", CODELOAD, "https://nope.example/x", "https://nope.example/y"], "calls recorded in order")


func test_fake_error_status() -> void:
	var f := FakeFetcher.new()
	f.routes[API] = {"status": 403, "data": {}}
	var j: Dictionary = await f.get_json(API)
	check(not j.ok, "403 not ok")
	check_eq(j.status, 403, "status kept")
	check(j.error.contains("GITHUB_TOKEN"), "rate limit hint")


func test_http_headers() -> void:
	var with_api := HttpFetcher._headers_for(API, "tok")
	check(with_api.has("Authorization: Bearer tok"), "api gets auth")
	check(with_api.has("User-Agent: addonkit"), "api user agent")
	check(with_api.has("Accept: application/vnd.github+json"), "api accept")
	var other := HttpFetcher._headers_for(CODELOAD, "tok")
	check(not _has_prefix(other, "Authorization"), "codeload gets no auth")
	check(other.has("User-Agent: addonkit"), "codeload user agent")
	check(not _has_prefix(other, "Accept"), "codeload no github accept")
	var lookalike := HttpFetcher._headers_for("https://api.github.com.evil.example/x", "tok")
	check(not _has_prefix(lookalike, "Authorization"), "lookalike host gets no auth")
	var no_token := HttpFetcher._headers_for(API, "")
	check(not _has_prefix(no_token, "Authorization"), "no token no auth")


func _has_prefix(headers: PackedStringArray, prefix: String) -> bool:
	for h in headers:
		if h.begins_with(prefix):
			return true
	return false


func test_rate_limit_message() -> void:
	for status in [403, 429]:
		var msg := HttpFetcher._error_for(status, "api.github.com")
		check(msg.contains("GITHUB_TOKEN"), "%d mentions env" % status)
		check(msg.contains("addonkit/github_token"), "%d mentions setting" % status)
		check(msg.to_lower().contains("rate limit"), "%d mentions rate limit" % status)
	check_eq(HttpFetcher._error_for(404, "api.github.com", "https://u/x"), "https://u/x returned 404", "404 text")
	check(HttpFetcher._error_for(500, "h").contains("500"), "other status in message")
