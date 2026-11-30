extends "res://tests/suite.gd"

const Semver = preload("res://addons/addonkit/core/semver.gd")


func _v(s: String) -> Dictionary:
	return Semver.parse(s)


func _ok(range_s: String, ver: String) -> bool:
	var r := Semver.parse_range(range_s)
	return r.ok and Semver.satisfies(_v(ver), r)


func test_parse() -> void:
	var v := Semver.parse("v1.4.0-rc.2")
	check(v.ok, "parse ok")
	check_eq(v.major, 1, "major")
	check_eq(v.minor, 4, "minor")
	check_eq(v.patch, 0, "patch")
	check_eq(v.pre, ["rc", "2"], "pre")
	check(not Semver.parse("1.4").ok, "1.4 rejected")
	check(not Semver.parse("1.4.0x").ok, "junk rejected")
	check(not Semver.parse("1.4.0-").ok, "empty pre rejected")
	check(not Semver.parse("").ok, "empty rejected")
	check(Semver.parse("1.2.3+build.5").ok, "build metadata accepted")
	check_eq(Semver.to_str(v), "1.4.0-rc.2", "to_str")
	check_eq(Semver.to_str(Semver.parse("2.0.1")), "2.0.1", "to_str release")


func test_compare() -> void:
	check_eq(Semver.compare(_v("1.4.0"), _v("1.4.0-rc.9")), 1, "release > pre")
	check_eq(Semver.compare(_v("1.4.0-rc.10"), _v("1.4.0-rc.9")), 1, "numeric pre")
	check_eq(Semver.compare(_v("2.0.0"), _v("1.99.99")), 1, "major wins")
	check_eq(Semver.compare(_v("1.4.0"), _v("v1.4.0")), 0, "equal")
	check_eq(Semver.compare(_v("1.0.0"), _v("1.0.1")), -1, "less")
	check_eq(Semver.compare(_v("1.0.0-alpha"), _v("1.0.0-alpha.1")), -1, "shorter pre less")
	check_eq(Semver.compare(_v("1.0.0-1"), _v("1.0.0-alpha")), -1, "numeric < alnum")


func test_caret() -> void:
	check(_ok("^1.4.0", "1.4.0"), "^1.4.0 1.4.0")
	check(_ok("^1.4.0", "1.9.3"), "^1.4.0 1.9.3")
	check(not _ok("^1.4.0", "2.0.0"), "^1.4.0 2.0.0")
	check(not _ok("^1.4.0", "1.3.9"), "^1.4.0 1.3.9")
	check(_ok("^0.1.0", "0.1.5"), "^0.1.0 0.1.5")
	check(not _ok("^0.1.0", "0.2.0"), "^0.1.0 0.2.0")
	check(_ok("1.4.0", "1.9.3"), "bare is caret")
	check(not _ok("1.4.0", "2.0.0"), "bare is caret upper")
	check_eq(Semver.parse_range("1.4.0").op, "^", "bare op")


func test_tilde() -> void:
	check(_ok("~1.4.0", "1.4.7"), "~ in")
	check(not _ok("~1.4.0", "1.5.0"), "~ out")


func test_exact_and_star() -> void:
	check(_ok("=1.4.0", "1.4.0"), "= match")
	check(not _ok("=1.4.0", "1.4.1"), "= other")
	check(_ok("*", "0.0.1"), "* 0.0.1")
	check(_ok("*", "9.0.0"), "* 9.0.0")
	check(_ok("", "1.0.0"), "empty is *")
	check(not _ok("*", "1.0.0-rc.1"), "* rejects pre")
	check_eq(Semver.parse_range("  *  ").op, "*", "trimmed star")
	check(not Semver.parse_range("^abc").ok, "bad range")
	check_eq(Semver.to_str(Semver.range_min(Semver.parse_range("*"))), "0.0.0", "star min")
	check_eq(Semver.to_str(Semver.range_min(Semver.parse_range("~1.2.3"))), "1.2.3", "tilde min")


func test_prerelease_rule() -> void:
	check(not _ok("^2.1.0", "2.1.0-rc.4"), "no pre on release range")
	check(_ok("^2.1.0-rc.1", "2.1.0-rc.4"), "pre same triple")
	check(_ok("^2.1.0-rc.1", "2.1.0"), "release ok")
	check(not _ok("^2.1.0-rc.1", "2.2.0-rc.1"), "pre other triple")
	check(not _ok("^2.1.0-rc.5", "2.1.0-rc.4"), "below min")
