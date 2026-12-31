extends SceneTree
## Headless entry point:
##   godot --headless -s res://addons/addonkit/cli.gd -- <command> [args]
## Messages go to stdout; errors go to stderr as "addonkit: error: <error>".
## Exit code 0 on success, 1 on any error.

const Addonkit = preload("res://addons/addonkit/core/addonkit.gd")
const HttpFetcher = preload("res://addons/addonkit/core/http_fetcher.gd")
const Credentials = preload("res://addons/addonkit/core/credentials.gd")
const IndexWriter = preload("res://addons/addonkit/core/index_writer.gd")

const COMMANDS := ["install", "add", "update", "remove", "why", "outdated", "help"]

const USAGE := """addonkit - dependency manager for Godot addons

Usage: godot --headless -s res://addons/addonkit/cli.gd -- <command> [args]

Commands:
  install [--frozen]                              install everything in addonkit.cfg
  add <name> <source> [range] [--adopt]           add a dependency (range defaults to ^latest)
  update [name]                                   update one or all addons within their ranges
  remove <name>                                   remove an addon
  why <name>                                      show what requires an addon
  outdated                                        list newer versions (reads tags, downloads nothing)
  index <folder> [name]                           write the index.json of a registry folder from its .zip files
  help                                            show this text

Sources: github:<owner>/<repo> or registry:https://<host>/<folder>

Set GITHUB_TOKEN to raise the GitHub API rate limit and to install from private
repositories the token can read. It is only sent to https://api.github.com/.
Set ADDONKIT_REGISTRY_TOKENS="host=credential;host=credential" for registries that
need one: a token, or user:password. Each is only sent to its own host."""

# command -> {usage, min, max positional count, allowed flags}
const SPEC := {
	"install": {"usage": "install [--frozen]", "min": 0, "max": 0, "flags": ["frozen"]},
	"add": {"usage": "add <name> <source> [range] [--adopt]", "min": 2, "max": 3, "flags": ["adopt"]},
	"update": {"usage": "update [name]", "min": 0, "max": 1, "flags": []},
	"remove": {"usage": "remove <name>", "min": 1, "max": 1, "flags": []},
	"why": {"usage": "why <name>", "min": 1, "max": 1, "flags": []},
	"index": {"usage": "index <folder> [name]", "min": 1, "max": 2, "flags": []},
	"outdated": {"usage": "outdated", "min": 0, "max": 0, "flags": []},
	"help": {"usage": "help", "min": 0, "max": 0, "flags": []},
}


static func _err(msg: String) -> Dictionary:
	return {"ok": false, "cmd": "", "positional": [], "flags": {}, "error": msg}


static func parse_args(args: PackedStringArray) -> Dictionary:
	if args.is_empty():
		return {"ok": true, "cmd": "help", "positional": [], "flags": {}, "error": ""}
	var cmd := args[0]
	if not SPEC.has(cmd):
		return _err("unknown command '%s'. Valid commands: %s" % [cmd, ", ".join(COMMANDS)])
	var spec: Dictionary = SPEC[cmd]
	var positional: Array = []
	var flags := {}
	for i in range(1, args.size()):
		var a := args[i]
		if a.begins_with("--"):
			var f := a.substr(2)
			if not (spec["flags"] as Array).has(f):
				return _err("unknown flag '%s' for '%s'. Usage: %s" % [a, cmd, spec["usage"]])
			flags[f] = true
		else:
			positional.append(a)
	if positional.size() < spec["min"] or positional.size() > spec["max"]:
		return _err("wrong arguments for '%s'. Usage: %s" % [cmd, spec["usage"]])
	if cmd == "add" and positional.size() == 2:
		positional.append("")
	for f in spec["flags"]:
		if not flags.has(f):
			flags[f] = false
	return {"ok": true, "cmd": cmd, "positional": positional, "flags": flags, "error": ""}


func _initialize() -> void:
	_main.call_deferred()


func _main() -> void:
	var parsed := parse_args(OS.get_cmdline_user_args())
	if not parsed["ok"]:
		printerr("addonkit: error: ", parsed["error"])
		quit(1)
		return
	if parsed["cmd"] == "help":
		print(USAGE)
		quit(0)
		return

	var fetcher := HttpFetcher.new(root, OS.get_environment("GITHUB_TOKEN"), Credentials.from_env())
	var kit = Addonkit.new(fetcher, "res://")
	var p: Array = parsed["positional"]
	var f: Dictionary = parsed["flags"]
	var result: Dictionary
	match parsed["cmd"]:
		"install":
			result = await kit.install(f["frozen"])
		"add":
			result = await kit.add(p[0], p[1], p[2], f["adopt"])
		"update":
			result = await kit.update(p[0] if p.size() > 0 else "")
		"remove":
			result = await kit.remove(p[0])
		"why":
			result = await kit.why(p[0])
		"index":
			result = IndexWriter.write(p[0], p[1] if p.size() > 1 else "")
		"outdated":
			result = await kit.outdated()
	for m in result.get("messages", PackedStringArray()):
		print(m)
	if not result.get("ok", false):
		printerr("addonkit: error: ", result.get("error", "unknown error"))
		quit(1)
		return
	quit(0)
