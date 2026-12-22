extends "res://scripts/test/enterprise_checks.gd"

func _ground(id: StringName) -> GravityWellGround:
	for i in 60:
		var ground := current_scene as GravityWellGround
		if ground and ground._well and ground._well.well_id == id: return ground
		await process_frame
	return null


func _arrival_visible(hint: String) -> bool:
	for frame in 60:
		await process_frame
		var hud := NotificationService.peek_hud() as NotificationHud
		if hud and hud.is_showing() and hint in hud.current_title():
			return not SceneManager.presented_cover_blocks() and not SceneManager.presented_holds_toast()
	return false


func _run() -> void:
	RpgSession.reset()
	var wells: Array[StringName] = [&"qiming_hub",&"red_iron_belt",&"shattered_rim", &"twin_tide", &"amber_forge",
		&"mirror_sea", &"ever_summer", &"ember_gate"]
	for id in wells:
		var path := RpgCatalog.scene_path_for(id)
		check(path.begins_with("res://scene/world/wells/"),"正式井进入实际场景 %s" % id)
		if path.is_empty(): continue
		var packed := load(path) as PackedScene
		if not packed:
			check(false,"场景不能加载: "+path)
			continue
		var ground := packed.instantiate() as GravityWellGround
		if not ground:
			check(false,"地面根类型不对: "+path)
			continue
		var planets: Array[SpacePlanet] = []
		var stars: Array[SpaceStar] = []
		var stations: Array[SpaceStation] = []
		var gates: Array[JumpGate] = []
		for layer: Node in ground.get_node("CelestialLayer").get_children():
			for body: Node in layer.get_children():
				if body is SpacePlanet: planets.append(body)
				if body is SpaceStar: stars.append(body)
		for node: Node in ground.get_node("WorldObjects").get_children():
			if node is SpaceStation: stations.append(node)
			if node is JumpGate: gates.append(node)
		var expected_stations: int = {&"mirror_sea": 3, &"ever_summer": 4, &"ember_gate": 3}.get(id, 1)
		var expected_planets := 2 if id == &"twin_tide" or expected_stations > 1 else 1
		if planets.size()!=expected_planets or stars.size()!=1 or stations.size()!=expected_stations or gates.size()!=1:
			check(false,"实际场景天体、站点或跃迁门数量不符 %s" % id)
			ground.free()
			continue
		var ids := [planets[0].get_instance_id(),stars[0].get_instance_id(),stations[0].get_instance_id(),gates[0].get_instance_id()]
		RpgSession.reset()
		check(change_scene_to_node(ground) == OK,"直接打开正式场景")
		var live := await _ground(id)
		check(live!=null and live==ground,"直接 F6 初始化到正确井")
		if not live: continue
		check(RpgSession.state.market_for(live._well.primary_station_id) != null, "主站可交易 %s" % id)
		for station in stations:
			var market := RpgSession.state.market_for(station.entity_id)
			check(live._station_nodes.get(station.entity_id) == station, "保留站点实例 " + station.display_name)
			var has_industry := station.entity_id in [CivilianSupply.PLANT,CivilianSupply.YARD]
			var has_feed := station.entity_id in [CivilianRefinery.SOURCE,CivilianRefinery.DEST]
			var has_substrate := station.entity_id in [CivilianFabrication.SOURCE,CivilianFabrication.DEST,&"qiming_station",&"pier_seven"]
			var has_culture := station.entity_id in [&"green_ear",&"summer_port",&"tide_port",&"qiming_station"]
			check(market != null and market.entries.size() == 4 + int(has_industry) + int(has_feed) + int(has_substrate) + int(has_culture)
				and market.has_commodity(CivilianSupply.COMPONENT) == has_industry
				and market.has_commodity(CivilianRefinery.FEED) == has_feed
				and market.has_commodity(CivilianFabrication.FEED) == has_substrate
				and market.has_commodity(CivilianProvisioning.FOOD) == has_culture
				and RpgSession.state.equity.companies.has(market.company_id),
				"独立市场及有效运营方 " + station.display_name)
			live._player.global_position = station.global_position
			check(live._nearest_station() == station.entity_id, "就近接驳 " + station.display_name)
		for planet in planets:
			check(is_instance_valid(planet) and planet.is_inside_tree(), "保留背景行星 %s" % id)
		check(is_instance_id_valid(ids[0]) and is_instance_id_valid(ids[1]) and is_instance_valid(live._station) and is_instance_valid(live._jump_gate) and live._station.get_instance_id()==ids[2] and live._jump_gate.get_instance_id()==ids[3],"保留编辑场景实例 ID")
		check(live._station_nodes.size()==expected_stations and is_instance_valid(live._station) and is_instance_valid(live._jump_gate) and live._station.ship_entered_portal.get_connections().size()==1 and live._jump_gate.ship_entered_gate.get_connections().size()==1 and live.player_hud!=null,"一次实体注册、一次信号和 HUD")
	var session := RpgSession.ensure_state()
	var farm := session.market_for(&"green_ear")
	var collector := session.market_for(&"shepherd")
	var residence := session.market_for(&"sunny_river")
	check(collector.buy_price(&"fusion_cell") < farm.sell_price(&"fusion_cell"), "牧神至青穗的电池价差")
	check(farm.buy_price(&"synth_milk_tea") < residence.sell_price(&"synth_milk_tea"), "青穗至晴川的原浆价差")
	for id in [&"qiming_hub", &"ever_summer", &"mirror_sea", &"twin_tide", &"amber_forge",
			&"ember_gate", &"shattered_rim", &"red_iron_belt", &"qiming_hub"]:
		check(RpgSession.enter_gravity_well(id),"正式会话路线 %s" % id)
		check(SceneManager.presented_title()==RpgSession.state.current_well().display_name and SceneManager.presented_kicker()=="星门跃迁","进井地名 %s" % id)
		var ground := await _ground(id)
		check(ground!=null and ground.scene_file_path==RpgCatalog.scene_path_for(id),"SceneManager 选择实际井场景")
		if DisplayServer.get_name()=="headless" and ground!=null:
			check(await _arrival_visible("开关武器"),"headless 进井后撤幕并显示到达提示 %s" % id)
	var port := session.current_well().station_id
	check(RpgSession.dock_station(port),"接驳走原站内入口")
	var stationed := session.get_station(port)
	check(stationed!=null and SceneManager.presented_title()==stationed.display_name and SceneManager.presented_kicker()=="停靠","进站地名")
	for i in 60:
		if current_scene is StationInterior: break
		await process_frame
	check(current_scene is StationInterior and session.docked_station_id==port,"实际站内生成且站 ID 一致")
	if DisplayServer.get_name()=="headless" and current_scene is StationInterior:
		check(await _arrival_visible("走动"),"headless 进站后撤幕并显示到达提示")
	RpgSession.undock_to_well()
	check(SceneManager.presented_kicker()=="离港" and SceneManager.presented_title()==session.current_well().display_name,"离港地名")
	var leaving := await _ground(&"qiming_hub")
	check(leaving!=null and session.last_station_id==port and session.last_well_entry_mode==&"undock","站内返回实际井并记录出生来源")
	var before := session.current_well_id
	check(not RpgSession.enter_gravity_well(&"unregistered") and session.current_well_id==before,"非法切换不写会话")
	var prior_scene := current_scene
	var prior_pause := paused
	check(SceneManager.change_world_scene(&"unregistered",session)==ERR_DOES_NOT_EXIST and current_scene==prior_scene and paused==prior_pause,"路由层也拒绝未知井，保留原场景与暂停")
	var removed := session.current_well().station_id
	check(session.remove_station(removed) and not session.markets.has(removed),"初始站与市场同退役")
	var added := WellStationDef.new()
	added.station_id = session.allocate_station_id()
	added.display_name = "测试站"
	check(session.add_station(before,added),"本局建设空间站")
	RpgSession.enter_gravity_well(&"red_iron_belt")
	await _ground(&"red_iron_belt")
	RpgSession.enter_gravity_well(before)
	var resumed := await _ground(before)
	check(resumed!=null and resumed._station_nodes.has(added.station_id) and not resumed._station_nodes.has(removed) and resumed._station_nodes.size()==1,"重进同一井静态退役站不复活，动态站只补一次")
	RpgSession.start_new_session(false)
	var fresh := await _ground(&"qiming_hub")
	check(fresh!=null and RpgSession.state!=session and fresh._station_nodes.has(removed),"新局恢复原场景和主站")
	await _timing_identity()
	await _configure_before_tree()
	done("world_scene")


## W02b：入树前注入——候选与全局不同也能完成配置，配置不改任一对象；入树消费注入。
func _configure_before_tree() -> void:
	RpgSession.reset()
	var global := RpgSession.ensure_state()
	var candidate := UniverseState.create_new()
	candidate.current_well_id = &"amber_forge"
	var seq := candidate.ledger.sequence
	var entries := candidate.tablet.messages.entries.size()
	var path := RpgCatalog.scene_path_for(&"amber_forge")
	var ground := (load(path) as PackedScene).instantiate() as GravityWellGround
	check(not is_same(candidate, global), "候选与已发布会话不同")
	ground.configure_world(candidate, &"amber_forge")
	check(is_same(ground._configured_state, candidate) and ground._configured_well_id == &"amber_forge",
		"入树前配置只保存引用与目标 ID")
	check(is_same(RpgSession.state, global) and candidate.current_well_id == &"amber_forge"
		and candidate.ledger.sequence == seq and candidate.tablet.messages.entries.size() == entries,
		"配置不发布会话也不修改任一对象")
	check(ground._station_nodes.is_empty() and ground._player == null, "配置不生成实体")
	RpgSession.state = candidate
	check(change_scene_to_node(ground) == OK, "注入后交树")
	var live := await _ground(&"amber_forge")
	check(live == ground and is_same(ground._state, candidate) and ground._configured_state == null
		and ground._configured_well_id == &"" and ground._well != null and ground._well.well_id == &"amber_forge",
		"入树消费注入并绑定候选会话")


## W02a：新局/续档的会话身份与时序——调用返回即已发布会话，目标 Ground 首次入树后身份一致。
func _timing_identity() -> void:
	RpgSession.reset()
	var old := RpgSession.ensure_state()
	old.credits = 12345
	old.docked_station_id = &"qiming_station"
	old.current_well_id = &"qiming_hub"
	var old_credits := old.credits
	var old_well := old.current_well_id
	var old_docked := old.docked_station_id
	var old_seq := old.ledger.sequence
	var entered: Array = []
	var observer := func(node: Node) -> void:
		if node is GravityWellGround: entered.append(node)
	node_added.connect(observer)
	RpgSession.start_new_session(false)
	var candidate := RpgSession.state
	check(candidate != null and not is_same(candidate, old), "新局调用返回即发布新会话对象")
	check(entered.is_empty(), "change_scene_to_node 返回时目标 Ground 尚未入树")
	check(candidate.current_well_id == &"qiming_hub" and candidate.docked_station_id == &""
		and candidate.last_well_entry_mode == &"undock", "调用返回时会话已提交目标井/离港/进入模式")
	check(old.credits == old_credits and old.current_well_id == old_well and old.docked_station_id == old_docked
		and old.ledger.sequence == old_seq, "旧对象未被候选数据覆盖")
	await process_frame
	await process_frame
	node_added.disconnect(observer)
	check(entered.size() == 1, "目标 Ground 首次入树一次")
	var ground := current_scene as GravityWellGround
	check(ground != null and ground == entered[0], "入树观察到的就是当前 Ground")
	if ground:
		check(is_same(ground._state, candidate) and is_same(RpgSession.state, candidate)
			and ground._well.well_id == candidate.current_well_id, "Ground、会话与目标井身份一致")
	check(old.tablet.messages.get_signal_connection_list("posted").is_empty(), "旧会话 posted 已解绑")
	check(candidate.tablet.messages.get_signal_connection_list("posted").size() == 1, "新会话 posted 仅连接一次")
