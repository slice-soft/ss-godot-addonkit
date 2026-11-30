extends RefCounted
## Minimal version selection (Go-style) over a flat addon namespace.
##
## Provider contract (both awaited):
##   versions(name, spec) -> {ok, versions: Array[{version: semver dict, tag}], error}
##   deps_of(name, spec, tag) -> {ok, deps: {name: spec}, error}
##
## Resolution iterates to a fixed point. Normal mode: each round rebuilds every
## requirement breadth-first from the root deps, walking only the deps of the
## previous round's picks, then re-picks each reached name. Requirements from a
## version that is no longer picked are therefore retracted, together with
## anything only they pulled in.
## If a pick-state repeats (retraction can oscillate), it switches to monotone
## mode: requirements once seen are kept across rounds, so the candidate set of
## every name only shrinks and the iteration terminates. At the fixed point a
## final live walk from the root drops unreachable names and recomputes
## requested_by from the requirements that are actually live.

const Semver = preload("res://addons/addonkit/core/semver.gd")

const ROOT := "<root>"
const MAX_ROUNDS := 100

var _versions_cache: Dictionary = {} # name\nsource\ntag_prefix -> provider result
var _deps_cache: Dictionary = {} # name\nsource\ntag_prefix\ntag -> provider result
var _floors: Dictionary = {} # name -> semver dict (min-mode lower bound)
var _latest: Dictionary = {} # name -> true (latest rule even in min mode)


## mode: "min" (minimal version selection) or "latest" (highest in range).
## opts.floors {name: semver dict}: in min mode prefer the smallest version that
##   satisfies every range and is >= the floor; ignored for that name when no
##   such version exists, and ignored by names using the latest rule.
## opts.latest {name: true}: those names use the latest rule even in min mode.
## Returns {ok, picks: {name: {version, tag, spec, requested_by}}, error}.
func resolve(root_deps: Dictionary, provider, mode: String = "min", opts: Dictionary = {}) -> Dictionary:
	_versions_cache = {}
	_deps_cache = {}
	_floors = opts.get("floors", {})
	_latest = opts.get("latest", {})
	var picks: Dictionary = {}
	var seen_states: Dictionary = {}
	var monotone := false
	var acc: Dictionary = _new_acc()
	var changing: Array = []
	for _round in MAX_ROUNDS:
		if not monotone:
			acc = _new_acc()
		var walked: Dictionary = await _walk(root_deps, picks, provider, acc)
		if not walked.ok:
			return _fail(walked.error)
		var step: Dictionary = await _pick_all(acc, provider, mode)
		if step.has("fatal"):
			return _fail(step.fatal)
		var next: Dictionary = step.picks
		changing = _changed_names(picks, next)
		if changing.is_empty():
			return await _finish(root_deps, next, step.errors, provider)
		var key := _state_key(next)
		if seen_states.has(key):
			monotone = true
		seen_states[key] = true
		picks = next
	return _fail("resolution did not converge after %d rounds; versions still changing for: %s; pin one of them with =X.Y.Z in addonkit.cfg" % [
		MAX_ROUNDS, ", ".join(changing)])


func _new_acc() -> Dictionary:
	return {"order": [], "specs": {}, "spec_from": {}, "reqs": {}, "errors": {}}


## Picks a version for every name in acc. Returns {picks: {name: {version, tag, spec}},
## errors: {name: String}} or {fatal} on a provider error.
func _pick_all(acc: Dictionary, provider, mode: String) -> Dictionary:
	var picks: Dictionary = {}
	var errors: Dictionary = {}
	for name in acc.order:
		if acc.errors.has(name):
			errors[name] = acc.errors[name]
			continue
		var picked: Dictionary = await _pick(name, acc.specs[name], acc.reqs[name], provider, mode)
		if picked.has("fatal"):
			return {"fatal": picked.fatal}
		if not picked.ok:
			errors[name] = picked.error
			continue
		picks[name] = {"version": picked.version, "tag": picked.tag, "spec": acc.specs[name]}
	return {"picks": picks, "errors": errors}


## Final live walk through the stable picks: keeps only reachable names and takes
## requested_by from the live requirements. Reports the first error (BFS order)
## of any reachable name.
func _finish(root_deps: Dictionary, picks: Dictionary, errors: Dictionary, provider) -> Dictionary:
	var live: Dictionary = _new_acc()
	var walked: Dictionary = await _walk(root_deps, picks, provider, live)
	if not walked.ok:
		return _fail(walked.error)
	var out: Dictionary = {}
	for name in live.order:
		if live.errors.has(name):
			return _fail(live.errors[name])
		if not picks.has(name):
			return _fail(errors.get(name, "%s: no version could be picked" % name))
		var entry: Dictionary = picks[name].duplicate()
		entry["requested_by"] = _requesters(live.reqs[name])
		out[name] = entry
	return {"ok": true, "picks": out, "error": ""}


## One breadth-first pass from the root through the deps of `picks`, adding
## requirements into acc ({order, specs, spec_from, reqs, errors}).
func _walk(root_deps: Dictionary, picks: Dictionary, provider, acc: Dictionary) -> Dictionary:
	var queue: Array = []
	var visited: Dictionary = {}
	_add_deps(root_deps, ROOT, acc, queue)
	while not queue.is_empty():
		var name: String = queue.pop_front()
		if visited.has(name):
			continue
		visited[name] = true
		if not picks.has(name):
			continue
		var pick: Dictionary = picks[name]
		var key: String = _spec_key(name, pick.spec) + "\n" + pick.tag
		if not _deps_cache.has(key):
			_deps_cache[key] = await provider.deps_of(name, pick.spec, pick.tag)
		var got: Dictionary = _deps_cache[key]
		if not got.get("ok", false):
			return {"ok": false, "error": got.get("error", "%s: could not read dependencies" % name)}
		_add_deps(got.get("deps", {}), name, acc, queue)
	return {"ok": true, "error": ""}


func _add_deps(deps: Dictionary, requester: String, acc: Dictionary, queue: Array) -> void:
	for dep_name in deps.keys():
		var name := String(dep_name)
		var spec: Dictionary = deps[dep_name]
		var range_s := String(spec.get("version", "*"))
		if not acc.specs.has(name):
			acc.specs[name] = spec
			acc.spec_from[name] = requester
			acc.reqs[name] = []
			acc.order.append(name)
		elif String(spec.get("source", "")) != String(acc.specs[name].get("source", "")) and not acc.errors.has(name):
			acc.errors[name] = "%s: conflicting sources: %s (from %s) and %s (from %s); make both point at the same repository" % [
				name, acc.specs[name].get("source", ""), acc.spec_from[name], spec.get("source", ""), requester]
		var dup := false
		for r in acc.reqs[name]:
			if r.range == range_s and r.requester == requester:
				dup = true
				break
		if not dup:
			acc.reqs[name].append({"range": range_s, "requester": requester})
		queue.append(name)


func _spec_key(name: String, spec: Dictionary) -> String:
	return "%s\n%s\n%s" % [name, String(spec.get("source", "")), String(spec.get("tag_prefix", ""))]


## Returns {ok, version, tag, error}, or {fatal} on a provider error.
func _pick(name: String, spec: Dictionary, reqs: Array, provider, mode: String) -> Dictionary:
	var cache_key := _spec_key(name, spec)
	if not _versions_cache.has(cache_key):
		_versions_cache[cache_key] = await provider.versions(name, spec)
	var listed: Dictionary = _versions_cache[cache_key]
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

	var latest := mode == "latest" or _latest.has(name)
	var best: Dictionary = {}
	if not latest and _floors.has(name) and Semver.compare(_floors[name], floor_v) > 0:
		best = _best(available, ranges, false, _floors[name])
	if best.is_empty():
		best = _best(available, ranges, latest, floor_v)
	if best.is_empty():
		var parts: Array = []
		for r in reqs:
			parts.append("%s (from %s)" % [r.range, r.requester])
		return _no("%s: no version satisfies %s" % [name, " and ".join(parts)])
	return {"ok": true, "version": best.version, "tag": best.tag, "error": ""}


## The highest entry of `available` ({version, tag}) that satisfies every
## range, by the same rules resolution uses; {} when none does.
static func highest(available: Array, ranges: Array) -> Dictionary:
	return _best(available, ranges, true, {})


## Highest (latest) or lowest at/above floor_v (min) entry satisfying all ranges.
static func _best(available: Array, ranges: Array, latest: bool, floor_v: Dictionary) -> Dictionary:
	var best: Dictionary = {}
	for entry in available:
		if not _satisfies_all(entry.version, ranges):
			continue
		if latest:
			if best.is_empty() or Semver.compare(entry.version, best.version) > 0:
				best = entry
		elif Semver.compare(entry.version, floor_v) >= 0:
			if best.is_empty() or Semver.compare(entry.version, best.version) < 0:
				best = entry
	return best


static func _satisfies_all(v: Dictionary, ranges: Array) -> bool:
	for r in ranges:
		if not Semver.satisfies(v, r):
			return false
	return true


func _requesters(reqs: Array) -> Array:
	## "<root>" first, then the other requesters sorted by name.
	var seen: Dictionary = {}
	var has_root := false
	for r in reqs:
		if r.requester == ROOT:
			has_root = true
		else:
			seen[r.requester] = true
	var out: Array = seen.keys()
	out.sort()
	if has_root:
		out.push_front(ROOT)
	return out


## Sorted names whose pick differs (added, removed or other tag) between a and b.
func _changed_names(a: Dictionary, b: Dictionary) -> Array:
	var out: Array = []
	for name in a.keys():
		if not b.has(name) or a[name].tag != b[name].tag:
			out.append(name)
	for name in b.keys():
		if not a.has(name):
			out.append(name)
	out.sort()
	return out


func _state_key(picks: Dictionary) -> String:
	var parts: Array = []
	for name in picks.keys():
		parts.append("%s=%s" % [name, picks[name].tag])
	parts.sort()
	return "\n".join(parts)


func _no(error: String) -> Dictionary:
	return {"ok": false, "version": {}, "tag": "", "error": error}


func _fail(error: String) -> Dictionary:
	return {"ok": false, "picks": {}, "error": error}
