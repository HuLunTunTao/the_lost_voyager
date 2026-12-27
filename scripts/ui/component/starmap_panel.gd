class_name StarmapPanel
extends Control

signal knowledge_requested(key: String, filter: String)
signal governance_requested(id: StringName)

const LayoutSolver := preload("res://scripts/ui/component/starmap_layout.gd")
const WELL_SCENE := preload("res://scene/ui/component/tablet/app/starmap/well_node.tscn")
const MARK_SCENE := preload("res://scene/ui/component/tablet/app/starmap/well_mark.tscn")
const DASH_SCENE := preload("res://scene/ui/component/tablet/app/starmap/lane_dash.tscn")
const HERE := Color("7df4c0")
const TARGET := Color("ffc269")
const OPEN := Color("89d6ef")
const CLOSED := Color("52636e")


signal jump_requested(target_well_id: StringName)
signal closed

var _state: UniverseState
var _can_jump: bool = false
var _selected_well_id: StringName = &""
var _jump_range := 1
var _reach: StarmapReach
var _reach_origin: StringName = &""
var jump_range: int:
	get:
		return _jump_range
var _visuals: WellVisualService
var _local_visuals := false
var _show_icons := true
var show_badges := true
var show_motion := true
var animate_markers := true
var _hover_id: StringName
var _active_icons: Array[StringName] = []
var _motion_time := 0.0
var _traffic_limit := 12
var _detail_label: Label
const NEUTRAL_BADGE := preload("res://resource/ui/starmap/badges/neutral.svg")
const COMPANY_BADGES := {
	&"qiming_commerce": preload("res://resource/ui/starmap/badges/qiming_commerce.svg"),
	&"red_iron_mining": preload("res://resource/ui/starmap/badges/red_iron_mining.svg"),
	&"shattered_freeport": preload("res://resource/ui/starmap/badges/shattered_freeport.svg"),
}
const DANGER_COLORS := [Color("#70D6A3"), Color("#F2BA62"), Color("#F07167")]
## 星图放大到此倍率后，星球图标随地图等比放大，保持与地图的相对大小，不再越看越小。
const ICON_FOLLOW_ZOOM := 3.5

var _jump_btn: Button
var _map_canvas: _StarmapCanvas
var _well_buttons: Dictionary = {}
var _drawn_well_order: Array[Button] = []
var _bounds: Rect2
var _positions: Dictionary
var _zoom := 1.0
var _zoom_start := 1.0
var _zoom_target := 1.0
var _zoom_anchor := Vector2.ZERO
var _pan_start := Vector2.ZERO
# 曲线由场景的 ZoomPlayer 控制，锚点是鼠标相对画布中心的位置。
var zoom_progress: float:
	set(value):
		zoom_progress = value
		_zoom = lerpf(_zoom_start, _zoom_target, value)
		_pan = _zoom_anchor - (_zoom_anchor - _pan_start) * (_zoom / _zoom_start)
		_layout_well_buttons()
var _pan := Vector2.ZERO
var _touch_points: Dictionary = {}
var _joy_zoom := 0.0


func setup(state: UniverseState, can_jump: bool, _embedded: bool = false, jump_range_hops: int = 1, shared: WellVisualService = null) -> void:
	_state = state
	_visuals = shared
	_local_visuals = RpgSession.state != state
	_can_jump = can_jump
	_selected_well_id = state.current_well_id
	set_jump_range(jump_range_hops)
	_state.topology_changed.connect(remeasure)


## 引擎跳数。正整数为有限距离，StarmapReach.UNLIMITED 表示不限。其它值保持原设置。
func set_jump_range(hops: int) -> void:
	if not StarmapReach.is_valid_range(hops) or hops == _jump_range:
		return
	_jump_range = hops
	if _map_canvas != null:
		_refresh_selection()
		_map_canvas.rebuild()


func remeasure() -> void:
	_reach = null
	_reach_origin = &""
	_sync_reach()
	if _map_canvas != null:
		_refresh_selection()
		_map_canvas.rebuild()


func distance_to(well_id: StringName) -> int:
	_sync_reach()
	if _reach == null:
		return -1
	return _reach.distance_to(well_id)


func can_reach(well_id: StringName) -> bool:
	_sync_reach()
	return _reach != null and _reach.can_reach(well_id, _jump_range)


## UI 和实际启航均使用同一个有向航道判定。
func can_depart_to(well_id: StringName) -> bool:
	_sync_reach()
	return _reach != null and JumpRules.evaluate(_state.wells, _reach, well_id, jump_range, _can_jump) == JumpRules.Status.AVAILABLE


func route_to(well_id: StringName, preview: bool = false) -> Array[StringName]:
	_sync_reach()
	if _reach == null or (not preview and not can_reach(well_id)):
		return []
	return _reach.route_to(well_id)


func _sync_reach() -> void:
	if _state == null:
		return
	var origin := _state.current_well_id
	if _reach != null and _reach_origin == origin:
		return
	_reach_origin = origin
	_reach = StarmapReach.measure(_state.wells, origin)


func set_jump_available(value: bool) -> void:
	if value != _can_jump:
		_can_jump = value
		_refresh_selection()

func _ready() -> void:
	var map_panel := $Layout/Chart/Map
	$Layout/Chart/Header/Home.pressed.connect(_center_here)
	$Layout/Chart/Header/Fit.pressed.connect(_fit_map)
	_detail_label = %Summary
	%CivilianArrivalAction.text = "跃迁抵达后，在驾驶舱选择「%s」。" % EnclaveWatch.RADIO_TITLE
	(%Governance as RegionSummary).requested.connect(func(): governance_requested.emit(_selected_well_id))
	_state.market_changed.connect(_refresh_region_summary)
	if not _visuals:
		if RpgSession.state == _state:
			_visuals = RpgSession.visual_service()
		else:
			_visuals = WellVisualService.new()
			add_child(_visuals)
			_visuals.bind(_state)
	_visuals.attach_consumer(self)
	_visuals.ready_texture.connect(_on_texture)
	_state.well_changed.connect(_on_well_change)
	_state.knowledge_changed.connect(refresh,CONNECT_DEFERRED)
	visibility_changed.connect(_visibility)
	set_process(true)
	_jump_btn = $Layout/Side/Jump
	_jump_btn.clip_text = true
	_jump_btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_jump_btn.pressed.connect(_on_jump_pressed)
	for path: String in ["%Destination", "%ControlFaction/Value", "%StationOperator/Value", "%MainStation/Value"]:
		(get_node(path) as KnowledgeLink).hold_to_parent()
	_map_canvas = _StarmapCanvas.new(self)
	_map_canvas.name = "MapCanvas"
	_map_canvas.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_map_canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_map_canvas.resized.connect(_fit_map)
	map_panel.add_child(_map_canvas)
	_sync_reach()

	for wid in _state.wells:
		var def := _state.wells[wid] as GravityWellDef
		var btn := WELL_SCENE.instantiate() as Button
		btn.name = "WellBtn_%s" % String(wid)
		btn.tooltip_text = def.display_name
		btn.get_node("Caption").text = def.display_name
		var icon := btn.get_node("Icon") as TextureRect
		icon.texture = _visuals.get_icon(wid)
		btn.mouse_entered.connect(_hover.bind(wid))
		btn.mouse_exited.connect(_hover.bind(&""))
		_set_identity(wid,btn)
		btn.pressed.connect(_select_well.bind(wid))
		_map_canvas.add_child(btn)
		_well_buttons[wid] = btn

		btn.focus_entered.connect(_select_well.bind(wid))
		if distance_to(wid) == 1 and can_depart_to(wid) and _selected_well_id == _state.current_well_id:
			_selected_well_id = wid
	set_icons_visible(true)
	_refresh_selection()
	relayout()


## 手工坐标或布局方式变更后调用，不影响跳数和选中目标。
func relayout() -> void:
	_positions = LayoutSolver.arrange(_state.wells)
	var first := true
	for point: Vector2 in _positions.values():
		_bounds = Rect2(point, Vector2.ZERO) if first else _bounds.expand(point)
		first = false
	_fit_map()


func set_icons_visible(enabled: bool) -> void:
	_show_icons = enabled
	for button: Button in _well_buttons.values():
		var icon := button.get_node("Icon") as TextureRect
		icon.visible = enabled and icon.texture != null
		button.get_node("Star").visible = not icon.visible
	_layout_well_buttons()


func get_frame_rect() -> Rect2:
	return get_global_rect()


func get_map_canvas() -> Control:
	return _map_canvas


func well_screen_center(well_id: StringName) -> Vector2:
	return _map_canvas.size * 0.5 + _map_offset(well_id) * _zoom + _pan


func _map_offset(well_id: StringName) -> Vector2:
	var point: Vector2 = _positions.get(well_id, _bounds.get_center())
	var extent := _bounds.size.max(Vector2(0.00001, 0.00001))
	var area := (_map_canvas.size - Vector2(200, 128)).max(Vector2.ONE)
	var offset := (point - _bounds.get_center()) / extent
	# 稀疏星图留出更大的边距，避免少量节点贴着画布边缘。
	return offset * area * (0.65 if _well_buttons.size() <= 12 else 1.0)


func _fit_map() -> void:
	$ZoomPlayer.stop(true)
	_zoom_target = 1.0
	_zoom = 1.0
	_pan = Vector2.ZERO
	_layout_well_buttons()
	_map_canvas.rebuild()


func _center_here() -> void:
	_cancel_zoom()
	_pan += _map_canvas.size * 0.5 - well_screen_center(_state.current_well_id)
	_layout_well_buttons()


func _zoom_at(point: Vector2, factor: float) -> void:
	var next := clampf(_zoom_target * factor, 1.0, 12.0)
	if is_equal_approx(next, _zoom_target):
		return
	_zoom_start = _zoom
	_zoom_target = next
	_pan_start = _pan
	_zoom_anchor = point - _map_canvas.size * 0.5
	$ZoomPlayer.stop(true)
	$ZoomPlayer.play(&"zoom")


## 触控捏合和手柄扳机要跟手，不走滚轮那一段缓动。
func _zoom_immediate(point: Vector2, factor: float) -> void:
	if _map_canvas == null or factor <= 0.0:
		return
	var next := clampf(_zoom * factor, 1.0, 12.0)
	if is_equal_approx(next, _zoom):
		return
	_cancel_zoom()
	var anchor := point - _map_canvas.size * 0.5
	_pan = anchor - (anchor - _pan) * (next / _zoom)
	_zoom = next
	_zoom_start = next
	_zoom_target = next
	_layout_well_buttons()


func _cancel_zoom() -> void:
	$ZoomPlayer.stop(true)
	_zoom_target = _zoom


func _canvas_local(viewport_pos: Vector2) -> Vector2:
	return _map_canvas.get_global_transform_with_canvas().affine_inverse() * viewport_pos


func _over_canvas(local: Vector2) -> bool:
	return Rect2(Vector2.ZERO, _map_canvas.size).has_point(local)


func _input(event: InputEvent) -> void:
	if _map_canvas == null or not is_visible_in_tree():
		return
	if event is InputEventScreenTouch:
		var touch := event as InputEventScreenTouch
		var local := _canvas_local(touch.position)
		if touch.pressed and not touch.canceled:
			if _over_canvas(local) or not _touch_points.is_empty():
				_touch_points[touch.index] = local
		else:
			_touch_points.erase(touch.index)
		if _touch_points.size() >= 2:
			get_viewport().set_input_as_handled()
		return
	if event is InputEventScreenDrag and _touch_points.has(event.index):
		var drag := event as InputEventScreenDrag
		var local := _canvas_local(drag.position)
		var previous: Vector2 = _touch_points[drag.index]
		if _touch_points.size() >= 2:
			var other := Vector2.ZERO
			for index in _touch_points:
				if index != drag.index:
					other = _touch_points[index]
					break
			var old_span := previous.distance_to(other)
			var new_span := local.distance_to(other)
			if old_span > 1.0 and new_span > 1.0:
				_zoom_immediate((previous + other) * 0.5, new_span / old_span)
			_cancel_zoom()
			_pan += (local + other) * 0.5 - (previous + other) * 0.5
			_layout_well_buttons()
			get_viewport().set_input_as_handled()
		elif not Input.is_emulating_mouse_from_touch():
			_cancel_zoom()
			_pan += local - previous
			_layout_well_buttons()
			get_viewport().set_input_as_handled()
		_touch_points[drag.index] = local
		return
	if event is InputEventJoypadMotion:
		var motion := event as InputEventJoypadMotion
		if motion.axis == JOY_AXIS_TRIGGER_LEFT:
			_joy_zoom = Input.get_joy_axis(motion.device, JOY_AXIS_TRIGGER_RIGHT) - motion.axis_value
		elif motion.axis == JOY_AXIS_TRIGGER_RIGHT:
			_joy_zoom = motion.axis_value - Input.get_joy_axis(motion.device, JOY_AXIS_TRIGGER_LEFT)


func _process(delta: float) -> void:
	if _map_canvas == null or not is_visible_in_tree():
		return
	if absf(_joy_zoom) < 0.24:
		return
	var step := delta
	if Engine.time_scale > 0.0:
		step = delta / Engine.time_scale
	_zoom_immediate(_map_canvas.size * 0.5, pow(1.8, _joy_zoom * step))


func _layout_well_content(wid: StringName, btn: Button) -> void:
	var important := _is_well_important(wid, btn)
	var caption := btn.get_node("Caption") as Label
	caption.visible = important or _well_buttons.size() <= 12 or _zoom >= 2.5
	var icon := btn.get_node("Icon") as TextureRect
	var diameter := 36.0
	if icon.visible:
		var factor := 1.55 if _well_buttons.size() <= 12 else clampf(sqrt(_zoom), 1.0, 1.55)
		diameter = roundf(44.0 * factor * maxf(1.0, _zoom / ICON_FOLLOW_ZOOM))
		icon.size = Vector2.ONE * diameter
	# 可点击区域与图标一致，名称保持原字号，不随行星放大。
	btn.size = Vector2.ONE * diameter
	var faction := btn.get_node("Faction") as Label
	var company := btn.get_node("Operator") as Label
	faction.visible = show_badges and (important or _zoom >= 1.8)
	company.visible = show_badges and (important or _zoom >= 3.5)
	faction.position = Vector2((diameter - faction.size.x)*0.5,-faction.size.y)
	company.position = Vector2((diameter - company.size.x)*0.5,diameter)
	caption.position = Vector2((diameter - caption.size.x) * 0.5, diameter + (company.size.y if company.visible else 5.0))
	if important and _selected_well_id != _state.current_well_id:
		var other := _selected_well_id if wid == _state.current_well_id else _state.current_well_id
		var delta := well_screen_center(other) - well_screen_center(wid)
		if absf(delta.x) < 70.0 and delta.y > 0.0 and delta.y < 80.0:
			caption.position.y = -caption.size.y - 14.0


func _layout_well_buttons() -> void:
	if not is_instance_valid(_map_canvas):
		return
	var visible_area := Rect2(Vector2(-100, -70), _map_canvas.size + Vector2(200, 140))
	for wid in _well_buttons:
		var btn := _well_buttons[wid] as Button
		if btn == null:
			continue
		var center := well_screen_center(wid)
		btn.visible = visible_area.has_point(center)
		if btn.visible:
			_layout_well_content(wid, btn)
			btn.position = center - btn.size * 0.5
			if _show_icons: _visuals.request_icon(wid, 1 if wid == _state.current_well_id else 2)
	_apply_well_draw_order()
	_map_canvas.move_view()
	_choose_motion()


func _is_well_important(wid: StringName, btn: Button) -> bool:
	return wid in [_selected_well_id,_state.current_well_id,_hover_id] or btn.has_focus()


## z_index 在同一 CanvasLayer 内全局排序，星图只靠同级子节点顺序抬高重要井，
## 叠放范围因此留在画布内部。
func _apply_well_draw_order() -> void:
	var normal: Array[Button] = []
	var important: Array[Button] = []
	for wid in _well_buttons:
		var button := _well_buttons[wid] as Button
		if _is_well_important(wid, button):
			important.append(button)
		else:
			normal.append(button)
	var desired: Array[Button] = []
	desired.append_array(normal)
	desired.append_array(important)
	if desired.size() == _drawn_well_order.size():
		var unchanged := true
		for i in desired.size():
			if desired[i] != _drawn_well_order[i]:
				unchanged = false
				break
		if unchanged:
			return
	_drawn_well_order = desired
	var first := _map_canvas.get_child_count() - desired.size()
	for i in desired.size():
		if desired[i].get_index() != first + i:
			_map_canvas.move_child(desired[i], first + i)


func _select_well(well_id: StringName) -> void:
	var changed := well_id != _selected_well_id
	_selected_well_id = well_id
	_refresh_selection()
	if _map_canvas != null:
		_map_canvas.refresh_motion()
	if changed:
		$Layout/Side/Scroll.scroll_vertical = 0
		$AnimationPlayer.stop()
		$AnimationPlayer.play(&"detail_in")


func _set_identity(id: StringName, btn: Button) -> void:
	var well := _state.get_well(id)
	var faction := _state.get_controlling_faction(id)
	var company := _state.get_station_operator(well.primary_station_id)
	var badge := btn.get_node("Faction") as Label
	badge.text = "　"
	_badge(badge,faction.badge if faction and faction.badge else NEUTRAL_BADGE,true)
	var op := btn.get_node("Operator") as Label
	op.text = "　"
	_badge(op,COMPANY_BADGES.get(company,NEUTRAL_BADGE),true)
	btn.tooltip_text = "%s\n控制势力：%s\n主站运营公司：%s" % [well.display_name, faction.display_name if faction else "归属未定", _operator_label(well)]


func _badge(label: Label, texture: Texture2D, centered := false) -> void:
	var art := label.get_node_or_null("Artwork") as TextureRect
	if not art:
		art = TextureRect.new()
		art.name = "Artwork"
		art.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		art.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		art.mouse_filter = Control.MOUSE_FILTER_IGNORE
		label.add_child(art)
		art.anchor_top = 0.5
		art.anchor_bottom = 0.5
		if centered:
			art.anchor_left = 0.5
			art.anchor_right = 0.5
		art.offset_top = -9
		art.offset_bottom = 9
		art.offset_left = -9 if centered else 0
		art.offset_right = 9 if centered else 18
	art.texture = texture


func _operator_label(well: GravityWellDef) -> String:
	if not well.primary(): return "无主站"
	var id := _state.get_station_operator(well.primary_station_id)
	return _state.equity.title(id) if id != &"" else "无运营公司"


func _on_well_change(id: StringName, flags: int) -> void:
	if not _well_buttons.has(id): return
	_set_identity(id,_well_buttons[id])
	if flags & (UniverseState.Change.ICON | UniverseState.Change.OBJECTS):
		_set_icon(id,_visuals.get_icon(id))
		_visuals.request_icon(id)
	if id == _selected_well_id:
		_refresh_selection()


func _set_icon(id: StringName, tex: Texture2D) -> void:
	var btn: Button = _well_buttons[id]
	var icon := btn.get_node("Icon") as TextureRect
	icon.texture = tex
	icon.visible = _show_icons and tex != null
	btn.get_node("Star").visible = not icon.visible


func _on_texture(gen: int, id: StringName, kind: StringName, _version: int) -> void:
	if gen != _visuals.generation or not is_visible_in_tree() or not _well_buttons.has(id): return
	if kind == &"icon": _set_icon(id,_visuals.get_icon(id))



func _show_portrait(well: GravityWellDef) -> void:
	($Layout/Side/Portrait as FieldDiagram).configure(_state,KnowledgeRef.key("well",well.well_id),_visuals)

func _hover(id: StringName) -> void:
	var old := _hover_id
	_hover_id = id
	for wid in [old,id]:
		if _well_buttons.has(wid): _layout_well_content(wid,_well_buttons[wid])
	_apply_well_draw_order()
	_choose_motion()


func _visibility() -> void:
	if not is_instance_valid(_visuals) or not is_inside_tree(): return
	if is_visible_in_tree():
		_visuals.attach_consumer(self)
		refresh()
	else:
		_touch_points.clear()
		_joy_zoom = 0.0
		_visuals.detach_consumer(self)


func _exit_tree() -> void:
	if is_instance_valid(_visuals): _visuals.detach_consumer(self)


func refresh() -> void:
	if not _map_canvas: return
	if not _local_visuals: set_jump_range(_state.active_jump_range())
	_refresh_selection()
	_layout_well_buttons()


func _refresh_region_summary() -> void:
	if is_visible_in_tree():
		(%Governance as RegionSummary).bind(_state,_selected_well_id)
		%FieldPresence.visible = _selected_well_id in PublicSecurityOrder.SITES
		var target := _state.get_well(_selected_well_id)
		%CivilianArrival.visible = target != null and target.well_id == EnclaveWatch.SITE and target.stations.is_empty()
		if _selected_well_id==PublicSecurityOrder.ENCLAVE:
			%FieldPresence.text = _state.public_security.airspace_brief(_state,_selected_well_id)+"\n第 %d 班：%s" % [_state.enclave_watch.episode,_state.enclave_watch.title()]
		elif _selected_well_id==CivilianOperations.FIELD:
			%FieldPresence.text = "未设地方治理  ·  %s\n%s" % [CivicAffairs.posture_title(_state.civic_affairs.posture(_state)),
				_state.civil_ops.field_message(_state)]
		else: %FieldPresence.text = ""

func _refresh_selection() -> void:
	var target := _state.wells.get(_selected_well_id) as GravityWellDef
	var current := _state.current_well()
	if target == null or current == null:
		return
	for wid in _well_buttons:
		var button := _well_buttons[wid] as Button
		var tint := OPEN if can_reach(wid) else CLOSED
		if wid == current.well_id:
			tint = HERE
		elif wid == _selected_well_id:
			tint = TARGET if can_reach(wid) else Color("d89060")
		button.get_node("Star").modulate = tint
		button.get_node("Icon").modulate = Color.WHITE if can_reach(wid) else Color(0.43, 0.46, 0.5)
		button.get_node("Caption").modulate = tint if tint != CLOSED else Color("96a7b0")
		_layout_well_content(wid, button)
	_apply_well_draw_order()
	var capacity := "无限" if jump_range == StarmapReach.UNLIMITED else "%d 跳" % jump_range
	$Layout/Chart/Header/Range.text = "跃迁航程   %s" % capacity
	var distance := distance_to(target.well_id)
	var hop := "当前所在"
	var reach := ""
	if distance < 0:
		hop = "无航道连接"
	elif distance > 0:
		hop = "%d 跳" % distance
		reach = "引擎可达" if can_reach(target.well_id) else "超出航程"
	var status_tint := HERE if can_reach(target.well_id) else TARGET
	_show_portrait(target)
	%Destination.text = target.display_name
	var hop_label := %Status.get_node("Value") as Label
	var reach_label := %Status.get_node("Caption") as KnowledgeLink
	hop_label.text = hop
	reach_label.text = reach if not reach.is_empty() else " "
	hop_label.add_theme_color_override("font_color", status_tint)
	reach_label.add_theme_color_override("font_color", status_tint)
	var faction := _state.get_controlling_faction(target.well_id)
	var danger := _state.get_well_danger(target.well_id)
	%Subtitle.text = target.subtitle
	(%ControlFaction.get_node("Value") as KnowledgeLink).text = faction.display_name if faction else "归属未定"
	(%StationOperator.get_node("Value") as KnowledgeLink).text = _operator_label(target)
	(%ControlFaction.get_node("Artwork") as TextureRect).texture = faction.badge if faction and faction.badge else NEUTRAL_BADGE
	(%StationOperator.get_node("Artwork") as TextureRect).texture = COMPANY_BADGES.get(_state.get_station_operator(target.primary_station_id), NEUTRAL_BADGE)
	var danger_label := %DangerBadge.get_node("Value") as Label
	danger_label.text = ["安全", "中危", "高危"][danger] if danger in [0, 1, 2] else "未知"
	danger_label.add_theme_color_override("font_color", DANGER_COLORS[danger] if danger in [0, 1, 2] else Color("#8996a3"))
	(%Bodies.get_node("Stars/Value") as KnowledgeLink).text = str(target.stars.size())
	(%Bodies.get_node("Planets/Value") as KnowledgeLink).text = str(target.planets.size())
	(%Bodies.get_node("Facilities/Value") as KnowledgeLink).text = str(target.stations.size())
	(%MainStation.get_node("Value") as KnowledgeLink).text = target.station_name if target.primary() else "无主站"
	_refresh_region_summary()
	var wk := KnowledgeRef.key("well",target.well_id)
	var sk := KnowledgeRef.key("station",target.primary_station_id)
	_bind_knowledge(%Destination,wk)
	_bind_knowledge(%MainStation.get_node("Value"),sk)
	var legal_ref := _state.governance.holder_ref(target.well_id)
	_bind_knowledge(%ControlFaction.get_node("Value"),legal_ref if not legal_ref.is_empty() else (KnowledgeRef.key("faction",faction.id) if faction else ""))
	_bind_knowledge(%StationOperator.get_node("Value"),KnowledgeRef.key("company",_state.get_station_operator(target.primary_station_id)))
	_bind_knowledge(%Status.get_node("Caption"),"mechanic/jump")
	_bind_knowledge(%DangerBadge.get_node("Caption"),"mechanic/danger")
	for row: Array in [["Stars","star",target.stars],["Planets","planet",target.planets],["Facilities","station",target.stations]]:
		_bind_knowledge(%Bodies.get_node(row[0]+"/Value"),wk if not row[2].is_empty() else "",row[1])
	_detail_label.text = target.summary if not target.summary.is_empty() else "暂无简述"
	_choose_motion()
	var decision := JumpRules.evaluate(_state.wells, _reach, target.well_id, jump_range, _can_jump)
	_jump_btn.disabled = decision != JumpRules.Status.AVAILABLE
	var caption := JumpRules.caption(decision, distance, jump_range, target.display_name)
	_jump_btn.text = caption
	_jump_btn.tooltip_text = caption


func _choose_motion() -> void:
	if not _visuals: return
	var next: Array[StringName] = []
	if show_motion and _show_icons and _zoom >= 1.8:
		for id: StringName in [_selected_well_id,_state.current_well_id,_hover_id]:
			if next.has(id) or not _well_buttons.has(id) or not _well_buttons[id].visible: continue
			if _zoom < 3.5 and id != _selected_well_id: continue
			var snap: Dictionary = _visuals._slot(id,&"icon")
			if snap.snap.layers.is_empty() or snap.override: continue
			next.append(id)
			if snap.snap.layers[0].kind == "planet": _visuals.request(id,&"atlas",1)
	for id in _active_icons:
		if not next.has(id):
			_set_icon(id,_visuals.get_icon(id))
			if _well_buttons[id].has_node("Beacon"): _well_buttons[id].get_node("Beacon").hide()
	_active_icons = next


func _step_icons(dt: float) -> void:
	_motion_time += dt
	var frame := int(_motion_time * 4) % 16
	for id in _active_icons:
		var btn: Button = _well_buttons[id]
		var info: Dictionary = _visuals._slot(id,&"icon")
		if info.snap.layers[0].kind == "station":
			var light := btn.get_node_or_null("Beacon") as ColorRect
			if not light:
				light = ColorRect.new()
				light.name = "Beacon"
				light.mouse_filter = Control.MOUSE_FILTER_IGNORE
				light.size = Vector2(3,3)
				light.color = Color.AQUAMARINE
				btn.add_child(light)
			light.position = btn.size * 0.56
			light.visible = frame < 7
		else:
			var atlas := _visuals.texture(id,&"atlas")
			if not atlas: continue
			var icon := btn.get_node("Icon") as TextureRect
			var part := icon.texture as AtlasTexture
			if not part:
				part = AtlasTexture.new()
				icon.texture = part
			part.atlas = atlas
			part.region = Rect2(frame * 128,0,128,128)


func _on_jump_pressed() -> void:
	if not can_depart_to(_selected_well_id):
		return
	jump_requested.emit(_selected_well_id)


class _StarmapCanvas:
	extends Control

	var _owner_panel: StarmapPanel
	var _traffic := StarmapTraffic.new()
	var _route_ids: Array[StringName] = []
	var _geometry_version := 0
	var _last_geometry := -1
	var _backdrop: _MapBackdrop
	var _here: Node2D
	var _selected: Node2D
	var _route_line := Line2D.new()
	var _dash: Path2D
	var _players: Array[AnimationPlayer] = []

	func _init(owner_panel: StarmapPanel) -> void:
		_owner_panel = owner_panel

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_STOP
		var stars := ColorRect.new()
		stars.name = "Starfield"
		stars.mouse_filter = Control.MOUSE_FILTER_IGNORE
		stars.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		var sky_material := ShaderMaterial.new()
		sky_material.shader = preload("res://resource/shader/ui/starmap_stars.gdshader")
		stars.material = sky_material
		add_child(stars)
		_backdrop = _MapBackdrop.new(self)
		_backdrop.name = "Backdrop"
		add_child(_backdrop)
		_route_line.width = 2.0
		_route_line.antialiased = true
		add_child(_route_line)
		add_child(_traffic)
		_here = StarmapPanel.MARK_SCENE.instantiate()
		_here.name = "Here"
		_here.modulate = StarmapPanel.HERE
		add_child(_here)
		_selected = StarmapPanel.MARK_SCENE.instantiate()
		_selected.name = "Selected"
		_selected.modulate = Color(0.95, 0.68, 0.32)
		add_child(_selected)
		_dash = StarmapPanel.DASH_SCENE.instantiate()
		_dash.name = "Dash"
		var curve := Curve2D.new()
		curve.add_point(Vector2.ZERO)
		curve.add_point(Vector2.ONE)
		_dash.curve = curve
		_dash.hide()
		add_child(_dash)
		for node in [_here, _selected, _dash]:
			_players.append(node.get_node("AnimationPlayer"))
		_here.get_node("AnimationPlayer").play(&"spin")
		_selected.get_node("AnimationPlayer").play(&"counter")
		_players.append(_owner_panel.get_node("AnimationPlayer"))
		_players.append(_owner_panel.get_node("ZoomPlayer"))
		# 平板把时间缩到 0.2。场景动画按真实时间推进，无窗口测试不空转。
		set_process(DisplayServer.get_name() != "headless")

	func move_view() -> void:
		_backdrop.position = size * 0.5 + _owner_panel._pan
		_backdrop.scale = Vector2.ONE * _owner_panel._zoom
		_route_line.position = _backdrop.position
		_dash.position = _backdrop.position
		_route_line.scale = _backdrop.scale
		_dash.scale = _backdrop.scale
		_dash.get_node("Follow/Body").scale = Vector2.ONE / _owner_panel._zoom
		_place(_here,_owner_panel._state.current_well_id,true)
		_place(_selected,_owner_panel._selected_well_id,_owner_panel._selected_well_id != _owner_panel._state.current_well_id)
		_traffic.redraw_traffic()

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMagnifyGesture:
			_owner_panel._zoom_at(event.position, event.factor)
		elif event is InputEventMouseButton and event.pressed:
			if event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
				var ticks: float = event.factor if event.factor > 0.0 else 1.0
				var direction := 1.0 if event.button_index == MOUSE_BUTTON_WHEEL_UP else -1.0
				_owner_panel._zoom_at(event.position, pow(1.22, direction * ticks))
		elif event is InputEventMouseMotion and event.button_mask & MOUSE_BUTTON_MASK_LEFT:
			_owner_panel._cancel_zoom()
			_owner_panel._pan += event.relative
			_owner_panel._layout_well_buttons()

	func _process(delta: float) -> void:
		if not is_visible_in_tree():
			return
		var time_scale := Engine.time_scale
		if time_scale <= 0.0:
			return
		var step := delta / time_scale
		if not _owner_panel.animate_markers: return
		_owner_panel._step_icons(step)
		_traffic.update_traffic(_owner_panel, step)
		for player in _players:
			player.advance(step)

	func rebuild() -> void:
		_geometry_version += 1
		_backdrop.rebuild()
		refresh_motion()

	func refresh_motion() -> void:
		var panel := _owner_panel
		if panel == null or _here == null or _backdrop == null:
			return
		_place(_here, panel._state.current_well_id, true)
		var selected_id := panel._selected_well_id
		var show_selected := selected_id != panel._state.current_well_id and _owner_panel._state.wells.has(selected_id)
		_place(_selected, selected_id, show_selected)
		var reachable := panel.can_reach(selected_id)
		_selected.modulate = StarmapPanel.TARGET if reachable else Color("d89060")
		var route: Array[StringName] = []
		if show_selected:
			route = panel.route_to(selected_id, true)
		_place_dash(route, reachable)

	func _place(mark: Node2D, well_id: StringName, visible_mark: bool) -> void:
		mark.visible = visible_mark and _owner_panel._state.wells.has(well_id)
		if mark.visible:
			mark.position = _owner_panel.well_screen_center(well_id)
			var button := _owner_panel._well_buttons.get(well_id) as Button
			if button:
				var icon := button.get_node("Icon") as TextureRect
				mark.scale = Vector2.ONE * (icon.size.x / 36.0) if icon.visible else Vector2.ONE

	func _place_dash(route: Array[StringName], reachable: bool) -> void:
		if _route_ids == route and _last_geometry == _geometry_version:
			_route_line.default_color = Color("f7bd67") if reachable else Color("926e55")
			_dash.visible = reachable and route.size() >= 2
			if _dash.visible and not _dash.get_node("AnimationPlayer").is_playing(): _dash.get_node("AnimationPlayer").play(&"run")
			return
		_route_ids = route.duplicate()
		_last_geometry = _geometry_version
		var curve := Curve2D.new()
		var ready := route.size() >= 2
		if ready:
			for well_id in route:
				if not _owner_panel._state.wells.has(well_id):
					ready = false
					break
				curve.add_point(_owner_panel._map_offset(well_id))
		_route_line.visible = ready
		_route_line.default_color = Color("f7bd67") if reachable else Color("926e55")
		_route_line.points = curve.get_baked_points() if ready else PackedVector2Array()
		if not ready or not reachable:
			_dash.hide()
			return
		_dash.curve = curve
		_dash.show()
		var player := _dash.get_node("AnimationPlayer") as AnimationPlayer
		if not player.is_playing():
			player.play(&"run")


# 航道坐标以画布中心为原点，平移和缩放只改变绘制变换。
class _MapBackdrop:
	extends Node2D

	var _canvas: _StarmapCanvas
	var _open_lanes := PackedVector2Array()
	var _closed_lanes := PackedVector2Array()

	func _init(canvas: _StarmapCanvas) -> void:
		_canvas = canvas

	func rebuild() -> void:
		_open_lanes.clear()
		_closed_lanes.clear()
		var panel := _canvas._owner_panel
		var wells := panel._state.wells
		var centers := {}
		for wid in wells:
			centers[wid] = panel._map_offset(wid)
		var seen := {}
		for wid in wells:
			var well := wells[wid] as GravityWellDef
			for nid in well.connected_wells:
				if not centers.has(nid):
					continue
				var key := [wid, nid] if String(wid) < String(nid) else [nid, wid]
				if seen.has(key):
					continue
				seen[key] = true
				if panel.can_reach(wid) and panel.can_reach(nid):
					_open_lanes.append(centers[wid])
					_open_lanes.append(centers[nid])
				else:
					_closed_lanes.append(centers[wid])
					_closed_lanes.append(centers[nid])
		queue_redraw()

	func _draw() -> void:
		# 负线宽让航线始终保持一个像素，不透明线避免交叉处叠亮。
		if not _closed_lanes.is_empty():
			draw_multiline(_closed_lanes, Color(0.1, 0.16, 0.18, 1.0), -1.0, false)
		if not _open_lanes.is_empty():
			draw_multiline(_open_lanes, Color(0.18, 0.45, 0.48, 1.0), -1.0, false)


func _bind_knowledge(link: KnowledgeLink,k: String,filter := "") -> void:
	var allowed := not knowledge_requested.get_connections().is_empty() and not k.is_empty() and _state.knowledge().can_open(k)
	link.configure(k,knowledge_requested.emit,allowed,filter)
