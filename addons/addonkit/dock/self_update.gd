extends RefCounted
## addonkit's own update, independent of addonkit.cfg and addonkit.lock: lists
## the releases of addonkit's repo and swaps <addons_root>/addonkit for a
## release's copy (staging + swap, so a failed download or a broken archive
## leaves the installed folder as it was). Never touches addonkit.cfg,
## addonkit.lock or project.godot. UI-free; uses no editor classes.

const SourceGithub = preload("res://addons/addonkit/core/source_github.gd")
const Installer = preload("res://addons/addonkit/core/installer.gd")
const Resolver = preload("res://addons/addonkit/core/resolver.gd")
const Semver = preload("res://addons/addonkit/core/semver.gd")

const SOURCE := "github:slice-soft/ss-godot-addonkit"
const NAME := "addonkit"

var _fetcher
var _addons_root: String
var _staging_root: String


func _init(fetcher, addons_root: String = "res://addons", staging_root: String = "user://addonkit/staging") -> void:
	_fetcher = fetcher
	_addons_root = addons_root
	_staging_root = staging_root


## `version` from <addons_root>/addonkit/plugin.cfg [plugin]; "" when unreadable.
static func installed_version(addons_root: String) -> String:
	var cfg := ConfigFile.new()
	if cfg.load(addons_root.path_join(NAME).path_join("plugin.cfg")) != OK:
		return ""
	return str(cfg.get_value("plugin", "version", "")).strip_edges()


## The installed version (offline).
func current() -> String:
	return installed_version(_addons_root)


## {ok, error, current, latest, newer}: latest is the highest release that is
## not a prerelease ("" when there is none); newer only when both versions
## parse and latest > current.
func check() -> Dictionary:
	var cur := current()
	var out := {"ok": false, "error": "", "current": cur, "latest": "", "newer": false}
	var listed := await _releases()
	if not listed.ok:
		out.error = listed.error
		return out
	out.ok = true
	var best := Resolver.highest(listed.versions, [Semver.parse_range("*")])
	if best.is_empty():
		return out
	out.latest = Semver.to_str(best.version)
	var cv := Semver.parse(cur)
	out.newer = cv.ok and Semver.compare(best.version, cv) > 0
	return out


## {ok, error}: installs release `version` over <addons_root>/addonkit.
func apply(version: String) -> Dictionary:
	var want := Semver.parse(version.strip_edges())
	if not want.ok:
		return {"ok": false, "error": "addonkit: \"%s\" is not a version." % version}
	var listed := await _releases()
	if not listed.ok:
		return {"ok": false, "error": listed.error}
	var tag := ""
	for entry in listed.versions:
		if Semver.compare(entry.version, want) == 0:
			tag = entry.tag
	if tag == "":
		return {"ok": false, "error": "addonkit: no release %s found in %s." % [version, SOURCE.trim_prefix("github:")]}
	var src := SourceGithub.new(_fetcher)
	var dl: Dictionary = await src.download_url(NAME, _spec(), tag)
	if not dl.ok:
		return {"ok": false, "error": "%s; the installed addonkit is unchanged." % dl.error}
	var inst := Installer.new(_fetcher, _addons_root, _staging_root)
	# adopt: the folder is ours, and it is never in the lock.
	var r: Dictionary = await inst.install_one(NAME, dl.url, "", "", true, {})
	if not r.ok:
		return {"ok": false, "error": "%s The installed addonkit is unchanged." % r.error}
	return {"ok": true, "error": ""}


func _releases() -> Dictionary:
	var src := SourceGithub.new(_fetcher)
	return await src.list_versions(NAME, _spec())


static func _spec() -> Dictionary:
	return {"source": SOURCE}
