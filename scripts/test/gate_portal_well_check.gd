extends SceneTree

## 正式重力井里的星门能量面实测：直接打开启明港场景，驱动玩家舰靠近、进入、远离、返回，
## 检查能量面自动展开 / 激活 / 收起 / 重新展开。环境变量 GATE_PROFILE=<well_id> 可换用
## resource/portal_profiles/<well_id>.tres（默认沿用场景绑定的 qiming_hub 配置）。
## 需经 deferred_check_runner 启动以加载自动加载单例，并在隔离 HOME 下运行：
##   CPP_DRAW_TEST_SCRIPT=res://scripts/test/gate_portal_well_check.gd \
##   godot --path . -s res://scripts/test/deferred_check_runner.gd

const WELL_PATH := "res://scene/world/wells/qiming_hub.tscn"
const DURATION := 10.5
const START_OFFSET := Vector2(-280.0, 0.0)
const INSIDE_OFFSET := Vector2(-70.0, 0.0)
const FAR_OFFSET := Vector2(-900.0, 0.0)

var _ground: GravityWellGround
var _gate: JumpGate
var _player: Ship
var _elapsed := 0.0
var _last_log := -1.0
var _fixed := false
var _ok := true
var _samples: Array[Dictionary] = []


func _initialize() -> void:
	_launch.call_deferred()


func _launch() -> void:
	_fixed = OS.has_feature("movie")
	var error := change_scene_to_file(WELL_PATH)
	if error != OK:
		printerr("gate_portal_well_check: change_scene_to_file failed ", error)
		quit(1)
		return
	for frame in 20:
		await process_frame
	_ground = current_scene as GravityWellGround
	if _ground == null:
		printerr("gate_portal_well_check: ground missing")
		quit(1)
		return
	_gate = _ground._jump_gate
	_player = _ground._player
	if _gate == null or _player == null:
		printerr("gate_portal_well_check: gate or player missing")
		quit(1)
		return
	var profile_arg := OS.get_environment("GATE_PROFILE")
	if not profile_arg.is_empty():
		var profile := load("res://resource/portal_profiles/%s.tres" % profile_arg) as GatePortalProfile
		if profile == null:
			printerr("gate_portal_well_check: profile not found ", profile_arg)
			quit(1)
			return
		_gate.set_portal_profile(profile)
	var portal := _gate.get_node_or_null("Portal") as GatePortal
	if portal != null:
		portal.snap_to(0.0, 0.0)
	print("gate_portal_well_check start profile=%s style=%d portal_size=%s fixed=%s" % [
		_gate.portal_profile.resource_path, _gate.portal_profile.style, str(portal.size) if portal else "null", str(_fixed),
	])
	var last_us := Time.get_ticks_usec()
	while _elapsed < DURATION:
		await process_frame
		var now_us := Time.get_ticks_usec()
		var delta := (1.0 / 30.0) if _fixed else float(now_us - last_us) / 1000000.0
		last_us = now_us
		_elapsed += delta
		_drive(_elapsed)
		_log(_elapsed)
	_summarize()
	quit(0 if _ok else 1)


func _drive(t: float) -> void:
	var origin := _gate.global_position
	var offset := START_OFFSET
	if t < 2.4:
		offset = START_OFFSET
	elif t < 2.9:
		offset = START_OFFSET.lerp(INSIDE_OFFSET, smoothstep(2.4, 2.9, t))
	elif t < 5.6:
		offset = INSIDE_OFFSET
	elif t < 6.3:
		offset = INSIDE_OFFSET.lerp(FAR_OFFSET, smoothstep(5.6, 6.3, t))
	elif t < 8.5:
		offset = FAR_OFFSET
	elif t < 9.2:
		offset = FAR_OFFSET.lerp(START_OFFSET, smoothstep(8.5, 9.2, t))
	else:
		offset = START_OFFSET
	_player.global_position = origin + offset
	_player.velocity = Vector2.ZERO


func _log(t: float) -> void:
	if t - _last_log < 0.5:
		return
	_last_log = t
	var progress := _gate.portal_progress()
	var distance := _player.global_position.distance_to(_gate.global_position)
	var world := AudioManager.world
	var field := world.field
	_samples.append({"field": field.playing, "pitch": field.pitch_scale, "ready": world.gate_ready, "t": t, "dist": distance, "open": progress.x, "activity": progress.y, "in_zone": _ground._in_gate_zone})
	print("t=%.2f dist=%.0f open=%.2f activity=%.2f in_gate_zone=%s" % [t, distance, progress.x, progress.y, str(_ground._in_gate_zone)])


func _summarize() -> void:
	var near_ok := false
	var inside_ok := false
	var far_ok := false
	var reopen_ok := false
	for sample in _samples:
		var t: float = sample["t"]
		if t >= 2.0 and t <= 2.4:
			near_ok = near_ok or (float(sample["open"]) > 0.95 and float(sample["activity"]) < 0.05 and sample.field and not sample.ready)
		if t >= 4.5 and t <= 5.5:
			inside_ok = inside_ok or (float(sample["open"]) > 0.95 and float(sample["activity"]) > 0.95 and bool(sample["in_zone"])
				and sample.field and sample.ready and sample.pitch > 1.1)
		if t >= 7.8 and t <= 8.4:
			far_ok = far_ok or (float(sample["open"]) < 0.05 and float(sample["activity"]) < 0.05 and not sample.field and not sample.ready)
		if t >= 9.8:
			reopen_ok = reopen_ok or (float(sample["open"]) > 0.95 and float(sample["activity"]) < 0.05 and sample.field and not sample.ready)
	_ok = near_ok and inside_ok and far_ok and reopen_ok
	print("gate_portal_well_check profile=%s style=%d near_open=%s inside_active=%s far_closed=%s reopen=%s ok=%s" % [
		_gate.portal_profile.resource_path.get_file().get_basename(), _gate.portal_profile.style,
		str(near_ok), str(inside_ok), str(far_ok), str(reopen_ok), str(_ok),
	])
