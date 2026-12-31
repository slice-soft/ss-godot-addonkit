extends RefCounted
## Registry source: a folder on any https server with one addon's archives and
## an index.json that lists them (written by `addonkit index`):
##   {"format": 1, "name": "my-addon",
##    "versions": {"1.2.0": {"file": "my-addon-1.2.0.zip", "sha256": "..."}}}

const Semver = preload("res://addons/addonkit/core/semver.gd")
const ConfigIO = preload("res://addons/addonkit/core/config_io.gd")

const INDEX := "index.json"
const FORMAT := 1

var _fetcher
var _indexes: Dictionary = {} # base url -> versions Dictionary


func _init(fetcher) -> void:
	_fetcher = fetcher


## Returns {ok, versions: Array[{version, tag}], error}; ascending. The tag is
## the version as written in the index.
func list_versions(name: String, spec: Dictionary) -> Dictionary:
	var idx: Dictionary = await _index(name, spec)
	if not idx.ok:
		return {"ok": false, "versions": [], "error": idx.error}
	var out: Array = []
	for v in idx.versions:
		out.append({"version": Semver.parse(v), "tag": v})
	out.sort_custom(func(a, b): return Semver.compare(a.version, b.version) < 0)
	return {"ok": true, "versions": out, "error": ""}


## Returns {ok, url, sha256, error}.
func download_url(name: String, spec: Dictionary, tag: String) -> Dictionary:
	var idx: Dictionary = await _index(name, spec)
	if not idx.ok:
		return {"ok": false, "url": "", "sha256": "", "error": idx.error}
	if not idx.versions.has(tag):
		return {"ok": false, "url": "", "sha256": "", "error": "%s: version %s is not in %s/%s" % [name, tag, idx.base, INDEX]}
	var e: Dictionary = idx.versions[tag]
	return {"ok": true, "url": "%s/%s" % [idx.base, e.file], "sha256": e.sha256, "error": ""}


func _index(name: String, spec: Dictionary) -> Dictionary:
	var src := ConfigIO.parse_source(str(spec.get("source", "")))
	if not src.ok or src.kind != "registry":
		return {"ok": false, "error": "%s: invalid source '%s' (expected %s)" % [name, spec.get("source", ""), ConfigIO.SOURCE_FORMS]}
	var base: String = src.base
	if not _indexes.has(base):
		var url := "%s/%s" % [base, INDEX]
		var res: Dictionary = await _fetcher.get_json(url)
		if not res.ok:
			return {"ok": false, "error": "%s: %s" % [name, res.error]}
		var bad := index_error(res.data)
		if bad != "":
			return {"ok": false, "error": "%s: %s: %s" % [name, url, bad]}
		_indexes[base] = res.data
	var data: Dictionary = _indexes[base]
	if data.name != name:
		return {"ok": false, "error": "%s: %s/%s is for the addon \"%s\"; use that name." % [name, base, INDEX, data.name]}
	return {"ok": true, "base": base, "versions": data.versions, "error": ""}


## "" when data is a valid index.
static func index_error(data) -> String:
	if not (data is Dictionary):
		return "not an addonkit index"
	var format = data.get("format")
	if not (format is float or format is int) or not (data.get("name") is String) or not (data.get("versions") is Dictionary):
		return "not an addonkit index (it needs \"format\", \"name\" and \"versions\")"
	if int(format) != FORMAT:
		return "index format %s is not supported; update addonkit" % format
	for v in data.versions:
		var e = data.versions[v]
		if not Semver.parse(v).ok:
			return "\"%s\" is not a version (X.Y.Z)" % v
		if not (e is Dictionary) or not (e.get("file") is String) or not valid_file(e.file):
			return "version %s needs a \"file\" inside the same folder, with only letters, digits and . _ + -" % v
		if not (e.get("sha256") is String) or not valid_sha256(e.sha256):
			return "version %s needs the \"sha256\" of its file" % v
	return ""


## A relative path that needs no url escaping and cannot leave the folder.
static func valid_file(path: String) -> bool:
	if RegEx.create_from_string("^[A-Za-z0-9._+-]+(/[A-Za-z0-9._+-]+)*$").search(path) == null:
		return false
	for part in path.split("/"):
		if part == "." or part == "..":
			return false
	return true


static func valid_sha256(s: String) -> bool:
	return RegEx.create_from_string("^[0-9a-f]{64}$").search(s) != null
