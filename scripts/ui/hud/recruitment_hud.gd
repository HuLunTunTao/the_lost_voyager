class_name RecruitmentHud
extends ShipAmmoHud

const PIXEL_FONT: FontFile = preload("res://resource/font/fusion-pixel-12px-monospaced-zh_hans.ttf")

signal upgrade_selected(upgrade_id: String)
signal replay_requested
signal home_requested
signal zoom_pressed

var _status_label: Label
var _bonus_label: Label
var _overlay: ColorRect
var _modal_root: Control
var _modal: PanelContainer
var _exit_button: Button
var _zoom_button: Button
var _title: Label
var _hint: Label
var _offer_buttons: Array[Button] = []
var _result_buttons: HBoxContainer
var _offers: Array[Dictionary] = []


func _ready() -> void:
	super._ready()
	_build_run_ui()


func set_run_status(seconds_left: float, wave: int, total_waves: int, enemies_left: int, kills: int, attack_bonus: int) -> void:
	if _status_label == null:
		return
	var seconds := maxi(0, int(ceil(seconds_left)))
	_status_label.text = "%02d:%02d   第 %d / %d 波   敌舰 %d   击毁 %d" % [
		seconds / 60, seconds % 60, wave, total_waves, enemies_left, kills
	]
	_bonus_label.text = "攻击加成 +%d%%" % attack_bonus


func show_upgrades(offers: Array[Dictionary], seconds: float) -> void:
	_offers = offers
	if _exit_button != null:
		_exit_button.visible = true
	_overlay.visible = true
	if _zoom_button != null:
		_zoom_button.visible = false
	_modal.offset_top = -270.0
	_modal.offset_bottom = 270.0
	_hide_enemy_indicator()
	_title.text = "波次守住了！"
	_hint.text = "选择一项强化 · %.0f 秒后自动选择" % seconds
	for i in _offer_buttons.size():
		var button := _offer_buttons[i]
		button.visible = i < offers.size()
		if i < offers.size():
			button.text = "%s\n%s" % [offers[i].get("title", ""), offers[i].get("detail", "")]
	_result_buttons.visible = false
	_offer_buttons[0].grab_focus()


func update_choice_time(seconds: float) -> void:
	if _overlay.visible and not _offers.is_empty():
		_hint.text = "选择一项强化 · %.0f 秒后自动选择" % maxf(0.0, seconds)


func hide_upgrades() -> void:
	_overlay.visible = false
	if _zoom_button != null:
		_zoom_button.visible = true
	_offers.clear()
	if _enemy_indicator != null:
		_enemy_indicator.bind_unit(subject)


func show_result(title: String, detail: String) -> void:
	_offers.clear()
	if _exit_button != null:
		_exit_button.visible = false
	_overlay.visible = true
	_modal.offset_top = -165.0
	_modal.offset_bottom = 165.0
	if _zoom_button != null:
		_zoom_button.visible = false
	_hide_enemy_indicator()
	_title.text = title
	_hint.text = detail
	for button in _offer_buttons:
		button.visible = false
	_result_buttons.visible = true
	(_result_buttons.get_child(0) as Button).grab_focus()


func _hide_enemy_indicator() -> void:
	if _enemy_indicator != null:
		_enemy_indicator.visible = false
		_enemy_indicator.set_process(false)


func set_zoom_label(text: String) -> void:
	if _zoom_button != null:
		_zoom_button.text = text


func _build_run_ui() -> void:
	var root := $Root as Control
	var status_panel := PanelContainer.new()
	status_panel.position = Vector2(24, 20)
	status_panel.custom_minimum_size = Vector2(760, 104)
	status_panel.add_theme_stylebox_override("panel", _panel_style(Color(0.025, 0.07, 0.13, 0.88)))
	root.add_child(status_panel)
	var status_box := VBoxContainer.new()
	status_box.add_theme_constant_override("separation", 2)
	status_panel.add_child(status_box)
	_status_label = _label(29, Color.WHITE)
	status_box.add_child(_status_label)
	_bonus_label = _label(22, Color(0.48, 0.94, 0.78))
	status_box.add_child(_bonus_label)

	_overlay = ColorRect.new()
	_overlay.color = Color(0.006, 0.015, 0.04, 0.8)
	_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	_overlay.visible = false
	# 遮罩保持全屏，只有弹窗内容居中于安全区；Root 本身被 safe_area_content 限制在安全区内。
	add_child(_overlay)
	_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_modal_root = Control.new()
	_modal_root.name = "ModalSafeRoot"
	_modal_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_overlay.add_child(_modal_root)
	_modal_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	SafeArea.apply_offsets(_modal_root, Vector4.ZERO)
	SafeArea.safe_rect_changed.connect(_layout_modal_root)
	_modal = PanelContainer.new()
	_modal.set_anchors_preset(Control.PRESET_CENTER)
	_modal.offset_left = -470.0
	_modal.offset_top = -270.0
	_modal.offset_right = 470.0
	_modal.offset_bottom = 270.0
	_modal.add_theme_stylebox_override("panel", _panel_style(Color(0.025, 0.07, 0.13, 0.98)))
	_modal_root.add_child(_modal)
	# 战斗中的退出入口放在遮罩之上，强化选择和结算时也能直接回到首页。
	_exit_button = Button.new()
	_exit_button.text = "退出挑战"
	_exit_button.custom_minimum_size = Vector2(200, 72)
	_exit_button.focus_mode = Control.FOCUS_NONE
	_exit_button.add_theme_font_override("font", PIXEL_FONT)
	_exit_button.add_theme_font_size_override("font_size", 28)
	_exit_button.pressed.connect(_on_exit_pressed)
	add_child(_exit_button)
	SafeArea.safe_rect_changed.connect(_layout_exit_button)
	_layout_exit_button()
	_zoom_button = Button.new()
	_zoom_button.text = "镜头 1.0x"
	_zoom_button.custom_minimum_size = Vector2(320, 68)
	_zoom_button.focus_mode = Control.FOCUS_NONE
	_zoom_button.add_theme_font_override("font", PIXEL_FONT)
	_zoom_button.add_theme_font_size_override("font_size", 26)
	_zoom_button.pressed.connect(func() -> void: zoom_pressed.emit())
	add_child(_zoom_button)
	SafeArea.safe_rect_changed.connect(_layout_zoom_button)
	_layout_zoom_button()
	var content := VBoxContainer.new()
	content.add_theme_constant_override("separation", 18)
	_modal.add_child(content)
	_title = _label(54, Color.WHITE)
	_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	content.add_child(_title)
	_hint = _label(27, Color(0.65, 0.78, 0.88))
	_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	content.add_child(_hint)
	for i in 3:
		var button := Button.new()
		button.custom_minimum_size = Vector2(0, 102)
		button.add_theme_font_override("font", PIXEL_FONT)
		button.add_theme_font_size_override("font_size", 29)
		button.pressed.connect(_on_upgrade_pressed.bind(i))
		content.add_child(button)
		_offer_buttons.append(button)
	_result_buttons = HBoxContainer.new()
	_result_buttons.add_theme_constant_override("separation", 18)
	_result_buttons.visible = false
	content.add_child(_result_buttons)
	var replay := _action_button("再玩一次")
	replay.pressed.connect(func() -> void: replay_requested.emit())
	_result_buttons.add_child(replay)
	var home := _action_button("返回首页")
	home.pressed.connect(func() -> void: home_requested.emit())
	_result_buttons.add_child(home)


func _layout_modal_root(_rect: Rect2 = Rect2()) -> void:
	if is_instance_valid(_modal_root):
		SafeArea.apply_offsets(_modal_root, Vector4.ZERO)


func _layout_exit_button(_rect: Rect2 = Rect2()) -> void:
	if not is_instance_valid(_exit_button):
		return
	_exit_button.anchor_left = 1.0
	_exit_button.anchor_right = 1.0
	_exit_button.anchor_top = 0.0
	_exit_button.anchor_bottom = 0.0
	var safe := SafeArea.rect_for(get_viewport())
	# 常规宽度下贴在右上状态栏左侧；窄安全区时下移，避免压住左上计时面板。
	var top := 24.0 if safe.size.x >= 1100.0 else 140.0
	SafeArea.apply_offsets(_exit_button, Vector4(-548, top, -348, top + 72.0))


func _layout_zoom_button(_rect: Rect2 = Rect2()) -> void:
	if not is_instance_valid(_zoom_button):
		return
	_zoom_button.anchor_left = 0.0
	_zoom_button.anchor_right = 0.0
	_zoom_button.anchor_top = 0.0
	_zoom_button.anchor_bottom = 0.0
	SafeArea.apply_offsets(_zoom_button, Vector4(24, 136, 344, 204))


func _on_exit_pressed() -> void:
	home_requested.emit()


func _on_upgrade_pressed(index: int) -> void:
	if index >= _offers.size():
		return
	upgrade_selected.emit(String(_offers[index].get("id", "")))


func _action_button(caption: String) -> Button:
	var button := Button.new()
	button.text = caption
	button.custom_minimum_size = Vector2(380, 85)
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.add_theme_font_override("font", PIXEL_FONT)
	button.add_theme_font_size_override("font_size", 31)
	return button


func _label(font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.add_theme_font_override("font", PIXEL_FONT)
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	return label


func _panel_style(color: Color) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.border_color = Color(0.2, 0.58, 0.75, 0.7)
	style.set_border_width_all(2)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(20)
	return style
