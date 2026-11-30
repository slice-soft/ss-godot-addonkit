extends "res://tests/suite.gd"
## Live end-to-end check against the real gameforge repo. Not part of run_all.sh
## (name does not start with test_). Run with:
##   ADDONKIT_LIVE=1 GITHUB_TOKEN=... godot --headless --path . -s res://tests/live_gameforge.gd

const MANIFEST := """[dependencies]

ss-gameforge-dialogue={
"source": "github:slice-soft/ss-gameforge-godot",
"version": "^1.4.0"
}
"""


func _initialize() -> void:
	if OS.get_environment("ADDONKIT_LIVE") != "1":
		print("live check skipped (set ADDONKIT_LIVE=1 to run)")
		print("RESULT: PASS (0 failures)")
		quit(0)
		return
	super._initialize()


static func _copy_dir(from: String, to: String) -> void:
	DirAccess.make_dir_recursive_absolute(to)
	for d in DirAccess.get_directories_at(from):
		_copy_dir(from.path_join(d), to.path_join(d))
	for f in DirAccess.get_files_at(from):
		DirAccess.copy_absolute(from.path_join(f), to.path_join(f))


func test_install_gameforge_dialogue() -> void:
	var proj := OS.get_cache_dir().path_join("addonkit-live-project")
	_remove_recursive(proj)
	DirAccess.make_dir_recursive_absolute(proj)
	var project_text := "; Engine configuration file.\n; keep this comment\nconfig_version=5\n\n[application]\n\nconfig/name=\"addonkit-live\"\nconfig/features=PackedStringArray(\"4.3\")\n"
	var pg := FileAccess.open(proj.path_join("project.godot"), FileAccess.WRITE)
	pg.store_string(project_text)
	pg.close()
	var mf := FileAccess.open(proj.path_join("addonkit.cfg"), FileAccess.WRITE)
	mf.store_string(MANIFEST)
	mf.close()
	_copy_dir(ProjectSettings.globalize_path("res://addons/addonkit"), proj.path_join("addons/addonkit"))

	var output := []
	var code := OS.execute(OS.get_executable_path(), ["--headless", "--path", proj, "-s", "res://addons/addonkit/cli.gd", "--", "install"], output, true)
	for line in output:
		print(line)
	check_eq(code, 0, "cli exit code 0")
	check(FileAccess.file_exists(proj.path_join("addons/ss-gameforge-dialogue/plugin.cfg")), "plugin.cfg installed")

	var lock := ConfigFile.new()
	check_eq(lock.load(proj.path_join("addonkit.lock")), OK, "lock written")
	var sec := "ss-gameforge-dialogue"
	check_eq(lock.get_value(sec, "version", ""), "1.4.0", "locked version")
	check_eq(lock.get_value(sec, "tag", ""), "ss-gameforge-dialogue-v1.4.0", "locked tag")
	check(str(lock.get_value(sec, "url", "")).ends_with("ss-gameforge-dialogue-v1.4.0.zip"), "locked url ends with tag zip")

	var after := FileAccess.get_file_as_string(proj.path_join("project.godot"))
	print("--- project.godot after install ---\n", after, "--- end ---")
	check(after.begins_with(project_text), "project.godot kept byte for byte (comments, config/features 4.3)")
	var pcfg := ConfigFile.new()
	check_eq(pcfg.parse(after), OK, "project.godot parses")
	check_eq(pcfg.get_value("application", "config/features", PackedStringArray()), PackedStringArray(["4.3"]), "config/features unchanged")
	check_eq(PackedStringArray(pcfg.get_value("editor_plugins", "enabled", PackedStringArray())), PackedStringArray(["res://addons/ss-gameforge-dialogue/plugin.cfg"]), "plugin enabled")
	_remove_recursive(proj)
