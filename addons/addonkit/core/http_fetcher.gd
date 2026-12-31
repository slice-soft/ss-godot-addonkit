extends "res://addons/addonkit/core/fetcher.gd"
## Real fetcher backed by HTTPRequest. Only https:// urls are fetched.
## The GitHub token is attached only when the url literally starts with
## https://api.github.com/ (a plain prefix check, no url parsing, so tricks such
## as "?@host" or "user@host" can never redirect it). Public downloads (codeload,
## browser urls) never carry it. Each registry credential is only sent to its own
## host. A private repo is downloaded through the API,
## which answers with a redirect to a signed url on another host. HTTPRequest
## replays headers across redirects, so a request with a credential follows them
## here: every hop gets the credential of its own address, or none.

const Credentials = preload("res://addons/addonkit/core/credentials.gd")

const API_PREFIX := "https://api.github.com/"
## API calls are small; downloads can be large archives on slow links.
const JSON_TIMEOUT := 60.0
const BYTES_TIMEOUT := 600.0
const MAX_REDIRECTS := 8
const REDIRECTS := [301, 302, 303, 307, 308]

var _parent: Node
var _token: String
var _registry_tokens: Dictionary # host -> credential (core/credentials.gd)


func _init(parent: Node, token: String = "", registry_tokens: Dictionary = {}) -> void:
	_parent = parent
	_token = token
	_registry_tokens = registry_tokens


func has_token() -> bool:
	return _token != ""


static func _is_api(url: String) -> bool:
	return url.begins_with(API_PREFIX)


static func _json_headers(url: String, token: String) -> PackedStringArray:
	var headers := PackedStringArray(["User-Agent: addonkit"])
	if _is_api(url):
		headers.append("Accept: application/vnd.github+json")
		if token != "":
			headers.append("Authorization: Bearer " + token)
	return headers


## A release asset is only served as a file when asked for octet-stream; the
## zipball endpoint rejects that type (415) and wants the usual API one.
static func _bytes_headers(url: String, token: String) -> PackedStringArray:
	var headers := PackedStringArray(["User-Agent: addonkit"])
	if _is_api(url):
		headers.append("Accept: application/octet-stream" if url.contains("/releases/assets/") else "Accept: application/vnd.github+json")
		if token != "":
			headers.append("Authorization: Bearer " + token)
	return headers


static func _https_error(url: String) -> String:
	if url.begins_with("https://"):
		return ""
	return "%s: only https:// urls are allowed" % url


static func _error_for(status: int, url: String) -> String:
	if _is_api(url) and (status == 403 or status == 429):
		return "%s returned %d: GitHub API rate limit hit (or access denied). Set the addonkit/github_token editor setting (Editor Settings) or the GITHUB_TOKEN environment variable to raise the limit, then re-run. Create one at https://github.com/settings/tokens/new?description=addonkit&scopes= (no scopes needed). A private repository needs a token that can read it." % [url, status]
	if _is_api(url) and status == 404:
		return "%s returned 404: not found. If the repository is private, set a GitHub token that can read it (fine-grained with Contents: read, or classic with the repo scope) in the addonkit/github_token editor setting or the GITHUB_TOKEN environment variable." % url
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


## With max_redirects 0 a redirect comes back as it is (ok false, its status and
## headers), for the caller to follow.
func _request(url: String, headers: PackedStringArray, timeout: float, max_redirects: int = MAX_REDIRECTS) -> Dictionary:
	var out := {"ok": false, "status": 0, "headers": {}, "body": PackedByteArray(), "error": ""}
	var req := HTTPRequest.new()
	req.max_redirects = max_redirects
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
	var unfollowed := max_redirects == 0 and result == HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED
	if result != HTTPRequest.RESULT_SUCCESS and not unfollowed:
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


## Requests url, sending each hop only the credential of its own address.
## make_headers: _json_headers or _bytes_headers.
func _follow(url: String, make_headers: Callable, timeout: float) -> Dictionary:
	var at := url
	var r: Dictionary
	for hop in MAX_REDIRECTS + 1:
		var headers: PackedStringArray = make_headers.call(at, _token)
		var credential := ""
		if not _is_api(at):
			credential = str(_registry_tokens.get(Credentials.host_of(at), ""))
			if credential != "":
				headers.append(Credentials.header(credential))
		if credential == "" and (_token == "" or not _is_api(at)):
			r = await _request(at, headers, timeout)
			break
		r = await _request(at, headers, timeout, 0)
		if r.ok or not (r.status in REDIRECTS):
			break
		var next := str(r.headers.get("location", ""))
		if next.begins_with("/") and not next.begins_with("//"):
			next = "https://" + at.trim_prefix("https://").get_slice("/", 0) + next
		if not next.begins_with("https://"):
			r.error = "%s redirected to an address that is not https://" % url
			return r
		at = next
	if at != url and r.error != "":
		# A signed url gives access to the file: name the original one instead.
		r.error = r.error.replace(at, url)
	if r.status in [401, 403] and not _is_api(url):
		var host := Credentials.host_of(url)
		r.error += ": %s for %s. Set them with the Registries button of the dock or the %s environment variable." % [
			"wrong credentials, or without permission," if _registry_tokens.has(host) else "it needs credentials", host, Credentials.ENV]
	return r


func get_json(url: String) -> Dictionary:
	var bad := _https_error(url)
	if bad != "":
		return {"ok": false, "status": 0, "data": null, "headers": {}, "error": bad}
	var r: Dictionary = await _follow(url, _json_headers, JSON_TIMEOUT)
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
	var r: Dictionary = await _follow(url, _bytes_headers, BYTES_TIMEOUT)
	return {"ok": r.ok, "status": r.status, "bytes": r.body if r.ok else PackedByteArray(), "error": r.error}
