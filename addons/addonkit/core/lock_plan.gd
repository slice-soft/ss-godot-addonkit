extends RefCounted
## Pure lockfile logic for the facade: does the lock still cover the manifest,
## locked floors for the resolver, the install target a lock describes, and
## `why` chains. All functions are static.

const Semver = preload("res://addons/addonkit/core/semver.gd")

const ROOT := "<root>"
const MAX_WHY_PATHS := 50


## Names (with the reason) for which the lock does not cover the manifest.
## Empty means: every manifest name is locked with the same source, at a version
## its range accepts, with "<root>" in requested_by; and every lock entry is
## reachable from the manifest through requested_by (a "<root>" edge only
## counts for manifest names).
static func drift(manifest: Dictionary, lock: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	var names := manifest.keys()
	names.sort()
	for name in names:
		var spec: Dictionary = manifest[name]
		if not lock.has(name):
			out.append("%s (not locked)" % name)
			continue
		var e: Dictionary = lock[name]
		if str(spec.get("source", "")) != e.source:
			out.append("%s (source changed to %s)" % [name, spec.get("source", "")])
			continue
		if not e.requested_by.has(ROOT):
			out.append("%s (locked only as a dependency)" % name)
			continue
		var r := Semver.parse_range(str(spec.get("version", "*")))
		var v := Semver.parse(e.version)
		if not r.ok or not v.ok or not Semver.satisfies(v, r):
			out.append("%s (locked %s does not satisfy %s)" % [name, e.version, spec.get("version", "*")])
	var reached := {}
	for name in manifest:
		if lock.has(name) and lock[name].requested_by.has(ROOT):
			reached[name] = true
	var grew := true
	while grew:
		grew = false
		for name in lock:
			if reached.has(name):
				continue
			for r in lock[name].requested_by:
				if r != ROOT and reached.has(r):
					reached[name] = true
					grew = true
					break
	var locked := lock.keys()
	locked.sort()
	for name in locked:
		if not reached.has(name) and not manifest.has(name):
			out.append("%s (no longer required)" % name)
	return out


## {name: semver dict} of every parseable locked version.
static func floors(lock: Dictionary) -> Dictionary:
	var out := {}
	for name in lock:
		var v := Semver.parse(lock[name].version)
		if v.ok:
			out[name] = v
	return out


## Install target that reproduces the lock exactly.
static func target_from_lock(lock: Dictionary) -> Dictionary:
	var out := {}
	for name in lock:
		var e: Dictionary = lock[name]
		out[name] = {
			"version": e.version, "tag": e.tag, "url": e.url, "sha256": e.sha256,
			"path_hint": e.path, "source": e.source, "requested_by": e.requested_by.duplicate(),
		}
	return out


## One line per requested_by path from "<root>" to name, e.g.
## "<root> -> dialogue -> event-bus". Sorted, capped at MAX_WHY_PATHS.
static func why_paths(lock: Dictionary, name: String) -> PackedStringArray:
	var found: Array = []
	_walk_up(lock, name, [name], found)
	found.sort()
	var out := PackedStringArray()
	for p in found:
		if out.size() >= MAX_WHY_PATHS:
			out.append("... (more paths omitted)")
			break
		out.append(p)
	if out.is_empty():
		out.append("%s is locked but nothing requests it; run `install` to drop it" % name)
	return out


static func _walk_up(lock: Dictionary, cur: String, chain: Array, found: Array) -> void:
	if found.size() > MAX_WHY_PATHS:
		return
	for r in lock[cur].requested_by:
		if r == ROOT:
			var parts: Array = chain.duplicate()
			parts.reverse()
			found.append(" -> ".join([ROOT] + parts))
		elif lock.has(r) and not chain.has(r):
			_walk_up(lock, r, chain + [r], found)
