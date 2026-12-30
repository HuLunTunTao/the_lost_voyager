extends "res://scripts/test/counted_check_tree.gd"

## 主线接入端到端：UniverseState 注入权威 defense/trade_policy，真实政策批次生效后袭商裁决切换，
## 绝对 60Hz 时钟驱动默认驻防/军令/海盗复核，主线存档往返（RpgSaveStore）后防务快照与继续推进一致。
## UniverseState / save 接线由原生 worker 负责；本测试只验证防务侧与真实接线的契约。
const Defense := preload("res://scripts/rpg/rpg_defense.gd")
const PolicyBook := preload("res://scripts/rpg/rpg_policy_book.gd")

func _run() -> void:
	var s := UniverseState.create_new()
	check(s.defense != null and s.defense is Defense and s.defense.tick == 0, "create_new 注入并 setup 权威 RpgDefense")
	check(RpgDefense.of(s) == s.defense, "RpgDefense.of 返回 UniverseState.defense 权威实例")
	check(s.defense.orgs.has(&"qiming_guard") and s.defense.orgs.qiming_guard.kind == &"government", "默认接管五个军事组织")
	check(s.defense.ships.size() >= 15 and s.defense.org_ships(&"qiming_guard").size() == 3, "默认配舰已登记")
	var st0 := s.defense.garrison_status(s, &"qiming_station")
	check(int(st0.on_count) == 2 and int(st0.gap) == 0 and st0.delegate == &"qiming_guard", "新局启明站默认由 A/B 守站 2/2")
	check(s.trade_policy != null and s.trade_policy is PolicyBook, "create_new 注入真实 RpgPolicyBook")
	# 真实政策：提交保护贸易批次，待生效期间不改变现行值。
	var gov := &"qiming_civil"
	s.governance.governments[gov].leader = &"player"
	check(not s.trade_policy.protects(&"qiming_hub") and not RpgDefense.policy_protects(s, &"qiming_hub"), "初始保护贸易关闭且防务读取为关闭")
	var submitted: Dictionary = s.governance.submit_policy_batch(s, gov, &"player", [
		{"well": &"qiming_hub", "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
	])
	check(bool(submitted.ok), "保护贸易政策批次提交成功")
	check(not RpgDefense.policy_protects(s, &"qiming_hub"), "待生效批次不改现行值（防务仍按关闭裁决）")
	var pre := s.defense.report_attack(s, {"attacker": &"player", "target": &"express1", "well": &"qiming_hub",
		"event": 1, "kind": &"hit", "damage": 5, "tick": 10})
	check(bool(pre.ok) and bool(pre.opened) and not bool(pre.case.snapshot.policy_on) and not bool(pre.government_response.applicable), "政策未生效时袭击只扣船东、无政府处罚")
	check(int(pre.observer_deltas.get(&"stlg", 0)) == -12 and not pre.observer_deltas.has(&"qiming_civil"), "待生效只扣船属组织 -12")
	# 推进 12 秒：周期边界政策生效，防务与绝对 tick 同步，海盗复核 tick 自动入档。
	s.advance_time(12.0)
	check(s.trade_policy.protects(&"qiming_hub"), "周期边界后真实政策簿保护贸易生效")
	check(RpgDefense.policy_protects(s, &"qiming_hub"), "防务读取权威 trade_policy.protects")
	var tick := s.absolute_tick()
	check(tick >= 700 and s.defense.tick == tick, "绝对 60Hz tick 同步推进 defense（tick=%d）" % tick)
	check(s.defense.pirate_crews(true).size() >= 1, "全局复核 tick 由真实时钟触发海盗区域入档")
	check(s.defense.attacks.find(int(pre.case_id)).status == &"closed", "超过脱战时长后旧案自动结案")
	var real_version: int = int(s.trade_policy.effective_source(&"qiming_hub", PolicyBook.PROTECT_TRADE).get("version", 0))
	check(real_version > 0 and RpgDefense.policy_version(s, &"qiming_hub") == real_version, "防务读取真实政策版本（%d）" % real_version)
	# 生效后袭击另一艘商船：新案快照按现行政策，扣政府关系并派执法。
	var post := s.defense.report_attack(s, {"attacker": &"player", "target": &"express2", "well": &"qiming_hub",
		"tick": tick + 1, "event": 2, "kind": &"hit", "damage": 5})
	check(bool(post.ok) and bool(post.opened), "政策生效后新袭击另开案件")
	check(bool(post.case.snapshot.policy_on) and int(post.case.snapshot.policy_version) == real_version, "案件快照记录真实现行政策与版本")
	check(int(post.observer_deltas.get(&"stlg", 0)) == -12 and int(post.observer_deltas.get(&"qiming_civil", 0)) == -8, "生效后船东 -12 / 政府 -8")
	check(bool(post.government_response.applicable) and bool(post.government_response.dispatched), "政策生效后政府生成并派出执法")
	var gov_order: Dictionary = s.defense.order_view(s, int(post.government_response.order_id))
	check(not gov_order.is_empty() and gov_order.org == &"qiming_guard" and gov_order.current.well == &"qiming_hub", "执法军令写入权威 defense 且限于事发井")
	check(Array(post.government_response.ships) == [&"qiming_guard_c"], "政府派出空闲 C 舰，保留 A/B 最低驻防")
	# 主线存档往返（原生 worker 接线）：defense 快照一致、继续推进一致、旧事件重放幂等。
	var saved := RpgSaveStore.snapshot(s)
	check(bool(saved.ok), "主线存档快照成功")
	if not bool(saved.ok):
		done("defense_integration")
		return
	var loaded := RpgSaveStore.from_snapshot(saved.data)
	check(bool(loaded.ok), "主线存档读档成功（含 defense 服务记录）")
	if bool(loaded.ok):
		var s2: UniverseState = loaded.state
		check(s2.defense != null and s2.defense != s.defense and s2.defense.snapshot() == s.defense.snapshot(), "读档后 defense 权威实例与完整快照一致")
		check(RpgDefense.of(s2) == s2.defense and s2.defense.orgs.qiming_guard.kind == &"government" and s2.military.qiming_guard.kind == &"government", "读档后权威引用与组织扩展字段写回 state.military")
		check(s2.defense.attack_case(int(post.case_id)).status == &"active" and s2.defense.order_view(s2, int(post.government_response.order_id)).state == &"active", "读档后袭商案件与执法军令恢复")
		check(int(s2.defense.garrison_status(s2, &"qiming_station").on_count) == 2 and s2.defense.pirate_crews(true).size() == s.defense.pirate_crews(true).size(), "读档后在岗数与海盗团恢复")
		var replay: Dictionary = s2.defense.report_attack(s2, {"attacker": &"player", "target": &"express2", "well": &"qiming_hub", "event": 2, "kind": &"hit", "damage": 5})
		check(bool(replay.duplicate) and replay.case_id == int(post.case_id), "读档后重放旧袭商事件幂等")
		check(s2.reputation.rating(&"stlg", &"player") == -24 and s2.reputation.rating(&"qiming_civil", &"player") == -8, "读档后信誉保持且重放不重复扣分")
		s2.set_meta("trade_policy", s2.trade_policy)
		for i in 30:
			s.advance_time(1.0 / 60.0)
			s2.advance_time(1.0 / 60.0)
		check(s2.defense.snapshot() == s.defense.snapshot(), "读档后同步推进 30 步防务快照一致")
	done("defense_integration")
