class_name RecruitmentHud
extends ShipAmmoHud

const PIXEL_FONT: FontFile = preload("res://resource/font/fusion-pixel-12px-monospaced-zh_hans.ttf")
const RpgTopBar := preload("res://scripts/ui/hud/rpg_top_bar.gd")
const ORBIT_THEME: Theme = preload("res://resource/ui/tablet/orbit.tres")

const INK := Color("#ffe9bb")
const MUTED := Color("#d0dfda")
const TEAL := Color("#92cbb0")
const ACCENT := Color("#efbb69")
const DANGER := Color("#ff9075")
const PANEL_BG := Color("#0a171ef8")
const PANEL_DIVIDER := Color("#34535a")
const MODAL_FADE := 0.18
const MODAL_POP := 0.24

signal upgrade_selected(upgrade_id: String)
signal replay_requested
signal home_requested
signal zoom_pressed

var _top_bar: RpgTopBar
var _overlay: ColorRect
var _modal_root: Control
var _modal: PanelContainer
var _exit_button: Button
var _zoom_button: Button
var _kicker: Label
var _title: Label
var _hint: Label
var _rule: ColorRect
var _stats_panel: PanelContainer
var _stats_row: HBoxContainer
var _offer_buttons: Array[Button] = []
var _result_buttons: HBoxContainer
var _replay_button: Button
var _banner_root: Control
var _banner: PanelContainer
var _banner_title: Label
var _banner_hint: Label
var _offers: Array[Dictionary] = []
var _motion: Tween
var _banner_motion: Tween


func _ready() -> void:
	super._ready()
	_build_run_ui()


func set_run_status(seconds_left: float, wave: int, total_waves: int, enemies_left: int, kills: int, attack_bonus: int) -> void:
	if _top_bar == null:
		return
	var seconds := maxi(0, int(ceil(seconds_left)))
	var quest := "第 %d 波 · 清除全部敌舰" % wave
	if wave >= total_waves:
		quest = "最终波 · 清除旗舰与护卫"
	if enemies_left <= 0:
		quest = "全部敌舰已肃清" if wave >= total_waves else "波次已肃清"
	var stats: Array[String] = [
		"%02d:%02d" % [seconds / 60, seconds % 60], str(kills), str(enemies_left), "+%d%%" % attack_bonus,
	]
	_top_bar.set_slots("三分钟挑战", "%d / %d" % [wave, total_waves], stats, quest)


func show_wave_clear(title: String, hint: String) -> void:
	_banner_title.text = title
	_banner_hint.text = hint
	_banner_root.visible = true
	_layout_banner()
	if _banner_motion != null and _banner_motion.is_valid():
		_banner_motion.kill()
	_banner.modulate.a = 0.0
	_banner.scale = Vector2(0.86, 0.86)
	_banner_motion = create_tween().set_parallel(true)
	_banner_motion.tween_property(_banner, "modulate:a", 1.0, 0.14).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_banner_motion.tween_property(_banner, "scale", Vector2.ONE, 0.26).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)


func hide_wave_clear() -> void:
	if _banner_motion != null and _banner_motion.is_valid():
		_banner_motion.kill()
	if _banner_root != null:
		_banner_root.visible = false


func show_upgrades(offers: Array[Dictionary], seconds: float) -> void:
	_offers = offers
	hide_wave_clear()
	_top_bar.set_nav_visible(true)
	if _exit_button != null:
		_exit_button.visible = true
	if _zoom_button != null:
		_zoom_button.visible = false
	_hide_enemy_indicator()
	_set_modal_size(480.0, 310.0)
	_modal.add_theme_stylebox_override("panel", _panel_style(ACCENT))
	_kicker.text = "波次肃清"
	_kicker.visible = true
	_title.text = "波次守住了！"
	_title.add_theme_color_override("font_color", INK)
	_hint.text = "选择一项强化 · %.0f 秒后自动选择" % seconds
	_hint.visible = true
	_rule.visible = true
	_stats_panel.visible = false
	for i in _offer_buttons.size():
		var button := _offer_buttons[i]
		button.visible = i < offers.size()
		if i < offers.size():
			button.text = "%s\n%s" % [offers[i].get("title", ""), offers[i].get("detail", "")]
	_result_buttons.visible = false
	_show_overlay()
	_animate_modal_in(true)
	_offer_buttons[0].call_deferred("grab_focus")


func update_choice_time(seconds: float) -> void:
	if _overlay.visible and not _offers.is_empty():
		_hint.text = "选择一项强化 · %.0f 秒后自动选择" % maxf(0.0, seconds)


func hide_upgrades() -> void:
	_hide_overlay()
	_top_bar.set_nav_visible(true)
	if _zoom_button != null:
		_zoom_button.visible = true
	_offers.clear()
	if _enemy_indicator != null:
		_enemy_indicator.visible = true
		_enemy_indicator.bind_unit(subject)


func show_result(title: String, detail: String, won: bool, stats: Array[Dictionary]) -> void:
	_offers.clear()
	hide_wave_clear()
	_top_bar.set_nav_visible(false)
	if _exit_button != null:
		_exit_button.visible = false
	if _zoom_button != null:
		_zoom_button.visible = false
	_hide_enemy_indicator()
	_set_modal_size(520.0, 340.0)
	_modal.add_theme_stylebox_override("panel", _panel_style(ACCENT if won else DANGER))
	_kicker.text = "街机 · 三分钟挑战"
	_kicker.visible = true
	_title.text = title
	_title.add_theme_color_override("font_color", INK if won else DANGER)
	_hint.text = detail
	_hint.visible = true
	_rule.visible = true
	_set_result_stats(stats)
	_stats_panel.visible = true
	for button in _offer_buttons:
		button.visible = false
	_result_buttons.visible = true
	_show_overlay()
	_animate_modal_in(false)
	_replay_button.call_deferred("grab_focus")


func _hide_enemy_indicator() -> void:
	if _enemy_indicator != null:
		_enemy_indicator.visible = false
		_enemy_indicator.set_process(false)


func set_zoom_label(text: String) -> void:
	if _zoom_button != null:
		_zoom_button.text = text


func _build_run_ui() -> void:
	# 顶栏占满屏幕上方，右侧船体/武器状态整体下移，避免被顶栏遮住。
	var ship_status := $Root/VBox as VBoxContainer
	if ship_status != null:
		ship_status.offset_top = 112.0
		ship_status.offset_bottom = 112.0 + 344.0

	_overlay = ColorRect.new()
	_overlay.name = "ModalBackdrop"
	_overlay.color = Color(0.006, 0.015, 0.04, 0.8)
	_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	_overlay.visible = false
	add_child(_overlay)
	_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	# 与 RPG 飞行/站内共用同一条顶栏，标题与数值槽位换成街机挑战状态。
	_top_bar = RpgTopBar.new()
	_top_bar.name = "ArcadeTopBar"
	add_child(_top_bar)
	var stat_titles: Array[String] = ["剩余", "击毁", "敌舰", "攻击"]
	_top_bar.configure_slots("波次", stat_titles, "当前波次")
	_zoom_button = _top_bar.add_action("", func() -> void: zoom_pressed.emit())
	_zoom_button.name = "ZoomButton"
	_zoom_button.add_theme_color_override("font_color", TEAL)
	_exit_button = _top_bar.add_action("退出挑战", _on_exit_pressed)
	_exit_button.name = "ExitButton"
	_exit_button.add_theme_color_override("font_color", DANGER)

	_build_wave_clear_banner()
	_build_modal()
	SafeArea.safe_rect_changed.connect(_layout_modal_root)
	SafeArea.safe_rect_changed.connect(_layout_banner)


func _build_wave_clear_banner() -> void:
	_banner_root = Control.new()
	_banner_root.name = "WaveClearBannerRoot"
	_banner_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_banner_root.visible = false
	add_child(_banner_root)
	_banner_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	SafeArea.apply_offsets(_banner_root, Vector4.ZERO)

	_banner = PanelContainer.new()
	_banner.name = "WaveClearBanner"
	_banner.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_banner.theme = ORBIT_THEME
	_banner.anchor_left = 0.5
	_banner.anchor_right = 0.5
	_banner.anchor_top = 0.0
	_banner.anchor_bottom = 0.0
	var style := StyleBoxFlat.new()
	style.bg_color = Color("#0a171ef5")
	style.border_color = ACCENT
	style.border_width_left = 6
	style.border_width_top = 2
	style.border_width_right = 2
	style.border_width_bottom = 2
	style.set_corner_radius_all(6)
	style.content_margin_left = 28
	style.content_margin_right = 28
	style.content_margin_top = 18
	style.content_margin_bottom = 18
	_banner.add_theme_stylebox_override("panel", style)
	_banner_root.add_child(_banner)
	var box := VBoxContainer.new()
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_theme_constant_override("separation", 6)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_banner.add_child(box)
	_banner_title = _label(46, INK)
	_banner_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(_banner_title)
	_banner_hint = _label(24, TEAL)
	_banner_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(_banner_hint)
	_layout_banner()


func _build_modal() -> void:
	_modal_root = Control.new()
	_modal_root.name = "ModalSafeRoot"
	_modal_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_modal_root.visible = false
	add_child(_modal_root)
	_modal_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	SafeArea.apply_offsets(_modal_root, Vector4.ZERO)

	_modal = PanelContainer.new()
	_modal.name = "Modal"
	_modal.theme = ORBIT_THEME
	_modal.mouse_filter = Control.MOUSE_FILTER_STOP
	_modal.set_anchors_preset(Control.PRESET_CENTER)
	_modal.add_theme_stylebox_override("panel", _panel_style(ACCENT))
	_modal_root.add_child(_modal)

	var content := VBoxContainer.new()
	content.alignment = BoxContainer.ALIGNMENT_CENTER
	content.add_theme_constant_override("separation", 14)
	_modal.add_child(content)

	_kicker = _label(22, TEAL)
	_kicker.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	content.add_child(_kicker)
	_title = _label(56, INK)
	_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	content.add_child(_title)
	_hint = _label(26, MUTED)
	_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	content.add_child(_hint)
	_rule = ColorRect.new()
	_rule.color = PANEL_DIVIDER
	_rule.custom_minimum_size = Vector2(0, 2)
	_rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
	content.add_child(_rule)

	_stats_panel = PanelContainer.new()
	_stats_panel.visible = false
	var stats_style := StyleBoxFlat.new()
	stats_style.bg_color = Color("#0d1c24")
	stats_style.border_color = PANEL_DIVIDER
	stats_style.set_border_width_all(1)
	stats_style.set_corner_radius_all(6)
	stats_style.content_margin_left = 18
	stats_style.content_margin_right = 18
	stats_style.content_margin_top = 14
	stats_style.content_margin_bottom = 14
	_stats_panel.add_theme_stylebox_override("panel", stats_style)
	content.add_child(_stats_panel)
	_stats_row = HBoxContainer.new()
	_stats_row.add_theme_constant_override("separation", 18)
	_stats_panel.add_child(_stats_row)

	for i in 3:
		var button := Button.new()
		button.custom_minimum_size = Vector2(0, 100)
		button.add_theme_font_override("font", PIXEL_FONT)
		button.add_theme_font_size_override("font_size", 28)
		button.pressed.connect(_on_upgrade_pressed.bind(i))
		content.add_child(button)
		_offer_buttons.append(button)

	_result_buttons = HBoxContainer.new()
	_result_buttons.add_theme_constant_override("separation", 18)
	_result_buttons.visible = false
	content.add_child(_result_buttons)
	_replay_button = _action_button("再玩一次", true)
	_replay_button.pressed.connect(func() -> void: replay_requested.emit())
	_result_buttons.add_child(_replay_button)
	var home := _action_button("返回首页", false)
	home.pressed.connect(func() -> void: home_requested.emit())
	_result_buttons.add_child(home)


func _set_result_stats(stats: Array[Dictionary]) -> void:
	for child in _stats_row.get_children():
		_stats_row.remove_child(child)
		child.queue_free()
	for i in stats.size():
		if i > 0:
			var line := ColorRect.new()
			line.color = PANEL_DIVIDER
			line.custom_minimum_size = Vector2(1, 58)
			line.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			line.mouse_filter = Control.MOUSE_FILTER_IGNORE
			_stats_row.add_child(line)
		var box := VBoxContainer.new()
		box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		box.add_theme_constant_override("separation", 6)
		var caption := _label(22, TEAL)
		caption.text = String(stats[i].get("label", ""))
		caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		box.add_child(caption)
		var value := _label(36, INK)
		value.text = String(stats[i].get("value", ""))
		value.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		box.add_child(value)
		_stats_row.add_child(box)


func _set_modal_size(half_width: float, half_height: float) -> void:
	_modal.offset_left = -half_width
	_modal.offset_right = half_width
	_modal.offset_top = -half_height
	_modal.offset_bottom = half_height
	_modal.pivot_offset = Vector2(half_width, half_height)


func _show_overlay() -> void:
	_overlay.visible = true
	_modal_root.visible = true


func _hide_overlay() -> void:
	if _motion != null and _motion.is_valid():
		_motion.kill()
	_overlay.visible = false
	_overlay.modulate.a = 1.0
	_modal_root.visible = false
	_modal.modulate.a = 1.0
	_modal.scale = Vector2.ONE


func _animate_modal_in(with_offers: bool) -> void:
	if _motion != null and _motion.is_valid():
		_motion.kill()
	_overlay.modulate.a = 0.0
	_modal.modulate.a = 0.0
	_modal.scale = Vector2(0.92, 0.92)
	for button in _offer_buttons:
		button.modulate.a = 1.0
	_stats_panel.modulate.a = 1.0
	_result_buttons.modulate.a = 1.0
	_motion = create_tween().set_parallel(true)
	_motion.tween_property(_overlay, "modulate:a", 1.0, MODAL_FADE).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_motion.tween_property(_modal, "modulate:a", 1.0, MODAL_POP).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_motion.tween_property(_modal, "scale", Vector2.ONE, MODAL_POP + 0.04).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	if with_offers:
		for i in _offer_buttons.size():
			var button := _offer_buttons[i]
			if not button.visible:
				continue
			button.modulate.a = 0.0
			_motion.tween_property(button, "modulate:a", 1.0, 0.16).set_delay(0.12 + 0.06 * i)\
				.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	else:
		_stats_panel.modulate.a = 0.0
		_result_buttons.modulate.a = 0.0
		_motion.tween_property(_stats_panel, "modulate:a", 1.0, 0.18).set_delay(0.10)\
			.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
		_motion.tween_property(_result_buttons, "modulate:a", 1.0, 0.18).set_delay(0.20)\
			.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)


func _layout_modal_root(_rect: Rect2 = Rect2()) -> void:
	if is_instance_valid(_modal_root):
		SafeArea.apply_offsets(_modal_root, Vector4.ZERO)


func _layout_banner(_rect: Rect2 = Rect2()) -> void:
	if not is_instance_valid(_banner_root) or not is_instance_valid(_banner):
		return
	SafeArea.apply_offsets(_banner_root, Vector4.ZERO)
	var safe := SafeArea.rect_for(get_viewport())
	var width := minf(900.0, maxf(320.0, safe.size.x - 48.0))
	var height := 156.0
	_banner.offset_left = -width * 0.5
	_banner.offset_right = width * 0.5
	_banner.offset_top = maxf(132.0, safe.size.y * 0.24)
	_banner.offset_bottom = _banner.offset_top + height
	_banner.pivot_offset = Vector2(width, height) * 0.5


func _on_exit_pressed() -> void:
	home_requested.emit()


func _on_upgrade_pressed(index: int) -> void:
	if index >= _offers.size():
		return
	upgrade_selected.emit(String(_offers[index].get("id", "")))


func _action_button(caption: String, primary: bool) -> Button:
	var button := Button.new()
	button.text = caption
	button.custom_minimum_size = Vector2(380, 86)
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.add_theme_font_override("font", PIXEL_FONT)
	button.add_theme_font_size_override("font_size", 30)
	if primary:
		var normal := _button_style(ACCENT)
		var hover := _button_style(Color("#ffd68c"))
		var pressed := _button_style(Color("#d9a552"))
		button.add_theme_stylebox_override("normal", normal)
		button.add_theme_stylebox_override("hover", hover)
		button.add_theme_stylebox_override("pressed", pressed)
		button.add_theme_color_override("font_color", Color("#0a171e"))
		button.add_theme_color_override("font_hover_color", Color("#0a171e"))
		button.add_theme_color_override("font_pressed_color", Color("#0a171e"))
		button.add_theme_color_override("font_focus_color", Color("#0a171e"))
	return button


func _button_style(color: Color) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.border_color = INK
	style.set_border_width_all(1)
	style.set_corner_radius_all(5)
	style.content_margin_left = 14
	style.content_margin_right = 14
	style.content_margin_top = 9
	style.content_margin_bottom = 9
	return style


func _label(font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.add_theme_font_override("font", PIXEL_FONT)
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label


func _panel_style(border_color: Color) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = PANEL_BG
	style.border_color = border_color
	style.border_width_left = 6
	style.border_width_top = 2
	style.border_width_right = 2
	style.border_width_bottom = 2
	style.set_corner_radius_all(6)
	style.content_margin_left = 32
	style.content_margin_right = 32
	style.content_margin_top = 26
	style.content_margin_bottom = 26
	return style
