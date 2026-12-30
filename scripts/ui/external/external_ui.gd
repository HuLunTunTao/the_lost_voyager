extends CanvasLayer

const ROW := preload("res://scene/ui/external/save_slot_row.tscn")
const PLACEHOLDER: Texture2D = preload("res://resource/ui/theme/save_preview_placeholder.svg")
const AppSettings := preload("res://scripts/ui/external/app_settings.gd")
const ArcadeLeaderboard := preload("res://scripts/arcade/arcade_leaderboard.gd")
const LISTENER_GROUP := &"arcade_leaderboard_listeners"
const MODAL_ID := &"external_ui"
const SCENE_PATH := "res://scene/ui/external/external_ui.tscn"

var initial_mode := "home"
var _mode := "home"
var _selected := ""
var _in_game := false
var _confirmed_home := false
## 读档或返回标题已经换了场景并主动解暂停，退出时不能再把旧的暂停状态盖回去。
var _scene_replaced := false
var _armed_slot := ""
var _previous_pause := false
var _previous_focus: WeakRef
var _busy := false

@onready var _rows: VBoxContainer = $Root/Frame/Layout/Body/ListPanel/List/Scroll/Rows
@onready var _preview: TextureRect = $Root/Frame/Layout/Body/DetailPanel/Detail/Preview
@onready var _info: RichTextLabel = $Root/Frame/Layout/Body/DetailPanel/Detail/Info
@onready var _confirm: Button = $Root/Frame/Layout/Footer/Confirm
@onready var _delete: Button = $Root/Frame/Layout/Footer/Delete
@onready var _nav_save: Button = $Root/Frame/Layout/Body/Navigation/Save
@onready var _nav_load: Button = $Root/Frame/Layout/Body/Navigation/Load
@onready var _nav_settings: Button = $Root/Frame/Layout/Body/Navigation/Settings
@onready var _nav_home: Button = $Root/Frame/Layout/Body/Navigation/Home
@onready var _controls: VBoxContainer = $Root/Frame/Layout/Body/DetailPanel/Detail/SettingsControls
@onready var _volume_label: Label = $Root/Frame/Layout/Body/DetailPanel/Detail/SettingsControls/VolumeLabel
@onready var _volume: HSlider = $Root/Frame/Layout/Body/DetailPanel/Detail/SettingsControls/Volume
@onready var _fullscreen: CheckButton = $Root/Frame/Layout/Body/DetailPanel/Detail/SettingsControls/Fullscreen
@onready var _clear_arcade: Button = $Root/Frame/Layout/Body/DetailPanel/Detail/SettingsControls/ClearArcadeRecords
@onready var _status: Label = $Root/Frame/Layout/Footer/Status


## 开始页、平板和两个 Ground 共用这一处打开逻辑；场景缺失只在这里报一次错。
static func open(host: Node, mode := "home") -> void:
	var packed := load(SCENE_PATH) as PackedScene
	if packed == null:
		push_error("系统菜单场景缺失：" + SCENE_PATH)
		return
	var panel := packed.instantiate()
	panel.set("initial_mode", mode)
	host.get_tree().root.add_child(panel)

func _ready() -> void:
	SafeArea.safe_rect_changed.connect(_layout_frame)
	_layout_frame()
	_previous_pause = get_tree().paused
	var current := get_tree().current_scene
	# 用场景能力识别 RPG 现场，避免站内/飞行场景与平板、系统菜单形成资源循环。
	_in_game = is_instance_valid(current) and current.has_method("notification_tablet")
	get_tree().paused = true
	PlayerInputService.push_modal(MODAL_ID)
	_previous_focus = weakref(get_viewport().gui_get_focus_owner()) if get_viewport().gui_get_focus_owner() else null
	$Root/Frame/Layout/Header/Close.text = "返回游戏" if _in_game else "返回主页"
	$Root/Frame/Layout/Header/Close.pressed.connect(_close)
	_nav_save.pressed.connect(_show_saves)
	_nav_load.pressed.connect(_show_loads)
	_nav_settings.pressed.connect(_show_settings)
	_nav_home.pressed.connect(_return_home)
	_nav_save.visible = _in_game
	_nav_home.visible = _in_game
	_confirm.pressed.connect(_confirm_action)
	_delete.pressed.connect(_delete_selected)
	_volume.value_changed.connect(_set_volume)
	for bus in AppSettings.CHANNELS:
		_add_channel(bus)
	_fullscreen.toggled.connect(_set_fullscreen)
	_fullscreen.visible = AppSettings.supports_fullscreen()
	_clear_arcade.pressed.connect(_clear_arcade_records)
	if initial_mode == "save" and _in_game:
		_show_saves()
	elif initial_mode == "load":
		_show_loads()
	elif initial_mode == "settings" or not _in_game:
		_show_settings()
	else:
		_show_home()


func _layout_frame(_rect: Rect2 = Rect2()) -> void:
	SafeArea.apply_offsets($Root/Frame, Vector4.ZERO)


func _exit_tree() -> void:
	PlayerInputService.pop_modal(MODAL_ID)
	if not _scene_replaced:
		get_tree().paused = _previous_pause
	if _previous_focus and is_instance_valid(_previous_focus.get_ref()):
		(_previous_focus.get_ref() as Control).grab_focus()


func _unhandled_input(event: InputEvent) -> void:
	if not event.is_action_pressed(&"ui_cancel"):
		return
	get_viewport().set_input_as_handled()
	if _busy:
		return
	if not _armed_slot.is_empty():
		_disarm()
		if not _selected.is_empty():
			_select_slot(_selected)
	else:
		_close()


func _clear_rows() -> void:
	for child in _rows.get_children():
		# 先摘出容器再排队释放：仍在容器里的旧行会先被下面的 slot_id 查找命中并抢走焦点。
		_rows.remove_child(child)
		child.queue_free()

func _disarm() -> void:
	_armed_slot = ""
	_status.text = ""
	_confirm.text = "保存到此槽位" if _mode == "save" else ("读取此存档" if _mode == "load" else "")
	_clear_arcade.text = "清除街机战绩"

func _set_nav_active(active: String) -> void:
	_nav_save.theme_type_variation = &"SavePrimary" if active == "save" else &"SaveSecondary"
	_nav_load.theme_type_variation = &"SavePrimary" if active == "load" else &"SaveSecondary"
	_nav_settings.theme_type_variation = &"SavePrimary" if active == "settings" else &"SaveSecondary"

func _add_info_line(text: String) -> void:
	var label := Label.new()
	label.text = text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.add_theme_font_size_override("font_size", 24)
	_rows.add_child(label)

func _show_home() -> void:
	_mode = "home"
	_selected = ""
	_disarm()
	_set_nav_active("")
	$Root/Frame/Layout/Header/Title.text = "星海系统"
	$Root/Frame/Layout/Body/ListPanel/List/ListTitle.text = "当前会话"
	_confirm.visible = false
	_delete.visible = false
	$Root/Frame/Layout/Body/DetailPanel/Detail/DetailTitle.text = "暂停菜单"
	_controls.hide()
	_info.show()
	_preview.hide()
	_info.text = "存档会保留当前地点、舰船配置、经济状态、人物关系与世界进度。\n\n自动存档保留最近三份；手动存档提供十五个可覆盖位置。返回标题前会创建自动存档。"
	_clear_rows()
	var state := RpgSession.state
	if state != null:
		var well := state.current_well()
		var station := state.get_station(state.docked_station_id) if not state.docked_station_id.is_empty() else null
		var ship_info := state.active_ship_info()
		_add_info_line("地点：%s" % (well.display_name if well else String(state.current_well_id)))
		_add_info_line("状态：%s" % (("停靠 · " + station.display_name) if station else "航行中"))
		_add_info_line("舰船：%s" % String(ship_info.get("name", state.active_ship_id)))
		_add_info_line("信用点：%s Cr" % state.credits)
		_add_info_line("星历周期：%s" % state.clock.cycle)
	var latest := RpgSaveSlotCatalog.newest()
	if not latest.is_empty():
		var meta := RpgSaveSlotCatalog.metadata(latest)
		_add_info_line("最近存档：%s · %s" % [meta.get("well_name", "未知地点"), meta.get("saved_at_text", "时间未知")])
	else:
		_add_info_line("尚无存档。")
	_nav_save.grab_focus()

func _show_saves() -> void:
	_mode = "save"
	_selected = ""
	_disarm()
	_set_nav_active("save")
	$Root/Frame/Layout/Header/Title.text = "保存游戏"
	$Root/Frame/Layout/Body/ListPanel/List/ListTitle.text = "手动存档位置 · 15 个"
	_confirm.visible = true
	_delete.visible = false
	_info.show()
	_rebuild_slots("manual")

func _show_loads() -> void:
	_mode = "load"
	_selected = ""
	_disarm()
	_set_nav_active("load")
	$Root/Frame/Layout/Header/Title.text = "读取游戏"
	$Root/Frame/Layout/Body/ListPanel/List/ListTitle.text = "自动存档 3 个 · 手动存档 15 个"
	_confirm.visible = true
	_delete.visible = true
	_info.show()
	_rebuild_slots("all")

func _rebuild_slots(filter: String) -> void:
	_clear_rows()
	var entries := RpgSaveSlotCatalog.list()
	var auto_heading_added := false
	var manual_heading_added := false
	var legacy_heading_added := false
	for entry in entries:
		if filter == "manual" and entry.kind != "manual":
			continue
		if filter == "all" and entry.kind == "auto" and not auto_heading_added:
			_add_group_label("自动存档")
			auto_heading_added = true
		if entry.kind == "manual" and not manual_heading_added and filter == "all":
			_add_group_label("手动存档")
			manual_heading_added = true
		if entry.kind == "legacy" and not legacy_heading_added and filter == "all":
			_add_group_label("旧版存档")
			legacy_heading_added = true
		var row := ROW.instantiate() as Button
		var meta: Dictionary = entry.metadata
		if entry.exists:
			var recovery: bool = entry.backup_exists and not FileAccess.file_exists(RpgSaveSlotCatalog.path(entry.slot_id))
			row.text = "%s\n%s · %s%s" % [meta.get("name", entry.slot_id), meta.get("well_name", "地点未知"), meta.get("saved_at_text", "时间未知"), " · 备份可恢复" if recovery else ""]
		else:
			row.text = "%s\n空槽位" % ("自动存档 %d" % entry.index if entry.kind == "auto" else "手动存档 %d" % entry.index)
		row.pressed.connect(_select_slot.bind(entry.slot_id))
		row.set_meta("slot_id", entry.slot_id)
		_rows.add_child(row)
	var target := _selected
	if target.is_empty() and _mode == "load":
		target = RpgSaveSlotCatalog.newest()
	if target.is_empty():
		for row in _rows.get_children():
			if row is Button:
				target = String(row.get_meta("slot_id", ""))
				break
	var focus_row: Button = null
	for row in _rows.get_children():
		if row is Button and String(row.get_meta("slot_id", "")) == target:
			focus_row = row
			break
	if focus_row == null:
		for row in _rows.get_children():
			if row is Button:
				focus_row = row
				target = String(row.get_meta("slot_id", ""))
				break
	if focus_row != null:
		_select_slot(target)
		focus_row.grab_focus()

func _add_group_label(title: String) -> void:
	var label := Label.new()
	label.text = title
	label.add_theme_font_size_override("font_size", 26)
	_rows.add_child(label)

func _load_thumbnail(path: String) -> Texture2D:
	if not FileAccess.file_exists(path):
		return PLACEHOLDER
	var image := Image.load_from_file(path)
	if image == null or image.is_empty():
		return PLACEHOLDER
	return ImageTexture.create_from_image(image)

func _select_slot(slot_id: String) -> void:
	_selected = slot_id
	_disarm()
	var meta := RpgSaveSlotCatalog.metadata(slot_id)
	var save_path := RpgSaveSlotCatalog.path(slot_id)
	var valid := RpgSaveSlotCatalog.exists(slot_id)
	var row_kind := "自动存档" if slot_id.begins_with("auto_") else ("旧版存档" if slot_id == RpgSaveSlotCatalog.LEGACY_ID else "手动存档")
	$Root/Frame/Layout/Body/DetailPanel/Detail/DetailTitle.text = meta.get("name", "%s · 空槽位" % row_kind)
	_controls.hide()
	_info.show()
	_preview.show()
	_confirm.disabled = not valid and _mode == "load"
	_delete.disabled = not slot_id.begins_with("manual_") or not valid
	if not valid:
		_preview.texture = PLACEHOLDER
		_info.text = "[b]存档类型：[/b]%s\n[b]位置：[/b]%s\n[b]状态：[/b]空槽位\n\n%s" % [row_kind, slot_id, "可在存档页面将当前进度保存到此手动位置。" if _mode == "save" and slot_id.begins_with("manual_") else "此位置尚无可读取的存档。"]
		return
	_preview.texture = _load_thumbnail(RpgSaveSlotCatalog.path(slot_id, ".png"))
	if slot_id == RpgSaveSlotCatalog.LEGACY_ID:
		_info.text = "[b]存档类型：[/b]旧版存档\n[b]保存时间：[/b]%s\n\n这是旧版单文件存档。读取后可通过新的手动槽位保存；旧文件不会被自动覆盖。" % meta.get("saved_at_text", "未知")
		return
	var recovery := not FileAccess.file_exists(save_path) and FileAccess.file_exists(save_path + ".bak")
	var lines := ["[b]存档类型：[/b]%s" % row_kind, "[b]槽位：[/b]%s" % slot_id,
		"[b]保存时间：[/b]%s" % meta.get("saved_at_text", "未知"),
		"[b]存档事件：[/b]%s" % meta.get("reason", "未知"),
		"[b]地点：[/b]%s" % meta.get("well_name", "未知")]
	if recovery: lines.append("[b]恢复状态：[/b]主档缺失，将读取有效备份")
	if not String(meta.get("station_name", "")).is_empty(): lines.append("[b]空间站：[/b]%s" % meta.station_name)
	lines.append_array(["[b]状态：[/b]%s" % ("空间站内" if meta.get("scene_kind") == "station" else "航行中"),
		"[b]星历周期：[/b]%s" % meta.get("cycle", "未知"),
		"[b]游戏时间：[/b]%s 秒" % meta.get("play_time_seconds", "未知"),
		"[b]舰船：[/b]%s" % meta.get("ship_name", "未知"),
		"[b]信用点：[/b]%s Cr" % meta.get("credits", "未知"),
		"[b]拥有舰船：[/b]%s" % meta.get("ship_count", "未知"),
		"[b]武器库存：[/b]%s" % meta.get("weapon_count", "未知"),
		"[b]未读通知：[/b]%s" % meta.get("unread_count", "未知"),
		"[b]格式版本：[/b]%s" % meta.get("format_version", "未知")])
	_info.text = "\n".join(lines)

func _capture_thumbnail(slot_id: String) -> void:
	if DisplayServer.get_name() == "headless":
		return
	visible = false
	await RenderingServer.frame_post_draw
	RpgSession.capture_slot_thumbnail(slot_id)
	visible = true

func _confirm_action() -> void:
	if _busy:
		return
	if _mode == "save":
		var index := int(_selected.substr(7)) if _selected.begins_with("manual_") else 0
		if index == 0: return
		if RpgSaveSlotCatalog.exists(_selected) and _armed_slot != _selected:
			_armed_slot = _selected
			_confirm.text = "再次确认覆盖"
			_status.text = "再次点击确认覆盖；第一次点击不会改动槽位。"
			return
		_busy = true
		var slot_id := RpgSaveSlotCatalog.id("manual", index)
		var result := RpgSession.save_manual_slot(index)
		_disarm()
		if result.ok:
			_confirm.disabled = true
			await _capture_thumbnail(slot_id)
			_confirm.disabled = false
			_rebuild_slots("manual")
			_select_slot(slot_id)
		_status.text = result.reason
		_busy = false
	elif _mode == "load" and not _selected.is_empty():
		if _armed_slot != _selected:
			_armed_slot = _selected
			_confirm.text = "再次确认读取"
			_status.text = "再次点击确认读取；当前未保存进度将被替换。"
			return
		_busy = true
		var result := RpgSession.load_slot(_selected)
		if result.ok:
			_scene_replaced = true
			close_panel()
		else:
			_status.text = "读取失败：" + result.reason
			_busy = false

func _delete_selected() -> void:
	if not _selected.begins_with("manual_"): return
	if _armed_slot != "delete:" + _selected:
		_armed_slot = "delete:" + _selected
		_status.text = "再次点击删除按钮确认删除这个手动存档。"
		return
	var index := int(_selected.substr(7))
	var result := RpgSaveSlotCatalog.remove_manual(index)
	_armed_slot = ""
	_selected = ""
	_rebuild_slots("all")
	_status.text = result.reason

func _show_settings() -> void:
	_mode = "settings"
	_selected = ""
	_disarm()
	_set_nav_active("settings")
	$Root/Frame/Layout/Header/Title.text = "设置"
	$Root/Frame/Layout/Body/ListPanel/List/ListTitle.text = "显示与操作"
	_confirm.visible = false
	_delete.visible = false
	_clear_rows()
	var label := Label.new()
	label.text = "音量与全屏设置会立即应用并保存到本机；街机战绩可在右侧清除。" if AppSettings.supports_fullscreen() else "音量设置会立即应用并保存到本机；街机战绩可在右侧清除。"
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_rows.add_child(label)
	$Root/Frame/Layout/Body/DetailPanel/Detail/DetailTitle.text = "游戏设置"
	_preview.hide()
	_info.hide()
	_controls.show()
	var volume: float = AppSettings.load_volume()
	AppSettings.apply_volume(volume)
	_volume.set_value_no_signal(volume)
	_update_volume_text(volume)
	_fullscreen.set_pressed_no_signal(AppSettings.load_fullscreen())
	_volume.grab_focus()


func _update_volume_text(value: float) -> void:
	_volume_label.text = "总音量：%d %%" % roundi(value * 100.0)


func _set_volume(value: float) -> void:
	_update_volume_text(value)
	AppSettings.apply_volume(value)
	AppSettings.save_volume(value)

func _set_fullscreen(enabled: bool) -> void:
	AppSettings.apply_fullscreen(enabled)
	AppSettings.save_fullscreen(enabled)


## 清除街机战绩沿用删除手动档的二次确认；确认后通知仍在场景树里的首页与街机页刷新。
func _clear_arcade_records() -> void:
	var total := ArcadeLeaderboard.count()
	if total <= 0:
		_armed_slot = ""
		_clear_arcade.text = "清除街机战绩"
		_status.text = "暂无街机战绩可清除。"
		return
	if _armed_slot != "clear_arcade":
		_armed_slot = "clear_arcade"
		_clear_arcade.text = "再次点击确认清除"
		_status.text = "再次点击确认清除全部街机战绩；此操作无法恢复。"
		return
	var result := ArcadeLeaderboard.clear()
	_armed_slot = ""
	_clear_arcade.text = "清除街机战绩"
	if bool(result.get("ok", false)):
		get_tree().call_group(LISTENER_GROUP, "refresh_records")
		_status.text = "已清除 %d 条街机战绩。" % int(result.get("removed", total))
	else:
		_status.text = "清除街机战绩失败，请稍后重试。"

func _return_home() -> void:
	if _confirmed_home or _busy:
		return
	_busy = true
	visible = false
	if DisplayServer.get_name() == "headless":
		await get_tree().process_frame
	else:
		await RenderingServer.frame_post_draw
	# 返回标题前退出任何 RPG 多人房间（房主停服并断开客户端；客户端断开并清理只读视图）。
	RpgSession.leave_net_room("return_to_home")
	var had_state := RpgSession.state != null
	var result := {"ok": false}
	if had_state:
		result = RpgSession.autosave("返回标题前自动保存", false)
		if bool(result.get("ok", false)):
			await RpgSession.capture_autosave_thumbnail(String(result.get("slot_id", "")))
		else:
			push_warning("返回标题前自动存档失败：" + String(result.get("reason", "")))
	var changed := SceneManager.change_scene("start_page")
	if changed != OK:
		_busy = false
		visible = true
		_status.text = "无法返回标题。"
		return
	_confirmed_home = true
	_scene_replaced = true
	close_panel()
	get_tree().paused = false
	if had_state and not bool(result.get("ok", false)):
		NotificationService.show("自动存档失败；本次未保存进度未写入磁盘", "", 4.5, NotificationHud.Style.NEUTRAL)

func _close() -> void:
	close_panel()

func close_panel() -> void:
	if is_inside_tree(): queue_free()

func _add_channel(bus: StringName) -> void:
	var row := HBoxContainer.new()
	var label := Label.new()
	var slider := HSlider.new()
	label.custom_minimum_size.x = 255
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.custom_minimum_size = Vector2(190, 48)
	slider.max_value = 1.0
	slider.step = 0.01
	var index := AudioServer.get_bus_index(bus)
	slider.value = AudioServer.get_bus_volume_linear(index)
	var display := func(value: float) -> void:
		label.text = "%s  %d%%" % [AppSettings.CHANNELS[bus], roundi(value * 100)]
	display.call(slider.value)
	slider.value_changed.connect(display)
	slider.value_changed.connect(func(value: float) -> void: AppSettings.set_channel(bus, value))
	row.add_child(label)
	row.add_child(slider)
	_controls.add_child(row)
	_controls.move_child(row, _fullscreen.get_index())
