class_name DialoguePanel
extends Control

## 二次元风格分支对话面板：左侧展示人物立绘与档案，右侧展示台词与分支按钮。

const UI_FONT: Font = preload("res://resource/font/fusion-pixel-12px-monospaced-zh_hans.ttf")

## Canonical identity for authored speakers; anonymous dialogue leaves this empty.
var speaker_person_id := ""
var _speaker_name: String = ""
var _speaker_title: String = ""
var _mood_tag: String = ""
var _accent_color: Color = Color(0.4, 0.88, 1.0, 1.0)
var _portrait_tint: Color = Color.WHITE
var _body_text: String = ""
var _choices: Array[Dictionary] = []

@onready var _frame: PanelContainer = $Frame
@onready var _profile: PanelContainer = $Frame/Layout/Columns/Profile
@onready var _portrait: TextureRect = $Frame/Layout/Columns/Profile/Column/Portrait
@onready var _name_label: Label = $Frame/Layout/Columns/Profile/Column/Name
@onready var _title_label: Label = $Frame/Layout/Columns/Profile/Column/Title
@onready var _mood_label: Label = $Frame/Layout/Columns/Profile/Column/Mood
@onready var _body_label: Label = $Frame/Layout/Columns/Content/Body
@onready var _choices_box: VBoxContainer = $Frame/Layout/Columns/Content/Choices
@onready var _accent_line: ColorRect = $Frame/Layout/AccentLine
@onready var _divider: ColorRect = $Frame/Layout/Columns/Divider


func setup(
		speaker_name: String,
		speaker_title: String,
		mood_tag: String,
		accent_color: Color,
		portrait_tint: Color,
		body_text: String,
		choices: Array[Dictionary]
	) -> void:
	_speaker_name = speaker_name
	_speaker_title = speaker_title
	_mood_tag = mood_tag
	_accent_color = accent_color
	_portrait_tint = portrait_tint
	_body_text = body_text
	_choices = choices


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	process_mode = Node.PROCESS_MODE_ALWAYS
	SafeArea.safe_rect_changed.connect(_layout_frame)
	_layout_frame()
	_apply_identity()
	_apply_accent()
	_build_choices()
	_focus_first_choice.call_deferred()


func _layout_frame(_rect: Rect2 = Rect2()) -> void:
	var safe := SafeArea.rect_for(get_viewport())
	var half_width := clampf(safe.size.x * 0.5 - 32.0, 0.0, 880.0)
	SafeArea.apply_offsets(_frame, Vector4(-half_width, -minf(580.0, safe.size.y - 24.0), half_width, -40))


func _apply_identity() -> void:
	_name_label.text = _speaker_name
	_title_label.text = _speaker_title
	_mood_label.text = "[%s]" % _mood_tag
	_mood_label.visible = not _mood_tag.is_empty()
	_body_label.text = _body_text
	_portrait.modulate = _portrait_tint


func _apply_accent() -> void:
	var frame_style := _frame.get_theme_stylebox("panel").duplicate() as StyleBoxFlat
	frame_style.border_color = _accent_color
	_frame.add_theme_stylebox_override("panel", frame_style)
	var profile_style := _profile.get_theme_stylebox("panel").duplicate() as StyleBoxFlat
	profile_style.border_color = _accent_color
	_profile.add_theme_stylebox_override("panel", profile_style)
	_accent_line.color = _accent_color
	_divider.color = _accent_color.darkened(0.45)
	_name_label.add_theme_color_override("font_color", _accent_color)


func _build_choices() -> void:
	for child in _choices_box.get_children():
		child.queue_free()
	for index in _choices.size():
		var choice: Dictionary = _choices[index]
		var button := Button.new()
		button.name = "Choice%d" % index
		button.text = String(choice.get("text", "继续"))
		button.custom_minimum_size = Vector2(0.0, 62.0)
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button.clip_text = true
		button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		button.add_theme_font_override("font", UI_FONT)
		button.add_theme_font_size_override("font_size", 25)
		button.add_theme_color_override("font_color", Color(0.88, 0.92, 0.98, 1.0))
		button.add_theme_color_override("font_hover_color", Color(1.0, 0.97, 0.90, 1.0))
		button.add_theme_color_override("font_focus_color", Color(1.0, 0.97, 0.90, 1.0))
		button.add_theme_color_override("font_pressed_color", Color(1.0, 0.97, 0.90, 1.0))
		_style_choice(button)
		var callback: Variant = choice.get("callback")
		if callback is Callable:
			button.pressed.connect(callback)
		_choices_box.add_child(button)


func _style_choice(button: Button) -> void:
	var normal_bg := Color(0.068, 0.115, 0.18, 1.0)
	button.add_theme_stylebox_override(
		"normal", _choice_style(normal_bg, _accent_color.darkened(0.55), 1)
	)
	button.add_theme_stylebox_override(
		"hover", _choice_style(normal_bg.lerp(_accent_color, 0.16), _accent_color, 2)
	)
	button.add_theme_stylebox_override(
		"pressed", _choice_style(normal_bg.lerp(_accent_color, 0.26), _accent_color, 2)
	)
	var focus := StyleBoxFlat.new()
	focus.draw_center = false
	focus.set_border_width_all(2)
	focus.border_color = _accent_color
	focus.set_corner_radius_all(8)
	button.add_theme_stylebox_override("focus", focus)


func _choice_style(bg_color: Color, border_color: Color, left_width: int) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = bg_color
	style.border_color = border_color
	style.set_border_width_all(1)
	style.border_width_left = left_width
	style.set_corner_radius_all(8)
	style.content_margin_left = 22.0
	style.content_margin_right = 18.0
	style.content_margin_top = 10.0
	style.content_margin_bottom = 10.0
	return style


func _focus_first_choice() -> void:
	if not is_inside_tree() or _choices_box.get_child_count() == 0:
		return
	var first := _choices_box.get_child(0) as Control
	if first and first.is_visible_in_tree():
		first.grab_focus()
