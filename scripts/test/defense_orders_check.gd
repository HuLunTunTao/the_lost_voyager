extends "res://scripts/test/counted_check_tree.gd"

## 军令与政府驻防回归：默认配舰/三舰示例、在岗与在途、最低驻防与紧急权限、交班、增援、任务链与失败分支、
## 追加/重排/替换/撤回、抢占与恢复、停战/授权变更/合同到期复核。
const Support := preload("res://scripts/test/defense_test_support.gd")
const Defense := preload("res://scripts/rpg/rpg_defense.gd")

func _run() -> void:
	_setup_and_garrison()
	_three_ship_example()
	_handover_and_relief()
	_chain_branches_and_queue_ops()
	_revalidate_authority()
	_preempt_and_contracts()
	done("defense_orders")

func _fresh(protected: Array = []) -> Dictionary:
	var w := Support.new_world(protected)
	return w

func _ids(array: Array) -> Array:
	var result: Array = []
	for item in array:
		result.append(StringName(item))
	result.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	return result

func _setup_and_garrison() -> void:
	var w := _fresh([&"qiming_hub"])
	var s: UniverseState = w.s
	var d: Defense = w.d
	var stub: Support.PolicyBookStub = w.policy
	check(d.orgs.has(&"qiming_guard") and d.orgs.qiming_guard.kind == &"government" and d.orgs.qiming_guard.commander == &"", "d.defense 接管五个组织并登记为政府军")
	check(d.orgs.shield_escort.kind == &"company" and d.orgs.independent_wing.kind == &"independent", "企业军与独立部队建档")
	check(d.orgs.has(&"crimson_chain") and d.orgs.crimson_chain.kind == &"criminal", "默认犯罪组织登记在防务组织表")
	check(d.org_ships(&"qiming_guard").size() == 3 and d.org_ships(&"iron_guard").size() == 3 and d.org_ships(&"independent_wing").size() == 3, "五个组织各配 3 艘默认舰")
	var st := d.garrison_status(s, &"qiming_station")
	check(st.delegate == &"qiming_guard" and int(st.min_ships) == 2 and int(st.on_count) == 2 and int(st.gap) == 0 and bool(st.satisfied), "启明站默认由卫队 A/B 在岗守站（2/2）")
	check(_ids(st.on_station) == [&"qiming_guard_a", &"qiming_guard_b"] and int(st.transit_count) == 0, "在岗舰为 A/B，在途 0")
	check(st.owner == &"qiming_civil" and st.government == &"qiming_civil", "站点所有者与责任政府分开记录")
	var iron := d.garrison_status(s, &"red_iron_station")
	check(iron.delegate == &"iron_guard" and int(iron.on_count) == 2 and bool(iron.satisfied), "赤铁站默认由赤铁防卫军守站")
	check(d.garrison_requirement(&"shattered_outpost").is_empty(), "企业治权井不自动划为国有驻防")
	var gv := d.garrison_view(s, &"qiming_civil")
	check(int(gv.requirements) == 4 and int(gv.gap) == 6 and int(gv.on_count) == 2, "政府驻防总览公开四站缺口（3 个站缺编共 6 艘）")
	check(_ids(gv.protected_wells) == [&"qiming_hub"], "驻防总览读取保护贸易状态")
	check(stub.protects(&"qiming_hub") and not bool(iron.protected), "保护贸易按井返回开关")
	# 权限：非控制者不能改驻防需求；委托部队必须是下属。
	check(not bool(d.set_garrison_requirement(s, &"player", &"qiming_station", {"min_ships": 1}).ok), "无政府控制权不能修改驻防需求")
	Support.make_player_leader(s)
	check(bool(d.set_garrison_requirement(s, &"player", &"qiming_station", {"min_ships": 3}).ok), "政府首脑可调整最低驻防")
	check(int(d.garrison_status(s, &"qiming_station").gap) == 1 and not bool(d.garrison_status(s, &"qiming_station").satisfied), "最低驻防提高后立即显示缺口")
	check(not bool(d.set_garrison_requirement(s, &"player", &"qiming_station", {"delegate": &"iron_guard"}).ok), "不能把外政府部队指定为委托部队")
	check(bool(d.delegate_garrison(s, &"player", &"tide_port", &"qiming_guard").ok), "可把下属部队委托到另一个辖区站")
	check(not bool(d.set_garrison_requirement(s, &"player", &"qiming_station", {"priority": 9}).ok), "增援优先级越界被拒")
	check(not bool(d.set_garrison_requirement(s, &"player", &"qiming_station", {"government": &"iron_civil", "min_ships": 1}).ok), "不能为别政府设置驻防")
	check(not bool(d.set_garrison_requirement(s, &"player", &"red_iron_station", {"min_ships": 1}).ok), "不能修改未控制的赤铁政府驻防")
	check(bool(d.remove_garrison_requirement(s, &"player", &"tide_port").ok) and d.garrison_requirement(&"tide_port").is_empty(), "首脑可撤销驻防需求")
	# 驻防缺口增援草案：只建议空闲舰，不自动执行。
	var draft := d.reinforcement_draft(s, &"player", &"qiming_station")
	check(bool(draft.ok) and int(draft.gap) == 1 and _ids(draft.suggested) == [&"qiming_guard_c"] and int(draft.eta_ticks) == 0, "增援草案建议空闲的 C 舰且 ETA 0")
	check(d.org_ships(&"qiming_guard_c").is_empty() and int(d.ships.qiming_guard_c.order_id) == 0, "增援草案不占船不改状态")

func _three_ship_example() -> void:
	var w := _fresh()
	var s: UniverseState = w.s
	var d: Defense = w.d
	Support.make_player_leader(s)
	check(_ids(d.free_ships(s, &"qiming_guard")) == [&"qiming_guard_c"], "三舰示例：A/B 守站，空闲仅 C")
	# 未授权目标：预览即拒绝，不占船。
	var illegal := d.preview_order(s, &"player", &"qiming_guard", {"kind": &"attack", "well": &"shattered_rim", "target_org": &"crimson_chain", "ships": [&"qiming_guard_c"]})
	check(not bool(illegal.ok) and illegal.code == "no_engagement_authority", "无交战许可的进攻令在预览阶段被拒")
	check(int(d.ships.qiming_guard_c.order_id) == 0, "预览失败不预留舰船")
	d.add_wanted(s, &"qiming_civil", &"crimson_chain", &"shattered_rim", [], -1, 1, "fixture")
	# C 执行护航。
	var escort := d.issue_order(s, &"player", &"qiming_guard", {"kind": &"escort", "convoy": &"express1", "well": &"qiming_hub",
		"ships": [&"qiming_guard_c"], "duration_ticks": 600}, {"title": "护航快运 01"})
	check(bool(escort.ok) and int(escort.eta_tick) == 600 and escort.order.org == &"qiming_guard", "C 舰执行护航令（600 tick）")
	var escort_id := int(escort.order_id)
	check(int(d.ships.qiming_guard_c.order_id) == escort_id and d.order_view(s, escort_id).current.state == &"execute", "护航令立即在井内执行并占用 C")
	# 两舰进攻：0 艘空闲 → 报告缺 2 艘空闲船。
	var two := d.issue_order(s, &"player", &"qiming_guard", {"kind": &"attack", "well": &"shattered_rim",
		"target_org": &"crimson_chain", "count": 2, "duration_ticks": 600})
	check(not bool(two.ok) and two.code == "insufficient_ships", "两舰进攻令因空闲舰不足被拒")
	check(int(two.shortage.need) == 2 and int(two.shortage.free) == 0 and _ids(two.shortage.guarding) == [&"qiming_guard_a", &"qiming_guard_b"], "调度器报告缺 2 艘空闲船并列出在守站的 A/B")
	# 撤回 C：返航需实际抵达母港。
	var wd := d.withdraw_order(s, &"player", escort_id, {"reason": "抽调准备增援"})
	check(bool(wd.ok) and wd.state == &"withdrawing" and int(wd.eta_tick) == 300, "撤回护航后 C 转返航（ETA 300）")
	check(d.order_view(s, escort_id).current.kind == &"return" and d.order_view(s, escort_id).next.is_empty(), "撤回只追加返航段")
	d.advance(s, 299)
	check(d.order(escort_id).state == &"withdrawing" and d.ships.qiming_guard_c.state == &"transit", "返航未抵达前仍算撤回中")
	d.advance(s, 300)
	var after_withdraw := d.order_view(s, escort_id)
	check(after_withdraw.state == &"withdrawn" and d.ships.qiming_guard_c.station == &"qiming_station" and int(d.ships.qiming_guard_c.order_id) == 0, "抵达母港后军令才转为已撤回并释放 C")
	check(_ids(d.free_ships(s, &"qiming_guard")) == [&"qiming_guard_c"], "撤回 C 后空闲舰为 1 艘")
	var one := d.issue_order(s, &"player", &"qiming_guard", {"kind": &"attack", "well": &"shattered_rim", "target_org": &"crimson_chain", "count": 2, "duration_ticks": 600})
	check(not bool(one.ok) and one.code == "insufficient_ships" and int(one.shortage.free) == 1 and int(one.shortage.need) == 2, "撤回 C 后仍缺 1 艘空闲船")
	# 明确点守站舰：无紧急权限 → 最低驻防缺口拒绝。
	var pull := d.issue_order(s, &"player", &"qiming_guard", {"kind": &"attack", "well": &"shattered_rim", "target_org": &"crimson_chain",
		"ships": [&"qiming_guard_a", &"qiming_guard_b"], "duration_ticks": 600})
	check(not bool(pull.ok) and pull.code == "garrison_shortage" and pull.shortage.station == &"qiming_station" and int(pull.shortage.gap) == 2, "无紧急权限调走 A/B 被最低驻防拒绝")
	check(int(d.ships.qiming_guard_a.order_id) > 0 and d.ships.qiming_guard_a.state == &"station", "被拒后舰船保持原守站状态")
	# 守站舰只有直接指挥官（非上级）也不能越过紧急权限。
	s.governance.governments[&"qiming_civil"].leader = &"ajiu"
	s.military.qiming_guard.commander = &"player"
	var not_superior := d.issue_order(s, &"player", &"qiming_guard", {"kind": &"attack", "well": &"shattered_rim", "target_org": &"crimson_chain",
		"ships": [&"qiming_guard_a"], "duration_ticks": 600}, {"emergency": true, "emergency_until": 600})
	check(not bool(not_superior.ok) and not_superior.code == "emergency_forbidden", "仅有直接指挥职务而无上级控制权不能执行突破驻防的紧急令")
	var urgent := {"kind": &"patrol", "well": &"qiming_hub", "emergency": true, "emergency_until": 600}
	var spoof := d.preview_order(s, &"player", &"qiming_guard", urgent, {"actor": &"ajiu", "system": true})
	check(spoof.code == "emergency_forbidden", "预览选项不能覆盖实际操作者和紧急权限")
	check(d.append_segment(s, &"player", 1, urgent).code == "emergency_forbidden", "编辑系统签发的守站令仍按本人权限校验")
	s.governance.governments[&"qiming_civil"].leader = &"player"
	s.military.qiming_guard.commander = &""
	var no_deadline := d.issue_order(s, &"player", &"qiming_guard", {"kind": &"attack", "well": &"shattered_rim", "target_org": &"crimson_chain",
		"ships": [&"qiming_guard_a"], "duration_ticks": 600}, {"emergency": true, "emergency_until": 300})
	check(not bool(no_deadline.ok) and no_deadline.code == "emergency_invalid", "紧急权限必须带晚于当前 tick 的明确期限")
	# 上级紧急令：允许调走 A，记录风险与期限；B 仍在岗，缺口公开。
	var emergency_order := d.issue_order(s, &"player", &"qiming_guard", {"kind": &"attack", "well": &"shattered_rim", "target_org": &"crimson_chain",
		"ships": [&"qiming_guard_a"], "duration_ticks": 600}, {"emergency": true, "emergency_until": 900, "title": "紧急驰援"})
	check(bool(emergency_order.ok) and emergency_order.risk.contains("突破最低驻防"), "政府首脑以带期限的紧急令调走 A 并记录风险")
	var em_id := int(emergency_order.order_id)
	check(d.order_view(s, em_id).current.emergency and int(d.order_view(s, em_id).current.emergency_until) == 900, "军令段保存紧急标记与期限")
	var transit_st := d.garrison_status(s, &"qiming_station")
	check(int(transit_st.on_count) == 1 and _ids(transit_st.on_station) == [&"qiming_guard_b"] and int(transit_st.gap) == 1 and int(transit_st.risk_until) == 900, "A 出发后立即算在途/不在岗，缺口 1 并公示风险期限")
	d.advance(s, 479)
	check(d.ships.qiming_guard_a.state == &"transit" and d.order(em_id).state == &"active" and d.order_view(s, em_id).current.state == &"assemble", "调令只产生目的地与 ETA，不直接改位置（479 tick 仍在途）")
	check(int(d.garrison_status(s, &"qiming_station").on_count) == 1, "在途不计入在岗")
	d.advance(s, 480)
	var arrived := d.order_view(s, em_id)
	check(d.ships.qiming_guard_a.well == &"shattered_rim" and d.ships.qiming_guard_a.state == &"space" and arrived.current.state == &"execute", "抵达 shattered_rim 后进入执行（180 tick 航程）")
	check(int(arrived.current.executed_from) == 480 and int(arrived.current.complete_tick) == 1080, "进攻段按实际抵达 tick 起算执行时长")
	# 增援：C 实际守站后缺口补齐。
	var drafted := d.request_reinforcement(s, &"player", &"qiming_station")
	check(bool(drafted.ok) and drafted.order.type == &"guard" and _ids(drafted.order.ships) == [&"qiming_guard_c"], "驻防增援生成守站增援军令")
	var st_after := d.garrison_status(s, &"qiming_station")
	check(_ids(st_after.on_station) == [&"qiming_guard_b", &"qiming_guard_c"] and int(st_after.on_count) == 2 and int(st_after.gap) == 0, "增援抵达且在岗后缺口归零")
	check(int(st_after.risk_until) == 900, "原紧急风险期限仍公示到 900")
	d.advance(s, 1080)
	check(d.order(em_id).state == &"completed" and d.ships.qiming_guard_a.state == &"space" and int(d.ships.qiming_guard_a.order_id) == 0, "A 的进攻段期满完成并释放")
	# 同 tick 抢同一艘舰：仅一份预留成功。
	var w2 := _fresh()
	var s2: UniverseState = w2.s
	var d2: Defense = w2.d
	Support.make_player_leader(s2)
	var grab1 := d2.issue_order(s2, &"player", &"qiming_guard", {"kind": &"patrol", "well": &"qiming_hub", "ships": [&"qiming_guard_c"], "duration_ticks": 600})
	var grab2 := d2.issue_order(s2, &"player", &"qiming_guard", {"kind": &"patrol", "well": &"qiming_hub", "ships": [&"qiming_guard_c"], "duration_ticks": 600})
	check(bool(grab1.ok) and not bool(grab2.ok) and grab2.code == "ship_unavailable" and grab2.reason.contains("busy"), "同一 tick 两令抢同一舰只有先到者成功")
	check(int(d2.ships.qiming_guard_c.order_id) == int(grab1.order_id), "C 只被第一条军令占用")
	var wd_guard := d2.withdraw_order(s2, &"player", 1)
	check(not bool(wd_guard.ok) and wd_guard.code == "garrison_shortage" and int(wd_guard.shortage.gap) == 2, "调走最后守军（撤回整条守站令）被拒并报告缺口")
	check(d2.order(1).state == &"active" and int(d2.garrison_status(s2, &"qiming_station").on_count) == 2, "被拒后守站军令与在岗数不变")

func _handover_and_relief() -> void:
	var w := _fresh()
	var s: UniverseState = w.s
	var d: Defense = w.d
	Support.make_player_leader(s)
	# 新守军只派 C（1 舰）接替：抵达后才释放旧队，缺口按新队实际在岗公开。
	var relief := d.issue_order(s, &"player", &"qiming_guard", {"kind": &"guard", "well": &"qiming_hub", "station": &"qiming_station",
		"ships": [&"qiming_guard_c"], "relief": true}, {"title": "换防守站"})
	check(bool(relief.ok), "下达换防守站令")
	var old_order := d.order(1)
	check(old_order.state == &"completed" and d.ships.qiming_guard_a.station == &"qiming_station" and int(d.ships.qiming_guard_a.order_id) == 0, "新守军抵达并执行后旧守军才释放")
	var st := d.garrison_status(s, &"qiming_station")
	check(_ids(st.on_station) == [&"qiming_guard_c"] and int(st.on_count) == 1 and int(st.gap) == 1, "换防后按新队实际在岗计 1 艘，公开缺编 1")
	var old_history := d.order_history(1)
	check(old_history.any(func(row: Dictionary) -> bool: return row.event == "segment_completed" and String(row.note).contains("交班")), "旧守站令历史记录交班完成")
	# C 在守站中：明确的守站增援单（relief=false）与其并存，计入在岗；并再次派 A 加入后补满。
	var add_a := d.issue_order(s, &"player", &"qiming_guard", {"kind": &"guard", "well": &"qiming_hub", "station": &"qiming_station",
		"ships": [&"qiming_guard_a"], "relief": false}, {"title": "补防 A"})
	check(bool(add_a.ok), "空闲 A 舰以非接替守站段补防")
	var st2 := d.garrison_status(s, &"qiming_station")
	check(_ids(st2.on_station) == [&"qiming_guard_a", &"qiming_guard_c"] and int(st2.on_count) == 2 and int(st2.gap) == 0, "增援守站段与换防段并存并计入在岗，缺口归零")
	# 再下达接替令：明确点名 A + C 接替。两舰从守站段调离后再编入新守站令，在岗保持 2，不出现缺口。
	var relief2 := d.issue_order(s, &"player", &"qiming_guard", {"kind": &"guard", "well": &"qiming_hub", "station": &"qiming_station",
		"ships": [&"qiming_guard_a", &"qiming_guard_c"], "relief": true}, {"title": "整队接防"})
	check(bool(relief2.ok), "明确点名守站舰整队接防成功（同站接替不计缺口）")
	var st3 := d.garrison_status(s, &"qiming_station")
	check(_ids(st3.on_station) == [&"qiming_guard_a", &"qiming_guard_c"] and int(st3.on_count) == 2 and bool(st3.satisfied), "整队接防后在岗 2/2")
	var active_guards := 0
	for oid in d.orders.orders:
		var o: Dictionary = d.orders.orders[oid]
		if o.org == &"qiming_guard" and o.state == &"active" and d.order_view(s, int(oid)).current.kind == &"guard":
			active_guards += 1
	check(active_guards == 1, "同一站同时只有一条生效的接替守站令")
	# 撤回只剩 2 舰的守站令：缺编拒绝；带期限的上级紧急撤回才放行并转返航。
	var plain := d.withdraw_order(s, &"player", int(relief2.order_id))
	check(not bool(plain.ok) and plain.code == "garrison_shortage", "撤回整队守站令会清空守军，被最低驻防拒绝")
	var emergency_withdraw := d.withdraw_order(s, &"player", int(relief2.order_id), {"emergency": true, "emergency_until": 900})
	check(bool(emergency_withdraw.ok), "带期限上级紧急权限允许撤回守军")
	d.advance(s, 1)
	check(int(d.garrison_status(s, &"qiming_station").on_count) == 0 and int(d.garrison_status(s, &"qiming_station").gap) == 2, "紧急撤回后驻防归零并公开缺口")
	check(d.order(int(relief2.order_id)).state == &"withdrawn", "已在母港的舰撤回后立即完成返航")

func _chain_branches_and_queue_ops() -> void:
	var w := _fresh()
	var s: UniverseState = w.s
	var d: Defense = w.d
	Support.make_player_leader(s)
	# 五段任务链：C 先行巡逻 → 护航快运 01 → 巡逻 → 返航补给；被护船被毁则跳过巡逻直接返航。
	var chain := [
		{"kind": &"patrol", "well": &"qiming_hub", "ships": [&"qiming_guard_c"], "duration_ticks": 120, "on_fail": "abort"},
		{"kind": &"escort", "convoy": &"express1", "well": &"qiming_hub", "duration_ticks": -1, "on_fail": {"goto": 3}},
		{"kind": &"patrol", "well": &"qiming_hub", "duration_ticks": 60, "on_fail": "next"},
		{"kind": &"return", "duration_ticks": 0, "on_fail": "abort"},
	]
	var order_res := d.issue_order(s, &"player", &"qiming_guard", chain, {"title": "护航班次链"})
	check(bool(order_res.ok) and d.order_view(s, int(order_res.order_id)).segments.size() == 4, "下达四段任务链并返回预览")
	var chain_id := int(order_res.order_id)
	d.advance(s, 60)
	check(absf(float(d.order_view(s, chain_id).progress) - 0.5) < 0.001, "执行中进度按 tick 计算（60/120）")
	d.advance(s, 120)
	var mid := d.order_view(s, chain_id)
	check(mid.current_index == 1 and mid.current.kind == &"escort" and mid.current.state == &"execute" and mid.next.kind == &"patrol", "第一段完成后自动进入护航段，下一段为巡逻")
	check(d.ships.qiming_guard_c.state == &"space" and d.ships.qiming_guard_c.well == &"qiming_hub", "同一艘 C 舰接续护航段")
	s.economy.fleet.ships.express1.hp = 0
	d.advance(s, 121)
	var branched := d.order_view(s, chain_id)
	check(branched.current_index == 3 and branched.current.kind == &"return" and branched.segments[2].state == &"cancelled", "被护船被毁后跳过巡逻段，按失败分支转入返航段")
	check(branched.segments[1].state == &"failed" and branched.segments[1].fail_reason.contains("受护船被毁"), "护航失败原因可追溯")
	d.advance(s, 421)
	check(d.order(chain_id).state == &"completed" and d.ships.qiming_guard_c.station == &"qiming_station" and int(d.ships.qiming_guard_c.order_id) == 0, "返航抵达母港后任务链完成并释放 C")
	check(d.order_history(chain_id).any(func(row: Dictionary) -> bool: return row.event == "segment_failed"), "订单历史保留失败与分支事件")
	# 队列操作：追加、重排、替换待执行段；当前段不可重排/替换。
	var base := d.issue_order(s, &"player", &"qiming_guard", {"kind": &"patrol", "well": &"qiming_hub", "ships": [&"qiming_guard_c"], "duration_ticks": 60})
	check(bool(base.ok), "下达可编辑的巡逻令")
	var qid := int(base.order_id)
	check(bool(d.append_segment(s, &"player", qid, {"kind": &"guard", "well": &"qiming_hub", "station": &"qiming_station", "relief": false}).ok), "追加待执行段（守站）")
	check(bool(d.append_segment(s, &"player", qid, {"kind": &"return", "duration_ticks": 0, "ships": [&"qiming_guard_c"]}).ok), "追加待执行段（返航）")
	check(d.order_view(s, qid).next.kind == &"guard" and d.order_view(s, qid).segments.size() == 3, "追加后下一段为守站")
	var take_guard := {"kind": &"patrol", "well": &"qiming_hub", "ships": [&"qiming_guard_a"]}
	check(d.replace_segment(s, &"player", qid, 1, take_guard).code == "garrison_shortage", "替换待执行段也不能直接调走最低驻防舰")
	s.military.qiming_guard.commander = &"friend"
	var urgent := {"actor": &"player", "emergency": true, "emergency_until": 900}
	check(d.append_segment(s, &"friend", qid, take_guard, urgent).code == "emergency_forbidden"
		and d.replace_segment(s, &"friend", qid, 1, take_guard, urgent).code == "emergency_forbidden", "直接指挥官追加或替换紧急段均须上级权限")
	s.military.qiming_guard.commander = &""
	d.set_garrison_requirement(s, &"player", &"qiming_station", {"min_ships": 1})
	var pair := [take_guard, take_guard.merged({"ships": [&"qiming_guard_b"]}, true)]
	var denied := d.edit_order(s, &"player", &"append", qid, {"segments": pair}, {})
	check(denied.code == "garrison_shortage" and denied.shortage.gap == 1 and d.garrison_status(s, &"qiming_station").on_count == 2,
		"两段各调一舰时整批复核最低驻防，拒绝后保留两艘守军")
	check(not bool(d.reorder_segment(s, &"player", qid, 0, 2).ok) and d.reorder_segment(s, &"player", qid, 0, 2).code == "bad_index", "当前段不能参与重排")
	check(bool(d.reorder_segment(s, &"player", qid, 1, 2).ok), "重排两个待执行段")
	check(d.order_view(s, qid).next.kind == &"return" and d.order_view(s, qid).segments[1].kind == &"return", "重排后待执行顺序更新")
	var rep := d.replace_segment(s, &"player", qid, 1, {"kind": &"patrol", "well": &"qiming_hub", "duration_ticks": 240})
	check(d.ships.qiming_guard_c.order_id == qid, "替换后续段不会释放当前巡逻段仍在使用的舰船")
	check(bool(rep.ok) and d.order_view(s, qid).segments[1].kind == &"patrol" and int(d.order_view(s, qid).segments[1].duration_ticks) == 240, "替换待执行段")
	check(not bool(d.replace_segment(s, &"player", qid, 0, {"kind": &"patrol", "duration_ticks": 10}).ok), "不能替换当前段")
	check(not bool(d.append_segment(s, &"player", qid, {"kind": &"attack", "well": &"shattered_rim", "target_org": &"crimson_chain"}).ok), "追加无交战许可的进攻段被拒")
	# 取消未执行：撤回后待执行段作废并按实际位置返航。
	var wd := d.withdraw_order(s, &"player", qid)
	check(bool(wd.ok) and wd.state == &"withdrawing" and d.order_view(s, qid).segments[1].state == &"withdrawn" and d.order_view(s, qid).segments[2].state == &"withdrawn", "撤回收拾待执行段（全部作废）")
	d.advance(s, 721)
	check(d.order(qid).state == &"withdrawn" and int(d.ships.qiming_guard_c.order_id) == 0, "撤回返航抵达后完成")
	check(not bool(d.append_segment(s, &"player", qid, {"kind": &"return"}).ok), "已结束军令不能追加任务段")
	# 进攻段遇停战：抵达后复核许可失效并失败。
	var w2 := _fresh()
	var s2: UniverseState = w2.s
	var d2: Defense = w2.d
	Support.make_player_leader(s2)
	d2.add_wanted(s2, &"qiming_civil", &"crimson_chain", &"shattered_rim", [], -1, 1, "fixture")
	var attack := d2.issue_order(s2, &"player", &"qiming_guard", {"kind": &"attack", "well": &"shattered_rim",
		"target_org": &"crimson_chain", "ships": [&"qiming_guard_c"], "duration_ticks": 600})
	check(bool(attack.ok), "有通缉许可时可下达进攻令")
	d2.advance(s2, 60)
	d2.set_truce(s2, &"qiming_civil", &"crimson_chain", &"shattered_rim", -1, 5, "fixture")
	d2.advance(s2, 61)
	d2.advance(s2, 180)
	var failed := d2.order_view(s2, int(attack.order_id))
	check(failed.state == &"failed" and failed.fail_reason.contains("交战许可失效") and failed.segments[0].state == &"failed", "停战生效后进攻段复核失败（不再产生新伤害）")
	check(int(d2.ships.qiming_guard_c.order_id) == 0 and d2.ships.qiming_guard_c.well == &"shattered_rim", "失败后舰船留在实际抵达位置并释放，不瞬移回港")
	# 被护船失踪：先搜寻 600 tick，超时确认被毁转失败分支。
	var w3 := _fresh()
	var s3: UniverseState = w3.s
	var d3: Defense = w3.d
	Support.make_player_leader(s3)
	var escort := d3.issue_order(s3, &"player", &"qiming_guard", {"kind": &"escort", "convoy": &"express2", "well": &"red_iron_belt",
		"ships": [&"qiming_guard_c"], "duration_ticks": -1, "on_fail": "abort"})
	check(bool(escort.ok), "跨井护航 express2 下达")
	d3.advance(s3, 180)
	check(d3.order_view(s3, int(escort.order_id)).current.state == &"execute" and d3.ships.qiming_guard_c.well == &"red_iron_belt", "护航舰跨井抵达并进入执行")
	s3.economy.fleet.ships.erase(&"express2")
	d3.advance(s3, 200)
	check(d3.order_view(s3, int(escort.order_id)).current.state == &"execute" and d3.order_history(int(escort.order_id)).any(func(row: Dictionary) -> bool: return row.event == "escort_search"), "被护船失踪先进入搜寻")
	d3.advance(s3, 799)
	check(d3.order(int(escort.order_id)).state == &"active", "搜寻未满 600 tick 不判定失败")
	d3.advance(s3, 800)
	check(d3.order(int(escort.order_id)).state == &"failed" and d3.order_view(s3, int(escort.order_id)).fail_reason.contains("失踪超时"), "搜寻超时确认被毁，按失败分支结束")

func _revalidate_authority() -> void:
	var w := _fresh()
	var s: UniverseState = w.s
	var d: Defense = w.d
	Support.make_player_leader(s)
	# 已完成的战果保留：第一段在免职前完成，第二段随授权失效撤销。
	var chain := d.issue_order(s, &"player", &"qiming_guard", [
		{"kind": &"patrol", "well": &"qiming_hub", "ships": [&"qiming_guard_c"], "duration_ticks": 60, "on_fail": "abort"},
		{"kind": &"patrol", "well": &"qiming_hub", "duration_ticks": 600, "on_fail": "abort"},
	])
	check(bool(chain.ok), "下达两段巡逻令")
	d.advance(s, 60)
	check(d.order_view(s, int(chain.order_id)).current_index == 1 and d.order_view(s, int(chain.order_id)).segments[0].state == &"completed", "第一段在授权有效时完成")
	s.governance.governments[&"qiming_civil"].leader = &"ajiu"
	var cancelled := d.revalidate_orders(s, 61)
	d.advance(s, 61)
	check(cancelled.has(int(chain.order_id)) and d.order(int(chain.order_id)).state == &"failed", "政府更替后复核：未执行的后续命令撤销")
	var view_after := d.order_view(s, int(chain.order_id))
	check(view_after.segments[0].state == &"completed" and view_after.fail_reason.contains("授权已变更"), "已发生战果保留，失败原因写明授权变更")
	check(int(d.ships.qiming_guard_c.order_id) == 0, "复核失败释放舰船")
	check(not bool(d.issue_order(s, &"player", &"qiming_guard", {"kind": &"patrol", "well": &"qiming_hub", "ships": [&"qiming_guard_c"], "duration_ticks": 60}).ok), "免职后新命令被拒")
	# 企业控制权变化（并购/股权转移）：通过上级控制取得的军权失效。
	var w2 := _fresh()
	var s2: UniverseState = w2.s
	var d2: Defense = w2.d
	Support.make_player_leader(s2)
	check(OrganizationAccess.new(s2).commands(s2.military.shield_escort), "玩家通过控股企业指挥护航队")
	var esc := d2.issue_order(s2, &"player", &"shield_escort", {"kind": &"patrol", "well": &"qiming_hub",
		"ships": [&"shield_escort_c"], "duration_ticks": 600})
	check(bool(esc.ok), "通过企业控制下达护航队巡逻令")
	s2.equity.owners[&"qiming_shield"] = {"xiaohu": 10000.0}
	s2.equity.invalidate()
	var lost := d2.revalidate_orders(s2, 1)
	d2.advance(s2, 1)
	check(lost.has(int(esc.order_id)) and d2.order(int(esc.order_id)).state == &"failed", "控股企业易主后旧命令复核撤销")
	# 组织覆灭后旧队列按版本拒绝。
	var w3 := _fresh()
	var s3: UniverseState = w3.s
	var d3: Defense = w3.d
	Support.make_player_leader(s3)
	var cid := &"crimson_chain"
	d3.issue_order(s3, &"system", cid, {"kind": &"patrol", "well": &"shattered_rim", "ships": [&"chain_a"], "duration_ticks": 600}, {"system": true})
	check(bool(d3.disable_stronghold(s3, cid, &"red_anchor", &"player", 0, &"occupied").ok), "占领赤锚坞")
	check(bool(d3.disable_stronghold(s3, cid, &"glass_cache", &"player", 0, &"disabled").ok), "关闭浅滩暗库")
	check(bool(d3.cut_channel(s3, cid, &"dock_recruits", &"player", 0).ok), "切断黑市招募")
	check(bool(d3.cut_channel(s3, cid, &"smuggler_run", &"player", 0).ok), "切断走私补给线")
	check(bool(d3.set_squad_state(s3, cid, &"chain_first", &"destroyed", {}, 0).ok), "击毁赤链一队")
	var last_order := d3.issue_order(s3, &"system", cid, {"kind": &"patrol", "well": &"shattered_rim", "ships": [&"chain_d"], "duration_ticks": 600}, {"system": true})
	check(bool(last_order.ok), "残存编队仍可接受系统巡逻令（尚未覆灭）")
	var end := d3.set_squad_state(s3, cid, &"chain_second", &"surrendered", {}, 0)
	check(bool(end.ok) and bool(end.check.collapsed), "可战编队投降后三条件同时满足，覆灭事务提交")
	var c_orders := d3.orders_for(cid, true)
	check(c_orders.all(func(o: Dictionary) -> bool: return o.state == &"failed"), "覆灭事务撤销全部未执行的旧军令")
	check(d3.order(int(last_order.order_id)).state == &"failed" and d3.order_history(int(last_order.order_id)).any(func(row: Dictionary) -> bool: return String(row.note).contains("组织覆灭")), "被撤销军令保留组织覆灭原因")
	check(not bool(d3.issue_order(s3, &"system", cid, {"kind": &"patrol", "well": &"shattered_rim", "ships": [&"chain_a"]}, {"system": true}).ok), "覆灭组织的旧队列/新命令被拒绝")

func _preempt_and_contracts() -> void:
	var w := _fresh()
	var s: UniverseState = w.s
	var d: Defense = w.d
	Support.make_player_leader(s)
	var res := d.issue_order(s, &"player", &"qiming_guard", {"kind": &"patrol", "well": &"qiming_hub", "ships": [&"qiming_guard_c"], "duration_ticks": 600})
	var oid := int(res.order_id)
	d.advance(s, 120)
	var pre := d.preempt_order(s, oid, "紧急规避", 60, 120)
	check(bool(pre.ok) and pre.until == 180 and d.order_view(s, oid).current.state == &"paused", "抢占后任务段暂停并保存释放时刻")
	check(int(d.order_view(s, oid).current.progress_ticks) == 120 and d.order_view(s, oid).current.paused_until == 180, "抢占保留原进度与释放条件")
	check(not bool(d.preempt_order(s, oid, "重复抢占", 60, 130).ok), "暂停中的任务段不能再次抢占")
	d.advance(s, 179)
	check(d.order_view(s, oid).current.state == &"paused", "到期前保持暂停")
	d.advance(s, 180)
	var resumed := d.order_view(s, oid)
	check(resumed.current.state == &"execute" and int(resumed.current.complete_tick) == 660 and d.order_history(oid).any(func(row: Dictionary) -> bool: return row.event == "resumed"), "抢占到期自动重新校验并接续剩余时长")
	d.advance(s, 660)
	check(d.order(oid).state == &"completed", "恢复后按剩余时长完成")
	# 禁止循环抢占：同一段最多 3 次。
	var res2 := d.issue_order(s, &"player", &"qiming_guard", {"kind": &"patrol", "well": &"qiming_hub", "ships": [&"qiming_guard_c"], "duration_ticks": 600})
	var oid2 := int(res2.order_id)
	var now := 660
	var ok_count := 0
	for i in 3:
		var attempt := d.preempt_order(s, oid2, "轮番规避 %d" % i, 10, now)
		if bool(attempt.ok):
			ok_count += 1
		now += 10
		d.advance(s, now)
	check(ok_count == 3, "同一任务段前三次抢占成功")
	var blocked := d.preempt_order(s, oid2, "第四次抢占", 10, now)
	check(not bool(blocked.ok) and blocked.code == "preempt_loop", "同一任务段抢占次数过多被拒（禁止循环抢占）")
	# 雇佣合同：独立部队需有效合同与范围；到期后复核撤销。
	var w2 := _fresh()
	var s2: UniverseState = w2.s
	var d2: Defense = w2.d
	check(not bool(d2.issue_order(s2, &"player", &"independent_wing", {"kind": &"patrol", "well": &"shattered_rim", "ships": [&"independent_wing_c"], "duration_ticks": 600}).ok), "无合同不能指挥独立部队")
	var bad_contract := d2.hire_contract(s2, &"player", &"player", &"independent_wing", [&"patrol"], &"qiming_hub", 300)
	check(bool(bad_contract.ok), "签订限定井的雇佣合同")
	var scoped := d2.issue_order(s2, &"player", &"independent_wing", {"kind": &"patrol", "well": &"shattered_rim", "ships": [&"independent_wing_c"], "duration_ticks": 600})
	check(not bool(scoped.ok) and scoped.code == "forbidden", "超出合同井范围的任务被拒")
	d2.cancel_contract(s2, &"player", String(bad_contract.contract_id))
	check(not bool(d2.hire_contract(s2, &"player", &"qiming_civil", &"independent_wing", [&"patrol"], &"", 300).ok), "非委托方控制者不能代签合同")
	var contract := d2.hire_contract(s2, &"player", &"player", &"independent_wing", [&"patrol"], &"shattered_rim", 300)
	check(bool(contract.ok), "签订全井巡逻合同（期限 300 tick）")
	var outside := d2.issue_order(s2, &"player", &"independent_wing", [
		{"kind": &"patrol", "well": &"shattered_rim"}, {"kind": &"patrol", "well": &"qiming_hub"}])
	check(outside.code == "forbidden", "合同范围逐段检查，后段越界时整批拒绝")
	var via_contract := d2.issue_order(s2, &"player", &"independent_wing", {"kind": &"patrol", "well": &"shattered_rim", "ships": [&"independent_wing_c"], "duration_ticks": 600})
	check(bool(via_contract.ok), "有效合同授权下达巡逻令")
	d2.advance(s2, 299)
	check(d2.order(int(via_contract.order_id)).state == &"active", "合同到期前命令有效")
	d2.advance(s2, 300)
	check(d2.order(int(via_contract.order_id)).state == &"failed" and d2.order_view(s2, int(via_contract.order_id)).fail_reason.contains("授权已变更"), "合同到期后复核撤销未完成军令")
