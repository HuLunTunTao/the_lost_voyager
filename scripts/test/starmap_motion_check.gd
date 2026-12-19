extends "res://scripts/test/enterprise_checks.gd"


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
	p.hide()
	check(not p._visuals.is_processing() and p._visuals._queue.is_empty() and portrait._visuals == null and portrait.still == null,"隐藏停机并释放预览订阅、待处理请求和显示纹理")
	fixture.queue_free()
	await process_frame
	done("starmap_motion")
