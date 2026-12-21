class_name PublicForgeRefitDesk
extends PanelContainer

const MINT := Color("#9bd2ad")
const AMBER := Color("#efbb69")
const PHASE := ["接受申请","地方审批","已托管 · 等待交料","公用堆架施工","已验收","未批准","已届期","已撤回","转政府保管"]
const LABEL := {
	&"authority":"须由赤铁自治政府现任授权，并维持产权与运营方原同意条件。",
	&"already":"已有一份进行中或已完工的工程。",
	&"not_bound":"当前普通零件未因仓满而限制有料生产。",
	&"price":"原料报价超出项目上限。",
	&"stale":"项目、税率或货舱变化，重新核对。",
	&"ledger":"资金没有结算；材料与容量始终不变。",
	&"lost_consent":"权限或产权已变更，案卷未批准或原资金已退款。",
	&"no_funds":"上次审核时，预算扣除必要准备金后不足；未拨款。",
	&"expired":"期限已过，未用资金退还原金库。",
	&"materials":"须交付 2 组赤铁矿锭和 1 组民用船舶零件。",
	&"filed":"已送交政府审核，尚未拨款。",
	&"funded":"现有地区资金已托管；可在三叉终端验收实际材料。",
	&"building":"材料已经验收和纳税，按原工期施工。",
	&"withdrawn":"撤回申请；未用资金原路退款。",
	&"complete":"已安装的普通堆架不会因任期或产权变化消失；不增加原料或保证产量。",
	&"custody":"原同意失效：退还未付工费，已支付的实物由原公共项目保管，不重付或追回。",
}

var _state: UniverseState
var _well: StringName
var _pending: Array = []
var _feedback: StringName
var _read_only := false

func _ready() -> void:
	%File.pressed.connect(_apply)
	%Deliver.pressed.connect(_review_delivery)
	%Withdraw.pressed.connect(_withdraw)
	%Cancel.pressed.connect(_cancel)
	%Confirm.pressed.connect(_confirm)

func bind(s: UniverseState,well: StringName,read_only := false) -> void:
	_state = s
	var changed := _well!=well or _read_only!=read_only
	_well = well
	_read_only = read_only
	visible = well==PublicForgeRefit.WELL
	if changed:
		_pending.clear()
		_feedback = &""
	if not visible: return
	var p := s.forge_refit
	var r := s.governance.region(well)
	var market := s.market_for(PublicForgeRefit.STATION)
	var local := s.docked_station_id==PublicForgeRefit.STATION and s.current_well_id==well
	var active := p.phase in [PublicForgeRefit.Phase.FILED,PublicForgeRefit.Phase.FUNDED,PublicForgeRefit.Phase.BUILDING]
	var quoted := p.material_bill if active else p.material_price(s)
	%Stage.text = PHASE[p.phase]
	%Capacity.text = "%d / %d 组" % [market.stock_of(CivilianSupply.COMPONENT) if market else 0,p.capacity(s)]
	%Capacity.tooltip_text = "普通堆架上限 %d；本工程最多加 %d，不包括私有柜台。" % [p.base_capacity(s),PublicForgeRefit.CAPACITY_BONUS]
	%Treasury.text = "%d Cr" % (s.ledger.cash(r.treasury) if r else 0)
	%Escrow.text = "%d Cr" % s.ledger.cash(PublicForgeRefit.ESCROW)
	%Proposal.visible = p.receipt.is_empty()
	%Materials.visible = p.receipt.is_empty()
	%Inputs.text = "%d Cr 料款 ＋ %d Cr 工费"%[quoted,PublicForgeRefit.WORK_FEE]
	%MinFund.text = "批准前留存 %d Cr"%p.fiscal_reserve(s)
	_funding_snapshot(s, r, p, quoted)
	var title := s.facilities.titles.get(PublicForgeRefit.STATION) as FacilityTitle
	%Owner.text = s.governance.polity_name(s,title.owner) if title else "未登记"
	%Operator.text = s.governance.polity_name(s,s.get_station_operator(PublicForgeRefit.STATION))
	%Governor.text = s.governance.polity_name(s,r.holder) if r else "未登记"
	%GovernorLabel.text = "现任治权 · 第 %d 任" % r.term if r else "现任治权"
	%Treasury.tooltip_text = "%s · 由当前辖区管理" % PublicForgeRefit.TREASURY
	_accountability(s,p)
	var detail: StringName = _feedback if not _feedback.is_empty() else p.last_reason
	%Status.text = LABEL.get(detail,"公用成品堆架；普通产线有料且因仓满时，最多多容纳两批。")
	if _read_only:
		%Status.text += " 此为旧任期入口，只读。"
	elif not local and p.phase not in [PublicForgeRefit.Phase.COMPLETE,PublicForgeRefit.Phase.CUSTODY]:
		%Status.text += " 须在三叉泊位办理。"
	if active and p.phase==PublicForgeRefit.Phase.BUILDING and not p.has_completion_consent(s):
		%Status.text = "原批准或产权条件失效；下一次处理退未付工费并登记原政府保管的实物。"
	%Next.visible = active
	if active:
		match p.phase:
			PublicForgeRefit.Phase.FILED: %Next.text = "预计 T%d 审核；这不是拨款授权。"%p.review_at
			PublicForgeRefit.Phase.FUNDED: %Next.text = "T%d 截止；未交料可撤回并全额退还托管。"%p.expires
			_: %Next.text = "最早 T%d 验收，人员与地区权限需仍有效。"%p.finish_at
	var reviewing := not _pending.is_empty()
	var delivery := p.delivery_quote(s)
	%File.visible = not _read_only and not active and p.phase not in [PublicForgeRefit.Phase.COMPLETE,PublicForgeRefit.Phase.CUSTODY]
	%File.disabled = not p.may_file(s)
	%Deliver.visible = not _read_only and p.phase==PublicForgeRefit.Phase.FUNDED and not reviewing
	%Deliver.disabled = not delivery.has("receipt")
	%Withdraw.visible = not _read_only and local and p.phase in [PublicForgeRefit.Phase.FILED,PublicForgeRefit.Phase.FUNDED] and not reviewing
	%Review.visible = reviewing
	if reviewing:
		var tax := delivery.get("receipt") as RegionalSaleQuote
		var agrees: bool = delivery.get("signature",[])==_pending and delivery.ok
		%Confirm.disabled = not agrees
		%Receipt.text = "实付玩家 %d Cr  /  本地税 %d Cr" % [tax.net,tax.tax] if tax else "报价不可用。"
		if not agrees: %Status.text = LABEL.get(delivery.code,LABEL[&"stale"])
	%Stage.modulate = MINT if p.phase==PublicForgeRefit.Phase.COMPLETE else AMBER

func _funding_snapshot(s: UniverseState, r: RegionalState, p: PublicForgeRefit, quoted: int) -> void:
	%Funding.visible = not _read_only and r != null and p.receipt.is_empty() and p.phase not in [
		PublicForgeRefit.Phase.FUNDED, PublicForgeRefit.Phase.BUILDING,
		PublicForgeRefit.Phase.COMPLETE, PublicForgeRefit.Phase.CUSTODY]
	if not %Funding.visible:
		return
	%FundingMargin.tooltip_text = "当前地区金库，扣除必要留存、料款和工费后的差额；不是未来余额。"
	%ServiceBudget.text = "常规服务预算 %d Cr／周期" % GovernanceService.COST[r.service]
	%FundingMargin.modulate = Color.WHITE
	if quoted <= 0 or quoted > PublicForgeRefit.MAX_MATERIAL_BILL:
		%FundingMargin.text = "当前缺少可用报价"
		return
	var margin := s.ledger.cash(r.treasury)-p.fiscal_reserve(s)-quoted-PublicForgeRefit.WORK_FEE
	%FundingMargin.text = _margin_label(margin)
	%FundingMargin.modulate = AMBER if margin < 0 else MINT

static func _margin_label(margin: int) -> String:
	if margin < 0:
		return "按当前余额缺 %d Cr" % absi(margin)
	return "按当前余额余 %d Cr" % margin

func focus_audit() -> void:
	if %Audit.is_visible_in_tree(): %AuditHeading.grab_focus()

func _accountability(s: UniverseState,p: PublicForgeRefit) -> void:
	%Audit.visible = p.serial>0
	if not %Audit.visible: return
	var authority := s.governance.polity_name(s,PublicForgeRefit.GOVERNMENT)
	%AuditHeading.text = "工程案卷  #%02d" % p.serial
	%AuditHeading.tooltip_text = p.project_ref()
	%Filed.text = "%s · 第 %d 任" % [authority,p.term]
	%Filed.tooltip_text = "T%d 申请 · 登记产权版本 %d" % [p.filed,p.title_revision]
	if p.reserve_at_signing>0: %Filed.tooltip_text += " · 批准留存 %d Cr" % p.reserve_at_signing
	%Amounts.visible = not p.receipt.is_empty()
	if %Amounts.visible:
		%Gross.text = GovernanceMoney.amount(p.receipt.gross)
		%Net.text = GovernanceMoney.amount(p.receipt.net)
		%Tax.text = GovernanceMoney.amount(p.receipt.tax)
		%Amounts.tooltip_text = "%s · T%d" % [p.receipt.reference,p.receipt.cycle]
	var custody := p.phase==PublicForgeRefit.Phase.CUSTODY
	var complete := p.phase==PublicForgeRefit.Phase.COMPLETE
	var returned := p.reserve_at_signing>0 and p.phase in [PublicForgeRefit.Phase.REJECTED,PublicForgeRefit.Phase.EXPIRED,PublicForgeRefit.Phase.WITHDRAWN]
	%Disposition.visible = custody or complete or returned
	%MaterialLabel.visible = custody or complete
	%ExactGoods.visible = custody or complete
	%MaterialHolder.visible = custody or complete
	if custody:
		_close_cash(s,"未付工费退款",p.custody.reference,p.custody.treasury,"琥珀炉地区金库")
		%MaterialLabel.text = "原公共项目保管"
		%MaterialHolder.text = s.governance.polity_name(s,p.custody.authority)
		%ExactGoods.text = "%d 矿 · %d 零件" % [p.custody.exact_materials.get(CivilianSupply.ORE,0),p.custody.exact_materials.get(CivilianSupply.COMPONENT,0)]
	elif complete:
		_close_cash(s,"已付完工工费",p.project_ref()+"/work",String(PublicForgeRefit.OPERATOR),
			s.governance.polity_name(s,PublicForgeRefit.OPERATOR))
		%MaterialLabel.text = "已安装"
		%MaterialHolder.text = "普通零件堆架"
		%ExactGoods.text = "+%d 组上限" % PublicForgeRefit.CAPACITY_BONUS
	elif returned:
		_close_cash(s,"未用托管退款",p.project_ref(),PublicForgeRefit.TREASURY,"琥珀炉地区金库")

func _close_cash(s: UniverseState,caption: String,reference: String,destination: String,account_name: String) -> void:
	%FinalLabel.text = caption
	%FinalCash.text = "未找到凭条"
	%FinalAccount.text = account_name
	%FinalAccount.tooltip_text = destination
	%Disposition.tooltip_text = reference
	for entry: Dictionary in s.ledger.journal.history(PublicForgeRefit.ESCROW):
		if entry.src==PublicForgeRefit.ESCROW and entry.dst==destination and entry.ref==reference:
			%FinalCash.text = GovernanceMoney.amount(entry.amount)
			%Disposition.tooltip_text = "%s · T%d" % [reference,entry.cycle]
			break

func _apply() -> void:
	if _read_only: return
	var result := _state.forge_refit.file(_state,&"player")
	_feedback = &"" if result.ok else result.code
	bind(_state,_well,_read_only)

func _withdraw() -> void:
	if _read_only: return
	var p := _state.forge_refit
	var result := p.withdraw(_state,&"player",p.serial)
	_feedback = &"" if result.ok else result.code
	bind(_state,_well,_read_only)

func _review_delivery() -> void:
	if _read_only: return
	var q := _state.forge_refit.delivery_quote(_state)
	_pending = q.get("signature",[]).duplicate()
	_feedback = &"" if q.ok else q.code
	bind(_state,_well,_read_only)
	if %Confirm.disabled: %Cancel.grab_focus()
	else: %Confirm.grab_focus()

func _cancel() -> void:
	_pending.clear()
	_feedback = &""
	bind(_state,_well,_read_only)

func _confirm() -> void:
	if _read_only: return
	if _pending.is_empty() or %Confirm.disabled: return
	var signed := _pending.duplicate()
	_pending.clear()
	var result := _state.forge_refit.deliver(_state,&"player",signed)
	_feedback = &"" if result.ok else result.code
	bind(_state,_well,_read_only)
