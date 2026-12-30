extends "res://scripts/test/automated_check_tree.gd"

## 战场宿主 ⇄ 原生世界运行时集成验收（隔离用户目录运行）：
## 1) 无人 L2 井：BattlefieldHost 后台物理推进受管商船与防务海盗，姿态回写原生；海盗真实袭商、唯一击毁上报与贸易损失结算；
## 2) 玩家在 L0 实际开火命中受管商船：真实弹道/伤害事件同步 ConvoyState.hp 与袭商案件；
## 3) L2→L3→L2 交接：物理层宿主推进并回写姿态，L3 原生航迹接管（宿主不推进不重复写），唤醒后同一实体按原生姿态续跑，不复制不重复损失。
## 运行（隔离用户目录）：
##   HOME=<临时隔离目录> AUTOMATED_TEST_MUTE_AUDIO=1 CPP_DRAW_TEST_SCRIPT=res://scripts/test/battlefield_world_bridge_check.gd \
##   /Applications/Godot/Godot.app/Contents/MacOS/Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd

const _Service := preload("res://scripts/ground/rpg_battle_service.gd")
const _Support := preload("res://scripts/test/battlefield_test_support.gd")
const _Scope := preload("res://scripts/entity/battle_scope.gd")
const _IRON := CivilianSupply.ORE

var failures: PackedStringArray = []


func _initialize() -> void:
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _cross_well_pair(s: UniverseState, from_well: StringName, company: StringName) -> Array:
	var def: GravityWellDef = s.get_well(from_well)
	if def == null:
		return []
	for raw: Variant in def.connected_wells:
		var dest := StringName(String(raw))
		var d: GravityWellDef = s.get_well(dest)
		if d == null:
			continue
		for station: WellStationDef in d.stations:
			if station.dockable and s.market_for(station.station_id) != null and s.civil_ops.permits_berth(s, company, station.station_id):
				return [dest, station.station_id]
	return []


func _setup_managed_convoy(s: UniverseState, convoy_id: StringName, from_well: StringName) -> Dictionary:
	var c: ConvoyState = s.economy.fleet.ships.get(convoy_id) as ConvoyState
	if c == null:
		return {}
	var pair := _cross_well_pair(s, from_well, StringName(c.company))
	if pair.size() != 2:
		return {}
	var dest_well: StringName = pair[0]
	var dest_station: StringName = pair[1]
	# 只保留本商船参与自动派单；其余商船不加入本用例。
	var keep := c
	s.economy.fleet.ships.clear()
	s.economy.fleet.ships[convoy_id] = keep
	var source_station: StringName = c.station
	if source_station.is_empty() or s.station_well(source_station) != from_well:
		var def: GravityWellDef = s.get_well(from_well)
		source_station = def.primary_station_id if def != null else &""
	c.well = from_well
	c.station = source_station
	c.phase = ConvoyState.Phase.DOCKED
	c.ready_cycle = 0
	c.targeted = false
	c.attacked = false
	c.hp = ConvoyState.HP
	c.quantity = 0
	c.location = Vector2.INF
	c.velocity = Vector2.ZERO
	c.physical = false
	s.ledger.external(c.company, 2000, "测试周转金")
	s.governance.tax_enabled = true
	var mine: StationMarketState = s.market_for(source_station)
	var forge: StationMarketState = s.market_for(dest_station)
	if mine == null or forge == null:
		return {}
	mine.configure_entry(_IRON, 36, 60, 8, 0.6)
	forge.configure_entry(_IRON, 36, 0, 32, 2.1)
	c.planned_destination = dest_well
	c.planned_station = dest_station
	s.economy.fleet.dispatch(s, c)
	return {"convoy": c, "dest_well": dest_well, "dest_station": dest_station, "source_station": source_station}


func _run() -> void:
	SimRng.lock_to(4711)
	await _check_l2_pirate_attacks_convoy()
	await _check_player_live_fire_on_managed_convoy()
	await _check_l2_l3_l2_handoff_no_duplicate()
	await _check_l3_contact_wake_and_auto_downgrade()
	await _check_truce_blocks_l3_contact_wake()
	await _check_criminal_pact_blocks_l3_contact_wake()
	SimRng.unlock()
	if failures.is_empty():
		print("battlefield_world_bridge_check: OK")
		finish_check(0)
	else:
		print("battlefield_world_bridge_check: FAIL (%d)" % failures.size())
		finish_check(1)


func _check_l2_pirate_attacks_convoy() -> void:
	var s := UniverseState.create_new()
	s.world.enable_convoy_authority(true)
	var defense: RpgDefense = s.defense
	var well := &"shattered_rim"
	var setup := _setup_managed_convoy(s, &"rim", well)
	_Assert_keep(not setup.is_empty(), "L2 袭商夹具：商船派单失败")
	if setup.is_empty():
		return
	var c: ConvoyState = setup["convoy"]
	# 受管商船在测试中已是一艘受损船（60 HP），用于验证真实命中→击毁唯一上报与贸易损失；其余流程与正常商船一致。
	c.hp = 60
	var crew: Dictionary = defense.register_pirate(s, &"recruit", well)
	_Assert_keep(bool(crew.get("ok", false)), "L2 袭商夹具：海盗团建档失败")
	var pirate_org := StringName(crew.get("org_id", &""))
	# 同团 3 艘海盗艇在井内环位待命（建档默认 1 艘，补 2 艘增援），确保 L2 交火强度可复跑。
	for extra in [&"pirate_extra_1", &"pirate_extra_2"]:
		defense.register_ship(s, extra, {"org": pirate_org, "name": "海盗增援艇", "class": &"fighter",
			"armed": true, "hp": 600, "max_hp": 600, "well": well, "station": &"", "state": &"station"})
	for sid in defense.org_ships(pirate_org):
		defense.set_ship_state(s, sid, &"station", {"hp": 600, "max_hp": 600})
	var service: RpgBattleService = _Service.of(s)
	service.externally_driven = true
	var sim: Variant = s.world.native_simulation()
	_Assert_keep(sim != null and s.world.native_available(), "原生世界运行时不可用")
	if sim == null:
		return
	var wid: int = s.world.well_native_id(well)
	var loss_before: int = s.equity.companies[c.company].stats.loss
	var saw_host := false
	var saw_convoy_ship := false
	var saw_pirate_ships := 0
	var layer_when_convoy := -1
	var ticks := 0
	var hit_seen := 0
	var host: BattlefieldHost = null
	for i in 1800:
		s.advance_time(1.0 / 60.0)
		ticks = i + 1
		host = service.get_host(well)
		if host != null:
			saw_host = true
			layer_when_convoy = host.layer
			var convoy_ship: Ship = null
			var pirates_in_host := 0
			for item in host.ships():
				if not is_instance_valid(item):
					continue
				var ship := item as Ship
				if ship == null or ship.is_dead:
					continue
				var key := _Scope.entity_id_of(ship)
				if key == &"rim":
					convoy_ship = ship
				elif defense.ships.has(key) and StringName(defense.ship(key).get("org", &"")) == pirate_org:
					pirates_in_host += 1
					# 无人井：物理实体确实由后台宿主推进，姿态与原生一致。
					var info: Dictionary = s.world.ship_info_for("defense:%s" % String(key))
					if not info.is_empty():
						_Assert_keep((ship.position - Vector2(float(info.get("x", 0.0)), float(info.get("y", 0.0)))).length() < 2.0,
							"L2 海盗姿态未写回原生：%s vs %s" % [str(ship.position), str(info)])
			if convoy_ship != null and is_instance_valid(convoy_ship):
				saw_convoy_ship = true
				_Assert_keep(convoy_ship.get_parent() == host.entities_root, "L2 商船应为宿主内真实物理舰")
				var cinfo: Dictionary = s.world.ship_info_for("convoy:rim")
				if not cinfo.is_empty() and String(cinfo.get("location", "")) == "flying":
					_Assert_keep((convoy_ship.position - Vector2(float(cinfo.get("x", 0.0)), float(cinfo.get("y", 0.0)))).length() < 2.0,
						"L2 商船姿态未写回原生：%s vs %s" % [str(convoy_ship.position), str(cinfo)])
			saw_pirate_ships = maxi(saw_pirate_ships, pirates_in_host)
			hit_seen = host.damage_event_count()
		if c.phase == ConvoyState.Phase.REBUILD and c.hp == 0:
			break
	_Assert_keep(saw_host and host != null, "无人 L2 井未创建后台宿主")
	_Assert_keep(saw_convoy_ship, "无人 L2 井未生成真实商船物理舰（可能被装饰舰或 L3 航迹替代）")
	_Assert_keep(saw_pirate_ships >= 1, "无人 L2 井未生成真实海盗物理舰")
	_Assert_keep(host != null and host.layer == 2 and host.observed == false and host.presentation_muted, "无人 L2 宿主层/静音状态错误：%s" % (host.layer_name() if host != null else "null"))
	_Assert_keep(hit_seen > 0, "无人 L2 海盗未产生真实命中事件")
	print("battlefield_world_bridge_check: L2 pirate attack ticks=%d hits=%d pirate_ships=%d convoy_phase=%d hp=%d defense_cases=%d all_cases=%d adapter_events=%s" % [
		ticks, hit_seen, saw_pirate_ships, c.phase, c.hp, defense.attack_cases_for().size(),
		defense.attack_cases_for().size(), str(host.defense_bridge.total_events) if host != null and host.defense_bridge != null and host.defense_bridge.get("total_events") != null else "n/a"])
	_Assert_keep(c.phase == ConvoyState.Phase.REBUILD and c.hp == 0, "商船未被真实击毁：phase=%d hp=%d" % [c.phase, c.hp])
	_Assert_keep(c.history.size() >= 1 and bool(c.history[0].get("loss", false)), "被毁商船未产生贸易损失结算记录")
	var loss_after: int = s.equity.companies[c.company].stats.loss
	_Assert_keep(loss_after == loss_before + 1, "公司贸易损失计数应唯一 +1：%d -> %d" % [loss_before, loss_after])
	var info_after: Dictionary = s.world.ship_info_for("convoy:rim")
	_Assert_keep(info_after.is_empty(), "被毁商船原生镜像仍存在：%s" % str(info_after))
	var bridge: Variant = service.world_bridge()
	var all_cases: Array = defense.attack_cases_for()
	var case_summary := []
	for row in all_cases:
		case_summary.append("%s->%s(%s)" % [str(row.get("attacker", &"")), str(row.get("target", &"")), str(row.get("tier", &""))])
	if not all_cases.is_empty():
		print("battlefield_world_bridge_check: L2 cases=%s pirate_org=%s" % [str(case_summary), str(pirate_org)])
	_Assert_keep(all_cases.size() >= 1, "无人 L2 海盗袭商未进入 RpgDefense 案件链")
	var pirate_case: Dictionary = {}
	for row in all_cases:
		if StringName(row.get("attacker", &"")) == pirate_org and StringName(row.get("target", &"")) == &"rim":
			pirate_case = row
			break
	_Assert_keep(not pirate_case.is_empty(), "无人 L2 海盗团 %s 的真实袭商未建立案件：%s" % [str(pirate_org), str(case_summary)])
	if not pirate_case.is_empty():
		_Assert_keep(StringName(pirate_case.get("tier", &"")) == &"destroyed", "海盗击毁商船案件阶段应为 destroyed：%s" % str(pirate_case.get("tier", &"")))
		_Assert_keep(StringName(pirate_case.get("victim_org", &"")) == c.company, "案件船东应为商船公司 %s" % str(c.company))
	_Assert_keep(bridge != null and int(bridge.stats.convoy_deaths) == 1, "世界桥死亡上报应恰好 1 次：%s" % (str(bridge.stats.convoy_deaths) if bridge != null else "null"))
	_Assert_keep(host != null and _find_host_ship(host, &"rim") == null, "被毁商船物理实体仍留在宿主")
	# 继续推进 40 步：重建计时未结束前不得重复结算损失/重复上报。
	var history_size := c.history.size()
	var cases_before := defense.attack_cases_for().size()
	for i in 40:
		s.advance_time(1.0 / 60.0)
	_Assert_keep(c.history.size() == history_size and s.equity.companies[c.company].stats.loss == loss_after,
		"被毁商船出现重复损失结算：history %d -> %d loss %d -> %d" % [history_size, c.history.size(), loss_after, s.equity.companies[c.company].stats.loss])
	_Assert_keep(int(bridge.stats.convoy_deaths) == 1, "被毁商船死亡被重复上报：%d" % int(bridge.stats.convoy_deaths))
	_Assert_keep(defense.attack_cases_for().size() == cases_before, "袭商案件被重复新开")
	_Assert_keep(service.host_count() >= 1 and service.host_count() <= 2, "后台宿主数量异常：%d" % service.host_count())
	service.clear()


func _check_player_live_fire_on_managed_convoy() -> void:
	var s := UniverseState.create_new()
	s.world.enable_convoy_authority(true)
	var setup := _setup_managed_convoy(s, &"express1", &"qiming_hub")
	_Assert_keep(not setup.is_empty(), "玩家实弹夹具：qiming_hub 商船派单失败")
	if setup.is_empty():
		return
	var c: ConvoyState = setup["convoy"]
	RpgSession.state = s
	RpgSession.set_process(false)
	RpgSession.enter_gravity_well(&"qiming_hub", &"undock")
	for i in 10:
		await process_frame
	var ground := current_scene as GravityWellGround
	_Assert_keep(ground != null and ground._battle_host != null, "玩家实弹夹具：未进入 GravityWellGround")
	if ground == null or ground._battle_host == null:
		return
	var host: BattlefieldHost = ground._battle_host
	var service: RpgBattleService = ground._battle_service
	service.externally_driven = true
	# 停用站炮干扰：本用例只验证玩家真实弹道命中受管商船。
	for child in ground._station.get_children():
		if child is StationTurret:
			(child as StationTurret).wreck()
	# 推进世界直到受管商船离港并实体化到前景宿主。
	var convoy_ship: Ship = null
	for i in 300:
		s.advance_time(1.0 / 60.0)
		convoy_ship = _find_host_ship(host, &"express1")
		if convoy_ship != null and is_instance_valid(convoy_ship) and not convoy_ship.is_dead:
			break
	_Assert_keep(convoy_ship != null and is_instance_valid(convoy_ship), "受管商船未在 L0 前景宿主实体化为真实舰船")
	if convoy_ship == null:
		return
	_Assert_keep(_Scope.entity_id_of(convoy_ship) == &"express1" and StringName(convoy_ship.get_meta(&"battle_role", &"")) == &"convoy", "商船实体键/角色错误")
	# 玩家选择劫掠目标（队伍切到 2），把玩家舰放到商船侧后方并覆盖船舵方向，用真实武器槽 0 开火。
	c.targeted = true
	# 停用商船驾驶，固定相对位置排除移动误差（仍由真实弹体飞行与碰撞结算）。
	convoy_ship.set_command_source(null)
	convoy_ship.velocity = Vector2.ZERO
	var player := ground._player
	_Assert_keep(player != null and is_instance_valid(player), "玩家舰缺失")
	if player == null:
		return
	player.weapons_armed = true
	# 保护贸易：通过辖区真实状态开启（正常运行时由政策簿批次生效），验证袭商案件首刻快照与政府独立扣分。
	var region: RegionalState = s.governance.region(&"qiming_hub")
	_Assert_keep(region != null, "qiming_hub 辖区缺失")
	if region != null:
		region.protect_trade = true
	_Assert_keep(s.trade_policy.protects(&"qiming_hub"), "保护贸易未生效")
	# 停火硬禁令：先在玩家与船属公司之间签停战，在途实弹命中受击闸门拦截，ConvoyState 零伤害零事件。
	var hp_truce := c.hp
	var seq_truce := host.last_event_seq()
	var truce_id: int = s.defense.set_truce(s, &"player", c.company, &"qiming_hub", -1, 5, "fixture")
	_Assert_keep(truce_id > 0, "停火规则写入失败")
	for i in 46:
		convoy_ship.position = Vector2(500.0, 0.0)
		convoy_ship.velocity = Vector2.ZERO
		player.position = Vector2(160.0, 0.0)
		player.velocity = Vector2.ZERO
		var dir0 := (convoy_ship.position - player.position).normalized()
		player.rotation_node.rotation = dir0.angle()
		if i == 0:
			var cmd0 := _Support.make_command(dir0)
			cmd0.fire_slots[0] = true
			player._try_fire(cmd0, 1.0 / 60.0)
		s.advance_time(1.0 / 60.0)
	_Assert_keep(host.last_event_seq() == seq_truce and c.hp == hp_truce, "停火期间在途玩家实弹仍伤害受管商船：hp %d -> %d events %d -> %d" % [hp_truce, c.hp, seq_truce, host.last_event_seq()])
	_Assert_keep(host.defense_bridge != null and int(host.defense_bridge.get("ignored_events")) >= 0, "统一防务适配器缺失")
	s.defense.remove_relation(s, truce_id)
	var hp_before := c.hp
	var seq_before := host.last_event_seq()
	var hit_event: Dictionary = {}
	for i in 120:
		if not is_instance_valid(convoy_ship) or convoy_ship.is_dead:
			break
		convoy_ship.position = Vector2(500.0, 0.0)
		convoy_ship.velocity = Vector2.ZERO
		convoy_ship.set_physics_process(false)
		player.position = Vector2(160.0, 0.0)
		player.velocity = Vector2.ZERO
		var dir := (convoy_ship.position - player.position).normalized()
		player.rotation_node.rotation = dir.angle()
		player._toward_aim(1.0 / 60.0)
		player.rotation_node.rotation = dir.angle()
		var cmd := _Support.make_command(dir)
		cmd.fire_slots[0] = true
		player._try_fire(cmd, 1.0 / 60.0)
		s.advance_time(1.0 / 60.0)
		for ev in host.get_damage_events(seq_before):
			if StringName(ev.get("attacker_key", &"")) == &"player" and StringName(ev.get("target_key", &"")) == &"express1":
				hit_event = ev
				break
		if not hit_event.is_empty():
			break
	_Assert_keep(not hit_event.is_empty(), "玩家真实武器未命中受管商船：hp %d -> %d events +%d" % [hp_before, c.hp, host.last_event_seq() - seq_before])
	if not hit_event.is_empty():
		_Assert_keep(StringName(hit_event["source_kind"]) == &"projectile" and String(hit_event["confidence"]) == "exact", "玩家命中来源/置信度错误：%s/%s" % [str(hit_event["source_kind"]), str(hit_event["confidence"])])
		_Assert_keep(int(hit_event["hull_damage"]) > 0 and c.hp == int(hit_event["hp_after"]), "真实命中后 ConvoyState.hp 未同步：c.hp=%d event_hp_after=%s" % [c.hp, str(hit_event.get("hp_after"))])
		_Assert_keep(c.attacked, "真实命中后 ConvoyState.attacked 未置位")
		var cases: Array = s.defense.attack_cases_for(&"player", "active")
		_Assert_keep(cases.size() == 1, "玩家实弹袭商未生成唯一案件：%d" % cases.size())
		if cases.size() == 1:
			_Assert_keep(StringName(cases[0]["victim_org"]) == c.company and StringName(cases[0]["target"]) == &"express1", "案件船东/目标不匹配")
			_Assert_keep(bool(cases[0].get("snapshot", {}).get("policy_on", false)), "保护贸易开启时袭商案件首刻快照未记录 policy_on")
		_Assert_keep(s.reputation.rating(c.company, &"player") < 0, "真实命中未扣船属组织对玩家关系")
		_Assert_keep(s.reputation.rating(&"qiming_civil", &"player") < 0, "保护贸易生效时政府未独立扣玩家关系：%d" % s.reputation.rating(&"qiming_civil", &"player"))
		# 原生侧仍只存在一艘受管商船，且没有装饰船重复。
		var convoy_ships := 0
		for item in host.ships():
			if is_instance_valid(item) and _Scope.entity_id_of(item) == &"express1":
				convoy_ships += 1
		_Assert_keep(convoy_ships == 1, "宿主内受管商船实体数量应为 1，实际 %d" % convoy_ships)
		_Assert_keep(not s.world.ship_info_for("convoy:express1").is_empty(), "受管商船原生镜像丢失")
		print("battlefield_world_bridge_check: player live fire hit_event seq=%d hull=%d convoy_hp=%d rating=%d cases=1" % [
			int(hit_event["seq"]), int(hit_event["hull_damage"]), c.hp, s.reputation.rating(c.company, &"player")])
	# 场景退出清理：本会话隔离，不泄漏到后续用例。
	RpgSession.enter_gravity_well(&"shattered_rim", &"jump_gate")
	for i in 6:
		await process_frame
	service.clear()
	RpgSession.reset()


func _find_host_ship(host: BattlefieldHost, key: StringName) -> Ship:
	if host == null:
		return null
	for item in host.ships():
		if is_instance_valid(item):
			var ship := item as Ship
			if ship != null and not ship.is_dead and _Scope.entity_id_of(ship) == key:
				return ship
	return null


func _check_l2_l3_l2_handoff_no_duplicate() -> void:
	# 纯层交接夹具：这里用外部 set_well_danger 精确控制 L2↔L3 时点以验证同一实体复用/休眠/唤醒；
	# 真实关系 + 原生 L3 接触预测唤醒、自动降档与停战/互保见下方三个新用例（不注入危险）。
	var s := UniverseState.create_new()
	s.world.enable_convoy_authority(true)
	var defense: RpgDefense = s.defense
	var ship_id := &"qiming_guard_a"
	_Assert_keep(defense.ships.has(ship_id), "防务默认舰 qiming_guard_a 缺失")
	if not defense.ships.has(ship_id):
		return
	var well := &"qiming_hub"
	defense.set_ship_state(s, ship_id, &"space", {"well": well, "hp": 500, "max_hp": 500})
	var service: RpgBattleService = _Service.of(s)
	service.externally_driven = true
	var sim: Variant = s.world.native_simulation()
	_Assert_keep(sim != null and s.world.native_available(), "原生世界运行时不可用")
	if sim == null:
		return
	var wid: int = s.world.well_native_id(well)
	var token: int = s.world.writer_token()
	sim.set_well_danger(token, wid, true)
	var host: BattlefieldHost = null
	var ship: Ship = null
	var native_id: int = 0
	var ship_instance_id := 0
	for i in 200:
		s.advance_time(1.0 / 60.0)
		host = service.get_host(well)
		if host != null:
			ship = _find_host_ship(host, ship_id)
			if ship != null:
				native_id = s.world.ship_native_id("defense:qiming_guard_a")
				ship_instance_id = ship.get_instance_id()
				break
	_Assert_keep(host != null and ship != null, "L2 物理阶段未在后台宿主生成防务舰实体")
	if host == null or ship == null:
		return
	_Assert_keep(host.layer == 2 and not host.observed and host.presentation_muted and not host.is_inline_world(), "L2 物理宿主状态错误：%s" % host.layer_name())
	_Assert_keep(native_id > 0, "防务舰无原生舰 ID")
	var bridge: Variant = service.world_bridge()
	var mat_before := int(bridge.stats.materialized_defense)
	var host_count_before := service.host_count()
	var ships_before := host.ship_count()
	# L2 物理推进若干步：宿主推进并写回姿态。
	var tick_before := host.world_tick
	for i in 20:
		s.advance_time(1.0 / 60.0)
	_Assert_keep(host.world_tick > tick_before, "L2 物理宿主未推进：%d -> %d" % [tick_before, host.world_tick])
	_Assert_keep(int(bridge.stats.pose_writes) > 0, "L2 防务舰姿态未写回原生")
	var info_l2: Dictionary = s.world.ship_info_for("defense:qiming_guard_a")
	_Assert_keep(not info_l2.is_empty() and String(info_l2.get("location", "")) == "flying", "L2 防务舰原生位置不是 flying：%s" % str(info_l2))
	if not info_l2.is_empty():
		var native_pos := Vector2(float(info_l2.get("x", 0.0)), float(info_l2.get("y", 0.0)))
		_Assert_keep((ship.position - native_pos).length() < 2.0, "L2 物理姿态与原生不一致：%s vs %s" % [str(ship.position), str(native_pos)])
	# 解除危险：连续安全 600 步后原生与宿主转 L3，原生航迹接管；宿主休眠不再推进/写姿态。
	sim.set_well_danger(token, wid, false)
	var to_l3 := 0
	for i in 900:
		s.advance_time(1.0 / 60.0)
		to_l3 += 1
		if int(sim.well_info(wid).get("layer", -1)) == 3:
			break
	_Assert_keep(int(sim.well_info(wid).get("layer", -1)) == 3 and host.layer == 3, "L2→L3 交接失败：native=%d host=%d" % [int(sim.well_info(wid).get("layer", -1)), host.layer])
	_Assert_keep(to_l3 >= 598 and to_l3 <= 604, "L2→L3 安全步数 %d，期望约 600" % to_l3)
	var host_tick_l3 := host.world_tick
	var pose_writes_l3 := int(bridge.stats.pose_writes)
	var ship_pos_l3 := ship.position
	# L3 内原生按航迹推进：给该舰下 L3 轨迹，推进 60 步。
	var status: int = int(sim.set_trajectory(token, native_id, 150.0, 0.0, -1))
	_Assert_keep(status == 0, "L3 设置原生航迹失败：%s" % str(sim.get_last_error()))
	for i in 60:
		s.advance_time(1.0 / 60.0)
	_Assert_keep(host.layer == 3 and host.world_tick == host_tick_l3, "L3 阶段宿主休眠仍在推进：%d -> %d" % [host_tick_l3, host.world_tick])
	_Assert_keep(int(bridge.stats.pose_writes) == pose_writes_l3, "L3 阶段宿主仍写姿态覆盖原生航迹：%d -> %d" % [pose_writes_l3, int(bridge.stats.pose_writes)])
	var info_l3: Dictionary = s.world.ship_info_for("defense:qiming_guard_a")
	var native_l3_pos := Vector2(float(info_l3.get("x", 0.0)), float(info_l3.get("y", 0.0)))
	_Assert_keep(native_l3_pos.x > ship_pos_l3.x + 100.0, "L3 原生航迹未推进：%s -> %s" % [str(ship_pos_l3), str(native_l3_pos)])
	_Assert_keep(is_instance_valid(ship) and ship.get_instance_id() == ship_instance_id and ship.position.distance_to(ship_pos_l3) < 1.0, "L3 阶段物理实体被错误移动或重建")
	_Assert_keep(service.host_count() == host_count_before and host.ship_count() == ships_before, "L3 阶段宿主/实体数量变化：%d/%d" % [service.host_count(), host.ship_count()])
	# L3→L2 威胁唤醒：原生按当前步求值位置，宿主同一实体重定位到原生位置并恢复物理，不复制、不损失。
	sim.set_well_danger(token, wid, true)
	for i in 4:
		s.advance_time(1.0 / 60.0)
		if int(sim.well_info(wid).get("layer", -1)) == 2 and host.layer == 2:
			break
	_Assert_keep(int(sim.well_info(wid).get("layer", -1)) == 2 and host.layer == 2, "L3→L2 唤醒失败：native=%d host=%d" % [int(sim.well_info(wid).get("layer", -1)), host.layer])
	_Assert_keep(service.get_host(well) == host and host.layer == 2, "L3→L2 后宿主实例被替换")
	_Assert_keep(host.ship_count() == ships_before and service.host_count() == host_count_before, "L3→L2 后实体/宿主被复制：%d/%d" % [host.ship_count(), service.host_count()])
	_Assert_keep(int(bridge.stats.materialized_defense) == mat_before, "L3→L2 唤醒重复物化了防务舰：%d -> %d" % [mat_before, int(bridge.stats.materialized_defense)])
	var info_wake: Dictionary = s.world.ship_info_for("defense:qiming_guard_a")
	var native_wake_pos := Vector2(float(info_wake.get("x", 0.0)), float(info_wake.get("y", 0.0)))
	_Assert_keep((ship.position - native_wake_pos).length() < 8.0, "L3→L2 唤醒后物理实体未对齐原生位置：%s vs %s" % [str(ship.position), str(native_wake_pos)])
	_Assert_keep(is_instance_valid(ship) and ship.get_instance_id() == ship_instance_id, "L3→L2 唤醒后重建了身体实体")
	_Assert_keep(int(bridge.stats.wake_syncs) >= 1 and int(bridge.stats.l3_handoffs) >= 1, "交接统计缺失 wake=%s l3=%s" % [str(bridge.stats.wake_syncs), str(bridge.stats.l3_handoffs)])
	var tick_wake := host.world_tick
	for i in 10:
		s.advance_time(1.0 / 60.0)
	_Assert_keep(host.world_tick > tick_wake, "L3→L2 唤醒后宿主未恢复推进")
	_Assert_keep(defense.ships.has(ship_id) and StringName(defense.ship(ship_id).get("state", &"")) not in [&"lost", &"destroyed"], "L2/L3 交接产生重复损失/错误失能：%s" % str(defense.ship(ship_id).get("state", &"")))
	var info_final: Dictionary = s.world.ship_info_for("defense:qiming_guard_a")
	_Assert_keep(not info_final.is_empty() and (ship.position - Vector2(float(info_final.get("x", 0.0)), float(info_final.get("y", 0.0)))).length() < 3.0,
		"L3→L2 恢复物理后姿态未回写原生：%s vs %s" % [str(ship.position), str(info_final)])
	print("battlefield_world_bridge_check: L2->L3->L2 handoff steps_to_l3=%d pose_writes=%d l3_moved=%.1f hosts=%d ships=%d wake_syncs=%d l3_handoffs=%d materialized=%d" % [
		to_l3, int(bridge.stats.pose_writes), native_l3_pos.x - ship_pos_l3.x, service.host_count(), host.ship_count(),
		int(bridge.stats.wake_syncs), int(bridge.stats.l3_handoffs), int(bridge.stats.materialized_defense)])
	service.clear()


## 清空默认商船及其原生镜像，避免与本用例无关的 L3 航线/碰撞预测产生宿主与统计噪声。
func _isolate_fleet(s: UniverseState) -> void:
	var sim: Variant = s.world.native_simulation()
	var token: int = s.world.writer_token()
	var fleet: Variant = s.economy.fleet
	if fleet == null:
		return
	var ships: Dictionary = fleet.get("ships")
	for raw_id: Variant in ships.keys():
		var sid: int = s.world.ship_native_id("convoy:%s" % String(raw_id))
		if sid > 0 and sim != null:
			sim.destroy_ship(token, sid)
	ships.clear()


func _ship_pos(s: UniverseState, key: String) -> Vector2:
	var info: Dictionary = s.world.ship_info_for(key)
	return Vector2(float(info.get("x", 0.0)), float(info.get("y", 0.0)))


func _check_l3_contact_wake_and_auto_downgrade() -> void:
	var s := UniverseState.create_new()
	s.world.enable_convoy_authority(true)
	_isolate_fleet(s)
	var defense: RpgDefense = s.defense
	defense.pirates.next_review_tick = 1000000
	var well := &"glass_shoal"
	var guard_org := &"shattered_freeport"
	defense.register_ship(s, &"contact_guard", {"org": guard_org, "name": "接触测试武装商船", "class": &"patrol",
		"loadout_id": &"defense_patrol", "armed": true, "hp": 600, "max_hp": 600, "well": well, "station": &"", "state": &"space"})
	var service: RpgBattleService = _Service.of(s)
	service.externally_driven = true
	var sim: Variant = s.world.native_simulation()
	_Assert_keep(sim != null and s.world.native_available(), "L3 接触用例：原生世界运行时不可用")
	if sim == null:
		return
	var wid: int = s.world.well_native_id(well)
	var token: int = s.world.writer_token()
	for i in 2:
		s.advance_time(1.0 / 60.0)
	var guard_id: int = s.world.ship_native_id("defense:contact_guard")
	_Assert_keep(guard_id > 0, "L3 接触用例：武装商船未登记进原生世界")
	if guard_id <= 0:
		return
	# 真实原生 L3 航迹把武装商船移到远点；不注入危险、不改井层、不移动玩家。
	_Assert_keep(sim.set_trajectory_to(token, guard_id, 2500.0, 1200.0, 600.0) == 0, "L3 接触用例：设置武装商船 L3 航迹失败")
	for i in 380:
		s.advance_time(1.0 / 60.0)
	var crew: Dictionary = defense.register_pirate(s, &"recruit", well)
	_Assert_keep(bool(crew.get("ok", false)), "L3 接触用例：海盗团建档失败")
	if not bool(crew.get("ok", false)):
		return
	var pirate_org := StringName(crew.get("org_id", &""))
	for i in 2:
		s.advance_time(1.0 / 60.0)
	_Assert_keep(bool(sim.is_hostile(int(RpgWorldRuntime._org_id(pirate_org)), int(RpgWorldRuntime._org_id(guard_org)))),
		"L3 接触用例：实际劫掠关系未同步为原生敌对组织对")
	var p_pos := _ship_pos(s, "defense:pirate_ship_1")
	var g_pos := _ship_pos(s, "defense:contact_guard")
	_Assert_keep(p_pos.distance_to(g_pos) > 600.0, "L3 接触用例：初始位置应在接触半径外：%.1f" % p_pos.distance_to(g_pos))
	# 敌对双方同井但距离之外：1800 步内不得升 L2，也不得创建宿主。
	for i in 1800:
		s.advance_time(1.0 / 60.0)
	_Assert_keep(int(sim.well_info(wid).get("layer", -1)) == 3, "距离之外不应升档：native layer=%d" % int(sim.well_info(wid).get("layer", -1)))
	_Assert_keep(service.get_host(well) == null, "距离之外不应创建战场宿主")
	_Assert_keep(int(sim.well_info(wid).get("predicted_wake_tick", -1)) == -1, "距离之外不应存在预测接触唤醒")
	_Assert_keep(not bool(sim.well_info(wid).get("dangerous", false)), "距离之外不应出现危险上报")
	var bridge: Variant = service.world_bridge()
	_Assert_keep(bridge != null and int(bridge.stats.background_hosts) == 0, "距离之外不应创建后台宿主")
	# 真实 L3 航迹逼近：应由原生接触预测（reason=5）唤醒 L2。
	var pid: int = s.world.ship_native_id("defense:pirate_ship_1")
	_Assert_keep(pid > 0 and sim.set_trajectory_to(token, pid, g_pos.x, g_pos.y, 800.0) == 0, "L3 接触用例：设置海盗 L3 逼近航迹失败")
	var wake_reason := -1
	var wake_ticks := 0
	for i in 500:
		s.advance_time(1.0 / 60.0)
		wake_ticks = i + 1
		for ch: Variant in s.world.last_report().get("layer_changes", []):
			if ch is Dictionary and int((ch as Dictionary).get("well", 0)) == wid and int((ch as Dictionary).get("to", -1)) == 2:
				wake_reason = int((ch as Dictionary).get("reason", -1))
		if int(sim.well_info(wid).get("layer", -1)) == 2:
			break
	var host: BattlefieldHost = service.get_host(well)
	_Assert_keep(int(sim.well_info(wid).get("layer", -1)) == 2 and host != null, "L3 接触预测未唤醒 L2/未建宿主：layer=%d host=%s" % [int(sim.well_info(wid).get("layer", -1)), str(host)])
	_Assert_keep(wake_reason == 5, "L3→L2 唤醒原因应为接触预测(5)，实际 %d" % wake_reason)
	if host == null:
		return
	_Assert_keep(host.layer == 2 and not host.observed and host.presentation_muted, "接触唤醒后台宿主状态错误")
	_Assert_keep(_find_host_ship(host, &"contact_guard") != null and _find_host_ship(host, &"pirate_ship_1") != null, "接触唤醒未物化真实武装商船与海盗")
	# 真实物理接敌后桥才上报危险；海盗被击毁、接敌结束后自动撤销并在约 600 安全步后回 L3。
	var danger_seen := false
	var contact_end_tick := -1
	var to_l3 := -1
	var total_after_wake := 0
	for i in 900:
		s.advance_time(1.0 / 60.0)
		total_after_wake = i + 1
		if bool(sim.well_info(wid).get("dangerous", false)):
			danger_seen = true
		elif danger_seen and contact_end_tick < 0:
			contact_end_tick = total_after_wake
		if int(sim.well_info(wid).get("layer", -1)) == 3:
			to_l3 = total_after_wake
			break
	_Assert_keep(danger_seen, "接触唤醒后桥未按真实接敌上报危险（危险应来自实际对象/距离/关系）")
	_Assert_keep(int(bridge.stats.danger_engagements) >= 1, "桥 danger_engagements 未记录真实接敌：%s" % str(bridge.stats.danger_engagements))
	_Assert_keep(contact_end_tick > 0, "真实接敌未结束（未观测到危险撤销）")
	_Assert_keep(to_l3 > 0 and int(sim.well_info(wid).get("layer", -1)) == 3 and host.layer == 3, "接敌结束未自动降档 L3：native=%d host=%d" % [int(sim.well_info(wid).get("layer", -1)), host.layer])
	var downgrade_steps := to_l3 - contact_end_tick if to_l3 > 0 and contact_end_tick > 0 else -1
	_Assert_keep(downgrade_steps >= 598 and downgrade_steps <= 604, "接敌结束到 L3 的安全步数应约 600，实际 %d" % downgrade_steps)
	_Assert_keep(int(bridge.stats.danger_clears) >= 1, "桥未记录危险撤销")
	_Assert_keep(not bool(sim.well_info(wid).get("dangerous", true)), "自动降档后原生危险仍为真")
	_Assert_keep(int(sim.well_info(wid).get("predicted_wake_tick", -1)) == -1, "接敌结束后仍存在预测接触唤醒")
	var host_tick_l3 := host.world_tick
	var pose_l3 := int(bridge.stats.pose_writes)
	var ships_l3 := host.ship_count()
	for i in 120:
		s.advance_time(1.0 / 60.0)
	_Assert_keep(int(sim.well_info(wid).get("layer", -1)) == 3 and host.layer == 3, "自动降档后保持 L3 失败")
	_Assert_keep(host.world_tick == host_tick_l3 and int(bridge.stats.pose_writes) == pose_l3, "L3 降档后宿主仍推进/写姿态")
	_Assert_keep(host.ship_count() == ships_l3 and service.host_count() == 1, "自动降档产生宿主/实体复制：hosts=%d ships=%d" % [service.host_count(), host.ship_count()])
	_Assert_keep(_find_host_ship(host, &"contact_guard") != null and _find_host_ship(host, &"pirate_ship_1") == null, "接敌结束后应保留幸存商船并回收被击毁海盗")
	print("battlefield_world_bridge_check: L3 contact wake ticks=%d reason=%d downgrade_steps=%d hosts=%d ships=%d danger=%d/%d" % [
		wake_ticks, wake_reason, downgrade_steps, service.host_count(), host.ship_count(),
		int(bridge.stats.danger_engagements), int(bridge.stats.danger_clears)])
	service.clear()


func _check_truce_blocks_l3_contact_wake() -> void:
	var s := UniverseState.create_new()
	s.world.enable_convoy_authority(true)
	_isolate_fleet(s)
	var defense: RpgDefense = s.defense
	defense.pirates.next_review_tick = 1000000
	var well := &"glass_shoal"
	var guard_org := &"shattered_freeport"
	defense.register_ship(s, &"truce_guard", {"org": guard_org, "name": "停战测试武装商船", "class": &"fighter",
		"armed": true, "hp": 600, "max_hp": 600, "well": well, "station": &"", "state": &"space"})
	var service: RpgBattleService = _Service.of(s)
	service.externally_driven = true
	var sim: Variant = s.world.native_simulation()
	_Assert_keep(sim != null and s.world.native_available(), "停战用例：原生世界运行时不可用")
	if sim == null:
		return
	var wid: int = s.world.well_native_id(well)
	var token: int = s.world.writer_token()
	for i in 2:
		s.advance_time(1.0 / 60.0)
	var crew: Dictionary = defense.register_pirate(s, &"recruit", well)
	_Assert_keep(bool(crew.get("ok", false)), "停战用例：海盗团建档失败")
	if not bool(crew.get("ok", false)):
		return
	var pirate_org := StringName(crew.get("org_id", &""))
	s.advance_time(1.0 / 60.0)
	_Assert_keep(sim.is_hostile(RpgWorldRuntime._org_id(pirate_org), RpgWorldRuntime._org_id(guard_org)),
		"停战用例：恢复前双方应已敌对")
	_Assert_keep(s.world.restore(s, s.world.snapshot()), "停战用例：恢复交战中的原生世界")
	sim = s.world.native_simulation()
	token = s.world.writer_token()
	var actors: Array = s.world.well_managed_facts(well, 3).get("actors", [])
	_Assert_keep(actors.has(pirate_org) and actors.has(guard_org), "恢复后在航名册保留组织归属")
	var truce_id: int = defense.set_truce(s, pirate_org, guard_org, well, -1, -1, "fixture")
	_Assert_keep(truce_id > 0, "停战用例：写入停战关系失败")
	s.advance_time(1.0 / 60.0)
	var rel: Dictionary = defense.relation_check(s, "attack", pirate_org, guard_org, well, {"target_class": &"merchant"})
	_Assert_keep(bool(rel.get("prohibition", false)) and StringName(rel.get("basis", &"")) == &"truce", "停战关系判定未生效：%s" % str(rel))
	_Assert_keep(not bool(sim.is_hostile(int(RpgWorldRuntime._org_id(pirate_org)), int(RpgWorldRuntime._org_id(guard_org)))),
		"停战关系仍被同步为原生敌对组织对")
	var g_pos := _ship_pos(s, "defense:truce_guard")
	var p_pos := _ship_pos(s, "defense:pirate_ship_1")
	_Assert_keep(p_pos.distance_to(g_pos) > 600.0, "停战用例：初始位置应在接触半径外：%.1f" % p_pos.distance_to(g_pos))
	var pid: int = s.world.ship_native_id("defense:pirate_ship_1")
	_Assert_keep(pid > 0 and sim.set_trajectory_to(token, pid, g_pos.x - 250.0, g_pos.y, 800.0) == 0, "停战用例：设置海盗逼近航迹失败")
	var min_dist := 1.0e9
	for i in 400:
		s.advance_time(1.0 / 60.0)
		min_dist = minf(min_dist, _ship_pos(s, "defense:pirate_ship_1").distance_to(_ship_pos(s, "defense:truce_guard")))
	_Assert_keep(min_dist < 600.0, "停战用例未形成接触距离，无法证明停战阻止升档：min_dist=%.1f" % min_dist)
	_Assert_keep(int(sim.well_info(wid).get("layer", -1)) == 3 and service.get_host(well) == null, "停战下真实近距离接触仍升档/建宿主：layer=%d host=%s" % [int(sim.well_info(wid).get("layer", -1)), str(service.get_host(well))])
	_Assert_keep(int(sim.well_info(wid).get("predicted_wake_tick", -1)) == -1, "停战下不应有预测接触唤醒")
	_Assert_keep(not bool(sim.well_info(wid).get("dangerous", false)), "停战下不应出现危险上报")
	print("battlefield_world_bridge_check: truce blocks L3 wake min_dist=%.1f layer=3 host=0" % min_dist)
	service.clear()


func _check_criminal_pact_blocks_l3_contact_wake() -> void:
	var s := UniverseState.create_new()
	s.world.enable_convoy_authority(true)
	_isolate_fleet(s)
	var defense: RpgDefense = s.defense
	defense.pirates.next_review_tick = 1000000
	var well := &"glass_shoal"
	defense.register_ship(s, &"pact_chain", {"org": &"crimson_chain", "name": "互保测试赤链舰", "class": &"fighter",
		"armed": true, "hp": 140, "max_hp": 140, "well": well, "station": &"", "state": &"space"})
	var service: RpgBattleService = _Service.of(s)
	service.externally_driven = true
	var sim: Variant = s.world.native_simulation()
	_Assert_keep(sim != null and s.world.native_available(), "互保用例：原生世界运行时不可用")
	if sim == null:
		return
	var wid: int = s.world.well_native_id(well)
	var token: int = s.world.writer_token()
	for i in 2:
		s.advance_time(1.0 / 60.0)
	var crew: Dictionary = defense.register_pirate(s, &"recruit", well)
	_Assert_keep(bool(crew.get("ok", false)), "互保用例：海盗团建档失败")
	if not bool(crew.get("ok", false)):
		return
	var pirate_org := StringName(crew.get("org_id", &""))
	for i in 2:
		s.advance_time(1.0 / 60.0)
	var rel: Dictionary = defense.relation_check(s, "attack", pirate_org, &"crimson_chain", well, {"target_class": &"criminal"})
	_Assert_keep(bool(rel.get("prohibition", false)) and StringName(rel.get("basis", &"")) == &"non_aggression", "犯罪组织互保关系判定未生效：%s" % str(rel))
	_Assert_keep(not bool(sim.is_hostile(int(RpgWorldRuntime._org_id(pirate_org)), int(RpgWorldRuntime._org_id(&"crimson_chain")))),
		"犯罪组织互保仍被同步为原生敌对组织对")
	var c_pos := _ship_pos(s, "defense:pact_chain")
	var p_pos := _ship_pos(s, "defense:pirate_ship_1")
	_Assert_keep(p_pos.distance_to(c_pos) > 600.0, "互保用例：初始位置应在接触半径外：%.1f" % p_pos.distance_to(c_pos))
	var pid: int = s.world.ship_native_id("defense:pirate_ship_1")
	_Assert_keep(pid > 0 and sim.set_trajectory_to(token, pid, c_pos.x - 250.0, c_pos.y, 800.0) == 0, "互保用例：设置海盗逼近航迹失败")
	var min_dist := 1.0e9
	for i in 400:
		s.advance_time(1.0 / 60.0)
		min_dist = minf(min_dist, _ship_pos(s, "defense:pirate_ship_1").distance_to(_ship_pos(s, "defense:pact_chain")))
	_Assert_keep(min_dist < 600.0, "互保用例未形成接触距离，无法证明互保阻止升档：min_dist=%.1f" % min_dist)
	_Assert_keep(int(sim.well_info(wid).get("layer", -1)) == 3 and service.get_host(well) == null, "犯罪组织互保下真实近距离接触仍升档/建宿主：layer=%d host=%s" % [int(sim.well_info(wid).get("layer", -1)), str(service.get_host(well))])
	_Assert_keep(int(sim.well_info(wid).get("predicted_wake_tick", -1)) == -1, "犯罪组织互保下不应有预测接触唤醒")
	_Assert_keep(not bool(sim.well_info(wid).get("dangerous", false)), "犯罪组织互保下不应出现危险上报")
	print("battlefield_world_bridge_check: criminal pact blocks L3 wake min_dist=%.1f layer=3 host=0" % min_dist)
	service.clear()


func _Assert_keep(condition: bool, message: String) -> void:
	if not condition:
		failures.append(message)
		push_error("battlefield_world_bridge_check: " + message)
