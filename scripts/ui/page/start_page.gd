extends Control


static func is_showcase_run() -> bool:
	return OS.has_feature("ios") and OS.get_environment("SHOWCASE_RUN") in ["keep", "expand", "long", "verify"]


func _ready() -> void:
	PlayerInputService.set_base_mode(PlayerInputService.InputMode.UI_PAGE)
	if is_showcase_run():
		_run_showcase.call_deferred()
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


func _run_showcase() -> void:
	var run := OS.get_environment("SHOWCASE_RUN")
	if OS.get_environment("AUTOMATED_TEST_MUTE_AUDIO") == "1":
		AudioServer.set_bus_mute(AudioServer.get_bus_index(&"Master"), true)
	if run == "keep":
		get_window().content_scale_aspect = Window.CONTENT_SCALE_ASPECT_KEEP
	print("SHOWCASE_START ", run, " ", get_window().size, " ", get_viewport_rect().size)
	SimRng.lock_to(20261223)
	seed(20261223)
	_on_showcase_pressed()


func _on_showcase_pressed() -> void:
	SceneManager.change_scene("space_showcase_test")


func _on_rpg_pressed() -> void:
	RpgSession.start_new_session(true)

func _on_continue_pressed() -> void:
	var result := RpgSession.continue_saved_game()
	if not result.ok:
		$Content/SaveFeedback.text = result.reason + "。仍可选择新游戏，不会自动覆盖旧文件。"
		$Content/SaveFeedback.show()
