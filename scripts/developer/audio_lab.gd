extends ColorRect

const CUES := {
	&"cannon": "机炮", &"heavy": "重炮", &"plasma": "等离子", &"laser": "激光", &"missile": "导弹", &"melee": "近战",
	&"metal": "装甲", &"shield": "护盾", &"break": "破盾", &"hurt": "受击", &"burst": "弹头爆炸", &"ship": "舰毁",
}
const GATE := {&"gate_open": "展开", &"field": "能量场", &"gate_ready": "就绪", &"gate_transit": "穿越", &"gate_arrival": "抵达", &"gate_close": "收起"}
const TRACKS := {
	&"home": "主菜单", &"orbit": "巡航", &"battle": "交战", &"surge": "激战",
	&"boss": "首领战", &"victory": "胜利", &"defeat": "失败", &"": "停止音乐",
}
const UI := {&"tick": "悬停", &"click": "确认", &"back": "返回", &"error": "错误", &"reward": "奖励"}
const CYAN := Color("68d6ef")
@onready var engine := $Board/Cards/Left/Engine
@onready var samples := $Board/Cards/Right/Samples
@onready var radar := $Board/Cards/Left/Engine/Radar
@onready var probe := $Probe
var power: HSlider
var distance: HSlider
var pitch: HSlider
var mode := ""
var field_on := false
var elapsed := 0.0
var fleet: Array[Node2D] = []

class TestEngine extends Node2D:
	var audio_power := 0.7
	var brake_strength := 0.0
	var loadout: Resource



func _ready() -> void:
	PlayerInputService.set_base_mode(PlayerInputService.InputMode.UI_PAGE)
	$Board/Top/Back.pressed.connect(_back)
	$Board/Top/Stop.pressed.connect(_stop)
	radar.draw.connect(_radar)
	power = _slider("推力 %", 0, 100, 80)
	distance = _slider("左右位置", -2500, 2500, 0)
	pitch = _slider("音高 %", 55, 135, 100)
	_grid(engine, {"hold": "持续推进", "pulse": "快速点按", "fly": "高速掠过", "fleet": "200 架编队", "old": "旧版对照", "": "关闭引擎"}, 2, _mode)
	_heading("02   武器、命中与爆炸")
	_grid(samples, CUES, 4, _shot)
	_heading("03   星门")
	_grid(samples, GATE, 6, _gate)
	_heading("04   界面反馈")
	_grid(samples, UI, 5, AudioManager.play_ui)
	_heading("05   动态配乐")
	_grid(samples, TRACKS, 4, _music)
	SafeArea.safe_rect_changed.connect(_layout)
	_layout.call_deferred(SafeArea.rect_for(get_viewport()))


func _layout(rect: Rect2) -> void:
	var board := $Board as Control
	board.size = board.get_combined_minimum_size().max(Vector2(1930, 1010))
	var fit := (rect.size - Vector2(64, 48)) / board.size
	board.scale = Vector2.ONE * minf(fit.x, fit.y)
	board.position = rect.get_center() - board.size * board.scale * 0.5


func _heading(title: String) -> void:
	var label := Label.new()
	label.text = title
	label.add_theme_font_size_override("font_size", 32)
	samples.add_child(label)


func _grid(parent: Control, items: Dictionary, columns: int, action: Callable) -> void:
	var grid := GridContainer.new()
	grid.columns = columns
	grid.add_theme_constant_override("h_separation", 14)
	grid.add_theme_constant_override("v_separation", 14)
	parent.add_child(grid)
	for key in items:
		var button := Button.new()
		button.text = items[key]
		button.set_meta(&"silent", true)
		button.custom_minimum_size.y = 64
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.pressed.connect(action.bind(key))
		grid.add_child(button)


func _slider(title: String, low: int, high: int, initial: int) -> HSlider:
	var row := HBoxContainer.new()
	var label := Label.new()
	var slider := HSlider.new()
	slider.min_value = low
	slider.max_value = high
	slider.step = 1
	slider.custom_minimum_size = Vector2(0, 58)
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.custom_minimum_size.x = 232
	var update := func(v: float) -> void: label.text = "%s   %d" % [title, int(v)]
	slider.value_changed.connect(update)
	slider.value = initial
	update.call(initial)
	row.add_child(label)
	row.add_child(slider)
	engine.add_child(row)
	return slider


func _mode(next: String) -> void:
	$Legacy.stop()
	for ship in fleet:
		JetAudio.release_owner(ship)
		ship.queue_free()
	fleet.clear()
	if next == "old":
		$Legacy.play()
	if next == "fleet":
		for i in 200:
			var ship := TestEngine.new()
			add_child(ship)
			ship.position = Vector2.from_angle(i * 2.4) * (120 + i * 10)
			fleet.append(ship)
			JetAudio.sync_thrust(ship, true)
	mode = next
	elapsed = 0.0


func _exit_tree() -> void:
	for ship in fleet:
		JetAudio.release_owner(ship)


func _shot(key: StringName) -> void:
	AudioManager.play_world(key, probe.global_position)


func _gate(key: StringName) -> void:
	if key == &"field":
		field_on = not field_on
		return
	if key == &"gate_open" or key == &"gate_close":
		field_on = key == &"gate_open"
	AudioManager.play_world(key, probe.global_position, key in [&"gate_ready", &"gate_transit", &"gate_arrival"])


func _music(key: StringName) -> void:
	AudioManager.music.select(key, 0.8)


func _stop() -> void:
	field_on = false
	_mode("")
	AudioManager.world.bind_scene(self)
	AudioManager.music.select(&"", 0.06)
	for voice in AudioManager.ui_pool:
		voice.stop()


func _back() -> void:
	SceneManager.change_scene("developer_page")


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed(&"ui_cancel"):
		_back()


func _process(delta: float) -> void:
	elapsed += delta
	var world := AudioManager.world
	var on := mode in ["hold", "pulse", "fly"] and (mode != "pulse" or fmod(elapsed, 0.24) < 0.14)
	var x := distance.value
	if mode == "fly":
		x = -2400.0 + elapsed * 1600.0
		if elapsed >= 3.0:
			_mode("")
	probe.position = Vector2(x, 90 if mode == "fly" else 0)
	world.mix_field(probe.global_position, Vector2(1.0, power.value / 100.0) if field_on else Vector2.ZERO, delta)
	world.preview = probe
	world.preview_power = power.value / 100.0 if on else 0.0
	world.preview_pitch = pitch.value / 100.0
	radar.queue_redraw()
	var count := 1 if $Legacy.playing else 0
	for voice in [world.field] + world.shots + world.engines + world.layers + AudioManager.ui_pool + AudioManager.music.decks:
		if voice.playing:
			count += 1
	var current: StringName = AudioManager.music.state
	$Board/Status.text = "声源位置  %d     /     活跃声源  %d     /     配乐  %s     /     %s" % [
		x, count, TRACKS.get(current, "无") if current else "无",
		"总线已静音" if AudioServer.is_bus_mute(0) else AudioServer.get_driver_name()]


func _radar() -> void:
	var origin: Vector2 = radar.size / 2
	var grid := Color("244966")
	for i in range(1, 5):
		radar.draw_arc(origin, origin.y * 0.225 * i, 0, TAU, 96, grid, 2, true)
	radar.draw_line(Vector2(0, origin.y), Vector2(radar.size.x, origin.y), grid, 2)
	radar.draw_line(Vector2(origin.x, 0), Vector2(origin.x, radar.size.y), grid, 2)
	radar.draw_colored_polygon(PackedVector2Array([origin+Vector2(0,-18),origin+Vector2(-12,12),origin+Vector2(12,12)]), CYAN)
	for ship in fleet:
		radar.draw_circle(origin + ship.position * (origin.y / 2500.0), 2.5, Color("ffbf6c"))
	var spot: Vector2 = origin + probe.position * (origin.x / 2600.0)
	radar.draw_circle(spot, 10, Color("ffbf6c") if mode else Color("818e9e"))
