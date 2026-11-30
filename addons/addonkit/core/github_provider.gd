extends RefCounted
## Resolver provider backed by a GitHub source. Downloads each archive at most
## once: bytes are cached on disk at <cache_root>/<sha256(url)>.zip (keyed by
## url, so tags from different repos never collide) and in memory for the life
## of this provider (one command).

const ConfigIO = preload("res://addons/addonkit/core/config_io.gd")
const Archive = preload("res://addons/addonkit/core/archive.gd")
const Installer = preload("res://addons/addonkit/core/installer.gd")
const Semver = preload("res://addons/addonkit/core/semver.gd")

var _source
var _fetcher
var _cache_root: String
var _urls: Dictionary = {} # name\nsource\nasset\ntag -> {ok, url, error}
var _bytes: Dictionary = {} # url -> PackedByteArray (downloaded or read this command)
var _from_disk: Dictionary = {} # url -> true when _bytes[url] came from the disk cache
var _tag_versions: Dictionary = {} # name\ntag -> version string, for messages


func _init(source, fetcher, cache_root: String = "user://addonkit/cache") -> void:
	_source = source
	_fetcher = fetcher
	_cache_root = cache_root


func versions(name: String, spec: Dictionary) -> Dictionary:
	var res: Dictionary = await _source.list_versions(name, spec)
	if res.get("ok", false):
		for v in res.versions:
			_tag_versions[name + "\n" + str(v.tag)] = Semver.to_str(v.version)
	return res


## Returns {ok, deps: {name: spec}, error} read from the addon's plugin.cfg at tag.
func deps_of(name: String, spec: Dictionary, tag: String) -> Dictionary:
	var u: Dictionary = await url_for(name, spec, tag)
	if not u.ok:
		return {"ok": false, "deps": {}, "error": u.error}
	var b: Dictionary = await bytes_for(u.url)
	if not b.ok:
		return {"ok": false, "deps": {}, "error": "%s: download failed: %s" % [name, b.error]}
	var loc := Archive.locate(b.path, name, str(spec.get("path", "")))
	if not loc.ok:
		return {"ok": false, "deps": {}, "error": loc.error}
	var parsed := ConfigIO.read_deps_from_text(loc.plugin_cfg_text)
	if not parsed.ok:
		return {"ok": false, "deps": {}, "error": "%s %s: plugin.cfg: %s. Fix the addon's [dependencies] section upstream." % [name, tag, parsed.error]}
	for dep in parsed.deps:
		if not Installer.valid_name(dep):
			return {"ok": false, "deps": {}, "error": "%s@%s: its plugin.cfg declares dependency \"%s\", which is not a valid addon name. Fix the addon's [dependencies] section upstream, or pin %s to another version." % [
				name, _tag_versions.get(name + "\n" + tag, tag), dep, name]}
	return {"ok": true, "deps": parsed.deps, "error": ""}


## Returns {ok, url, error}; memoized per name/source/asset/tag.
func url_for(name: String, spec: Dictionary, tag: String) -> Dictionary:
	var key := "%s\n%s\n%s\n%s" % [name, str(spec.get("source", "")), str(spec.get("asset", "")), tag]
	if not _urls.has(key):
		_urls[key] = await _source.download_url(name, spec, tag)
	return _urls[key]


func cache_path(url: String) -> String:
	return _cache_root.path_join(url.sha256_text() + ".zip")


## Returns {ok, status, bytes, path, error}. `path` is the cached zip on disk.
## A disk-cache hit whose sha256 differs from `expected_sha` (when given), or
## that does not open as a zip (truncated or corrupt), is evicted and
## downloaded again, so a bad cache can never fail a command on its own. A
## fresh download is returned as is (a bad one fails later with the normal
## error). Never downloads the same url twice for one provider.
func bytes_for(url: String, expected_sha: String = "") -> Dictionary:
	var path := cache_path(url)
	if _bytes.has(url):
		if not _from_disk.has(url) or _matches(_bytes[url], expected_sha):
			return _ok(_bytes[url], path)
	elif FileAccess.file_exists(path):
		var cached := FileAccess.get_file_as_bytes(path)
		if _matches(cached, expected_sha) and Archive.opens(path):
			_bytes[url] = cached
			_from_disk[url] = true
			return _ok(cached, path)
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	var res: Dictionary = await _fetcher.get_bytes(url)
	if not res.ok:
		return {"ok": false, "status": res.get("status", 0), "bytes": PackedByteArray(), "path": "", "error": res.error}
	var bytes: PackedByteArray = res.bytes
	if DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_cache_root)) != OK:
		return {"ok": false, "status": 0, "bytes": PackedByteArray(), "path": "", "error": "cannot create cache folder %s" % _cache_root}
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return {"ok": false, "status": 0, "bytes": PackedByteArray(), "path": "", "error": "cannot write cache file %s" % path}
	f.store_buffer(bytes)
	var err := f.get_error()
	f.close()
	if err != OK:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
		return {"ok": false, "status": 0, "bytes": PackedByteArray(), "path": "", "error": "cannot write cache file %s" % path}
	_bytes[url] = bytes
	_from_disk.erase(url)
	return _ok(bytes, path)


static func _matches(bytes: PackedByteArray, expected_sha: String) -> bool:
	return expected_sha == "" or Archive.sha256_bytes(bytes) == expected_sha


func _ok(bytes: PackedByteArray, path: String) -> Dictionary:
	return {"ok": true, "status": 200, "bytes": bytes, "path": path, "error": ""}


## Deletes the *.zip files directly in the cache folder whose name belongs to
## none of `keep_urls`. Never recurses and never touches symlinks or other
## files. Best effort: failures are ignored.
func prune(keep_urls: Array) -> void:
	var keep := {}
	for url in keep_urls:
		keep[cache_path(str(url)).get_file()] = true
	var da := DirAccess.open(ProjectSettings.globalize_path(_cache_root))
	if da == null:
		return
	for f in da.get_files():
		if not f.ends_with(".zip") or keep.has(f) or da.is_link(f):
			continue
		da.remove(f)
