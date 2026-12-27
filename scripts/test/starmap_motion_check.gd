extends "res://scripts/test/enterprise_checks.gd"


func _touch(index: int, pos: Vector2, pressed: bool = true) -> void:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = pos
	event.pressed = pressed
	root.push_input(event, true)


func _drag(index: int, pos: Vector2) -> void:
	var event := InputEventScreenDrag.new()
	event.index = index
	event.position = pos
	root.push_input(event, true)


func _run() -> void:
	var fixture := preload("res://scene/test/starmap_200_test.tscn").instantiate()
	root.add_child(fixture)
	var p: StarmapPanel = fixture._map
	var t: StarmapTraffic = p._map_canvas._traffic
	var s: UniverseState = fixture._state
	p.set_jump_range(StarmapReach.UNLIMITED)
	var count := 0
	for id in s.wells:
		if p.can_depart_to(id): count+=1
	check(count==195,"主航网195个其他目的地")
	p.set_jump_available(false)
	check(not p.can_depart_to(&"well_108"),"关星门影响启航，不影响航程")
	p.set_jump_available(true)
	var route := p._map_canvas._dash.curve
	p._pan += Vector2(10,0)
	p._layout_well_buttons()
	check(p._map_canvas._dash.curve==route,"拖动不创建新路线")
	for zoom in [1.0,2.0,4.0]:
		p._zoom=zoom
		p._layout_well_buttons()
		check(p._active_icons.size() <= (0 if zoom<1.8 else 1 if zoom<3.5 else 3),"重点图标数量限制")
	var current_wid := p._state.current_well_id
	var current_btn: Button = p._well_buttons[current_wid]
	var current_icon := current_btn.get_node("Icon") as TextureRect
	var icon_sizes := {}
	for zoom in [1.0, 2.0, 3.5, 7.0, 12.0]:
		p._zoom = zoom
		p._layout_well_content(current_wid, current_btn)
		icon_sizes[zoom] = current_btn.size.x
	check(current_icon.visible and icon_sizes[3.5] == 68.0 and icon_sizes[7.0] == 136.0
		and icon_sizes[12.0] == 234.0, "星图放大超过 3.5 倍后星球图标随地图等比放大")
	check(is_equal_approx(current_icon.size.x, current_btn.size.x), "星球可点击区域与图标同步放大")
	check(absf(icon_sizes[12.0] / 12.0 - icon_sizes[3.5] / 3.5) < 0.1, "星球与地图相对大小保持稳定")
	p._zoom = 4.0
	p._layout_well_buttons()
	p._select_well(&"well_109")
	check(not p._map_canvas._selected.visible,"当前位置只保留一个定位环")
	for size in [0,6,12,20]:
		fixture._test_traffic(size)
		t.update_traffic(p,1.0)
		check(t.rows.size()==mini(size,12),"交通数量：%d" % size)
	if not t.rows.is_empty():
		var before := s.clock.seconds
		for c: ConvoyState in s.economy.fleet.ships.values(): c.phase=ConvoyState.Phase.DOCKED
		t.update_traffic(p,1.0)
		check(t.rows.is_empty() and s.clock.seconds==before,"离开在途状态清除标记，不推进经济")
	var wid := s.current_well_id
	var company := s.get_station_operator(s.current_well().station_id)
	s.set_control(wid,&"south")
	check(s.get_station_operator(s.current_well().station_id)==company,"变更控制权不修改经营权")
	check(p.get_node("%ControlFaction/Artwork").texture != p.get_node("%StationOperator/Artwork").texture,"政治与企业使用不同徽标资源")
	s.set_operator(s.current_well().station_id,&"stlg")
	check(s.get_controlling_faction(wid).id==&"south" and p.get_node("%StationOperator/Value").text.contains("星穹物流"),"变更运营方只更新公司")
	p._select_well(&"well_199")
	check(p.get_node("%MainStation/Value").text.contains("无主站") and p.get_node("%ControlFaction/Value").text.contains("归属未定"),"空站无主标记")
	var portrait := p.get_node("Layout/Side/Portrait") as FieldDiagram
	check(portrait._visuals == p._visuals and portrait._preview_id == &"well_199","选中井由实际共用预览控件接管")
	await process_frame
	await process_frame
	var canvas := p.get_map_canvas()
	check(canvas.size.x > 16.0 and canvas.size.y > 16.0, "星图画布完成布局")
	var start_zoom := p._zoom
	var mid := canvas.get_global_transform_with_canvas() * (canvas.size * 0.5)
	_touch(0, mid + Vector2(-36, 0))
	_touch(1, mid + Vector2(36, 0))
	_drag(0, mid + Vector2(-72, 0))
	_drag(1, mid + Vector2(72, 0))
	check(p._zoom > start_zoom + 0.2, "双指张开放大星图")
	_drag(0, mid + Vector2(-20, 0))
	_drag(1, mid + Vector2(20, 0))
	check(p._zoom < start_zoom + 0.8, "双指收拢缩小星图")
	_touch(0, mid, false)
	_touch(1, mid, false)
	p._fit_map()
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_UP
	wheel.pressed = true
	wheel.factor = 1.0
	wheel.position = canvas.get_global_transform_with_canvas() * (canvas.size * 0.5)
	root.push_input(wheel, true)
	await process_frame
	check(p._zoom_target > 1.0, "滚轮仍可放大星图")
	p._fit_map()
	var trigger := InputEventJoypadMotion.new()
	trigger.axis = JOY_AXIS_TRIGGER_RIGHT
	trigger.axis_value = 1.0
	root.push_input(trigger, true)
	p._process(0.2)
	check(p._zoom > 1.0, "手柄右扳机放大星图")
	trigger.axis_value = 0.0
	root.push_input(trigger, true)
	p.hide()
	check(not p._visuals.is_processing() and p._visuals._queue.is_empty() and portrait._visuals == null and portrait.still == null,"隐藏停机并释放预览订阅、待处理请求和显示纹理")
	fixture.queue_free()
	await process_frame
	done("starmap_motion")
