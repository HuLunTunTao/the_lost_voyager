extends Control

const StartPage := preload("res://scripts/ui/page/start_page.gd")

@onready var _prompt: Label = $Poster/SafeContent/Prompt
var _pulse: Tween


func _ready() -> void:
	PlayerInputService.set_base_mode(PlayerInputService.InputMode.UI_PAGE)
	set_process_input(false)


func _process(_delta: float) -> void:
	# 主菜单已由 SceneManager 预载，剩余的是跨帧特效预热。
	if not VfxPrewarm.is_prewarm_complete():
		return
	set_process(false)
	if StartPage.is_showcase_run():
		_enter_menu()
		return
	_prompt.text = "点击屏幕进入"
	_pulse = create_tween().set_loops().set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_pulse.tween_property(_prompt, "modulate:a", 0.3, 1.2)
	_pulse.tween_property(_prompt, "modulate:a", 1.0, 1.2)
	set_process_input(true)


func _input(event: InputEvent) -> void:
	if not event.is_pressed() or event.is_echo():
		return
	var clicked: bool = event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT
	if not (clicked or event is InputEventScreenTouch or event.is_action_pressed(&"ui_accept")):
		return
	if (clicked or event is InputEventScreenTouch) and not SafeArea.rect_for(get_viewport()).has_point(event.position):
		return
	get_viewport().set_input_as_handled()
	set_process_input(false)
	if _pulse and _pulse.is_valid():
		_pulse.kill()
	_enter_menu()


func _enter_menu() -> void:
	await create_tween().tween_property($Poster, "modulate:a", 0.0, 0.35).finished
	if SceneManager.change_scene("start_page") != OK:
		$Poster.modulate.a = 1.0
		_prompt.modulate.a = 1.0
		_prompt.text = "加载失败，点击重试"
		set_process_input(true)
