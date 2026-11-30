extends RefCounted
## Minimal version selection (Go-style) over a flat addon namespace.
##
## Provider contract (both awaited):
##   versions(name, spec) -> {ok, versions: Array[{version: semver dict, tag}], error}
##   deps_of(name, spec, tag) -> {ok, deps: {name: spec}, error}
##
## Resolution iterates to a fixed point: each round rebuilds every requirement
## breadth-first from the root deps, walking only the deps of the previous
## round's picks, then re-picks each reached name. Requirements contributed by a
## version that is no longer picked are therefore retracted, together with
## anything only they pulled in.

const Semver = preload("res://addons/addonkit/core/semver.gd")

const ROOT := "<root>"
const MAX_ROUNDS := 100

var _versions_cache: Dictionary = {} # name -> provider result
var _deps_cache: Dictionary = {} # "name\ntag" -> provider result


## mode: "min" (minimal version selection) or "latest" (highest in range).
## Returns {ok, picks: {name: {version, tag, spec, requested_by}}, error}.
func resolve(root_deps: Dictionary, provider, mode: String = "min") -> Dictionary:
	var picks: Dictionary = {}
	var last_error := ""
	for _round in MAX_ROUNDS:
		var walked: Dictionary = await _walk(root_deps, picks, provider)
		if not walked.ok:
			return _fail(walked.error)
		var next: Dictionary = {}
		var first_error := ""
		for name in walked.order:
			if walked.errors.has(name):
				if first_error.is_empty():
					first_error = walked.errors[name]
				continue
			var picked: Dictionary = await _pick(name, walked.specs[name], walked.reqs[name], provider, mode)
			if picked.has("fatal"):
				return _fail(picked.fatal)
			if not picked.ok:
				if first_error.is_empty():
					first_error = picked.error
				continue
			next[name] = {
				"version": picked.version,
				"tag": picked.tag,
				"spec": walked.specs[name],
				"requested_by": _requesters(walked.reqs[name]),
			}
		last_error = first_error
		if _same(picks, next):
			if not first_error.is_empty():
				return _fail(first_error)
			return {"ok": true, "picks": next, "error": ""}
		picks = next
	if not last_error.is_empty():
		return _fail(last_error)
	return _fail("resolution did not converge after %d rounds; check for addons whose dependencies keep changing each other's versions" % MAX_ROUNDS)


## One breadth-first pass. Returns {ok, error, order: Array[name], specs: {name: spec},
## reqs: {name: Array[{range, requester}]}, errors: {name: String}}.
func _walk(root_deps: Dictionary, picks: Dictionary, provider) -> Dictionary:
	var order: Array = []
	var specs: Dictionary = {}
	var spec_from: Dictionary = {}
	var reqs: Dictionary = {}
	var errors: Dictionary = {}
	var queue: Array = []
	var visited: Dictionary = {}
	_add_deps(root_deps, ROOT, order, specs, spec_from, reqs, errors, queue)
	while not queue.is_empty():
		var name: String = queue.pop_front()
		if visited.has(name):
			continue
		visited[name] = true
		if not picks.has(name):
			continue
		var pick: Dictionary = picks[name]
		var key: String = name + "\n" + pick.tag
		if not _deps_cache.has(key):
			_deps_cache[key] = await provider.deps_of(name, pick.spec, pick.tag)
		var got: Dictionary = _deps_cache[key]
		if not got.get("ok", false):
			return {"ok": false, "error": got.get("error", "%s: could not read dependencies" % name)}
		_add_deps(got.get("deps", {}), name, order, specs, spec_from, reqs, errors, queue)
	return {"ok": true, "error": "", "order": order, "specs": specs, "reqs": reqs, "errors": errors}


func _add_deps(deps: Dictionary, requester: String, order: Array, specs: Dictionary,
		spec_from: Dictionary, reqs: Dictionary, errors: Dictionary, queue: Array) -> void:
	for dep_name in deps.keys():
		var name := String(dep_name)
		var spec: Dictionary = deps[dep_name]
		var range_s := String(spec.get("version", "*"))
		if not specs.has(name):
			specs[name] = spec
			spec_from[name] = requester
			reqs[name] = []
			order.append(name)
		elif String(spec.get("source", "")) != String(specs[name].get("source", "")) and not errors.has(name):
			errors[name] = "%s: conflicting sources: %s (from %s) and %s (from %s); make both point at the same repository" % [
				name, specs[name].get("source", ""), spec_from[name], spec.get("source", ""), requester]
		reqs[name].append({"range": range_s, "requester": requester})
		queue.append(name)


## Returns {ok, version, tag, error}, or {fatal} on a provider error.
func _pick(name: String, spec: Dictionary, reqs: Array, provider, mode: String) -> Dictionary:
	if not _versions_cache.has(name):
		_versions_cache[name] = await provider.versions(name, spec)
	var listed: Dictionary = _versions_cache[name]
	if not listed.get("ok", false):
		return {"fatal": listed.get("error", "%s: could not list versions" % name)}
	var available: Array = listed.get("versions", [])

	var ranges: Array = []
	for r in reqs:
		var parsed := Semver.parse_range(r.range)
		if not parsed.ok:
			return _no("%s: invalid version range '%s' (from %s); use ^X.Y.Z, ~X.Y.Z, =X.Y.Z or *" % [name, r.range, r.requester])
		ranges.append(parsed)

	# A single range with nothing available is reported on its own.
	for i in ranges.size():
		var any := false
		for entry in available:
			if Semver.satisfies(entry.version, ranges[i]):
				any = true
				break
		if not any:
			var shown: Array = []
			for entry in available:
				shown.append(Semver.to_str(entry.version))
			return _no("%s: no version satisfies %s (from %s); available: %s" % [
				name, reqs[i].range, reqs[i].requester, ", ".join(shown) if not shown.is_empty() else "none"])

	var floor_v: Dictionary = Semver.range_min(ranges[0])
	for r in ranges:
		if Semver.compare(Semver.range_min(r), floor_v) > 0:
			floor_v = Semver.range_min(r)

	var best: Dictionary = {}
	for entry in available:
		if not _satisfies_all(entry.version, ranges):
			continue
		if mode == "latest":
			if best.is_empty() or Semver.compare(entry.version, best.version) > 0:
				best = entry
		elif Semver.compare(entry.version, floor_v) >= 0:
			if best.is_empty() or Semver.compare(entry.version, best.version) < 0:
				best = entry
	if best.is_empty():
		var parts: Array = []
		for r in reqs:
			parts.append("%s (from %s)" % [r.range, r.requester])
		return _no("%s: no version satisfies %s" % [name, " and ".join(parts)])
	return {"ok": true, "version": best.version, "tag": best.tag, "error": ""}


func _satisfies_all(v: Dictionary, ranges: Array) -> bool:
	for r in ranges:
		if not Semver.satisfies(v, r):
			return false
	return true


func _requesters(reqs: Array) -> Array:
	var seen: Dictionary = {}
	for r in reqs:
		seen[r.requester] = true
	var out: Array = seen.keys()
	out.sort()
	return out


func _same(a: Dictionary, b: Dictionary) -> bool:
	if a.size() != b.size():
		return false
	for name in a.keys():
		if not b.has(name) or a[name].tag != b[name].tag:
			return false
	return true


func _no(error: String) -> Dictionary:
	return {"ok": false, "version": {}, "tag": "", "error": error}


func _fail(error: String) -> Dictionary:
	return {"ok": false, "picks": {}, "error": error}
