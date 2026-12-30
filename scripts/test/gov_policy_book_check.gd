extends "res://scripts/test/counted_check_tree.gd"

## 第 4.4 节政策事务：定义登记、多辖区增量批次、权限、冲突、生效复核、撤回、历史、存档与财政复核隔离。
const PolicyBook := preload("res://scripts/rpg/rpg_policy_book.gd")
const PolicyDefinition := preload("res://scripts/rpg/rpg_policy_definition.gd")
const Defense := preload("res://scripts/rpg/rpg_defense.gd")

const GOV_QIMING := &"qiming_civil"
const GOV_IRON := &"iron_civil"
const WELL_A := &"red_iron_belt"
const WELL_B := &"amber_forge"
const WELL_C := &"ember_gate"

func _cycles(s: UniverseState, count: int) -> void:
	s.advance_time(float(count * GameClock.PERIOD))

func _make_leader(s: UniverseState, gov_id: StringName = GOV_IRON) -> void:
	s.governance.governments[gov_id].leader = &"player"

func _run() -> void:
	_test_definitions_and_values()
	_test_permissions_and_validation()
	_test_acceptance_example()
	_test_isolation_and_idempotency()
	_test_void_after_holder_and_permission_loss()
	_test_withdraw_and_custom_policy()
	_test_history_snapshot_and_restore()
	_test_legacy_and_fiscal_review()
	_test_service_interface_and_readiness_hook()
	done("gov_policy_book")

func _test_definitions_and_values() -> void:
	var s := UniverseState.create_new()
	var b := s.governance.policy_book(s)
	check(b == s.governance.policy_book(s), "同一世界状态复用同一政策簿")
	check(b.protects(&"qiming_hub") == false and b.protects(&"shattered_rim") == false, "保护贸易未配置默认关闭")
	var ids: Array[StringName] = []
	for definition: PolicyDefinition in b.definitions():
		ids.append(definition.policy_id)
		check(not definition.title.is_empty() and not definition.description.is_empty() and not definition.rule_id.is_empty(), "内置政策定义字段完整：" + String(definition.policy_id))
	check(ids.has(PolicyBook.TAX) and ids.has(PolicyBook.SERVICE) and ids.has(PolicyBook.PROTECT_TRADE), "内置税率、服务、保护贸易定义登记")
	var tax := b.definition(PolicyBook.TAX)
	var service := b.definition(PolicyBook.SERVICE)
	var trade := b.definition(PolicyBook.PROTECT_TRADE)
	check(tax.min_value == 0 and tax.max_value == 800 and tax.step == 100 and tax.accepts(300) and not tax.accepts(450) and not tax.accepts(900), "税率 0%～8% 每次 1 个百分点")
	check(service.value_label(0) == "节约" and service.value_label(1) == "标准" and service.value_label(2) == "充足" and not service.accepts(3), "服务档位枚举")
	check(trade.applicable_authority == PackedStringArray(["government"]) and trade.value_type == &"bool", "保护贸易仅适用政府辖区")
	check(not trade.reserved_fields.is_empty() and not tax.reserved_fields.is_empty(), "预留长期默认、覆盖、临时、到期、预算上限与关联条件字段")
	check(b.effective(&"amber_forge", PolicyBook.TAX) == 500 and b.effective(&"qiming_hub", PolicyBook.TAX) == 400, "统一查询读取现行税率")
	check(b.definition(&"no_such_policy") == null, "未知政策无定义")
	var source := b.effective_source(&"amber_forge", PolicyBook.TAX)
	check(source.source == "initial" and int(source.cycle) == 0 and int(source.value) == 500, "初始现行值带来源与生效星历")
	# 仅登记资源不允许发布：缺少执行器必须阻断。
	var def := PolicyDefinition.new()
	def.policy_id = &"test_enum_notice"
	def.category = "贸易与治安"
	def.title = "测试通航通告"
	def.description = "用于验证新增枚举政策无需第二个页面。"
	def.value_type = &"enum"
	def.options = [{"value": 0, "label": "关闭"}, {"value": 1, "label": "观察"}, {"value": 2, "label": "严管"}]
	def.default_value = 0
	def.rule_id = &"test_enum_notice_rule"
	def.order = 90
	check(b.register_definition(def) and not b.register_definition(def), "登记新枚举政策且拒绝重复 ID")
	_make_leader(s, GOV_QIMING)
	var preview := s.governance.preview_policy_batch(s, GOV_QIMING, &"player", [
		{"well": &"qiming_hub", "policy_id": &"test_enum_notice", "value": 2, "old": 0}])
	check(not preview.ok and preview.errors.size() == 1 and preview.errors[0].code == "missing_executor", "仅登记配置但缺少权威执行器时禁止发布")
	check(b.effective(&"qiming_hub", &"test_enum_notice") == 0, "未生效政策不写入模拟")

func _test_permissions_and_validation() -> void:
	var s := UniverseState.create_new()
	var g := s.governance
	var b := g.policy_book(s)
	var gov: GovernmentState = g.governments[GOV_QIMING]
	gov.leader = &"isa"
	# 玩家指挥军事组织但没有政府立法权。
	s.military.qiming_guard.commander = &"player"
	var visitor_changes := [{"well": &"qiming_hub", "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false}]
	var before_version: int = g.region(&"qiming_hub").version
	var preview := g.preview_policy_batch(s, GOV_QIMING, &"player", visitor_changes)
	check(not preview.ok and preview.errors[0].code == "unauthorized", "军事指挥权不授予政府立法权，普通访客不能发布")
	check(g.policy_permissions(s, GOV_QIMING, &"player").can_view and not g.policy_permissions(s, GOV_QIMING, &"player").can_legislate, "访客可查看公开规则但不能发布")
	var submit := g.submit_policy_batch(s, GOV_QIMING, &"player", visitor_changes)
	check(not submit.ok and g.region(&"qiming_hub").pending.is_empty() and g.region(&"qiming_hub").version == before_version, "越权提交不产生待生效项或版本变化")
	check(g.policy_permissions(s, GOV_QIMING, &"isa").can_legislate, "NPC 政府首脑同样可依法提交")
	# 非法值与跨政府、企业执法政策。
	gov.leader = &"player"
	g.governments[GOV_IRON].leader = &"player"
	var invalid := g.preview_policy_batch(s, GOV_QIMING, &"player", [
		{"well": &"qiming_hub", "policy_id": PolicyBook.TAX, "value": 450},
		{"well": &"qiming_hub", "policy_id": PolicyBook.SERVICE, "value": 9},
		{"well": &"twin_tide", "policy_id": PolicyBook.PROTECT_TRADE, "value": "yes"},
	])
	check(not invalid.ok and invalid.errors.filter(func(row: Dictionary) -> bool: return row.code == "illegal_value").size() == 3, "非法税率、服务档位与布尔值全部阻断并定位到行")
	var cross := g.preview_policy_batch(s, GOV_QIMING, &"player", [
		{"well": &"qiming_hub", "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
		{"well": &"amber_forge", "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
	])
	check(not cross.ok and cross.errors.any(func(row: Dictionary) -> bool: return row.code == "foreign_well" and row.well == WELL_B), "跨政府辖区整批阻断并定位越界井")
	check(g.region(&"qiming_hub").pending.is_empty() and g.region(WELL_B).pending.is_empty(), "失败预检不占用待生效项")
	var rim := g.region(&"shattered_rim")
	var enterprise_guard := g.preview_policy_batch(s, rim.holder, s.enterprise.company(s, String(rim.holder)).manager if s.enterprise.company(s, String(rim.holder)) != null else &"nobody", [
		{"well": rim.well, "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false}])
	check(not enterprise_guard.ok and enterprise_guard.errors.any(func(row: Dictionary) -> bool: return row.code == "authority_not_applicable"), "企业治权不能发布保护贸易等政府执法政策")
	var noop := g.preview_policy_batch(s, GOV_QIMING, &"player", [
		{"well": &"qiming_hub", "policy_id": PolicyBook.TAX, "value": 400, "old": 400}])
	check(not noop.ok and noop.errors.any(func(row: Dictionary) -> bool: return row.code == "noop"), "未改动项被识别为无需变更")
	# 混合辖区切换：多选中的值按井各自保存。
	var multi := g.submit_policy_batch(s, GOV_QIMING, &"player", [
		{"well": &"qiming_hub", "policy_id": PolicyBook.TAX, "value": 400},
		{"well": &"twin_tide", "policy_id": PolicyBook.TAX, "value": 200},
	])
	check(not multi.ok, "无实际变化的重复混合值不产生空批次")

func _test_acceptance_example() -> void:
	var s := UniverseState.create_new()
	# 本用例验证“未接入防务调度”时的缺兵警告分支；撤掉已注入的防务服务与 meta 兼容镜像。
	s.defense = null
	s.remove_meta("defense")
	var g := s.governance
	var b := g.policy_book(s)
	_make_leader(s, GOV_IRON)
	# 甲、乙两井税率 3% 与 5%。
	check(g.region(WELL_A).tax_bps == 300 and g.region(WELL_B).tax_bps == 500, "验收示例：甲井 3%、乙井 5%")
	check(b.definition(PolicyBook.PROTECT_TRADE).applicable_authority.has("government"), "保护贸易适用于政府辖区")
	var changes := [
		{"well": WELL_A, "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
		{"well": WELL_B, "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
		{"well": WELL_A, "policy_id": PolicyBook.SERVICE, "value": 2, "old": 1},
	]
	var preview := g.preview_policy_batch(s, GOV_IRON, &"player", changes, {"effective_cycle": s.clock.cycle + 1})
	check(preview.ok and preview.impact.size() == 3, "验收示例：预览三条改动，税率不变")
	check(preview.impact.all(func(row: Dictionary) -> bool: return row.policy_id != PolicyBook.TAX), "预览不包含未触碰的税率")
	var protected_rows: Array = preview.impact.filter(func(row: Dictionary) -> bool: return row.policy_id == PolicyBook.PROTECT_TRADE)
	check(protected_rows.size() == 2 and protected_rows[0].impact.protected == ["本方", "友好", "中立"] and protected_rows[0].impact.excluded == ["明确敌对"], "保护贸易影响列出保护群体与明确敌对例外")
	check(protected_rows[0].impact.stations == s.get_well(WELL_A).stations.size(), "影响列出受影响站点")
	check(preview.warnings.size() == 2 and preview.warnings[0].code == "readiness_unlinked", "未接入防务调度时以缺兵警告提示且可继续提交")
	var service_row: Dictionary = preview.impact.filter(func(row: Dictionary) -> bool: return row.policy_id == PolicyBook.SERVICE)[0]
	check(int(service_row.impact.cost_old) == 2 and int(service_row.impact.cost_new) == 5 and int(service_row.impact.budget_delta) == -3, "服务档位预览列出 2 → 5 Cr 预算变化")
	var tax_region := g.region(WELL_A)
	var before_gross := int(tax_region.activity.gross)
	check(before_gross == 0, "新局当期尚无成交额")
	var receipt := g.submit_policy_batch(s, GOV_IRON, &"player", changes, {"effective_cycle": s.clock.cycle + 1, "command_id": "demo-1"})
	check(receipt.ok and int(receipt.batch_id) == 1 and int(receipt.cycle) == 1 and receipt.status == "pending", "提交返回批次号与预定生效周期")
	check(g.region(WELL_A).tax_bps == 300 and g.region(WELL_B).tax_bps == 500, "待生效期间现行税率不变")
	check(g.region(WELL_A).service == 1, "待生效期间现行服务不变")
	check(not b.protects(WELL_A) and not b.protects(WELL_B), "保护贸易生效前只读现行值：仍为关闭")
	check(not g.region(WELL_A).pending.is_empty() and int(g.region(WELL_A).pending.rate) == 300 and int(g.region(WELL_A).pending.service) == 2, "逐项待生效记录兼容旧编辑器 rate/service 投影")
	check(g.region(WELL_A).pending_item(PolicyBook.PROTECT_TRADE).batch == 1 and g.region(WELL_B).pending_item(PolicyBook.PROTECT_TRADE).batch == 1, "每项待生效记录带批次引用")
	check(g.pending_policies(s, GOV_IRON).size() == 3, "待生效列表按项列出三条记录")
	check(g.region(WELL_C).pending.is_empty(), "未选择辖区不进入批次")
	_cycles(s, 1)
	check(g.region(WELL_A).tax_bps == 300 and g.region(WELL_B).tax_bps == 500, "生效后税率保持 3% 与 5%")
	check(g.region(WELL_A).service == 2 and g.region(WELL_B).service == 1, "仅甲井服务调至充足")
	check(b.protects(WELL_A) and b.protects(WELL_B) and not b.protects(WELL_C), "保护贸易按提交时井清单生效，新增辖区不自动纳入")
	check(g.region(WELL_A).pending.is_empty() and g.region(WELL_B).pending.is_empty(), "生效后待生效项清空")
	check(g.region(WELL_A).version == 2 and g.region(WELL_B).version == 2, "整批生效每井只提交一次版本")
	var history := g.policy_history(s, GOV_IRON, {"status": "effective"})
	check(history.size() == 3, "历史逐项记录三条生效差异")
	check(history.all(func(row: Dictionary) -> bool: return row.applied and int(row.batch) == 1 and int(row.cycle) == 1), "历史带批次、生效周期与已应用标记")
	var history_service: Dictionary = history.filter(func(row: Dictionary) -> bool: return row.policy_id == "service_level")[0]
	check(int(history_service.old) == 1 and int(history_service.new) == 2 and history_service.well == WELL_A, "历史保存旧值与新值")
	var demand_a := b.patrol_demand(WELL_A)
	check(bool(demand_a.get("enabled", false)) and demand_a.get("government") == GOV_IRON and int(demand_a.get("since_cycle", -1)) == 1, "生效时登记保护贸易巡逻需求")
	check(b.events_since(0).any(func(row: Dictionary) -> bool: return row.kind == "patrol_demand" and row.well == WELL_A and row.enabled), "发布巡逻需求事件供军事与航迹模块消费")
	var snapshot_at_0 := b.policy_snapshot_at(WELL_A, 0, PolicyBook.PROTECT_TRADE)
	var snapshot_at_1 := b.policy_snapshot_at(WELL_A, 1, PolicyBook.PROTECT_TRADE)
	check(snapshot_at_0.value == false and snapshot_at_1.value == true, "事发时法规快照按周期保留旧值")
	var source := b.effective_source(WELL_A, PolicyBook.PROTECT_TRADE)
	check(source.source == "policy_batch" and int(source.batch) == 1 and source.issuer == &"player" and int(source.cycle) == 1, "现行值来源指向生效批次、发布人与时间")
	var messages := s.tablet.messages.entries
	check(messages.any(func(row: Dictionary) -> bool: return String(row.title).contains("批次 #1 已生效")), "生效后通知签发者")
	# 下一期的服务扣费按新档位执行。
	var before_treasury := s.ledger.cash(g.region(WELL_A).treasury)
	g.close_period(s)
	check(before_treasury - s.ledger.cash(g.region(WELL_A).treasury) == 5, "生效后的服务档位沿用每周期 5 Cr 档位成本")
	# 关闭保护贸易同样下周期生效。
	var off := g.submit_policy_batch(s, GOV_IRON, &"player", [
		{"well": WELL_A, "policy_id": PolicyBook.PROTECT_TRADE, "value": false, "old": true},
		{"well": WELL_B, "policy_id": PolicyBook.PROTECT_TRADE, "value": false, "old": true},
	])
	check(off.ok and b.protects(WELL_A), "关闭批次待生效期间现行开关仍为开启")
	_cycles(s, 1)
	check(not b.protects(WELL_A) and not b.protects(WELL_B), "关闭批次生效后开关关闭")
	check(not bool(b.patrol_demand(WELL_A).get("enabled", true)), "关闭生效后巡逻需求同步撤销")
	check(b.events_since(0).any(func(row: Dictionary) -> bool: return row.kind == "patrol_demand" and row.well == WELL_A and not row.enabled), "关闭时发布撤销巡逻需求事件")

func _test_isolation_and_idempotency() -> void:
	var s := UniverseState.create_new()
	var g := s.governance
	var b := g.policy_book(s)
	_make_leader(s, GOV_IRON)
	# 两个互不相干的批次同周期共存：税率批次与保护贸易批次互不覆盖。
	var tax_batch := g.submit_policy_batch(s, GOV_IRON, &"player", [
		{"well": WELL_B, "policy_id": PolicyBook.TAX, "value": 600, "old": 500},
	], {"command_id": "tax-b"})
	check(tax_batch.ok and int(tax_batch.batch_id) == 1, "自动/人工税率批次先行排程")
	var trade_batch := g.submit_policy_batch(s, GOV_IRON, &"player", [
		{"well": WELL_A, "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
		{"well": WELL_B, "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
		{"well": WELL_A, "policy_id": PolicyBook.SERVICE, "value": 2, "old": 1},
	], {"command_id": "trade-ab"})
	check(trade_batch.ok and int(trade_batch.batch_id) == 2, "不相干的保护贸易批次可与税率批次并存")
	check(g.region(WELL_B).pending_item(PolicyBook.TAX).batch == 1 and g.region(WELL_B).pending_item(PolicyBook.PROTECT_TRADE).batch == 2, "同井不同政策项分属各自批次")
	# 同项同周期冲突要求刷新，不覆盖先提交项。
	var conflict := g.preview_policy_batch(s, GOV_IRON, &"player", [
		{"well": WELL_A, "policy_id": PolicyBook.PROTECT_TRADE, "value": false, "old": false}])
	check(not conflict.ok and conflict.errors.any(func(row: Dictionary) -> bool: return row.code == "conflict" and int(row.get("conflict_batch", 0)) == 2), "同项同周期已有待生效项时预检阻断并指出占用批次")
	var conflict_submit := g.submit_policy_batch(s, GOV_IRON, &"player", [
		{"well": WELL_A, "policy_id": PolicyBook.SERVICE, "value": 0, "old": 1}])
	check(not conflict_submit.ok and conflict_submit.errors[0].code == "conflict" and int(conflict_submit.errors[0].conflict_batch) == 2, "同项同周期冲突要求刷新并指出占用批次")
	var off_conflict := g.submit_policy_batch(s, GOV_IRON, &"player", [
		{"well": WELL_A, "policy_id": PolicyBook.PROTECT_TRADE, "value": false, "old": false}])
	check(not off_conflict.ok and off_conflict.errors.any(func(row: Dictionary) -> bool: return row.code == "conflict"), "同项同周期不同值同样被占用阻断")
	# 版本已改变：目标项已变则拒绝；目标项未变且旧值一致才允许合并。
	# 先让税率批次生效，使 WELL_B version 增加且 tax 现行值变化。
	_cycles(s, 1)
	check(g.region(WELL_B).tax_bps == 600 and b.protects(WELL_B) and g.region(WELL_A).service == 2, "两个批次同周期整批生效互不覆盖")
	# 当前 cycle=1；再为 WELL_B 排程 service 批次与 WELL_A tax 批次。
	var next_a := g.submit_policy_batch(s, GOV_IRON, &"player", [
		{"well": WELL_A, "policy_id": PolicyBook.TAX, "value": 400, "old": 300}])
	check(next_a.ok, "下一周期甲井税率批次")
	var stale_old := g.preview_policy_batch(s, GOV_IRON, &"player", [
		{"well": WELL_B, "policy_id": PolicyBook.TAX, "value": 700, "old": 500}], {"effective_cycle": s.clock.cycle + 2})
	check(not stale_old.ok and stale_old.errors.any(func(row: Dictionary) -> bool: return row.code == "stale_old"), "旧值与现行值不符时拒绝")
	var stale_version := g.preview_policy_batch(s, GOV_IRON, &"player", [
		{"well": WELL_B, "policy_id": PolicyBook.SERVICE, "value": 2}], {"base_versions": {"amber_forge": 1}})
	check(not stale_version.ok and stale_version.errors.any(func(row: Dictionary) -> bool: return row.code == "stale_version"), "版本已变且未提供可核对旧值时要求刷新")
	var merge := g.preview_policy_batch(s, GOV_IRON, &"player", [
		{"well": WELL_B, "policy_id": PolicyBook.SERVICE, "value": 2, "old": 1}], {"base_versions": {"amber_forge": 1}})
	check(merge.ok, "版本已变但目标项未变且旧值一致时允许合并")
	var merge_submit := g.submit_policy_batch(s, GOV_IRON, &"player", [
		{"well": WELL_B, "policy_id": PolicyBook.SERVICE, "value": 2, "old": 1}], {"base_versions": {"amber_forge": 1}})
	check(merge_submit.ok, "合并提交成功")
	# 重复提交同一命令只返回原回执，不创建新批次。
	var dup_again := g.submit_policy_batch(s, GOV_IRON, &"player", [
		{"well": WELL_B, "policy_id": PolicyBook.TAX, "value": 600, "old": 500}], {"command_id": "tax-b"})
	check(dup_again.ok and dup_again.duplicate and int(dup_again.batch_id) == int(tax_batch.batch_id) and g.policy_batches(s, GOV_IRON).size() == 4, "重复提交同一命令返回原回执且不新增批次")
	_cycles(s, 2)
	check(g.region(WELL_A).tax_bps == 400 and g.region(WELL_B).tax_bps == 600 and g.region(WELL_B).service == 2, "版本合并与后续批次按序生效")
	check(g.policy_batches(s, GOV_IRON).size() == 4, "总批次数与提交记录一致")

func _test_void_after_holder_and_permission_loss() -> void:
	var s := UniverseState.create_new()
	var g := s.governance
	var b := g.policy_book(s)
	_make_leader(s, GOV_IRON)
	# 乙井在生效前易主：整批三条改动失效，甲井也不生效，允许移除后重新提交。
	var first := g.submit_policy_batch(s, GOV_IRON, &"player", [
		{"well": WELL_A, "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
		{"well": WELL_A, "policy_id": PolicyBook.SERVICE, "value": 2, "old": 1},
		{"well": WELL_B, "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
	], {"command_id": "void-holder"})
	check(first.ok and int(first.batch_id) == 1, "三改动批次已排程")
	var chain := g.preview_policy_batch(s, GOV_IRON, &"player", [
		{"well": WELL_C, "policy_id": PolicyBook.TAX, "value": 600, "old": 500}])
	check(chain.ok, "无关井的批次预检通过")
	check(g.force_transfer(s, WELL_B, GOV_QIMING), "乙井在生效前易主")
	check(g.region(WELL_A).pending.is_empty() and g.region(WELL_B).pending.is_empty() and g.region(WELL_A).service == 1 and not b.protects(WELL_A), "易主立即整批作废：甲井三条改动全部失效")
	var history := g.policy_history(s, GOV_IRON, {"status": "void"})
	check(history.size() == 3 and history.all(func(row: Dictionary) -> bool: return not row.applied), "整批作废历史逐项列出三条未应用差异")
	var batch := b.find_batch(1)
	check(batch.status == "void" and batch.errors.size() == 3, "批次记录失效原因与全部受影响项")
	check(s.tablet.messages.entries.any(func(row: Dictionary) -> bool: return String(row.title).contains("批次 #1 已失效")), "失效后通知签发者")
	var basis := g.region(WELL_A)
	check(g.region(WELL_B).holder == GOV_QIMING and basis.holder == GOV_IRON, "仅乙井易主，甲井仍属原政府")
	# 移除冲突井后重新提交甲井两项。
	var retry := g.submit_policy_batch(s, GOV_IRON, &"player", [
		{"well": WELL_A, "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
		{"well": WELL_A, "policy_id": PolicyBook.SERVICE, "value": 2, "old": 1},
	])
	check(retry.ok and int(retry.batch_id) == 2, "移除冲突井后可重新提交剩余改动")
	_cycles(s, 1)
	check(b.protects(WELL_A) and g.region(WELL_A).service == 2 and not b.protects(WELL_B), "重新提交的甲井改动生效，已易主乙井不生效")
	# 权限失效：签发者失去政府首脑身份后，下一周期边界整批作废。
	_make_leader(s, GOV_QIMING)
	var loss := g.submit_policy_batch(s, GOV_QIMING, &"player", [
		{"well": &"qiming_hub", "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
		{"well": &"twin_tide", "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
	], {"command_id": "void-auth"})
	check(loss.ok, "启明政府两辖区保护贸易批次排程")
	g.governments[GOV_QIMING].leader = &"ajiu"
	_cycles(s, 1)
	check(not b.protects(&"qiming_hub") and not b.protects(&"twin_tide") and g.region(&"qiming_hub").pending.is_empty(), "签发者失去权限后整批失效")
	var void_entry := g.policy_history(s, GOV_QIMING, {"status": "void"})
	check(void_entry.size() == 2 and void_entry[0].reason.contains("权限已失效"), "权限失效历史写明原因")
	check(s.tablet.messages.entries.any(func(row: Dictionary) -> bool: return String(row.title).contains("批次 #%d 已失效" % int(loss.batch_id))), "权限失效通知签发者")

func _test_withdraw_and_custom_policy() -> void:
	var s := UniverseState.create_new()
	var g := s.governance
	var b := g.policy_book(s)
	_make_leader(s, GOV_QIMING)
	var receipt := g.submit_policy_batch(s, GOV_QIMING, &"player", [
		{"well": &"qiming_hub", "policy_id": PolicyBook.SERVICE, "value": 2, "old": 1},
		{"well": &"qiming_hub", "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
	], {"command_id": "withdraw-1"})
	check(receipt.ok, "撤回夹具批次已排程")
	var unauthorized := g.withdraw_policy_batch(s, GOV_QIMING, &"ajiu", int(receipt.batch_id))
	check(not unauthorized.ok and not g.region(&"qiming_hub").pending.is_empty(), "无权者不能撤回待生效批次")
	var withdrawn := g.withdraw_policy_batch(s, GOV_QIMING, &"player", int(receipt.batch_id))
	check(withdrawn.ok and g.region(&"qiming_hub").pending.is_empty(), "有权者撤回后待生效项清空")
	check(g.region(&"qiming_hub").service == 1 and not b.protects(&"qiming_hub"), "撤回不改变现行值")
	var history := g.policy_history(s, GOV_QIMING, {"status": "withdrawn"})
	check(history.size() == 2 and history.all(func(row: Dictionary) -> bool: return not row.applied and row.reason == "签发者撤回"), "撤回历史逐项记录原因")
	check(s.tablet.messages.entries.any(func(row: Dictionary) -> bool: return String(row.title).contains("批次 #%d 已撤回" % int(receipt.batch_id))), "撤回后通知签发者")
	var replay := g.submit_policy_batch(s, GOV_QIMING, &"player", [
		{"well": &"qiming_hub", "policy_id": PolicyBook.SERVICE, "value": 2, "old": 1},
		{"well": &"qiming_hub", "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
	], {"command_id": "withdraw-1"})
	check(replay.ok and replay.duplicate and replay.status == "withdrawn" and g.region(&"qiming_hub").pending.is_empty(), "撤回后重放同一命令只返回原回执，不重新排程")
	var auto_resubmit := g.submit_policy_batch(s, GOV_QIMING, &"player", [
		{"well": &"qiming_hub", "policy_id": PolicyBook.SERVICE, "value": 2, "old": 1},
		{"well": &"qiming_hub", "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
	])
	check(auto_resubmit.ok and not auto_resubmit.duplicate and int(auto_resubmit.batch_id) == 2 and g.region(&"qiming_hub").pending_item(PolicyBook.SERVICE).get("batch", 0) == 2, "撤回后同周期重新提交相同改动生成新批次而非旧回执")
	check(g.withdraw_policy_batch(s, GOV_QIMING, &"player", 2).ok, "清理重提批次")
	_cycles(s, 1)
	check(g.region(&"qiming_hub").service == 1 and not b.protects(&"qiming_hub"), "已撤回批次到周期边界也不生效")
	# 新增测试枚举政策：无需第二个页面，执行器注册后可发布并实际执行；条件不满足则整批失效。
	var def := PolicyDefinition.new()
	def.policy_id = &"test_enum_notice"
	def.category = "贸易与治安"
	def.title = "测试通航通告"
	def.description = "验证新增枚举政策沿用统一草案、历史与执行器。"
	def.value_type = &"enum"
	def.options = [{"value": 0, "label": "关闭"}, {"value": 1, "label": "观察"}, {"value": 2, "label": "严管"}]
	def.default_value = 0
	def.rule_id = &"test_enum_notice_rule"
	def.conditions = PackedStringArray(["zone_open"])
	def.order = 90
	b.register_definition(def)
	var executed: Array[Dictionary] = []
	b.register_executor(&"test_enum_notice_rule", func(state: UniverseState, batch: Dictionary, item: Dictionary) -> void:
		executed.append({"batch": int(batch.id), "item": item.duplicate(true)}))
	check(not g.submit_policy_batch(s, GOV_QIMING, &"player", [
		{"well": &"qiming_hub", "policy_id": &"test_enum_notice", "value": 2, "old": 0}]).ok, "缺少条件校验器时禁止发布")
	var condition_open := [true]
	b.register_condition(&"zone_open", func(_state: UniverseState, _well: StringName, _value: Variant, _actor: StringName) -> bool:
		return bool(condition_open[0]))
	var custom := g.submit_policy_batch(s, GOV_QIMING, &"player", [
		{"well": &"qiming_hub", "policy_id": &"test_enum_notice", "value": 2, "old": 0},
		{"well": &"twin_tide", "policy_id": &"test_enum_notice", "value": 1, "old": 0},
	])
	check(custom.ok and b.effective(&"qiming_hub", &"test_enum_notice") == 0, "测试枚举政策可排程且待生效期间不改现行值")
	_cycles(s, 1)
	check(b.effective(&"qiming_hub", &"test_enum_notice") == 2 and b.effective(&"twin_tide", &"test_enum_notice") == 1, "统一批次提交测试枚举政策的各井值")
	check(executed.size() == 2 and executed[0].item.value == 2 and executed[1].item.value == 1, "权威执行器收到每项生效载荷")
	check(b.format_value(&"test_enum_notice", 2) == "严管" and b.effective_source(&"qiming_hub", &"test_enum_notice").batch == int(custom.batch_id), "枚举显示与来源复用统一查询")
	# 条件不再满足：整批作废。
	var conditional := g.submit_policy_batch(s, GOV_QIMING, &"player", [
		{"well": &"qiming_hub", "policy_id": &"test_enum_notice", "value": 0, "old": 2},
		{"well": &"twin_tide", "policy_id": &"test_enum_notice", "value": 0, "old": 1},
	])
	check(conditional.ok, "测试枚举政策关闭批次排程")
	condition_open[0] = false
	_cycles(s, 1)
	check(b.effective(&"qiming_hub", &"test_enum_notice") == 2 and b.effective(&"twin_tide", &"test_enum_notice") == 1, "关联条件不再满足时整批作废")
	check(g.policy_history(s, GOV_QIMING, {"status": "void"}).any(func(row: Dictionary) -> bool: return row.reason.contains("关联条件不再满足")), "条件失效历史写明原因")

func _test_history_snapshot_and_restore() -> void:
	var s := UniverseState.create_new()
	var g := s.governance
	var b := g.policy_book(s)
	_make_leader(s, GOV_IRON)
	_cycles(s, 2)
	check(s.clock.cycle == 2, "快照夹具前进两周期")
	var receipt := g.submit_policy_batch(s, GOV_IRON, &"player", [
		{"well": WELL_A, "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
		{"well": WELL_A, "policy_id": PolicyBook.SERVICE, "value": 2, "old": 1},
		{"well": WELL_B, "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
	], {"command_id": "restore-1"})
	check(receipt.ok, "存档夹具排程三改动")
	_cycles(s, 1)
	check(s.clock.cycle == 3 and b.protects(WELL_A) and g.region(WELL_A).service == 2, "存档夹具第三周期生效")
	check(b.policy_snapshot_at(WELL_A, 2, PolicyBook.PROTECT_TRADE).value == false, "星历 2 历史快照为关闭")
	check(b.policy_snapshot_at(WELL_A, 3, PolicyBook.PROTECT_TRADE).value == true, "星历 3 历史快照为开启")
	var snapshot_at_3 := b.policy_snapshot_at(WELL_A, 3)
	check(String(snapshot_at_3.source) == "policy_batch" and int(snapshot_at_3.batch) == 1 and int(snapshot_at_3.values.service) == 2, "快照携带责任政府、来源批次与全部现行值")
	var pending_receipt := g.submit_policy_batch(s, GOV_IRON, &"player", [
		{"well": WELL_B, "policy_id": PolicyBook.TAX, "value": 600, "old": 500},
	], {"command_id": "restore-pending"})
	check(pending_receipt.ok, "存档夹具另含待生效税率批次")
	var data: Dictionary = b.snapshot()
	check(int(data.schema) == PolicyBook.SCHEMA_VERSION and data.batches.size() == 2 and data.history.size() == 3, "快照包含现行、待生效、历史与版本记录")
	var serialized := data.duplicate(true)
	# 读档到同构世界：现行字段与待生效投影由治理记录恢复，政策簿恢复批次、历史、版本与回执。
	var baseline := UniverseState.create_new()
	baseline.governance.governments[GOV_IRON].leader = &"player"
	_cycles(baseline, 3)
	var baseline_book := baseline.governance.policy_book(baseline)
	_copy_policy_runtime(s, baseline)
	check(baseline_book.restore(baseline, serialized), "存档恢复到同构世界成功")
	check(baseline_book.protects(WELL_A) and baseline_book.protects(WELL_B) and baseline.governance.region(WELL_A).service == 2, "恢复后现行值、保护贸易开关与服务档位一致")
	var restored_pending := baseline_book.pending_for(WELL_B, PolicyBook.TAX)
	check(restored_pending.size() == 1 and int(restored_pending[0].cycle) == 4 and int(restored_pending[0].batch) == 2, "恢复后待生效批次与逐项记录一致")
	check(baseline_book.snapshot() == serialized, "快照恢复往返内容一致")
	check(baseline_book.policy_snapshot_at(WELL_A, 2, PolicyBook.PROTECT_TRADE).value == false and baseline_book.policy_snapshot_at(WELL_A, 3, PolicyBook.PROTECT_TRADE).value == true, "恢复后历史版本只读快照保持")
	check(baseline_book.policy_history(GOV_IRON).size() == 3, "恢复后变更历史保持")
	var replay := baseline.governance.submit_policy_batch(baseline, GOV_IRON, &"player", [
		{"well": WELL_B, "policy_id": PolicyBook.TAX, "value": 600, "old": 500}], {"command_id": "restore-pending"})
	check(replay.ok and replay.duplicate and int(replay.batch_id) == 2 and baseline.governance.policy_batches(baseline, GOV_IRON).size() == 2, "恢复后重复提交同一命令返回原回执")
	var legacy := serialized.duplicate(true)
	legacy.receipts["cmd:net:old"] = legacy.receipts["cmd:restore-pending"]
	legacy.receipts.erase("cmd:restore-pending")
	check(baseline_book.restore(baseline, legacy), "旧档网络回执可恢复")
	var options := {"command_id": "net:old", "source": "net_gateway"}
	var own := baseline_book.submit_batch(baseline, GOV_IRON, &"player", [], options)
	var other := baseline_book.submit_batch(baseline, GOV_IRON, &"guest", [], options)
	check(own.ok and own.duplicate and own.batch_id == 2 and not other.ok and not other.duplicate, "旧档未分区回执只供原签发者重放")
	_cycles(baseline, 1)
	check(baseline.governance.region(WELL_B).tax_bps == 600 and baseline_book.pending_policies(GOV_IRON).is_empty(), "恢复后待生效批次在周期边界按现行规则复核生效")
	check(baseline_book.patrol_demands().has("red_iron_belt") and baseline_book.events_since(0).any(func(row: Dictionary) -> bool: return row.kind == "patrol_demand"), "恢复后巡逻需求与事件可继续消费")
	var before_bad := baseline_book.snapshot()
	check(not baseline_book.restore(baseline, {}), "空数据拒绝恢复")
	check(not baseline_book.restore(baseline, {"schema": 999}), "错误版本拒绝恢复")
	var corrupted := serialized.duplicate(true)
	corrupted.batches[0].status = "pending"
	corrupted.next_batch_id = 1
	check(not baseline_book.restore(baseline, corrupted), "非法批次序号拒绝恢复")
	check(baseline_book.snapshot() == before_bad, "恢复失败不修改当前政策簿")

func _copy_policy_runtime(source: UniverseState, target: UniverseState) -> void:
	# 测试夹具：把源世界治理现行值与待生效项复制到同构目标，再验证政策簿单独恢复。
	for id: Variant in source.governance.regions:
		var from := source.governance.regions[id] as RegionalState
		var to := target.governance.regions[id] as RegionalState
		to.tax_bps = from.tax_bps
		to.service = from.service
		to.protect_trade = from.protect_trade
		to.version = from.version
		to.pending = from.pending.duplicate(true)
		to.sync_pending_view()

func _test_legacy_and_fiscal_review() -> void:
	var s := UniverseState.create_new()
	var g := s.governance
	_make_leader(s, GOV_QIMING)
	var region := g.region(&"twin_tide")
	var version := region.version
	var result := g.policy(s, region.well, &"player", region.term, version, 300, 2)
	check(result.ok and region.pending.get("rate", 0) == 300 and int(region.pending.get("service", 0)) == 2 and region.tax_bps == 200 and region.service == 1, "旧签名政策排程为逐项待生效记录并保持兼容投影")
	check(not g.policy(s, region.well, &"player", region.term, version, 100, 1).ok, "旧版本号冲突的草稿被拒绝")
	_cycles(s, 1)
	check(region.tax_bps == 300 and region.service == 2 and region.version == version + 1, "旧签名政策下周期生效并只提交一次版本")
	# 自动财政复核：仅提交有差异项，被其他获权人占用的同项不覆盖，不相干项可独立提交。
	var review_s := UniverseState.create_new()
	var review_g := review_s.governance
	var review_b := review_g.policy_book(review_s)
	var co := CompanyState.new(&"review_firm", "复核运输")
	_rime_setup(review_s, review_g.region(GovernanceService.RIM), co)
	var rim := review_g.region(GovernanceService.RIM)
	var player_batch := review_g.submit_policy_batch(review_s, rim.holder, &"player", [
		{"well": rim.well, "policy_id": PolicyBook.SERVICE, "value": 2, "old": 1},
	], {"source": "player"})
	check(player_batch.ok, "玩家先提交服务档位增量")
	rim.periods.clear()
	rim.periods.append({"retained": 60, "gross": 100000})
	review_g._review(review_s, rim)
	var pending_service := rim.pending_item(PolicyBook.SERVICE)
	var pending_tax := rim.pending_item(PolicyBook.TAX)
	check(int(pending_service.get("batch", 0)) == int(player_batch.batch_id) and int(pending_service.get("value", 0)) == 2, "自动财政复核不覆盖玩家的同项待生效服务批次")
	check(not pending_tax.is_empty() and int(pending_tax.get("batch", 0)) != int(player_batch.batch_id) and int(pending_tax.get("value", 0)) == 500, "自动财政复核另行提交互不相干的税率批次")
	check(review_b.policy_batches(rim.holder).size() == 2, "两批互不覆盖并各自保留批次引用")
	_cycles(review_s, 1)
	check(rim.tax_bps == 500 and rim.service == 2, "玩家与自动复核两批同周期分别生效")

func _rime_setup(s: UniverseState, rim: RegionalState, co: CompanyState) -> void:
	# 复用既有企业治权与负责人数据结构，让 _review 与 can_manage 走真实校验路径。
	co.managed = true
	co.manager = "player"
	s.equity.companies[co.id] = co
	s.equity.owners[co.id] = {"player": 10000.0}
	s.ledger.open(String(co.id))
	rim.holder = co.id
	rim.kind = RegionalState.Authority.ENTERPRISE
	rim.authority_source = &"authorized"
	rim.deadline = s.clock.cycle + 30
	rim.share_bps = GovernanceService.SHARE
	rim.administrator = &"ajiu"
	rim.assigning_manager = "player"
	var person: PersonState = s.people.get("ajiu")
	if person != null:
		person.job = "待聘"
		person.employer = &""
	rim.tax_bps = 100
	rim.service = 1
	rim.strategy = 2
	rim.pending = {}
	rim.mandate += 1

func _test_service_interface_and_readiness_hook() -> void:
	var s := UniverseState.create_new()
	var manual := PolicyBook.new()
	manual.setup(s)
	check(manual.state() == s and manual.is_bound_to(s), "政策簿可无参 new() 后 setup 绑定状态")
	manual.advance(s, 120)
	check(manual.tick() == 120, "advance 记录绝对 60Hz 整数步")
	manual.advance(s, -5)
	check(manual.tick() == 120, "advance 拒绝负数步")
	var data := manual.snapshot()
	var other := UniverseState.create_new()
	var restored := PolicyBook.new()
	restored.setup(other)
	check(restored.restore(other, data), "独立实例可恢复快照")
	check(restored.tick() == 120 and restored.snapshot() == data, "恢复后快照一致")
	# 注入的 trade_policy 字段优先：用带同名字段的状态替身验证 for_state 读取 s.get("trade_policy")。
	var proxy := StateWithPolicy.new()
	var injected := PolicyBook.new()
	injected.setup(proxy)
	proxy.trade_policy = injected
	check(PolicyBook.for_state(proxy) == injected and injected.state() == proxy, "状态已注入 trade_policy（RpgPolicyBook）时优先使用注入实例")
	# 防务可响应兵力接入点：通过 defense.policy_readiness(gov, well) 读取，不修改其他模块。
	var holder := StateWithDefense.new()
	holder.commodities = RpgCatalog.build_commodities()
	holder.wells = RpgCatalog.build_gravity_wells()
	holder.reindex_world()
	holder.governance.setup(holder)
	holder.governance.governments[GOV_IRON].leader = &"player"
	holder.defense = DefenseFixture.new()
	holder.governance.policy_book(holder)
	var ready := holder.governance.policy_readiness(holder, GOV_IRON, WELL_A)
	check(ready.linked and int(ready.available) == 2 and int(ready.committed) == 1, "防务模块接入后返回可用与在岗兵力")
	var preview := holder.governance.preview_policy_batch(holder, GOV_IRON, &"player", [
		{"well": WELL_A, "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
		{"well": WELL_B, "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false},
	])
	var warnings: Array = preview.warnings
	check(preview.ok and warnings.size() == 1 and warnings[0].code == "no_patrol" and warnings[0].well == WELL_B, "有兵辖区通过、缺兵辖区只给可继续提交的警告")
	var impact_b: Dictionary = preview.impact.filter(func(row: Dictionary) -> bool: return row.well == WELL_B)[0].impact
	check(impact_b.readiness.available == 0 and String(impact_b.force_note).contains("当前无空闲巡逻舰"), "影响预览显示缺兵与在岗兵力")
	# 政策簿独立快照不含草案：草案只在面板内存，_drafts 不在政策簿字段中。
	check(not data.has("drafts") and not manual.snapshot().has("drafts"), "草案不进入模拟与存档快照")
	# 与防务 worker 对齐读取：未注入字段时政策簿镜像到 meta，RpgDefense.policy_protects / policy_version 读同一现行开关与来源版本。
	var defense_s := UniverseState.create_new()
	_make_leader(defense_s, GOV_IRON)
	var defense_book := defense_s.governance.policy_book(defense_s)
	check(defense_s.has_meta("trade_policy") and defense_s.get_meta("trade_policy") == defense_book, "未注入字段时政策簿镜像到 meta 供防务只读查询")
	check(not Defense.policy_protects(defense_s, WELL_A) and Defense._policy_book(defense_s) == defense_book, "防务读取保护贸易现行开关（关闭）且识别政策簿已连接")
	var defense_receipt := defense_s.governance.submit_policy_batch(defense_s, GOV_IRON, &"player", [
		{"well": WELL_A, "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false}])
	check(defense_receipt.ok and not Defense.policy_protects(defense_s, WELL_A), "防务只读现行值：待生效批次不提前改变判定")
	_cycles(defense_s, 1)
	check(Defense.policy_protects(defense_s, WELL_A) == defense_book.protects(WELL_A) and Defense.policy_protects(defense_s, WELL_A), "保护贸易生效后防务读取到同一开启状态")
	check(Defense.policy_version(defense_s, WELL_A) == defense_s.governance.region(WELL_A).version and Defense.policy_version(defense_s, WELL_A) == 2, "防务读取政策来源版本与区域现行版本一致")
	# meta 注入的防务对象按 RpgDefense 既有 free_ships / org_ships 接口提供可响应兵力。
	var meta_state := UniverseState.create_new()
	meta_state.defense = null
	meta_state.set_meta("defense", MetaDefenseFixture.new())
	var meta_ready := meta_state.governance.policy_readiness(meta_state, GOV_IRON, WELL_A)
	check(bool(meta_ready.get("linked", false)) and int(meta_ready.available) == 1 and int(meta_ready.committed) == 1, "读取 meta 防务对象的空闲舰与在岗舰数量")

class StateWithPolicy extends UniverseState:
	pass

class StateWithDefense extends UniverseState:
	pass

class DefenseFixture extends RefCounted:
	func policy_readiness(_government_id: StringName, well_id: StringName) -> Dictionary:
		if well_id == &"red_iron_belt":
			return {"available": 2, "committed": 1, "stations": 1}
		return {"available": 0, "committed": 1, "stations": 1}

class MetaDefenseFixture extends RefCounted:
	func free_ships(_state: UniverseState, org_id: StringName) -> Array:
		return ["iron_1"] if org_id == &"iron_guard" else []

	func org_ships(org_id: StringName) -> Array:
		return ["iron_1", "iron_2"] if org_id == &"iron_guard" else []
