extends RefCounted
## GitHub source: turns a manifest spec into available versions (from repo tags,
## including monorepo per-component prefixes) and a download URL for a tag.

const Semver = preload("res://addons/addonkit/core/semver.gd")
const ConfigIO = preload("res://addons/addonkit/core/config_io.gd")

const API := "https://api.github.com/repos/"
const PAGE_SIZE := 100

var _fetcher
var _tag_cache: Dictionary = {} # "<owner>/<repo>" -> Array of tag names
var _private_cache: Dictionary = {} # "<owner>/<repo>" -> bool


func _init(fetcher) -> void:
	_fetcher = fetcher


## Returns {ok, versions: Array[{version, tag}], error}; ascending, de-duplicated.
func list_versions(name: String, spec: Dictionary) -> Dictionary:
	var src := ConfigIO.parse_source(str(spec.get("source", "")))
	if not src.ok or src.kind != "github":
		return _fail_versions("%s: invalid source '%s' (expected github:<owner>/<repo>)" % [name, spec.get("source", "")])
	var key := "%s/%s" % [src.owner, src.repo]
	if not _tag_cache.has(key):
		var listed := await _fetch_tags(src.owner, src.repo)
		if not listed.ok:
			return _fail_versions("%s: %s" % [name, listed.error])
		_tag_cache[key] = listed.tags
	var tags: Array = _tag_cache[key]
	var explicit: String = str(spec.get("tag_prefix", ""))
	var prefixes: Array = [explicit] if explicit != "" else [name + "-v", "v", ""]
	for prefix in prefixes:
		var versions := _match(tags, prefix)
		if not versions.is_empty():
			return {"ok": true, "versions": versions, "error": ""}
	return {"ok": true, "versions": [], "error": ""}


## Returns {ok, url, error}. Prefers a matching .zip release asset, else the
## tag's source archive. A private repo gets GitHub API urls, the only ones that
## accept a token; they hold no credentials, so they are safe in the lockfile.
func download_url(name: String, spec: Dictionary, tag: String) -> Dictionary:
	var src := ConfigIO.parse_source(str(spec.get("source", "")))
	if not src.ok or src.kind != "github":
		return {"ok": false, "url": "", "error": "%s: invalid source '%s' (expected github:<owner>/<repo>)" % [name, spec.get("source", "")]}
	var priv := await _is_private(src.owner, src.repo)
	if not priv.ok:
		return {"ok": false, "url": "", "error": "%s: %s" % [name, priv.error]}
	var archive := "https://codeload.github.com/%s/%s/zip/refs/tags/%s" % [src.owner, src.repo, tag]
	if priv.private:
		archive = "%s%s/%s/zipball/refs/tags/%s" % [API, src.owner, src.repo, tag]
	var res: Dictionary = await _fetcher.get_json("%s%s/%s/releases/tags/%s" % [API, src.owner, src.repo, tag.uri_encode()])
	if not res.ok:
		if res.status == 404:
			return {"ok": true, "url": archive, "error": ""}
		return {"ok": false, "url": "", "error": "%s: %s" % [name, res.error]}
	var pattern: String = str(spec.get("asset", ""))
	if pattern == "":
		pattern = name + "*.zip"
	var assets = res.data.get("assets", []) if res.data is Dictionary else []
	if assets is Array:
		for a in assets:
			if not (a is Dictionary):
				continue
			var aname: String = str(a.get("name", ""))
			var burl: String = str(a.get("url" if priv.private else "browser_download_url", ""))
			if aname.ends_with(".zip") and burl != "" and aname.match(pattern):
				return {"ok": true, "url": burl, "error": ""}
	return {"ok": true, "url": archive, "error": ""}


## Returns {ok, private, error}. Without a token only public repos can be read,
## so nothing is asked and the small anonymous rate limit is not spent.
func _is_private(owner: String, repo: String) -> Dictionary:
	if not _fetcher.has_token():
		return {"ok": true, "private": false, "error": ""}
	var key := "%s/%s" % [owner, repo]
	if not _private_cache.has(key):
		var res: Dictionary = await _fetcher.get_json("%s%s" % [API, key])
		if not res.ok:
			return {"ok": false, "private": false, "error": res.error}
		_private_cache[key] = res.data is Dictionary and res.data.get("private", false) == true
	return {"ok": true, "private": _private_cache[key], "error": ""}


func _fail_versions(error: String) -> Dictionary:
	return {"ok": false, "versions": [], "error": error}


func _fetch_tags(owner: String, repo: String) -> Dictionary:
	var names: Array = []
	var page := 1
	while true:
		var res: Dictionary = await _fetcher.get_json("%s%s/%s/tags?per_page=%d&page=%d" % [API, owner, repo, PAGE_SIZE, page])
		if not res.ok:
			return {"ok": false, "tags": [], "error": res.error}
		var data = res.data
		if not (data is Array):
			return {"ok": false, "tags": [], "error": "unexpected tags response from github.com/%s/%s" % [owner, repo]}
		for t in data:
			if t is Dictionary and t.has("name"):
				names.append(str(t.name))
		if data.size() < PAGE_SIZE:
			break
		page += 1
	return {"ok": true, "tags": names, "error": ""}


func _match(tags: Array, prefix: String) -> Array:
	var by_version: Dictionary = {} # canonical string -> entry
	for tag in tags:
		if not tag.begins_with(prefix):
			continue
		var rest: String = tag.substr(prefix.length())
		if rest.begins_with("v"):
			continue
		var v := Semver.parse(rest)
		if not v.ok:
			continue
		var k := Semver.to_str(v)
		if not by_version.has(k):
			by_version[k] = {"version": v, "tag": tag}
	var out: Array = by_version.values()
	out.sort_custom(func(a, b): return Semver.compare(a.version, b.version) < 0)
	return out
