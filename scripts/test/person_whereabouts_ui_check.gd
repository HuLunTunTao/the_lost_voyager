extends "res://scripts/test/person_whereabouts_test_kit.gd"

## 联系人/人物档案权威实时位置与活动回归：只读原生世界模拟、不唤醒、不拿任职地或旧航线冒充实时位置。
const QIMING := &"qiming_civil"

var _shell: TabletShell
var _state: UniverseState

func _frames(count := 2) -> void:
	for i in count:
		await process_frame

func _run() -> void:
	await _ui_contacts_and_dossier()
	_test_activities_from_native_world()
	done("person_whereabouts_ui")

func _ui_contacts_and_dossier() -> void:
	_state = UniverseState.create_new()
	_inject_services(_state)
	_state.people.xiaohu.known = true
	# 未登记到原生世界模拟的已知 NPC：档案/联系人不得把任职地或旧航线当实时位置。
	var ghost := PersonState.new("test_whereabouts_ghost", "未接入记录员", 40)
	ghost.known = true
	ghost.job = "船长"
	ghost.vessel = "express2"
	_state.people[ghost.id] = ghost
	var ghost_convoy: ConvoyState = _state.economy.fleet.ships.get(&"express2") as ConvoyState
	ghost_convoy.phase = ConvoyState.Phase.OUTBOUND
	ghost_convoy.destination = &"twin_tide"
	ghost_convoy.origin_station = &"red_iron_station"
	ghost_convoy.destination_station = &"tide_port"
	ghost_convoy.commodity = &"compute_chip"
	ghost_convoy.quantity = 3
	check(_prepare_native_world(_state), "原生世界模拟可用且测试夹具已登记商船/乘员")
	if not _state.world.native_available():
		check(false, "需要已构建 NativeWorldSimulation 的扩展库")
		return
	var sim: Variant = _state.world.native_simulation()
	var well_native: int = _well_native_id(_state, &"qiming_hub")
	var before := {
		"now": int(sim.now()),
		"last_tick": _state.world.last_tick(),
		"well": sim.well_info(well_native),
		"pending": int(sim.pending_event_count()),
		"seconds": _state.clock.seconds,
	}
	var live := _state.person_whereabouts("xiaohu")
	check(bool(live.get("ok", false)) and live.source == "native_world" and live.location_kind == "berth" \
		and live.activity_kind == "trading" and live.well == &"qiming_hub" and live.station == &"qiming_station" \
		and int(live.berth) >= 0, "小胡实时位置来自原生世界：靠泊启明港站泊位、交易/装卸")
	check(String(live.location_text).contains("已靠泊") and String(live.location_text).contains("泊位") \
		and String(live.summary).contains("交易"), "实时位置文案包含井、站、泊位与交易活动")
	check(int(live.observed_tick) == int(sim.now()) and live.source_label == "原生世界模拟", "观测时刻取服务器原生世界当前步")
	# 未登记到原生世界模拟的已知 NPC：不把任职地或旧航线当实时位置。
	var leader_id := String(_state.governance.governments[QIMING].leader)
	var seat_name := _state.get_well(_state.governance.governments[QIMING].capital).display_name
	var posted := PersonProfile.posting(_state, _state.people[leader_id] as PersonState)
	check(posted.area_label == "任职辖区" and posted.area == seat_name, "夹具：首脑公开任职记录为任职辖区")
	var leader_live_info := _state.person_whereabouts(leader_id)
	check(bool(leader_live_info.get("ok", false)) and leader_live_info.location_kind == "station" \
		and leader_live_info.station == &"qiming_station" and String(leader_live_info.location_text).contains("站内"),
		"已登记人物按原生权威位置显示站内所在，而非任职辖区")
	var unmapped := _state.person_whereabouts(ghost.id)
	check(not bool(unmapped.get("ok", true)) and unmapped.source == "unavailable" \
		and unmapped.location_text == "暂无权威实时定位", "未登记人物返回暂无权威实时定位")
	check(not String(unmapped.summary).contains(seat_name) and not String(unmapped.summary).contains("双潮") \
		and not String(unmapped.summary).contains("→") and String(unmapped.summary).contains("不以任职地"), "未登记人物不把任职辖区或旧航线当实时位置")
	# 打开平板联系人列表。
	_shell = load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	_shell.setup(_state, {"station_id": _state.docked_station_id})
	root.add_child(_shell)
	await _frames(2)
	_shell.select_app(&"contacts")
	await _frames(2)
	var contacts := _shell.get_active_app_node()
	check(contacts != null, "联系人应用已加载")
	var contact_row := contacts.find_child("Contact_xiaohu", true, false) as Control
	check(contact_row != null and contact_row.is_visible_in_tree(), "已知 NPC 出现在联系人列表")
	var live_label := contact_row.find_child("LiveWhereabouts", true, false) as Label if contact_row != null else null
	check(live_label != null and live_label.text.contains("实时位置：") and live_label.text.contains("已靠泊") \
		and live_label.text.contains("交易"), "联系人行显示权威实时位置与交易活动")
	var leader_row := contacts.find_child("Contact_" + leader_id.validate_node_name(), true, false) as Control
	check(leader_row != null and leader_row.is_visible_in_tree(), "已知政府首脑出现在联系人列表")
	var leader_live := leader_row.find_child("LiveWhereabouts", true, false) as Label if leader_row != null else null
	check(leader_live != null and leader_live.text.contains("站内") and leader_live.text.contains("房间") \
		and not leader_live.text.contains("任职辖区"), "联系人行按原生权威位置显示首脑站内房间，而非任职辖区")
	check(_printed(leader_row).contains("任职辖区"), "联系人列表仍保留公开任职记录且与实时位置分列")
	var ghost_row := contacts.find_child("Contact_" + ghost.id.validate_node_name(), true, false) as Control
	check(ghost_row != null and ghost_row.is_visible_in_tree(), "未登记人物仍出现在联系人列表")
	var ghost_live := ghost_row.find_child("LiveWhereabouts", true, false) as Label if ghost_row != null else null
	check(ghost_live != null and ghost_live.text.begins_with("实时位置：暂无权威实时定位") \
		and not ghost_live.text.contains("双潮") and not ghost_live.text.contains("→") \
		and not ghost_live.text.contains(seat_name), "联系人实时行不把旧航线或任职地当成实时位置:" + (ghost_live.text if ghost_live != null else "<null>"))
	# 打开小胡档案：实时位置与活动卡片。
	var dossier_button: Button = null
	if contact_row != null:
		for candidate in contact_row.find_children("*", "Button", true, false):
			if (candidate as Button).text == "查看档案":
				dossier_button = candidate as Button
				break
	check(dossier_button != null, "联系人提供查看档案入口")
	if dossier_button == null:
		return
	dossier_button.pressed.emit()
	await _frames(2)
	var dossier := contacts._dossier as PersonDossier
	check(dossier.visible and dossier.person_id == "xiaohu", "点击查看档案打开小胡人物档案")
	var whereabouts_card := dossier.find_child("WhereaboutsCard", true, false) as Control
	check(whereabouts_card != null and whereabouts_card.is_visible_in_tree(), "人物档案含实时位置与活动卡片")
	var card_text := _printed(whereabouts_card)
	check(card_text.contains("实时位置") and card_text.contains("已靠泊") and card_text.contains("泊位") \
		and card_text.contains(_state.get_station(&"qiming_station").display_name) and card_text.contains("当前活动") \
		and card_text.contains("靠泊交易/装卸"), "档案实时卡片显示井、站、泊位与交易活动")
	check(card_text.contains("原生世界模拟") and card_text.contains("观测时刻与来源") and card_text.contains("tick"), "档案注明观测时刻与原生世界来源")
	# 人物档案：未登记 NPC 卡片只说明暂无权威定位，不显示任职地/旧航线。
	contacts._open_profile(ghost.id)
	await _frames(2)
	check(dossier.person_id == ghost.id, "可打开未登记实时位置的已知人物档案")
	var ghost_card := dossier.find_child("WhereaboutsCard", true, false) as Control
	var ghost_card_text := _printed(ghost_card) if ghost_card != null else ""
	check(ghost_card != null and ghost_card_text.contains("暂无权威实时定位") \
		and not ghost_card_text.contains("双潮") and not ghost_card_text.contains("→") and not ghost_card_text.contains(seat_name),
		"档案实时卡片不把任职地或旧航线显示为实时位置")
	check(_printed(dossier).contains("随船记录"), "公开档案仍保留原有挂靠记录字段（与实时位置分列）")
	contacts._open_profile(leader_id)
	await _frames(2)
	var leader_card := dossier.find_child("WhereaboutsCard", true, false) as Control
	var leader_card_text := _printed(leader_card) if leader_card != null else ""
	check(leader_card != null and leader_card_text.contains("实时位置") and leader_card_text.contains("站内") \
		and leader_card_text.contains("房间") and leader_card_text.contains("站内活动") \
		and not leader_card_text.contains("任职辖区"), "首脑档案按原生权威位置显示站内房间与活动")
	check(_printed(dossier).contains("任职辖区"), "公开档案仍保留任职记录（非实时位置）")
	# 查询不唤醒、不推进、不消耗随机数：联系人渲染与档案查询前后原生世界状态完全一致。
	var after := {
		"now": int(sim.now()),
		"last_tick": _state.world.last_tick(),
		"well": sim.well_info(well_native),
		"pending": int(sim.pending_event_count()),
		"seconds": _state.clock.seconds,
	}
	check(after.now == before.now and after.last_tick == before.last_tick and after.pending == before.pending \
		and after.seconds == before.seconds, "联系人/档案查询不推进世界时间、tick 或待处理事件")
	check(after.well == before.well and int(after.well.layer) == 3, "查询不改变井运行层，不唤醒 L2/L0 战场")
	# 反复查询也不改变结果。
	for i in 5:
		_state.person_whereabouts("xiaohu")
		_state.person_whereabouts(leader_id)
	check(int(sim.now()) == int(before.now) and sim.well_info(well_native) == before.well \
		and int(sim.pending_event_count()) == int(before.pending), "重复实时位置查询保持只读")
	_shell.queue_free()
	await _frames()

func _test_activities_from_native_world() -> void:
	var s := UniverseState.create_new()
	_inject_services(s)
	s.people.xiaohu.known = true
	check(_prepare_native_world(s), "活动夹具已登记原生世界实体")
	var sim: Variant = s.world.native_simulation()
	var token: int = s.world.writer_token()
	var ship_id := int(s.world.ship_native_id("convoy:express1"))
	var pilot_id := int(s.world.pilot_native_id("convoy:express1"))
	# 1. 停靠交易（初始）。
	var view := s.person_whereabouts("xiaohu")
	check(view.location_kind == "berth" and view.activity_kind == "trading" and view.activity == "靠泊交易/装卸", "停靠泊位且商船在港时显示交易/装卸")
	# 2. 出港 → 井内飞行。
	check(int(sim.order_undock(token, ship_id)) == 0, "原生世界接受出港订单")
	_advance_until_location(s, sim, token, ship_id, "flying")
	var flying := s.person_whereabouts("xiaohu")
	check(flying.location_kind == "flying" and flying.activity_kind == "flying" and flying.well == &"qiming_hub", "出港后在井内飞行")
	check(String(flying.summary).contains("飞行") and String(flying.location_text).contains(s.get_well(&"qiming_hub").display_name), "飞行位置显示所在井与飞行状态")
	# 3. 受袭规避（防务案件为权威活动来源）。
	var attack := s.defense.report_attack(s, {"attacker": &"player", "target": &"express1", "victim_org": &"stlg",
		"well": &"qiming_hub", "tick": int(sim.now()), "event": 1, "kind": &"hit", "damage": 5})
	check(bool(attack.ok) and int(attack.case_id) > 0, "防务案件 #1 成立")
	var observed_before := int(sim.now())
	var well_layer_before: int = int((sim.well_info(_well_native_id(s, &"qiming_hub")) as Dictionary).get("layer", -1))
	var evade := s.person_whereabouts("xiaohu")
	check(evade.location_kind == "flying" and evade.activity_kind == "evade" and evade.threat == "规避追击" \
		and int(evade.case_id) == int(attack.case_id) and String(evade.summary).contains("规避追击") \
		and String(evade.summary).contains("案件 #%d" % int(attack.case_id)), "受袭商船船长显示正在规避追击并引用案件")
	check(int(sim.now()) == observed_before and int((sim.well_info(_well_native_id(s, &"qiming_hub")) as Dictionary).get("layer", -1)) == well_layer_before, "规避查询不唤醒/推进战场")
	check(bool(s.defense.close_attack_case(s, int(attack.case_id), "夹具结案").ok), "结案夹具")
	check(s.person_whereabouts("xiaohu").activity_kind == "flying", "结案后恢复飞行活动")
	# 4. 跃迁中：原生世界登记的航道对象与人物映射（from_well → to_well / arrive_tick）。
	var transit_ship_id := 90011
	var transit_person_id := 90012
	var now_tick := int(sim.now())
	var transit_init := {"id": transit_ship_id, "org": 9100, "location": "transit",
		"from_well": _well_native_id(s, &"qiming_hub"), "to_well": _well_native_id(s, &"twin_tide"),
		"from_gate": 6, "to_gate": 10, "depart_tick": now_tick, "arrive_tick": now_tick + 360,
		"profile": _ship_profile(9100)}
	check(int(sim.register_ship(token, transit_init)) == 0, "夹具：原生世界登记航道舰船")
	check(int(sim.register_person(token, transit_person_id)) == 0, "夹具：原生世界登记航道乘员")
	check(int(sim.place_person_aboard(token, transit_person_id, transit_ship_id, true)) == 0, "夹具：乘员随航道舰船")
	var transit_person := PersonState.new("test_transit_crew", "航道测试乘员", 30)
	transit_person.known = true
	s.people[transit_person.id] = transit_person
	var person_ids: Dictionary = s.world.get("_person_ids")
	person_ids[transit_person.id] = transit_person_id
	s.world.set("_person_ids", person_ids)
	var transit := s.person_whereabouts(transit_person.id)
	check(bool(transit.get("ok", false)) and transit.location_kind == "transit" and transit.activity_kind == "jumping" \
		and transit.from_well == &"qiming_hub" and transit.to_well == &"twin_tide" \
		and String(transit.location_text).contains("跃迁航道") and String(transit.activity).contains("跃迁中"), "跃迁中显示起讫井与航道状态")
	check(String(transit.summary).contains(s.get_well(&"qiming_hub").display_name) and String(transit.summary).contains(s.get_well(&"twin_tide").display_name), "跃迁位置显示起讫井名")
	# 5. 站内房间休息：通过世界运行时 place_person_rest 安排，到期后恢复站内活动。
	var leader_id := String(s.governance.governments[&"qiming_civil"].leader)
	var leader: PersonState = s.people.get(leader_id) as PersonState
	leader.known = true
	var station_before := s.person_whereabouts(leader_id)
	check(bool(station_before.get("ok", false)) and station_before.location_kind == "station" \
		and station_before.station == &"qiming_station", "站内人物初始显示站内位置与房间")
	var until_tick := int(sim.now()) + 600
	check(bool(s.world.place_person_rest(s, leader_id, &"qiming_station", 3, until_tick)), "通过世界运行时安排站内房间休息")
	var resting := s.person_whereabouts(leader_id)
	check(resting.location_kind == "station" and resting.station == &"qiming_station" and int(resting.room) == 3 \
		and resting.activity_kind == "resting" and String(resting.activity).contains("休息中") \
		and String(resting.activity).contains("至 tick %d" % until_tick), "站内房间休息显示房间号与结束 tick")
	check(String(resting.location_text).contains("站内") and String(resting.location_text).contains("房间 3") \
		and String(resting.location_text).contains(s.get_station(&"qiming_station").display_name), "站内位置显示井、站与房间")
	# 休息到期后回到站内活动。
	s.world.advance(s, until_tick + 2)
	var awake := s.person_whereabouts(leader_id)
	check(awake.location_kind == "station" and awake.activity_kind == "station" and not String(awake.activity).contains("休息中"), "休息到期后显示站内活动")
	# 6. 战斗/被追缉：责任人被防务案件记录。
	var fight := s.defense.report_attack(s, {"attacker": &"xiaohu", "target": &"express2", "victim_org": &"stlg",
		"well": &"red_iron_belt", "tick": int(sim.now()), "event": 2, "kind": &"hit", "damage": 5})
	check(bool(fight.ok) and int(fight.case_id) > 0, "以已知 NPC 为责任人的案件成立")
	var combat := s.person_whereabouts("xiaohu")
	check(combat.activity_kind == "combat" and combat.threat == "被追缉" and int(combat.case_id) == int(fight.case_id) \
		and String(combat.activity).contains("交战中") and String(combat.summary).contains("案件 #%d" % int(fight.case_id)), "被追缉责任人显示交战中")

func _advance_until_location(s: UniverseState, sim: Variant, _token: int, ship_id: int, wanted: String) -> bool:
	var tick: int = int(s.world.last_tick())
	for i in 10:
		if String(sim.ship_info(ship_id).get("location", "")) == wanted:
			return true
		tick += 1
		if s.world.advance(s, tick) != 0:
			break
	return String(sim.ship_info(ship_id).get("location", "")) == wanted
