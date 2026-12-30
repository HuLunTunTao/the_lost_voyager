extends "res://scripts/test/counted_check_tree.gd"

## 海盗与犯罪组织生命周期回归：区域池与入档来源、观测/冷却/无来源约束、跨井移动与清剿不复用、
## 犯罪组织三态与覆灭三条件、在修/在建/受雇资产、覆灭事务与旧事件重放、快照恢复一致性。
const Support := preload("res://scripts/test/defense_test_support.gd")
const Defense := preload("res://scripts/rpg/rpg_defense.gd")

func _run() -> void:
	_pirate_spawn_rules()
	_pirate_raid_clear_and_cross_well()
	_criminal_default_chain()
	_criminal_work_funds_and_assets()
	_snapshot_and_restore()
	done("defense_world")

func _fresh(protected: Array = [], versions: Dictionary = {}) -> Dictionary:
	return Support.new_world(protected, versions)

func _pirate_spawn_rules() -> void:
	var w := _fresh()
	var s: UniverseState = w.s
	var d: Defense = w.d
	var pools := d.pirate_pools()
	check(pools.size() == 4 and pools[0].well == &"ember_gate" and pools[0].active == 0, "海盗区域池按井登记（4 个来源区，初始无活跃团伙）")
	# 观测井内不凭空生成。
	d.set_observer(s, &"player", &"shattered_rim")
	var blocked := d.register_pirate(s, &"auto", &"shattered_rim")
	check(not bool(blocked.ok) and blocked.code == "no_source" and int(d.pirate_metrics().skipped_observed) >= 1, "观测井内不生成海盗并记录跳过原因")
	check(d.pirate_crews(true).is_empty() and d.pirate_metrics().active_crews == 0, "被观测约束拦截后没有海盗入档")
	d.clear_observer(s, &"player")
	# 显式招募入档：消耗区域池资源并留下可追溯整备记录。
	var spawn := d.register_pirate(s, &"recruit", &"shattered_rim")
	check(bool(spawn.ok) and spawn.event == &"recruit" and spawn.org_id == &"pirate_1", "显式招募事件建档 pirate_1")
	var record: Dictionary = spawn.record
	check(int(record.tick) == 0 and record.well == &"shattered_rim" and String(record.reason).contains("据点招募") and int(record.crew_cost) == 4 and int(record.funds_cost) == 150, "入档记录含来源、消耗与原因")
	check(d.orgs.has(&"pirate_1") and d.orgs.pirate_1.kind == &"pirate" and d.pirate_crews(true).size() == 1, "海盗团登记为独立组织")
	var pool: Dictionary = d.pirate_pools()[2]
	check(pool.well == &"shattered_rim" and int(pool.crew) == 4 and int(pool.hulls) == 2 and int(pool.funds) == 270, "招募扣除区域池船员/旧船/资金")
	check(d.pirate_crews()[0].state == &"outfitting" and d.ships.has(&"pirate_ship_1"), "新团伙先整备并有独立持久舰 ID")
	check(d.can_fire(s, &"pirate_1", &"stlg", &"shattered_rim", {"target_class": &"merchant"}) and not d.can_fire(s, &"pirate_1", &"crimson_chain", &"shattered_rim", {"manual": true}), "新海盗可劫掠商船但与受保护犯罪组织双向互不攻击")
	# 整备完成后沿实际航路活动；跨井可移动且不瞬移。
	d.advance(s, 359)
	check(d.pirate_crews()[0].state == &"outfitting", "整备期未满保持 outfitting")
	d.advance(s, 360)
	check(d.pirate_crews()[0].state == &"patrolling", "整备完成后转为 patrolling")
	var move := d.issue_order(s, &"system", &"pirate_1", {"kind": &"patrol", "well": &"qiming_hub", "ships": [&"pirate_ship_1"], "duration_ticks": 120}, {"system": true})
	check(bool(move.ok), "海盗团可从碎星边缘跨井活动")
	check(d.ships.pirate_ship_1.state == &"transit" and d.ships.pirate_ship_1.well == &"shattered_rim", "跨井只进入航道，不立刻改位置")
	d.advance(s, 539)
	check(d.ships.pirate_ship_1.state == &"transit" and d.ships.pirate_ship_1.well == &"shattered_rim", "跃迁/航程中仍在原井名单（不提前出现于目的井）")
	d.advance(s, 540)
	check(d.ships.pirate_ship_1.well == &"qiming_hub" and d.ships.pirate_ship_1.state == &"space", "抵达目的井后才出现在 qiming_hub（1 跳 180 tick 后抵达）")
	# 活跃上限：shattered_rim cap=2；达到上限后不再建档。
	var second_crew := d.register_pirate(s, &"recruit", &"shattered_rim")
	check(bool(second_crew.ok) and second_crew.org_id == &"pirate_2", "区域池余量足够时第二支团伙可建档")
	var cap_block := d.register_pirate(s, &"auto", &"shattered_rim")
	check(not bool(cap_block.ok) and int(d.pirate_pools()[2].active) == 2 and d.pirate_crews(true).size() == 2, "活跃上限内不再生成第三支团伙")
	# 自动复核 tick 生成：新局到 719 无海盗，到 720 按分数从 ember_gate 外域入境。
	var w2 := _fresh()
	var s2: UniverseState = w2.s
	var d2: Defense = w2.d
	d2.advance(s2, 719)
	check(d2.pirate_crews().is_empty(), "复核 tick 之前不自动生成海盗")
	d2.advance(s2, 720)
	var auto_crews := d2.pirate_crews(true)
	check(auto_crews.size() == 1 and auto_crews[0].event == &"entry" and auto_crews[0].well == &"shattered_rim", "复核 tick 自动选择评分最高的来源（边界外域入境 shattered_rim）")
	check(String(auto_crews[0].record[0].reason).contains("外域入境") and float(auto_crews[0].record[0].score) > 0.0, "自动建档记录来源评分与原因")
	# 无可用来源时长期安全：清空所有池后不再生成。
	for well_id in d2.pirates.pools:
		d2.pirates.pools[well_id].crew = 0
		d2.pirates.pools[well_id].hulls = 0
		d2.pirates.pools[well_id].funds = 0
		d2.pirates.pools[well_id].active_cap = 0
	d2.note_route_cleared(s2, &"ember_gate", 720)
	var none := d2.register_pirate(s2, &"auto", &"glass_shoal")
	check(not bool(none.ok) and none.code == "no_source" and none.reason.contains("无可用来源"), "没有可用来源时保持安全，不凭空补齐")
	# 拆分：母团有足够实力且区域池有余量时产生分裂团。
	var w3 := _fresh()
	var s3: UniverseState = w3.s
	var d3: Defense = w3.d
	var parent := d3.register_pirate(s3, &"recruit", &"shattered_rim")
	check(bool(parent.ok), "夹具：先建立母团")
	d3.pirates.crews[parent.org_id].strength = 2
	d3.pirates.crews[parent.org_id].loot = 40
	d3.pirates.pools[&"shattered_rim"].cooldown_until = 0
	d3.pirates.pools[&"shattered_rim"].crew = 8
	d3.pirates.pools[&"shattered_rim"].funds = 300
	var split := d3.register_pirate(s3, &"split", &"shattered_rim")
	check(bool(split.ok) and split.event == &"split" and split.org_id != parent.org_id, "分裂事件产生新 ID 团伙")
	check(String(split.record.reason).contains("分裂") and int(split.record.parent_share) == 20 and d3.pirate_crews()[0].loot == 20, "分裂转移半数赃物并记录母团")
	check(int(d3.pirates.crews[parent.org_id].strength) == 1 and int(d3.pirate_crews()[0].strength) == 1, "分裂后母团与子团各保留 1 艘")

func _pirate_raid_clear_and_cross_well() -> void:
	var w := _fresh([&"qiming_hub"])
	var s: UniverseState = w.s
	var d: Defense = w.d
	var spawn := d.register_pirate(s, &"recruit", &"shattered_rim")
	var pirate_id: StringName = spawn.org_id
	check(bool(spawn.ok), "夹具：海盗团建档")
	# 真实劫掠链：海盗击中商船 → 船东必响应 + 当地政府按事发井政策裁决；劫货累计升级并转化为海盗赃物。
	var hit := d.report_attack(s, {"attacker": pirate_id, "ship": &"pirate_ship_1", "target": &"rim", "well": &"shattered_rim",
		"tick": 400, "event": 1, "kind": &"hit", "damage": 30})
	check(bool(hit.ok) and bool(hit.opened), "海盗袭击商船同样走袭商案件链")
	check(int(hit.observer_deltas.get(&"shattered_freeport", 0)) == -12 and not bool(hit.government_response.applicable), "企业治权井只扣船东关系，无政府保护贸易处罚")
	check(bool(hit.victim_response.dispatched) and Array(hit.victim_response.ships).size() >= 1 and String(hit.victim_response.ships[0]).begins_with("freeport_guard"), "碎星货运的所属警备队立即响应并生成反击军令")
	var loot := d.report_attack(s, {"attacker": pirate_id, "target": &"rim", "well": &"shattered_rim", "tick": 430,
		"event": 2, "kind": &"loot", "qty": 2})
	check(bool(loot.ok) and int(loot.observer_deltas.get(&"shattered_freeport", 0)) == -4, "劫货补扣船东关系至 -16")
	check(d.pirate_crews()[0].state == &"raiding" and int(d.pirate_crews()[0].loot) == 20, "赃物随海盗团伙移动并计入其记录（2 箱×10）")
	check(int(d.pirate_pools()[2].recent_gain) == 2, "区域池记录近期劫掠收益")
	# 清剿：原团伙永久失能，舰船损失，区域进入冷却，不复活原 ID，也不立即补刷。
	var cleared_tick := 1000
	var cleared := d.record_pirate_cleared(s, pirate_id, &"player", cleared_tick)
	check(bool(cleared.ok) and int(cleared.cooldown_until) == 4600, "清剿记录 3600 tick 冷却")
	check(d.pirate_crews()[0].state == &"defeated" and d.orgs[pirate_id].status == &"defeated" and d.ships.pirate_ship_1.state == &"lost", "清剿后团伙/组织/舰船均标记失能")
	check(d.orders_for(pirate_id, true).all(func(o: Dictionary) -> bool: return o.state == &"failed"), "清剿撤销该团伙未完成军令")
	var again := d.register_pirate(s, &"auto", &"shattered_rim")
	check(not bool(again.ok) and int(d.pirate_metrics().skipped_cooldown) >= 1, "清剿冷却期内同区域不补齐海盗")
	d.note_route_cleared(s, &"glass_shoal", 1050)
	check(int(d.pirate_pools()[1].cleared_until) == 4650, "刚清剿的航线/井按 tick 进入冷却")
	d.advance(s, 4600)
	var reborn: Array = d.pirate_crews(true).filter(func(c: Dictionary) -> bool: return c.source == &"shattered_rim")
	check(not reborn.is_empty() and reborn.all(func(c: Dictionary) -> bool: return c.org != pirate_id), "冷却期满后复核自动产生新 ID 团伙，原团伙不复活")
	check(d.pirates.crews[pirate_id].state == &"defeated" and d.pirates.crews[pirate_id].loot == 20, "原团伙保持失能与历史赃物记录")
	check(d.pirate_metrics().spawned >= 2 and d.pirate_metrics().cleared == 1, "清剿与新建指标分开统计")
	check(d.pirate_metrics().last_cleared_tick == cleared_tick, "指标记录最近清剿 tick 以观察恢复时间")

func _new_criminal_fixture(d: Defense, s: UniverseState, id: StringName, extra: Dictionary = {}) -> Dictionary:
	var data := {"id": id, "title": "测试犯罪团伙", "funds": 300, "home_well": &"glass_shoal", "protected": true,
		"strongholds": [{"id": &"hold_one", "title": "一号据点", "well": &"glass_shoal"}],
		"channels": [{"id": &"chan_one", "title": "招募线", "kind": &"recruit"}],
		"squads": [{"id": &"sq_field", "title": "外派队", "state": &"deployed", "ships": [
			{"id": &"fixture_ship_field", "well": &"glass_shoal", "hp": 140}]}],
		"assets": []}
	data.merge(extra, true)
	return d.register_criminal_org(s, data)

func _criminal_default_chain() -> void:
	var w := _fresh()
	var s: UniverseState = w.s
	var d: Defense = w.d
	var cid := &"crimson_chain"
	check(d.criminal_orgs() == [cid] and d.criminal_org(cid).title == "赤链会", "默认具名犯罪组织赤链会建档")
	var check0 := d.collapse_check(s, cid)
	check(not bool(check0.ready) and check0.status == &"active", "初始赤链会不满足覆灭条件")
	check(not bool(check0.conditions.strongholds_closed) and not bool(check0.conditions.channels_cut) and not bool(check0.conditions.squads_incapable), "三条件初始均未满足")
	check(check0.blocking.size() == 3 and check0.blocking.any(func(b: Dictionary) -> bool: return b.type == &"work"), "外派/待命编队与在修订单都计入阻止项")
	# 只击毁一支编队或首领不触发覆灭。
	check(bool(d.set_squad_state(s, cid, &"chain_first", &"destroyed", {}, 1).ok), "击毁赤链一队")
	check(d.criminal_org(cid).status == &"active" and not bool(d.collapse_check(s, cid).ready), "击毁一支舰队不触发衰弱或覆灭")
	check(bool(d.collapse_org(s, &"player", cid).ok) == false, "条件未齐时手动覆灭被拒")
	# 旧招募事件按版本执行一次；开放渠道与据点存在时可补员。
	var recruited := d.apply_criminal_recruit(s, cid, 1)
	check(bool(recruited.ok) and int(d.criminal_org(cid).funds) == 360, "开放渠道且资金充足时旧招募事件生效一次")
	check(not bool(d.apply_criminal_recruit(s, cid, 0).ok) and d.apply_criminal_recruit(s, cid, 0).code == "stale_version", "版本过期的招募事件被拒")
	check(not bool(d.apply_criminal_recruit(s, &"pirate_1", 1).ok), "未知组织招募事件被拒")
	# 三条件逐项落实。
	check(bool(d.disable_stronghold(s, cid, &"red_anchor", &"player", 2, &"occupied").ok) and d.criminal_org(cid).status == &"active", "占领赤锚坞（尚有另一据点，未衰弱）")
	var dup_close := d.disable_stronghold(s, cid, &"red_anchor", &"player", 2, &"disabled")
	check(not bool(dup_close.ok) and dup_close.code == "already_closed", "重复关闭据点被拒")
	check(bool(d.disable_stronghold(s, cid, &"glass_cache", &"player", 3).ok) and d.criminal_org(cid).status == &"weakened", "全部据点关闭后进入衰弱")
	check(bool(d.cut_channel(s, cid, &"dock_recruits", &"player", 4).ok), "切断招募渠道")
	check(bool(d.cut_channel(s, cid, &"smuggler_run", &"player", 4).ok), "切断补给线")
	var still := d.collapse_check(s, cid)
	check(not bool(still.ready) and bool(still.conditions.strongholds_closed) and bool(still.conditions.channels_cut) and not bool(still.conditions.squads_incapable), "据点与渠道均断后，剩余可战编队仍阻止覆灭")
	# 覆灭事务：先撤销未执行军令，再让最后一个可战编队投降 → 提交终局。
	var standing := d.issue_order(s, &"system", cid, {"kind": &"patrol", "well": &"glass_shoal", "ships": [&"chain_d"], "duration_ticks": 600}, {"system": true})
	check(bool(standing.ok), "覆灭前残存编队仍可接受军令")
	check(bool(d.set_squad_state(s, cid, StringName(recruited.squad_id), &"destroyed", {}, 4).ok), "新募编队被击毁")
	var final_step := d.set_squad_state(s, cid, &"chain_second", &"surrendered", {}, 5)
	check(bool(final_step.ok) and bool(final_step.check.collapsed), "最后可战编队投降后三条件同时满足并提交覆灭")
	var org := d.criminal_org(cid)
	check(org.status == &"collapsed" and int(org.version) == 2 and int(org.collapsed_tick) == 5, "组织状态 collapsed、版本 +1、记录覆灭 tick")
	var log_rows: Array = d.criminals.collapse_log
	check(log_rows.size() == 1 and log_rows[0].org == cid and log_rows[0].captor == &"" and int(log_rows[0].version_before) == 1, "终局记录写入 collapse_log 且保留历史 ID")
	var record: Dictionary = log_rows[0]
	check(record.basis.strongholds_closed and record.basis.channels_cut and record.basis.squads_incapable, "覆灭记录包含三条件依据")
	check(int(record.loot) == 360 and int(record.surrendered_squads) >= 2, "覆灭事务处理托管资金与投降编队")
	check(d.order(int(standing.order_id)).state == &"failed" and d.order(int(standing.order_id)).fail_reason.contains("组织覆灭"), "覆灭撤销未执行军令并写入原因")
	check(d.ships.chain_c.state == &"surrender" and d.ships.chain_d.state == &"surrender", "投降舰保留在册并标记 surrender，不凭空消失")
	check(d.orders_for(cid, true).all(func(o: Dictionary) -> bool: return o.state == &"failed"), "旧队列全部失败")
	# 旧事件/旧队列/旧授权在覆灭后无效。
	check(not bool(d.apply_criminal_recruit(s, cid, 1).ok) and d.apply_criminal_recruit(s, cid, 1).code == "collapsed", "终局后重放旧招募事件无效")
	check(not bool(d.apply_criminal_recruit(s, cid, 2).ok), "终局后版本 2 招募事件同样无效")
	check(not bool(d.disable_stronghold(s, cid, &"red_anchor", &"player", 6).ok), "覆灭后不能继续操作据点")
	check(not bool(d.issue_order(s, &"system", cid, {"kind": &"patrol", "well": &"glass_shoal", "ships": [&"chain_d"]}, {"system": true}).ok), "覆灭组织不能接收新军令")
	check(not bool(d.register_criminal_org(s, {"id": cid, "title": "复刻" }).ok), "普通登记渠道不能复建同一组织 ID")
	check(d.collapse_org(s, &"player", cid).code == "org_collapsed", "已覆灭组织再次覆灭返回已覆灭")
	# 情报页：残余据点、最后已知舰队、覆灭依据；未知情报不泄露坐标。
	var info := d.criminal_info(s, cid, &"player", false)
	check(info.status == &"collapsed" and info.remaining_strongholds.is_empty() and info.collapse_record.tick == 5, "情报页确认无残余据点并给出覆灭依据")
	check(info.fleets.size() > 0 and info.fleets.all(func(f: Dictionary) -> bool: return not bool(f.known) and f.well_label == "未知" and f.well == &""), "非成员查看最后已知舰队坐标被隐去（显示未知）")
	var revealed := d.criminal_info(s, cid, &"player", true)
	check(revealed.fleets.any(func(f: Dictionary) -> bool: return bool(f.known) and f.well == &"shattered_rim"), "获准查看时显示赤链会据点所在井坐标")
	# 与海盗的互不攻击协定仍然存在且不影响其他地区。
	check(d.pirate_pools().size() == 4 and d.orgs.has(&"crimson_chain") and d.orgs.crimson_chain.status == &"collapsed", "覆灭后其他地区仍可产生新流动海盗，历史组织 ID 保留")
	var new_criminal := _new_criminal_fixture(d, s, &"second_ring")
	check(bool(new_criminal.ok), "其他具名犯罪组织仍可正常登记")
	var pirates_after := d.register_pirate(s, &"recruit", &"shattered_rim")
	check(bool(pirates_after.ok) and not d.can_fire(s, pirates_after.org_id, &"second_ring", &"shattered_rim", {"manual": true}), "新海盗团与新犯罪组织自动写入互不攻击硬禁令")

func _criminal_work_funds_and_assets() -> void:
	# 在修/在建：只有确实能恢复战力（will_restore + funded + 基地有效 + 未过处置期限）才阻止终局。
	var w := _fresh()
	var s: UniverseState = w.s
	var d: Defense = w.d
	var rid := &"repair_ring"
	var reg := _new_criminal_fixture(d, s, rid, {
		"squads": [
			{"id": &"sq_dock", "title": "船坞维修队", "state": &"repairing", "ships": [{"id": &"fixture_ship_dock", "well": &"glass_shoal", "hp": 50}],
				"work": {"kind": &"repair", "funded": true, "facility_ok": true, "will_restore": true, "base": &"", "grace_until": -1}},
			{"id": &"sq_mercenary", "title": "受雇舰队", "state": &"transit", "ships": [{"id": &"fixture_ship_hire", "well": &"glass_shoal", "hp": 140}]},
		],
		"assets": [{"id": &"hired_warship", "title": "受雇战舰", "kind": &"warship", "combat_capable": true, "state": &"active", "until_tick": -1}],
	})
	check(bool(reg.ok), "登记带在修/外派/受雇资产的犯罪组织")
	check(bool(d.disable_stronghold(s, rid, &"hold_one", &"player", 10, &"occupied").ok), "占领唯一据点")
	var weakened := d.criminal_org(rid)
	check(weakened.status == &"weakened", "据点关闭但仍有可战/在修/受雇资产时进入衰弱")
	check(bool(d.cut_channel(s, rid, &"chan_one", &"player", 10).ok), "切断唯一渠道")
	var c1 := d.collapse_check(s, rid)
	check(not bool(c1.ready) and c1.blocking.size() == 3, "在修队、跃迁队与受雇资产三项共同阻止终局")
	check(c1.blocking.any(func(b: Dictionary) -> bool: return b.type == &"squad" and b.id == &"sq_mercenary") and c1.blocking.any(func(b: Dictionary) -> bool: return b.type == &"asset"), "外派/跃迁与受雇资产按可战计入阻止项")
	# 失能外派队；在修队仍在（will_restore+funded）。受雇资产到期后不再阻止。
	check(bool(d.set_squad_state(s, rid, &"sq_mercenary", &"disabled", {}, 11).ok), "外派队失能")
	check(bool(d.set_org_asset(s, rid, &"hired_warship", &"expired", {}, 12).ok), "受雇资产合同到期")
	var c2 := d.collapse_check(s, rid, 12)
	check(not bool(c2.ready) and c2.blocking.size() == 1 and c2.blocking[0].type == &"work", "在修订单确实能恢复战力时独立阻止终局")
	# 失去资金：订单不再阻止终局，并限期处置/取消；三条件达成即提交覆灭。
	var funds_res := d.set_org_funds(s, rid, 0, 13)
	check(bool(funds_res.ok) and bool(funds_res.check.collapsed), "资金耗尽后在修订单失去支撑，终局提交")
	var org := d.criminal_org(rid)
	check(org.status == &"collapsed" and int(org.collapse_record.cancelled_work.size()) >= 1, "覆灭事务取消未执行的维修订单")
	check(org.squads.sq_dock.state == &"surrendered" or org.squads.sq_dock.state == &"cancelled", "在修编队不再保持可战状态")
	# 在修但 will_restore=false：从一开始就不阻止终局。
	var w2 := _fresh()
	var s2: UniverseState = w2.s
	var d2: Defense = w2.d
	var rid2 := &"scrap_ring"
	_new_criminal_fixture(d2, s2, rid2, {
		"squads": [{"id": &"sq_scrap", "title": "拆解队", "state": &"building", "ships": [{"id": &"fixture_ship_scrap", "well": &"glass_shoal", "hp": 40}],
			"work": {"kind": &"build", "funded": true, "facility_ok": true, "will_restore": false, "base": &"", "grace_until": -1}}],
	})
	d2.disable_stronghold(s2, rid2, &"hold_one", &"player", 20, &"occupied")
	var cut2 := d2.cut_channel(s2, rid2, &"chan_one", &"player", 20)
	check(bool(cut2.ok) and bool(cut2.check.collapsed), "不会恢复战力的在建订单不阻止覆灭")
	# 失去基地但仍在修：限期取消；期限未到前不阻止终局（基地已失，无法恢复战力）。
	var w3 := _fresh()
	var s3: UniverseState = w3.s
	var d3: Defense = w3.d
	var reg3 := _new_criminal_fixture(d3, s3, &"base_ring", {
		"squads": [{"id": &"sq_base", "title": "据点船坞队", "state": &"repairing", "ships": [{"id": &"fixture_ship_base", "well": &"glass_shoal", "hp": 50}],
			"work": {"kind": &"repair", "funded": true, "facility_ok": true, "will_restore": true, "base": &"hold_one", "grace_until": -1}}],
	})
	check(bool(reg3.ok), "登记带据点船坞维修单的组织")
	d3.disable_stronghold(s3, &"base_ring", &"hold_one", &"player", 30, &"occupied")
	d3.cut_channel(s3, &"base_ring", &"chan_one", &"player", 30)
	var base_check := d3.collapse_check(s3, &"base_ring", 30)
	check(bool(base_check.ready), "基地失守后在修订单不再阻止终局")
	check(d3.criminal_org(&"base_ring").status == &"collapsed", "三条件达成后提交覆灭")
	# 可战斗编队投降，仅剩在修订单且基地被关闭：先 weakened，等处置期限到期取消后才覆灭。
	var w4 := _fresh()
	var s4: UniverseState = w4.s
	var d4: Defense = w4.d
	_new_criminal_fixture(d4, s4, &"grace_ring", {
		"squads": [
			{"id": &"sq_field", "title": "外派队", "state": &"deployed", "ships": [{"id": &"fixture_ship_grace_field", "well": &"glass_shoal", "hp": 140}]},
			{"id": &"sq_grace", "title": "受援维修队", "state": &"repairing", "ships": [{"id": &"fixture_ship_grace", "well": &"glass_shoal", "hp": 50}],
				"work": {"kind": &"repair", "funded": true, "facility_ok": true, "will_restore": true, "base": &"hold_one", "grace_until": -1}},
		],
		"channels": [{"id": &"chan_one", "title": "招募线", "kind": &"recruit"}],
	})
	# 先让外派队失能，再切断渠道/据点：只留下在修订单（基地有效时阻止）；再占基地 → 不再阻止 → 覆灭。
	check(bool(d4.set_squad_state(s4, &"grace_ring", &"sq_field", &"destroyed", {}, 40).ok), "外派队被击毁")
	check(bool(d4.cut_channel(s4, &"grace_ring", &"chan_one", &"player", 40).ok), "切断渠道")
	var before_base := d4.collapse_check(s4, &"grace_ring", 40)
	check(not bool(before_base.ready) and before_base.blocking.size() == 1 and before_base.blocking[0].type == &"work", "基地完好且在修可恢复时阻止终局")
	check(bool(d4.disable_stronghold(s4, &"grace_ring", &"hold_one", &"player", 41, &"occupied").ok) and d4.criminal_org(&"grace_ring").status == &"collapsed", "基地被占后在修订单失去支撑，三条件达成即覆灭")
	check(bool(d4.register_criminal_org(s4, {"id": &"late_recruit", "title": "迟到的招募", "funds": 500, "strongholds": [], "channels": [], "squads": [], "assets": []}).ok), "夹具：空壳组织")
	check(bool(d4.collapse_check(s4, &"late_recruit", 50).ready), "无阻止项空壳组织满足覆灭条件")
	check(not bool(d4.apply_criminal_recruit(s4, &"late_recruit", 1).ok), "无渠道空壳组织不能招募")
	# 资金不足阻止招募（有渠道但 funds 0）→ 恢复资金 → 招募事件生效。
	var w5 := _fresh()
	var s5: UniverseState = w5.s
	var d5: Defense = w5.d
	_new_criminal_fixture(d5, s5, &"poor_ring", {"funds": 10})
	var poor := d5.apply_criminal_recruit(s5, &"poor_ring", 1)
	check(not bool(poor.ok) and poor.code == "no_funds", "资金不足时招募事件被拒")
	d5.set_org_funds(s5, &"poor_ring", 200)
	check(bool(d5.apply_criminal_recruit(s5, &"poor_ring", 1).ok), "补足资金后同一版本招募事件可生效")

func _snapshot_and_restore() -> void:
	var w := _fresh([&"qiming_hub"], {&"qiming_hub": 2})
	var s: UniverseState = w.s
	var d: Defense = w.d
	Support.make_player_leader(s)
	# 组合状态：守卫令、护航撤回、袭商案件、关系规则、海盗团、犯罪组织衰弱、驻防修改。
	d.add_wanted(s, &"qiming_civil", &"crimson_chain", &"shattered_rim", [], -1, 1, "fixture")
	var escort := d.issue_order(s, &"player", &"qiming_guard", {"kind": &"escort", "convoy": &"express1", "well": &"qiming_hub", "ships": [&"qiming_guard_c"], "duration_ticks": 900})
	check(bool(escort.ok), "夹具：护航 C")
	d.withdraw_order(s, &"player", int(escort.order_id))
	var attack := d.report_attack(s, {"attacker": &"player", "target": &"express1", "well": &"qiming_hub", "tick": 100, "event": 1, "kind": &"hit", "damage": 12})
	check(bool(attack.ok) and bool(attack.opened), "夹具：立案")
	d.report_attack(s, {"attacker": &"player", "target": &"express1", "well": &"qiming_hub", "tick": 130, "event": 2, "kind": &"loot", "qty": 1})
	var pirate := d.register_pirate(s, &"recruit", &"shattered_rim")
	check(bool(pirate.ok), "夹具：海盗团")
	d.disable_stronghold(s, &"crimson_chain", &"red_anchor", &"player", 50, &"occupied")
	d.disable_stronghold(s, &"crimson_chain", &"glass_cache", &"player", 60)
	check(d.criminal_org(&"crimson_chain").status == &"weakened", "夹具：赤链会衰弱")
	d.advance(s, 200)
	var snapshot_before := d.snapshot()
	var reputation_before := {"scores": s.reputation.scores.duplicate(true), "events": s.reputation.events.duplicate(true), "evidence": s.reputation.evidence.duplicate(true)}
	# 恢复到另一个新世界。
	var fresh := _fresh([&"qiming_hub"], {&"qiming_hub": 2})
	var s2: UniverseState = fresh.s
	var d2: Defense = fresh.d
	s2.reputation.scores = reputation_before.scores.duplicate(true)
	s2.reputation.events = reputation_before.events.duplicate(true)
	s2.reputation.evidence = reputation_before.evidence.duplicate(true)
	check(d2.restore(s2, snapshot_before), "组合状态快照恢复成功")
	check(d2.tick == 200 and d2.orgs.crimson_chain.status == &"weakened" and d2.orgs.has(pirate.org_id), "组织扩展字段、犯罪组织与海盗团恢复")
	check(s2.military.qiming_guard.kind == &"government" and s2.military.qiming_guard.status == &"active", "恢复后 MilitaryOrganization 扩展字段写回 state.military")
	check(d2.attack_case(1).tier == &"loot" and s2.reputation.rating(&"qiming_civil", &"player") == -12, "案件阶段与信誉保持一致")
	check(d2.ships.qiming_guard_c.state == &"transit" and int(d2.ships.qiming_guard_c.order_id) == int(escort.order_id), "在途舰船与军令预留索引恢复")
	# 恢复后同步推进 700 tick，状态完全一致（确定性）。
	d.advance(s, 900)
	d2.advance(s2, 900)
	check(d2.snapshot() == d.snapshot(), "恢复后同步推进 700 tick 的完整快照与原件一致")
	check(d2.garrison_status(s2, &"qiming_station").on_count == d.garrison_status(s, &"qiming_station").on_count, "恢复后驻防在岗数一致")
	check(d2.pirate_crews().size() == d.pirate_crews().size() and d2.criminal_org(&"crimson_chain").status == d.criminal_org(&"crimson_chain").status, "恢复后海盗/犯罪组织演化一致")
	# 拒绝非法/不完整快照且不破坏当前状态。
	var keep := d2.snapshot()
	check(not d2.restore(s2, {"tick": 900}), "不完整快照被拒")
	var corrupted := keep.duplicate(true)
	corrupted.garrison.requirements = "bad"
	check(not d2.restore(s2, corrupted), "损坏的驻防数据被拒")
	corrupted = keep.duplicate(true)
	corrupted.ships.qiming_guard_a = {"id": &"qiming_guard_a"}
	check(not d2.restore(s2, corrupted), "缺字段舰船记录被拒")
	check(d2.snapshot() == keep, "非法恢复失败后当前状态不变")
	# 重放旧事件（恢复后）仍幂等。
	var replay := d2.report_attack(s2, {"attacker": &"player", "target": &"express1", "well": &"qiming_hub", "event": 2, "kind": &"loot", "qty": 1})
	check(bool(replay.duplicate) and replay.case_id == 1 and replay.observer_deltas.is_empty(), "恢复后重放旧袭商事件不重复扣分或升级")
