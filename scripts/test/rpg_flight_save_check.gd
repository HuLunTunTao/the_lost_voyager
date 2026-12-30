extends "res://scripts/test/governance_test_kit.gd"

const SAVE := "user://test_voyager_flight_restore.sav"
const WELL := &"amber_forge"
const PORT := &"dynamic_test_port"

func _run() -> void:
	RpgSession.set_process(false)
	RpgSession.start_new_session()
	for i in 6: await process_frame
	check(RpgSession.enter_gravity_well(WELL),"进入轨道正式场景")
	for i in 6: await process_frame
	var s := RpgSession.state
	var ground := current_scene as GravityWellGround
	if not ground:
		check(false,"场景不是 RPG 航行")
		done("rpg_flight_save")
		return
	var site := WellStationDef.new()
	site.station_id = PORT
	site.position = Vector2(-1100,480)
	site.display_name = "临时港务站"
	site.company_id = &"qiming_commerce"
	check(s.add_station(WELL,site),"场景接入动态登记站")
	var m := StationMarketState.new()
	m.station_id = PORT
	m.station_name = site.display_name
	m.company_id = site.company_id
	m.configure_entry(&"fusion_cell",140,12,16)
	s.markets[PORT] = m
	check(s.set_operator(PORT,&"red_iron_mining"),"真实运行时运营主体变更")
	# 避开冶炼站巡逻轨道，恢复后仍要正常执行碰撞和位移。
	var position := Vector2(490,823)
	ground._player.position = position
	ground._player.velocity = Vector2.ZERO
	ground._player.rotation = 0.5
	ground._player.hp = 711
	s.advance_time(6.375)
	var original := s.clock.remainder
	var outgoing := RpgSaveStore.snapshot(s)
	var data: Dictionary = outgoing.data
	data.state.fields.tablet.fields.pages = {&"profile":{"focus":NodePath("/root/Global")}}
	check(not RpgSaveStore.from_snapshot(data).ok,"拒绝含跨页面绝对节点路径的损坏快照")
	var previous_flight := s.saved_flight
	check(not RpgSession.save_manual_slot(0).ok and is_same(s.saved_flight, previous_flight),
		"槽位写入失败后保留原航行检查点")
	var container := root.get_node("RpgBattleHosts")
	var active_nodes := container.get_children()
	var saved := RpgSession.save_game(SAVE)
	check(is_same(s.saved_flight, previous_flight), "存盘后保留原航行检查点")
	check(saved.ok,"实际轨道场景可写盘：" + String(saved.get("reason","")))
	if not saved.ok:
		done("rpg_flight_save")
		return
	await process_frame
	check(container.get_children() == active_nodes, "写盘回读校验释放临时宿主和时钟，保留当前战场")
	ground._player.position = Vector2(400,400)
	var previous_session := s
	check(RpgSession.continue_saved_game(SAVE).ok,"从磁盘读档跳回轨道")
	var candidate := RpgSession.state
	check(candidate != null and not is_same(candidate, previous_session), "续档调用返回即发布新会话对象")
	await scene_changed
	ground = current_scene as GravityWellGround
	check(ground != null and ground._player.position.is_equal_approx(position) and ground._player.velocity.is_zero_approx(),
		"恢复场景就绪时，首个物理步之前的位姿与存盘相符")
	for i in 6: await process_frame
	s = RpgSession.state
	check(ground != null and is_same(ground._state, candidate) and is_same(s, candidate)
		and ground._well.well_id == WELL, "续档 Ground、会话与目标井身份一致")
	check(previous_session.current_well_id == WELL and previous_session.docked_station_id == &""
		and previous_session.tablet.messages.get_signal_connection_list("posted").is_empty(),
		"续档后旧会话未被候选覆盖且 posted 已解绑")
	check(candidate.tablet.messages.get_signal_connection_list("posted").size() == 1, "续档新会话 posted 仅连接一次")
	check(ground!=null and ground._player.position.distance_to(position)<2.0
		and is_equal_approx(ground._player.rotation,0.5) and ground._player.hp==711 and s.clock.remainder==original,"恢复真实玩家位置、朝向、船体和时钟")
	var restored := s.station_in(WELL,PORT)
	check(restored!=null and restored.position==site.position and ground._station_nodes.has(PORT)
		and s.get_station_operator(PORT)==&"red_iron_mining" and s.market_for(PORT).stock_of(&"fusion_cell")==12,
		"真实动态站点、运营方和市场存量重建")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE))
	done("rpg_flight_save")
