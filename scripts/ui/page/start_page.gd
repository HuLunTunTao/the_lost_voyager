extends Control


func _ready() -> void:
	PlayerInputService.set_base_mode(PlayerInputService.InputMode.UI_PAGE)
	var resume := $Content/ContinueButton as Button
	resume.visible = RpgSaveStore.available()
	if resume.visible:
		$Content/RpgButton.text = "开始新 RPG"
		$Content/RpgButton.tooltip_text = "开启新局不会覆盖存档，除非之后手动保存。"
		resume.grab_focus()
		return
	var rpg_button := get_node_or_null("Content/RpgButton") as Button
	if rpg_button != null:
		rpg_button.grab_focus()


func _on_challenge_pressed() -> void:
	SceneManager.change_scene("recruitment_ground")


func _on_showcase_pressed() -> void:
	SceneManager.change_scene("space_showcase_test")


func _on_rpg_pressed() -> void:
	RpgSession.start_new_session(true)

func _on_continue_pressed() -> void:
	var result := RpgSession.continue_saved_game()
	if not result.ok:
		$Content/SaveFeedback.text = result.reason + "。仍可选择新游戏，不会自动覆盖旧文件。"
		$Content/SaveFeedback.show()
