extends RefCounted
## Semantic versions and ranges (^, ~, =, *). All functions are static.


static func _fail() -> Dictionary:
	return {"ok": false, "major": 0, "minor": 0, "patch": 0, "pre": []}


static func _is_digits(s: String) -> bool:
	if s.is_empty():
		return false
	for i in s.length():
		var c := s.unicode_at(i)
		if c < 48 or c > 57:
			return false
	return true


static func _is_ident(s: String) -> bool:
	if s.is_empty():
		return false
	for i in s.length():
		var c := s.unicode_at(i)
		var good := (c >= 48 and c <= 57) or (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or c == 45
		if not good:
			return false
	return true


static func parse(s: String) -> Dictionary:
	var t := s.strip_edges()
	if t.begins_with("v"):
		t = t.substr(1)
	var plus := t.find("+")
	if plus >= 0:
		var meta := t.substr(plus + 1)
		if meta.is_empty():
			return _fail()
		for part in meta.split(".", true):
			if not _is_ident(part):
				return _fail()
		t = t.substr(0, plus)
	var pre: Array = []
	var dash := t.find("-")
	if dash >= 0:
		var pre_s := t.substr(dash + 1)
		t = t.substr(0, dash)
		if pre_s.is_empty():
			return _fail()
		for part in pre_s.split(".", true):
			if not _is_ident(part):
				return _fail()
			pre.append(String(part))
	var nums := t.split(".", true)
	if nums.size() != 3:
		return _fail()
	for n in nums:
		if not _is_digits(n):
			return _fail()
	return {
		"ok": true,
		"major": int(nums[0]),
		"minor": int(nums[1]),
		"patch": int(nums[2]),
		"pre": pre,
	}


static func to_str(v: Dictionary) -> String:
	var out := "%d.%d.%d" % [v.major, v.minor, v.patch]
	var pre: Array = v.get("pre", [])
	if not pre.is_empty():
		out += "-" + ".".join(pre)
	return out


static func _cmp_int(a: int, b: int) -> int:
	return -1 if a < b else (1 if a > b else 0)


static func _cmp_pre_id(a: String, b: String) -> int:
	var an := _is_digits(a)
	var bn := _is_digits(b)
	if an and bn:
		return _cmp_int(int(a), int(b))
	if an:
		return -1
	if bn:
		return 1
	return -1 if a < b else (1 if a > b else 0)


static func compare(a: Dictionary, b: Dictionary) -> int:
	for k in ["major", "minor", "patch"]:
		var c := _cmp_int(a[k], b[k])
		if c != 0:
			return c
	var ap: Array = a.get("pre", [])
	var bp: Array = b.get("pre", [])
	if ap.is_empty() and bp.is_empty():
		return 0
	if ap.is_empty():
		return 1
	if bp.is_empty():
		return -1
	for i in mini(ap.size(), bp.size()):
		var c := _cmp_pre_id(str(ap[i]), str(bp[i]))
		if c != 0:
			return c
	return _cmp_int(ap.size(), bp.size())


static func parse_range(s: String) -> Dictionary:
	var t := s.strip_edges()
	if t.is_empty() or t == "*":
		return {"ok": true, "op": "*", "min": {"ok": true, "major": 0, "minor": 0, "patch": 0, "pre": []}}
	var op := "^"
	if t[0] in ["^", "~", "="]:
		op = t[0]
		t = t.substr(1).strip_edges()
	var v := parse(t)
	if not v.ok:
		return {"ok": false, "op": op, "min": v}
	return {"ok": true, "op": op, "min": v}


static func range_min(r: Dictionary) -> Dictionary:
	return r.min


static func _upper(r: Dictionary) -> Dictionary:
	var m: Dictionary = r.min
	var u := {"ok": true, "major": m.major, "minor": m.minor, "patch": 0, "pre": []}
	if r.op == "~" or (r.op == "^" and m.major == 0):
		u.minor = m.minor + 1
	else:
		u.major = m.major + 1
		u.minor = 0
	return u


static func satisfies(v: Dictionary, r: Dictionary) -> bool:
	if not v.get("ok", false) or not r.get("ok", false):
		return false
	var m: Dictionary = r.min
	var vpre: Array = v.get("pre", [])
	if not vpre.is_empty():
		if r.op == "*" or m.pre.is_empty():
			return false
		if v.major != m.major or v.minor != m.minor or v.patch != m.patch:
			return false
	match r.op:
		"*":
			return true
		"=":
			return compare(v, m) == 0
		_:
			return compare(v, m) >= 0 and compare(v, _upper(r)) < 0
