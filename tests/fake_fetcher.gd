extends "res://addons/addonkit/core/fetcher.gd"
## Offline fetcher for tests. routes: url -> {status, data} (json) or {status, bytes}.
## Unknown urls are 404. calls records every requested url in order;
## byte_calls only the get_bytes ones (downloads).

const HttpFetcher = preload("res://addons/addonkit/core/http_fetcher.gd")

var routes: Dictionary = {}
var calls: Array[String] = []
var byte_calls: Array[String] = []
var token: bool = false


func has_token() -> bool:
	return token


func _lookup(url: String) -> Dictionary:
	calls.append(url)
	var route: Dictionary = routes.get(url, {"status": 404})
	var status: int = route.get("status", 200)
	var ok := status >= 200 and status < 300
	var error := ""
	if not ok:
		error = HttpFetcher._error_for(status, url)
	return {"route": route, "status": status, "ok": ok, "error": error}


func get_json(url: String) -> Dictionary:
	var r := _lookup(url)
	return {"ok": r.ok, "status": r.status, "data": r.route.get("data") if r.ok else null, "headers": {}, "error": r.error}


func get_bytes(url: String) -> Dictionary:
	byte_calls.append(url)
	var r := _lookup(url)
	var bytes: PackedByteArray = r.route.get("bytes", PackedByteArray()) if r.ok else PackedByteArray()
	return {"ok": r.ok, "status": r.status, "bytes": bytes, "error": r.error}
