extends "res://addons/addonkit/core/fetcher.gd"
## Real fetcher backed by HTTPRequest. Only https:// urls are fetched.
## The GitHub token is attached only by get_json, and only when the url
## literally starts with https://api.github.com/ (a plain prefix check, no url
## parsing, so tricks such as "?@host" or "user@host" can never redirect it).
## get_bytes never sends the token: downloads (codeload, release assets) do not
## need it, and HTTPRequest replays headers across redirects.

const API_PREFIX := "https://api.github.com/"
## API calls are small; downloads can be large archives on slow links.
const JSON_TIMEOUT := 60.0
const BYTES_TIMEOUT := 600.0

var _parent: Node
var _token: String


func _init(parent: Node, token: String = "") -> void:
	_parent = parent
	_token = token


static func _is_api(url: String) -> bool:
	return url.begins_with(API_PREFIX)


static func _json_headers(url: String, token: String) -> PackedStringArray:
	var headers := PackedStringArray(["User-Agent: addonkit"])
	if _is_api(url):
		headers.append("Accept: application/vnd.github+json")
		if token != "":
			headers.append("Authorization: Bearer " + token)
	return headers


static func _bytes_headers(_url: String) -> PackedStringArray:
	return PackedStringArray(["User-Agent: addonkit"])


static func _https_error(url: String) -> String:
	if url.begins_with("https://"):
		return ""
	return "%s: only https:// urls are allowed" % url


static func _error_for(status: int, url: String) -> String:
	if _is_api(url) and (status == 403 or status == 429):
		return "%s returned %d: GitHub API rate limit hit (or access denied). Set the addonkit/github_token editor setting (Editor Settings) or the GITHUB_TOKEN environment variable to raise the limit, then re-run. Create one at https://github.com/settings/tokens/new?description=addonkit&scopes= (no scopes needed)." % [url, status]
	return "%s returned %d" % [url, status]


## A readable error for a failed HTTPRequest result. The host is only shown,
## never used for any decision.
static func _result_error(result: int, url: String, timeout: float) -> String:
	var host := url.get_slice("://", 1).get_slice("/", 0)
	match result:
		HTTPRequest.RESULT_TIMEOUT:
			return "%s timed out after %d s; check your connection and re-run." % [url, int(timeout)]
		HTTPRequest.RESULT_CANT_CONNECT:
			return "cannot connect to %s (%s); check your connection or proxy and re-run." % [host, url]
		HTTPRequest.RESULT_CANT_RESOLVE:
			return "cannot resolve host %s (%s); check your connection or DNS and re-run." % [host, url]
		HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR:
			return "TLS handshake with %s failed (%s); check the system clock or a proxy that intercepts https." % [host, url]
		HTTPRequest.RESULT_CONNECTION_ERROR, HTTPRequest.RESULT_NO_RESPONSE:
			return "%s: the connection dropped before a full response arrived; re-run." % url
		HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED:
			return "%s: too many redirects." % url
		HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED:
			return "%s: the response is too large." % url
		HTTPRequest.RESULT_BODY_DECOMPRESS_FAILED, HTTPRequest.RESULT_CHUNKED_BODY_SIZE_MISMATCH:
			return "%s: the response was corrupt; re-run." % url
	return "%s failed (HTTPRequest result %d)" % [url, result]


func _request(url: String, headers: PackedStringArray, timeout: float) -> Dictionary:
	var out := {"ok": false, "status": 0, "headers": {}, "body": PackedByteArray(), "error": ""}
	var req := HTTPRequest.new()
	req.max_redirects = 8
	req.timeout = timeout
	_parent.add_child(req)
	var err := req.request(url, headers)
	if err != OK:
		req.queue_free()
		out.error = "%s request failed to start (error %d)" % [url, err]
		return out
	var res: Array = await req.request_completed
	req.queue_free()
	var result: int = res[0]
	var status: int = res[1]
	if result != HTTPRequest.RESULT_SUCCESS:
		out.error = _result_error(result, url, timeout)
		return out
	var got := {}
	for h in res[2]:
		var s: String = h
		var i := s.find(":")
		if i > 0:
			got[s.substr(0, i).strip_edges().to_lower()] = s.substr(i + 1).strip_edges()
	out.status = status
	out.headers = got
	out.body = res[3]
	if status < 200 or status >= 300:
		out.error = _error_for(status, url)
		return out
	out.ok = true
	return out


func get_json(url: String) -> Dictionary:
	var bad := _https_error(url)
	if bad != "":
		return {"ok": false, "status": 0, "data": null, "headers": {}, "error": bad}
	var r: Dictionary = await _request(url, _json_headers(url, _token), JSON_TIMEOUT)
	var out := {"ok": r.ok, "status": r.status, "data": null, "headers": r.headers, "error": r.error}
	if r.ok:
		var parsed = JSON.parse_string((r.body as PackedByteArray).get_string_from_utf8())
		if parsed == null:
			out.ok = false
			out.error = "invalid JSON from " + url
		else:
			out.data = parsed
	return out


func get_bytes(url: String) -> Dictionary:
	var bad := _https_error(url)
	if bad != "":
		return {"ok": false, "status": 0, "bytes": PackedByteArray(), "error": bad}
	var r: Dictionary = await _request(url, _bytes_headers(url), BYTES_TIMEOUT)
	return {"ok": r.ok, "status": r.status, "bytes": r.body, "error": r.error}
