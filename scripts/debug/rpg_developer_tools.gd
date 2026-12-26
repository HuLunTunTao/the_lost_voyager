extends CanvasLayer

signal organization_requested(subject: String)

## 仅用于调试构建的 RPG 运行时工具；背景改动保留到离开当前重力井。
const EntityMap := preload("res://scripts/debug/rpg_entity_map.gd")
const EntityMarker := preload("res://scripts/debug/rpg_entity_marker.gd")
const CameraZoom := preload("res://scripts/camera/camera_zoom.gd")
## 预设外观由对应场景负责；新增预设时在此登记，确保导出时也包含场景。
const CELESTIAL_PRESETS: Array[Dictionary] = [
	{"name": "蓝绿行星", "scene": preload("res://scene/vfx/celestial_presets/blue_world.tscn")},
	{"name": "赤铁行星", "scene": preload("res://scene/vfx/celestial_presets/rust_world.tscn")},
	{"name": "紫灰行星", "scene": preload("res://scene/vfx/celestial_presets/violet_world.tscn")},
	{"name": "金色恒星", "scene": preload("res://scene/vfx/celestial_presets/golden_star.tscn")},
	{"name": "橙红恒星", "scene": preload("res://scene/vfx/celestial_presets/red_star.tscn")},
	{"name": "蓝白恒星", "scene": preload("res://scene/vfx/celestial_presets/blue_star.tscn")},
]
const BODY_PROPERTIES: Array[String] = ["position", "body_diameter", "modulate", "visible"]
const PLANET_PROPERTIES: Array[String] = ["abyss_color", "ocean_color", "coast_color", "land_color", "highland_color", "ice_color", "cloud_dark_color", "cloud_bright_color", "atmosphere_inner_color", "atmosphere_outer_color", "cloud_cover", "cloud_shadows", "pixel_cells", "surface_cells", "surface_secondary", "surface_style", "ring_enabled", "ring_angle", "ring_color", "animation_speed", "sun_direction"]
const STAR_PROPERTIES: Array[String] = ["dark_color", "mid_color", "bright_color", "glow_color", "corona_color", "pixel_cells", "noise_scale", "color_bands", "animation_speed"]

var _flight := false
var ground: Node2D
var ship: Ship
var camera: Camera2D
var state: UniverseState
var free_camera: bool = false
var _open: bool = false
var _click_action: StringName = &""
var _panel: PanelContainer
var _dragging: bool = false
var _drag_offset: Vector2
var _status: Label
var _body_list: ItemList
var _body_editor: VBoxContainer
var _ship_editor: VBoxContainer
var _free_toggle: CheckButton
var _output: TextEdit
var _selected: Node2D
var _preset_selector: OptionButton
var _pending_preset: int = -1
var _original: Array[Dictionary] = []
var _original_background: Color
var _original_nebula: NebulaSettings
var _nebula_toggle: CheckButton
var _nebula_color: ColorPickerButton
var _nebula_strength: SpinBox
var _nebula_scale: SpinBox
var _region_list_button: Button
var _region_popup: PanelContainer
var _region_overlay: Control
var _region_search: LineEdit
var _region_summary: Label
var _region_list: ItemList
var _region_detail: Label
var _region_confirm: Button
var _entity_page: VBoxContainer
var _entity_map
var _entity_marker
var _entity_list: ItemList
var _entity_detail: Label
var _entity_selected_id: int = 0
var _entity_ids: Array[int] = []
var _entity_refresh_left: float = 0.0
var _time_page: VBoxContainer
var _time_label: Label


func setup(owner_ground: Node2D, player: Ship, view: Camera2D, session: UniverseState) -> void:
	_flight = true
	ground = owner_ground
	ship = player
	camera = view
	state = session


func setup_station(session: UniverseState) -> void:
	state = session


func _ready() -> void:
	layer = 80
	if _flight:
		_prepare_flight()
	_build_ui()
	_panel.hide()
	get_viewport().size_changed.connect(_on_viewport_resized)


func _prepare_flight() -> void:
	_separate_celestial_layers()
	_snapshot_background()
	_entity_marker = EntityMarker.new()
	add_child(_entity_marker)
	_entity_marker.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_entity_marker.hide()


func _exit_tree() -> void:
	# Godot may release autoloads before the station hierarchy during application shutdown.
	if not _flight and is_instance_valid(RpgSession):
		RpgSession.reset_debug_time_scale()
	if _open and is_instance_valid(PlayerInputService):
		PlayerInputService.pop_modal(&"developer_tools")


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F10:
		if _open or not PlayerInputService.has_open_modal():
			_set_open(not _open)
			get_viewport().set_input_as_handled()
		return
	if not _open:
		return
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
		if _region_popup != null and _region_popup.visible:
			_close_region_popup()
		elif _click_action != &"":
			_click_action = &""
			_set_status("已取消点选")
		else:
			_set_open(false)
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT and _click_action != &"":
		_handle_world_click(event.position)
		get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	if _open and _time_page != null and _time_page.is_visible_in_tree():
		_refresh_time_label()
	if not _open or not _flight:
		return
	_entity_marker.visible = _entity_page != null and _entity_page.is_visible_in_tree()
	if _entity_page != null and _entity_page.is_visible_in_tree():
		_entity_refresh_left -= delta
		if _entity_refresh_left <= 0.0:
			_entity_refresh_left = 0.5
			_refresh_entities()
	if not free_camera or get_viewport().gui_get_focus_owner() is LineEdit:
		return
	var movement := Vector2(float(Input.is_key_pressed(KEY_D)) - float(Input.is_key_pressed(KEY_A)), float(Input.is_key_pressed(KEY_S)) - float(Input.is_key_pressed(KEY_W)))
	if movement != Vector2.ZERO:
		camera.global_position += movement.normalized() * 900.0 * delta / camera.zoom.x


func close() -> void:
	_set_open(false)


func _set_open(value: bool) -> void:
	if _open == value:
		return
	_open = value
	_panel.visible = value
	if _flight:
		_entity_marker.visible = value and _entity_page.is_visible_in_tree()
	_click_action = &""
	_dragging = false
	if value:
		PlayerInputService.push_modal(&"developer_tools")
		_clamp_panel()
		if _flight:
			_refresh_ship()
			_refresh_bodies()
		_set_status("工具已打开 · 飞船输入已暂停" if _flight else "工具已打开 · 港内行走已暂停")
	else:
		if not _flight: RpgSession.reset_debug_time_scale()
		_close_region_popup()
		free_camera = false
		if _flight:
			_free_toggle.set_pressed_no_signal(false)
		PlayerInputService.pop_modal(&"developer_tools")


func _build_ui() -> void:
	_panel = PanelContainer.new()
	_panel.name = "DeveloperPanel"
	# 顶栏占据屏幕上缘，飞船 HUD 位于右侧；工具放在左下方保留两者可读。
	_panel.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT)
	_panel.offset_left = 20
	_panel.offset_right = 600
	_panel.offset_top = 190
	_panel.offset_bottom = 950
	_panel.theme = _make_theme()
	_panel.add_theme_stylebox_override("panel", _box(Color("#0a141cf5"), Color("#42606b"), 18, 2))
	add_child(_panel)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 12)
	_panel.add_child(column)
	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", 12)
	column.add_child(header)
	var heading := VBoxContainer.new()
	heading.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	heading.add_theme_constant_override("separation", 3)
	heading.mouse_filter = Control.MOUSE_FILTER_STOP
	heading.mouse_default_cursor_shape = Control.CURSOR_MOVE
	heading.tooltip_text = "拖动标题栏移动面板"
	heading.gui_input.connect(_on_header_input)
	header.add_child(heading)
	var eyebrow := Label.new()
	eyebrow.text = "DEV  /  FLIGHT LAB" if _flight else "DEV  /  STATION"
	eyebrow.add_theme_font_size_override("font_size", 14)
	eyebrow.add_theme_color_override("font_color", Color("#79c9bd"))
	eyebrow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	heading.add_child(eyebrow)
	var title := Label.new()
	title.text = "开发者工具"
	title.add_theme_font_size_override("font_size", 26)
	title.add_theme_color_override("font_color", Color("#f4e8cc"))
	title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	heading.add_child(title)
	_button(header, "关闭  F10", func() -> void: _set_open(false))
	var status_box := PanelContainer.new()
	status_box.add_theme_stylebox_override("panel", _box(Color("#152932"), Color("#274650"), 10, 1))
	column.add_child(status_box)
	_status = Label.new()
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status.add_theme_font_size_override("font_size", 17)
	_status.add_theme_color_override("font_color", Color("#b4d2ce"))
	status_box.add_child(_status)
	var tabs := TabContainer.new()
	tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	column.add_child(tabs)
	if _flight:
		_build_navigation(tabs)
	var organizations := _tab(tabs,"组织")
	var tools := preload("res://scene/debug/organization_tools.tscn").instantiate()
	tools.state = state
	tools.inspect_requested.connect(_inspect_organization)
	tools.status_changed.connect(_set_status)
	organizations.add_child(tools)
	var accounts := _tab(tabs, "ICB")
	var ledger_view := RpgAccountLedgerView.new()
	ledger_view.original = state
	accounts.add_child(ledger_view)
	var governance := _tab(tabs,"区域治理")
	var governance_debug := RpgGovernanceDebug.new()
	governance_debug.original = state
	governance.add_child(governance_debug)
	governance.visibility_changed.connect(func() -> void:
		if governance.is_visible_in_tree():
			governance_debug._refresh())
	var notifications := _tab(tabs, "通知")
	var notification_panel := RpgDeveloperNotificationPanel.new()
	notification_panel.session = state
	notification_panel.on_status = _set_status
	notifications.add_child(notification_panel)
	if _flight:
		_build_flight_tabs(tabs)
	var test_points := _tab(tabs,"测试点")
	var test_points_panel := preload("res://scene/debug/developer_test_points.tscn").instantiate() as RpgDeveloperTestPoints
	test_points_panel.state = state
	test_points_panel.offer_civil_bench = not _flight and state!=null and not state.docked_station_id.is_empty()
	test_points_panel.status_changed.connect(_set_status)
	test_points.add_child(test_points_panel)
	if not _flight:
		_build_time_tab(tabs)


func _build_time_tab(tabs: TabContainer) -> void:
	_time_page = _tab(tabs,"时间")
	_section(_time_page,"驻港调试","只在停靠时可用。倍速影响实时游戏，离开本页或打开其他窗口自动归一。")
	var speed_row := HBoxContainer.new()
	_time_page.add_child(speed_row)
	_button(speed_row,"原速",func() -> void: _set_time_speed(1))
	_button(speed_row,"2×",func() -> void: _set_time_speed(2))
	_button(speed_row,"4×",func() -> void: _set_time_speed(4))
	_section(_time_page,"经济时钟步进","仅在原速可用。按真实周期结算，不快进物理画面；不可撤销。")
	var step_row := HBoxContainer.new()
	_time_page.add_child(step_row)
	_button(step_row,"下个周期",func() -> void: _step_clock(1))
	_button(step_row,"推进 5 周期",func() -> void: _step_clock(5))
	_button(_time_page,"到下批公售零件入库（最多 10 周期）",func() -> void: _step_clock(10,true))
	_time_label = Label.new()
	_time_label.name = "DebugTimeStatus"
	_time_page.add_child(_time_label)
	_time_page.visibility_changed.connect(func() -> void:
		if not is_instance_valid(RpgSession): return
		if not _time_page.is_visible_in_tree(): RpgSession.reset_debug_time_scale()
		else: _refresh_time_label()
	)


func _refresh_time_label() -> void:
	if not state or not _time_label: return
	_time_label.text = "第 %d 周期 · 游戏秒 %d · 实时 %d×" % [state.clock.cycle,state.clock.seconds,RpgSession.debug_time_scale()]


func _set_time_speed(scale: int) -> void:
	if not RpgSession.set_debug_time_scale(scale):
		_set_status("仅在正常驻港的开发者工具中可调整实时倍率。")
	else:
		_set_status("实时倍率 %d×；离开本页会恢复原速。" % scale)
	_refresh_time_label()


func _step_clock(cycles: int, parts: bool = false) -> void:
	var result := RpgSession.debug_advance_clock(cycles,parts)
	if result.reason==&"unavailable":
		_set_status("时钟步进需要驻港、原速，并且没有其他模态窗口。")
	elif parts and not result.ok:
		_set_status("已推进 %d 游戏秒，限额内没有新零件入库。" % result.elapsed)
	else:
		_set_status("已实际结算 %d 游戏秒。" % result.elapsed)
	_refresh_time_label()


func _inspect_organization(subject: String) -> void:
	close()
	organization_requested.emit(subject)


func _build_navigation(tabs: TabContainer) -> void:
	var navigation := _tab(tabs, "导航")
	_section(navigation, "区域传送", "打开区域列表查询后直接跃迁；切换前同步当前舰船状态。")
	_region_list_button = _button(navigation, _region_button_text(), _open_region_popup)
	_section(navigation, "位置与视角", "在太空画面中点选目标，按 Esc 取消。")
	_button(navigation, "点击传送飞船", func() -> void:
		_click_action = &"teleport"
		_set_status("点击太空传送 · 边界外的位置会被限制")
	)
	var free := CheckButton.new()
	_free_toggle = free
	free.text = "自由视角（WASD 平移）"
	navigation.add_child(free)
	_label(navigation, "视角缩放")
	var zoom := _spin(navigation, CameraZoom.MIN, CameraZoom.MAX, 0.05, camera.zoom.x)
	zoom.value_changed.connect(func(value: float) -> void:
		if free_camera:
			camera.zoom = Vector2(value, value)
		elif ground != null and ground.has_method("set_camera_zoom"):
			ground.call("set_camera_zoom", value)
		else:
			camera.zoom = Vector2(value, value))
	free.toggled.connect(func(on: bool) -> void:
		free_camera = on
		zoom.min_value = 0.2 if on else CameraZoom.MIN
		zoom.max_value = 3.0 if on else CameraZoom.MAX
		if on:
			zoom.set_value_no_signal(camera.zoom.x)
		elif ground != null and ground.has_method("camera_zoom_target"):
			var target := float(ground.call("camera_zoom_target"))
			if ground.has_method("set_camera_zoom"):
				ground.call("set_camera_zoom", target, false)
			zoom.set_value_no_signal(target))
	_button(navigation, "视角回到飞船", func() -> void: camera.global_position = ship.global_position)


func _build_flight_tabs(tabs: TabContainer) -> void:
	_ship_editor = _tab(tabs, "飞船")
	_entity_page = _tab(tabs, "实体")
	_build_entity_page()
	var background := _tab(tabs, "背景")
	_section(background, "星空与天体", "修改仅对当前区域生效，可随时还原。")
	_label(background, "星空底色（整片背景）")
	var sky := ColorPickerButton.new()
	sky.color = _background_color()
	sky.custom_minimum_size.y = 36
	background.add_child(sky)
	sky.color_changed.connect(func(color: Color) -> void: _set_background_color(color))
	_build_nebula_editor(background)
	_label(background, "天体：位置为各自视差层的局部坐标")
	_body_list = ItemList.new()
	_body_list.custom_minimum_size.y = 110
	background.add_child(_body_list)
	_body_list.item_selected.connect(func(index: int) -> void:
		_selected = instance_from_id(int(_body_list.get_item_metadata(index))) as Node2D
		_refresh_body_editor()
	)
	_label(background, "选择编辑器预设")
	_preset_selector = OptionButton.new()
	for preset in CELESTIAL_PRESETS:
		_preset_selector.add_item(preset.name)
	background.add_child(_preset_selector)
	_button(background, "点击太空放置所选天体", _begin_add)
	_body_editor = VBoxContainer.new()
	background.add_child(_body_editor)
	_button(background, "还原本区域背景", func() -> void:
		_restore_background()
		sky.color = _background_color()
	)
	_button(background, "生成并复制背景参数", _export_background)
	_output = TextEdit.new()
	_output.custom_minimum_size.y = 160
	_output.editable = false
	_output.placeholder_text = "导出后显示 Godot 节点参数，并复制到剪贴板。"
	background.add_child(_output)
	_build_region_popup()


func _build_entity_page() -> void:
	_section(_entity_page, "区域实体", "可点选战场、示意图或列表；详情每 0.5 秒更新。")
	_button(_entity_page, "在战场上点选飞船", func() -> void:
		_click_action = &"inspect_ship"
		_set_status("点击画面上的飞船查看；按 Esc 取消")
	)
	_entity_map = EntityMap.new()
	_entity_page.add_child(_entity_map)
	_entity_map.entity_selected.connect(_select_entity)
	_label(_entity_page, "青色：友方  红色：敌方  金色：设施")
	_entity_list = ItemList.new()
	_entity_list.custom_minimum_size.y = 130
	_entity_page.add_child(_entity_list)
	_entity_list.item_selected.connect(func(index: int) -> void:
		_select_entity(int(_entity_list.get_item_metadata(index)))
	)
	_button(_entity_page, "视角定位到所选实体", func() -> void:
		if _entity_selected_id == 0:
			_set_status("请先选择实体")
			return
		var entity := instance_from_id(_entity_selected_id) as Node2D
		if is_instance_valid(entity) and not entity.is_queued_for_deletion():
			free_camera = true
			_free_toggle.set_pressed_no_signal(true)
			camera.global_position = entity.global_position
			_set_status("已定位实体；自由视角已开启")
	)
	_section(_entity_page, "实时详情", "NPC 意图来自原生决策快照。")
	_entity_detail = Label.new()
	_entity_detail.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_entity_detail.add_theme_constant_override("line_spacing", 5)
	_entity_detail.text = "选择实体以查看详情。"
	_entity_page.add_child(_entity_detail)


func _collect_entities(node: Node, result: Array[Node2D]) -> void:
	if node.is_queued_for_deletion():
		return
	if node is Combatant or node is JumpGate:
		result.append(node as Node2D)
	# 船体子树中的武器、特效不是独立地图实体。
	if node is Ship:
		return
	for child in node.get_children():
		_collect_entities(child, result)


func _refresh_entities() -> void:
	var entities: Array[Node2D] = []
	for path in ["Ships", "WorldObjects"]:
		var root := ground.get_node_or_null(path)
		if root != null:
			_collect_entities(root, entities)
	var ids: Array[int] = []
	var map_entries: Array[Dictionary] = []
	for entity in entities:
		var id := entity.get_instance_id()
		ids.append(id)
		var color := Color("#e8bf72")
		if entity is Ship:
			color = Color("#ef7671") if (entity as Ship).team_id != 0 else Color("#80cfc9")
		map_entries.append({"id": id, "position": ground.to_local(entity.global_position), "color": color,
			"kind": "ship" if entity is Ship else "facility"})
	if ids != _entity_ids:
		_entity_ids = ids
		_entity_list.clear()
		for entity in entities:
			var index := _entity_list.item_count
			_entity_list.add_item(_entity_name(entity))
			_entity_list.set_item_metadata(index, entity.get_instance_id())
			if entity.get_instance_id() == _entity_selected_id:
				_entity_list.select(index)
	_entity_map.set_entities(map_entries, _entity_selected_id)
	if _entity_selected_id == 0:
		_entity_detail.text = "选择实体以查看详情。"
	elif not ids.has(_entity_selected_id):
		_entity_detail.text = "所选实体已离开场景或被销毁。"
	else:
		var entity := instance_from_id(_entity_selected_id) as Node2D
		_entity_detail.text = _describe_entity(entity) if is_instance_valid(entity) else "所选实体已失效。"


func _select_entity(id: int) -> void:
	_entity_selected_id = id
	_entity_marker.selected_id = id
	_entity_marker.queue_redraw()
	for index in _entity_list.item_count:
		if int(_entity_list.get_item_metadata(index)) == id:
			_entity_list.select(index)
			_entity_list.ensure_current_is_visible()
			break
	_refresh_entities()


func _entity_name(entity: Node2D) -> String:
	if entity is Ship:
		var vessel := entity as Ship
		return "%s · %s" % ["玩家" if vessel.use_player_pilot else ("友方舰" if vessel.team_id == 0 else "敌方舰"), _ship_name(vessel)]
	if entity is SpaceStation:
		return "空间站 · %s" % entity.name
	if entity is StationTurret:
		return "炮台 · %s" % entity.name
	if entity is JumpGate:
		return "跃迁门 · %s" % entity.name
	return "实体 · %s" % entity.name


func _ship_name(vessel: Ship) -> String:
	if vessel.use_player_pilot:
		return String(state.active_ship_info().get("name", vessel.name))
	var node_name := String(vessel.name)
	if node_name.begins_with("Wingmate_"):
		var pilot_id := StringName(node_name.trim_prefix("Wingmate_"))
		var pilot_info: Dictionary = state.wingmate_catalog.get(pilot_id, {})
		if pilot_info.has("name"):
			return "%s的飞船" % String(pilot_info["name"])
	for info in state.ship_catalog.values():
		if String(info.get("scene_path", "")) == vessel.scene_file_path and not vessel.scene_file_path.is_empty():
			return "%s（%s）" % [String(info.get("name", vessel.name)), vessel.name]
	return node_name


func _describe_entity(entity: Node2D) -> String:
	var lines := PackedStringArray([_entity_name(entity), "位置：%s" % str(ground.to_local(entity.global_position).round())])
	if entity is Combatant:
		var combatant := entity as Combatant
		lines.append("阵营：%d　状态：%s%s" % [combatant.team_id, "已死亡" if combatant.is_combat_dead() else "存活", " · 无敌" if combatant.invincible else ""])
	if entity is Ship:
		var vessel := entity as Ship
		lines.append("舰船名称：%s" % _ship_name(vessel))
		lines.append("场景节点：%s　实例 ID：%d" % [vessel.name, vessel.get_instance_id()])
		lines.append("船体：%d / %d　护盾：%.0f / %.0f" % [vessel.hp, vessel.hp_max, vessel.shield, vessel.shield_max])
		lines.append("散热余量：%.1f / %.1f%s" % [vessel.cooling_remaining, vessel.heat_capacity, "（无限）" if vessel.overheat_disabled else ""])
		lines.append("速度：%.1f　推进：%s" % [vessel.velocity.length(), "是" if vessel.is_thrusting else "否"])
		lines.append("速度向量：%s　朝向：%s" % [str(vessel.velocity.round()), str(vessel.facing_direction().snapped(Vector2(0.01, 0.01)))])
		lines.append("推进加速度：%.1f　转向速度：%.1f" % [vessel.propulsion_acceleration, vessel.rotation_speed])
		lines.append("升温：%.1f / 秒　散热：%.1f / 秒" % [vessel.loadout.heat_per_second, vessel.loadout.cooling_per_second])
		lines.append("护盾恢复：%.1f / 秒　延迟：%.1f 秒" % [vessel.shield_regen_per_sec, vessel.shield_regen_delay])
		if vessel.loadout != null:
			lines.append("装甲减免　动能 %.0f%%  能量 %.0f%%  爆炸 %.0f%%" % [vessel.loadout.kinetic_resist * 100.0, vessel.loadout.energy_resist * 100.0, vessel.loadout.explosive_resist * 100.0])
		for index in vessel.weapon_slots.size():
			var slot := vessel.weapon_slots[index]
			if is_instance_valid(slot.weapon):
				lines.append("%s：%s  弹药 %d / %d%s" % ["QWER"[index], slot.weapon.get("display_name"), slot.weapon.ammo, slot.weapon.max_ammo, "（无限）" if vessel.infinite_ammo else ""])
				if vessel.loadout != null and index < vessel.loadout.weapons.size() and vessel.loadout.weapons[index] != null:
					var definition := vessel.loadout.weapons[index]
					lines.append("　伤害 %d　冷却 %.2f 秒　每发 %d" % [definition.damage, definition.cooldown, definition.ammo_cost])
					lines.append("　弹药恢复 %.1f / 秒　射程 %.0f" % [definition.ammo_regen_per_sec, definition.max_range])
		var pilot := vessel.get_node_or_null("Pilot")
		if pilot is NpcPilot:
			_append_npc_details(lines, pilot as NpcPilot)
		elif vessel.use_player_pilot:
			lines.append("驾驶员：玩家")
	elif entity is Building:
		var building := entity as Building
		lines.append("耐久：%d / %d" % [building.hp, building.hp_max])
	elif entity is StationTurret:
		var turret := entity as StationTurret
		lines.append("耐久：%d / %d" % [turret.hp, turret.hp_max])
	elif entity is JumpGate:
		lines.append("跃迁门半径：%.0f" % (entity as JumpGate).gate_radius)
	return "\n".join(lines)


func _append_npc_details(lines: PackedStringArray, pilot: NpcPilot) -> void:
	lines.append("")
	lines.append("NPC 决策 · %s" % pilot.active_decision_backend())
	if pilot.active_decision_backend() != "native":
		lines.append("决策快照不可用：%s" % pilot.native_last_error)
		return
	var snapshot := pilot.native_inspect()
	var state_names := {"Idle": "待机", "Attack": "攻击", "Flee": "撤退", "Guard": "守卫", "Return": "返回", "Travel": "航行"}
	var mode := String(snapshot.get("state", ""))
	lines.append("状态：%s（%s）" % [state_names.get(mode, "未知"), mode])
	var target_id := int(snapshot.get("target_id", 0))
	var target: Object = instance_from_id(target_id) if target_id != 0 else null
	if is_instance_valid(target) and target is Node2D and not (target as Node).is_queued_for_deletion():
		lines.append("当前目标：%s" % _entity_name(target as Node2D))
	else:
		lines.append("当前目标：无")
	lines.append("移动目标：%s" % str(snapshot.get("move_goal", Vector2.ZERO)))
	lines.append("瞄准点：%s　主武器槽：%s" % [str(snapshot.get("aim_point", Vector2.ZERO)), str(snapshot.get("primary_slot", -1))])
	var nearest := float(snapshot.get("nearest", INF))
	lines.append("最近威胁距离：%s" % ("%.0f" % nearest if is_finite(nearest) else "无"))
	if bool(snapshot.get("last_seen_valid", false)):
		lines.append("最近发现位置：%s" % str(snapshot.get("last_seen_pos", Vector2.ZERO)))
	lines.append("期望交战距离：%.0f　最大射程：%.0f" % [float(snapshot.get("desired_range", 0.0)), float(snapshot.get("max_range", 0.0))])
	lines.append("允许推进：%s　允许开火：%s" % ["是" if snapshot.get("allow_thrust", false) else "否", "是" if snapshot.get("allow_fire", false) else "否"])
	lines.append("散热余量低：%s　决策次数：%d" % ["是" if pilot.low_cooling else "否", int(snapshot.get("full_poll_count", 0))])
	if pilot.profile != null:
		var personalities := ["普通", "激进", "防御", "胆怯"]
		var personality := int(pilot.profile.personality)
		lines.append("性格：%s　职责：%s" % [personalities[personality] if personality >= 0 and personality < personalities.size() else "未知", "守卫" if pilot.profile.duty == NpcProfile.Duty.GUARD else "自由"])
		lines.append("追击半径：%.0f　警戒半径：%.0f" % [pilot.profile.effective_engage_radius(), pilot.profile.leash_radius])
		lines.append("撤退阈值：%.0f%%　决策频率：%.1f Hz" % [pilot.profile.flee_hp_ratio * 100.0, pilot.profile.decision_hz])
	if pilot.command != null:
		var firing := PackedStringArray()
		for index in mini(4, pilot.command.fire_slots.size()):
			if pilot.command.fire_slots[index] or (index < pilot.command.fire_held.size() and pilot.command.fire_held[index]):
				firing.append("QWER"[index])
		lines.append("当前指令：%s　制动：%.2f" % ["推进" if pilot.command.thrusting else "不推进", pilot.command.brake_strength])
		lines.append("瞄准方向：%s　开火槽：%s" % [str(pilot.command.aim_direction.snapped(Vector2(0.01, 0.01))), "、".join(firing) if not firing.is_empty() else "无"])
	if is_instance_valid(pilot.guard_target):
		lines.append("守卫对象：%s" % _entity_name(pilot.guard_target))


func _build_region_popup() -> void:
	_region_overlay = Control.new()
	_region_overlay.name = "RegionPopupOverlay"
	_region_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	_region_overlay.visible = false
	_region_overlay.gui_input.connect(_on_region_overlay_input)
	add_child(_region_overlay)
	_region_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_region_popup = PanelContainer.new()
	_region_popup.name = "RegionPopup"
	_region_popup.theme = _panel.theme
	_region_popup.add_theme_stylebox_override("panel", _box(Color("#0a141cf5"), Color("#42606b"), 18, 2))
	_region_popup.custom_minimum_size = Vector2(540.0, 520.0)
	_region_popup.visible = false
	add_child(_region_popup)

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 10)
	_region_popup.add_child(column)
	var title := Label.new()
	title.text = "区域列表"
	title.add_theme_font_size_override("font_size", 24)
	title.add_theme_color_override("font_color", Color("#f4e8cc"))
	column.add_child(title)
	var hint := Label.new()
	hint.text = "可按区域名、定位、站点或 ID 查询；双击列表项可直接跃迁。"
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", 15)
	hint.add_theme_color_override("font_color", Color("#9eb8b4"))
	column.add_child(hint)
	_region_search = LineEdit.new()
	_region_search.placeholder_text = "搜索区域"
	_region_search.clear_button_enabled = true
	_region_search.gui_input.connect(_on_region_search_input)
	_region_search.text_changed.connect(func(_text: String) -> void: _refresh_region_list())
	_region_search.text_submitted.connect(func(_text: String) -> void: _confirm_region_teleport())
	column.add_child(_region_search)
	_region_summary = Label.new()
	_region_summary.add_theme_font_size_override("font_size", 15)
	_region_summary.add_theme_color_override("font_color", Color("#9eb8b4"))
	column.add_child(_region_summary)
	_region_list = ItemList.new()
	_region_list.custom_minimum_size = Vector2(0.0, 260.0)
	_region_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_region_list.allow_reselect = true
	_region_list.item_selected.connect(func(_index: int) -> void: _update_region_detail())
	_region_list.item_activated.connect(_on_region_activated)
	column.add_child(_region_list)
	_region_detail = Label.new()
	_region_detail.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_region_detail.add_theme_font_size_override("font_size", 16)
	_region_detail.add_theme_color_override("font_color", Color("#b4d2ce"))
	column.add_child(_region_detail)
	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", 10)
	column.add_child(actions)
	_region_confirm = _button(actions, "跃迁到所选区域", _confirm_region_teleport)
	_region_confirm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_button(actions, "关闭", _close_region_popup)


func _region_button_text() -> String:
	var current := state.current_well()
	return "选择区域…" if current == null else "选择区域…（当前：%s）" % current.display_name


func _open_region_popup() -> void:
	if not _open or _region_popup == null:
		return
	_click_action = &""
	if _region_list_button != null:
		_region_list_button.text = _region_button_text()
	_region_overlay.show()
	_region_popup.show()
	_region_popup.size = Vector2(540.0, 520.0)
	_region_search.text = ""
	_refresh_region_list()
	_position_region_popup()
	_region_search.grab_focus()
	_set_status("区域列表 · 输入关键词查询，双击或回车跃迁")


func _close_region_popup() -> void:
	if _region_popup != null:
		_region_popup.hide()
	if _region_overlay != null:
		_region_overlay.hide()
	if _region_search != null and _region_search.has_focus():
		_region_search.release_focus()


func _on_region_overlay_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed:
		_close_region_popup()
		get_viewport().set_input_as_handled()


func _on_region_search_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
		_close_region_popup()
		get_viewport().set_input_as_handled()


func _position_region_popup() -> void:
	if _region_popup == null or not _region_popup.visible or _region_list_button == null:
		return
	var viewport_size := get_viewport().get_visible_rect().size
	var anchor := _region_list_button.get_global_rect()
	var popup_size := _region_popup.size
	var x := anchor.position.x
	var y := anchor.end.y + 6.0
	if x + popup_size.x > viewport_size.x:
		x = maxf(0.0, viewport_size.x - popup_size.x)
	if y + popup_size.y > viewport_size.y:
		y = maxf(0.0, anchor.position.y - popup_size.y - 6.0)
	_region_popup.position = Vector2(x, y)


func _refresh_region_list() -> void:
	if _region_list == null or _region_search == null:
		return
	var query := _region_search.text.strip_edges().to_lower()
	_region_list.clear()
	var matched := 0
	var selected_index := -1
	for well in state.wells.values():
		var definition := well as GravityWellDef
		if definition == null or not _region_matches(definition, query):
			continue
		var caption := "%s · %s" % [definition.display_name, definition.subtitle]
		if definition.well_id == state.current_well_id:
			caption = "（当前）" + caption
		_region_list.add_item(caption)
		var index := _region_list.item_count - 1
		_region_list.set_item_metadata(index, definition.well_id)
		_region_list.set_item_tooltip(index, "%s · %s" % [String(definition.well_id), definition.station_name])
		matched += 1
		if definition.well_id == state.current_well_id and selected_index < 0:
			selected_index = index
	if selected_index < 0 and matched > 0:
		selected_index = 0
	if selected_index >= 0:
		_region_list.select(selected_index)
	_region_summary.text = "共 %d 个区域，匹配 %d 个" % [state.wells.size(), matched]
	_update_region_detail()


func _region_matches(definition: GravityWellDef, query: String) -> bool:
	if query.is_empty():
		return true
	var fields: Array[String] = [
		definition.display_name,
		definition.subtitle,
		definition.station_name,
		String(definition.well_id),
		String(definition.station_id),
	]
	for field in fields:
		if field.to_lower().contains(query):
			return true
	return false


func _update_region_detail() -> void:
	if _region_list == null or _region_detail == null or _region_confirm == null:
		return
	var selected := _region_list.get_selected_items()
	if selected.is_empty():
		_region_detail.text = "没有匹配的区域，请调整关键词。" if _region_list.item_count == 0 else "请选择一个区域。"
		_region_confirm.disabled = true
		return
	var well_id := StringName(_region_list.get_item_metadata(selected[0]))
	var definition := state.wells.get(well_id) as GravityWellDef
	if definition == null:
		_region_detail.text = ""
		_region_confirm.disabled = true
		return
	var current := definition.well_id == state.current_well_id
	_region_detail.text = "站点：%s · 危险等级 %d%s" % [
		definition.station_name,
		definition.danger_level,
		"\n当前所在区域" if current else "",
	]
	_region_confirm.disabled = current


func _on_region_activated(index: int) -> void:
	_region_list.select(index)
	_update_region_detail()
	_confirm_region_teleport()


func _confirm_region_teleport() -> void:
	if _region_list == null:
		return
	var selected := _region_list.get_selected_items()
	if selected.is_empty():
		return
	var well_id := StringName(_region_list.get_item_metadata(selected[0]))
	_close_region_popup()
	_teleport_to_well(well_id)


func _tab(tabs: TabContainer, title: String) -> VBoxContainer:
	var scroll := ScrollContainer.new()
	scroll.name = title
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	tabs.add_child(scroll)
	var margin := MarginContainer.new()
	margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	margin.add_theme_constant_override("margin_left", 14)
	margin.add_theme_constant_override("margin_right", 14)
	margin.add_theme_constant_override("margin_top", 14)
	margin.add_theme_constant_override("margin_bottom", 14)
	scroll.add_child(margin)
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 10)
	margin.add_child(box)
	return box


func _box(background: Color, border: Color, padding: int, width: int = 1) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = background
	style.border_color = border
	style.set_border_width_all(width)
	style.set_corner_radius_all(5)
	style.set_content_margin_all(padding)
	return style


func _make_theme() -> Theme:
	var theme := Theme.new()
	theme.default_font = preload("res://resource/font/fusion-pixel-12px-monospaced-zh_hans.ttf")
	theme.default_font_size = 19
	theme.set_color("font_color", "Label", Color("#e2e9df"))
	for type in ["Button", "OptionButton"]:
		theme.set_stylebox("normal", type, _box(Color("#1a3039"), Color("#42616a"), 9))
		theme.set_stylebox("hover", type, _box(Color("#284b52"), Color("#78b9a8"), 9))
		theme.set_stylebox("pressed", type, _box(Color("#326158"), Color("#a5dec2"), 9))
		theme.set_color("font_color", type, Color("#e8eee4"))
		theme.set_color("font_hover_color", type, Color.WHITE)
		theme.set_color("font_pressed_color", type, Color.WHITE)
	theme.set_stylebox("panel", "TabContainer", _box(Color("#101f27"), Color("#2d4650"), 0))
	theme.set_stylebox("tab_selected", "TabContainer", _box(Color("#2b5555"), Color("#77b9a7"), 10))
	theme.set_stylebox("tab_unselected", "TabContainer", _box(Color("#162a32"), Color("#2d4650"), 10))
	theme.set_stylebox("tab_hovered", "TabContainer", _box(Color("#24434a"), Color("#588879"), 10))
	return theme


func _section(parent: Node, title: String, description: String) -> void:
	var heading := Label.new()
	heading.text = title
	heading.add_theme_font_size_override("font_size", 22)
	heading.add_theme_color_override("font_color", Color("#f0c77f"))
	parent.add_child(heading)
	var detail := Label.new()
	detail.text = description
	detail.add_theme_font_size_override("font_size", 17)
	detail.add_theme_color_override("font_color", Color("#9eb8b4"))
	parent.add_child(detail)


func _label(parent: Node, caption: String) -> void:
	var label := Label.new()
	label.text = caption
	if parent is HBoxContainer:
		label.custom_minimum_size.x = 120
	parent.add_child(label)


func _button(parent: Node, caption: String, action: Callable) -> Button:
	var button := Button.new()
	button.text = caption
	button.custom_minimum_size.y = 40
	parent.add_child(button)
	button.pressed.connect(action)
	return button


func _spin(parent: Node, minimum: float, maximum: float, step: float, value: float) -> SpinBox:
	var spin := SpinBox.new()
	spin.min_value = minimum
	spin.max_value = maximum
	spin.step = step
	spin.value = value
	spin.allow_greater = true
	spin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spin.custom_minimum_size.x = 160
	parent.add_child(spin)
	return spin


func _set_status(message: String) -> void:
	_status.text = message


func _on_header_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		_dragging = event.pressed
		if _dragging:
			_drag_offset = get_viewport().get_mouse_position() - _panel.position
	elif event is InputEventMouseMotion and _dragging:
		_panel.position = get_viewport().get_mouse_position() - _drag_offset
		_clamp_panel()


func _clamp_panel() -> void:
	if _panel == null:
		return
	var available := get_viewport().get_visible_rect().size - _panel.size
	_panel.position = Vector2(
		clampf(_panel.position.x, 0.0, maxf(0.0, available.x)),
		clampf(_panel.position.y, 0.0, maxf(0.0, available.y))
	)


func _on_viewport_resized() -> void:
	_clamp_panel()
	if _region_popup != null and _region_popup.visible:
		_position_region_popup()


func _handle_world_click(screen: Vector2) -> void:
	if _click_action == &"teleport":
		var target := ground.get_global_transform_with_canvas().affine_inverse() * screen
		if target.length() > 2450.0:
			target = target.normalized() * 2450.0
		ship.global_position = ground.to_global(target)
		ship.velocity = Vector2.ZERO
		_set_status("已传送至 %s" % str(target.round()))
	elif _click_action == &"inspect_ship":
		var selected := _ship_at_screen_point(screen)
		if selected == null:
			_set_status("没有点中飞船，请重试；按 Esc 取消")
			return
		_select_entity(selected.get_instance_id())
		_set_status("已选中 %s" % _ship_name(selected))
	elif _click_action == &"add_body" and _pending_preset >= 0 and _pending_preset < CELESTIAL_PRESETS.size():
		var scene := CELESTIAL_PRESETS[_pending_preset].scene as PackedScene
		var body := scene.instantiate() as Node2D
		var parent := _create_body_layer(_body_parent(body is SpacePlanet))
		parent.scroll_scale = Vector2.ONE
		parent.add_child(body, true)
		body.position = parent.get_global_transform_with_canvas().affine_inverse() * screen
		_selected = body
		_refresh_bodies()
		_set_status("已添加天体；位置使用视差层坐标")
	_click_action = &""


func _ship_at_screen_point(screen: Vector2) -> Ship:
	var entities: Array[Node2D] = []
	for path in ["Ships", "WorldObjects"]:
		var root := ground.get_node_or_null(path)
		if root != null:
			_collect_entities(root, entities)
	var closest: Ship = null
	var closest_score: float = INF
	for entity in entities:
		if not (entity is Ship):
			continue
		var vessel := entity as Ship
		if vessel.is_dead or not vessel.is_visible_in_tree():
			continue
		var transform := vessel.get_global_transform_with_canvas()
		var center := transform * Vector2.ZERO
		var screen_scale := transform.get_scale().abs()
		var radius := maxf(16.0, vessel.hull_radius() * maxf(screen_scale.x, screen_scale.y))
		var distance := screen.distance_to(center)
		if distance <= radius and distance / radius < closest_score:
			closest = vessel
			closest_score = distance / radius
	return closest


func _teleport_to_well(well_id: StringName) -> void:
	if well_id == state.current_well_id or not state.wells.has(well_id):
		return
	_close_region_popup()
	_sync_ship_state()
	if RpgSession.enter_gravity_well(well_id, &"jump_gate"):
		_set_open(false)
	else:
		_set_status("无法传送到区域：%s" % String(well_id))


func _sync_ship_state() -> void:
	if is_instance_valid(ship) and not ship.is_dead:
		state.active_ship_hp = clampi(ship.hp, 1, ship.hp_max)
		state.weapons_armed = ship.weapons_armed
		state.active_ship_weapon_ammo = ship.export_weapon_ammo()


func _begin_add() -> void:
	_pending_preset = _preset_selector.selected
	_click_action = &"add_body"
	_set_status("点击面板外的太空放置天体；Esc 取消")


func _body_parent(planet: bool) -> Parallax2D:
	return ground.get_node("CelestialLayer/PlanetParallax" if planet else "CelestialLayer/StarParallax") as Parallax2D


func _create_body_layer(template: Parallax2D) -> Parallax2D:
	var parent := Parallax2D.new()
	parent.name = "BodyParallax"
	parent.scroll_scale = template.scroll_scale
	parent.scroll_offset = template.scroll_offset
	parent.position = template.position
	parent.set_meta("developer_celestial_layer", true)
	ground.get_node("CelestialLayer").add_child(parent, true)
	return parent


func _separate_celestial_layers() -> void:
	# 每层只容纳一个天体，旧场景里的第一颗继续使用原有节点路径。
	for parent in [_body_parent(true), _body_parent(false)]:
		var found := false
		for child in parent.get_children():
			if child is SpacePlanet or child is SpaceStar:
				if not found:
					found = true
				else:
					var position_before := (child as Node2D).position
					parent.remove_child(child)
					_create_body_layer(parent).add_child(child)
					(child as Node2D).position = position_before


func _bodies() -> Array[Node2D]:
	var result: Array[Node2D] = []
	for parent in ground.get_node("CelestialLayer").get_children():
		if parent is Parallax2D:
			for child in parent.get_children():
				if child is SpacePlanet or child is SpaceStar:
					result.append(child as Node2D)
	return result


func _remove_body(body: Node2D) -> void:
	var parent := body.get_parent() as Parallax2D
	parent.remove_child(body)
	body.queue_free()
	if parent.get_meta("developer_celestial_layer", false):
		parent.get_parent().remove_child(parent)
		parent.queue_free()


func _properties(body: Node2D) -> Array[String]:
	var result: Array[String] = BODY_PROPERTIES.duplicate()
	result.append_array(PLANET_PROPERTIES if body is SpacePlanet else STAR_PROPERTIES)
	return result


func _build_nebula_editor(parent: VBoxContainer) -> void:
	var row := HBoxContainer.new()
	parent.add_child(row)
	_nebula_toggle = CheckButton.new()
	_nebula_toggle.text = "启用星云"
	row.add_child(_nebula_toggle)
	_nebula_color = ColorPickerButton.new()
	_nebula_color.edit_alpha = false
	_nebula_color.custom_minimum_size = Vector2(120, 36)
	row.add_child(_nebula_color)
	var strength_row := HBoxContainer.new()
	parent.add_child(strength_row)
	_label(strength_row, "星云强度")
	_nebula_strength = _spin(strength_row, 0.0, 1.0, 0.01, 0.0)
	_nebula_strength.allow_greater = false
	var scale_row := HBoxContainer.new()
	parent.add_child(scale_row)
	_label(scale_row, "云团大小")
	_nebula_scale = _spin(scale_row, 0.5, 2.0, 0.05, 1.0)
	_nebula_scale.allow_greater = false
	_reset_nebula()
	_nebula_toggle.toggled.connect(_update_nebula)
	_nebula_color.color_changed.connect(_update_nebula)
	_nebula_strength.value_changed.connect(_update_nebula)
	_nebula_scale.value_changed.connect(_update_nebula)


func _reset_nebula() -> void:
	_nebula_toggle.set_pressed_no_signal(_original_nebula.enabled)
	_nebula_color.color = _original_nebula.tint
	_nebula_strength.set_value_no_signal(_original_nebula.strength)
	_nebula_scale.set_value_no_signal(_original_nebula.cloud_scale)


func _update_nebula(_value: Variant = null) -> void:
	var settings := (ground as Ground).nebula
	settings.enabled = _nebula_toggle.button_pressed
	settings.tint = _nebula_color.color
	settings.strength = _nebula_strength.value
	settings.cloud_scale = _nebula_scale.value
	var bg := ground.get_node("BackgroundLayer/SpaceBackground") as SpaceBackground
	settings.apply_to(bg.shader_material())
	bg.request_bake()


func _background_color() -> Color:
	var bg := ground.get_node("BackgroundLayer/SpaceBackground") as SpaceBackground
	return bg.shader_material().get_shader_parameter("bg_color") as Color


func _set_background_color(color: Color) -> void:
	var bg := ground.get_node("BackgroundLayer/SpaceBackground") as SpaceBackground
	bg.shader_material().set_shader_parameter("bg_color", color)
	bg.request_bake()


func _snapshot_background() -> void:
	_original_background = _background_color()
	_original_nebula = (ground as Ground).nebula.duplicate() as NebulaSettings
	for body in _bodies():
		var properties := {}
		for property in _properties(body):
			properties[property] = body.get(property)
		var source := body.scene_file_path
		if source.is_empty():
			source = "res://scene/vfx/planet.tscn" if body is SpacePlanet else "res://scene/vfx/star.tscn"
		var parent := body.get_parent() as Parallax2D
		_original.append({"scene": source, "name": body.name, "planet": body is SpacePlanet, "properties": properties,
			"base_layer": parent == _body_parent(body is SpacePlanet), "scroll_scale": parent.scroll_scale,
			"scroll_offset": parent.scroll_offset, "layer_position": parent.position})


func _restore_background() -> void:
	_selected = null
	for body in _bodies():
		_remove_body(body)
	for entry in _original:
		var scene := load(entry.scene) as PackedScene
		if scene == null:
			push_error("无法恢复天体场景：%s" % entry.scene)
			continue
		var body := scene.instantiate() as Node2D
		body.name = entry.name
		var parent := _body_parent(entry.planet)
		if not entry.base_layer:
			parent = _create_body_layer(parent)
		parent.scroll_scale = entry.scroll_scale
		parent.scroll_offset = entry.scroll_offset
		parent.position = entry.layer_position
		parent.add_child(body)
		for property in entry.properties:
			body.set(property, entry.properties[property])
	_set_background_color(_original_background)
	_reset_nebula()
	_update_nebula()
	_selected = null
	_refresh_bodies()
	_set_status("已恢复进入重力井时的背景")


func _refresh_bodies() -> void:
	_body_list.clear()
	var selected_index := -1
	for body in _bodies():
		var index := _body_list.item_count
		_body_list.add_item("%s · %s" % ["行星" if body is SpacePlanet else "恒星", body.name])
		_body_list.set_item_metadata(index, body.get_instance_id())
		if body == _selected:
			selected_index = index
	if selected_index >= 0:
		_body_list.select(selected_index)
	_refresh_body_editor()


func _clear(parent: Node) -> void:
	for child in parent.get_children():
		parent.remove_child(child)
		child.queue_free()


func _refresh_body_editor() -> void:
	_clear(_body_editor)
	if not is_instance_valid(_selected):
		_label(_body_editor, "选择一个天体以编辑")
		return
	var body := _selected
	for axis in [0, 1]:
		var row := HBoxContainer.new()
		_body_editor.add_child(row)
		_label(row, "局部 X" if axis == 0 else "局部 Y")
		var coordinate := _spin(row, -100000.0, 100000.0, 10.0, body.position[axis])
		coordinate.allow_lesser = true
		coordinate.value_changed.connect(func(value: float) -> void:
			if is_instance_valid(body):
				var pos := body.position
				pos[axis] = value
				body.position = pos
		)
	var diameter_row := HBoxContainer.new()
	_body_editor.add_child(diameter_row)
	_label(diameter_row, "直径")
	var diameter := _spin(diameter_row, 32.0, 10000.0, 10.0, body.get("body_diameter"))
	diameter.value_changed.connect(func(value: float) -> void:
		if is_instance_valid(body): body.set("body_diameter", value)
	)
	var parallax := body.get_parent() as Parallax2D
	_label(_body_editor, "独立视差倍率（默认 1，0 为远景）")
	for axis in [0, 1]:
		var row := HBoxContainer.new()
		_body_editor.add_child(row)
		_label(row, "视差 X" if axis == 0 else "视差 Y")
		var factor := _spin(row, -2.0, 2.0, 0.01, parallax.scroll_scale[axis])
		factor.allow_lesser = true
		factor.value_changed.connect(func(value: float) -> void:
			if is_instance_valid(parallax):
				var scale := parallax.scroll_scale
				scale[axis] = value
				parallax.scroll_scale = scale
		)
	_button(_body_editor, "删除天体", func() -> void:
		if is_instance_valid(body):
			_selected = null
			_remove_body(body)
			_refresh_bodies()
	)


func _background_parameters() -> String:
	var lines := PackedStringArray(["# 重力井：%s；每个天体各自使用一个 Parallax2D。" % state.current_well_id, "# 星空 BackgroundLayer/SpaceBackground：", "bg_color = %s" % var_to_str(_background_color())])
	var settings := (ground as Ground).nebula
	for key in [&"enabled", &"tint", &"strength", &"cloud_scale"]:
		lines.append("nebula.%s = %s" % [key, var_to_str(settings.get(key))])
	for body in _bodies():
		var parent := body.get_parent() as Parallax2D
		var source := body.scene_file_path
		if source.is_empty():
			source = "res://scene/vfx/planet.tscn" if body is SpacePlanet else "res://scene/vfx/star.tscn"
		lines.append("\n# %s 的视差层：%s" % [body.name, parent.name])
		lines.append("scroll_scale = %s" % var_to_str(parent.scroll_scale))
		lines.append("scroll_offset = %s" % var_to_str(parent.scroll_offset))
		lines.append("position = %s" % var_to_str(parent.position))
		lines.append("# %s  场景：%s；位置相对于上述视差层" % [body.name, source])
		var properties: Array[String] = ["position", "body_diameter"]
		# 现有区域天体由重力井配置覆写颜色；保留这些值才能在编辑器中复现。
		if not source.begins_with("res://scene/vfx/celestial_presets/"):
			properties = _properties(body)
		for property in properties:
			lines.append("%s = %s" % [property, var_to_str(body.get(property))])
	return "\n".join(lines)


func _export_background() -> void:
	_output.text = _background_parameters()
	DisplayServer.clipboard_set(_output.text)
	_set_status("已复制当前背景参数")


func _refresh_ship() -> void:
	_clear(_ship_editor)
	if not is_instance_valid(ship) or ship.is_dead:
		_label(_ship_editor, "当前没有可编辑的玩家飞船")
		return
	_section(_ship_editor, "飞船状态", "数值即时生效；配装保留在当前会话。")
	var heat_row := HBoxContainer.new()
	_ship_editor.add_child(heat_row)
	_label(heat_row, "散热余量")
	var cooling := _spin(heat_row, 0.0, ship.heat_capacity, 1.0, ship.cooling_remaining)
	cooling.allow_greater = false
	cooling.value_changed.connect(func(value: float) -> void: ship.cooling_remaining = value)
	var heat_capacity_row := HBoxContainer.new()
	_ship_editor.add_child(heat_capacity_row)
	_label(heat_capacity_row, "热容量")
	var heat_capacity := _spin(heat_capacity_row, 1.0, 100000.0, 1.0, ship.heat_capacity)
	heat_capacity.value_changed.connect(func(value: float) -> void:
		ship.cooling_remaining = minf(ship.cooling_remaining, value)
		ship.loadout.heat_capacity = value
		state.active_loadout().heat_capacity = value
		cooling.max_value = value
		cooling.set_value_no_signal(ship.cooling_remaining)
	)
	var overheat_toggle := CheckButton.new()
	overheat_toggle.text = "禁用过热（当前场景）"
	overheat_toggle.button_pressed = ship.overheat_disabled
	_ship_editor.add_child(overheat_toggle)
	overheat_toggle.toggled.connect(func(value: bool) -> void: ship.overheat_disabled = value)
	var unlimited_ammo := CheckButton.new()
	unlimited_ammo.text = "无限弹药（当前场景）"
	unlimited_ammo.button_pressed = ship.infinite_ammo
	_ship_editor.add_child(unlimited_ammo)
	unlimited_ammo.toggled.connect(func(value: bool) -> void: ship.infinite_ammo = value)
	_section(_ship_editor, "武器槽位", "只列出当前硬点接受的武器规格。")
	for i in ship.weapon_slots.size():
		var slot := ship.weapon_slots[i]
		_label(_ship_editor, "槽位 %s · 可装规格：%s" % ["QWER"[i], ", ".join(_size_names(slot))])
		var choices := OptionButton.new()
		choices.add_item("保持当前")
		choices.add_item("卸下武器")
		var definitions: Array[WeaponLoadout] = []
		for item in state.weapon_shop:
			var definition := item.get("loadout") as WeaponLoadout
			if definition != null and slot.can_accept(definition):
				definitions.append(definition)
				choices.add_item(definition.display_name)
		_ship_editor.add_child(choices)
		choices.item_selected.connect(func(index: int) -> void:
			if index == 0: return
			var definition: WeaponLoadout = null if index == 1 else definitions[index - 2].duplicate(true) as WeaponLoadout
			slot.apply_definition(definition)
			ship.loadout.weapons[i] = definition
			state.active_loadout().weapons[i] = definition.duplicate(true) as WeaponLoadout if definition != null else null
			state.active_ship_weapon_ammo = ship.export_weapon_ammo()
			_refresh_ship.call_deferred()
		)
		if is_instance_valid(slot.weapon):
			var weapon := slot.weapon
			_label(_ship_editor, "当前：%s" % String(weapon.get("display_name")))
			var ammo_row := HBoxContainer.new()
			_ship_editor.add_child(ammo_row)
			_label(ammo_row, "弹药")
			var ammo := _spin(ammo_row, 0, weapon.max_ammo, 1, weapon.ammo)
			ammo.allow_greater = false
			ammo.value_changed.connect(func(value: float) -> void:
				if is_instance_valid(weapon):
					weapon.restore_ammo(int(value))
					state.active_ship_weapon_ammo = ship.export_weapon_ammo()
			)
			var max_row := HBoxContainer.new()
			_ship_editor.add_child(max_row)
			_label(max_row, "弹药上限")
			var ammo_max := _spin(max_row, 1, 100000, 1, weapon.max_ammo)
			ammo_max.value_changed.connect(func(value: float) -> void:
				if is_instance_valid(weapon):
					weapon.max_ammo = int(value)
					weapon.restore_ammo(mini(weapon.ammo, weapon.max_ammo))
					ship.loadout.weapons[i].max_ammo = int(value)
					state.active_loadout().weapons[i].max_ammo = int(value)
					state.active_ship_weapon_ammo = ship.export_weapon_ammo()
					ammo.max_value = value
					ammo.set_value_no_signal(weapon.ammo)
			)
			for property in ["damage", "cooldown"]:
				var stat_row := HBoxContainer.new()
				_ship_editor.add_child(stat_row)
				_label(stat_row, "伤害" if property == "damage" else "冷却（秒）")
				var definition := ship.loadout.weapons[i]
				var stat := _spin(stat_row, 0.0 if property == "damage" else 0.01, 100000.0, 1.0 if property == "damage" else 0.05, float(definition.get(property)))
				stat.value_changed.connect(func(value: float) -> void:
					if not is_instance_valid(weapon): return
					var changed: Variant = int(value) if property == "damage" else value
					definition.set(property, changed)
					state.active_loadout().weapons[i].set(property, changed)
					var remaining := weapon.ammo
					slot.apply_definition(definition)
					slot.weapon.restore_ammo(remaining)
				)


func _size_names(slot: WeaponSlot) -> PackedStringArray:
	var names := PackedStringArray()
	for size in slot.accepted_sizes:
		names.append(RpgCatalog.size_label(size))
	return names
