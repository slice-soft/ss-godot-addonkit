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
## The folders of a release archive the self-update installs from, in the
## order tried: addons/addonkit (a tag's source archive) and addonkit (the
## release asset addonkit-v<version>.zip). Each may sit under the archive's
## single top folder.
const PATH_HINT := "addons/addonkit"
const ASSET_HINT := "addonkit"
const NOT_ADDONKIT := "addonkit self-update failed: the downloaded archive is not addonkit %s; nothing was changed."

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
## not a prerelease ("" when there is none), or with include_rc the highest of
## all releases, prereleases included (by semver order, so 2.2.0 outranks
## 2.2.0-rc.1); newer when latest > current, or when a latest exists and the
## installed version is missing or does not parse (the update is offered
## rather than claiming addonkit is up to date).
func check(include_rc: bool = false) -> Dictionary:
	var cur := current()
	var out := {"ok": false, "error": "", "current": cur, "latest": "", "newer": false}
	var listed := await _releases()
	if not listed.ok:
		out.error = listed.error
		return out
	out.ok = true
	# "*" never matches a prerelease, so the stable-only pick stays the
	# resolver's; with include_rc every listed version competes.
	var best := Resolver.highest(listed.versions, [] if include_rc else [Semver.parse_range("*")])
	if best.is_empty():
		return out
	out.latest = Semver.to_str(best.version)
	var cv := Semver.parse(cur)
	out.newer = not cv.ok or Semver.compare(best.version, cv) > 0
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
		return _failed(dl.error)
	var inst := Installer.new(_fetcher, _addons_root, _staging_root)
	# adopt: the folder is ours, and it is never in the lock. No path hint, so
	# the archive is searched at addons/addonkit, then addonkit, then its root
	# (one download); the verify callback keeps only the first two
	# (is_addonkit_folder) and only when plugin.cfg says it is addonkit at
	# exactly the requested version (checked before the swap).
	var r: Dictionary = await inst.install_one(NAME, dl.url, "", "", true, {},
		func(loc: Dictionary) -> String:
			return "" if is_addonkit_folder(str(loc.prefix)) and is_addonkit(str(loc.plugin_cfg_text), want) else "not addonkit")
	if r.get("rejected", false):
		return {"ok": false, "error": NOT_ADDONKIT % Semver.to_str(want)}
	if not r.ok:
		return _failed(r.error)
	return {"ok": true, "error": ""}


## True when an archive folder prefix (as Archive.locate returns it) is
## PATH_HINT or ASSET_HINT, at the archive root or under one top folder.
static func is_addonkit_folder(prefix: String) -> bool:
	for hint in [PATH_HINT, ASSET_HINT]:
		var tail: String = hint + "/"
		if prefix == tail:
			return true
		if prefix.ends_with("/" + tail) and not prefix.trim_suffix(tail).trim_suffix("/").contains("/"):
			return true
	return false


## True when plugin.cfg text has [plugin] name "addonkit" and version `want`.
static func is_addonkit(plugin_cfg_text: String, want: Dictionary) -> bool:
	var cfg := ConfigFile.new()
	if cfg.parse(plugin_cfg_text) != OK:
		return false
	if str(cfg.get_value("plugin", "name", "")).strip_edges() != NAME:
		return false
	var v := Semver.parse(str(cfg.get_value("plugin", "version", "")).strip_edges())
	return v.ok and Semver.compare(v, want) == 0


## A self-update error: the reason without advice about addonkit.cfg (which the
## self-update never uses), and a note that nothing changed.
static func _failed(reason: String) -> Dictionary:
	var kept := PackedStringArray()
	for sentence in reason.strip_edges().trim_suffix(".").split(". "):
		if not sentence.contains("addonkit.cfg") and not sentence.contains("addonkit.lock") and sentence.strip_edges() != "":
			kept.append(sentence.strip_edges())
	var why := ". ".join(kept).trim_prefix(NAME + ": ")
	return {"ok": false, "error": "addonkit self-update failed: %s; the installed addonkit is unchanged." % why}


func _releases() -> Dictionary:
	var src := SourceGithub.new(_fetcher)
	return await src.list_versions(NAME, _spec())


static func _spec() -> Dictionary:
	return {"source": SOURCE}
