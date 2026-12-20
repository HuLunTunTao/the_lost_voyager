extends Control


func _ready() -> void:
	PlayerInputService.set_base_mode(PlayerInputService.InputMode.UI_PAGE)
	var rpg_button := get_node_or_null("Content/RpgButton") as Button
	if rpg_button != null:
		rpg_button.grab_focus()


func _on_challenge_pressed() -> void:
	SceneManager.change_scene("recruitment_ground")


func _on_rpg_pressed() -> void:
	RpgSession.start_new_session(true)
