extends "res://scripts/test/automated_check_tree.gd"

var failures := 0
var checks := 0


func _initialize() -> void:
	_run.call_deferred()


func check(ok: bool, message: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		if failures < 8:
			push_error(message)


func done(label: String) -> void:
	print(label, " COMPLETE checks=", checks, " failures=", failures, " muted=",AudioServer.is_bus_mute(0))
	finish_check(1 if failures else 0)


func _run() -> void:
	pass
