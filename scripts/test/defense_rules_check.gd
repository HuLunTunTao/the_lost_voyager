extends "res://scripts/test/counted_check_tree.gd"

## 防务规则回归：组织权限、关系与交战规则、袭商案件（计分/去重/政府政策开与关/敌对/同主体/无政府/合法/无兵/读档重放）。
const Support := preload("res://scripts/test/defense_test_support.gd")
const Defense := preload("res://scripts/rpg/rpg_defense.gd")

func _run() -> void:
	_access_and_relations()
	_attack_policy_on()
	_attack_policy_off_and_hostile()
	_attack_same_entity_and_no_government()
	_attack_victim_response_and_legal()
	_attack_restore_replay()
	done("defense_rules")

func _world(protected: Array = [], versions: Dictionary = {}) -> Dictionary:
	return Support.new_world(protected, versions)

func _access_and_relations() -> void:
	var w := _world([&"qiming_hub"], {&"qiming_hub": 3})
	var s: UniverseState = w.s
	var d: Defense = w.d
	# 既有五组织保留原 ID 与类型；玩家初始无军权。
	check(s.military.has(&"qiming_guard") and s.military.qiming_guard.kind == &"government", "启明星域卫队为政府军并保留原 ID")
	check(s.military.shield_escort.kind == &"company" and s.military.independent_wing.kind == &"independent", "企业军与独立部队类型区分")
	check(not OrganizationAccess.new(s).commands(s.military.qiming_guard), "初始玩家无卫队指挥权")
	# 民事值勤授权与信誉不授予军权。
	s.public_security.mandates[&"qiming_civil"] = true
	s.reputation.record(s, &"qiming_civil", &"player", 12, "夹具", "defense-test-mandate")
	check(s.public_security.mandates.has(&"qiming_civil"), "已登记公共安全值勤授权")
	check(not OrganizationAccess.new(s).commands(s.military.qiming_guard), "仅有公共安全值勤授权不能指挥卫队")
	var auth_civ := OrganizationAccess.military_authority(s, &"qiming_guard", &"player", &"guard", &"qiming_hub")
	check(not auth_civ.ok and auth_civ.code == "forbidden", "军事授权接口拒绝民事授权者")
	check(not d.issue_order(s, &"player", &"qiming_guard", {"kind": &"guard", "well": &"qiming_hub", "station": &"qiming_station"}).ok, "无军权者下达守站令被拒")
	Support.make_player_leader(s)
	check(OrganizationAccess.new(s).commands(s.military.qiming_guard), "政府首脑通过上级控制指挥卫队")
	check(OrganizationAccess.military_authority(s, &"qiming_guard", &"player", &"guard", &"qiming_hub").ok, "政府首脑可下达军令")
	check(not OrganizationAccess.new(s).commands(s.military.iron_guard), "玩家不控制赤铁防卫军")
	check(not OrganizationAccess.military_authority(s, &"independent_wing", &"player", &"patrol", &"").ok, "独立部队不受政府直接指挥")
	# 默认关系：不主动攻击中立；可显式非法袭击但不能绕过硬保护。
	check(not d.can_fire(s, &"player", &"stlg", &"qiming_hub"), "默认不攻击中立商船")
	var manual := d.relation_check(s, "fire", &"player", &"stlg", &"qiming_hub", {"manual": true})
	check(bool(manual.allowed) and not bool(manual.lawful) and manual.basis == "illegal_attack", "玩家可显式实施非法袭击并标记违法")
	check(not d.can_fire(s, &"player", &"player", &"qiming_hub", {"manual": true}), "显式开火不能绕过同方禁令")
	d.set_story_protection(s, &"bystander", true, "沉沙湾民事联络角色")
	check(not d.can_fire(s, &"player", &"bystander", &"qiming_hub", {"manual": true}), "显式开火不能绕过剧情保护")
	check(d.relation_check(s, "fire", &"player", &"bystander", &"qiming_hub", {"manual": true}).basis == "story_protect", "剧情保护作为硬禁令")
	d.set_story_protection(s, &"bystander", false)
	# 停战与战争按井范围、版本、到期生效；硬禁令优先于战争许可。
	var rev0: int = d.relation_revision()
	d.declare_war(s, &"qiming_civil", &"iron_civil", &"qiming_hub", [&"military"], -1, 2, "fixture")
	d.set_truce(s, &"qiming_civil", &"iron_civil", &"qiming_hub", 200, 3, "fixture")
	check(d.relation_revision() > rev0, "关系写入使版本自增")
	var truce := d.relation_check(s, "damage", &"qiming_guard", &"iron_guard", &"qiming_hub", {"manual": true})
	check(not bool(truce.allowed) and truce.basis == "truce" and bool(truce.prohibition), "停战禁令拒绝新伤害且不可用显式开火绕过")
	check(not d.can_fire(s, &"iron_guard", &"qiming_guard", &"qiming_hub"), "停战双向禁止")
	check(d.can_fire(s, &"qiming_guard", &"iron_guard", &"red_iron_belt", {"manual": false}) == false, "范围外未授权仍默认不攻击")
	d.declare_war(s, &"qiming_civil", &"iron_civil", &"red_iron_belt", [&"military"], -1, 4, "fixture")
	check(d.can_fire(s, &"qiming_guard", &"iron_guard", &"red_iron_belt"), "授权区域内政府军可交战")
	check(not d.can_fire(s, &"qiming_guard", &"iron_guard", &"amber_forge"), "越界重新判定：授权区外不可交战")
	check(not d.can_fire(s, &"qiming_guard", &"stlg", &"red_iron_belt"), "战争许可按目标类别限制，不波及商船")
	d.declare_war(s, &"qiming_civil", &"iron_civil", &"amber_forge", [], -1, 5, "fixture")
	check(not d.can_fire(s, &"qiming_guard", &"shield_escort", &"amber_forge", {"manual": true}), "同方企业军仍禁止友伤")
	# 停战到期：推进到 200 tick 后自动失效。
	d.advance(s, 200)
	check(d.can_fire(s, &"qiming_guard", &"iron_guard", &"qiming_hub"), "停战到期后许可重新生效")
	# 海盗 ↔ 受保护犯罪组织：双向互不攻击（硬禁令优先于劫掠/通缉/战争）。
	var pirate := d.register_pirate(s, &"auto", &"shattered_rim")
	check(bool(pirate.ok), "显式海盗建档成功")
	var pid: StringName = pirate.org_id
	check(not d.can_fire(s, pid, &"crimson_chain", &"shattered_rim"), "海盗默认不攻击受保护犯罪组织")
	check(not d.can_fire(s, pid, &"crimson_chain", &"shattered_rim", {"manual": true}), "海盗手动开火也禁伤犯罪组织")
	check(not d.can_damage(s, &"crimson_chain", pid, &"shattered_rim", {"manual": true}), "犯罪组织禁伤海盗（反向）")
	d.declare_war(s, &"crimson_chain", pid, &"shattered_rim", [], -1, 9, "fixture")
	check(d.relation_check(s, "damage", &"crimson_chain", pid, &"shattered_rim").basis == "non_aggression", "互保硬禁令优先于战争许可")
	check(d.can_fire(s, pid, &"stlg", &"shattered_rim", {"target_class": &"merchant"}), "海盗对普通商船有劫掠许可")
	check(d.relation_check(s, "fire", pid, &"stlg", &"shattered_rim").basis == "plunder", "劫掠许可依据")
	# 自卫、护航、通缉。
	var fresh := _world()
	var s2: UniverseState = fresh.s
	var d2: Defense = fresh.d
	check(not d2.can_protect(s2, &"qiming_guard", &"stlg", &"qiming_hub"), "未受托护航不主动保护商船")
	d2.authorize_escort(s2, &"qiming_guard", &"stlg", &"qiming_hub", -1, 2, "fixture")
	check(d2.can_protect(s2, &"qiming_guard", &"stlg", &"qiming_hub"), "受托护航后可保护")
	check(not d2.can_fire(s2, &"qiming_guard", &"player", &"qiming_hub"), "未被侵害时护航不取得攻击许可")
	d2.add_self_defense(s2, &"stlg", &"player", &"qiming_hub", -1, [], 1, "fixture")
	check(d2.can_fire(s2, &"stlg", &"player", &"qiming_hub"), "自卫依据允许反击袭击者")
	check(d2.can_fire(s2, &"qiming_guard", &"player", &"qiming_hub"), "受托护航在被护方受袭时依法响应")
	d2.add_wanted(s2, &"qiming_civil", &"crimson_chain", &"shattered_rim", [&"criminal"], -1, 1, "fixture")
	check(d2.can_fire(s2, &"qiming_guard", &"crimson_chain", &"shattered_rim"), "通缉许可按目标类别生效")
	check(not d2.can_fire(s2, &"qiming_guard", &"stlg", &"shattered_rim"), "通缉不波及无关商船")
	check(CivicReputation.valid_actor(s2, &"qiming_guard") and CivicReputation.valid_actor(s2, &"crimson_chain"), "信誉主体接受军事组织与犯罪组织")
	check(CivicReputation.valid_actor(s, pid), "信誉主体接受海盗组织")

func _attack_policy_on() -> void:
	var w := _world([&"qiming_hub"], {&"qiming_hub": 5})
	var s: UniverseState = w.s
	var d: Defense = w.d
	var stub: Support.PolicyBookStub = w.policy
	check(RpgDefense.policy_protects(s, &"qiming_hub") and RpgDefense.policy_version(s, &"qiming_hub") == 5, "政策桩按井返回开关与版本")
	# 未命中/无伤害不成立。
	var zero := d.report_attack(s, {"attacker": &"player", "target": &"express1", "well": &"qiming_hub", "event": 1, "kind": &"hit", "damage": 0})
	check(bool(zero.ok) and zero.code == "ignored" and d.attack_case(0).is_empty(), "零伤害命中不立案")
	# 首击：船东 -12，政府 -8；船东必响应（无兵记录未响应，不生成援军）；政府有 C 舰在岗外可派。
	var first := d.report_attack(s, {"attacker": &"player", "ship": &"player_fighter", "target": &"express1",
		"well": &"qiming_hub", "tick": 100, "event": 2, "kind": &"hit", "damage": 24, "weapon": &"projectile", "order": 0})
	check(bool(first.ok) and bool(first.opened) and first.case_id == 1, "首次有效命中成立案件 #1")
	check(int(first.observer_deltas.get(&"stlg", 0)) == -12 and int(first.observer_deltas.get(&"qiming_civil", 0)) == -8, "首击船东 -12、政府 -8")
	check(s.reputation.rating(&"stlg", &"player") == -12 and s.reputation.rating(&"qiming_civil", &"player") == -8, "信誉方向为观察方对责任人")
	check(bool(first.victim_response.applicable) and not bool(first.victim_response.dispatched) and String(first.victim_response.reason).contains("未响应"), "船东无在场兵力记录未响应且不生成援军")
	check(bool(first.government_response.applicable) and bool(first.government_response.dispatched), "保护贸易生效且政府有可用兵力时派出执法")
	check(first.government_response.cross_border == false and first.government_response.well == &"qiming_hub", "政府执法限于事发井，不自动越境")
	check(int(first.government_response.order_id) > 0 and first.government_response.policy_version == 5, "执法响应生成真实军令并记录事发政策版本")
	var gov_order := d.order_view(s, int(first.government_response.order_id))
	check(not gov_order.is_empty() and gov_order.type == &"attack" and gov_order.current.well == &"qiming_hub", "执法军令为进攻段且限定事发井")
	check(Array(first.government_response.ships) == [&"qiming_guard_c"], "政府派出空闲的 C 舰，保留 A/B 守站")
	# 重复提交同事件：幂等，不新开案件不重复扣分。
	var dup := d.report_attack(s, {"attacker": &"player", "target": &"express1", "well": &"qiming_hub", "tick": 101, "event": 2, "kind": &"hit", "damage": 24})
	check(bool(dup.ok) and bool(dup.duplicate) and dup.case_id == 1 and dup.observer_deltas.is_empty(), "同一事件序号重复提交幂等")
	check(s.reputation.rating(&"stlg", &"player") == -12 and s.reputation.rating(&"qiming_civil", &"player") == -8, "重复事件不重复扣分")
	# 连续命中（激光每帧）不新开案、不再扣分；注意 C 已被占用后政府不再派兵。
	var second := d.report_attack(s, {"attacker": &"player", "target": &"express1", "well": &"qiming_hub", "tick": 102, "event": 3, "kind": &"hit", "damage": 5, "weapon": &"laser"})
	check(bool(second.ok) and not bool(second.opened) and second.case_id == 1 and second.observer_deltas.is_empty(), "连续命中共享案件且不重复扣分")
	check(int(second.case.tier) >= 0 and second.case.tier == &"hit", "案件阶段保持 hit")
	# 同案劫货、击毁只补差额，同一观察方取最重值。
	var loot := d.report_attack(s, {"attacker": &"player", "target": &"express1", "well": &"qiming_hub", "tick": 110, "event": 5, "kind": &"loot", "qty": 3})
	check(bool(loot.ok) and loot.case_id == 1 and int(loot.observer_deltas.get(&"stlg", 0)) == -4 and int(loot.observer_deltas.get(&"qiming_civil", 0)) == -4, "同案劫货补扣至 -16/-12")
	check(s.reputation.rating(&"stlg", &"player") == -16 and s.reputation.rating(&"qiming_civil", &"player") == -12, "劫货后信誉累计正确")
	var wreck := d.report_attack(s, {"attacker": &"player", "target": &"express1", "well": &"qiming_hub", "tick": 120, "event": 6, "kind": &"destroyed"})
	check(bool(wreck.ok) and wreck.case_id == 1 and int(wreck.observer_deltas.get(&"stlg", 0)) == -4 and int(wreck.observer_deltas.get(&"qiming_civil", 0)) == -4, "同案击毁补扣至 -20/-16")
	check(s.reputation.rating(&"stlg", &"player") == -20 and s.reputation.rating(&"qiming_civil", &"player") == -16, "击毁后信誉累计正确")
	check(s.reputation.rating(&"qiming_civil", &"player") < CivicReputation.BAR and not s.reputation.permits(&"qiming_civil", &"player"), "政府关系下降影响个人授权资格")
	check(d.attack_case(1).status == &"closed" and d.attack_case(1).close_reason == "目标被毁", "目标被毁后案件结案")
	# 目标被毁只结案，不撤销追缉许可；自卫/通缉持续到追缉期限（expire_tick）。
	check(d.can_fire(s, &"stlg", &"player", &"qiming_hub"), "目标被毁结案后自卫追击许可保留至追缉期限")
	var again := d.report_attack(s, {"attacker": &"player", "target": &"express1", "well": &"qiming_hub", "tick": 130, "event": 7, "kind": &"hit", "damage": 3})
	check(bool(again.ok) and bool(again.opened) and again.case_id == 2, "结案后再次袭击另开新案")
	# 换目标另案。
	var other := d.report_attack(s, {"attacker": &"player", "target": &"express2", "well": &"qiming_hub", "tick": 135, "event": 4, "kind": &"hit", "damage": 7})
	check(bool(other.ok) and bool(other.opened) and other.case_id == 3, "换受害船另开新案")
	d.close_attack_case(s, 3, "夹具：第二目标脱战结案")
	check(s.reputation.rating(&"stlg", &"player") == -44 and s.reputation.rating(&"qiming_civil", &"player") == -32, "第二、三案首击分别扣分")
	# 事件提交记录不依赖 512 条证据：继续提交超过 512 条其他信誉证据后重放仍幂等。
	for i in 520:
		s.reputation.evidence.push_back("noise/%d" % i)
	while s.reputation.evidence.size() > 512:
		s.reputation.evidence.pop_front()
	var replay := d.report_attack(s, {"attacker": &"player", "target": &"express1", "well": &"qiming_hub", "event": 5, "kind": &"loot", "qty": 3})
	check(bool(replay.duplicate) and replay.case_id == 1 and replay.observer_deltas.is_empty(), "证据滚动后旧事件仍按案件回执去重")
	# 政策快照：首击后关闭政策，不改变既成案件，但新案不再有政府观察者。
	stub.set_policy(&"qiming_hub", false, 6)
	check(d.attack_case(2).snapshot.policy_on == true and d.attack_case(2).snapshot.policy_version == 5, "案件保留事发时政策版本快照")
	var after_off := d.report_attack(s, {"attacker": &"player", "target": &"express2", "well": &"qiming_hub", "tick": 140, "event": 8, "kind": &"hit", "damage": 4})
	check(bool(after_off.ok) and bool(after_off.opened) and after_off.case_id == 4 and not bool(after_off.government_response.applicable), "政策关闭后新案不生成政府处罚与执法")
	check(int(after_off.observer_deltas.get(&"stlg", 0)) == -12 and not after_off.observer_deltas.has(&"qiming_civil"), "政策关闭后只扣船属组织")
	check(Array(after_off.case.observers.keys()) == [&"stlg"], "政策关闭后政府不是案件观察者")
	# 追缉期限到期：所有自卫/通缉许可自动失效，长期关系损失保留。
	d.advance(s, 1941)
	check(not d.can_fire(s, &"stlg", &"player", &"qiming_hub") and not d.can_fire(s, &"qiming_guard", &"player", &"qiming_hub"), "追缉期限到期后停止主动追击")
	check(s.reputation.rating(&"stlg", &"player") == -56 and s.reputation.rating(&"qiming_civil", &"player") == -32, "追缉到期不抹除长期关系损失")

func _attack_policy_off_and_hostile() -> void:
	# 政策关闭：即使有政府与兵力，也不扣政府关系、不生成执法。
	var w := _world()
	var s: UniverseState = w.s
	var d: Defense = w.d
	var off := d.report_attack(s, {"attacker": &"player", "target": &"express1", "well": &"qiming_hub", "tick": 10, "event": 1, "kind": &"hit", "damage": 10})
	check(bool(off.ok) and bool(off.opened), "政策关闭仍可立案")
	check(bool(off.victim_response.applicable) and bool(off.victim_response.dispatched) == false, "船东必响应仍立案（此处无兵）")
	check(not bool(off.government_response.applicable) and String(off.government_response.reason).contains("未生效"), "政策关闭时政府不适用保护贸易")
	check(s.reputation.rating(&"qiming_civil", &"player") == 0 and s.reputation.rating(&"stlg", &"player") == -12, "政策关闭只扣船属组织关系")
	# 敌对：政府对船东明确敌对时，本政策不处罚但仍可触发独立法律（这里无其他独立法律）。
	var w2 := _world([&"red_iron_belt"], {&"red_iron_belt": 2})
	var s2: UniverseState = w2.s
	var d2: Defense = w2.d
	d2.set_attitude(s2, &"iron_civil", &"red_iron_mining", &"hostile", &"red_iron_belt", -1, 1, "fixture")
	check(d2.attitude(s2, &"iron_civil", &"red_iron_mining", &"red_iron_belt") == &"hostile", "登记明确敌对态度")
	var hostile := d2.report_attack(s2, {"attacker": &"player", "target": &"iron", "well": &"red_iron_belt", "tick": 10, "event": 1, "kind": &"hit", "damage": 10})
	check(bool(hostile.ok) and bool(hostile.opened), "对敌对船东的袭击仍成立船主案件")
	check(not bool(hostile.government_response.applicable) and String(hostile.government_response.reason).contains("敌对"), "政府与船东敌对时不适用保护贸易")
	check(s2.reputation.rating(&"iron_civil", &"player") == 0 and s2.reputation.rating(&"red_iron_mining", &"player") == -12, "敌对情形不扣政府关系")
	# 政府关系只看政府与船东，不看玩家与政府是否友好。
	var w3 := _world([&"red_iron_belt"], {&"red_iron_belt": 2})
	var s3: UniverseState = w3.s
	var d3: Defense = w3.d
	s3.reputation.record(s3, &"iron_civil", &"player", 20, "夹具友好友好", "defense-test-friendly")
	d3.add_wanted(s3, &"player", &"red_iron_mining", &"red_iron_belt", [], -1, 1, "fixture")
	check(d3.can_fire(s3, &"player", &"red_iron_mining", &"red_iron_belt"), "夹具：玩家对船东有合法作战许可")
	var friendly := d3.report_attack(s3, {"attacker": &"player", "target": &"iron", "well": &"red_iron_belt", "tick": 10, "event": 1, "kind": &"hit", "damage": 10})
	check(bool(friendly.ok) and friendly.code == "ignored" and friendly.reason.contains("合法作战"), "合法作战不构成袭商，即使玩家原与政府友好")

func _attack_same_entity_and_no_government() -> void:
	# 政府与船主同一主体：一次扣分（取较重档），事件依据与调度合并。
	var w := _world([&"qiming_hub"], {&"qiming_hub": 1})
	var s: UniverseState = w.s
	var d: Defense = w.d
	check(not s.economy.fleet.ships.has(&"gov_convoy"), "夹具：政府船不属于商船队")
	var merged := d.report_attack(s, {"attacker": &"player", "victim_org": &"qiming_civil", "target": &"gov_convoy", "well": &"qiming_hub", "tick": 5, "event": 1, "kind": &"hit", "damage": 9})
	check(bool(merged.ok) and bool(merged.opened), "政府兼船主案件成立")
	check(Array(merged.case.observers.keys()) == [&"qiming_civil"], "同一主体只登记一个观察者")
	check(merged.observer_deltas.size() == 1 and int(merged.observer_deltas.get(&"qiming_civil", 0)) == -12, "同一主体首击只扣一次较重档 -12")
	check(bool(merged.government_response.applicable) and bool(merged.government_response.merged_observer), "同主体合并事件依据与调度")
	var merged_wreck := d.report_attack(s, {"attacker": &"player", "victim_org": &"qiming_civil", "target": &"gov_convoy", "well": &"qiming_hub", "tick": 6, "event": 2, "kind": &"destroyed"})
	check(int(merged_wreck.observer_deltas.get(&"qiming_civil", 0)) == -8 and s.reputation.rating(&"qiming_civil", &"player") == -20, "同主体累计击毁取较重档 -20（不叠加政府档）")
	# 无有效政府：企业治权井（碎星边缘）不适用保护贸易。
	var w2 := _world([&"shattered_rim"], {&"shattered_rim": 4})
	var s2: UniverseState = w2.s
	var d2: Defense = w2.d
	var none := d2.report_attack(s2, {"attacker": &"player", "target": &"rim", "well": &"shattered_rim", "tick": 5, "event": 1, "kind": &"hit", "damage": 12})
	check(bool(none.ok) and bool(none.opened), "企业治权井案件成立")
	check(not bool(none.government_response.applicable) and String(none.government_response.reason).contains("无有效政府"), "无有效政府时不生成政府处罚与执法")
	check(none.observer_deltas.size() == 1 and int(none.observer_deltas.get(&"shattered_freeport", 0)) == -12, "无政府时只扣船属组织")

func _attack_victim_response_and_legal() -> void:
	# 船东有武装所属舰：立即还击（自卫许可 + 系统进攻军令）；政府无空闲兵时记录未派。
	var w := _world([&"qiming_hub"], {&"qiming_hub": 1})
	var s: UniverseState = w.s
	var d: Defense = w.d
	for disabled_id in [&"qiming_guard_c", &"shield_escort_a", &"shield_escort_b", &"shield_escort_c"]:
		d.set_ship_state(s, disabled_id, &"disabled", {"hp": 0})
	var guard := d.register_ship(s, &"stlg_guard", {"org": &"stlg", "name": "星穹快运护卫", "armed": true, "hp": 200, "max_hp": 200, "well": &"qiming_hub", "station": &"qiming_station", "state": &"station"})
	check(not guard.is_empty(), "为船东登记武装所属舰")
	check(d.can_fire(s, &"stlg_guard", &"player", &"qiming_hub") == false, "受袭前船东护卫不主动攻击")
	var res := d.report_attack(s, {"attacker": &"player", "target": &"express1", "well": &"qiming_hub", "tick": 20, "event": 1, "kind": &"hit", "damage": 20})
	check(bool(res.ok) and bool(res.victim_response.dispatched), "船东有在场武装舰时立即响应")
	check(Array(res.victim_response.ships) == [&"stlg_guard"] and int(res.victim_response.order_id) > 0, "船东反击落实为真实军令")
	check(d.can_fire(s, &"stlg_guard", &"player", &"qiming_hub"), "受害船东对袭击者取得自卫许可")
	var counter := d.order_view(s, int(res.victim_response.order_id))
	check(not counter.is_empty() and counter.type == &"attack" and counter.org == &"stlg", "反击军令属于受害组织")
	check(counter.current.well == &"qiming_hub" and counter.current.state in [&"assemble", &"execute"], "反击军在事发井内行动")
	check(not bool(res.government_response.dispatched) and String(res.government_response.reason).contains("驻防约束"), "无空闲政府兵力时记录未派出（守军 A/B 不可抽走）")
	check(s.reputation.rating(&"qiming_civil", &"player") == -8, "政府观察者仍按政策扣分")
	# 政府击败/投降等不会把玩家个人责任转移给无辜船主：另开新案时责任仍记当前事件提交者。
	var other_case := d.report_attack(s, {"attacker": &"stlg", "target": &"rim", "well": &"shattered_rim", "tick": 30, "event": 1, "kind": &"hit", "damage": 5})
	check(bool(other_case.ok) and bool(other_case.opened) and other_case.case.attacker == &"stlg" and other_case.case.victim_org == &"shattered_freeport", "责任按事件提交时的责任人记录，不随后续状态推断")
	check(s.reputation.rating(&"shattered_freeport", &"stlg") == -12, "信誉记在另一组观察方与责任人之间")

func _attack_restore_replay() -> void:
	var w := _world([&"qiming_hub"], {&"qiming_hub": 7})
	var s: UniverseState = w.s
	var d: Defense = w.d
	var res := d.report_attack(s, {"attacker": &"player", "target": &"express1", "well": &"qiming_hub", "tick": 50, "event": 11, "kind": &"hit", "damage": 15})
	check(bool(res.ok) and bool(res.opened), "读档前立案")
	var blob: Dictionary = d.snapshot()
	var before_rating := s.reputation.rating(&"stlg", &"player")
	var before_gov := s.reputation.rating(&"qiming_civil", &"player")
	var fresh := _world()
	var s2: UniverseState = fresh.s
	var d2: Defense = fresh.d
	# 信誉属于既有存档字段，集成时与 defense 快照一起恢复；这里手动带过来。
	s2.reputation.scores = s.reputation.scores.duplicate(true)
	s2.reputation.events = s.reputation.events.duplicate(true)
	s2.reputation.evidence = s.reputation.evidence.duplicate(true)
	check(d2.restore(s2, blob), "防务快照恢复到新世界成功")
	check(d2.attack_case(int(res.case_id)).status == &"active" and d2.tick == 0, "案件与时钟恢复")
	# 恢复后重放同一事件：幂等（不重复扣分、不新开案）。
	var replay := d2.report_attack(s2, {"attacker": &"player", "target": &"express1", "well": &"qiming_hub", "tick": 50, "event": 11, "kind": &"hit", "damage": 15})
	check(bool(replay.ok) and bool(replay.duplicate) and replay.case_id == int(res.case_id), "读档后重放旧事件保持幂等")
	check(s2.reputation.rating(&"stlg", &"player") == before_rating and s2.reputation.rating(&"qiming_civil", &"player") == -8, "读档后信誉一致且重放不重复扣分")
	var next := d2.report_attack(s2, {"attacker": &"player", "target": &"express1", "well": &"qiming_hub", "tick": 60, "event": 12, "kind": &"loot", "qty": 2})
	check(bool(next.ok) and not bool(next.opened) and next.case_id == int(res.case_id) and int(next.observer_deltas.get(&"stlg", 0)) == -4, "读档后同案继续累计升级")
	check(s2.reputation.rating(&"stlg", &"player") == -16 and s2.reputation.rating(&"qiming_civil", &"player") == -12, "读档后升级只补差额")
	check(d2.restore(s2, {"tick": 1}) == false, "不完整快照被拒绝且不破坏当前状态")
	check(d2.attack_case(int(res.case_id)).status == &"active", "拒绝非法快照后保留原状态")
	check(before_gov == -8, "夹具一致性")
