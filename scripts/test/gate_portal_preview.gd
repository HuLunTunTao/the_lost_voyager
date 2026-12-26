extends Node2D

## 星门能量面样式预览/录屏场景。
## 用法：
##   godot --path . res://scene/test/gate_portal_preview.tscn -- --mode=gallery
##   godot --path . res://scene/test/gate_portal_preview.tscn -- --mode=single --style=wormhole --profile=qiming_hub
##   godot --path . res://scene/test/gate_portal_preview.tscn -- --mode=compare --style=wormhole（左平滑 / 右像素风）
## 可选：--style=swirling|swirl|texture_vortex|wormhole（或 1..4）
##       --profile=<well_id>（resource/portal_profiles/<well_id>.tres，单门/对比模式生效）
##       --frame=tripod|hexagon|crescent  --loop=N（录屏默认 1 轮；编辑器 F6 默认无限循环）
##       --pixel=0|1  --blocks=64  --levels=0（覆盖 Profile 的像素风格化设置）
## 配合 --write-movie 逐帧录制；时间轴 12 秒一循环：关闭→展开→待机→激活→回落→待机→收起→关闭。

const STYLES: Array[Dictionary] = [
	{
		"key": "swirling",
		"style": GatePortalProfile.Style.SWIRLING,
		"profile": "red_iron_belt",
		"title": "01 Swirling Portal",
		"subtitle": "MIT · 螺旋臂 + 能量云 + 火花 + 开合闪光",
		"note": "开合驱动原生 appear（自带闪光）；调色板与 flow/energy/twist 倍率来自 Profile（当前示例：赤铁矿带）。",
	},
	{
		"key": "swirl",
		"style": GatePortalProfile.Style.SWIRL,
		"profile": "twin_tide",
		"title": "02 swirl portal",
		"subtitle": "CC0 · 噪声贴图旋涡 + 发光边（轻量）",
		"note": "rim_color_source 原版无默认值，由 Profile 的点缀色下发（当前示例：双潮湾）。",
	},
	{
		"key": "texture_vortex",
		"style": GatePortalProfile.Style.TEXTURE_VORTEX,
		"profile": "shattered_rim",
		"title": "04 2D Swirling Vortex Portal",
		"subtitle": "MIT · 星云贴图扭转 + 呼吸 + 滚动",
		"note": "星云贴图 portal_cloud.png + Profile 主色染色（当前示例：碎星边缘）。",
	},
	{
		"key": "wormhole",
		"style": GatePortalProfile.Style.WORMHOLE,
		"profile": "qiming_hub",
		"title": "05 Wormhole / Blackhole",
		"subtitle": "CC0 · 事件视界环 + 湍流 + activity",
		"note": "激活驱动原生 activity；四色调色板映射到深蓝云 / 蓝环 / 亮蓝环 / 青色高光（当前示例：启明港）。",
	},
]
const PROFILE_DIR := "res://resource/portal_profiles/"
const FRAME_SCENES := {
	"tripod": "res://scene/entity/world/jump_gate.tscn",
	"hexagon": "res://scene/entity/world/gate_hexagon.tscn",
	"crescent": "res://scene/entity/world/gate_crescent.tscn",
}
const FRAME_TEXTURES := {
	"tripod": "res://resource/sprite/jump_gate/gate_tripod.png",
	"hexagon": "res://resource/sprite/jump_gate/gate_hexagon.png",
	"crescent": "res://resource/sprite/jump_gate/gate_crescent.png",
}
const FONT_PATH := "res://resource/font/fusion-pixel-12px-monospaced-zh_hans.ttf"
const LOOP_SECONDS := 12.0
const VIEW_SIZE := Vector2(2200.0, 1200.0)
const GALLERY_GATE_DIAMETER := 460.0
const SINGLE_GATE_DIAMETER := 930.0
const COMPARE_GATE_DIAMETER := 780.0

var _font: Font
var _gates: Array[JumpGate] = []
var _tile_labels: PackedStringArray = []
var _mode: String = "gallery"
var _frame_id: String = "tripod"
var _style_key: String = "wormhole"
var _profile_override: String = ""
var _profile_overrides: Dictionary = {}
var _loops: int = 1
var _elapsed: float = 0.0
var _total_time: float = LOOP_SECONDS
var _status_label: Label
var _status_profile: GatePortalProfile
var _timeline_bar: Control
var _timeline_phases: Array[Dictionary] = []
var _done: bool = false
var _capture_times: Array[float] = []
var _capture_out: String = ""


func _ready() -> void:
	if OS.get_environment("AUTOMATED_TEST_MUTE_AUDIO") == "1":
		AudioServer.set_bus_mute(0, true)
	_font = load(FONT_PATH) as Font
	var loops_set := false
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--mode="):
			_mode = arg.trim_prefix("--mode=")
		elif arg.begins_with("--frame="):
			_frame_id = arg.trim_prefix("--frame=")
		elif arg.begins_with("--style="):
			_style_key = arg.trim_prefix("--style=")
		elif arg.begins_with("--profile="):
			_profile_override = arg.trim_prefix("--profile=")
		elif arg.begins_with("--loop="):
			_loops = maxi(1, int(arg.trim_prefix("--loop=")))
			loops_set = true
		elif arg.begins_with("--capture="):
			for part in arg.trim_prefix("--capture=").split(",", false):
				_capture_times.append(float(part))
		elif arg.begins_with("--out="):
			_capture_out = arg.trim_prefix("--out=")
		elif arg.begins_with("--pixel="):
			_profile_overrides["pixelated"] = arg.trim_prefix("--pixel=") != "0"
		elif arg.begins_with("--blocks="):
			_profile_overrides["pixel_blocks"] = clampi(int(arg.trim_prefix("--blocks=")), 8, 512)
		elif arg.begins_with("--levels="):
			_profile_overrides["color_levels"] = clampi(int(arg.trim_prefix("--levels=")), 0, 32)
	if not FRAME_SCENES.has(_frame_id):
		_frame_id = "tripod"
	if not loops_set:
		# 录屏默认只跑一轮；编辑器 F6 手动预览时持续循环，便于观察。
		_loops = 0 if not OS.has_feature("movie") and _capture_times.is_empty() else 1
	_total_time = LOOP_SECONDS * float(_loops) if _loops > 0 else 0.0
	_build_timeline_phases()
	if _mode == "single":
		_build_single()
	elif _mode == "compare":
		_build_compare()
	else:
		_build_gallery()
	_apply_time(0.0)
	if not _capture_times.is_empty():
		_done = true
		_run_captures.call_deferred()


func _process(delta: float) -> void:
	if _done:
		return
	_elapsed += delta
	var loop_time := fmod(_elapsed, LOOP_SECONDS)
	_apply_time(loop_time)
	if _total_time > 0.0 and _elapsed >= _total_time:
		_done = true
		print("gate_portal_preview done mode=%s frame=%s styles=%s loops=%d elapsed=%.2f" % [_mode, _frame_id, str(_tile_labels), _loops, _elapsed])
		get_tree().quit()


func _run_captures() -> void:
	var out_path := _capture_out if not _capture_out.is_empty() else "res://.godot/gate_portal_capture.png"
	DirAccess.make_dir_recursive_absolute(out_path.get_base_dir())
	for index in _capture_times.size():
		var capture_time := _capture_times[index]
		_elapsed = capture_time
		_apply_time(fmod(capture_time, LOOP_SECONDS))
		for frame in 6:
			await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var path := out_path
		if _capture_times.size() > 1:
			path = out_path.get_basename() + "_%d.png" % index
		var image := get_viewport().get_texture().get_image()
		var error := image.save_png(path)
		print("gate_portal_capture mode=%s frame=%s t=%.2f path=%s err=%d size=%s" % [_mode, _frame_id, capture_time, path, error, str(image.get_size())])
	get_tree().quit()


func _build_gallery() -> void:
	_add_label(Vector2(40.0, 20.0), "星门能量面实测  |  4 种样式 · 统一 Profile", 34, Color(0.9, 0.95, 1.0))
	_status_label = _add_label(Vector2(1180.0, 30.0), "", 24, Color(0.55, 0.9, 1.0))
	_status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_status_label.size = Vector2(980.0, 36.0)
	var columns := 2
	var rows := 2
	var grid_top := 80.0
	var cell := Vector2(VIEW_SIZE.x / float(columns), (VIEW_SIZE.y - grid_top) / float(rows))
	for index in STYLES.size():
		var col := index % columns
		var row := index / columns
		var cell_origin := Vector2(float(col) * cell.x, grid_top + float(row) * cell.y)
		var panel := ColorRect.new()
		panel.color = Color(0.025, 0.05, 0.12, 0.34)
		panel.position = cell_origin + Vector2(10.0, 6.0)
		panel.size = cell - Vector2(20.0, 12.0)
		panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
		$UiLayer.add_child(panel)
		var meta: Dictionary = STYLES[index]
		var profile := _make_profile(String(meta["profile"]), _profile_overrides)
		_add_label(cell_origin + Vector2(26.0, 10.0), String(meta["title"]), 25, Color(0.86, 0.94, 1.0))
		_add_label(cell_origin + Vector2(26.0, 40.0), "%s · 配置 %s" % [String(meta["subtitle"]), String(meta["profile"])], 17, Color(0.52, 0.68, 0.86))
		var gate := _spawn_gate(profile, _frame_id, cell_origin + Vector2(cell.x * 0.5, 320.0), GALLERY_GATE_DIAMETER)
		_gates.append(gate)
		_tile_labels.append("%s:%s" % [String(meta["key"]), String(meta["profile"])])
		if _status_profile == null:
			_status_profile = profile


func _build_single() -> void:
	var meta: Dictionary = _style_meta(_style_key)
	var profile_name := _profile_override if not _profile_override.is_empty() else String(meta["profile"])
	var profile := _make_profile(profile_name, _profile_overrides)
	_status_profile = profile
	_add_label(Vector2(60.0, 28.0), "星门能量面实测  |  %s  |  %s" % [String(meta["title"]), profile_name], 38, Color(0.9, 0.95, 1.0))
	_add_label(Vector2(62.0, 82.0), String(meta["subtitle"]), 22, Color(0.55, 0.78, 0.95))
	_status_label = _add_label(Vector2(1100.0, 40.0), "", 26, Color(0.55, 0.9, 1.0))
	_status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_status_label.size = Vector2(1040.0, 40.0)
	var gate := _spawn_gate(profile, _frame_id, Vector2(1100.0, 590.0), SINGLE_GATE_DIAMETER)
	_gates.append(gate)
	_tile_labels.append("%s:%s" % [String(meta["key"]), profile_name])
	var note := _add_label(Vector2(62.0, 1082.0), String(meta["note"]), 19, Color(0.62, 0.72, 0.86))
	note.size = Vector2(2076.0, 28.0)
	_add_timeline_bar()


func _build_compare() -> void:
	var meta: Dictionary = _style_meta(_style_key)
	var profile_name := _profile_override if not _profile_override.is_empty() else String(meta["profile"])
	var pixel_profile := _make_profile(profile_name, _profile_overrides)
	var smooth_profile := _make_profile(profile_name, _profile_overrides)
	smooth_profile.pixelated = false
	_status_profile = pixel_profile
	_add_label(Vector2(60.0, 28.0), "平滑 vs 像素风格化  |  %s  |  %s" % [String(meta["title"]), profile_name], 34, Color(0.9, 0.95, 1.0))
	_add_label(Vector2(62.0, 76.0), String(meta["subtitle"]), 22, Color(0.55, 0.78, 0.95))
	_status_label = _add_label(Vector2(1100.0, 36.0), "", 24, Color(0.55, 0.9, 1.0))
	_status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_status_label.size = Vector2(1040.0, 40.0)
	_add_label(Vector2(492.0, 150.0), "平滑渲染（原版）", 28, Color(0.75, 0.82, 0.92))
	_add_label(Vector2(1452.0, 150.0), "像素风格化 · %d 块" % pixel_profile.pixel_blocks, 28, Color(0.55, 0.92, 1.0))
	var smooth_gate := _spawn_gate(smooth_profile, _frame_id, Vector2(600.0, 640.0), COMPARE_GATE_DIAMETER)
	_gates.append(smooth_gate)
	_tile_labels.append("%s:%s:smooth" % [String(meta["key"]), profile_name])
	var pixel_gate := _spawn_gate(pixel_profile, _frame_id, Vector2(1600.0, 640.0), COMPARE_GATE_DIAMETER)
	_gates.append(pixel_gate)
	_tile_labels.append("%s:%s:pixel" % [String(meta["key"]), profile_name])
	var note := _add_label(Vector2(62.0, 1082.0), "像素风格化：按像素块中心采样并可选量化颜色；Profile 里关闭 pixelated 即恢复原版平滑渲染。", 19, Color(0.62, 0.72, 0.86))
	note.size = Vector2(2076.0, 28.0)
	_add_timeline_bar()


func _add_timeline_bar() -> void:
	_timeline_bar = Control.new()
	_timeline_bar.position = Vector2(60.0, 1120.0)
	_timeline_bar.size = Vector2(2080.0, 52.0)
	_timeline_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_timeline_bar.draw.connect(_draw_timeline)
	$UiLayer.add_child(_timeline_bar)


func _style_meta(key: String) -> Dictionary:
	for meta in STYLES:
		if String(meta["key"]) == key or str(meta["style"]) == key:
			return meta
	for index in STYLES.size():
		if key == str(index + 1):
			return STYLES[index]
	return STYLES[STYLES.size() - 1]


func _make_profile(profile_name: String, overrides: Dictionary) -> GatePortalProfile:
	var source := load(PROFILE_DIR + profile_name + ".tres") as GatePortalProfile
	if source == null:
		push_warning("gate_portal_preview: missing profile " + profile_name)
		source = GatePortalProfile.new()
	var profile := source.duplicate() as GatePortalProfile
	for key: String in overrides:
		profile.set(key, overrides[key])
	return profile


func _spawn_gate(profile: GatePortalProfile, frame_id: String, center: Vector2, diameter: float) -> JumpGate:
	var scene := load(String(FRAME_SCENES[frame_id])) as PackedScene
	var gate := scene.instantiate() as JumpGate
	gate.portal_profile = profile
	gate.position = center
	gate.set_process(false)
	var frame := gate.get_node_or_null("Frame") as Sprite2D
	if frame != null:
		var texture := load(String(FRAME_TEXTURES[frame_id])) as Texture2D
		var texture_width := float(texture.get_width()) if texture != null else 1254.0
		frame.scale *= diameter / (texture_width * absf(frame.scale.x))
	gate.set_portal_preview(0.0, 0.0, true)
	$Gates.add_child(gate)
	# 预览里不需要世界名牌，避免压住格子标题。
	var name_label := gate.get_node_or_null("GateLabel") as Label
	if name_label != null:
		name_label.visible = false
	return gate


func _add_label(pos: Vector2, text: String, font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.position = pos
	label.add_theme_font_override("font", _font)
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	$UiLayer.add_child(label)
	return label


func _build_timeline_phases() -> void:
	_timeline_phases = [
		{"start": 0.0, "end": 0.7, "name": "关闭", "color": Color(0.16, 0.22, 0.34)},
		{"start": 0.7, "end": 1.5, "name": "展开", "color": Color(0.9, 0.62, 0.25)},
		{"start": 1.5, "end": 5.5, "name": "待机", "color": Color(0.22, 0.45, 0.8)},
		{"start": 5.5, "end": 6.3, "name": "激活", "color": Color(0.3, 0.82, 0.95)},
		{"start": 6.3, "end": 8.3, "name": "跃迁增强", "color": Color(0.3, 0.82, 0.95)},
		{"start": 8.3, "end": 9.3, "name": "回落", "color": Color(0.26, 0.62, 0.85)},
		{"start": 9.3, "end": 10.3, "name": "待机", "color": Color(0.22, 0.45, 0.8)},
		{"start": 10.3, "end": 11.1, "name": "收起", "color": Color(0.9, 0.62, 0.25)},
		{"start": 11.1, "end": 12.0, "name": "关闭", "color": Color(0.16, 0.22, 0.34)},
	]


func _timeline_at(t: float) -> Dictionary:
	var open := 0.0
	if t < 0.7:
		open = 0.0
	elif t < 1.5:
		open = smoothstep(0.7, 1.5, t)
	elif t < 10.3:
		open = 1.0
	elif t < 11.1:
		open = 1.0 - smoothstep(10.3, 11.1, t)
	else:
		open = 0.0
	var activity := 0.0
	if t < 5.5:
		activity = 0.0
	elif t < 6.3:
		activity = smoothstep(5.5, 6.3, t)
	elif t < 8.3:
		activity = 1.0
	elif t < 9.3:
		activity = 1.0 - smoothstep(8.3, 9.3, t)
	else:
		activity = 0.0
	var phase_name := "关闭"
	for phase in _timeline_phases:
		if t >= float(phase["start"]) and t < float(phase["end"]):
			phase_name = String(phase["name"])
			break
	return {"open": open, "activity": activity, "phase": phase_name}


func _pixel_description(profile: GatePortalProfile) -> String:
	if profile == null or not profile.pixelated or profile.pixel_blocks <= 0:
		return "平滑渲染"
	var text := "像素 %d 块" % profile.pixel_blocks
	if profile.color_levels >= 2:
		text += " · 量化 %d 级" % profile.color_levels
	return text


func _apply_time(t: float) -> void:
	var state := _timeline_at(t)
	for gate in _gates:
		if is_instance_valid(gate):
			gate.set_portal_preview(float(state["open"]), float(state["activity"]), true)
	if _status_label != null:
		var pixel_text := _pixel_description(_status_profile)
		if _mode == "compare":
			pixel_text = "平滑 vs %s" % pixel_text
		_status_label.text = "阶段 %s   开合 %d%%   激活 %d%%   %.1fs / %.1fs   %s" % [
			String(state["phase"]), int(round(float(state["open"]) * 100.0)),
			int(round(float(state["activity"]) * 100.0)), t, LOOP_SECONDS, pixel_text,
		]
	if _timeline_bar != null:
		_timeline_bar.queue_redraw()


func _draw_timeline() -> void:
	if _timeline_bar == null:
		return
	var width := _timeline_bar.size.x
	var bar_top := 22.0
	var bar_height := 16.0
	for phase in _timeline_phases:
		var x0 := width * float(phase["start"]) / LOOP_SECONDS
		var x1 := width * float(phase["end"]) / LOOP_SECONDS
		_timeline_bar.draw_rect(Rect2(x0 + 1.0, bar_top, x1 - x0 - 2.0, bar_height), phase["color"], true)
		var label := String(phase["name"])
		var text_width := _font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, 16).x
		_timeline_bar.draw_string(_font, Vector2((x0 + x1 - text_width) * 0.5, 14.0), label, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, Color(0.72, 0.82, 0.94))
	var loop_time := fmod(_elapsed, LOOP_SECONDS)
	var playhead_x := width * loop_time / LOOP_SECONDS
	_timeline_bar.draw_rect(Rect2(playhead_x - 2.0, bar_top - 6.0, 4.0, bar_height + 12.0), Color(1.0, 1.0, 1.0, 0.95), true)
