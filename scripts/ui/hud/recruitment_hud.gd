class_name RecruitmentHud
extends ShipAmmoHud

## 街机 HUD 只负责状态刷新、显隐和动画；所有控件、布局与主题来自 recruitment_hud.tscn、
## rpg_top_bar.tscn 与 hud_theme.tres。
const RpgTopBar := preload("res://scripts/ui/hud/rpg_top_bar.gd")
const ArcadeLeaderboard := preload("res://scripts/arcade/arcade_leaderboard.gd")
const MODAL_FADE := 0.18
const MODAL_POP := 0.24
## 结算与强化面板存在期间压住飞行输入，隐藏触控摇杆并阻止误触开火。
const MODAL_ID := &"arcade_overlay"

signal upgrade_selected(upgrade_id: String)
signal replay_requested
signal home_requested
signal zoom_pressed
signal comment_submitted(comment: String)

@onready var _top_bar: RpgTopBar = $ArcadeTopBar
@onready var _zoom_button: Button = $ArcadeTopBar/Strip/Row/Nav/ZoomButton
@onready var _exit_button: Button = $ArcadeTopBar/Strip/Row/Nav/ExitButton
@onready var _overlay: ColorRect = $ModalBackdrop
@onready var _banner_root: Control = $WaveClearBannerRoot
@onready var _banner: PanelContainer = $WaveClearBannerRoot/WaveClearBanner
@onready var _banner_title: Label = $WaveClearBannerRoot/WaveClearBanner/Box/Title
@onready var _banner_hint: Label = $WaveClearBannerRoot/WaveClearBanner/Box/Hint
@onready var _modal_root: Control = $ModalSafeRoot
@onready var _modal: PanelContainer = $ModalSafeRoot/Modal
@onready var _kicker: Label = $ModalSafeRoot/Modal/Content/Kicker
@onready var _title: Label = $ModalSafeRoot/Modal/Content/Title
@onready var _hint: Label = $ModalSafeRoot/Modal/Content/Hint
@onready var _rule: ColorRect = $ModalSafeRoot/Modal/Content/Rule
@onready var _stats_panel: PanelContainer = $ModalSafeRoot/Modal/Content/StatsPanel
@onready var _stats_row: HBoxContainer = $ModalSafeRoot/Modal/Content/StatsPanel/StatsRow
@onready var _stat_waves: Label = $ModalSafeRoot/Modal/Content/StatsPanel/StatsRow/Waves/Value
@onready var _stat_kills: Label = $ModalSafeRoot/Modal/Content/StatsPanel/StatsRow/Kills/Value
@onready var _stat_time: Label = $ModalSafeRoot/Modal/Content/StatsPanel/StatsRow/Time/Value
@onready var _stat_attack: Label = $ModalSafeRoot/Modal/Content/StatsPanel/StatsRow/Attack/Value
@onready var _stat_score: Label = $ModalSafeRoot/Modal/Content/StatsPanel/StatsRow/Score/Value
@onready var _record_note: Label = $ModalSafeRoot/Modal/Content/RecordNote
@onready var _comment_row: HBoxContainer = $ModalSafeRoot/Modal/Content/CommentRow
@onready var _comment_input: LineEdit = $ModalSafeRoot/Modal/Content/CommentRow/CommentInput
@onready var _comment_submit: Button = $ModalSafeRoot/Modal/Content/CommentRow/CommentSubmit
@onready var _offer0: Button = $ModalSafeRoot/Modal/Content/Offer0
@onready var _offer1: Button = $ModalSafeRoot/Modal/Content/Offer1
@onready var _offer2: Button = $ModalSafeRoot/Modal/Content/Offer2
@onready var _result_buttons: HBoxContainer = $ModalSafeRoot/Modal/Content/ResultButtons
@onready var _replay_button: Button = $ModalSafeRoot/Modal/Content/ResultButtons/Replay
@onready var _home_button: Button = $ModalSafeRoot/Modal/Content/ResultButtons/Home
@onready var _touch_editor: Control = $TouchCommentEditor
@onready var _touch_comment_input: LineEdit = $TouchCommentEditor/Panel/Row/CommentEdit
@onready var _touch_comment_count: Label = $TouchCommentEditor/Panel/Row/CommentCount
@onready var _touch_cancel: Button = $TouchCommentEditor/Panel/Row/Cancel
@onready var _touch_done: Button = $TouchCommentEditor/Panel/Row/Done

var _offer_buttons: Array[Button] = []
var _stat_values: Array[Label] = []
var _offers: Array[Dictionary] = []
var _motion: Tween
var _banner_motion: Tween
var _record_rank := 0
var _modal_pushed := false


func _ready() -> void:
	super._ready()
	_offer_buttons = [_offer0, _offer1, _offer2]
	_stat_values = [_stat_waves, _stat_kills, _stat_time, _stat_attack, _stat_score]
	_zoom_button.pressed.connect(func() -> void: zoom_pressed.emit())
	_exit_button.pressed.connect(_on_exit_pressed)
	for i in _offer_buttons.size():
		_offer_buttons[i].pressed.connect(_on_upgrade_pressed.bind(i))
	_replay_button.pressed.connect(func() -> void: replay_requested.emit())
	_home_button.pressed.connect(func() -> void: home_requested.emit())
	_comment_submit.pressed.connect(_submit_comment)
	_comment_input.text_submitted.connect(func(_text: String) -> void: _submit_comment())
	_comment_input.text_changed.connect(func(_text: String) -> void: _comment_submit.text = "保存留言")
	# 触控设备上不直接弹出被键盘遮住的游戏内输入框，统一改为顶部编辑条。
	_comment_input.virtual_keyboard_show_on_focus = false
	_comment_input.focus_entered.connect(_on_comment_input_focus_entered)
	_touch_cancel.pressed.connect(_close_touch_comment_editor)
	_touch_done.pressed.connect(_on_touch_comment_done)
	_touch_comment_input.text_changed.connect(_on_touch_comment_changed)
	_touch_comment_input.text_submitted.connect(func(_text: String) -> void: _on_touch_comment_done())
	SafeArea.safe_rect_changed.connect(_layout_modal_root)
	SafeArea.safe_rect_changed.connect(_layout_banner)
	SafeArea.safe_rect_changed.connect(_layout_touch_editor)
	_layout_modal_root()
	_layout_banner()
	_layout_touch_editor()


func _exit_tree() -> void:
	_close_touch_comment_editor()
	_pop_modal()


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
	_exit_button.visible = true
	_zoom_button.visible = false
	_hide_enemy_indicator()
	_set_modal_size(480.0, 310.0)
	_modal.theme_type_variation = &"HudModal"
	_kicker.text = "波次肃清"
	_kicker.visible = true
	_title.text = "波次守住了！"
	_title.theme_type_variation = &"HudTitle"
	_hint.text = "选择一项强化 · %.0f 秒后自动选择" % seconds
	_hint.visible = true
	_rule.visible = true
	_stats_panel.visible = false
	_record_note.visible = false
	_comment_row.visible = false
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
	_zoom_button.visible = true
	_offers.clear()
	if _enemy_indicator != null:
		_enemy_indicator.visible = true
		_enemy_indicator.bind_unit(subject)


## record 由 Ground 写入：recorded 是否成功入榜、rank 名次（从 1 开始）、comment 已存留言。
func show_result(title: String, detail: String, won: bool, stats: Array[Dictionary], record: Dictionary = {}) -> void:
	_offers.clear()
	_close_touch_comment_editor()
	hide_wave_clear()
	_top_bar.set_nav_visible(false)
	_exit_button.visible = false
	_zoom_button.visible = false
	_hide_enemy_indicator()
	_set_modal_size(520.0, 390.0)
	_modal.theme_type_variation = &"HudModal" if won else &"HudModalDanger"
	_kicker.text = "街机 · 三分钟挑战"
	_kicker.visible = true
	_title.text = title
	_title.theme_type_variation = &"HudTitle" if won else &"HudTitleDanger"
	_hint.text = detail
	_hint.visible = true
	_rule.visible = true
	_set_result_stats(stats)
	_stats_panel.visible = true
	_show_record_controls(record)
	for button in _offer_buttons:
		button.visible = false
	_result_buttons.visible = true
	_show_overlay()
	_animate_modal_in(false)
	_replay_button.call_deferred("grab_focus")


func _show_record_controls(record: Dictionary) -> void:
	if record.is_empty():
		_record_note.visible = false
		_comment_row.visible = false
		return
	var recorded := bool(record.get("recorded", false))
	_record_rank = int(record.get("rank", 0))
	_record_note.visible = true
	_comment_row.visible = true
	_comment_input.text = String(record.get("comment", ""))
	_comment_input.editable = recorded
	_comment_submit.disabled = not recorded
	_comment_submit.text = "保存留言"
	if recorded:
		_set_record_note(_record_headline("已记录"), false)
	elif _record_rank <= 0:
		_set_record_note("本局未进入排行榜，无法留下留言", true)
	else:
		_set_record_note("战绩保存失败，本局无法留下留言", true)


func show_comment_status(ok: bool, rank: int) -> void:
	_record_rank = rank
	if ok:
		_set_record_note(_record_headline("留言已保存"), false)
		_comment_submit.text = "已保存"
	else:
		_set_record_note("留言保存失败，请稍后再试", true)


func comment_text() -> String:
	if _touch_editor != null and _touch_editor.visible and _touch_comment_input != null:
		return _touch_comment_input.text
	return _comment_input.text if _comment_input != null else ""


func _record_headline(prefix: String) -> String:
	if _record_rank <= 0:
		return prefix
	if _record_rank == 1:
		return "%s · 新纪录！排行榜第 1 名" % prefix
	return "%s · 排行榜第 %d 名" % [prefix, _record_rank]


func _set_record_note(text: String, danger: bool) -> void:
	_record_note.text = text
	if danger:
		_record_note.add_theme_color_override("font_color", Color(1.0, 0.5647, 0.4588, 1.0))
	else:
		_record_note.remove_theme_color_override("font_color")


func _submit_comment() -> void:
	comment_submitted.emit(_comment_input.text)


func _on_comment_input_focus_entered() -> void:
	if not _comment_input.editable or not _uses_touch_comment_flow():
		return
	_open_touch_comment_flow.call_deferred()


func _uses_touch_comment_flow() -> bool:
	return OS.has_feature("mobile") or InputPrompt.last_device == InputPrompt.Device.TOUCH


## 触控设备统一用贴在屏幕顶部的编辑条，避开系统键盘并完整显示较长留言。
func _open_touch_comment_flow() -> void:
	if not is_inside_tree() or _comment_input == null or not _comment_input.editable:
		return
	if _touch_editor.visible:
		return
	_comment_input.release_focus()
	_open_touch_comment_editor()


func _open_touch_comment_editor() -> void:
	_touch_comment_input.text = _comment_input.text
	_on_touch_comment_changed(_touch_comment_input.text)
	_touch_editor.visible = true
	_layout_touch_editor()
	_touch_comment_input.grab_focus.call_deferred()
	_place_touch_comment_caret.call_deferred()


func _place_touch_comment_caret() -> void:
	if _touch_editor.visible and _touch_comment_input.has_focus():
		_touch_comment_input.caret_column = _touch_comment_input.text.length()


func _on_touch_comment_changed(text: String) -> void:
	_touch_comment_count.text = "%d/%d" % [text.length(), ArcadeLeaderboard.MAX_COMMENT_LENGTH]


func _on_touch_comment_done() -> void:
	if not _touch_editor.visible or not _comment_input.editable:
		return
	var text := ArcadeLeaderboard.sanitize_comment(_touch_comment_input.text)
	_close_touch_comment_editor()
	_comment_input.text = text
	_comment_submit.text = "保存留言"
	_submit_comment()


func _close_touch_comment_editor() -> void:
	if not is_instance_valid(_touch_editor) or not _touch_editor.visible:
		return
	_touch_editor.visible = false
	if _touch_comment_input != null:
		_touch_comment_input.release_focus()
	if OS.has_feature("mobile"):
		DisplayServer.virtual_keyboard_hide()


func _hide_enemy_indicator() -> void:
	if _enemy_indicator != null:
		_enemy_indicator.visible = false
		_enemy_indicator.set_process(false)


func set_zoom_label(text: String) -> void:
	if _zoom_button != null:
		_zoom_button.text = text


func _set_result_stats(stats: Array[Dictionary]) -> void:
	for i in mini(stats.size(), _stat_values.size()):
		_stat_values[i].text = String(stats[i].get("value", ""))


func _set_modal_size(half_width: float, half_height: float) -> void:
	_modal.offset_left = -half_width
	_modal.offset_right = half_width
	_modal.offset_top = -half_height
	_modal.offset_bottom = half_height
	_modal.pivot_offset = Vector2(half_width, half_height)


func _show_overlay() -> void:
	_push_modal()
	_overlay.visible = true
	_modal_root.visible = true


func _hide_overlay() -> void:
	if _motion != null and _motion.is_valid():
		_motion.kill()
	_close_touch_comment_editor()
	_pop_modal()
	_overlay.visible = false
	_overlay.modulate.a = 1.0
	_modal_root.visible = false
	_modal.modulate.a = 1.0
	_modal.scale = Vector2.ONE


func _push_modal() -> void:
	if _modal_pushed or PlayerInputService == null:
		return
	_modal_pushed = true
	PlayerInputService.push_modal(MODAL_ID)


func _pop_modal() -> void:
	if not _modal_pushed:
		return
	_modal_pushed = false
	if PlayerInputService != null:
		PlayerInputService.pop_modal(MODAL_ID)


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


func _layout_touch_editor(_rect: Rect2 = Rect2()) -> void:
	if is_instance_valid(_touch_editor):
		SafeArea.apply_offsets(_touch_editor, Vector4.ZERO)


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
