class_name CombatCensusHud
extends CanvasLayer

## 战场普查 HUD：活单位、弹幕、帧时。挂到任意 Ground 即可，不依赖 Showcase。

const _Census := preload("res://scripts/ground/combat_census.gd")

@export var fps_interval: float = 0.2
@export var census_interval: float = 0.35
## 有 CombatLog 时与其共用开局时钟；空则自 _ready 起算
@export var combat_log_path: NodePath = NodePath("../CombatLog")
## H 切换左上角 overlay；观察相机在场时由它统一处理，此处应关闭
@export var toggle_input_enabled: bool = true
@export var toggle_key: Key = KEY_H

@onready var elapsed_label: Label = $ElapsedLabel
@onready var fps_label: Label = $FpsLabel
@onready var census_label: Label = $CensusLabel
@onready var extra_label: Label = $ExtraLabel

var extra_text: String = "":
	set(value):
		extra_text = value
		_apply_extra()

var _fps_acc: float = 0.0
var _census_acc: float = 0.0
var _fps_band: int = -1
var _last_census := ""
var _started_usec: int = 0
var _last_elapsed_text := ""

var overlay_visible: bool = true:
	set(value):
		if overlay_visible == value:
			return
		overlay_visible = value
		_apply_overlay_visible()


func _ready() -> void:
	SafeArea.safe_rect_changed.connect(_layout_safe_area)
	_layout_safe_area()
	_started_usec = Time.get_ticks_usec()
	layer = maxi(layer, 20)
	_apply_overlay_visible()
	_apply_extra()
	refresh(true)
	call_deferred("_defer_toggle_input_owner")


func _layout_safe_area(_rect: Rect2 = Rect2()) -> void:
	var width_scale := minf(1.0, maxf(0.0, (SafeArea.rect_for(get_viewport()).size.x - 32.0) / 804.0))
	SafeArea.apply_offsets(fps_label, Vector4(16, 8, 640, 120))
	SafeArea.apply_offsets(elapsed_label, Vector4(16, 88, 320, 135))
	SafeArea.apply_offsets(census_label, Vector4(16, 156, 820, 256))
	SafeArea.apply_offsets(extra_label, Vector4(16, 264, 820, 460))
	for label: Control in [fps_label, elapsed_label, census_label, extra_label]:
		label.scale = Vector2.ONE * width_scale


func _defer_toggle_input_owner() -> void:
	var cam := get_viewport().get_camera_2d() if get_viewport() else null
	# 观察相机提供 enter_control。不引用测试脚本，避免把它放进生产全局类。
	if cam != null and cam.has_method("enter_control"):
		toggle_input_enabled = false


func _unhandled_input(event: InputEvent) -> void:
	if not toggle_input_enabled:
		return
	if _is_toggle_key(event):
		toggle_overlay()
		get_viewport().set_input_as_handled()


func _is_toggle_key(event: InputEvent) -> bool:
	return (
		event is InputEventKey
		and event.pressed
		and not event.echo
		and event.keycode == toggle_key
	)


func set_overlay_visible(on: bool) -> void:
	overlay_visible = on


func toggle_overlay() -> bool:
	overlay_visible = not overlay_visible
	return overlay_visible


func _apply_overlay_visible() -> void:
	visible = true
	for label in [elapsed_label, fps_label, census_label, extra_label]:
		if label:
			label.visible = overlay_visible
	if extra_label and overlay_visible:
		extra_label.visible = not extra_text.is_empty()
	set_process(overlay_visible)


func _process(delta: float) -> void:
	if not overlay_visible:
		return
	_fps_acc += delta
	_census_acc += delta
	var force_fps := _fps_acc >= fps_interval
	var force_census := _census_acc >= census_interval
	if force_fps:
		_fps_acc = 0.0
	if force_census:
		_census_acc = 0.0
	if force_fps or force_census:
		refresh(force_census)


func elapsed() -> float:
	var clog := get_node_or_null(combat_log_path) if not combat_log_path.is_empty() else null
	if clog and clog.has_method("elapsed"):
		return float(clog.call("elapsed"))
	return float(Time.get_ticks_usec() - _started_usec) / 1_000_000.0


func refresh(update_census: bool = true) -> void:
	if not is_node_ready():
		return
	_apply_elapsed()
	var snap: Dictionary = _Census.capture(self)
	_apply_fps(snap)
	if not update_census:
		return
	var text := "%s\n%s\n%s" % [
		_Census.format_units(snap),
		_Census.format_ordnance(snap),
		_Census.format_perf(snap),
	]
	if text == _last_census:
		return
	_last_census = text
	if census_label:
		census_label.text = text


func set_extra_text(text: String) -> void:
	extra_text = text


func _apply_elapsed() -> void:
	if elapsed_label == null:
		return
	var text := "%.1fs" % elapsed()
	if text == _last_elapsed_text:
		return
	_last_elapsed_text = text
	elapsed_label.text = text


func _apply_fps(snap: Dictionary) -> void:
	if fps_label == null:
		return
	var fps := float(snap.get("fps", 0.0))
	fps_label.text = "%d FPS" % int(round(fps))
	var band := 0
	if fps >= 50.0:
		band = 2
	elif fps >= 30.0:
		band = 1
	if band == _fps_band:
		return
	_fps_band = band
	if band >= 2:
		fps_label.add_theme_color_override("font_color", Color(0.45, 1.0, 0.42, 1.0))
	elif band == 1:
		fps_label.add_theme_color_override("font_color", Color(1.0, 0.92, 0.28, 1.0))
	else:
		fps_label.add_theme_color_override("font_color", Color(1.0, 0.28, 0.22, 1.0))


func _apply_extra() -> void:
	if extra_label == null:
		return
	extra_label.text = extra_text
	extra_label.visible = overlay_visible and not extra_text.is_empty()
