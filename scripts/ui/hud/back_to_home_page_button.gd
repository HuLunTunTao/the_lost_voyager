extends Control

@onready var win_or_lose_label: Label = $CanvasLayer/win_or_lose_label
@onready var background_color_rect: ColorRect = $CanvasLayer/BackgroundColorRect


func _ready():
	SafeArea.safe_rect_changed.connect(_layout_safe_area)
	_layout_safe_area()
	setup(Global.is_last_game_win)

func _layout_safe_area(_rect: Rect2 = Rect2()) -> void:
	SafeArea.apply_offsets($CanvasLayer/Button, Vector4(-85.09885, -29.75, 85.09885, 29.75))
	SafeArea.apply_offsets(win_or_lose_label, Vector4(30, 27, 314, 115))

func setup(is_win:bool):
	

	if is_win:
		win_or_lose_label.text="胜利！"
	else:
		win_or_lose_label.text="败北！"
	var start_color := Color("#ffffff00")
	var end_color := Color("#89fdb0") if is_win else Color("#f17554")

	background_color_rect.color = start_color
	var tween := get_tree().create_tween()
	tween.tween_property(
		background_color_rect, "color", end_color, 0.3
	).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)

func _on_button_pressed() -> void:
	SceneManager.change_scene("multiplayer_connect_page")
