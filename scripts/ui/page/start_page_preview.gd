extends "res://scripts/ui/page/start_page.gd"

## 在编辑器中选择 F6 首次展示的主页方案。运行中可直接按对应数字。
@export_enum("透视菜单:2", "消失点:5", "片头字幕:7", "非对称分栏:6") var design: int = 6

const GOLD := Color("#ffd477")
const ICE := Color("#91cfe7")
const PAPER := Color("#f2f6ff")
const MUTED := Color("#9eb5ca")

const DESIGNS := [2, 5, 7, 6]
const NAMES := {2: "透视菜单", 5: "消失点", 7: "片头字幕", 6: "非对称分栏"}
const TILT := preload("res://resource/shader/ui/menu_perspective.gdshader")

@onready var title: Label = $Content/Stage/Branding/Title
@onready var english: Label = $Content/Stage/Branding/Eyebrow
@onready var prologue: Label = $Content/Prologue
@onready var selector: Button = $Content/Selector
var _hover: Button
var _intro: Tween
var _move: Tween
var _front := 0
var _clock := 0.0


func _present() -> void:
	canvas.draw.connect(_draw_details)
	for button in _items + [top_right]:
		button.mouse_exited.connect(_highlight.bind(null))
	if get_tree().has_meta(&"preview_split_once"):
		get_tree().remove_meta(&"preview_split_once")
		design = 6
	_show_design(design)


func _highlight(button: Button) -> void:
	super(button)
	_hover = button
	canvas.queue_redraw()


func _focus_changed(button: Button, active: bool) -> void:
	super(button, active)
	canvas.queue_redraw()


func _on_next_pressed() -> void:
	_show_design(DESIGNS[(DESIGNS.find(design) + 1) % DESIGNS.size()])


func _input(event: InputEvent) -> void:
	if _leaving:
		super(event)
		return
	if event is InputEventKey and event.pressed and not event.echo and _shortcut(event.keycode):
		get_viewport().set_input_as_handled()
		return
	if _intro_player.is_playing():
		super(event)
		return
	if _intro and _intro.is_running() and event.is_pressed():
		_intro.custom_step(10.0)
		get_viewport().set_input_as_handled()
		return
	if design == 2 and (get_viewport().gui_get_focus_owner() as Button) in _items:
		var step := int(event.is_action_pressed("ui_up")) - int(event.is_action_pressed("ui_down"))
		if step != 0:
			_front = posmod(_front + step, _items.size())
			_items[_front].grab_focus()
			_depth_rows(true)
			get_viewport().set_input_as_handled()


func _shortcut(code: Key) -> bool:
	var key := code - KEY_0
	if key in DESIGNS:
		_show_design(key)
	elif code == KEY_R:
		_show_design(design)
	elif code == KEY_H:
		selector.visible = not selector.visible
	else:
		return false
	return true


func _tilt(node: Control, slope: float) -> void:
	var material := ShaderMaterial.new()
	material.shader = TILT
	material.set_shader_parameter("center", node.size * 0.5)
	material.set_shader_parameter("slope", slope)
	node.material = material


func _show_design(value: int) -> void:
	if _intro_player.is_playing():
		_finish_intro()
	if _intro:
		_intro.kill()
	if _move:
		_move.kill()
	if value == 6 and design != 6:
		# 其他构图仅供对比，重新实例化以恢复编辑器中的原始布局。
		get_tree().set_meta(&"preview_split_once", true)
		get_tree().reload_current_scene.call_deferred()
		return
	design = value
	$Content/Stage/MenuScroll.visible = design == 6
	$Content/Stage/Branding/Eyebrow/SignalLine.visible = design == 6
	_front = 0
	_clock = 0
	_items.clear()
	resume.visible = design == 6 or not resume.disabled
	if resume.visible:
		_items.append(resume)
	_items.append_array([start, arcade])
	if design == 2:
		_items.append(top_right)
	selector.text = "0%d  /  %s  〉" % [design, NAMES[design]]
	_place(selector, Rect2(42, 28, 320, 80), 26, MUTED)
	if design == 6:
		(start if resume.disabled else resume).grab_focus()
		_split_intro()
		set_process(false)
		return
	_place(developer, Rect2(1890, 1080, 260, 90), 28, MUTED)
	_place(top_right, Rect2(1960, 28, 180, 90), 34, ICE)
	_place($Content/SaveFeedback, Rect2(380, 1050, 1440, 116), 26, GOLD)
	_place($Content/Version, Rect2(80, 1090, 200, 70), 24, MUTED)
	$Content/Stage/Branding.position = Vector2.ZERO
	for item in [resume, start, arcade]:
		if item.get_parent() != canvas:
			item.reparent(canvas)
		item.get_node("Description").hide()
		item.theme_type_variation = &"MenuAction"
		item.clip_text = false
	$Content/Version.visible = design == 6
	prologue.visible = design in [6, 7]
	title.text = "星海浮生记"
	english.text = "T H E   L O S T   V O Y A G E R"
	(start if resume.disabled else resume).grab_focus()
	match design:
		2:
			_place(english, Rect2(350, 104, 1500, 70), 32, ICE)
			_place(title, Rect2(300, 172, 1600, 204), 152, PAPER)
			_tilt(title, 0.0013)
			_depth_rows(false)
		5:
			_place(title, Rect2(300, 126, 1600, 190), 144, PAPER)
			_place(english, Rect2(300, 317, 1600, 60), 32, ICE)
			for i in _items.size():
				var y := 655 + i * 136
				_place(_items[i], Rect2(790, y, 620, 118), 60 if i == 0 else 46, PAPER)
		7:
			_cinematic()
	set_process(design in [5, 6, 7])
	canvas.queue_redraw()


func _depth_rows(animate: bool) -> void:
	if _move:
		_move.kill()
	if animate:
		_move = create_tween().set_parallel().set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	for i in _items.size():
		var button := _items[i]
		var depth := posmod(i - _front, _items.size())
		var y: float = [927, 712, 555, 435][depth]
		var zoom: float = [1.0, 0.78, 0.61, 0.48][depth]
		if not animate:
			_place(button, Rect2(600, 0, 1000, 180), 104, PAPER)
			_tilt(button, 0.0021)
		button.add_theme_color_override("font_color", PAPER.lerp(MUTED, depth * 0.27))
		button.modulate.a = 1.0
		if animate:
			# 循环端点淡入，避免穿过其他行的文字。
			if absf(button.position.y + 90 - y) > 300:
				button.position.y = y - 90
				button.scale = Vector2.ONE * zoom
				_move.tween_property(button, "modulate:a", 1.0, 0.24).from(0.0)
				continue
			_move.tween_property(button, "position:y", y - 90, 0.28)
			_move.tween_property(button, "scale", Vector2.ONE * zoom, 0.28)
		else:
			button.position.y = y - 90
			button.scale = Vector2.ONE * zoom


func _cinematic() -> void:
	_begin_prologue()
	_place(title, Rect2(100, 335, 2000, 265), 204, PAPER)
	_place(english, Rect2(300, 615, 1600, 72), 40, PAPER)
	_intro.tween_property(title, "scale", Vector2.ONE, 1.18).from(Vector2.ONE * 0.55).set_delay(1.64).set_ease(Tween.EASE_OUT)
	for node: Control in [title, english, top_right, developer]:
		_fade_in(node, 1.64 if node == title else 2.1, 0.8)
	for i in _items.size():
		var x := 1100.0 + (i - (_items.size() - 1) * 0.5) * 402.0
		_place(_items[i], Rect2(x - 180, 825, 360, 120), 46, PAPER)
		_fade_in(_items[i], 2.48 + i * 0.1, 0.45)


func _process(delta: float) -> void:
	if design in [6, 7] and not _intro.is_running():
		set_process(false)
	_clock += delta
	canvas.queue_redraw()


func _draw_details() -> void:
	var selected := _hover if _hover in _items else get_viewport().gui_get_focus_owner() as Button
	if design == 5:
		var origin := Vector2(1100, 460)
		# 复用背景的点状语言，在透视线外侧缓慢向外扩散。
		for i in 112:
			var direction := Vector2.from_angle(i * 2.39996)
			var t := fmod(i * 0.75487766 + _clock * 0.056, 1.0)
			var point := origin + direction * (44 + 1230 * t * t)
			var opacity := sin(t * PI) * 0.6
			canvas.draw_line(point, point + direction * (2 + 16 * t * t), Color(ICE, opacity), 1.6, true)
		for sign_x in [-1, 1]:
			var ray := Vector2(842 * sign_x, 740)
			canvas.draw_line(origin, origin + ray, Color(ICE, 0.32), 2, true)
			for i in 14:
				var distance := pow(fmod(i / 14.0 + _clock * 0.075, 1.0), 2.0)
				var point := origin + ray * distance
				canvas.draw_line(point, point + Vector2(sign_x * 55 * distance, 0), Color(ICE, distance * 0.66), 2, true)
		if selected in _items:
			var y: float = selected.get_rect().get_center().y
			for side in [-1, 1]:
				canvas.draw_line(Vector2(1100 + side * 174, y), Vector2(1100 + side * 252, y), GOLD, 3)
	elif design == 7 and selected in _items:
		var center: Vector2 = selected.get_rect().get_center() + Vector2(0, 56)
		canvas.draw_line(center - Vector2(58, 0), center + Vector2(58, 0), Color(GOLD, selected.modulate.a), 3)


func _place(node: Control, rect: Rect2, font_size: int, color: Color) -> void:
	node.add_theme_font_size_override("font_size", font_size)
	node.add_theme_color_override("font_color", color)
	node.position = rect.position
	node.size = rect.size
	node.pivot_offset = node.size * 0.5
	node.scale = Vector2.ONE
	node.modulate = Color.WHITE
	node.material = null
	if node is Button:
		node.alignment = HORIZONTAL_ALIGNMENT_CENTER
		node.remove_theme_font_override("font")
		for state in ["font_hover_color", "font_pressed_color", "font_focus_color"]:
			node.add_theme_color_override(state, GOLD)


func _begin_prologue() -> void:
	prologue.show()
	_place(prologue, Rect2(100, 530, 2000, 140), 48, ICE)
	_intro = create_tween().set_parallel().set_trans(Tween.TRANS_SINE)
	_intro.tween_property(prologue, "modulate:a", 1.0, 0.38).from(0.0)
	_intro.tween_property(prologue, "modulate:a", 0.0, 0.44).set_delay(1.22)


func _fade_in(node: Control, delay: float, duration: float) -> void:
	node.modulate.a = 0.0
	_intro.tween_property(node, "modulate:a", 1.0, duration).set_delay(delay)
