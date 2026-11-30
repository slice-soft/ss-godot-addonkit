extends "res://tests/suite.gd"

const Cli = preload("res://addons/addonkit/cli.gd")


func _p(args: Array) -> Dictionary:
	return Cli.parse_args(PackedStringArray(args))


func test_parse_install_frozen() -> void:
	var r := _p(["install", "--frozen"])
	check(r["ok"], "install --frozen ok")
	check_eq(r["cmd"], "install", "cmd")
	check_eq(r["flags"].get("frozen", false), true, "frozen flag set")
	var r2 := _p(["install"])
	check_eq(r2["flags"].get("frozen", false), false, "frozen off by default")


func test_parse_add_defaults_range_star() -> void:
	var r := _p(["add", "foo", "github:o/r"])
	check(r["ok"], "add ok")
	check_eq(r["positional"], ["foo", "github:o/r", ""], "range defaults to empty (latest)")
	var r2 := _p(["add", "foo", "github:o/r", "^1.2.0", "--adopt"])
	check_eq(r2["positional"], ["foo", "github:o/r", "^1.2.0"], "explicit range kept")
	check_eq(r2["flags"].get("adopt", false), true, "adopt flag set")


func test_parse_unknown_command_errors() -> void:
	var r := _p(["frobnicate"])
	check(not r["ok"], "unknown command fails")
	for c in ["install", "add", "update", "remove", "why", "outdated", "help"]:
		check(str(r["error"]).contains(c), "error lists " + c)


func test_parse_add_missing_source_errors() -> void:
	var r := _p(["add", "foo"])
	check(not r["ok"], "add without source fails")
	check(str(r["error"]).contains("add <name> <github:owner/repo>"), "names add usage")


func test_parse_flag_errors() -> void:
	check(not _p(["install", "--adopt"])["ok"], "--adopt on install rejected")
	check(not _p(["add", "a", "github:o/r", "--frozen"])["ok"], "--frozen on add rejected")
	check(not _p(["install", "--bogus"])["ok"], "unknown flag rejected")


func test_parse_other_commands() -> void:
	check_eq(_p([])["cmd"], "help", "no args is help")
	check(_p([])["ok"], "no args ok")
	check_eq(_p(["help"])["cmd"], "help", "help")
	check_eq(_p(["update"])["positional"], [], "update no name")
	check_eq(_p(["update", "x"])["positional"], ["x"], "update name")
	check(not _p(["remove"])["ok"], "remove needs name")
	check(not _p(["why"])["ok"], "why needs name")
	check(_p(["outdated"])["ok"], "outdated ok")
	check(not _p(["outdated", "x"])["ok"], "outdated rejects extra positional")


func test_usage_token_wording() -> void:
	var usage: String = Cli.USAGE
	check(usage.contains("GITHUB_TOKEN"), "usage mentions GITHUB_TOKEN")
	check(usage.contains("rate limit"), "usage says it raises the rate limit")
	check(usage.contains("not supported yet"), "usage says private repos are not supported yet")
	check(not usage.contains("reach private repos"), "usage does not promise private repo access")
