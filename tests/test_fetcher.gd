extends "res://tests/suite.gd"

const Fetcher = preload("res://addons/addonkit/core/fetcher.gd")
const HttpFetcher = preload("res://addons/addonkit/core/http_fetcher.gd")
const FakeFetcher = preload("res://tests/fake_fetcher.gd")

const API := "https://api.github.com/repos/o/r/releases"
const CODELOAD := "https://codeload.github.com/o/r/zip/refs/tags/v1.0.0"

const ZIPBALL := "https://api.github.com/repos/o/r/zipball/refs/tags/v1.0.0"
const API_ASSET := "https://api.github.com/repos/o/r/releases/assets/7"
const SIGNED := "https://codeload.github.com/o/r/legacy.zip/refs/tags/v1.0.0?token=secret"

## Urls that must never carry the token: every one either is not https or does
## not literally start with https://api.github.com/.
const NO_TOKEN_URLS := [
	"http://api.github.com?@127.0.0.1:8765/x",
	"https://api.github.com?@127.0.0.1:8765/x",
	"http://api.github.com#@127.0.0.1:8765/x",
	"https://api.github.com#@127.0.0.1:8765/x",
	"http://api.github.com/repos/o/r/tags",
	"https://user@api.github.com/repos/o/r/tags",
	"https://api.github.com@127.0.0.1:8765/repos/o/r",
	"https://api.github.com:443@127.0.0.1/repos/o/r",
	"https://api.github.com.evil.example/repos/o/r",
	"HTTPS://API.GITHUB.COM/repos/o/r/tags",
	"https://API.github.com/repos/o/r/tags",
	"HTTPS://api.github.com/repos/o/r/tags",
	"https://codeload.github.com/o/r/zip/refs/tags/v1.0.0",
]


## Records the headers each request would send instead of touching the network.
class CaptureFetcher:
	extends "res://addons/addonkit/core/http_fetcher.gd"
	var sent: Array = []
	var answers: Dictionary = {} # url -> {status, headers}

	func _init(token: String) -> void:
		super._init(null, token)

	func _request(url: String, headers: PackedStringArray, timeout: float, max_redirects: int = MAX_REDIRECTS) -> Dictionary:
		sent.append({"url": url, "headers": headers, "timeout": timeout, "max_redirects": max_redirects})
		if answers.has(url):
			var a: Dictionary = answers[url]
			var good: bool = a.status < 300
			return {"ok": good, "status": a.status, "headers": a.get("headers", {}), "body": "body".to_utf8_buffer(), "error": "" if good else _error_for(a.status, url)}
		return {"ok": true, "status": 200, "headers": {}, "body": "{}".to_utf8_buffer(), "error": ""}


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
	check(j.error.contains("Set the addonkit/github_token editor setting (Editor Settings) or the GITHUB_TOKEN environment variable to raise the limit, then re-run. Create one at https://github.com/settings/tokens/new?description=addonkit&scopes= (no scopes needed)."), "rate limit hint: " + j.error)


func test_http_headers() -> void:
	var with_api := HttpFetcher._json_headers(API, "tok")
	check(with_api.has("Authorization: Bearer tok"), "api gets auth")
	check(with_api.has("User-Agent: addonkit"), "api user agent")
	check(with_api.has("Accept: application/vnd.github+json"), "api accept")
	var other := HttpFetcher._json_headers(CODELOAD, "tok")
	check(not _has_prefix(other, "Authorization"), "codeload gets no auth")
	check(other.has("User-Agent: addonkit"), "codeload user agent")
	check(not _has_prefix(other, "Accept"), "codeload no github accept")
	var no_token := HttpFetcher._json_headers(API, "")
	check(not _has_prefix(no_token, "Authorization"), "no token no auth")
	for u in NO_TOKEN_URLS:
		check(not _has_prefix(HttpFetcher._json_headers(u, "tok"), "Authorization"), "no token for " + u)


func test_get_json_sends_token_only_to_api_prefix() -> void:
	var f := CaptureFetcher.new("tok")
	var ok: Dictionary = await f.get_json(API)
	check(ok.ok, "api json ok " + str(ok.error))
	check_eq(f.sent.size(), 1, "api request sent")
	check((f.sent[0].headers as PackedStringArray).has("Authorization: Bearer tok"), "api request carries token")
	for u in NO_TOKEN_URLS:
		f.sent.clear()
		await f.get_json(u)
		for s in f.sent:
			check(not _has_prefix(s.headers, "Authorization"), "get_json sends no token to " + u)


func test_get_bytes_sends_token_only_to_api_prefix() -> void:
	var f := CaptureFetcher.new("tok")
	for u in [CODELOAD] + NO_TOKEN_URLS:
		f.sent.clear()
		await f.get_bytes(u)
		for s in f.sent:
			check(not _has_prefix(s.headers, "Authorization"), "get_bytes sends no token to " + u)
	f.sent.clear()
	var r: Dictionary = await f.get_bytes(ZIPBALL)
	check(r.ok, "api bytes request goes out")
	check_eq(f.sent.size(), 1, "one bytes request")
	check(f.sent[0].headers.has("Authorization: Bearer tok"), "api download carries token")
	check_eq(f.sent[0].max_redirects, 0, "HTTPRequest must not follow redirects with the token")
	check(f.sent[0].headers.has("Accept: application/vnd.github+json"), "zipball accept")
	f.sent.clear()
	await f.get_bytes(API_ASSET)
	check(f.sent[0].headers.has("Accept: application/octet-stream"), "asset accept")


func test_get_bytes_drops_token_on_redirect() -> void:
	var f := CaptureFetcher.new("tok")
	f.answers[ZIPBALL] = {"status": 302, "headers": {"location": SIGNED}}
	var r: Dictionary = await f.get_bytes(ZIPBALL)
	check(r.ok, "redirect followed: " + str(r.error))
	check_eq(f.sent.map(func(s): return s.url), [ZIPBALL, SIGNED], "both hops")
	check(not _has_prefix(f.sent[1].headers, "Authorization"), "signed url gets no token")
	# A renamed repo redirects inside the API: that hop still needs the token.
	f.sent.clear()
	f.answers["https://api.github.com/repositories/1/zipball/v1"] = {"status": 302, "headers": {"location": SIGNED}}
	f.answers[ZIPBALL] = {"status": 301, "headers": {"location": "https://api.github.com/repositories/1/zipball/v1"}}
	r = await f.get_bytes(ZIPBALL)
	check(r.ok and f.sent.size() == 3, "renamed repo followed")
	check(_has_prefix(f.sent[1].headers, "Authorization"), "api hop keeps token")
	check(not _has_prefix(f.sent[2].headers, "Authorization"), "last hop drops it")


func test_get_bytes_bad_redirects() -> void:
	var f := CaptureFetcher.new("tok")
	for loc in ["http://evil.example/x", "", "//evil.example/x", "relative"]:
		f.sent.clear()
		f.answers[ZIPBALL] = {"status": 302, "headers": {"location": loc}}
		var r: Dictionary = await f.get_bytes(ZIPBALL)
		check(not r.ok and r.error.contains(ZIPBALL), "refused: '%s'" % loc)
		check_eq(f.sent.size(), 1, "nothing sent to '%s'" % loc)
	f.sent.clear()
	f.answers[ZIPBALL] = {"status": 302, "headers": {"location": ZIPBALL}}
	var loop: Dictionary = await f.get_bytes(ZIPBALL)
	check(not loop.ok and loop.error != "", "a redirect loop ends in an error")
	check_eq(f.sent.size(), HttpFetcher.MAX_REDIRECTS + 1, "loop is bounded")
	f.answers[ZIPBALL] = {"status": 302, "headers": {"location": SIGNED}}
	f.answers[SIGNED] = {"status": 500}
	var failed: Dictionary = await f.get_bytes(ZIPBALL)
	check(not failed.ok and failed.error.contains(ZIPBALL), "names the original url: " + str(failed.error))
	check(not failed.error.contains("secret"), "the signed url is not shown")


func test_non_https_rejected() -> void:
	var f := CaptureFetcher.new("tok")
	for u in ["http://api.github.com/repos/o/r/tags", "http://codeload.github.com/o/r/zip/refs/tags/v1", "ftp://x/y", "api.github.com/repos", "HTTPS://api.github.com/repos/o/r/tags"]:
		f.sent.clear()
		var j: Dictionary = await f.get_json(u)
		check(not j.ok and j.error.contains(u) and j.error.contains("https://"), "get_json rejects %s: %s" % [u, j.error])
		var b: Dictionary = await f.get_bytes(u)
		check(not b.ok and b.error.contains(u) and b.error.contains("https://"), "get_bytes rejects %s: %s" % [u, b.error])
		check_eq(f.sent.size(), 0, "nothing sent for " + u)


func _has_prefix(headers: PackedStringArray, prefix: String) -> bool:
	for h in headers:
		if h.begins_with(prefix):
			return true
	return false


func test_rate_limit_message() -> void:
	for status in [403, 429]:
		var msg := HttpFetcher._error_for(status, API)
		check(msg.contains("GITHUB_TOKEN"), "%d mentions env" % status)
		check(msg.contains("Set the addonkit/github_token editor setting (Editor Settings) or the GITHUB_TOKEN environment variable to raise the limit, then re-run. Create one at https://github.com/settings/tokens/new?description=addonkit&scopes= (no scopes needed)."), "%d names the editor setting and the env var" % status)
		check(msg.contains(API), "%d names the url" % status)
		check_eq(HttpFetcher._error_for(status, CODELOAD), "%s returned %d" % [CODELOAD, status], "%d elsewhere is plain" % status)
		check(msg.to_lower().contains("rate limit"), "%d mentions rate limit" % status)
	check_eq(HttpFetcher._error_for(404, "https://u/x"), "https://u/x returned 404", "404 text")
	var nf := HttpFetcher._error_for(404, API)
	check(nf.contains("private") and nf.contains("GITHUB_TOKEN"), "api 404 explains private repos: " + nf)
	check(HttpFetcher._error_for(500, "https://h/x").contains("500"), "other status in message")


func test_timeouts() -> void:
	var f := CaptureFetcher.new("")
	await f.get_json(API)
	check_eq(f.sent[0].timeout, 60.0, "get_json keeps a 60 s timeout")
	f.sent.clear()
	await f.get_bytes(CODELOAD)
	check(f.sent[0].timeout == 0.0 or f.sent[0].timeout >= 600.0, "get_bytes has no short timeout (got %s)" % f.sent[0].timeout)


func test_result_messages() -> void:
	var t := HttpFetcher._result_error(HTTPRequest.RESULT_TIMEOUT, CODELOAD, 600)
	check(t.contains(CODELOAD) and t.contains("timed out") and t.contains("600"), "timeout: " + t)
	var c := HttpFetcher._result_error(HTTPRequest.RESULT_CANT_CONNECT, CODELOAD, 600)
	check(c.contains(CODELOAD) and c.contains("cannot connect"), "cannot connect: " + c)
	var h := HttpFetcher._result_error(HTTPRequest.RESULT_CANT_RESOLVE, CODELOAD, 600)
	check(h.contains(CODELOAD) and h.contains("cannot resolve host") and h.contains("codeload.github.com"), "cannot resolve: " + h)
	var s := HttpFetcher._result_error(HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR, CODELOAD, 600)
	check(s.contains(CODELOAD) and s.contains("TLS"), "tls: " + s)
	var o := HttpFetcher._result_error(HTTPRequest.RESULT_NO_RESPONSE, CODELOAD, 600)
	check(o.contains(CODELOAD) and not o.contains("result"), "no response readable: " + o)
