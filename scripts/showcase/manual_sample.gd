extends Button

## 手动短测用单调墙钟。暂停、切出应用或提前离场时独立保存中断记录。
const WARMUP_US := 3_000_000
const SAMPLE_US := 12_000_000
var _warmup_end := 0
var _start := 0
var _last := 0
var _frames := PackedFloat64Array()
var _result: Dictionary = {}
var saved_path := ""
var _run := ""
var _duration := SAMPLE_US
var _zero_draws := 0
var _resized := false
var _timeline: Array[Dictionary] = []


func _ready() -> void:
	set_process(false)
	pressed.connect(_begin)
	if OS.has_feature("ios"):
		_run = OS.get_environment("SHOWCASE_RUN")
		if _run in ["keep", "expand", "long", "verify"]:
			_auto_start.call_deferred()


func _auto_start() -> void:
	await RenderingServer.frame_post_draw
	if _run == "verify":
		var image := get_viewport().get_texture().get_image()
		var err := image.save_png("user://showcase_view.png")
		print("SHOWCASE_VIEW ", err, " ", image.get_size(), " ", get_window().size)
		return
	_begin()


func _begin() -> void:
	disabled = true
	text = "预热中"
	_frames.clear()
	_start = 0
	_last = 0
	_duration = 170_000_000 if _run == "long" else SAMPLE_US
	var warmup := 10_000_000 if _run == "long" else WARMUP_US
	_zero_draws = 0
	_resized = false
	_timeline.clear()
	_result = {
		"test": "space_showcase_manual", "utc": Time.get_datetime_string_from_system(true),
		"os": OS.get_name(), "os_version": OS.get_version(), "model": OS.get_model_name(),
		"engine": Engine.get_version_info().string, "debug": OS.is_debug_build(),
		"window": str(get_window().size), "viewport": str(get_viewport_rect().size),
		"refresh_hz": DisplayServer.screen_get_refresh_rate(), "vsync": DisplayServer.window_get_vsync_mode(),
		"max_fps": Engine.max_fps, "renderer": RenderingServer.get_current_rendering_method(),
		"input": InputPrompt.device_display_name(), "warmup_s": warmup / 1e6,
		"run": _run, "seed": SimRng.master_seed, "aspect": get_window().content_scale_aspect,
		"stretch": get_window().content_scale_stretch, "screen": str(DisplayServer.screen_get_size()),
		"safe_area": str(DisplayServer.get_display_safe_area()), "gpu": RenderingServer.get_video_adapter_name(),
		"audio": AudioServer.get_driver_name(), "muted": AudioServer.is_bus_mute(AudioServer.get_bus_index(&"Master")),
	}
	_warmup_end = Time.get_ticks_usec() + warmup
	set_process(true)


func _process(_delta: float) -> void:
	_sample(Time.get_ticks_usec())


func _sample(now: int) -> void:
	if now < _warmup_end:
		return
	if _start == 0:
		_result["start"] = _snapshot()
		_start = now
		_last = now
		text = "采样中"
		return
	_frames.append((now - _last) / 1000.0)
	_last = now
	if Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME) == 0:
		_zero_draws += 1
	if now - _start >= (_timeline.size() + 1) * 1_000_000:
		var point := _snapshot()
		var previous_dead := int(_result.start.dead_ships if _timeline.is_empty() else _timeline[-1].dead)
		_resized = _resized or str(get_viewport_rect().size) != _result.viewport
		_timeline.append({"s": (now - _start) / 1e6, "frames": _frames.size(),
			"ships": point.ships, "projectiles": point.projectiles, "dead": point.dead_ships,
			"draws": Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
			"process_ms": Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0,
			"physics_ms": Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0,
			"video_bytes": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED)})
		_timeline[-1]["dead_delta"] = int(point.dead_ships) - previous_dead
		for key in ["attack", "idle", "flee", "return", "guard", "travel", "outside", "radius_p95", "radius_max"]:
			_timeline[-1][key] = point[key]
	if now - _start >= _duration:
		_finish("complete")


func _snapshot() -> Dictionary:
	var scene := get_node("../../..")
	var snap: Dictionary = scene.get_node("CombatBenchHooks").benchmark_snapshot()
	var cam := scene.get_node("ObserverCamera") as Camera2D
	snap["camera_mode"] = cam.get("mode")
	snap["zoom"] = cam.zoom.x
	snap["position"] = str(cam.global_position)
	snap["overlay"] = scene.get_node("CombatCensusHud").overlay_visible
	return snap


func _notification(what: int) -> void:
	if _warmup_end and what in [NOTIFICATION_APPLICATION_FOCUS_OUT, NOTIFICATION_APPLICATION_PAUSED, NOTIFICATION_WM_WINDOW_FOCUS_OUT]:
		_finish("interrupted")


func _exit_tree() -> void:
	if _warmup_end:
		_finish("left_scene")


func _finish(status: String) -> void:
	set_process(false)
	_warmup_end = 0
	disabled = false
	_result["status"] = status
	_result["frames"] = _frames.size()
	_result["wall_s"] = (_last - _start) / 1e6
	_result["zero_draws"] = _zero_draws
	_result["resized"] = _resized
	_result["timeline"] = _timeline
	_result["frame_ms"] = Array(_frames)
	if status == "complete":
		_result["end"] = _snapshot()
		_frames.sort()
		_result["mean_fps"] = _frames.size() / float(_result.wall_s)
		_result["p95_ms"] = _frames[ceili(_frames.size() * 0.95) - 1]
		_result["p99_ms"] = _frames[ceili(_frames.size() * 0.99) - 1]
		_result["max_ms"] = _frames[-1]
	var base := OS.get_user_data_dir()
	var folder := base.path_join("showcase_results")
	var name := "%s-%d.json" % [String(_result.utc).replace(":", "-"), Time.get_ticks_usec()]
	saved_path = folder.path_join(name)
	if base.is_empty() or DirAccess.make_dir_recursive_absolute(folder) != OK or not _save():
		push_error("showcase: cannot save " + saved_path)
		text = "保存失败"
		return
	text = "已保存 %.1f FPS" % _result.mean_fps if status == "complete" else "中断，重测"
	if not _run.is_empty():
		print("SHOWCASE_SAVED ", status, " ", name)


func _save() -> bool:
	var file := FileAccess.open(saved_path, FileAccess.WRITE)
	if not file:
		return false
	file.store_line(JSON.stringify(_result, "\t"))
	file.flush()
	return file.get_error() == OK
