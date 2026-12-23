extends SceneTree

## 可重复的性能基准。每个 case 必须独立进程；未知参数立即失败。
## 用法：
##   godot --headless --path . -s res://scripts/test/space_showcase_benchmark.gd -- --case=baseline --span=short
##   godot --path . -s res://scripts/test/space_showcase_benchmark.gd -- --case=baseline --span=long --probe=0 --out=user://perf/run1

const _Probe := preload("res://scripts/debug/perf_probe.gd")
const _Config := preload("res://scripts/test/space_showcase_bench_config.gd")
const _Replay := preload("res://scripts/debug/combat_replay.gd")
const _Rng := preload("res://scripts/debug/sim_rng.gd")
## Godot 4.8 下 `-s` 主循环脚本及其顶层 preload 在 autoload 全局名注册前编译；
## 这些脚本会传递编译 ship.gd（引用 PlayerInputService），必须在 _initialize() 里懒加载。
var _Hooks: Variant
var _Log: Variant
var _Marathon: Variant
var _NpcPilot: Variant

const TIMELINE_BUCKET_SECONDS := 15.0
const LEAK_WAIT_FRAMES := 12

var _cfg: Dictionary = {}


func _initialize() -> void:
	_Hooks = load("res://scripts/showcase/combat_bench_hooks.gd")
	_Log = load("res://scripts/showcase/combat_log.gd")
	_Marathon = load("res://scripts/test/marathon_recorder.gd")
	_NpcPilot = load("res://scripts/entity/ship/npc/npc_pilot.gd")
	# 只有自动化启动器传入标记时静音，编辑器手动运行保留声音。
	if OS.get_environment("AUTOMATED_TEST_MUTE_AUDIO") == "1":
		AudioServer.set_bus_mute(AudioServer.get_bus_index(&"Master"), true)
	_cfg = _Config.parse(OS.get_cmdline_user_args())
	if not bool(_cfg.get("ok", false)):
		printerr("space_showcase_benchmark: %s" % String(_cfg.get("error", "parse failed")))
		quit(2)
		return
	print("space_showcase_benchmark_v3")
	print("config %s" % _Config.dump_config(_cfg))
	_apply_display_flags()
	if int(_cfg.get("seed", -1)) >= 0:
		_Rng.lock_to(int(_cfg["seed"]))
		seed(int(_cfg["seed"]))
	else:
		_Rng.unlock()
	_Probe.count_enabled = true
	_Probe.enabled = bool(_cfg.get("probe", false))
	_Probe.reset()
	_Replay.reset()
	if not String(_cfg.get("record", "")).is_empty():
		_Replay.begin_record(_resolve_path(String(_cfg["record"])), true)
	elif not String(_cfg.get("replay", "")).is_empty():
		var err := _Replay.begin_playback(_resolve_path(String(_cfg["replay"])), true)
		if err != OK:
			printerr("space_showcase_benchmark: cannot read replay")
			quit(2)
			return
	elif bool(_cfg.get("fixed_tick", false)):
		_Replay.uses_fixed_tick = true
	if int(_cfg["fixed_hz"]) > 0:
		Engine.physics_ticks_per_second = int(_cfg["fixed_hz"])
	await _run()


func _apply_display_flags() -> void:
	if int(_cfg.get("max_fps", -1)) >= 0:
		Engine.max_fps = int(_cfg["max_fps"])
	if int(_cfg.get("vsync", -1)) >= 0:
		var mode := int(_cfg["vsync"])
		if mode == 0:
			DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
		elif mode == 1:
			DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED)
		elif mode == 2:
			DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ADAPTIVE)
		elif mode == 3:
			DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_MAILBOX)


func _run() -> void:
	var packed := load(_Config.SHOWCASE_SCENE) as PackedScene
	if packed == null:
		printerr("space_showcase_benchmark: missing showcase scene")
		quit(1)
		return
	var root := packed.instantiate() as Node
	root.get_node("Tools").visible = false
	var out := String(_cfg.get("out", ""))
	var clog: Node = _Log.of(root)
	if clog and not out.is_empty():
		clog.set("log_path", "%s/showcase.log" % out)
		# 正式帧时不要被 HIT print/flush 污染
		clog.set("echo_to_console", false)
		clog.set("flush_each_line", false)
	get_root().add_child(root)
	current_scene = root
	_apply_display_flags()
	if current_scene != root:
		printerr("space_showcase_benchmark: current_scene was not the Ground instance")
		quit(1)
		return
	await process_frame
	await physics_frame
	var hooks: Node = _Hooks.host_of(root)
	if hooks and hooks.has_method("configure_benchmark"):
		var opts: Dictionary = (_cfg["opts"] as Dictionary).duplicate(true)
		hooks.call("configure_benchmark", opts)
	var warmup := float(_cfg["warmup"])
	var sample := float(_cfg["sample"])
	var marathon_span := _Config.is_marathon_span(String(_cfg.get("span", "")))
	var marathon = null
	var warmup_started_usec := Time.get_ticks_usec()
	while float(Time.get_ticks_usec() - warmup_started_usec) / 1000000.0 < warmup:
		await process_frame

	_Probe.reset()
	_Probe.count_enabled = true
	_Probe.enabled = bool(_cfg.get("probe", false))
	var roster = root.get("combat_roster")
	if roster != null:
		# 候选内部计时仅在细分诊断启用，正式与粗粒度路径保持关闭。
		roster.profile_capture_enabled = _Probe.enabled and OS.get_environment("COMBAT_SIM_DETAIL") == "1"
		for key in roster.capture_stats:
			roster.capture_stats[key] = 0
		for property in roster.get_property_list():
			if property.name == "detailed_stats_enabled":
				roster.set("detailed_stats_enabled", _Probe.enabled)
		if roster.has_method("reset_query_stats"):
			roster.reset_query_stats()
	# 截图放在计时区外，避免 GPU 读回污染正式帧时。
	if DisplayServer.get_name() != "headless" and not out.is_empty() and not marathon_span:
		get_root().get_texture().get_image().save_png(_resolve_path(out).path_join("sample_start.png"))
	var frame_samples: Array[float] = []
	var process_samples: Array[float] = []
	var physics_samples: Array[float] = []
	var draw_call_samples: Array[float] = []
	var timeline: Array[Dictionary] = []
	if marathon_span and not out.is_empty():
		marathon = _Marathon.new()
		marathon.begin(root, _resolve_path(out), _cfg.duplicate(true))
		marathon.register_static_units()
	var env := _collect_env(root)
	print("env %s" % JSON.stringify(env))
	var start_snapshot: Dictionary = {}
	if hooks and hooks.has_method("benchmark_snapshot"):
		start_snapshot = hooks.call("benchmark_snapshot")
		print("start_snapshot %s" % JSON.stringify(start_snapshot))
	var first_physics_frame := Engine.get_physics_frames()
	var previous_usec := Time.get_ticks_usec()
	for manager in get_nodes_in_group(&"missile_batch"):
		manager.get_motion_stats(true)
	var sample_started_usec := previous_usec
	var over_16 := 0
	var over_33 := 0
	var max_frame_ms := 0.0
	var unfocused_frames := 0
	var zero_draw_frames := 0
	while float(Time.get_ticks_usec() - sample_started_usec) / 1000000.0 < sample:
		await process_frame
		var now_usec := Time.get_ticks_usec()
		var frame_ms: float = float(now_usec - previous_usec) / 1000.0
		previous_usec = now_usec
		var process_ms := Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
		var physics_ms := Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0
		var draw_calls := Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)
		if marathon:
			marathon.tick_frame(frame_ms, process_ms, physics_ms, int(draw_calls))
		if DisplayServer.get_name() != "headless":
			if not DisplayServer.window_is_focused():
				unfocused_frames += 1
			if draw_calls == 0:
				zero_draw_frames += 1
		if not marathon_span:
			var elapsed_s := float(now_usec - sample_started_usec) / 1000000.0
			var bucket_index := int(floor(elapsed_s / TIMELINE_BUCKET_SECONDS))
			while timeline.size() <= bucket_index:
				timeline.append({
					"frames": [], "draw_calls": [], "process_ms": [], "physics_ms": [], "snapshot": {}
				})
			var bucket: Dictionary = timeline[bucket_index]
			(bucket["frames"] as Array).append(frame_ms)
			(bucket["draw_calls"] as Array).append(draw_calls)
			(bucket["process_ms"] as Array).append(process_ms)
			(bucket["physics_ms"] as Array).append(physics_ms)
			if (bucket["snapshot"] as Dictionary).is_empty() and hooks and hooks.has_method("benchmark_snapshot"):
				bucket["snapshot"] = hooks.call("benchmark_snapshot")
			if frame_samples.size() % 15 == 0 and hooks and hooks.has_method("benchmark_snapshot"):
				var snap: Dictionary = hooks.call("benchmark_snapshot", false)
				_Probe.note_peak(&"ships", float(snap.get("ships", 0)))
				_Probe.note_peak(&"turrets", float(snap.get("turrets", 0)))
				_Probe.note_peak(&"projectiles", float(snap.get("projectiles", 0)))
				_Probe.note_peak(&"kinetics", float(snap.get("kinetics", 0)))
				_Probe.note_peak(&"missiles", float(snap.get("missiles", 0)))
				_Probe.note_peak(&"explosions", float(snap.get("explosions", 0)))
				_Probe.note_peak(&"pool_idle", float(snap.get("pool_idle", 0)))
				_Probe.note_peak(&"objects", Performance.get_monitor(Performance.OBJECT_COUNT))
				_Probe.note_peak(&"nodes", Performance.get_monitor(Performance.OBJECT_NODE_COUNT))
			frame_samples.append(frame_ms)
			process_samples.append(process_ms)
			physics_samples.append(physics_ms)
			draw_call_samples.append(draw_calls)
			max_frame_ms = maxf(max_frame_ms, frame_ms)
			if frame_ms > 16.67:
				over_16 += 1
			if frame_ms > 33.33:
				over_33 += 1

	var wall_s := float(Time.get_ticks_usec() - sample_started_usec) / 1000000.0
	var physics_steps := Engine.get_physics_frames() - first_physics_frame
	var marathon_summary: Dictionary = {}
	if marathon:
		marathon_summary = marathon.finish(wall_s)
	var sample_count := int(marathon_summary.get("sample_count", frame_samples.size()))
	var mean_fps := float(marathon_summary.get("mean_fps", float(sample_count) / maxf(wall_s, 0.000001)))
	var missile_motion: Dictionary = {}
	for manager in get_nodes_in_group(&"missile_batch"):
		missile_motion = manager.get_motion_stats(false)
	var final_snapshot: Dictionary = hooks.call("benchmark_snapshot") if hooks and hooks.has_method("benchmark_snapshot") else {}
	var previous_dead := int(start_snapshot.get("dead_ships", 0))
	for bucket in timeline:
		var snap: Dictionary = bucket.snapshot
		snap["dead_delta"] = int(snap.get("dead_ships", 0)) - previous_dead
		previous_dead += int(snap.dead_delta)
	final_snapshot["dead_delta"] = int(final_snapshot.get("dead_ships", 0)) - previous_dead
	var row := {
		"missile_motion": missile_motion,
		"case": String(_cfg["case"]),
		"span": String(_cfg.get("span", "")),
		"mean_fps": mean_fps,
		"wall_s": wall_s,
		"sample_count": sample_count,
		"physics_steps": physics_steps,
		"physics_steps_per_second": physics_steps / maxf(wall_s, 0.000001),
		"avg_frame_ms": float(marathon_summary.get("avg_frame_ms", _average(frame_samples))),
		"p95_frame_ms": float(marathon_summary.get("p95_frame_ms", _percentile(frame_samples, 0.95))),
		"p99_frame_ms": float(marathon_summary.get("p99_frame_ms", _percentile(frame_samples, 0.99))),
		"max_frame_ms": float(marathon_summary.get("max_frame_ms", max_frame_ms)),
		"over_16_67": int(marathon_summary.get("over_16_67", over_16)),
		"over_33_33": int(marathon_summary.get("over_33_33", over_33)),
		"avg_process_ms": float(marathon_summary.get("avg_process_ms", _average(process_samples))),
		"p95_process_ms": _percentile(process_samples, 0.95),
		"avg_physics_ms": float(marathon_summary.get("avg_physics_ms", _average(physics_samples))),
		"p95_physics_ms": _percentile(physics_samples, 0.95),
		"avg_draw_calls": _average(draw_call_samples),
		"probe_timing": _Probe.report_line(),
		"probe_counters": _Probe.counters_line(),
		"probe": _Probe.to_dict(),
		"candidate_profile": roster.capture_stats.duplicate() if roster != null else {},
		"npc_native_errors": int(_NpcPilot.native_errors),
		"final_snapshot": final_snapshot,
		"timeline": [] if marathon_span else _timeline_rows(String(_cfg["case"]), timeline),
		"marathon": marathon_span,
		"marathon_line_counts": marathon_summary.get("line_counts", {}),
		"env": env,
		"start_snapshot": start_snapshot,
		"config": _cfg.duplicate(true),
		"unfocused_frames": unfocused_frames,
		"zero_draw_frames": zero_draw_frames,
		"window_run_valid": DisplayServer.get_name() != "headless" and unfocused_frames == 0 and zero_draw_frames == 0,
	}
	if DisplayServer.get_name() != "headless" and not out.is_empty() and not marathon_span:
		get_root().get_texture().get_image().save_png(_resolve_path(out).path_join("sample_end.png"))
	_Replay.flush()
	var objects_before_free := Performance.get_monitor(Performance.OBJECT_COUNT)
	root.queue_free()
	current_scene = null
	for _i in LEAK_WAIT_FRAMES:
		await process_frame
	row["objects_before_free"] = objects_before_free
	row["objects_after_free"] = Performance.get_monitor(Performance.OBJECT_COUNT)
	_write_outputs(row, frame_samples, process_samples, physics_samples, marathon_span)
	_print_summary(row)
	quit(0)


func _collect_env(root: Node) -> Dictionary:
	var source_status: Array = []
	var source_diff: Array = []
	var source_revision: Array = []
	var project_path := ProjectSettings.globalize_path("res://")
	OS.execute("git", ["-C", project_path, "status", "--short"], source_status)
	OS.execute("git", ["-C", project_path, "diff", "--binary", "HEAD"], source_diff)
	OS.execute("git", ["-C", project_path, "rev-parse", "HEAD"], source_revision)
	var vp := root.get_viewport() if root else root
	var visible := Rect2()
	var vp_size := Vector2i.ZERO
	if vp:
		visible = vp.get_visible_rect()
		vp_size = vp.get_visible_rect().size
	var win := DisplayServer.window_get_size()
	var renderer := String(ProjectSettings.get_setting("rendering/renderer/rendering_method", ""))
	var audio := String(ProjectSettings.get_setting("audio/driver/driver", ""))
	var draw_backend := "unavailable"
	var candidate_roster: Variant = root.get("combat_roster") if root != null else null
	var pool: Variant = root.get("projectile_pool") if root != null else null
	if root != null:
		if pool != null and pool.has_method("active_draw_backend"):
			draw_backend = String(pool.call("active_draw_backend"))
	return {
		"combat_draw_backend": draw_backend,
		"combat_projectile_backend": pool.active_simulation_backend() if pool != null else "unavailable",
		"projectile_simulation_error": pool.simulation_last_error if pool != null else "",
		"combat_sim_detail": OS.get_environment("COMBAT_SIM_DETAIL") == "1",
		"npc_native_created": int(_NpcPilot.native_created),
		"candidate_last_error": candidate_roster.last_error if candidate_roster != null else "",
		"candidate_roster_script": candidate_roster.get_script().resource_path if candidate_roster != null else "",
		"os": OS.get_name(),
		"processor": OS.get_processor_name(),
		"cpu_count": OS.get_processor_count(),
		"engine": Engine.get_version_info(),
		"renderer": renderer,
		"video_adapter": RenderingServer.get_video_adapter_name(),
		"video_vendor": RenderingServer.get_video_adapter_vendor(),
		"headless": DisplayServer.get_name() == "headless",
		"window_size": [win.x, win.y],
		"visible_rect": [visible.size.x, visible.size.y],
		"render_target": [vp_size.x, vp_size.y],
		"content_scale_size": [
			int(ProjectSettings.get_setting("display/window/size/viewport_width", 0)),
			int(ProjectSettings.get_setting("display/window/size/viewport_height", 0)),
		],
		"stretch_mode": String(ProjectSettings.get_setting("display/window/stretch/mode", "")),
		"vsync": DisplayServer.window_get_vsync_mode(),
		"max_fps": Engine.max_fps,
		"physics_ticks": Engine.physics_ticks_per_second,
		"fixed_tick": _Replay.uses_fixed_tick,
		"window_focused": DisplayServer.window_is_focused(),
		"audio_driver": audio,
		"audio_master_muted": AudioServer.is_bus_mute(AudioServer.get_bus_index(&"Master")),
		"probe_timing": bool(_cfg.get("probe", false)),
		"revision": String(_cfg.get("revision", "")),
		"source_revision": "".join(source_revision).strip_edges(),
		"source_status": "".join(source_status),
		"source_diff_sha256": "".join(source_diff).sha256_text(),
		"screen_refresh_hz": DisplayServer.screen_get_refresh_rate(),
		"current_scene": String(current_scene.get_path()) if current_scene else "",
	}


func _timeline_rows(case_name: String, timeline: Array) -> Array:
	var rows: Array = []
	for i in timeline.size():
		var bucket: Dictionary = timeline[i]
		var snapshot := bucket["snapshot"] as Dictionary
		rows.append({
			"case": case_name,
			"bucket_start_s": int(float(i) * TIMELINE_BUCKET_SECONDS),
			"avg_frame_ms": _average_untyped(bucket["frames"] as Array),
			"p95_frame_ms": _percentile_untyped(bucket["frames"] as Array, 0.95),
			"avg_process_ms": _average_untyped(bucket["process_ms"] as Array),
			"avg_physics_ms": _average_untyped(bucket["physics_ms"] as Array),
			"avg_draw_calls": _average_untyped(bucket["draw_calls"] as Array),
			"snapshot": snapshot,
		})
	return rows


func _print_summary(row: Dictionary) -> void:
	print(
		"summary case=%s mean_fps=%.3f wall_s=%.3f samples=%d avg_frame_ms=%.3f p95=%.3f p99=%.3f max=%.3f over16=%d over33=%d process=%.3f physics=%.3f"
		% [
			row["case"], row["mean_fps"], row["wall_s"], row["sample_count"],
			row["avg_frame_ms"], row["p95_frame_ms"], row["p99_frame_ms"], row["max_frame_ms"],
			row["over_16_67"], row["over_33_33"], row["avg_process_ms"], row["avg_physics_ms"]
		]
	)
	print("probe_timing,%s,%s" % [row["case"], row["probe_timing"]])
	print("probe_counters,%s,%s" % [row["case"], row["probe_counters"]])
	print("roster_stats,%s,%s" % [row["case"], JSON.stringify((row["final_snapshot"] as Dictionary).get("roster", {}))])
	print("timeline,case,bucket_start_s,avg_frame_ms,p95_frame_ms,avg_process_ms,avg_physics_ms,avg_draw_calls,ships,turrets,projectiles,missiles,explosions,spawned_ships,dead_ships,wave_ships,fires,restores")
	for bucket in row["timeline"]:
		var snapshot: Dictionary = bucket["snapshot"]
		print("timeline,%s,%d,%.3f,%.3f,%.3f,%.3f,%.2f,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d" % [
			bucket["case"], int(bucket["bucket_start_s"]), float(bucket["avg_frame_ms"]),
			float(bucket["p95_frame_ms"]), float(bucket["avg_process_ms"]),
			float(bucket["avg_physics_ms"]), float(bucket["avg_draw_calls"]),
			int(snapshot.get("ships", 0)), int(snapshot.get("turrets", 0)),
			int(snapshot.get("projectiles", 0)), int(snapshot.get("missiles", 0)),
			int(snapshot.get("explosions", 0)), int(snapshot.get("spawned_ships", 0)),
			int(snapshot.get("dead_ships", 0)), int(snapshot.get("wave_ships", 0)),
			int(snapshot.get("fires", 0)), int(snapshot.get("restores", 0)),
		])


func _write_outputs(row: Dictionary, frames: Array[float], process_ms: Array[float], physics_ms: Array[float], skip_samples: bool = false) -> void:
	var out := String(_cfg.get("out", ""))
	if out.is_empty():
		return
	var abs_out := _resolve_path(out)
	DirAccess.make_dir_recursive_absolute(abs_out)
	_write_text("%s/summary.json" % abs_out, JSON.stringify(row, "\t"))
	_write_text("%s/env.json" % abs_out, JSON.stringify(row["env"], "\t"))
	if skip_samples:
		print("wrote_outputs %s (marathon streaming, no samples.csv)" % abs_out)
		return
	var csv := PackedStringArray(["frame_index,frame_ms,process_ms,physics_ms"])
	for i in frames.size():
		csv.append("%d,%.4f,%.4f,%.4f" % [i, frames[i], process_ms[i], physics_ms[i]])
	_write_text("%s/samples.csv" % abs_out, "\n".join(csv) + "\n")
	print("wrote_outputs %s" % abs_out)


func _write_text(abs_path: String, text: String) -> void:
	var file := FileAccess.open(abs_path, FileAccess.WRITE)
	if file == null:
		printerr("space_showcase_benchmark: cannot write %s" % abs_path)
		return
	file.store_string(text)


func _resolve_path(path: String) -> String:
	if path.begins_with("user://") or path.begins_with("res://"):
		return ProjectSettings.globalize_path(path)
	return path


func _percentile(samples: Array[float], p: float) -> float:
	if samples.is_empty():
		return 0.0
	var sorted := samples.duplicate()
	sorted.sort()
	var index := clampi(int(floor(float(sorted.size() - 1) * p)), 0, sorted.size() - 1)
	return sorted[index]


func _percentile_untyped(samples: Array, p: float) -> float:
	var typed: Array[float] = []
	for sample in samples:
		typed.append(float(sample))
	return _percentile(typed, p)


func _average(samples: Array[float]) -> float:
	if samples.is_empty():
		return 0.0
	var total := 0.0
	for sample in samples:
		total += sample
	return total / float(samples.size())


func _average_untyped(samples: Array) -> float:
	if samples.is_empty():
		return 0.0
	var total := 0.0
	for sample in samples:
		total += float(sample)
	return total / float(samples.size())
