extends "res://addons/addonkit/core/fetcher.gd"
## Real fetcher backed by HTTPRequest. The GitHub token is only ever sent to
## api.github.com: HTTPRequest replays headers across redirects, so sending it
## elsewhere (codeload, release assets, S3) would leak it.

const API_HOST := "api.github.com"

var _parent: Node
var _token: String


func _init(parent: Node, token: String = "") -> void:
	_parent = parent
	_token = token


static func _host_of(url: String) -> String:
	var rest := url.get_slice("://", 1) if url.contains("://") else url
	var authority := rest.get_slice("/", 0).get_slice("?", 0).get_slice("#", 0)
	if authority.contains("@"):
		authority = authority.get_slice("@", 1)
	return authority.get_slice(":", 0).to_lower()


static func _headers_for(url: String, token: String) -> PackedStringArray:
	var headers := PackedStringArray(["User-Agent: addonkit"])
	if _host_of(url) == API_HOST:
		headers.append("Accept: application/vnd.github+json")
		if token != "":
			headers.append("Authorization: Bearer " + token)
	return headers


static func _error_for(status: int, host: String, url: String = "") -> String:
	var subject := url if url != "" else host
	if status == 403 or status == 429:
		return "%s returned %d: GitHub rate limit hit or access denied. Set the GITHUB_TOKEN environment variable or the addonkit/github_token editor setting to raise the limit." % [subject, status]
	return "%s returned %d" % [subject, status]


func _request(url: String) -> Dictionary:
	var out := {"ok": false, "status": 0, "headers": {}, "body": PackedByteArray(), "error": ""}
	var req := HTTPRequest.new()
	req.max_redirects = 8
	req.timeout = 60
	_parent.add_child(req)
	var err := req.request(url, _headers_for(url, _token))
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
	var headers := {}
	for h in res[2]:
		var s: String = h
		var i := s.find(":")
		if i > 0:
			headers[s.substr(0, i).strip_edges().to_lower()] = s.substr(i + 1).strip_edges()
	out.status = status
	out.headers = headers
	out.body = res[3]
	if status < 200 or status >= 300:
		out.error = _error_for(status, _host_of(url), url)
		return out
	out.ok = true
	return out


func get_json(url: String) -> Dictionary:
	var r: Dictionary = await _request(url)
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
	var r: Dictionary = await _request(url)
	return {"ok": r.ok, "status": r.status, "bytes": r.body, "error": r.error}
