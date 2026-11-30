extends "res://addons/addonkit/core/fetcher.gd"
## Real fetcher backed by HTTPRequest. Only https:// urls are fetched.
## The GitHub token is attached only by get_json, and only when the url
## literally starts with https://api.github.com/ (a plain prefix check, no url
## parsing, so tricks such as "?@host" or "user@host" can never redirect it).
## get_bytes never sends the token: downloads (codeload, release assets) do not
## need it, and HTTPRequest replays headers across redirects.

const API_PREFIX := "https://api.github.com/"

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
		return "%s returned %d: GitHub rate limit hit or access denied. Set the GITHUB_TOKEN environment variable or the addonkit/github_token editor setting to raise the limit." % [url, status]
	return "%s returned %d" % [url, status]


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
		out.error = "%s failed (HTTPRequest result %d)" % [url, result]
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
	var r: Dictionary = await _request(url, _json_headers(url, _token), 60)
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
	var r: Dictionary = await _request(url, _bytes_headers(url), 60)
	return {"ok": r.ok, "status": r.status, "bytes": r.body, "error": r.error}
