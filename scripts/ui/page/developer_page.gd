extends "res://scripts/ui/page/menu_page.gd"


func _ready() -> void:
	super()
	top_right.pressed.connect(_on_back_pressed)
	_enter_menu(1.0)
	_focus_first.call_deferred()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed(&"ui_cancel") and not event.is_echo():
		get_viewport().set_input_as_handled()
		_on_back_pressed()


func _on_back_pressed() -> void:
	_leave_menu("start_page", 1.0)
