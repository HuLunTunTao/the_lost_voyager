extends "res://scripts/test/governance_test_kit.gd"

## 原生世界运行时生命周期集成验收（单一权威）：
## 1) 真实商船跨井后再同井转泊（同一原生舰 ID，不重复登记）；2) 船长站内休息阻挡派单、提前召回使旧日程失效、
##    命令冲突只生效一次、死亡走真实损失结算且不再随机抽签、修复后可用新舰 ID 重新登记；
## 3) 跃迁航道中存读档，恢复后两世界同步推进逐步一致；4) 防务舰/海盗舰稳定映射与 state 变化同步原生军令动作；
## 5) 人物初始落位：首脑在各自首府站、挂靠/船长随船、无在场依据者保持未定位。

const WorldRuntime := preload("res://scripts/rpg/world_runtime.gd")
const PersonWhereabouts := preload("res://scripts/rpg/person_whereabouts.gd")
const IRON := CivilianSupply.ORE


func _settle_ready(s: UniverseState, convoy: ConvoyState) -> void:
	if convoy.captain != "" and s.people.has(convoy.captain):
		PersonDirectory.discover(s, convoy.captain)
	s.economy.fleet.ships.clear()
	s.economy.fleet.ships[convoy.id] = convoy


func _configure_markets(s: UniverseState, from_station: StringName, to_station: StringName, convoy: ConvoyState) -> void:
	s.ledger.external(convoy.company, 1500, "测试周转金")
	var mine := s.market_for(from_station)
	var forge := s.market_for(to_station)
	if mine != null and forge != null:
		mine.configure_entry(IRON, 36, 60, 8, 0.6)
		forge.configure_entry(IRON, 36, 0, 32, 2.1)


func _pick_dockable_stations(s: UniverseState, well_id: StringName, company: StringName) -> Array:
	var rows: Array = []
	var def := s.get_well(well_id)
	if def == null:
		return rows
	for station: WellStationDef in def.stations:
		if station.dockable and s.market_for(station.station_id) != null and s.civil_ops.permits_berth(s, company, station.station_id):
			rows.append(station.station_id)
	return rows


## 找一口与 qiming_hub 连通、且有两座可接驳站点的井（ever_summer）。
func _pick_transfer_dest(s: UniverseState, from_well: StringName, company: StringName) -> Dictionary:
	for raw: Variant in s.get_well(from_well).connected_wells:
		var dest := StringName(String(raw))
		var stations := _pick_dockable_stations(s, dest, company)
		if stations.size() >= 2:
			return {"well": dest, "first": stations[0], "second": stations[1]}
	return {}


func _advance_until(s: UniverseState, condition: Callable, max_frames: int = 12000) -> int:
	var frames := 0
	while frames < max_frames:
		s.advance_time(1.0 / 60.0)
		frames += 1
		if bool(condition.call()):
			break
	return frames


func _prepare(s: UniverseState) -> ConvoyState:
	s.world.enable_convoy_authority(true)
	var convoy: ConvoyState = s.economy.fleet.ships.get(&"express1") as ConvoyState
	_settle_ready(s, convoy)
	s.docked_station_id = &"qiming_station"
	s.current_well_id = &"qiming_hub"
	convoy.well = &"qiming_hub"
	convoy.station = &"qiming_station"
	convoy.phase = ConvoyState.Phase.DOCKED
	convoy.ready_cycle = 0
	return convoy


func _transit_query(s: UniverseState, pid: String) -> Dictionary:
	return PersonWhereabouts.query(s, pid)


func _test_transfer_and_same_well() -> void:
	var s := UniverseState.create_new()
	var convoy := _prepare(s)
	var dest := _pick_transfer_dest(s, &"qiming_hub", convoy.company)
	check(not dest.is_empty() and dest.well != &"qiming_hub", "夹具：存在可跨井抵达且有两站的井")
	if dest.is_empty():
		return
	var origin_ship: int = s.world.ship_native_id("convoy:express1")
	_configure_markets(s, &"qiming_station", dest.first, convoy)
	s.set_danger(&"qiming_hub", 2)
	s.set_danger(dest.well, 2)
	convoy.planned_destination = dest.well
	convoy.planned_station = dest.first
	var trip0 := convoy.trip
	s.economy.fleet.dispatch(s, convoy)
	# 正常市场派单的两个自动存档时机：派单当 tick（等待出港）与真实出港后在途。
	var save_wait := RpgSaveStore.snapshot(s)
	check(bool(save_wait.ok) and bool(RpgSaveStore.from_snapshot(save_wait.data).ok),
		"正常市场派单当 tick 主线存读档成功" if bool(save_wait.get("ok", false)) else "派单存档失败：" + String(save_wait.get("reason", "")))
	var in_flight_saved := false
	var frames := 0
	while frames < 12000:
		s.advance_time(1.0 / 60.0)
		frames += 1
		var loc_now := String(s.world.ship_info_for("convoy:express1").get("location", ""))
		if loc_now == "flying" and not in_flight_saved:
			in_flight_saved = true
			var save_fly := RpgSaveStore.snapshot(s)
			check(bool(save_fly.ok) and bool(RpgSaveStore.from_snapshot(save_fly.data).ok),
				"正常商船离港在途主线存读档成功" if bool(save_fly.get("ok", false)) else "离港存档失败：" + String(save_fly.get("reason", "")))
		if convoy.phase == ConvoyState.Phase.DOCKED and convoy.trip == trip0 + 1 and loc_now == "berth":
			break
	check(in_flight_saved, "跨井航次真实经过在途飞行并存档验证")
	check(frames < 12000 and convoy.well == dest.well and convoy.station == dest.first, "跨井航次靠泊在第一目的站（%.1fs）" % (float(frames) / 60.0))
	check(s.world.ship_native_id("convoy:express1") == origin_ship, "跨井靠泊复用同一原生舰 ID（不重复登记）")
	var h1: Dictionary = convoy.history.front()
	check(not bool(h1.get("loss", true)) and convoy.quantity == 0, "跨井航次真实结算无损失（危险度抽签已停用）")
	# 同井转泊：不经过星门/航道，只从第一站出港飞往第二站。
	var cash_before := s.ledger.cash(convoy.company)
	convoy.planned_destination = dest.well
	convoy.planned_station = dest.second
	s.economy.fleet.dispatch(s, convoy)
	check(convoy.phase == ConvoyState.Phase.OUTBOUND and convoy.destination == dest.well
		and convoy.destination_station == dest.second, "同井转泊派单进入 OUTBOUND（目的同井第二站）")
	check(s.ledger.cash(convoy.company) == cash_before - EnterpriseService.FARE, "同井转泊只付一次航费")
	var saw_transit := false
	var saw_flying := false
	var frames2 := 0
	while frames2 < 8000:
		s.advance_time(1.0 / 60.0)
		frames2 += 1
		var info: Dictionary = s.world.ship_info_for("convoy:express1")
		if String(info.get("location", "")) == "transit":
			saw_transit = true
		elif String(info.get("location", "")) == "flying":
			saw_flying = true
		if convoy.phase == ConvoyState.Phase.DOCKED and convoy.station == dest.second and frames2 > 5:
			break
	check(frames2 < 8000 and convoy.station == dest.second and convoy.well == dest.well, "同井转泊在目的站完成（%.1fs）" % (float(frames2) / 60.0))
	check(saw_flying and not saw_transit, "同井转泊只走井内飞行，不伪造跃迁航道")
	check(s.world.ship_native_id("convoy:express1") == origin_ship, "同井转泊仍用同一原生舰 ID")
	var ship_end: Dictionary = s.world.ship_info_for("convoy:express1")
	check(String(ship_end.get("location", "")) == "berth", "同井转泊后原生舰停在第二站泊位")
	# 转泊前后联系人查询随船移动。
	var q := PersonWhereabouts.query(s, "xiaohu")
	check(bool(q.get("ok", false)) and q.get("location_kind", "") == "berth" and q.get("station", &"") == dest.second,
		"转泊后船长实时位置更新为第二站（%s）" % String(q.get("location_text", "")))


func _test_rest_conflict_death() -> void:
	var s := UniverseState.create_new()
	var convoy := _prepare(s)
	var dest := _pick_transfer_dest(s, &"qiming_hub", convoy.company)
	if dest.is_empty():
		return
	_configure_markets(s, &"qiming_station", dest.first, convoy)
	# 1) 船长站内休息：不能派单（不扣航费、不增航次）。
	var until_tick := s.absolute_tick() + 600
	check(s.world.place_person_rest(s, "xiaohu", &"qiming_station", 3, until_tick), "船长进入启明站房间 3 休息")
	var q_rest := PersonWhereabouts.query(s, "xiaohu")
	check(bool(q_rest.get("ok", false)) and q_rest.get("location_kind", "") == "station"
		and int(q_rest.get("room", 0)) == 3 and String(q_rest.get("activity_kind", "")) == "resting",
		"联系人查询：船长显示站内休息（%s / %s）" % [String(q_rest.get("location_text", "")), String(q_rest.get("activity", ""))])
	var trip0 := convoy.trip
	var ledger0 := s.ledger.sequence
	convoy.planned_destination = dest.well
	convoy.planned_station = dest.first
	s.economy.fleet.dispatch(s, convoy)
	check(convoy.phase == ConvoyState.Phase.DOCKED and convoy.trip == trip0 and s.ledger.sequence == ledger0,
		"船长休息时派单被拒绝（不扣航费、不占航次）")
	check(convoy.status == "船长不在岗", "拒绝原因写入商船状态")
	var resting := RpgSaveStore.from_snapshot(RpgSaveStore.snapshot(s).data)
	check(resting.ok, "休息中的船长可存读档")
	if resting.ok:
		var copy: UniverseState = resting.state
		copy.advance_time(1.0)
		check(copy.world.person_info("xiaohu").busy and copy.world.ship_info_for("convoy:express1").pilot == 0,
			"读档复核船长任职不打断休息或补上替班员")
	# 2) 提前召回：返船任驾驶，旧休息日程到期不得再次触发。
	s.advance_time(1.0)
	check(s.world.recall_person(s, "xiaohu", "convoy:express1", true), "40 秒前提前召回船长返船")
	var q_back := PersonWhereabouts.query(s, "xiaohu")
	check(bool(q_back.get("ok", false)) and q_back.get("location_kind", "") == "berth"
		and String(q_back.get("activity_kind", "")) != "resting", "召回后显示在泊位船上、不再休息")
	var before_until := s.absolute_tick()
	check(until_tick > before_until, "旧休息到期时刻仍在未来")
	var frames := 0
	while s.absolute_tick() <= until_tick + 5 and frames < 700:
		s.advance_time(1.0 / 60.0)
		frames += 1
	var q_after := PersonWhereabouts.query(s, "xiaohu")
	check(bool(q_after.get("ok", false)) and q_after.get("location_kind", "") == "berth"
		and String(q_after.get("activity_kind", "")) != "resting", "旧休息到期不重复触发（日程版本失效）")
	# 3) 命令冲突：同一 tick 两次派单只生效一次、只扣一次航费。
	var cash_before := s.ledger.cash(convoy.company)
	var trip_before := convoy.trip
	s.economy.fleet.dispatch(s, convoy)
	var cash_mid := s.ledger.cash(convoy.company)
	var trip_mid := convoy.trip
	s.economy.fleet.dispatch(s, convoy)
	check(convoy.phase == ConvoyState.Phase.OUTBOUND and trip_mid == trip_before + 1 and convoy.trip == trip_mid,
		"同一 tick 重复派单只增加一个航次")
	check(cash_mid < cash_before and s.ledger.cash(convoy.company) == cash_mid,
		"重复派单不再扣航费或采购款")
	# 4) 出港后井内飞行中被毁：真实死亡结算（非危险度抽签）、乘员转救生舱、重复报告幂等。
	var saw_flying := _advance_until(s, func() -> bool:
		return String(s.world.ship_info_for("convoy:express1").get("location", "")) == "flying", 4000)
	check(saw_flying < 4000, "商船真实出港进入井内飞行")
	var dead_ship_id: int = s.world.ship_native_id("convoy:express1")
	var ledger_before_death := s.ledger.sequence
	check(s.world.report_ship_destroyed(s, "convoy:express1", "test_attack"), "报告中弹毁船成功")
	var q_pod := PersonWhereabouts.query(s, "xiaohu")
	check(bool(q_pod.get("ok", false)) and q_pod.get("location_kind", "") == "well_entity",
		"船毁后船长位置转为井内独立实体/救生舱（%s）" % String(q_pod.get("location_text", "")))
	var h_dead: Dictionary = convoy.history.front()
	check(bool(h_dead.get("loss", false)) and convoy.phase != ConvoyState.Phase.OUTBOUND, "真实损失写入结算历史并离开航行")
	check(convoy.phase == ConvoyState.Phase.REBUILD and convoy.hp == 0, "有维修资金时进入重建阶段")
	var seq_after := s.ledger.sequence
	check(not s.world.report_ship_destroyed(s, "convoy:express1", "duplicate"), "重复毁船报告被拒绝")
	check(s.ledger.sequence == seq_after, "重复报告不重复结算账本")
	check(seq_after > ledger_before_death, "死亡结算写入真实账本（非抽签）")
	# 5) 重建完成回到泊位后可再次派单：重新登记新原生舰 ID（不重用已毁 ID）。
	var rebuilt := _advance_until(s, func() -> bool:
		return convoy.phase == ConvoyState.Phase.DOCKED and convoy.trip > 0, 5000)
	check(rebuilt < 5000 and convoy.phase == ConvoyState.Phase.DOCKED, "重建计时完成后回到待派单")
	s.ledger.external(convoy.company, 1500, "续跑周转金")
	convoy.planned_destination = dest.well
	convoy.planned_station = dest.first
	s.economy.fleet.dispatch(s, convoy)
	check(convoy.phase == ConvoyState.Phase.OUTBOUND, "重建后重新派单成功（%s）" % convoy.status)
	for i in 5:
		s.advance_time(1.0 / 60.0)
	check(s.world.ship_native_id("convoy:express1") > 0 and s.world.ship_native_id("convoy:express1") != dead_ship_id,
		"重建船取得新原生舰 ID，不重用已毁 ID")
	check(not s.world.ship_info_for("convoy:express1").is_empty(), "重建后的商船重新登记进原生世界")
	check(s.world.person_info("xiaohu").kind == "well_entity" and s.world.ship_info_for("convoy:express1").pilot > 0
		and s.world.ship_info_for("convoy:express1").pilot != s.world.person_native_id("xiaohu"), "重建船另配驾驶员，救生舱保留原位")


func _test_load_mid_transit() -> void:
	var s := UniverseState.create_new()
	var convoy := _prepare(s)
	var pair: Array = []
	for raw: Variant in s.get_well(&"qiming_hub").connected_wells:
		var w := StringName(String(raw))
		var sts := _pick_dockable_stations(s, w, convoy.company)
		if not sts.is_empty():
			pair = [w, sts[0]]
			break
	if pair.is_empty():
		return
	var dest_well: StringName = pair[0]
	var dest_station: StringName = pair[1]
	_configure_markets(s, &"qiming_station", dest_station, convoy)
	convoy.planned_destination = dest_well
	convoy.planned_station = dest_station
	s.economy.fleet.dispatch(s, convoy)
	var frames := _advance_until(s, func() -> bool:
		return String(s.world.ship_info_for("convoy:express1").get("location", "")) == "transit", 6000)
	check(frames < 6000, "商船进入跃迁航道")
	var before_attack := s.ledger.sequence
	check(not s.world.report_ship_destroyed(s, "convoy:express1") and s.ledger.sequence == before_attack
		and convoy.phase == ConvoyState.Phase.JUMPING and s.world.manages_convoy(convoy.id),
		"航道中拒绝击毁且不结算损失、不移除商船")
	var q_before := _transit_query(s, "xiaohu")
	check(bool(q_before.get("ok", false)) and q_before.get("location_kind", "") == "transit", "存档前船长在航道中")
	var saved := RpgSaveStore.snapshot(s)
	check(bool(saved.ok), "航道中主线存档成功")
	var loaded := RpgSaveStore.from_snapshot(saved.data)
	check(bool(loaded.ok), "航道中读档成功")
	if not bool(loaded.ok):
		return
	var s2: UniverseState = loaded.state
	var convoy2: ConvoyState = s2.economy.fleet.ships.get(&"express1") as ConvoyState
	check(s2.world.convoy_authority_enabled(), "读档后保持商船世界权威模式")
	check(s2.world.ship_native_id("convoy:express1") == s.world.ship_native_id("convoy:express1")
		and s2.world.pilot_native_id("xiaohu") == s.world.pilot_native_id("xiaohu"), "读档后商船与船长原生 ID 保持不变")
	var q2 := _transit_query(s2, "xiaohu")
	check(bool(q2.get("ok", false)) and q2.get("location_kind", "") == "transit"
		and q2.get("from_well", &"") == q_before.get("from_well", &"") and q2.get("to_well", &"") == q_before.get("to_well", &""),
		"读档后立即查询：船长仍在原航道（%s）" % String(q2.get("location_text", "")))
	check(String(s2.world.ship_info_for("convoy:express1").get("location", "")) == "transit"
		and int(s2.world.ship_info_for("convoy:express1").get("arrive_tick", 0)) == int(s.world.ship_info_for("convoy:express1").get("arrive_tick", -1)),
		"读档后原生舰仍在同一航道与同一抵达步")
	# 两世界同帧推进直到靠泊：阶段、位置、结算与原生快照逐步一致。
	var frames2 := 0
	while frames2 < 6000:
		s.advance_time(1.0 / 60.0)
		s2.advance_time(1.0 / 60.0)
		frames2 += 1
		if convoy.phase == ConvoyState.Phase.DOCKED and convoy2.phase == ConvoyState.Phase.DOCKED and frames2 > 5:
			break
	check(convoy2.phase == ConvoyState.Phase.DOCKED and convoy2.well == dest_well and convoy2.station == dest_station,
		"读档后原航次继续真实靠泊在目的站")
	check(convoy2.trip == convoy.trip and convoy2.history.size() == convoy.history.size()
		and String(convoy2.history.front().to_station) == String(convoy.history.front().to_station), "读档后续跑结算记录与原世界一致")
	check(s2.world.snapshot() == s.world.snapshot(), "读档续跑后原生世界快照逐步一致（含商船/人物/星门）")
	var q_after2 := _transit_query(s2, "xiaohu")
	check(bool(q_after2.get("ok", false)) and q_after2.get("location_kind", "") == "berth"
		and q_after2.get("station", &"") == dest_station, "读档续跑后船长随船到达目的站")
	convoy2.captain = ""
	s2.people.xiaohu.vessel = ""
	s2.advance_time(1.0 / 60.0)
	var former: Dictionary = s2.world.person_info("xiaohu")
	check(former.kind == "station" and former.station == s2.world._station_int(dest_well, dest_station),
		"读档后船长离职，在当前外站下船")
	var replacement: int = s2.world.pilot_native_id("convoy:express1")
	check(replacement > 0 and replacement != s2.world.person_native_id("xiaohu")
		and s2.world.can_dispatch_convoy(s2, convoy2), "离职后补上专用驾驶员，商船可继续派单")
	s2.people.xiaohu.vessel = "express1"
	s2.advance_time(1.0 / 60.0)
	check(s2.world.person_info("xiaohu").ship == s2.world.ship_native_id("convoy:express1")
		and s2.world.ship_info_for("convoy:express1").pilot == replacement, "重新挂靠为乘员不占用驾驶席")
	convoy2.captain = "xiaohu"
	s2.advance_time(1.0 / 60.0)
	check(s2.world.ship_info_for("convoy:express1").pilot == s2.world.person_native_id("xiaohu")
		and s2.world.native_simulation().person_info(replacement).station == former.station, "同船晋升时替班员留在当前站")
	convoy2.captain = ""
	s2.advance_time(1.0 / 60.0)
	check(s2.world.ship_info_for("convoy:express1").pilot == replacement
		and s2.world.person_info("xiaohu").ship == s2.world.ship_native_id("convoy:express1"), "同船卸任后保留乘员身份并复用替班员")


func _test_pending_crew() -> void:
	var s := UniverseState.create_new()
	var c := _prepare(s)
	var dest := _pick_transfer_dest(s, c.well, c.company)
	_configure_markets(s, c.station, dest.first, c)
	c.planned_destination = dest.well
	c.planned_station = dest.first
	s.economy.fleet.dispatch(s, c)
	check(_advance_until(s, func() -> bool: return c.phase == ConvoyState.Phase.JUMPING, 6000) < 6000, "换岗前进入航道")
	var pilot: int = s.world.person_native_id("xiaohu")
	c.captain = ""
	s.people.xiaohu.vessel = ""
	s.advance_time(1.0)
	check(s.world.ship_info_for("convoy:express1").pilot == pilot and s.world.person_info("xiaohu").station == 0,
		"航道中离职不撤走驾驶员")
	_advance_until(s, func() -> bool: return c.phase == ConvoyState.Phase.DOCKED, 6000)
	s.advance_time(1.0 / 60.0)
	check(s.world.person_info("xiaohu").station == s.world._station_for(dest.first)
		and s.world.person_info("xiaohu").kind == "station" and s.world.can_dispatch_convoy(s, c), "原航次到站后完成离职和交班")
	var passenger := "administration_qiming_civil"
	s.people[passenger].vessel = "express1"
	s.advance_time(1.0 / 60.0)
	check(s.world.person_info(passenger).station == s.world._station_for(&"qiming_station"), "异站挂靠不传送")
	_configure_markets(s, dest.first, &"qiming_station", c)
	c.planned_destination = &"qiming_hub"
	c.planned_station = &"qiming_station"
	s.economy.fleet.dispatch(s, c)
	_advance_until(s, func() -> bool: return c.phase == ConvoyState.Phase.DOCKED, 6000)
	s.advance_time(1.0 / 60.0)
	check(s.world.person_info(passenger).ship == s.world.ship_native_id("convoy:express1"), "回到同一泊位后完成待处理的挂靠")


func _test_migrating_passenger() -> void:
	var s := UniverseState.create_new()
	var c := _prepare(s)
	var passenger := "administration_qiming_civil"
	s.people[passenger].vessel = "express1"
	var dest := _pick_transfer_dest(s, c.well, c.company)
	_configure_markets(s, c.station, dest.first, c)
	c.planned_destination = dest.well
	c.planned_station = dest.first
	s.economy.fleet.dispatch(s, c)
	check(s.world.setup(s, true) and not s.world.manages_convoy(c.id), "迁移保留原航段")
	for i in int(2 * ConvoyState.LEG + ConvoyState.JUMP_SECONDS): s.advance_time(1.0)
	var ship: Dictionary = s.world.ship_info_for("convoy:express1")
	check(not ship.is_empty() and ship.pilot == s.world.person_native_id("xiaohu")
		and s.world.person_info(passenger).ship == ship.id, "旧船首次靠泊，船长和挂靠乘员均进入原生名册")


func _test_defense_mapping_and_orders() -> void:
	var s := UniverseState.create_new()
	var d: Variant = s.defense
	var ship_key := "defense:qiming_guard_a"
	var native_a: int = s.world.ship_native_id(ship_key)
	check(native_a > 0, "防务舰 qiming_guard_a 使用稳定键 defense:qiming_guard_a 映射原生舰 ID")
	var info_a: Dictionary = s.world.ship_info_for(ship_key)
	check(String(info_a.get("location", "")) == "berth"
		and int(info_a.get("station", 0)) == int(s.world._station_ids.get("qiming_hub|qiming_station", 0)),
		"防务舰初始镜像在属港泊位（启明站）")
	# 军令状态变化 → 世界运行时同步原生动作：驻站舰转为井内太空（出港）。
	d.set_ship_state(s, &"qiming_guard_a", &"space", {"well": &"qiming_hub", "station": &""})
	for i in 20:
		s.advance_time(1.0 / 60.0)
	var flying: Dictionary = s.world.ship_info_for(ship_key)
	check(String(flying.get("location", "")) == "flying" and int(flying.get("well", 0)) == s.world.well_native_id(&"qiming_hub"),
		"军令改为 space 后原生舰真实出港进入井内飞行")
	# 返回泊位：state=station + 同井站点 → 原生靠泊回港。
	d.set_ship_state(s, &"qiming_guard_a", &"station", {"well": &"qiming_hub", "station": &"qiming_station"})
	var frames := _advance_until(s, func() -> bool:
		return String(s.world.ship_info_for(ship_key).get("location", "")) == "berth", 600)
	check(frames < 600 and int(s.world.ship_info_for(ship_key).get("station", 0)) == int(s.world._station_ids.get("qiming_hub|qiming_station", 0)),
		"军令回到 station 后原生舰重新靠泊在启明站")
	# 海盗船：动态入档后自动分配稳定原生 ID 并镜像。
	var pirate: Dictionary = d.register_pirate(s, &"recruit", &"shattered_rim")
	check(bool(pirate.get("ok", false)), "夹具：招募海盗团成功")
	var pirate_org := StringName(String(pirate.get("org_id", &"")))
	var pirate_ship := ""
	for sid: Variant in d.ships:
		if StringName(d.ships[sid].org) == pirate_org:
			pirate_ship = String(sid)
			break
	check(not pirate_ship.is_empty(), "海盗团登记独立舰船 ID")
	for i in 5:
		s.advance_time(1.0 / 60.0)
	var pirate_key := "defense:%s" % pirate_ship
	var pirate_native: int = s.world.ship_native_id(pirate_key)
	check(pirate_native > 0 and not s.world.ship_info_for(pirate_key).is_empty(), "海盗舰自动镜像到原生世界")
	# 稳定映射随存档往返。
	var saved := RpgSaveStore.snapshot(s)
	check(bool(saved.ok), "含防务/海盗镜像的存档成功")
	var loaded := RpgSaveStore.from_snapshot(saved.data)
	check(bool(loaded.ok), "含防务/海盗镜像的读档成功")
	if bool(loaded.ok):
		var s2: UniverseState = loaded.state
		check(s2.world.ship_native_id(ship_key) == native_a and s2.world.ship_native_id(pirate_key) == pirate_native,
			"读档后防务舰与海盗舰原生 ID 保持稳定")
		check(String(s2.world.ship_info_for(ship_key).get("location", "")) == "berth"
			and not s2.world.ship_info_for(pirate_key).is_empty(), "读档后镜像位置与海盗舰一并恢复")
		check(s2.defense.snapshot() == s.defense.snapshot(), "防务军令状态随读档保持")


func _test_person_initial_positions() -> void:
	var s := UniverseState.create_new()
	var qiming_leader := String(s.governance.governments[&"qiming_civil"].leader)
	var iron_leader := String(s.governance.governments[&"iron_civil"].leader)
	check(qiming_leader == "administration_qiming_civil" and iron_leader == "administration_iron_civil", "夹具：两政府首脑人物 ID")
	var qq := PersonWhereabouts.query(s, qiming_leader)
	check(bool(qq.get("ok", false)) and qq.get("location_kind", "") == "station" and qq.get("station", &"") == &"qiming_station",
		"启明首脑开局在启明站")
	var qi := PersonWhereabouts.query(s, iron_leader)
	check(bool(qi.get("ok", false)) and qi.get("location_kind", "") == "station"
		and qi.get("station", &"") == &"red_iron_station" and qi.get("well", &"") == &"red_iron_belt",
		"赤铁首脑闻铸开局在自己的首府站（非启明港）：%s" % String(qi.get("location_text", "")))
	# 没有作者在场记录、也无船位的人员保持未定位（不以任职辖区推断）。
	var unplaced := "office_applicant_0"
	check(s.world.pilot_native_id(unplaced) == 0, "尚无在场记录的人物不登记原生位置")
	var qu := PersonWhereabouts.query(s, unplaced)
	check(not bool(qu.get("ok", false)) and String(qu.get("location_kind", "")) == "", "未落位人物查询返回暂无权威实时定位")
	# 现场互动人物在启明站；小胡作为 express1 船长随船（启明站泊位，需先建立联系）。
	PersonDirectory.discover(s, "xiaohu")
	var qx := PersonWhereabouts.query(s, "xiaohu")
	check(bool(qx.get("ok", false)) and qx.get("station", &"") == &"qiming_station" and qx.get("convoy", &"") == &"express1",
		"小胡开局随 express1 在启明站泊位")
	# 查询不推进世界、不唤醒井。
	var tick_before := s.absolute_tick()
	var native_now := int(s.world.native_simulation().now())
	var layer_before := int(s.world.native_simulation().well_info(s.world.well_native_id(&"qiming_hub")).get("layer", -1))
	PersonWhereabouts.query(s, iron_leader)
	PersonWhereabouts.query(s, qiming_leader)
	check(int(s.world.native_simulation().now()) == native_now and s.absolute_tick() == tick_before
		and int(s.world.native_simulation().well_info(s.world.well_native_id(&"qiming_hub")).get("layer", -1)) == layer_before,
		"联系人位置查询不推进时钟、不改变井层")


func _run() -> void:
	_test_transfer_and_same_well()
	_test_rest_conflict_death()
	_test_load_mid_transit()
	_test_pending_crew()
	_test_migrating_passenger()
	_test_defense_mapping_and_orders()
	_test_person_initial_positions()
	done("world_runtime_lifecycle")
