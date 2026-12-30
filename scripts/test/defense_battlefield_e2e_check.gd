extends "res://scripts/test/counted_check_tree.gd"

## 防务侧战场适配器端到端：真实 BattlefieldHost 弹道命中 → damage_recorded → 袭商案件/信誉/船东与政府响应；
## 判定入口（target/fire/hit 复核硬禁令与非法袭击）、宿主观测镜像、重复事件幂等；
## 真实击杀海盗团触发清剿；真实逐舰击杀犯罪组织编队 + 据点关闭/渠道切断触发覆灭事务。
## 战场宿主侧接入由战场 worker 完成；本测试只验证防务侧适配器与 RpgDefense 的联动。
const Support := preload("res://scripts/test/defense_test_support.gd")
const Defense := preload("res://scripts/rpg/rpg_defense.gd")
const Adapter := preload("res://scripts/rpg/defense/battlefield_adapter.gd")
const BattleSupport := preload("res://scripts/test/battlefield_test_support.gd")
const BattleService := preload("res://scripts/ground/rpg_battle_service.gd")
const HostScript := preload("res://scripts/ground/battlefield_host.gd")

func _run() -> void:
	await _merchant_attack_battle()
	await _judgement_and_observer()
	await _pirate_killed_in_battle()
	await _criminal_collapse_through_battle()
	done("defense_battlefield_e2e")

func _spawn_fighter(host: Variant, team: int, pos: Vector2, node_name: String, entity_id: StringName, hp: int, firing: bool) -> Variant:
	var cmd := BattleSupport.make_command(Vector2.RIGHT)
	cmd.fire_slots[0] = firing
	var ship := BattleSupport.make_ship(team, pos, node_name, BattleSupport.make_pilot(cmd) if firing else null,
		BattleSupport.make_loadout(hp, 0.0), firing)
	return host.spawn_ship(ship, {"entity_id": entity_id})

func _merchant_attack_battle() -> void:
	var w := Support.new_world([&"qiming_hub"], {&"qiming_hub": 1})
	var s: UniverseState = w.s
	var d: Defense = w.d
	var adapter: Adapter = Adapter.new()
	adapter.setup(s)
	# 真实防线舰登记为玩家座舰；商船为星穹快运（stlg）无武装货船。
	d.register_ship(s, &"player_fighter", {"org": &"player", "name": "玩家战机", "class": &"fighter", "armed": true,
		"hp": 500, "max_hp": 500, "well": &"qiming_hub", "station": &"", "state": &"space"})
	d.register_ship(s, &"stlg_hauler", {"org": &"stlg", "name": "星穹货船", "class": &"merchant", "armed": false,
		"hp": 500, "max_hp": 500, "well": &"qiming_hub", "station": &"", "state": &"space"})
	var a_bind := adapter.bind_entity(s, &"player_fighter", &"player", {"ship_id": &"player_fighter", "target_class": &"person", "well": &"qiming_hub"})
	var t_bind := adapter.bind_ship_entity(s, &"stlg_hauler", &"stlg_hauler")
	check(a_bind.get("actor") == &"player" and a_bind.get("target_class") == &"person", "玩家战机实体绑定到玩家责任人")
	check(t_bind.get("actor") == &"stlg" and bool(t_bind.get("merchant")) and t_bind.get("ship") == &"stlg_hauler", "商船实体绑定到船属公司并标记 merchant")
	check(adapter.entity_key_for_ship(&"stlg_hauler") == &"stlg_hauler" and adapter.resolve(s, &"stlg_hauler").get("actor") == &"stlg", "反向实体索引与解析正确")
	# 开战前判定：默认不攻击；显式非法袭击允许但标记违法；硬禁令不可绕过。
	check(not adapter.can_fire(s, &"player_fighter", &"stlg_hauler", &"qiming_hub"), "AI/规则判定：玩家默认不可攻击中立商船")
	var manual := adapter.judge(s, "fire", &"player_fighter", &"stlg_hauler", &"qiming_hub", {"manual": true})
	check(bool(manual.allowed) and not bool(manual.lawful) and manual.basis == "illegal_attack" and bool(manual.merchant_target), "显式非法袭击允许但标记 lawful=false/illegal_attack")
	check(not bool(adapter.judge_hit(s, &"player_fighter", &"stlg_hauler", &"qiming_hub").get("allow", true)), "命中复核：非显式非法攻击被拦截")
	var manual_hit := adapter.judge_hit(s, &"player_fighter", &"stlg_hauler", &"qiming_hub", {"manual": true, "fired_under": manual.revision})
	check(bool(manual_hit.allow) and not bool(manual_hit.block) and bool(manual_hit.illegal) and int(manual_hit.fired_under) == int(manual.revision), "命中复核：显式非法袭击放行并保留发射依据版本")
	var truce := d.set_truce(s, &"player", &"stlg", &"qiming_hub", -1, 3, "fixture")
	var blocked := adapter.judge_hit(s, &"player_fighter", &"stlg_hauler", &"qiming_hub", {"manual": true})
	check(not bool(blocked.allow) and bool(blocked.block) and bool(blocked.block_hard) and bool(blocked.prohibition) and blocked.basis == "truce", "命中复核：停战硬禁令在途命中也不产生伤害")
	check(adapter.should_block_damage(s, &"player_fighter", &"stlg_hauler", &"qiming_hub", {"manual": true}), "宿主可直接用 should_block_damage 拦截命中")
	d.remove_relation(s, truce)
	var real_host: Variant = HostScript.new(&"qiming_hub")
	real_host.name = "DefenseE2EHost"
	root.add_child(real_host)
	check(adapter.attach_host(s, real_host), "适配器监听真实 BattlefieldHost")
	check(adapter.host_count() == 1, "已登记一个监听宿主")
	# 真实物理步：玩家战机（team 0）向右开火，商船（team 1）被 Q 逐发命中直至击毁。
	var shooter: Variant = _spawn_fighter(real_host, 0, Vector2.ZERO, "PlayerFighter", &"player_fighter", 500, true)
	var hauler: Variant = real_host.spawn_ship(BattleSupport.make_ship(1, Vector2(160, 0), "Hauler", null,
		BattleSupport.make_loadout(500, 0.0), false), {"entity_id": &"stlg_hauler"})
	check(shooter != null and hauler != null, "真实宿主生成攻击舰与商船")
	await physics_frame
	await physics_frame
	var hit_checked := false
	var closed_tick := -1
	var tick := 0
	for i in 900:
		real_host.advance_to(i)
		d.advance(s, i)
		tick = i
		var c1: Dictionary = d.attack_case(1)
		if not hit_checked and not c1.is_empty():
			hit_checked = true
			check(c1.status == &"active", "首击后案件处于进行中")
			check(int(c1.observers.get(&"stlg", {}).get("deducted", 0)) == 12 and int(c1.observers.get(&"qiming_civil", {}).get("deducted", 0)) == 8, "真实首击按规则扣船东 12 / 政府 8")
			check(c1.events.size() == 1 and int(c1.events[0].damage) > 0, "案件记录真实伤害值")
			check(d.ships.stlg_hauler.hp == hauler.hp and int(d.ships.stlg_hauler.hp) < 500, "受击防务舰 HP 与宿主实时同步")
			check(s.reputation.rating(&"stlg", &"player") == -12 and s.reputation.rating(&"qiming_civil", &"player") == -8, "真实命中触发船东与政府信誉扣分")
			check(c1.snapshot.government == &"qiming_civil" and bool(c1.snapshot.policy_on) and int(c1.snapshot.policy_version) == 1, "案件快照记录事发政府/保护贸易/政策版本")
			var gov_resp: Dictionary = c1.government_response
			check(bool(gov_resp.applicable) and bool(gov_resp.dispatched) and gov_resp.cross_border == false and gov_resp.well == &"qiming_hub", "政府按真实首刻快照生成执法响应且限定事发井")
			var gov_order: Dictionary = d.order_view(s, int(gov_resp.order_id))
			check(not gov_order.is_empty() and gov_order.type == &"attack" and gov_order.current.well == &"qiming_hub" and gov_order.org == &"qiming_guard", "执法响应落实为真实进攻军令（启明卫队 C 舰）")
			check(Array(gov_resp.ships) == [&"qiming_guard_c"], "政府派出空闲 C 舰，保留 A/B 守站")
			var vic_resp: Dictionary = c1.victim_response
			check(bool(vic_resp.applicable) and not bool(vic_resp.dispatched) and bool(vic_resp.evade) and String(vic_resp.reason).contains("未响应"), "无武装商船规避求救并如实记录船东未响应")
		if not c1.is_empty() and closed_tick < 0 and c1.status == &"closed":
			closed_tick = i
			break
	check(hit_checked, "真实弹道命中经宿主信号进入袭商案件链")
	check(closed_tick > 0 and d.attack_case(1).close_reason == "目标被毁", "商船被真实击毁后案件结案")
	check(bool(hauler.is_dead) and d.ships.stlg_hauler.state == &"lost" and int(d.ships.stlg_hauler.hp) == 0, "致命事件把防务舰标记 lost 并同步 HP 0")
	check(s.reputation.rating(&"stlg", &"player") == -20 and s.reputation.rating(&"qiming_civil", &"player") == -16, "击毁累计只补差额至 -20 / -16")
	check(d.attack_case(1).tier == &"destroyed" and d.attack_case(1).events.size() == d.attacks.event_count(), "案件阶段升级为 destroyed")
	check(adapter.total_events >= 2 and adapter.ignored_events == 0, "适配器统计真实命中事件（>=2，未忽略）")
	var host_events: int = real_host.last_event_seq()
	check(host_events >= 2, "宿主归因事件序号单调（%d）" % host_events)
	# 幂等：轮询与手工重放不重复扣分/升级/建案。
	check(adapter.poll_host(s, real_host) == 0, "信号已消费的事件轮询不重复处理")
	var first_event: Dictionary = real_host.get_damage_events()[0]
	var replay: Dictionary = adapter.ingest_event(s, first_event, real_host)
	check(bool(replay.get("duplicate", false)), "手工重放同一归因事件返回 duplicate")
	check(s.reputation.rating(&"stlg", &"player") == -20 and s.reputation.rating(&"qiming_civil", &"player") == -16, "重放不重复扣分")
	check(d.attack_cases_for(&"player").size() == 1 and d.attacks.event_count() == int(host_events) + 1, "重放不新开案件、不重复记录事件")
	# 未登记实体：环境/未知来源不拦截；未登记目标仅显式开火；判定查询不误伤。
	var env: Dictionary = adapter.judge_hit(s, &"unknown_env", &"stlg_hauler", &"qiming_hub")
	check(bool(env.allow) and not bool(env.block) and env.basis == "unknown_attacker" and bool(env.unregistered), "未知/环境伤害不经过交战许可也不拦截")
	check(not adapter.can_target(s, &"player_fighter", &"unregistered_target", &"qiming_hub") and bool(adapter.judge_hit(s, &"player_fighter", &"unregistered_target", &"qiming_hub").allow), "未登记目标：非显式选敌拒绝，命中结算不拦截")
	var no_def: Adapter = Adapter.new()
	var bare := UniverseState.new()
	bare.set("defense", null)
	check(not bool(no_def.judge_hit(bare, &"a", &"b").get("block", true)) and no_def.judge_hit(bare, &"a", &"b").basis == "no_defense", "未接入 defense 的宿主命中不被拦截")
	# 营救军令实际推进：C 抵达并执行进攻；玩家被击毁后机关可继续。
	var gov_resp2: Dictionary = d.attack_case(1).government_response
	var gov_order_final: Dictionary = d.order_view(s, int(gov_resp2.order_id))
	check(gov_order_final.state == &"active" and gov_order_final.current.state in [&"execute", &"assemble"], "政府执法军令随时间真实推进（目标被毁后仍追缉至期限）")
	check(d.relations.rules.has(int(d.attack_case(1).wanted_rule)), "目标被毁结案后保留通缉许可至追缉期限（未立即撤销追击）")
	# 夺货接口：真实强制夺货补扣升级。
	var seized: Dictionary = adapter.report_cargo_seized(s, &"player_fighter", &"stlg_hauler", 2, {"tick": d.tick + 1})
	check(bool(seized.ok) and bool(seized.opened) and seized.case_id == 2 and int(seized.observer_deltas.get(&"stlg", 0)) == -16 and int(seized.observer_deltas.get(&"qiming_civil", 0)) == -12, "击毁后再次强制夺货另开新案（夺货首档 -16/-12）")
	check(d.ships.stlg_hauler.state == &"lost", "夺货不改写已损失舰船状态")
	adapter.detach_all()
	real_host.queue_free()
	await process_frame
	await process_frame

func _judgement_and_observer() -> void:
	var w := Support.new_world()
	var s: UniverseState = w.s
	var d: Defense = w.d
	var adapter: Adapter = Adapter.new()
	adapter.setup(s)
	# 绑定：启明卫队舰、玩家舰、商船实体。
	d.register_ship(s, &"player_craft", {"org": &"player", "name": "玩家舰", "armed": true, "hp": 300, "max_hp": 300, "well": &"qiming_hub", "state": &"space"})
	d.register_ship(s, &"hauler_entity", {"org": &"stlg", "name": "快运货船", "class": &"merchant", "armed": false, "hp": 300, "max_hp": 300, "well": &"qiming_hub", "state": &"space"})
	adapter.bind_entity(s, &"player_craft", &"player", {"ship_id": &"player_craft", "target_class": &"person"})
	adapter.bind_ship_entity(s, &"hauler_entity", &"hauler_entity")
	adapter.bind_entity(s, &"guard_c", &"qiming_guard", {"ship_id": &"qiming_guard_c"})
	# 受托护航：被护方受袭时护航方取得反击许可；不能保护未受托对象。
	check(not adapter.can_protect(s, &"guard_c", &"hauler_entity", &"qiming_hub"), "未受托护航时不主动保护")
	d.authorize_escort(s, &"qiming_guard", &"stlg", &"qiming_hub", -1, 1, "fixture")
	check(adapter.can_protect(s, &"guard_c", &"hauler_entity", &"qiming_hub"), "受托护航可保护被护商船")
	check(not adapter.can_fire(s, &"guard_c", &"player_craft", &"qiming_hub"), "未被侵害时护航不取得攻击许可")
	d.add_self_defense(s, &"stlg", &"player", &"qiming_hub", -1, [], 1, "fixture")
	var escort_fire: Dictionary = adapter.judge(s, "fire", &"guard_c", &"player_craft", &"qiming_hub")
	check(bool(escort_fire.allowed) and bool(escort_fire.lawful) and escort_fire.basis == "escort", "被护方受袭后护航方按自卫+护航依据取得许可")
	# 犯罪组织目标：通缉按目标类别；停战硬禁令优先。
	adapter.bind_entity(s, &"chain_a", &"crimson_chain", {"ship_id": &"chain_a"})
	d.add_wanted(s, &"qiming_civil", &"crimson_chain", &"glass_shoal", [&"criminal"], -1, 2, "fixture")
	var wanted: Dictionary = adapter.judge(s, "fire", &"guard_c", &"chain_a", &"glass_shoal")
	check(bool(wanted.allowed) and bool(wanted.lawful) and wanted.basis == "wanted", "通缉许可按类别允许攻击犯罪组织舰船")
	var truce_id := d.set_truce(s, &"qiming_civil", &"crimson_chain", &"glass_shoal", -1, 3, "fixture")
	check(adapter.should_block_damage(s, &"guard_c", &"chain_a", &"glass_shoal") and adapter.judge_hit(s, &"guard_c", &"chain_a", &"glass_shoal", {"manual": true}).basis == "truce", "停战生效后在途/新命中都不能伤害犯罪组织目标")
	d.remove_relation(s, truce_id)
	check(bool(adapter.judge_hit(s, &"guard_c", &"chain_a", &"glass_shoal").allow), "停战到期/撤销后通缉命中重新放行")
	# 宿主观测镜像：L0/observed → 写入 observers（海盗不在观测井生成）；离开 L0 后清除。
	var host: Variant = HostScript.new(&"glass_shoal")
	host.name = "DefenseObserverHost"
	root.add_child(host)
	host.enter_observer(&"player:test")
	adapter.attach_host(s, host)
	check(d.observers.get(&"battlefield:glass_shoal", &"") == &"glass_shoal", "观测中的 L0 宿主镜像为 defense 观测井")
	var blocked_spawn: Dictionary = d.register_pirate(s, &"auto", &"glass_shoal")
	check(not bool(blocked_spawn.ok) and int(d.pirate_metrics().skipped_observed) >= 1, "宿主观测中的井不凭空生成海盗")
	host.leave_observer(&"player:test")
	check(not d.observers.has(&"battlefield:glass_shoal"), "最后观察者离开（L1）后清除 defense 观测镜像")
	host.enter_observer(&"player:test")
	check(d.observers.get(&"battlefield:glass_shoal", &"") == &"glass_shoal", "观察者重新进入 L0 后恢复镜像")
	adapter.detach_host(host)
	check(adapter.host_count() == 0, "detach_host 后不再监听")
	# 与战场侧 RpgBattleDefenseBridge 共存：宿主已挂桥接时默认不重复监听伤害事件（避免同次命中双报），可用选项覆盖。
	var bridge_host: Variant = HostScript.new(&"glass_shoal")
	bridge_host.name = "DefenseBridgeCoexistHost"
	root.add_child(bridge_host)
	bridge_host.set("defense_bridge", RefCounted.new())
	check(adapter.attach_host(s, bridge_host) and not adapter.is_listening_to(bridge_host), "宿主已有战场侧桥接时适配器默认不重复监听伤害事件")
	check(adapter.poll_host(s, bridge_host) == 0, "共存模式下轮询不重复上报")
	adapter.detach_host(bridge_host)
	check(adapter.attach_host(s, bridge_host, {"listen_damage": true}) and adapter.is_listening_to(bridge_host), "可用 listen_damage 显式覆盖共存策略")
	adapter.detach_host(bridge_host)
	bridge_host.queue_free()
	host.queue_free()
	await process_frame
	await process_frame

func _pirate_killed_in_battle() -> void:
	var w := Support.new_world()
	var s: UniverseState = w.s
	var d: Defense = w.d
	check(d.observers.is_empty(), "新局无宿主观测镜像")
	var adapter: Adapter = Adapter.new()
	adapter.setup(s)
	var spawn: Dictionary = d.register_pirate(s, &"recruit", &"shattered_rim")
	check(bool(spawn.ok), "海盗团建档（pirate_1）")
	var pirate_org: StringName = spawn.org_id
	# 清剿舰：启明卫队舰船在碎星边缘，通缉海盗团赋予合法交战依据。
	d.register_ship(s, &"sweeper", {"org": &"qiming_guard", "name": "清剿舰", "class": &"patrol", "armed": true,
		"hp": 500, "max_hp": 500, "well": &"shattered_rim", "station": &"", "state": &"space"})
	adapter.bind_ship_entity(s, &"sweeper", &"sweeper")
	adapter.bind_ship_entity(s, &"pirate_boat", &"pirate_ship_1")
	check(not adapter.can_fire(s, &"sweeper", &"pirate_boat", &"shattered_rim"), "未授权时政府舰不自动攻击海盗团")
	d.add_wanted(s, &"qiming_civil", pirate_org, &"shattered_rim", [], -1, 1, "fixture")
	var allowed: Dictionary = adapter.judge(s, "fire", &"sweeper", &"pirate_boat", &"shattered_rim")
	check(bool(allowed.allowed) and bool(allowed.lawful) and allowed.basis == "wanted" and allowed.target_class == &"pirate", "通缉授权后可按海盗类别攻击")
	check(bool(adapter.judge_hit(s, &"sweeper", &"pirate_boat", &"shattered_rim").allow), "合法通缉命中放行")
	var service: BattleService = BattleService.new()
	service.setup(s)
	service.set_container(root)
	var host: Variant = service.create_host(&"shattered_rim", false)
	check(adapter.attach_host(s, host), "监听碎星边缘海盗战宿主")
	var shooter: Variant = _spawn_fighter(host, 0, Vector2.ZERO, "Sweeper", &"sweeper", 500, true)
	var target: Variant = host.spawn_ship(BattleSupport.make_ship(1, Vector2(150, 0), "PirateBoat", null,
		BattleSupport.make_loadout(25, 0.0), false), {"entity_id": &"pirate_boat"})
	check(shooter != null and target != null, "宿主生成清剿舰与海盗艇")
	await physics_frame
	await physics_frame
	var cleared := false
	var ticks := 0
	for step in 180:
		host.advance_to(step)
		d.advance(s, step)
		ticks = step
		if int(host.last_event_seq()) >= 1:
			break
	check(int(host.last_event_seq()) >= 1, "真实弹道命中海盗艇（%d tick）" % ticks)
	check(d.pirates.crews[pirate_org].state == &"defeated" and d.orgs[pirate_org].status == &"defeated", "真实致命击杀触发 record_pirate_cleared 并标记团伙失能")
	check(d.ships.pirate_ship_1.state == &"lost" and d.ships.pirate_ship_1.hp == 0, "海盗艇在防务记录中标记 lost")
	check(d.pirate_metrics().cleared == 1 and int(d.pirate_pools()[2].cleared_until) == ticks + 3600, "清剿计入指标并让来源池进入 3600 tick 冷却")
	check(d.attacks.cases.is_empty() and s.reputation.rating(&"shattered_freeport", &"qiming_guard") == 0, "击毁海盗不走袭商案件/不扣船东信誉")
	check(adapter.total_events == 1 and adapter.ignored_events == 0, "致命事件只处理一次（combatant_died 不重复清剿）")
	var reingest: Dictionary = adapter.ingest_event(s, host.get_damage_events()[0], host)
	check(bool(reingest.get("duplicate", false)) and d.pirate_metrics().cleared == 1, "重放击杀事件不重复清剿")
	# 清剿后冷却内不再生成同区海盗。
	var blocked: Dictionary = d.register_pirate(s, &"auto", &"shattered_rim")
	check(not bool(blocked.ok) and int(d.pirate_metrics().skipped_cooldown) >= 1, "清剿后该区域冷却内不补刷海盗")
	adapter.detach_all()
	service.clear()
	host = null
	await process_frame
	await process_frame

func _criminal_collapse_through_battle() -> void:
	var w := Support.new_world()
	var s: UniverseState = w.s
	var d: Defense = w.d
	var adapter: Adapter = Adapter.new()
	adapter.setup(s)
	var cid := &"crimson_chain"
	# 先关闭全部据点、切断全部渠道：组织进入衰弱；只剩可战编队（在修队因基地失守不再阻止终局）。
	check(bool(d.disable_stronghold(s, cid, &"red_anchor", &"player", 0, &"occupied").ok), "占领赤锚坞")
	check(bool(d.disable_stronghold(s, cid, &"glass_cache", &"player", 0).ok), "关闭浅滩暗库")
	check(bool(d.cut_channel(s, cid, &"dock_recruits", &"player", 0).ok), "切断黑市招募")
	check(bool(d.cut_channel(s, cid, &"smuggler_run", &"player", 0).ok), "切断走私补给线")
	check(d.criminal_org(cid).status == &"weakened" and d.criminals.collapse_log.is_empty(), "据点与渠道关闭后组织衰弱但尚未覆灭")
	check(d.collapse_check(s, cid).blocking.size() == 2, "阻止终局的仅剩赤链一队、二队")
	# 把三艘犯罪组织舰压到 8 HP 并放入浅滩井，由清剿舰真实逐舰击毁。
	for ship_id in [&"chain_a", &"chain_b", &"chain_c"]:
		d.set_ship_state(s, ship_id, &"space", {"hp": 8, "well": &"glass_shoal", "station": &""})
		adapter.bind_ship_entity(s, ship_id, ship_id)
	d.register_ship(s, &"avenger", {"org": &"qiming_guard", "name": "清剿舰", "class": &"patrol", "armed": true,
		"hp": 500, "max_hp": 500, "well": &"glass_shoal", "station": &"", "state": &"space"})
	adapter.bind_ship_entity(s, &"avenger", &"avenger")
	d.add_wanted(s, &"qiming_civil", cid, &"glass_shoal", [&"criminal"], -1, 1, "fixture")
	check(bool(adapter.judge_hit(s, &"avenger", &"chain_a", &"glass_shoal").allow), "通缉下清剿舰可合法命中犯罪组织舰")
	var service: BattleService = BattleService.new()
	service.setup(s)
	service.set_container(root)
	var host: Variant = service.create_host(&"glass_shoal", false)
	adapter.attach_host(s, host)
	var shooter: Variant = _spawn_fighter(host, 0, Vector2.ZERO, "Avenger", &"avenger", 500, true)
	check(shooter != null, "宿主生成清剿舰")
	var targets: Array = []
	var x := 170.0
	for entity_id in [&"chain_a", &"chain_b", &"chain_c"]:
		var target: Variant = host.spawn_ship(BattleSupport.make_ship(1, Vector2(x, 0), "Target_" + String(entity_id), null,
			BattleSupport.make_loadout(8, 0.0), false), {"entity_id": entity_id})
		targets.append(target)
		x += 100.0
	await physics_frame
	await physics_frame
	var seen := 0
	var timeline: Array = []
	var last_tick := 0
	for step in 300:
		host.advance_to(step)
		d.advance(s, step)
		last_tick = step
		var seq: int = host.last_event_seq()
		if seq > seen:
			seen = seq
			var ev: Dictionary = host.get_damage_events()[seq - 1]
			timeline.append({"seq": seq, "entity": String(ev.get("target_key", "")), "lethal": bool(ev.get("lethal", false)),
				"status": d.criminal_org(cid).status, "log": d.criminals.collapse_log.size(),
				"squads": {"first": d.criminal_org(cid).squads.chain_first.state, "second": d.criminal_org(cid).squads.chain_second.state}})
		if d.criminal_org(cid).status == &"collapsed":
			break
	check(timeline.size() == 3, "真实弹道逐舰击毁三艘犯罪组织舰（实际致命事件 %d）" % timeline.size())
	if timeline.size() == 3:
		check(timeline[0].entity == "chain_a" and timeline[0].lethal and timeline[0].status == &"weakened" and int(timeline[0].log) == 0, "击毁赤链一队首舰：同队仍有可战舰，不整队失能、不覆灭")
		check(timeline[0].squads.first == &"ready", "单舰损失不把多舰编队整队标记 destroyed")
		check(timeline[1].entity == "chain_b" and timeline[1].lethal and timeline[1].status == &"weakened" and int(timeline[1].log) == 0, "击毁赤链一队末舰：一队失能，但二队仍在，不覆灭")
		check(timeline[1].squads.first == &"destroyed", "末舰被击毁后编队标记 destroyed")
		check(timeline[2].entity == "chain_c" and timeline[2].lethal and timeline[2].status == &"collapsed" and int(timeline[2].log) == 1, "击毁最后一支可战编队：三条件同时满足，在同一 tick 提交覆灭事务")
		check(timeline[2].squads.second == &"destroyed", "赤链二队标记 destroyed")
	check(d.criminal_org(cid).status == &"collapsed" and int(d.criminal_org(cid).collapsed_tick) == last_tick, "覆灭 tick 与最后真实击杀一致")
	check(d.criminals.collapse_log.size() == 1, "终局记录唯一")
	if not d.criminals.collapse_log.is_empty():
		var rec: Dictionary = d.criminals.collapse_log[0]
		check(rec.basis.strongholds_closed and rec.basis.channels_cut and rec.basis.squads_incapable and int(rec.tick) == last_tick, "覆灭记录三条件依据与 tick 来自真实战场结果")
		check(rec.cancelled_orders.is_empty() and int(rec.loot) == 420, "覆灭事务处理托管资金（420 Cr）")
	check(d.ships.chain_a.state == &"lost" and d.ships.chain_b.state == &"lost" and d.ships.chain_c.state == &"lost", "被击毁舰船保留在册并标记 lost")
	check(d.ships.chain_d.state == &"surrender" and d.criminal_org(cid).squads.chain_third.state == &"surrendered", "覆灭事务把在修编队/舰转为投降")
	check(not bool(d.apply_criminal_recruit(s, cid, 1).ok) and d.apply_criminal_recruit(s, cid, 1).code == "collapsed", "终局后旧招募事件被拒")
	check(d.attacks.cases.is_empty(), "击毁犯罪组织舰不进入商船袭击案件")
	check(adapter.total_events == 3 and adapter.ignored_events == 0, "三发致命事件均只处理一次")
	# 直接绑定编队实体的简化路径：实体=编队 ID 时致命事件直接使该编队失能。
	var w2 := Support.new_world()
	var s2: UniverseState = w2.s
	var d2: Defense = w2.d
	var adapter2: Adapter = Adapter.new()
	adapter2.setup(s2)
	adapter2.bind_entity(s2, &"chain_first", &"crimson_chain", {"squad": &"chain_first"})
	adapter2.bind_entity(s2, &"qiming_guard", &"qiming_guard")
	var fake := {"seq": 5, "well_id": &"shattered_rim", "tick": 60, "attacker_key": &"qiming_guard", "target_key": &"chain_first",
		"shield_damage": 0.0, "hull_damage": 50, "hp_after": 0, "lethal": true, "weapon": &"projectile"}
	var res: Dictionary = adapter2.ingest_event(s2, fake)
	check(bool(res.criminal.get("result", {}).get("ok", false)) and d2.criminal_org(&"crimson_chain").squads.chain_first.state == &"destroyed", "编队实体致命事件直接使对应编队失能")
	check(adapter2.ingest_event(s2, fake).duplicate == true, "无宿主直接投喂事件同样按序号幂等")
	# 适配器绑定快照恢复：新适配器恢复后可继续解析实体。
	var snap: Dictionary = adapter.snapshot()
	var restored: Adapter = Adapter.new()
	check(restored.restore(s, snap) and restored.resolve(s, &"chain_a").get("actor") == cid and restored.entity_key_for_ship(&"avenger") == &"avenger", "适配器绑定快照恢复后可解析实体")
	check(not restored.restore(s, {"version": 99}) and restored.resolve(s, &"chain_a").get("actor") == cid, "非法适配器快照被拒且不破坏现有绑定")
	adapter.detach_all()
	adapter2.detach_all()
	service.clear()
	host = null
	await process_frame
	await process_frame
