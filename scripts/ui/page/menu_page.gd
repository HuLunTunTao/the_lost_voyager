extends Control

const MenuEntry := preload("res://scripts/ui/component/menu_entry.gd")
const HIGHLIGHT := Color("#fff0cb")
const RETURNING := &"returning_from_developer"

@onready var canvas: Control = $Content
@onready var top_right: Button = $Content/Stage/TopRight
@onready var _transition: AnimationPlayer = $Transition

var _items: Array[Button] = []
var _leaving := false


func _ready() -> void:
	PlayerInputService.set_base_mode(PlayerInputService.InputMode.UI_PAGE)
	for child in $Content/Stage/MenuScroll/MenuList.get_children():
		if child is MenuEntry:
			_items.append(child)
			if not child.local_action:
				child.pressed.connect(_open_entry.bind(child))
	get_viewport().size_changed.connect(_fit_content)
	SafeArea.safe_rect_changed.connect(_on_safe_rect_changed)
	_fit_content()
	for button in _items + [top_right, $Content/Stage/BottomRight]:
		button.mouse_entered.connect(_highlight.bind(button))
		button.focus_entered.connect(_focus_changed.bind(button, true))
		button.focus_exited.connect(_focus_changed.bind(button, false))


func _on_safe_rect_changed(_rect: Rect2) -> void:
	_fit_content.call_deferred()


func _fit_content() -> void:
	var safe := SafeArea.rect_for(get_viewport())
	var factor := minf(safe.size.x / canvas.size.x, safe.size.y / canvas.size.y)
	canvas.scale = Vector2.ONE * factor
	canvas.position = safe.get_center() - canvas.size * factor * 0.5


func _focus_changed(button: Button, active: bool) -> void:
	if button in _items and button.alignment == HORIZONTAL_ALIGNMENT_LEFT:
		_style_label(button, active)


func _style_label(button: Button, active: bool) -> void:
	if active:
		button.add_theme_font_size_override("font_size", 66)
		button.add_theme_color_override("font_hover_color", HIGHLIGHT)
	else:
		button.remove_theme_font_size_override("font_size")
		button.remove_theme_color_override("font_hover_color")


func _highlight(button: Button) -> void:
	if button in _items and not button.disabled and button.alignment == HORIZONTAL_ALIGNMENT_LEFT and not button.get_viewport().gui_is_dragging():
		button.grab_focus()


func _focus_first() -> void:
	if not is_inside_tree() or _leaving:
		return
	for item in _items:
		if item.visible and not item.disabled:
			item.grab_focus()
			return
	top_right.grab_focus()


func _open_entry(entry: MenuEntry) -> void:
	if not entry.disabled and not entry.target_scene.is_empty():
		_leave_menu(entry.target_scene, -1.0)


func _enter_menu(direction: float) -> void:
	_transition.play(&"enter_left" if direction < 0 else &"enter_right")
	_transition.advance(0)


func _leave_menu(destination: String, direction: float) -> void:
	if _leaving:
		return
	_leaving = true
	_transition.play(&"exit_left" if direction < 0 else &"exit_right")
	await _transition.animation_finished
	var tree := get_tree()
	if destination == "start_page":
		tree.set_meta(RETURNING, true)
	if SceneManager.change_scene(destination) != OK:
		tree.remove_meta(RETURNING)
		_leaving = false
		_enter_menu(direction)


func _input(_event: InputEvent) -> void:
	if _leaving:
		get_viewport().set_input_as_handled()
