extends "res://tests/suite.gd"


func test_suite_runs() -> void:
	check(true, "suite runs")


func test_plugin_loads() -> void:
	var s = load("res://addons/addonkit/plugin.gd")
	check(s != null, "plugin.gd loads")


func test_async_supported() -> void:
	await process_frame
	check_eq(1 + 1, 2, "async test awaited")
