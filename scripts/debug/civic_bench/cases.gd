extends RefCounted
## Kept out of exports; never receives or installs the live UniverseState.

const CASES: Array[Dictionary] = [
	{"id":&"funding","title":"01  ·  三叉堆架拨款","intro":"从标准种子 47 运行到 T240，保留真实库存，只在沙盘内把多余金库现金移入隔离账户。",
		"expect":"提交不托管。两期各支出 2 Cr 后，549 不足；550 正好，551 允许保留 61 Cr。"},
	{"id":&"consent","title":"02  ·  未签双边提案","intro":"只在沙盘设定原辖区的玩家代表资格。先发邀请，对方独立提出条件后才形成待签提案；发案不等于签署。",
		"expect":"代表资格撤销后旧答复无权，答复点关闭原案。原辖区、任期、设施产权、案卷付款不变。"},
	{"id":&"freight","title":"03  ·  双潮已装货公共运单","intro":"标准种子 47 自然拨款并由公司实买装运六件。仅在沙盘指定经理与触发民事任期交接。",
		"expect":"旧订单不能主动撤回、无信誉扣分。660 Cr 退到原地区账，货仍归承运人；普通到货不是公共履约。"},
]
const SEED := 47
const FORGE := PublicForgeRefit.WELL
const TIDE := CivilianSupply.YARD_WELL
const IRON := PublicForgeRefit.GOVERNMENT
const CONTRACT := CivilianSupply.CONTRACT_ID
const FUND_T := PublicForgeRefit.TREASURY
const FUND_E := PublicForgeRefit.ESCROW
const LAB_ACCOUNT := "fixture:civic-bench"
const REF := "civic-bench/treasury-control"
const BALANCES := [553,554,555]

var _sandbox: UniverseState
var _case: StringName
var _phase := 0
var _variant := 0
var _stored: Dictionary
var rows: Array[Array] = []
var headline := ""
var action := ""
var note := ""
var bad := false


func reset(key: StringName) -> void:
	discard()
	if not OS.is_debug_build() or not CASES.any(func(spec: Dictionary) -> bool: return spec.id==key): return
	_case = key
	_phase = 0
	_variant = 0
	match _case:
		&"funding": _fund_setup()
		&"consent": _consent_setup()
		&"freight": _freight_setup()


func discard() -> void:
	_sandbox = null
	_case = &""
	_stored = {}
	rows.clear()
	headline = ""
	action = ""
	note = ""
	bad = false


func advance() -> void:
	if not OS.is_debug_build() or not _sandbox or action.is_empty() or bad: return
	match _case:
		&"funding": _fund_step()
		&"consent": _consent_step()
		&"freight": _freight_step()


func _fresh() -> UniverseState:
	_sandbox = UniverseState.create_new(SEED)
	_sandbox.set_meta(RpgSaveStore.CIVIC_BENCH_EPHEMERAL,true)
	_stored.clear()
	return _sandbox


func _show(caption: String,next_action: String,message: String = "") -> void:
	headline = caption
	action = next_action
	note = message


func _invalid(message: String) -> void:
	bad = true
	_show("复现条件已改变","",message)


func _cycles(n: int) -> void:
	if n>0: _sandbox.advance_time(float(n*GameClock.PERIOD))


func _label(id: StringName) -> String:
	return _sandbox.governance.polity_name(_sandbox,id)


func _cash(account: String) -> int:
	return _sandbox.ledger.cash(account)


func _sum(account: String, reference: String, src: String = "", dest: String = "") -> int:
	var total := 0
	for entry: Dictionary in _sandbox.ledger.journal.history(account):
		if entry.ref==reference and (src.is_empty() or entry.src==src) and (dest.is_empty() or entry.dst==dest):
			total += int(entry.amount)
	return total


func _fund_setup() -> void:
	var s := _fresh()
	_cycles(240)
	s.current_well_id = FORGE
	s.docked_station_id = PublicForgeRefit.STATION
	var control: int = BALANCES[_variant]
	var surplus := _cash(FUND_T)-control
	if surplus<0 or not s.ledger.open(LAB_ACCOUNT) or (surplus>0 and
			not s.ledger.transfer(FUND_T,LAB_ACCOUNT,surplus,"沙盘对照移账",REF)):
		_invalid("对照金库未能从真实开局余额建立。")
		return
	var p := s.forge_refit
	if not p.may_file(s):
		_invalid("自然库存、产权条件或材料报价已不符合该案。")
		return
	_stored = {"start":_cash(FUND_T),"quote":p.material_price(s),"last_seq":s.ledger.sequence}
	_fund_rows()
	_show("待提交申请","提交申请（不托管）")


func _fund_rows() -> void:
	var s := _sandbox
	var p := s.forge_refit
	var money := _cash(FUND_T)
	var escrow := _cash(FUND_E)
	var before_hold := (
		_cash(FUND_T)+_sum(FUND_E,p.project_ref(),FUND_T,FUND_E) if _phase==2 else money)
	var reserve := p.fiscal_reserve(s)
	var needed := int(_stored.quote)+PublicForgeRefit.WORK_FEE+reserve
	rows.assign([
		["初始金库", "%d Cr" % int(_stored.start)],
		["支出／保留", "%d 材料 + %d 工费 + %d 保留 = %d Cr" % [_stored.quote,PublicForgeRefit.WORK_FEE,reserve,needed]],
		["常规服务", "%d Cr／周期" % GovernanceService.COST[s.governance.region(FORGE).service]],
		["当前托管", "%d Cr" % escrow],
		["当前金库", "%d Cr" % money],
	])
	if _phase>=2:
		var regular: Array[String] = []
		for line: Dictionary in s.ledger.journal.history(FUND_T):
			if int(line.seq)>int(_stored.last_seq) and line.reason=="公共安保":
				regular.push_front("%d Cr" % int(line.delta))
		rows.append(["两期真实支出", "、".join(regular) if not regular.is_empty() else "无收据"])
		rows.append(["审核时金库／差额", "%d Cr ／ %+d Cr" % [before_hold,before_hold-needed]])


func _fund_step() -> void:
	var s := _sandbox
	var p := s.forge_refit
	match _phase:
		0:
			var seq := s.ledger.sequence
			var result := p.file(s,&"player")
			_phase = 1
			_fund_rows()
			if not result.ok or s.ledger.sequence!=seq or _cash(FUND_E)!=0 or _cash(FUND_T)!=int(_stored.start):
				_invalid("提交发生了意外变更；请重置本案。")
				return
			_show("已提交 · 资金未锁定","推进两期，执行审核","财政仍继续开支，到了复审时才重算余额。")
		1:
			_cycles(p.review_at-s.clock.cycle)
			_phase = 2
			_fund_rows()
			var next := "重放：金库 %d Cr 对照" % int(BALANCES[_variant+1]) if _variant+1<BALANCES.size() else ""
			if p.phase==PublicForgeRefit.Phase.REJECTED and p.last_reason==&"no_funds":
				_show("未拨款 · 不能保留基本预算",next)
			elif p.phase==PublicForgeRefit.Phase.FUNDED:
				_show("已承诺 · 真实工程托管入账",next)
			else:
				_invalid("实际审查结果不是该对照的财政结果。")
		2:
			_variant += 1
			_phase = 0
			_fund_setup()


func _consent_setup() -> void:
	var s := _fresh()
	var gov := s.governance.governments[IRON] as GovernmentState
	var other := s.governance.governments[&"qiming_civil"] as GovernmentState
	var r := s.governance.region(FORGE)
	var capital := s.governance.region(other.capital)
	var treasury := capital.treasury
	# 邀请后的独立答复期仍会正常支付地方安保；预算必须覆盖条件和这两期支出。
	var required: int = GovernmentPeerService.MIN_ACCEPT+GovernmentPeerService.MIN_RESERVE \
		+GovernanceService.COST[capital.service]*3
	for _tick in 128:
		if _cash(treasury)>=required: break
		_cycles(1)
	_stored = {"former_leader":gov.leader,"holder":r.holder,"term":r.term,
		"title":s.facilities.titles[PublicForgeRefit.STATION].owner,"operator":s.get_station_operator(PublicForgeRefit.STATION),
		"payer":treasury,"receiver":s.governance.region(gov.capital).treasury}
	gov.leader = &"player" # Local civil test entitlement, never an appointment of the active player.
	var opened := s.peer_claims.invite(s,&"player",FORGE)
	var invitation := s.peer_claims.current(FORGE)
	if not opened.ok or not invitation or invitation.kind!=PeerClaim.Kind.INVITE:
		_invalid(opened.reason if not opened.ok else "邀请没有形成待答复请求")
		return
	# 邀请本身不是对方主张；等到受邀方独立提出正式条件后才进入本沙盘。
	_cycles(maxi(0,invitation.answer_at-s.clock.cycle))
	var proposal := s.peer_claims.current(FORGE)
	if not proposal or not proposal.active() or proposal.kind!=PeerClaim.Kind.CLAIM \
			or proposal.player_signatory!=r.holder or proposal.amount!=GovernmentPeerService.MIN_ACCEPT:
		_invalid("受邀方没有独立提出可核对的正式条件")
		return
	_consent_rows()
	_show("待回应 · 没有签署","撤销原代表资格",proposal.note)


func _consent_rows() -> void:
	var s := _sandbox
	var r := s.governance.region(FORGE)
	var item := s.peer_claims.current(FORGE)
	var case_ref := item.case_ref()
	rows.assign([
		["案号／状态", "%s ／ %s" % [case_ref,item.status_label()]],
		["辖区／原任期", "%s ／ %d → %d" % [_label(r.holder),_stored.term,r.term]],
		["旧代表权限", "仍有效" if s.peer_claims.qualified(s,IRON) else "已撤销"],
		["提案补偿", "%d Cr（条款，不是付款）" % item.amount],
		["本案账上付款", "%d Cr" % _sum(String(_stored.payer),case_ref,String(_stored.payer),String(_stored.receiver))],
		["产权／运营", "%s ／ %s" % [s.equity.title(s.facilities.titles[PublicForgeRefit.STATION].owner),
			s.equity.title(s.get_station_operator(PublicForgeRefit.STATION))]],
	])


func _consent_step() -> void:
	var s := _sandbox
	var item := s.peer_claims.current(FORGE)
	if _phase==0:
		var gov := s.governance.governments[IRON] as GovernmentState
		gov.leader = _stored.former_leader
		var verdict := s.peer_claims.respond(s,&"player",FORGE,item.id,item.revision,&"accept")
		if verdict.ok:
			_invalid("已撤销的代表仍能同意；检查案件权限。")
			return
		_phase = 1
		_consent_rows()
		_show("旧答复已被拒绝","推进至答复时点",verdict.reason)
	elif _phase==1:
		_cycles(item.answer_at-s.clock.cycle)
		_phase = 2
		_consent_rows()
		var r := s.governance.region(FORGE)
		if item.status!=PeerClaim.Status.SUPERSEDED or r.term!=int(_stored.term) or r.holder!=_stored.holder or \
				s.facilities.titles[PublicForgeRefit.STATION].owner!=_stored.title or s.get_station_operator(PublicForgeRefit.STATION)!=_stored.operator or \
				_sum(String(_stored.payer),item.case_ref())+_sum(String(_stored.receiver),item.case_ref())!=0:
			_invalid("失效案仍改变了权限、产权或本案账本。")
			return
		_show("原案失效 · 无移交或付款","",item.note)


func _freight_setup() -> void:
	var s := _fresh()
	for _tick in 75:
		if not s.supply.shipment_ref.is_empty(): break
		_cycles(1)
	var ref := s.supply.shipment_ref
	var ship := s.economy.fleet.ships.get(ref.get_slice("/",0)) as ConvoyState
	var r := s.governance.region(TIDE)
	if ref.is_empty() or not ship or not s.supply.has_active_manifest(s,ref):
		_invalid("本次自然模拟没有合法装载的公共运单。")
		return
	var company := s.equity.companies.get(ship.company) as CompanyState
	company.managed = true
	company.manager = "player"
	_stored = {"ship":ship,"ref":ref,"trip":ship.trip,"term":r.term,"treasury":r.treasury,"quantity":ship.quantity,"escrow":_cash(CivilianSupply.CONTRACT_ACCOUNT)}
	_freight_rows()
	_show("有效运单 · 六件随船","执行本地民事换届","真实发运后才设置沙盘经理，不向沙盘外签发职务。")


func _freight_receipt() -> Dictionary:
	var ship := _stored.ship as ConvoyState
	for entry: Dictionary in ship.history:
		if entry.trip==_stored.trip: return entry
	return {}


func _freight_rows() -> void:
	var s := _sandbox
	var r := s.governance.region(TIDE)
	var ship := _stored.ship as ConvoyState
	var bank := CivilianSupply.CONTRACT_ACCOUNT
	var ref := String(_stored.ref)
	var receipt := _freight_receipt()
	var marked := s.reputation.events.filter(func(event: Dictionary) -> bool:
		return event.ref==CONTRACT+"/withdraw/"+ref).size()
	rows.assign([
		["运单／承运人", "%s ／ %s" % [ref,s.equity.title(ship.company)]],
		["当前辖区／任期", "%s ／ %d → %d" % [_label(r.holder),_stored.term,r.term]],
		["在途自购货物", "%d 件" % ship.quantity if receipt.is_empty() else "已进入独立结算记录"],
		["原公共占用", "持有" if s.supply.shipment_ref==ref else "已释放"],
		["公共托管／退款", "%d Cr ／ %d Cr" % [_cash(bank),_sum(bank,CONTRACT,bank,String(_stored.treasury))]],
		["退款账户", String(_stored.treasury)],
		["撤回信誉事件", str(marked)],
	])
	if not receipt.is_empty() and not (receipt.get("receipt",{}) as Dictionary).is_empty():
		var billing: Dictionary = receipt.receipt
		rows.append(["实际结算／契约", "普通市场" if str(receipt.contract).is_empty() else "公共采购"])
		rows.append(["实际毛额／税／净额", "%d ／ %d ／ %d Cr" % [billing.gross,billing.tax,billing.net]])


func _freight_step() -> void:
	var s := _sandbox
	var ship := _stored.ship as ConvoyState
	var ref := String(_stored.ref)
	var bank := CivilianSupply.CONTRACT_ACCOUNT
	match _phase:
		0:
			if not s.governance.force_transfer(s,TIDE,IRON):
				_invalid("沙盘民事换届未成功。")
				return
			_phase = 1
			_freight_rows()
			_show("新任期 · 旧公共订单已失效","核对旧撤回请求","任期先变更，托管尚未对账，承运人仍持实货。")
		1:
			var seq := s.ledger.sequence
			var old_events := s.reputation.events.size()
			var denied := s.enterprise.withdraw_public_contract(s,"player",ship.company,ship.id,ship.trip)
			if denied.ok or s.supply.shipment_ref!=ref or s.ledger.sequence!=seq or s.reputation.events.size()!=old_events:
				_invalid("旧撤回意外修改承运、账本或信誉。")
				return
			_phase = 2
			_freight_rows()
			_show("拒绝旧撤回 · 没有扣分","推进一期，对账退款",denied.reason)
		2:
			_cycles(1)
			if not s.supply.shipment_ref.is_empty() or _cash(bank)!=0 or ship.quantity!=int(_stored.quantity) or \
					_sum(bank,CONTRACT,bank,String(_stored.treasury))!=int(_stored.escrow):
				_invalid("托管和本案在途货物没有按预期各自处理。")
				return
			_phase = 3
			_freight_rows()
			_show("托管已退 · 货物仍归承运人","推进至普通到货","旧采购没有验收；普通民用结算随后独立处理。")
		3:
			for _tick in 20:
				if not _freight_receipt().is_empty(): break
				_cycles(1)
			var receipt := _freight_receipt()
			var r := s.governance.region(TIDE)
			if receipt.is_empty() or receipt.get("receipt",{}).is_empty() or not str(receipt.contract).is_empty() or \
					not s.supply.procurement_receipt.is_empty() or int(receipt.receipt.term)!=r.term or receipt.receipt.holder!=r.holder:
				_invalid("未得到新任期下独立的普通到货收据。")
				return
			_phase = 4
			_freight_rows()
			_show("实际普通到货 · 不是旧采购","")
