extends SceneTree
## Shared headless test base. Every test file does: extends "res://tests/suite.gd"
## Runs all `test_*` methods in declaration order (sync or async), prints RESULT.

var failures := 0


func check(ok: bool, msg: String) -> void:
	if ok:
		print("  ok   ", msg)
	else:
		failures += 1
		print("  FAIL ", msg)


func check_eq(a, b, msg: String) -> void:
	var ok: bool = typeof(a) == typeof(b) and a == b
	if ok:
		check(true, msg)
	else:
		check(false, "%s (got %s, expected %s)" % [msg, var_to_str(a), var_to_str(b)])


func tmp_dir(name: String) -> String:
	var path := "res://tests/tmp/" + name
	var abs_path := ProjectSettings.globalize_path(path)
	_remove_recursive(abs_path)
	DirAccess.make_dir_recursive_absolute(abs_path)
	return path


func _remove_recursive(abs_path: String) -> void:
	if not DirAccess.dir_exists_absolute(abs_path):
		return
	var da := DirAccess.open(abs_path)
	if da == null:
		return
	da.include_hidden = true
	for d in da.get_directories():
		_remove_recursive(abs_path.path_join(d))
	for f in da.get_files():
		DirAccess.remove_absolute(abs_path.path_join(f))
	DirAccess.remove_absolute(abs_path)


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var seen := {}
	for m in get_script().get_script_method_list():
		var n: String = m["name"]
		if not n.begins_with("test_") or seen.has(n):
			continue
		seen[n] = true
		print("- ", n)
		await call(n)
	if failures == 0:
		print("RESULT: PASS (0 failures)")
	else:
		print("RESULT: FAIL (%d failures)" % failures)
	quit(mini(failures, 1))
