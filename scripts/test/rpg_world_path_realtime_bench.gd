extends SceneTree

const _PerfProbe := preload("res://scripts/debug/perf_probe.gd")

## 完整 RPG 路径压测（无图形真实场景，同一宿主）：真实 UniverseState + RpgPolicyBook/RpgDefense/RpgWorldRuntime/
## NativeWorldSimulation 绑定 + RpgBattleService/BattlefieldHost/世界桥 + GravityWellGround 场景。
## 通过环境变量配置负载，输出单行 JSON（RPG_WORLD_PATH_BENCH ...）供 Python 驱动汇总。
## 不修改运行时/战斗模块；只调用既有真实入口推进，记录实际角色/船/井/物理宿主/事件与分段耗时。

var _cfg: Dictionary = {}

func _initialize() -> void:
	call_deferred("_run")

func _env_int(key: String, fallback: int) -> int:
	var text := OS.get_environment(key).strip_edges()
	return int(text) if not text.is_empty() else fallback

func _env_str(key: String, fallback: String) -> String:
	var text := OS.get_environment(key).strip_edges()
	return text if not text.is_empty() else fallback

func _pick_well(wells: Array, cfg: Dictionary, index: int, hub_wells: Array) -> StringName:
	if String(cfg.mode) == "hub":
		if index % 5 != 0:
			return hub_wells[index % hub_wells.size()]
		return wells[index % wells.size()]
	return wells[index % wells.size()]

func _build_fixture(cfg: Dictionary) -> Dictionary:
	var s := UniverseState.create_new(20261229)
	var template_market: StationMarketState = s.markets.values()[0]
	var company: StringName = template_market.company_id
	var base_wells: Array = s.wells.keys()
	base_wells.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	var target_wells := maxi(1, int(cfg.wells))
	var bench_added := 0
	while s.wells.size() < target_wells:
		bench_added += 1
		var wid := StringName("bench_%03d" % bench_added)
		if s.wells.has(wid):
			continue
		var station_id := StringName("bench_station_%03d" % bench_added)
		var well := GravityWellDef.new()
		well.well_id = wid
		well.display_name = "压测井 %03d" % bench_added
		well.subtitle = "RPG 路径压测"
		well.summary = "程序化压测重力井"
		well.description = "RPG 路径压测程序化井"
		well.danger_level = 0
		well.pirate_count = 0
		well.patrol_count = 0
		var angle := float(bench_added) * 0.37
		well.map_position = Vector2(cos(angle), sin(angle)) * (4000.0 + float(bench_added % 17) * 120.0)
		var st := WellStationDef.new()
		st.station_id = station_id
		st.display_name = "压测站 %03d" % bench_added
		st.position = Vector2(-360.0, 0.0)
		st.company_id = company
		st.dockable = true
		st.walkable = false
		st.greeting = ""
		var gate := WellGateDef.new()
		gate.id = &"main_gate"
		gate.display_name = "星图跃迁门"
		gate.position = Vector2(1760.0, 0.0)
		well.stations = [st]
		well.gates = [gate]
		well.primary_station_id = station_id
		s.wells[wid] = well
		var mk := StationMarketState.new()
		mk.station_id = station_id
		mk.station_name = well.display_name
		mk.company_id = company
		mk.entries = template_market.entries.duplicate(true)
		s.markets[station_id] = mk
		s.equity.operates[station_id] = company
	var all_wells: Array = s.wells.keys()
	all_wells.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	# 新增井组成一条相邻星门链（真实双向星门链接），官方 10 井保留原连接。
	var bench_ids: Array = []
	for raw in all_wells:
		if String(raw).begins_with("bench_"):
			bench_ids.append(raw)
	for i in bench_ids.size():
		var wid: StringName = bench_ids[i]
		var well := s.get_well(wid)
		if well == null:
			continue
		var next_id: StringName = bench_ids[(i + 1) % bench_ids.size()]
		if next_id != wid and not well.connected_wells.has(next_id):
			well.connected_wells.append(next_id)
	s.reindex_world()
	var station_by_well := {}
	for wid in all_wells:
		var def := s.get_well(wid)
		if def == null:
			continue
		var sid: StringName = def.primary_station_id
		if sid.is_empty() and not def.stations.is_empty():
			sid = def.stations[0].station_id
		station_by_well[wid] = sid
	# 为调船准备真实供需市场：按井序奇偶交替形成低买高卖航线（真实 StationMarketState 库存/报价，非跳过交易）。
	for wi in all_wells.size():
		var wid_m: StringName = all_wells[wi]
		var sid_m: StringName = StringName(String(station_by_well.get(wid_m, &"")))
		var mk_m: StationMarketState = s.markets.get(sid_m) as StationMarketState
		if mk_m != null:
			if wi % 2 == 0:
				mk_m.configure_entry(&"red_iron_ore", 36, 1000000, 100000, 0.6)
			else:
				mk_m.configure_entry(&"red_iron_ore", 36, 0, 100000, 2.1)
	var hub_count := maxi(1, mini(all_wells.size(), int(round(0.8 * float(cfg.ships) / 64.0))))
	var hub_wells: Array = [&"qiming_hub"]
	for raw in all_wells:
		if hub_wells.size() >= hub_count:
			break
		if raw != &"qiming_hub":
			hub_wells.append(raw)
	# 补足活动商船到目标总舰数（含原有商船/防务舰/玩家舰）。
	var target_ships := maxi(24, int(cfg.ships))
	var existing_total: int = s.economy.fleet.ships.size() + s.defense.ships.size() + 1
	var need_convoys := maxi(0, target_ships - existing_total)
	var new_convoy_ids: Array = []
	for i in need_convoys:
		var origin_well: StringName = _pick_well(all_wells, cfg, i, hub_wells)
		var origin_idx := all_wells.find(origin_well)
		var dest_well: StringName = all_wells[(origin_idx + 1) % all_wells.size()]
		if dest_well == origin_well:
			dest_well = all_wells[(origin_idx + 2) % all_wells.size()]
		var c := ConvoyState.new()
		c.id = StringName("bench_convoy_%05d" % i)
		c.title = "压测商船 %05d" % i
		c.company = company
		c.well = origin_well
		c.origin = origin_well
		c.destination = dest_well
		c.station = station_by_well[origin_well]
		c.origin_station = station_by_well[origin_well]
		c.destination_station = station_by_well[dest_well]
		c.commodity = &"red_iron_ore"
		c.capacity = 10
		c.quantity = 1
		c.cost = 0
		c.fee = 0
		c.trip = 1
		c.hp = ConvoyState.HP
		c.phase = ConvoyState.Phase.OUTBOUND
		c.remaining = ConvoyState.LEG
		var angle := float(i) * 2.39996323 + 0.37
		var radius := 900.0 + float(i % 7) * 260.0
		c.location = Vector2(cos(angle), sin(angle)) * radius
		c.velocity = Vector2(cos(angle + 1.1), sin(angle + 1.1)) * 120.0
		c.forecast = {}
		s.economy.fleet.ships[c.id] = c
		new_convoy_ids.append(c.id)
	var all_convoy_ids: Array = s.economy.fleet.ships.keys()
	all_convoy_ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	# 补足 4000 人（真实 PersonState）：每条新商船配一名船长，其余人员作为船员/挂靠随船，全部在原生世界登记落位。
	var target_people := maxi(17, int(cfg.people))
	var person_serial := 0
	for cid in new_convoy_ids:
		if s.people.size() >= target_people:
			break
		var pid := "bench_person_%05d" % person_serial
		person_serial += 1
		var person := PersonState.new(pid, "压测人物 %05d" % person_serial, 50)
		person.job = "船员"
		person.vessel = String(cid)
		s.people[pid] = person
		(s.economy.fleet.ships[cid] as ConvoyState).captain = pid
	var crew_idx := 0
	while s.people.size() < target_people and not all_convoy_ids.is_empty():
		var pid := "bench_person_%05d" % person_serial
		person_serial += 1
		var person := PersonState.new(pid, "压测人物 %05d" % person_serial, 50)
		person.job = "船员"
		person.vessel = String(all_convoy_ids[crew_idx % all_convoy_ids.size()])
		crew_idx += 1
		s.people[pid] = person
	# 24 艘真实调船：保留在泊位，压测中按真实 ConvoySimulation.dispatch 周期性派单/靠泊/跨井跃迁。
	var courier_ids: Array = []
	var courier_n := mini(24, new_convoy_ids.size())
	for i in courier_n:
		var cid: StringName = new_convoy_ids[i]
		var cc: ConvoyState = s.economy.fleet.ships[cid]
		cc.phase = ConvoyState.Phase.DOCKED
		cc.station = station_by_well[cc.well]
		cc.location = Vector2.INF
		cc.velocity = Vector2.ZERO
		cc.quantity = 0
		cc.ready_cycle = 0
		cc.planned_destination = &""
		cc.planned_station = &""
		courier_ids.append(cid)
	# 固定种子下关闭自动随机海盗刷新：交战报告维度由显式登记的武装海盗团控制，避免随机刷怪污染有/无交战对比。
	s.defense.pirates.next_review_tick = 1000000
	# 真实活动物理井选择：默认 qiming_hub（前景 L0），其余按在泊位/在航商船密度选择最热井。
	var active_n := clampi(int(cfg.get("active_wells", 1)), 1, mini(4, all_wells.size()))
	var well_density := {}
	for wid0 in all_wells:
		well_density[wid0] = 0
	for cid0 in s.economy.fleet.ships.keys():
		var c0: ConvoyState = s.economy.fleet.ships[cid0] as ConvoyState
		if c0 != null and well_density.has(c0.well):
			well_density[c0.well] = int(well_density[c0.well]) + 1
	var ranked_wells: Array = all_wells.duplicate()
	ranked_wells.sort_custom(func(a: Variant, b: Variant) -> bool:
		var ca := int(well_density.get(a, 0))
		var cb := int(well_density.get(b, 0))
		if ca != cb:
			return ca > cb
		return String(a) < String(b))
	var active_well_ids: Array = [&"qiming_hub"]
	for raw_w in ranked_wells:
		if active_well_ids.size() >= active_n:
			break
		if raw_w != &"qiming_hub":
			active_well_ids.append(raw_w)
	if int(cfg.get("workload", 0)) != 0:
		# 专项真实工作负载：更多在泊位调船走真实市场买卖/交付，并在若干井登记武装海盗团产生真实交火/损失。
		var extra_couriers := mini(120, maxi(0, new_convoy_ids.size() - courier_n))
		for i in extra_couriers:
			var cid2: StringName = new_convoy_ids[courier_n + i]
			var cc2: ConvoyState = s.economy.fleet.ships[cid2]
			cc2.phase = ConvoyState.Phase.DOCKED
			cc2.station = station_by_well[cc2.well]
			cc2.location = Vector2.INF
			cc2.velocity = Vector2.ZERO
			cc2.quantity = 0
			cc2.ready_cycle = 0
			cc2.planned_destination = &""
			cc2.planned_station = &""
			courier_ids.append(cid2)
	if int(cfg.get("workload", 0)) != 0 or int(cfg.get("combat", 0)) != 0:
		# 武装海盗团：按活动物理井直接登记真实敌对海盗组织/舰船（不受观测井自动刷怪跳过规则影响）。
		for pi in active_well_ids.size():
			var pwell: StringName = active_well_ids[pi]
			var porg := StringName("bench_pirate_org_%d" % pi)
			s.defense.register_org_meta(s, porg, {"kind": &"pirate", "title": "压测海盗团 %d" % pi,
				"home_well": pwell, "home_station": &"", "status": &"active", "version": 1})
			s.defense.set_plunder(s, porg, true, [&"merchant"])
			for ei in 2:
				var esid := StringName("bench_pirate_%d_%d" % [pi, ei])
				s.defense.register_ship(s, esid, {"org": porg, "name": "压测海盗 %d-%d" % [pi, ei],
					"class": &"fighter", "armed": true, "hp": 300, "max_hp": 300, "well": pwell,
					"station": &"", "state": &"space"})
	if courier_ids.size() > 0:
		s.ledger.external(company, 2000000, "压测调船周转金")
	s.docked_station_id = &""
	s.current_well_id = &"qiming_hub"
	s.last_well_entry_mode = &"undock"
	if s.world != null:
		s.world.setup(s)
		s.world.enable_convoy_authority(true)
	return {"state": s, "wells": all_wells, "station_by_well": station_by_well, "new_convoys": need_convoys,
		"courier_ids": courier_ids, "people": s.people.size(), "active_well_ids": active_well_ids}

func _signal_key(cb: Callable) -> String:
	var obj: Variant = cb.get_object()
	var cls := "null"
	if obj != null and obj is Object:
		var o := obj as Object
		if not o.is_queued_for_deletion():
			cls = o.get_class()
			var scr: Variant = o.get_script()
			if scr != null and scr is Script:
				cls = String((scr as Script).resource_path).get_file()
	var method := cb.get_method()
	if method.is_empty():
		method = "<lambda>"
	return "%s.%s" % [cls, method]


func _install_signal_profile(s: UniverseState) -> Dictionary:
	var acc := {}
	var specs: Array = [
		[s, "market_changed", 0], [s, "news_changed", 0], [s, "well_changed", 2],
		[s.clock, "second_elapsed", 0], [s.clock, "cycle_ending", 0], [s.clock, "cycle_started", 1],
	]
	for spec in specs:
		var obj: Object = spec[0]
		var sig_name: String = spec[1]
		var arity: int = spec[2]
		var conns: Array = obj.get_signal_connection_list(sig_name)
		for conn: Dictionary in conns:
			var cb: Callable = conn["callable"]
			var key := "%s:%s" % [sig_name, _signal_key(cb)]
			if not acc.has(key):
				acc[key] = {"us": 0, "calls": 0, "max_us": 0}
			var row: Dictionary = acc[key]
			var flags: int = int(conn.get("flags", 0))
			var wrapper: Callable
			if arity == 0:
				wrapper = func() -> void:
					var t0 := Time.get_ticks_usec()
					cb.call()
					var dt := Time.get_ticks_usec() - t0
					row["us"] = int(row["us"]) + dt
					row["calls"] = int(row["calls"]) + 1
					if dt > int(row["max_us"]):
						row["max_us"] = dt
			elif arity == 1:
				wrapper = func(a: Variant) -> void:
					var t0 := Time.get_ticks_usec()
					cb.call(a)
					var dt := Time.get_ticks_usec() - t0
					row["us"] = int(row["us"]) + dt
					row["calls"] = int(row["calls"]) + 1
					if dt > int(row["max_us"]):
						row["max_us"] = dt
			else:
				wrapper = func(a: Variant, b: Variant) -> void:
					var t0 := Time.get_ticks_usec()
					cb.call(a, b)
					var dt := Time.get_ticks_usec() - t0
					row["us"] = int(row["us"]) + dt
					row["calls"] = int(row["calls"]) + 1
					if dt > int(row["max_us"]):
						row["max_us"] = dt
			obj.disconnect(sig_name, cb)
			obj.connect(sig_name, wrapper, flags)
	for key in acc.keys():
		var r: Dictionary = acc[key]
		r["total_ms"] = float(r["us"]) / 1000.0
		r["max_ms"] = float(r["max_us"]) / 1000.0
	return acc


func _digest_mix(h: int, v: int) -> int:
	return (h * 131 + posmod(v, 1000000007)) % 1000000007


func _state_digest(s: UniverseState) -> Dictionary:
	var market_keys: Array = s.markets.keys()
	market_keys.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	var stock_sum := 0
	var stock_hash := 1
	var market_count := 0
	for sid: Variant in market_keys:
		var m: StationMarketState = s.markets[sid] as StationMarketState
		if m == null:
			continue
		market_count += 1
		var cids: Array = m.entries.keys()
		cids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
		for cid: Variant in cids:
			var row: Dictionary = m.entries[cid]
			var st := int(row.get("stock", 0))
			stock_sum += st
			stock_hash = _digest_mix(stock_hash, st)
			stock_hash = _digest_mix(stock_hash, int(row.get("target_stock", 0)))
		stock_hash = _digest_mix(stock_hash, String(sid).length())
	var acct_keys: Array = s.ledger.balances.keys()
	acct_keys.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	var bal_sum := 0
	var bal_hash := 1
	var hist_total := 0
	for a: Variant in acct_keys:
		var b := int(s.ledger.balances[a])
		bal_sum += b
		var hsize := (s.ledger.history.get(a, []) as Array).size()
		hist_total += hsize
		bal_hash = _digest_mix(bal_hash, b)
		bal_hash = _digest_mix(bal_hash, hsize)
	var ship_keys: Array = s.economy.fleet.ships.keys()
	ship_keys.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	var phase_counts := [0, 0, 0, 0, 0, 0]
	var trip_sum := 0
	var qty_sum := 0
	var hist_sum := 0
	var fleet_hash := 1
	for k: Variant in ship_keys:
		var c: ConvoyState = s.economy.fleet.ships[k] as ConvoyState
		if c == null:
			continue
		var ph := int(c.phase)
		if ph >= 0 and ph < phase_counts.size():
			phase_counts[ph] += 1
		trip_sum += int(c.trip)
		qty_sum += int(c.quantity)
		hist_sum += c.history.size()
		fleet_hash = _digest_mix(fleet_hash, ph)
		fleet_hash = _digest_mix(fleet_hash, int(c.trip))
		fleet_hash = _digest_mix(fleet_hash, int(c.quantity))
		fleet_hash = _digest_mix(fleet_hash, c.history.size())
		if not c.history.is_empty():
			fleet_hash = _digest_mix(fleet_hash, int((c.history.front() as Dictionary).get("net", 0)))
	var feed_hash := 1
	for item: Variant in s.news_feed:
		if item is Dictionary:
			var d: Dictionary = item as Dictionary
			feed_hash = _digest_mix(feed_hash, String(d.get("title", "")).length())
			feed_hash = _digest_mix(feed_hash, int(d.get("cycle", 0)))
	var co_hash := 1
	var co_keys: Array = s.equity.companies.keys()
	co_keys.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	for cid: Variant in co_keys:
		var co: CompanyState = s.equity.companies[cid] as CompanyState
		if co == null:
			continue
		co_hash = _digest_mix(co_hash, int(co.realized))
		co_hash = _digest_mix(co_hash, int(co.stats.deliveries))
		co_hash = _digest_mix(co_hash, int(co.stats.loss))
		co_hash = _digest_mix(co_hash, int(co.stats.sales))
	return {
		"tick": int(s.absolute_tick()), "cycle": int(s.clock.cycle),
		"markets": market_count, "stock_sum": stock_sum, "stock_hash": stock_hash,
		"accounts": acct_keys.size(), "balance_sum": bal_sum, "balance_hash": bal_hash,
		"ledger_sequence": int(s.ledger.sequence), "ledger_history_total": hist_total,
		"fleet_count": ship_keys.size(), "fleet_phases": phase_counts,
		"fleet_trip_sum": trip_sum, "fleet_qty_sum": qty_sum, "fleet_history_sum": hist_sum,
		"fleet_hash": fleet_hash, "company_hash": co_hash,
		"news_count": s.news_feed.size(), "news_hash": feed_hash,
	}


func _inject_courier_commands(tick_idx: int, s: UniverseState, courier_ids: Array, courier_next: Array[int],
		station_by_well: Dictionary, all_wells: Array, dispatches: int) -> int:
	for ci in courier_ids.size():
		if tick_idx + 1 < courier_next[ci]:
			continue
		var cc: ConvoyState = s.economy.fleet.ships.get(courier_ids[ci])
		if cc == null:
			continue
		if cc.phase == ConvoyState.Phase.DOCKED and cc.ready_cycle <= s.clock.cycle:
			var origin_idx := all_wells.find(cc.well)
			var origin_def: Variant = s.get_well(cc.well)
			var dest_well: StringName = &""
			if origin_def != null:
				var candidates: Array = origin_def.connected_wells
				for k in candidates.size():
					var cand := StringName(String(candidates[(k + ci) % candidates.size()]))
					var cidx := all_wells.find(cand)
					if cidx >= 0 and cidx % 2 != origin_idx % 2:
						dest_well = cand
						break
			if dest_well.is_empty() or dest_well == cc.well:
				dest_well = all_wells[(origin_idx + 1) % all_wells.size()]
			cc.planned_destination = dest_well
			cc.planned_station = StringName(String(station_by_well.get(dest_well, &"")))
			s.economy.fleet.dispatch(s, cc)
			if cc.phase == ConvoyState.Phase.OUTBOUND:
				dispatches += 1
				courier_next[ci] = tick_idx + 1 + 120 + (ci * 17) % 240
			else:
				courier_next[ci] = tick_idx + 1 + 30
		elif cc.phase == ConvoyState.Phase.REBUILD:
			courier_next[ci] = tick_idx + 1 + 60
		else:
			courier_next[ci] = tick_idx + 1 + 30
	return dispatches


func _run() -> void:
	SimRng.lock_to(20261229)
	var hot_profile_enabled := not OS.get_environment("RPG_HOT_PROFILE").is_empty()
	if hot_profile_enabled:
		_PerfProbe.enabled = true
		_PerfProbe.reset()
	var cfg := {
		"wells": _env_int("RPG_BENCH_WELLS", 200),
		"people": _env_int("RPG_BENCH_PEOPLE", 4000),
		"ships": _env_int("RPG_BENCH_SHIPS", 600),
		"mode": _env_str("RPG_BENCH_MODE", "uniform"),
		"seconds": _env_int("RPG_BENCH_SECONDS", 10),
		"warmup": _env_int("RPG_BENCH_WARMUP", 60),
		"profile": _env_int("RPG_BENCH_PROFILE", 1),
		"label": _env_str("RPG_BENCH_LABEL", "rpg_path"),
		"ticks": _env_int("RPG_BENCH_TICKS", 0),
		"profile_iters": _env_int("RPG_BENCH_PROFILE_ITERS", 3),
		"save": _env_int("RPG_BENCH_SAVE", 1),
		"mid_restore": _env_int("RPG_BENCH_MID_RESTORE", 0),
		"workload": _env_int("RPG_BENCH_WORKLOAD", 0),
		"active_wells": _env_int("RPG_BENCH_ACTIVE_WELLS", 1),
		"combat": _env_int("RPG_BENCH_COMBAT", 0),
		"realtime_frames": _env_int("RPG_BENCH_REALTIME_FRAMES", 0),
	}
	_cfg = cfg
	var build_start := Time.get_ticks_usec()
	var fixture := _build_fixture(cfg)
	var s: UniverseState = fixture.state
	var build_ms := float(Time.get_ticks_usec() - build_start) / 1000.0
	RpgSession.reset()
	RpgSession.set_process(false)
	RpgSession.state = s
	RpgSession.enter_gravity_well(s.current_well_id, &"undock")
	var ground: GravityWellGround = null
	for i in 120:
		await process_frame
		ground = current_scene as GravityWellGround
		if ground != null and is_instance_valid(ground) and ground._battle_host != null and ground._player != null:
			break
	if ground == null or ground._battle_host == null or ground._player == null:
		print("RPG_WORLD_PATH_BENCH_ERROR scene_not_ready")
		quit(2)
		return
	var active_well_ids: Array = fixture.get("active_well_ids", [])
	var service0: Variant = ground.battle_service()
	var sim0: Variant = s.world.native_simulation() if s.world != null else null
	if sim0 != null and s.world != null and active_well_ids.size() > 1:
		var tok0: int = int(s.world.writer_token())
		for ai in range(1, active_well_ids.size()):
			var awid: StringName = active_well_ids[ai]
			var awid_native := int(s.world.well_native_id(awid))
			if awid_native > 0:
				sim0.set_space_player(tok0, awid_native, 900000000 + ai, true)
			if service0 != null and service0.has_method("create_host"):
				service0.create_host(awid, false)
	var dt := 1.0 / 60.0
	var signal_profile := {}
	if OS.get_environment("RPG_BENCH_SIGNAL_PROFILE") != "":
		signal_profile = _install_signal_profile(s)
	var measure_ticks := int(cfg.get("ticks", 0))
	if measure_ticks <= 0:
		measure_ticks = int(cfg.seconds) * 60
	var total_ticks := int(cfg.warmup) + measure_ticks
	# 预热（真实入口推进，不计量）。
	var phase_ms := {"external": 0.0, "clock": 0.0, "policy": 0.0, "defense": 0.0, "world": 0.0, "scene_process": 0.0, "scene_physics": 0.0}
	var tick_us: Array[int] = []
	var bucket_us: Array[int] = []
	var bucket_acc := 0
	var bucket_count := 0
	var measured_ticks := 0
	var start_abs := int(s.absolute_tick())
	var advance_failed := ""
	var warm_start := Time.get_ticks_usec()
	var courier_ids: Array = fixture.get("courier_ids", [])
	var station_by_well: Dictionary = fixture.get("station_by_well", {})
	var all_wells: Array = fixture.get("wells", [])
	var courier_next: Array[int] = []
	for ci in courier_ids.size():
		courier_next.append(1 + (ci * 37 + 11) % 180)
	var courier_dispatches := 0
	var work_acc := {"steps": 0, "predictions": 0, "incremental_predictions": 0, "pairs_examined": 0,
		"events_processed": 0, "events_stale": 0, "layer_changes": 0, "wakes": 0, "undocks": 0, "docks": 0,
		"jumps_started": 0, "jump_arrivals": 0, "person_wakes": 0, "cache_releases": 0, "order_blocks": 0,
		"report_events": 0}
	var save_load := {}
	var worst_tick_us := 0
	var worst_tick_idx := -1
	var worst_tick_phases := {}
	var slow_ticks: Array = []
	var mid_tick := -1
	if int(cfg.mid_restore) != 0 and int(cfg.save) != 0 and measure_ticks > 2:
		mid_tick = int(cfg.warmup) + measure_ticks / 2
	var realtime_frames := int(cfg.realtime_frames) != 0
	var realtime_info := {}
	if realtime_frames:
		var prev_idx := -1
		var prev_start := Time.get_ticks_usec()
		var prev_abs := start_abs
		var tick_step_bad := 0
		for tick_idx in total_ticks:
			await process_frame
			if tick_idx == 0:
				RpgSession.set_process(true)
			var now_us := Time.get_ticks_usec()
			var after_tick := int(s.absolute_tick())
			if prev_idx >= 0:
				var frame_us := now_us - prev_start
				var step := after_tick - prev_abs
				if step != 1:
					tick_step_bad += 1
				prev_abs = after_tick
				if prev_idx >= int(cfg.warmup):
					tick_us.append(frame_us)
					bucket_acc += frame_us
					bucket_count += 1
					if bucket_count == 60:
						bucket_us.append(bucket_acc)
						bucket_acc = 0
						bucket_count = 0
					var rep: Dictionary = s.world.last_report() if s.world != null else {}
					var ev_kinds: Array = []
					for raw_ev: Variant in (rep.get("events", []) as Array):
						if raw_ev is Dictionary:
							ev_kinds.append(String((raw_ev as Dictionary).get("kind", "")))
					if frame_us > worst_tick_us:
						worst_tick_us = frame_us
						worst_tick_idx = prev_idx
						worst_tick_phases = {"realtime_frame": true, "events": (rep.get("events", []) as Array).size(),
							"event_kinds": ev_kinds, "couriers": courier_dispatches, "native_work": rep.get("work", {})}
					if frame_us > 16667 and slow_ticks.size() < 400:
						var w_now: Dictionary = rep.get("work", {}) if rep.get("work", null) is Dictionary else {}
						slow_ticks.append({"tick": prev_idx, "ms": float(frame_us) / 1000.0,
							"event_kinds": ev_kinds, "steps": int(w_now.get("steps", 0)),
							"events": int(w_now.get("events_processed", 0)), "docks": int(w_now.get("docks", 0))})
					measured_ticks += 1
					var wrow: Dictionary = rep.get("work", {}) if rep.get("work", null) is Dictionary else {}
					for key in work_acc.keys():
						if key == "report_events":
							work_acc[key] = int(work_acc[key]) + (rep.get("events", []) as Array).size()
						else:
							work_acc[key] = int(work_acc[key]) + int(wrow.get(key, 0))
				if RpgSession.state != s:
					advance_failed = "state_changed"
					break
			if int(cfg.mid_restore) != 0 and int(cfg.save) != 0 and prev_idx == mid_tick and save_load.is_empty():
				save_load = _measure_save_load(s, cfg)
				save_load["at_tick"] = int(s.absolute_tick())
				save_load["phase"] = "mid"
			var inject_start := Time.get_ticks_usec()
			courier_dispatches = _inject_courier_commands(tick_idx, s, courier_ids, courier_next, station_by_well, all_wells, courier_dispatches)
			prev_start = inject_start
			prev_idx = tick_idx
		# 最后一个 tick 在下一帧处理完后记录。
		await process_frame
		var last_now := Time.get_ticks_usec()
		var last_abs := int(s.absolute_tick())
		if prev_idx >= 0:
			var last_frame_us := last_now - prev_start
			if last_abs - prev_abs != 1:
				tick_step_bad += 1
			if prev_idx >= int(cfg.warmup):
				tick_us.append(last_frame_us)
				bucket_acc += last_frame_us
				bucket_count += 1
				if bucket_count == 60:
					bucket_us.append(bucket_acc)
					bucket_acc = 0
					bucket_count = 0
				var rep_last: Dictionary = s.world.last_report() if s.world != null else {}
				var ev_last: Array = []
				for raw_ev: Variant in (rep_last.get("events", []) as Array):
					if raw_ev is Dictionary:
						ev_last.append(String((raw_ev as Dictionary).get("kind", "")))
				if last_frame_us > worst_tick_us:
					worst_tick_us = last_frame_us
					worst_tick_idx = prev_idx
					worst_tick_phases = {"realtime_frame": true, "events": (rep_last.get("events", []) as Array).size(),
						"event_kinds": ev_last, "couriers": courier_dispatches, "native_work": rep_last.get("work", {})}
				measured_ticks += 1
				var wrow_last: Dictionary = rep_last.get("work", {}) if rep_last.get("work", null) is Dictionary else {}
				for key in work_acc.keys():
					if key == "report_events":
						work_acc[key] = int(work_acc[key]) + (rep_last.get("events", []) as Array).size()
					else:
						work_acc[key] = int(work_acc[key]) + int(wrow_last.get(key, 0))
		realtime_info = {"engine_driven": true, "fixed_fps": 60, "ticks_per_frame_bad": tick_step_bad,
			"measured_frames": measured_ticks, "ticks_advanced": int(s.absolute_tick()) - start_abs}
	else:
		RpgSession.set_process(true)
		for tick_idx in total_ticks:
			var measuring := tick_idx >= int(cfg.warmup)
			var tick_start := Time.get_ticks_usec()
			# 真实 RPG 外部命令：到期调船按 ConvoySimulation.dispatch 派单（计入整步/外部命令段）。
			for ci in courier_ids.size():
				if tick_idx + 1 < courier_next[ci]:
					continue
				var cc: ConvoyState = s.economy.fleet.ships.get(courier_ids[ci])
				if cc == null:
					continue
				if cc.phase == ConvoyState.Phase.DOCKED and cc.ready_cycle <= s.clock.cycle:
					var origin_idx := all_wells.find(cc.well)
					var origin_def: Variant = s.get_well(cc.well)
					var dest_well: StringName = &""
					if origin_def != null:
						var candidates: Array = origin_def.connected_wells
						for k in candidates.size():
							var cand := StringName(String(candidates[(k + ci) % candidates.size()]))
							var cidx := all_wells.find(cand)
							if cidx >= 0 and cidx % 2 != origin_idx % 2:
								dest_well = cand
								break
					if dest_well.is_empty() or dest_well == cc.well:
						dest_well = all_wells[(origin_idx + 1) % all_wells.size()]
					cc.planned_destination = dest_well
					cc.planned_station = StringName(String(station_by_well.get(dest_well, &"")))
					s.economy.fleet.dispatch(s, cc)
					if cc.phase == ConvoyState.Phase.OUTBOUND:
						courier_dispatches += 1
						courier_next[ci] = tick_idx + 1 + 120 + (ci * 17) % 240
					else:
						courier_next[ci] = tick_idx + 1 + 30
				elif cc.phase == ConvoyState.Phase.REBUILD:
					courier_next[ci] = tick_idx + 1 + 60
				else:
					courier_next[ci] = tick_idx + 1 + 30
			var ext1 := Time.get_ticks_usec()
			var c0 := ext1
			var before_tick := int(s.absolute_tick())
			s.clock.advance(dt)
			var after_tick := int(s.absolute_tick())
			var c1 := Time.get_ticks_usec()
			var p0 := Time.get_ticks_usec()
			if after_tick > before_tick:
				if s.trade_policy != null:
					s.trade_policy.advance(s, after_tick)
			var p1 := Time.get_ticks_usec()
			var d0 := Time.get_ticks_usec()
			if after_tick > before_tick:
				if s.defense != null:
					s.defense.advance(s, after_tick)
			var d1 := Time.get_ticks_usec()
			var w0 := Time.get_ticks_usec()
			if after_tick > before_tick:
				if s.world != null:
					var st := int(s.world.advance(s, after_tick))
					if st != 0 and advance_failed.is_empty():
						advance_failed = "world_status_%d_%s" % [st, String(s.world.last_error())]
			var w1 := Time.get_ticks_usec()
			# 场景真实入口：idle 处理与物理帧入口（物理帧会按同一绝对 tick 再调用一次 battle.advance_clock，与真实帧循环一致）。
			ground._process(dt)
			var g1 := Time.get_ticks_usec()
			ground._physics_process(dt)
			var g2 := Time.get_ticks_usec()
			if measuring:
				var total := g2 - tick_start
				tick_us.append(total)
				bucket_acc += total
				bucket_count += 1
				if bucket_count == 60:
					bucket_us.append(bucket_acc)
					bucket_acc = 0
					bucket_count = 0
				var ph_ext := float(ext1 - tick_start) / 1000.0
				var ph_clock := float(c1 - c0) / 1000.0
				var ph_policy := float(p1 - p0) / 1000.0
				var ph_defense := float(d1 - d0) / 1000.0
				var ph_world := float(w1 - w0) / 1000.0
				var ph_scene_p := float(g1 - w1) / 1000.0
				var ph_scene_ph := float(g2 - g1) / 1000.0
				phase_ms.external += ph_ext
				phase_ms.clock += ph_clock
				phase_ms.policy += ph_policy
				phase_ms.defense += ph_defense
				phase_ms.world += ph_world
				phase_ms.scene_process += ph_scene_p
				phase_ms.scene_physics += ph_scene_ph
				var rep: Dictionary = s.world.last_report() if s.world != null else {}
				var ev_kinds: Array = []
				for raw_ev: Variant in (rep.get("events", []) as Array):
					if raw_ev is Dictionary:
						ev_kinds.append(String((raw_ev as Dictionary).get("kind", "")))
				if total > worst_tick_us:
					worst_tick_us = total
					worst_tick_idx = tick_idx
					worst_tick_phases = {"external": ph_ext, "clock": ph_clock, "policy": ph_policy,
						"defense": ph_defense, "world": ph_world, "scene_process": ph_scene_p, "scene_physics": ph_scene_ph,
						"events": (rep.get("events", []) as Array).size(), "event_kinds": ev_kinds,
						"couriers": courier_dispatches, "native_work": rep.get("work", {})}
				if total > 16667 and slow_ticks.size() < 400:
					var w_now: Dictionary = rep.get("work", {}) if rep.get("work", null) is Dictionary else {}
					slow_ticks.append({"tick": tick_idx, "ms": float(total) / 1000.0,
						"clock": ph_clock, "world": ph_world, "external": ph_ext, "defense": ph_defense,
						"scene_process": ph_scene_p, "scene_physics": ph_scene_ph,
						"event_kinds": ev_kinds, "steps": int(w_now.get("steps", 0)),
						"events": int(w_now.get("events_processed", 0)), "docks": int(w_now.get("docks", 0))})
				measured_ticks += 1
				var wrow: Dictionary = rep.get("work", {}) if rep.get("work", null) is Dictionary else {}
				for key in work_acc.keys():
					if key == "report_events":
						work_acc[key] = int(work_acc[key]) + (rep.get("events", []) as Array).size()
					else:
						work_acc[key] = int(work_acc[key]) + int(wrow.get(key, 0))
				if tick_idx == mid_tick and save_load.is_empty():
					save_load = _measure_save_load(s, cfg)
					save_load["at_tick"] = after_tick
					save_load["phase"] = "mid"
			# 避免场景/会话状态被暂停或意外改动。
			if RpgSession.state != s:
				advance_failed = "state_changed"
				break
	if bucket_count > 0:
		bucket_us.append(bucket_acc)
	var warm_ms := float(Time.get_ticks_usec() - warm_start) / 1000.0
	var end_abs := int(s.absolute_tick())
	# 统计实际运行角色/船/井/物理宿主/事件。
	var counts := _collect_counts(s, ground, fixture)
	counts["native_work_total"] = work_acc
	var timing := _summarize_us(tick_us)
	var buckets := _summarize_us(bucket_us)
	var over16 := 0
	var over33 := 0
	for us in tick_us:
		if us > 16667:
			over16 += 1
		if us > 33333:
			over33 += 1
	var budget := {
		"frame_ms": 16.667,
		"over_16_67_ticks": over16,
		"over_16_67_pct": (float(over16) / float(maxi(1, tick_us.size()))) * 100.0,
		"over_33_33_ticks": over33,
		"mean_pct_of_budget": timing.get("mean", 0.0) / 16.667 * 100.0,
		"p95_pct_of_budget": timing.get("p95", 0.0) / 16.667 * 100.0,
		"p99_pct_of_budget": timing.get("p99", 0.0) / 16.667 * 100.0,
		"max_pct_of_budget": timing.get("max", 0.0) / 16.667 * 100.0,
	}
	# 分段扫描热点探针（只读/无推进，测每个 per-tick 同步方法自身开销）。
	var segments := {}
	if int(cfg.profile) != 0 and measured_ticks > 0 and not realtime_frames:
		segments = _probe_segments(s, ground, maxi(1, int(cfg.profile_iters)))
	if int(cfg.save) != 0 and save_load.is_empty():
		save_load = _measure_save_load(s, cfg)
		save_load["at_tick"] = end_abs
		save_load["phase"] = "end"
	var mem_static := 0.0
	var mem_static_peak := 0.0
	if Performance.get_monitor(Performance.MEMORY_STATIC) >= 0.0:
		mem_static = Performance.get_monitor(Performance.MEMORY_STATIC) / (1024.0 * 1024.0)
	if Performance.get_monitor(Performance.MEMORY_STATIC_MAX) >= 0.0:
		mem_static_peak = Performance.get_monitor(Performance.MEMORY_STATIC_MAX) / (1024.0 * 1024.0)
	var tick_semantics := {
		"step_seconds": 1.0 / 60.0,
		"warmup_ticks": int(cfg.warmup),
		"measured_ticks": measured_ticks,
		"ticks_advanced": end_abs - start_abs,
		"expected_ticks": total_ticks,
		"same_tick_single_step": (end_abs - start_abs) == total_ticks,
		"loop_awaits_engine_frames": realtime_frames,
	}
	var result := {
		"label": String(cfg.label), "config": cfg,
		"build_ms": build_ms, "warmup_wall_ms": warm_ms,
		"ticks_advanced": end_abs - start_abs, "measured_ticks": measured_ticks, "tick_semantics": tick_semantics,
		"timing_tick_ms": timing, "timing_game_second_ms": buckets, "budget": budget,
		"worst_tick_ms": float(worst_tick_us) / 1000.0, "worst_tick_idx": worst_tick_idx,
		"worst_tick_phases_ms": worst_tick_phases, "slow_ticks": slow_ticks,
		"phase_total_ms": phase_ms,
		"counts": counts, "segments": segments, "save_load": save_load, "courier_dispatches": courier_dispatches,
		"state_digest": _state_digest(s),
		"godot_static_mem_mb": mem_static, "godot_static_mem_peak_mb": mem_static_peak,
		"signal_profile": signal_profile,
		"realtime_frames": realtime_frames,
		"realtime_info": realtime_info,
		"hot_profile": _PerfProbe.to_dict() if hot_profile_enabled else {},
		"error": advance_failed,
	}
	print("RPG_WORLD_PATH_BENCH ", JSON.stringify(result))
	RpgSession.set_process(false)
	RpgSession.leave_net_room("bench_done")
	RpgSession.reset()
	quit(0 if advance_failed.is_empty() else 1)

func _summarize_us(values: Array[int]) -> Dictionary:
	if values.is_empty():
		return {"count": 0, "mean": 0.0, "median": 0.0, "p95": 0.0, "p99": 0.0, "max": 0.0}
	var arr: Array = []
	var sum := 0.0
	for v in values:
		arr.append(float(v) / 1000.0)
		sum += float(v) / 1000.0
	arr.sort()
	var n := arr.size()
	var idx := func(p: float) -> int:
		var i := int(ceil(p * float(n))) - 1
		return clampi(i, 0, n - 1)
	return {"count": n, "mean": sum / float(n), "median": arr[idx.call(0.5)], "p95": arr[idx.call(0.95)],
		"p99": arr[idx.call(0.99)], "max": arr[n - 1]}

func _collect_counts(s: UniverseState, ground: GravityWellGround, fixture: Dictionary) -> Dictionary:
	var native: bool = s.world != null and s.world.native_available()
	var sim: Variant = s.world.native_simulation() if native else null
	var native_ships := 0
	var native_persons := 0
	var native_wells := s.wells.size()
	var layers := [0, 0, 0, 0]
	var report: Dictionary = s.world.last_report() if s.world != null else {}
	var work: Dictionary = report.get("work", {}) if report.get("work", null) is Dictionary else {}
	if sim != null:
		var n_ships: Variant = sim.get("ship_count") if false else null
		# 通过快照文本统计真实原生对象数（只读，不额外修改状态）。
		var snap: Dictionary = sim.snapshot() if sim.has_method("snapshot") else {}
		var text: String = String(snap.get("data", ""))
		native_ships = _count_snapshot_tag(text, "K ")
		native_persons = _count_snapshot_tag(text, "P ")
		for wid in s.wells.keys():
			var info: Dictionary = sim.well_info(int(s.world.well_native_id(wid)))
			var layer := int(info.get("layer", -1))
			if layer >= 0 and layer <= 3:
				layers[layer] += 1
	var battle_service: Variant = ground.battle_service()
	var host_count := int(battle_service.host_count()) if battle_service != null and battle_service.has_method("host_count") else 0
	var host_ships := 0
	var host_layer := -1
	if ground._battle_host != null:
		host_ships = ground._battle_host.ships().size()
		host_layer = int(ground._battle_host.layer)
	var bridge_stats := {}
	if battle_service != null and battle_service.has_method("world_bridge"):
		var bridge: Variant = battle_service.world_bridge()
		if bridge != null and bridge.get("stats") is Dictionary:
			bridge_stats = (bridge.stats as Dictionary).duplicate(true)
	var ship_by_well := {}
	var deliveries := 0
	var losses := 0
	var delivered_qty := 0
	var lost_qty := 0
	for cid in s.economy.fleet.ships:
		var c: ConvoyState = s.economy.fleet.ships[cid]
		if c != null:
			var wn := String(c.well)
			ship_by_well[wn] = int(ship_by_well.get(wn, 0)) + 1
			for h: Variant in c.history:
				if not (h is Dictionary):
					continue
				var row: Dictionary = h
				if bool(row.get("loss", false)):
					losses += 1
					lost_qty += int(row.get("qty", 0))
				else:
					deliveries += 1
					delivered_qty += int(row.get("qty", 0))
	var attack_cases := 0
	if s.defense != null and s.defense.has_method("attack_cases_for"):
		attack_cases = (s.defense.attack_cases_for() as Array).size()
	var hot_rows: Array = []
	for wn in ship_by_well:
		hot_rows.append([wn, int(ship_by_well[wn])])
	hot_rows.sort_custom(func(a: Array, b: Array) -> bool:
		if int(a[1]) != int(b[1]):
			return int(a[1]) > int(b[1])
		return String(a[0]) < String(b[0]))
	if hot_rows.size() > 8:
		hot_rows.resize(8)
	var native_well_rows: Array = []
	if sim != null:
		for wid in s.wells.keys():
			var wi: Dictionary = sim.well_info(int(s.world.well_native_id(wid)))
			if wi.is_empty():
				continue
			var sc := int(wi.get("ship_count", 0))
			if sc > 0:
				native_well_rows.append([String(wid), sc, int(wi.get("layer", -1)), int(wi.get("player_count", 0))])
	native_well_rows.sort_custom(func(a: Array, b: Array) -> bool:
		if int(a[1]) != int(b[1]):
			return int(a[1]) > int(b[1])
		return String(a[0]) < String(b[0]))
	if native_well_rows.size() > 8:
		native_well_rows.resize(8)
	var host_rows: Array = []
	var active_host_rows: Array = []
	if battle_service != null and battle_service.has_method("host_ids"):
		for raw_well in battle_service.host_ids():
			var hnode: Variant = battle_service.get_host(StringName(String(raw_well))) if battle_service.has_method("get_host") else null
			if hnode != null and is_instance_valid(hnode):
				var hrow: Array = [String(raw_well), int(hnode.layer), int(hnode.ships().size()), bool(hnode.observed)]
				host_rows.append(hrow)
				if int(hnode.layer) <= 2:
					active_host_rows.append(hrow)
	var host_sort := func(a: Array, b: Array) -> bool:
		if int(a[2]) != int(b[2]):
			return int(a[2]) > int(b[2])
		return String(a[0]) < String(b[0])
	host_rows.sort_custom(host_sort)
	active_host_rows.sort_custom(host_sort)
	if host_rows.size() > 8:
		host_rows.resize(8)
	if active_host_rows.size() > 8:
		active_host_rows.resize(8)
	return {
		"active_well_ids": fixture.get("active_well_ids", []),
		"requested_active_wells": int(fixture.get("active_well_ids", []).size()),
		"cargo_deliveries": deliveries, "cargo_losses": losses,
		"cargo_delivered_qty": delivered_qty, "cargo_lost_qty": lost_qty,
		"attack_cases": attack_cases,
		"native_well_hotspot_top": native_well_rows, "physical_host_rows": host_rows,
		"active_physical_hosts": active_host_rows.size(), "active_host_rows": active_host_rows,
		"wells_total": s.wells.size(), "wells_by_native_layer": layers,
		"hotspot_top_wells": hot_rows,
		"people_total": s.people.size(), "people_native": native_persons,
		"convoys": s.economy.fleet.ships.size(), "defense_ships": s.defense.ships.size(),
		"player_ships": 1, "ships_total_managed": s.economy.fleet.ships.size() + s.defense.ships.size() + 1,
		"native_ships": native_ships, "native_persons": native_persons,
		"physical_hosts": host_count, "physical_host_ships": host_ships, "foreground_layer": host_layer,
		"bridge_stats": bridge_stats,
		"native_work": work, "native_report_status": int(report.get("status", -1)),
		"native_report_to_tick": int(report.get("to_tick", -1)),
		"fixture_new_convoys": int(fixture.get("new_convoys", 0)),
	}

func _count_snapshot_tag(text: String, prefix: String) -> int:
	var count := 0
	for line in text.split("\n"):
		if line.begins_with(prefix):
			count += 1
	return count

func _measure_save_load(s: UniverseState, cfg: Dictionary) -> Dictionary:
	var out := {"ok": false}
	var static_before := Performance.get_monitor(Performance.MEMORY_STATIC) / (1024.0 * 1024.0) if Performance.get_monitor(Performance.MEMORY_STATIC) >= 0.0 else 0.0
	var t0 := Time.get_ticks_usec()
	var snap: Dictionary = RpgSaveStore.snapshot(s)
	out["snapshot_ms"] = float(Time.get_ticks_usec() - t0) / 1000.0
	var static_after_snap := Performance.get_monitor(Performance.MEMORY_STATIC) / (1024.0 * 1024.0) if Performance.get_monitor(Performance.MEMORY_STATIC) >= 0.0 else 0.0
	out["godot_static_before_snapshot_mb"] = static_before
	out["godot_static_after_snapshot_mb"] = static_after_snap
	if not bool(snap.get("ok", false)):
		out["snapshot_error"] = String(snap.get("reason", "snapshot_failed"))
		return out
	out["ok"] = true
	var payload: Dictionary = snap.data
	var bytes: PackedByteArray = var_to_bytes(payload)
	out["snapshot_bytes"] = bytes.size()
	var t1 := Time.get_ticks_usec()
	var full: Dictionary = RpgSaveStore.from_snapshot(bytes_to_var(bytes))
	out["full_restore_ms"] = float(Time.get_ticks_usec() - t1) / 1000.0
	var static_after_restore := Performance.get_monitor(Performance.MEMORY_STATIC) / (1024.0 * 1024.0) if Performance.get_monitor(Performance.MEMORY_STATIC) >= 0.0 else 0.0
	out["godot_static_after_restore_mb"] = static_after_restore
	out["godot_static_peak_save_load_mb"] = maxf(maxf(static_before, static_after_snap), static_after_restore)
	out["full_restore_ok"] = bool(full.get("ok", false))
	if not bool(full.get("ok", false)):
		out["full_restore_reason"] = String(full.get("reason", ""))
	else:
		var loaded: UniverseState = full.state
		out["full_loaded_tick"] = int(loaded.absolute_tick())
		out["full_world_snapshot_match"] = loaded.world != null and s.world != null and loaded.world.snapshot() == s.world.snapshot()
		# 读档后持续续跑 60 tick（1 游戏秒，显式作为续跑校验，不等同于长跑）。
		var resume_ticks := 60
		var before_tick := int(loaded.absolute_tick())
		var resume_start := Time.get_ticks_usec()
		for ri in resume_ticks:
			loaded.advance_time(1.0 / 60.0)
		out["full_resume_ms"] = float(Time.get_ticks_usec() - resume_start) / 1000.0
		out["full_resume_ticks"] = resume_ticks
		out["full_resume_tick_ok"] = int(loaded.absolute_tick()) == before_tick + resume_ticks
		out["full_resume_validation"] = RpgSaveValidation.check(loaded)
		out["full_resume_digest"] = _state_digest(loaded)
	# 官方目录只有 10 个已署名井：>10 井压测夹具的完整存档需按真实图/世界/服务记录恢复路径验证，
	# 不改动生产 RpgSaveStore 的目录校验；此处在等价的 200 井新实例上执行同一解码/恢复步骤。
	if not bool(full.get("ok", false)) and int(cfg.wells) > 10:
		var cand_start := Time.get_ticks_usec()
		var fixture2 := _build_fixture(cfg)
		var candidate: UniverseState = fixture2.state
		out["partial_candidate_build_ms"] = float(Time.get_ticks_usec() - cand_start) / 1000.0
		var t2 := Time.get_ticks_usec()
		var codec := RpgSaveGraph.new()
		var decoded: Variant = codec.decode(payload.state, candidate)
		var ok: bool = decoded == candidate and codec.error.is_empty()
		var err := ""
		if not ok:
			err = "graph:" + codec.error
		if ok:
			ok = RpgSaveWorld.restore(candidate, payload.world) and RpgSaveWorld.restore_assets(candidate, payload.fitting)
			if not ok:
				err = "world_or_assets"
		if ok:
			ok = candidate.restore_pending_services(codec)
			if not ok:
				err = "pending_services"
		if ok:
			candidate.camera_zoom = float(payload.get("camera_zoom", candidate.camera_zoom))
			candidate.bind_clock()
			candidate.economy.rng.seed = int(payload.rng_seed)
			candidate.economy.rng.state = int(payload.rng_state)
			ok = candidate.knowledge().bookmarks.restore(payload.favorites, payload.recent)
			if not ok:
				err = "bookmarks"
		if ok:
			var issue: String = RpgSaveValidation.check(candidate)
			if not issue.is_empty():
				ok = false
				err = "validation:" + issue
		out["partial_restore_ms"] = float(Time.get_ticks_usec() - t2) / 1000.0
		var static_after_partial := Performance.get_monitor(Performance.MEMORY_STATIC) / (1024.0 * 1024.0) if Performance.get_monitor(Performance.MEMORY_STATIC) >= 0.0 else 0.0
		out["godot_static_after_restore_mb"] = maxf(float(out.get("godot_static_after_restore_mb", 0.0)), static_after_partial)
		out["godot_static_peak_save_load_mb"] = maxf(maxf(float(out.get("godot_static_peak_save_load_mb", 0.0)), static_after_partial), maxf(static_before, static_after_snap))
		out["partial_restore_ok"] = ok
		if not ok:
			out["partial_restore_error"] = err
		else:
			out["partial_loaded_tick"] = int(candidate.absolute_tick())
			out["partial_world_snapshot_match"] = candidate.world != null and s.world != null and candidate.world.snapshot() == s.world.snapshot()
			var resume_ticks2 := 60
			var before_tick2 := int(candidate.absolute_tick())
			var resume_start2 := Time.get_ticks_usec()
			for ri2 in resume_ticks2:
				candidate.advance_time(1.0 / 60.0)
			out["partial_resume_ms"] = float(Time.get_ticks_usec() - resume_start2) / 1000.0
			out["partial_resume_ticks"] = resume_ticks2
			out["partial_resume_tick_ok"] = int(candidate.absolute_tick()) == before_tick2 + resume_ticks2
			out["partial_resume_validation"] = RpgSaveValidation.check(candidate)
			out["partial_resume_digest"] = _state_digest(candidate)
	# 原生世界快照单独计时（只读，不推进）。
	if s.world != null and s.world.native_available():
		var sim: Variant = s.world.native_simulation()
		var tw0 := Time.get_ticks_usec()
		var wsnap: Dictionary = s.world.snapshot()
		out["world_snapshot_ms"] = float(Time.get_ticks_usec() - tw0) / 1000.0
		out["world_snapshot_native_bytes"] = int((wsnap.get("native", {}) as Dictionary).get("size", 0)) if wsnap.get("native", null) is Dictionary else 0
		if sim != null and ClassDB.class_exists(&"NativeWorldSimulation"):
			var nat: Dictionary = wsnap.get("native", {}) if wsnap.get("native", null) is Dictionary else {}
			var fresh_sim: Variant = ClassDB.instantiate(&"NativeWorldSimulation")
			var tw1 := Time.get_ticks_usec()
			var wok: bool = fresh_sim != null and bool(fresh_sim.restore(nat))
			out["native_restore_ms"] = float(Time.get_ticks_usec() - tw1) / 1000.0
			out["native_restore_ok"] = wok
	return out

func _probe_segments(s: UniverseState, ground: GravityWellGround, iterations: int) -> Dictionary:
	var out := {}
	var methods := ["_sync_player_space", "_sync_convoys", "_sync_authored_persons", "_sync_defense", "_sync_hostility", "_post_sync_convoys"]
	var args := {
		"_sync_player_space": [s],
		"_sync_convoys": [s, true],
		"_sync_authored_persons": [s],
		"_sync_defense": [s],
		"_sync_hostility": [s],
		"_post_sync_convoys": [s, int(s.absolute_tick())],
	}
	for name in methods:
		if not s.world.has_method(name):
			continue
		var times: Array[int] = []
		for i in iterations:
			var t0 := Time.get_ticks_usec()
			s.world.callv(name, args[name])
			times.append(Time.get_ticks_usec() - t0)
		out[name] = _summarize_us(times)
	# 原生绑定全井信息/快照读取基线（只读，不推进）。
	var sim: Variant = s.world.native_simulation()
	if sim != null:
		var t0 := Time.get_ticks_usec()
		var snap_dict: Dictionary = sim.snapshot()
		var snap_text: String = String(snap_dict.get("data", ""))
		out["native_snapshot_bytes"] = snap_text.length()
		out["native_snapshot_ms"] = float(Time.get_ticks_usec() - t0) / 1000.0
	# 战斗宿主/世界桥分段（同 tick 重复调用路径与 scene_physics 一致；只读/稳定态）。
	var service: Variant = ground.battle_service()
	if service != null:
		var tick := int(s.absolute_tick())
		var bridge: Variant = service.world_bridge() if service.has_method("world_bridge") else null
		if bridge != null:
			var bt: Array[int] = []
			for i in iterations:
				var t0 := Time.get_ticks_usec()
				bridge.call("sync_before_tick", s, tick)
				bt.append(Time.get_ticks_usec() - t0)
			out["bridge_sync_before_tick"] = _summarize_us(bt)
			bt = []
			for i in iterations:
				var t0 := Time.get_ticks_usec()
				bridge.call("sync_after_tick", s, tick)
				bt.append(Time.get_ticks_usec() - t0)
			out["bridge_sync_after_tick"] = _summarize_us(bt)
		if service.has_method("advance_hosts_to"):
			var ht: Array[int] = []
			for i in iterations:
				var t0 := Time.get_ticks_usec()
				service.call("advance_hosts_to", tick)
				ht.append(Time.get_ticks_usec() - t0)
			out["battle_advance_hosts_same_tick"] = _summarize_us(ht)
		if service.has_method("advance_clock"):
			var ct: Array[int] = []
			for i in iterations:
				var t0 := Time.get_ticks_usec()
				service.call("advance_clock", s, tick)
				ct.append(Time.get_ticks_usec() - t0)
			out["battle_advance_clock_same_tick"] = _summarize_us(ct)
	return out
