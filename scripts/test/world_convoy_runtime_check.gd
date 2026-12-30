extends "res://scripts/test/governance_test_kit.gd"

## 原生世界运行时商船单一权威验收：一艘真实商船（express1 / 船长 xiaohu）执行跨井航次：
## 离港 → 星际航道（TRANSIT）→ 抵达目的井 → 靠泊真实目的站 → 结算清舱；人员位置随船回写；
## 旧危险度随机损毁抽签停用；ConvoyTraffic 不再为接管的商船生成场景船体。

const WorldRuntime := preload("res://scripts/rpg/world_runtime.gd")
const PersonWhereabouts := preload("res://scripts/rpg/person_whereabouts.gd")
const IRON := CivilianSupply.ORE


func _cross_well_pair(s: UniverseState, from_well: StringName) -> Array:
	var def := s.get_well(from_well)
	if def == null:
		return []
	for raw: Variant in def.connected_wells:
		var dest := StringName(String(raw))
		var d := s.get_well(dest)
		if d == null:
			continue
		for station: WellStationDef in d.stations:
			if station.dockable and s.market_for(station.station_id) != null and s.civil_ops.permits_berth(s, &"stlg", station.station_id):
				return [dest, station.station_id]
	return []


func _run() -> void:
	var s := UniverseState.create_new()
	check(s.world != null and s.world is WorldRuntime, "UniverseState 注入 RpgWorldRuntime")
	check(s.world.native_available(), "原生扩展库已加载（NativeWorldSimulation 可用）")
	if not s.world.native_available():
		done("world_convoy_runtime")
		return
	s.world.enable_convoy_authority(true)
	var convoy: ConvoyState = s.economy.fleet.ships.get(&"express1") as ConvoyState
	check(convoy != null and convoy.captain == "xiaohu", "夹具：express1 由 xiaohu 任船长")
	PersonDirectory.discover(s, "xiaohu")
	var pair := _cross_well_pair(s, &"qiming_hub")
	check(pair.size() == 2, "夹具：qiming_hub 存在可接驳的连通井与站点")
	if pair.is_empty():
		done("world_convoy_runtime")
		return
	var dest_well: StringName = pair[0]
	var dest_station: StringName = pair[1]
	# 本用例只让一艘真实商船在航；其余商船不参与自动派单，避免同航道对向碰撞把无人井留在 L2（交接战斗宿主由后续接入）。
	var keep_convoy := convoy
	s.economy.fleet.ships.clear()
	s.economy.fleet.ships[keep_convoy.id] = keep_convoy
	convoy.well = &"qiming_hub"
	convoy.station = &"qiming_station"
	convoy.phase = ConvoyState.Phase.DOCKED
	convoy.ready_cycle = 0
	s.docked_station_id = &"qiming_station"
	s.current_well_id = &"qiming_hub"
	# 真实市场价差：起点低价卖矿、目的站高价收矿，确保 FreightRoutes 正常生成真实航次。
	s.governance.tax_enabled = true
	s.ledger.external(convoy.company, 1000, "测试周转金")
	var mine := s.market_for(&"qiming_station")
	var forge := s.market_for(dest_station)
	mine.configure_entry(IRON, 36, 60, 8, 0.6)
	forge.configure_entry(IRON, 36, 0, 32, 2.1)
	# 旧抽签停用：两端井危险度拉满，世界权威航次不得随机损毁。
	s.set_danger(&"qiming_hub", 2)
	s.set_danger(dest_well, 2)
	# 初始镜像：商船在起运泊位，船长随船。
	check(s.world.ship_native_id("convoy:express1") > 0, "商船使用稳定键 convoy:express1 映射到原生舰 ID")
	check(s.world.pilot_native_id("xiaohu") > 0 and s.world.pilot_native_id("convoy:express1") == s.world.pilot_native_id("xiaohu"),
		"船长 xiaohu 与商船驾驶席共用同一原生人物 ID")
	var before_trip := convoy.trip
	convoy.planned_destination = dest_well
	convoy.planned_station = dest_station
	s.economy.fleet.dispatch(s, convoy)
	check(convoy.trip == before_trip + 1 and convoy.phase == ConvoyState.Phase.OUTBOUND,
		"派单成功进入 OUTBOUND")
	check(convoy.destination == dest_well and convoy.destination_station == dest_station,
		"航次目的井/目的站来自真实路线")
	var shipped := convoy.quantity
	var cargo: StringName = convoy.commodity
	check(shipped > 0 and not String(cargo).is_empty(), "真实市场交易产生在途货物（%s ×%d）" % [String(cargo), shipped])
	var before_cargo_forge := forge.stock_of(cargo)
	var ledger_before := s.ledger.sequence
	var destination: int = s.world._station_int(dest_well, dest_station)
	var origin: int = s.world._station_int(convoy.origin, convoy.origin_station)
	for notice in [[before_trip, destination], [convoy.trip, origin]]:
		var event := {"kind": "ship_docked", "ship": s.world.ship_native_id("convoy:express1"),
			"other": notice[0], "station": notice[1]}
		s.world._process_events(s, {"events": [event]}, s.absolute_tick())
		check(convoy.phase == ConvoyState.Phase.OUTBOUND and convoy.quantity == shipped
			and forge.stock_of(cargo) == before_cargo_forge and s.ledger.sequence == ledger_before,
			"旧航次或错误泊位通知不改变货舱、阶段、库存和账本：%s" % [notice])
	var q_before: Dictionary = PersonWhereabouts.query(s, "xiaohu")
	check(bool(q_before.get("ok", false)) and q_before.get("location_kind", "") == "berth"
		and q_before.get("station", &"") == &"qiming_station" and q_before.get("convoy", &"") == &"express1",
		"联系人查询：出港前 xiaohu 真实位置为启明站泊位（%s）" % String(q_before.get("location_text", "")))
	check(s.world.manages_convoy(&"express1"), "世界运行时接管该商船，ConvoyTraffic 不再重复物化")
	# 逐帧权威推进：记录真实阶段（离港/井内飞行/跃迁航道/抵达/靠泊）与联系人位置。
	var saw_undock := false
	var saw_flying := false
	var saw_transit := false
	var saw_jump_written := false
	var transit_person: Dictionary = {}
	var transit_ship: Dictionary = {}
	var frames := 0
	while frames < 9000:
		s.advance_time(1.0 / 60.0)
		frames += 1
		var info: Dictionary = s.world.ship_info_for("convoy:express1")
		var loc := String(info.get("location", ""))
		if loc == "flying":
			saw_flying = true
			saw_undock = true
		elif loc == "transit":
			saw_transit = true
			if transit_person.is_empty():
				transit_person = PersonWhereabouts.query(s, "xiaohu")
				transit_ship = info.duplicate(true)
		if convoy.phase == ConvoyState.Phase.INBOUND and not saw_jump_written and convoy.well == dest_well:
			saw_jump_written = true
		if convoy.phase == ConvoyState.Phase.DOCKED and convoy.trip == before_trip + 1 and frames > 5:
			break
	check(frames < 9000, "跨井航次在限定步数内完成（实际 %d 步，约 %.1f 游戏秒）" % [frames, float(frames) / 60.0])
	check(saw_flying, "原生世界真实提交了井内飞行段")
	check(saw_undock or saw_flying, "商船由世界运行时从泊位出港（无旧计时直达）")
	check(saw_transit and not transit_ship.is_empty(), "跨井航次进入星门航道（location=transit）")
	check(saw_jump_written, "跃迁抵达后 ConvoyState.well 才切到目的井（不提前出现）")
	check(int(transit_ship.get("from_well", 0)) == s.world.well_native_id(&"qiming_hub")
		and int(transit_ship.get("to_well", 0)) == s.world.well_native_id(dest_well),
		"航道记录的起讫井与真实星图连接一致")
	check(int(transit_ship.get("layer", -1)) == 4, "航道中的商船不属于任何井内飞行层（L4）")
	check(bool(transit_person.get("ok", false)) and transit_person.get("location_kind", "") == "transit"
		and transit_person.get("from_well", &"") == &"qiming_hub" and transit_person.get("to_well", &"") == dest_well,
		"联系人查询：跃迁中 xiaohu 显示在航道而非两端井（%s）" % String(transit_person.get("location_text", "")))
	# 靠泊与结算结果：真实泊位、货入目的市场、损耗为零（危险度抽签已停用）。
	check(convoy.phase == ConvoyState.Phase.DOCKED and convoy.well == dest_well and convoy.station == dest_station,
		"商船真实靠泊在目的井目的站（%s / %s）" % [String(convoy.well), String(convoy.station)])
	check(convoy.quantity == 0, "靠泊结算后货舱清空（无重复抵达回调）")
	var after_ship: Dictionary = s.world.ship_info_for("convoy:express1")
	check(String(after_ship.get("location", "")) == "berth"
		and int(after_ship.get("station", 0)) == destination,
		"原生世界记录商船在目的站唯一泊位（世界移动与 ConvoyState 位置一致）")
	var history: Dictionary = convoy.history.front()
	var sold_qty := int(history.get("qty", 0))
	check(forge.stock_of(cargo) > before_cargo_forge and sold_qty == shipped,
		"真实货物进入目的站市场库存并结算售出（%s: 船上 %d / 结算 %d，库存 %d → %d）" % [String(cargo), shipped, sold_qty, before_cargo_forge, forge.stock_of(cargo)])
	check(int(history.trip) == before_trip + 1 and not bool(history.get("loss", true)),
		"危险度两极井中航次无随机损毁、结算记录无损失")
	check(String(history.from_station) == "qiming_station" and String(history.to_station) == String(dest_station),
		"结算历史记录真实起运站与目的站")
	var q_after: Dictionary = PersonWhereabouts.query(s, "xiaohu")
	check(bool(q_after.get("ok", false)) and q_after.get("location_kind", "") == "berth"
		and q_after.get("well", &"") == dest_well and q_after.get("station", &"") == dest_station,
		"联系人查询：靠泊后 xiaohu 随船位于目的站（%s）" % String(q_after.get("location_text", "")))
	# 幂等：重复推进不重复结算或再生成航次。
	var ledger_seq := s.ledger.sequence
	var forge_after := forge.stock_of(cargo)
	for i in 120:
		s.advance_time(1.0 / 60.0)
	check(s.ledger.sequence == ledger_seq and forge.stock_of(cargo) == forge_after and convoy.phase == ConvoyState.Phase.DOCKED,
		"靠泊后继续推进不重复结算/不重复到港")
	done("world_convoy_runtime")
