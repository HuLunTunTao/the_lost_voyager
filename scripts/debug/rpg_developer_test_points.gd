class_name RpgDeveloperTestPoints
extends VBoxContainer

signal status_changed(message: String)

const HOLDING := &"dev_tp_holding"
const FREIGHT := &"dev_tp_freight"
const WAREHOUSE := &"dev_tp_warehouse"
const HOLDING_TITLE := "远星控股"
const FREIGHT_TITLE := "远星物流"
const WAREHOUSE_TITLE := "远星港务"

const POINTS: Array[Dictionary] = [
	{
		"id": &"control_personal",
		"title": "控制 · 个人直接持股 65%",
		"detail": "把「远星物流」设为玩家 65%、小胡 35%，经理是玩家。",
		"where": "平板 → 组织 → 远星物流",
		"expect": "预期：个人持股 65%，控股表决权 65%，直接控制。",
	},
	{
		"id": &"control_joint_government",
		"title": "控制 · 政府 31% + 个人 20% 联合控股",
		"detail": "玩家领导启明星域政府；政府持「远星物流」31%，玩家持 20%，小胡持 49%。",
		"where": "平板 → 组织 → 远星物流",
		"expect": "预期：个人持股 20%，控股表决权 51%，显示「间接控制」。",
	},
	{
		"id": &"control_chain",
		"title": "控制 · 两级 51% × 51%（穿透 26.01%）",
		"detail": "玩家控制远星控股 51%，远星控股再持远星物流 51%。",
		"where": "平板 → 组织 → 远星物流；星查查看穿透",
		"expect": "预期：玩家控制运输企业；穿透收益 26.01%；表决权 51%。",
	},
	{
		"id": &"control_half",
		"title": "控制 · 各持一半 50 / 50",
		"detail": "「远星物流」玩家与小胡各持 50%，经理仍是玩家。",
		"where": "平板 → 企业 → 远星物流 → 股东会",
		"expect": "预期：显示「共同表决」，不算控制；可在股东会提议，50% 不能独自通过。",
	},
	{
		"id": &"finance_dividend_ready",
		"title": "财务 · 可分红（利润 1000）",
		"detail": "「远星物流」累计利润 1000、未派息、现金 5000，已过 10 周期等待期。",
		"where": "平板 → 企业 → 远星物流 → 财务与股权",
		"expect": "预期：财务与股权出现可派额度；默认填 30%，也可手动改小。",
	},
	{
		"id": &"finance_loss",
		"title": "财务 · 亏损（利润 -500）",
		"detail": "「远星物流」累计利润 -500、现金 5000，当前无未分配利润。",
		"where": "平板 → 企业 → 远星物流 → 财务与股权",
		"expect": "预期：可派额度为 0，不能分红；企业现金仍然存在。",
	},
	{
		"id": &"finance_dividend_chain",
		"title": "财务 · 子公司股息可继续上分",
		"detail": "玩家持远星控股 60%；远星控股持远星物流 60%。运输有 1000 可分配利润，控股已实现利润为 0。",
		"where": "先到 远星物流 / 财务与股权 派息，再看远星控股",
		"expect": "预期：运输派息 100 后，控股收到 60 并把它计入可分配利润，可再向上派。",
	},
	{
		"id": &"government_leader",
		"title": "治理 · 玩家领导启明星域政府",
		"detail": "玩家成为启明星域政府首脑，仍管理启明港和双潮湾。",
		"where": "平板 → 区域治理 → 启明港 → 内阁",
		"expect": "预期：区域治理显示政府内阁可编辑；组织页显示政府首脑。",
	},
	{
		"id": &"two_governments",
		"title": "治理 · 玩家领导两个政府",
		"detail": "玩家同时成为启明星域政府和赤铁自治政府的首脑。",
		"where": "平板 → 组织 → 我的组织",
		"expect": "预期：组织页「我的组织」列出两个政府及各自辖区。",
	},
	{
		"id": &"charter_window",
		"title": "治理 · 企业治权申请窗口开启",
		"detail": "碎星边缘恢复为自由港企业授权、申请窗口从现在起开放 10 周期；远星物流已有控制权、货船、3 次交付和足够现金。",
		"where": "平板 → 区域治理 → 切换区域 → 碎星边缘 → 治权",
		"expect": "预期：区域治理 → 治权可提交申请并看到资格全部满足。",
	},
	{
		"id": &"force_takeover",
		"title": "治理 · 即时接管关闭 · 高影响力",
		"detail": "启明港恢复为启明星域政府；远星物流的启明港影响力刚好达到接管门槛，且有资金和货船。",
		"where": "平板 → 区域治理 → 启明港 → 影响力",
		"expect": "预期：区域治理 → 影响力中「强制接管」按钮可用。",
	},
	{
		"id": &"influence_seven",
		"title": "影响力 · 七组织构成",
		"detail": "启明港重新成为启明星域政府辖区，并加入 6 个不同组织的测试影响力。",
		"where": "平板 → 区域治理 → 启明港 → 影响力",
		"expect": "预期：影响力饼图显示 4 个主要组织 +「其他 3 个组织」。",
	},
	{
		"id": &"control_three_level",
		"title": "控制 · 三级 51% 链（穿透约 13.27%）",
		"detail": "玩家持远星控股 51%，远星控股持远星物流 51%，远星物流再持远星港务 51%。",
		"where": "平板 → 组织 → 远星港务；星查查看穿透",
		"expect": "预期：三家公司都受控制；穿透收益约 13.27%，玩家直接持股 0%。",
	},
	{
		"id": &"control_two_governments_joint",
		"title": "控制 · 两政府 28% + 27% 联合控股",
		"detail": "玩家同时领导启明星域政府和赤铁自治政府；两政府分别持远星物流 28% / 27%，小胡持 45%。",
		"where": "平板 → 组织 → 远星物流 → 组织关系",
		"expect": "预期：两政府都是控制来源，合计表决权 55%，公司显示间接控制。",
	},
	{
		"id": &"control_cross_cycle",
		"title": "控制 · 循环持股不产生控制",
		"detail": "远星控股与远星物流交叉持股：玩家持控股 40%、物流持控股 60%；控股持物流 51%、小胡持 49%。",
		"where": "平板 → 组织 → 远星物流 → 组织关系；星查查看循环",
		"expect": "预期：两者都不归玩家控制；循环持股不能自证控制。",
	},
	{
		"id": &"control_equal_no_manager",
		"title": "控制 · 50/50 且经理缺位",
		"detail": "远星物流由玩家与小胡各持 50%，经理空缺，但玩家仍可打开管理界面。",
		"where": "平板 → 企业 → 远星物流 → 人事",
		"expect": "预期：共同表决不算控制；可在股东会发起经理任免议案，50% 不能独自通过，要推进周期取得另一方赞成。",
	},
	{
		"id": &"shareholder_five_way",
		"title": "股东会 · 五人各 20%",
		"detail": "远星物流由玩家、小明、小胡、小蓝、小红各持 20%，经理是小胡。玩家发起任命自己为经理的议案。",
		"where": "平板 → 企业 → 远星物流 → 股东会",
		"expect": "预期：玩家 20% 赞成不能通过；推进周期后小蓝、小明赞成，小胡反对，小红弃权，60% 立即通过。",
	},
	{
		"id": &"finance_dividend_cooldown",
		"title": "财务 · 刚派息，10 周期冷却中",
		"detail": "远星物流累计利润 1000、已派 300、现金 5000；上次派息就在本周期。",
		"where": "平板 → 企业 → 远星物流 → 财务与股权",
		"expect": "预期：可派额度 0，不是没有利润；要等满 10 周期才恢复可派。",
	},
	{
		"id": &"finance_loss_with_paid",
		"title": "财务 · 亏损且历史已派息 300",
		"detail": "远星物流累计利润 -500、历史已派股息 300、现金 5000。",
		"where": "平板 → 企业 → 远星物流 → 财务与股权",
		"expect": "预期：可派 0；未来利润要先补回亏损和历史已派股息。",
	},
	{
		"id": &"finance_rounding",
		"title": "财务 · 85/15 分 101 的余数",
		"detail": "远星物流由玩家持 85%、小胡持 15%，累计利润 101、现金 5000，可以全额派出。",
		"where": "平板 → 企业 → 远星物流 → 财务与股权；输入 101",
		"expect": "预期：派 101 后玩家收到 86、小胡收到 15。",
	},
	{
		"id": &"governance_high_defense",
		"title": "治理 · 齐备内阁的高影响力",
		"detail": "玩家领导启明星域政府，三席负责人配齐（政府影响力 67）；远星物流影响力已到 82，刚好满足接管门槛。",
		"where": "平板 → 区域治理 → 启明港 → 影响力 / 内阁",
		"expect": "预期：内阁三席有人、政府影响力 67；强制接管门槛 82。",
	},
	{
		"id": &"governance_pending_policy",
		"title": "治理 · 下周期生效的政策变更",
		"detail": "启明港当前税率 4%、标准服务；已排程下一周期改为 6%、充足服务。",
		"where": "平板 → 区域治理 → 启明港 → 概览 → 政策",
		"expect": "预期：政策区显示待生效；推进 1 周期后税率变成 6%、服务变为充足。",
	},
	{
		"id": &"governance_takeover_done",
		"title": "治理 · 即时接管受阻（原治权不变）",
		"detail": "先把远星物流设为可接管启明港，再实际执行强制接管，扣除 120 Cr。",
		"where": "平板 → 区域治理 → 启明港",
		"expect": "预期：区域显示「企业治权 / 强制接管 · 未获承认」，无固定任期。",
	},
]

# This scene path is intentionally loaded only in a debug station. It is excluded
# with its scripts by the maintained desktop release preset.
const CIVIC_BENCH_SCENE := "res://scene/debug/civic_bench/bench.tscn"
var state: UniverseState
var offer_civil_bench := false
var _civil_panel: Control
@onready var _legacy: VBoxContainer = %Legacy
@onready var _civil_entry: Button = %CivilLab
@onready var _point: OptionButton = %Point
@onready var _detail: Label = %Detail
@onready var _result: Label = %Result
@onready var _apply_button: Button = %Apply


func _ready() -> void:
	_civil_entry.visible = OS.is_debug_build() and offer_civil_bench
	_civil_entry.pressed.connect(_open_civil_bench)
	for point in POINTS:
		_point.add_item(String(point.title))
	_point.item_selected.connect(_on_point_selected)
	_apply_button.pressed.connect(_apply_selected)
	_point.select(0)
	_on_point_selected(0)


func _open_civil_bench() -> void:
	if not OS.is_debug_build() or not offer_civil_bench or not is_visible_in_tree() or _civil_panel 			or not RpgSession.can_debug_time() or RpgSession.state!=state:
		return
	var scene := load(CIVIC_BENCH_SCENE) as PackedScene
	if not scene:
		status_changed.emit("临时民事沙盘不可用")
		return
	_civil_panel = scene.instantiate() as Control
	_civil_panel.call("setup",state)
	_civil_panel.connect(&"closed",_close_civil_bench)
	_legacy.hide()
	_civil_entry.hide()
	add_child(_civil_panel)


func _close_civil_bench() -> void:
	if not is_instance_valid(_civil_panel): return
	var panel := _civil_panel
	_civil_panel = null
	panel.queue_free()
	_legacy.show()
	_civil_entry.show()
	if _civil_entry.is_visible_in_tree(): _civil_entry.grab_focus()


func _on_point_selected(index: int) -> void:
	if index < 0 or index >= POINTS.size():
		return
	var point: Dictionary = POINTS[index]
	_detail.text = "%s\n%s\n看这里：%s" % [point.detail,point.expect,point.where]
	_result.text = ""


func _apply_selected() -> void:
	if state == null or _point.selected < 0:
		return
	var point: Dictionary = POINTS[_point.selected]
	var result := apply_point(state,StringName(point.id))
	if bool(result.get("ok",false)):
		_result.text = "已应用「%s」" % point.title
		status_changed.emit(_result.text)
	else:
		_result.text = "应用失败 · %s" % String(result.get("message","未知测试点"))
		status_changed.emit(_result.text)


static func apply_point(s: UniverseState, id: StringName) -> Dictionary:
	if s == null:
		return {"ok":false,"message":"会话为空"}
	match id:
		&"control_personal":
			_prepare_company(s,FREIGHT,FREIGHT_TITLE,{"player":6500.0,"xiaohu":3500.0})
		&"control_joint_government":
			_ensure_government_leader(s,&"qiming_civil")
			_prepare_company(s,FREIGHT,FREIGHT_TITLE,{"qiming_civil":3100.0,"player":2000.0,"xiaohu":4900.0})
		&"control_chain":
			_prepare_company(s,HOLDING,HOLDING_TITLE,{"player":5100.0,"xiaohu":4900.0})
			_prepare_company(s,FREIGHT,FREIGHT_TITLE,{String(HOLDING):5100.0,"xiaohu":4900.0})
		&"control_half":
			_prepare_company(s,FREIGHT,FREIGHT_TITLE,{"player":5000.0,"xiaohu":5000.0})
		&"finance_dividend_ready":
			var co := _prepare_company(s,FREIGHT,FREIGHT_TITLE,{"player":7000.0,"xiaohu":3000.0})
			co.realized = 1000
			co.last_dividend = s.clock.cycle - 10
		&"finance_loss":
			var co := _prepare_company(s,FREIGHT,FREIGHT_TITLE,{"player":7000.0,"xiaohu":3000.0})
			co.realized = -500
			co.last_dividend = s.clock.cycle - 10
		&"finance_dividend_chain":
			var holding := _prepare_company(s,HOLDING,HOLDING_TITLE,{"player":6000.0,"xiaohu":4000.0})
			var freight := _prepare_company(s,FREIGHT,FREIGHT_TITLE,{String(HOLDING):6000.0,"player":4000.0})
			holding.realized = 0
			holding.last_dividend = s.clock.cycle - 10
			freight.realized = 1000
			freight.last_dividend = s.clock.cycle - 10
		&"government_leader":
			_ensure_government_leader(s,&"qiming_civil")
		&"two_governments":
			_ensure_government_leader(s,&"qiming_civil")
			_ensure_government_leader(s,&"iron_civil")
		&"charter_window":
			_prepare_charter_window(s)
		&"force_takeover":
			_prepare_force_takeover(s)
		&"influence_seven":
			_prepare_influence_seven(s)
		&"control_three_level":
			_prepare_company(s,HOLDING,HOLDING_TITLE,{"player":5100.0,"xiaohu":4900.0})
			_prepare_company(s,FREIGHT,FREIGHT_TITLE,{String(HOLDING):5100.0,"xiaohu":4900.0})
			_prepare_company(s,WAREHOUSE,WAREHOUSE_TITLE,{String(FREIGHT):5100.0,"xiaohu":4900.0})
		&"control_two_governments_joint":
			_ensure_government_leader(s,&"qiming_civil")
			_ensure_government_leader(s,&"iron_civil")
			_prepare_company(s,FREIGHT,FREIGHT_TITLE,{"qiming_civil":2800.0,"iron_civil":2700.0,"xiaohu":4500.0})
		&"control_cross_cycle":
			_prepare_company(s,HOLDING,HOLDING_TITLE,{"player":4000.0,String(FREIGHT):6000.0})
			_prepare_company(s,FREIGHT,FREIGHT_TITLE,{String(HOLDING):5100.0,"xiaohu":4900.0})
		&"control_equal_no_manager":
			var co := _prepare_company(s,FREIGHT,FREIGHT_TITLE,{"player":5000.0,"xiaohu":5000.0})
			co.manager = ""
			co.status = "经理缺位"
		&"shareholder_five_way":
			var five := _prepare_company(s,FREIGHT,FREIGHT_TITLE,{
				"player":2000.0,"xingjian":2000.0,"xiaohu":2000.0,"bailu":2000.0,"lingyin":2000.0})
			for holder in ["xingjian","xiaohu","bailu","lingyin"]:
				s.people[holder].health_of_relation = 0
			s.people.xiaohu.job = "经理"
			s.people.xiaohu.employer = String(FREIGHT)
			s.people.xingjian.health_of_relation = 20
			s.people.bailu.health_of_relation = 20
			five.manager = "xiaohu"
		&"finance_dividend_cooldown":
			var co := _prepare_company(s,FREIGHT,FREIGHT_TITLE,{"player":7000.0,"xiaohu":3000.0})
			co.realized = 1000
			co.paid = 300
			co.payouts = {"player":210,"xiaohu":90}
			co.last_dividend = s.clock.cycle
		&"finance_loss_with_paid":
			var co := _prepare_company(s,FREIGHT,FREIGHT_TITLE,{"player":7000.0,"xiaohu":3000.0})
			co.realized = -500
			co.paid = 300
			co.payouts = {"player":210,"xiaohu":90}
			co.last_dividend = s.clock.cycle - 20
		&"finance_rounding":
			var co := _prepare_company(s,FREIGHT,FREIGHT_TITLE,{"player":8500.0,"xiaohu":1500.0})
			co.realized = 101
			co.last_dividend = s.clock.cycle - 10
		&"governance_high_defense":
			_prepare_high_defense(s)
		&"governance_pending_policy":
			_prepare_pending_policy(s)
		&"governance_takeover_done":
			_prepare_force_takeover(s)
			s.governance.occupy(s,FREIGHT,&"qiming_hub")
		_:
			return {"ok":false,"message":"未知测试点"}
	s.equity.invalidate()
	s.knowledge_changed.emit()
	s.market_changed.emit()
	return {"ok":true}


static func _prepare_company(
	s: UniverseState,
	id: StringName,
	title: String,
	owners: Dictionary,
	cash: int = 5000
) -> CompanyState:
	var co: CompanyState = s.equity.companies.get(id)
	if co == null:
		co = CompanyState.new(id,title)
		s.equity.companies[id] = co
	co.title = title
	co.managed = true
	co.manager = "player"
	co.policy = 1
	co.expansion = true
	co.realized = 0
	co.paid = 0
	co.payouts = {}
	co.completed = []
	co.last_dividend = -10
	co.last_expansion = -1
	co.status = "待派单"
	s.equity.owners[id] = owners.duplicate(true)
	s.corporate_governance.discard_company(s,id)
	if not s.ledger.balances.has(String(id)):
		s.ledger.open(String(id))
	_set_cash(s,String(id),cash)
	return co


static func _set_cash(s: UniverseState, id: String, amount: int) -> void:
	if not s.ledger.balances.has(id):
		s.ledger.open(id)
	var delta := amount - int(s.ledger.cash(id))
	if delta != 0:
		s.ledger.external(id,delta,"开发者测试点","test_point")


static func _ensure_ship(s: UniverseState, company: StringName) -> ConvoyState:
	for vessel: ConvoyState in s.enterprise.assets(s,company):
		if not vessel.waiting_repair and vessel.phase != ConvoyState.Phase.REBUILD:
			return vessel
	var index := 0
	while s.economy.fleet.ships.has(StringName("dev_tp_ship_%d" % index)):
		index += 1
	var ship_id := StringName("dev_tp_ship_%d" % index)
	s.economy.fleet.add(s,ship_id,"远星货船",company,&"qiming_hub",EnterpriseService.CAP)
	return s.economy.fleet.ships[ship_id]


static func _ensure_government_leader(s: UniverseState, gov_id: StringName) -> void:
	var government: GovernmentState = s.governance.governments.get(gov_id)
	if government == null:
		return
	government.leader = &"player"
	if government.capital.is_empty():
		for region: RegionalState in s.governance.regions.values():
			if region.holder == gov_id and region.kind == RegionalState.Authority.GOVERNMENT:
				government.capital = region.well
				break


static func _restore_government_region(s: UniverseState, well_id: StringName, gov_id: StringName) -> void:
	var region := s.governance.region(well_id)
	if region == null:
		return
	region.holder = gov_id
	region.kind = RegionalState.Authority.GOVERNMENT
	region.authority_source = &"government"
	region.recognized = true
	region.deadline = -1
	region.share_bps = 0
	region.reservation = {}
	region.pending = {}
	region.administrator = &""
	region.assigning_manager = &""
	region.note = "开发者测试点"
	region.version += 1


static func _prepare_charter_window(s: UniverseState) -> void:
	var co := _prepare_company(s,FREIGHT,FREIGHT_TITLE,{"player":10000.0})
	co.stats.deliveries = 3
	_ensure_ship(s,FREIGHT)
	_set_cash(s,String(FREIGHT),5000)
	var region := s.governance.region(GovernanceService.RIM)
	if region == null:
		return
	region.holder = GovernanceService.FALLBACK
	region.kind = RegionalState.Authority.ENTERPRISE
	region.authority_source = &"authorized"
	region.recognized = true
	region.start = s.clock.cycle
	region.deadline = s.clock.cycle + GovernanceService.WINDOW
	region.share_bps = GovernanceService.SHARE
	region.reservation = {}
	region.pending = {}
	region.administrator = &""
	region.assigning_manager = &""
	region.note = "开发者测试点 · 申请窗口已开放"
	region.version += 1


static func _prepare_force_takeover(s: UniverseState) -> void:
	_prepare_company(s,FREIGHT,FREIGHT_TITLE,{"player":7000.0,"xiaohu":3000.0})
	_ensure_ship(s,FREIGHT)
	_set_cash(s,String(FREIGHT),1000)
	_restore_government_region(s,&"qiming_hub",&"qiming_civil")
	s.governance.influence_points[&"qiming_hub"] = {}
	s.governance.influence_points[&"qiming_hub"][FREIGHT] = maxi(35,s.governance.government_influence(s,&"qiming_civil")+15)


static func _prepare_influence_seven(s: UniverseState) -> void:
	_restore_government_region(s,&"qiming_hub",&"qiming_civil")
	var holder: StringName = s.governance.region(&"qiming_hub").holder
	var candidates: Array[StringName] = [
		&"qiming_commerce",&"stlg",&"red_iron_mining",&"shattered_freeport",&"startup",&"iron_civil",&"qiming_civil",
	]
	var scores := [26,22,18,14,10,6]
	var points := {}
	var index := 0
	for org_id in candidates:
		if org_id == holder or index >= scores.size():
			continue
		if not s.governance.governments.has(org_id) and not s.equity.visible(org_id):
			continue
		points[org_id] = scores[index]
		index += 1
	s.governance.influence_points[&"qiming_hub"] = points


static func _prepare_high_defense(s: UniverseState) -> void:
	_ensure_government_leader(s,&"qiming_civil")
	_restore_government_region(s,&"qiming_hub",&"qiming_civil")
	var government: GovernmentState = s.governance.governments[&"qiming_civil"]
	government.capital = &"qiming_hub"
	_set_cash(s,s.governance.region(&"qiming_hub").treasury,500)
	for role in GovernanceService.OFFICE_ORDER:
		s.governance.dismiss_office(s,&"player",&"qiming_civil",role)
	var picks := {
		&"military":"office_applicant_0",
		&"economy":"office_applicant_1",
		&"administration":"office_applicant_2",
	}
	for role in GovernanceService.OFFICE_ORDER:
		s.governance.appoint_office(s,&"player",&"qiming_civil",role,picks[role],&"public",&"treasury")
	_prepare_force_takeover(s)


static func _prepare_pending_policy(s: UniverseState) -> void:
	_ensure_government_leader(s,&"qiming_civil")
	_restore_government_region(s,&"qiming_hub",&"qiming_civil")
	var region := s.governance.region(&"qiming_hub")
	region.tax_bps = 400
	region.service = 1
	region.pending = {}
	s.governance.policy(s,&"qiming_hub",&"player",region.term,region.version,600,2)
