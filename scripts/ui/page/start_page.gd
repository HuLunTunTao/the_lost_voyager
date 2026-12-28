extends Control

const AppSettings := preload("res://scripts/ui/external/app_settings.gd")
const ExternalUi := preload("res://scripts/ui/external/external_ui.gd")
const ArcadeLeaderboard := preload("res://scripts/arcade/arcade_leaderboard.gd")
const LISTENER_GROUP := &"arcade_leaderboard_listeners"

var _continue_slot := ""


static func is_showcase_run() -> bool:
	return OS.has_feature("ios") and OS.get_environment("SHOWCASE_RUN") in ["keep", "expand", "long", "verify"]


func _ready() -> void:
	AppSettings.apply_on_startup()
	add_to_group(LISTENER_GROUP)
	$Content/Developer.pressed.connect(func() -> void: SceneManager.change_scene("developer_page"))
	PlayerInputService.set_base_mode(PlayerInputService.InputMode.UI_PAGE)
	get_viewport().size_changed.connect(_fit_content)
	SafeArea.safe_rect_changed.connect(_on_safe_rect_changed)
	_refresh_arcade_summary()
	_fit_content.call_deferred()
	if is_showcase_run():
		_run_showcase.call_deferred()
	var resume := $Content/ContinueButton as Button
	_continue_slot = RpgSaveSlotCatalog.newest()
	resume.visible = not _continue_slot.is_empty()
	if resume.visible:
		var new_game := $Content/RpgButton as Button
		new_game.text = "开始新 RPG"
		new_game.tooltip_text = "新局不会覆盖手动存档；自动存档会随进度轮换，请保留重要手动档。"
		_set_button_variant(resume, &"SavePrimary")
		_set_button_variant(new_game, &"SaveSecondary")
		resume.custom_minimum_size.y = 88.0
		resume.add_theme_font_size_override("font_size", 32)
		new_game.custom_minimum_size.y = 84.0
		new_game.add_theme_font_size_override("font_size", 36)
		var meta := RpgSaveSlotCatalog.metadata(_continue_slot)
		var place := String(meta.get("well_name", ""))
		if place.is_empty() and _continue_slot == RpgSaveSlotCatalog.LEGACY_ID:
			place = "旧版存档"
		var when := String(meta.get("saved_at_text", ""))
		if not place.is_empty() and not when.is_empty():
			resume.text = "继续游戏 · %s · %s" % [place, when]
		elif not place.is_empty():
			resume.text = "继续游戏 · %s" % place
		resume.grab_focus()
		return
	var rpg_button := get_node_or_null("Content/RpgButton") as Button
	if rpg_button != null:
		rpg_button.grab_focus()


func _set_button_variant(button: Button, variation: StringName) -> void:
	for style in [&"normal", &"hover", &"pressed", &"disabled"]:
		button.add_theme_stylebox_override(style, $Content.theme.get_stylebox(style, variation))


func _on_safe_rect_changed(_rect: Rect2) -> void:
	_fit_content.call_deferred()


func _fit_content() -> void:
	var content := $Content as Control
	var minimum := content.get_combined_minimum_size().max(content.size)
	# 继续按钮开了裁切，容器的最小宽度不再计入文字；不补回来的话窄窗口会硬裁而不是整体缩小。
	var resume := $Content/ContinueButton as Button
	if resume.visible:
		var font := resume.get_theme_font(&"font")
		var text_width := font.get_string_size(resume.text, HORIZONTAL_ALIGNMENT_LEFT, -1, resume.get_theme_font_size(&"font_size")).x
		minimum.x = maxf(minimum.x, text_width + 96.0)
	var safe := SafeArea.rect_for(get_viewport())
	var available := (safe.size - Vector2(48.0, 32.0)).max(Vector2.ONE)
	var factor := minf(1.0, minf(available.x / minimum.x, available.y / minimum.y))
	# 中心锚点保留固定设计尺寸，安全区变化只调整中心位置和整体缩放。
	SafeArea.apply_offsets(content, Vector4(-content.size.x * 0.5, -content.size.y * 0.5,
		content.size.x * 0.5, content.size.y * 0.5))
	content.pivot_offset = content.size * 0.5
	content.scale = Vector2.ONE * factor


func _on_challenge_pressed() -> void:
	SceneManager.change_scene("arcade_page")


## 设置清除街机战绩后由 call_group 调用，首页的街机入口说明随之刷新。
func refresh_records() -> void:
	_refresh_arcade_summary()
	_fit_content.call_deferred()


func _refresh_arcade_summary() -> void:
	var description := get_node_or_null("Content/Description") as Label
	if description == null:
		return
	var summary := ArcadeLeaderboard.summarize(ArcadeLeaderboard.list_records())
	if int(summary["count"]) <= 0:
		description.text = "抵御五波敌舰 · 清波选择强化 · 收集战利品"
		return
	description.text = "历史最高分 %d · 已记录 %d 次挑战 · 点击查看排行" % [int(summary["best_score"]), int(summary["count"])]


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
	if _continue_slot.is_empty():
		return
	var result := RpgSession.load_slot(_continue_slot)
	if not result.ok:
		$Content/SaveFeedback.text = result.reason + "。仍可选择新游戏，不会自动覆盖旧文件。"
		$Content/SaveFeedback.show()


func _on_settings_pressed() -> void:
	ExternalUi.open(self, "settings")
