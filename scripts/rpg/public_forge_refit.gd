class_name PublicForgeRefit
extends RefCounted

## 单次地方公用堆架工程。原产权和运营关系不动；新增容量只服务三叉普通零件出库。
const STATION := CivilianSupply.PLANT
const WELL := &"amber_forge"
const GOVERNMENT := &"iron_civil"
const SIGNER := &"administration_iron_civil"
const OWNER := &"red_iron_mining"
const OPERATOR := &"red_iron_mining"
const TREASURY := "treasury:amber_forge"
const ESCROW := "escrow:public:amber_forge:rack"
const MATERIALS := {CivilianSupply.ORE:2,CivilianSupply.COMPONENT:1}
const CAPACITY_BONUS := 6
const WORK_FEE := 150
const FISCAL_RESERVE := 60
const MAX_MATERIAL_BILL := 500
const REVIEW_TICKS := 2
const OFFER_TICKS := 12
const BUILD_TICKS := 3
const ID_LIMIT := 1000000

enum Phase { IDLE, FILED, FUNDED, BUILDING, COMPLETE, REJECTED, EXPIRED, WITHDRAWN, CUSTODY }

var phase := Phase.IDLE
var serial := 0
var term := 0
var title_revision := 0
var filed := 0
var review_at := 0
var expires := 0
var finish_at := 0
var material_bill := 0
var reserve_at_signing := 0
var held: Dictionary = {}
var custody: Dictionary = {}
var receipt: Dictionary = {}
var completed_at := 0
var last_reason: StringName

func setup(s: UniverseState) -> bool:
	return s.ledger.open(ESCROW)

func project_ref() -> String:
	return "public-refit/amber-forge/rack/%d" % serial

func base_capacity(s: UniverseState) -> int:
	var market := s.market_for(STATION)
	return 2*market.target_stock_of(CivilianSupply.COMPONENT) if market else 0

func capacity(s: UniverseState) -> int:
	var base := base_capacity(s)
	# An installed public rack is physical infrastructure, not an appointment. Ownership or term changes
	# do not shrink it. The ordinary dock/market rules still decide whether the actual site is available.
	return base+(CAPACITY_BONUS if base>0 and phase==Phase.COMPLETE and s.station_in(WELL,STATION)!=null else 0)

func _rights(s: UniverseState) -> bool:
	var r := s.governance.region(WELL)
	var station := s.station_in(WELL,STATION)
	var title := s.facilities.titles.get(STATION) as FacilityTitle
	var company := s.equity.companies.get(OPERATOR) as CompanyState
	# 这项公开装卸设施采用已登记产权与经营者的限定自愿条款；不是向任意产权人强制摊派。
	return r!=null and r.recognized and r.kind==RegionalState.Authority.GOVERNMENT and r.holder==GOVERNMENT \
		and r.treasury==TREASURY and s.governance.can_manage(s,r,SIGNER) and s.people.has(String(SIGNER)) \
		and station!=null and station.dockable and title!=null and title.owner==OWNER \
		and s.get_station_operator(STATION)==OPERATOR and company!=null and not company.managed \
		and company.manager.is_empty()

func _current_terms(s: UniverseState) -> bool:
	return _rights(s) and s.governance.region(WELL).term==term \
		and int(s.facilities.titles[STATION].serial)==title_revision

func has_completion_consent(s: UniverseState) -> bool:
	return _current_terms(s)

func _at_site(s: UniverseState, actor: StringName) -> bool:
	return actor==&"player" and s.current_well_id==WELL and s.docked_station_id==STATION

func fiscal_reserve(s: UniverseState) -> int:
	var r := s.governance.region(WELL)
	# 最少保留既有本地服务底金；如果服务预算较高，把未来十二期费用留在原金库。
	return maxi(FISCAL_RESERVE,12*GovernanceService.COST[r.service]) if r else FISCAL_RESERVE

func material_price(s: UniverseState) -> int:
	var market := s.market_for(STATION)
	if not market: return 0
	var price := 0
	for id in MATERIALS:
		if not market.has_commodity(id): return 0
		price += int(market.preview_trade(id,int(MATERIALS[id]),false).total)
	return price

func congestion(s: UniverseState) -> bool:
	var market := s.market_for(STATION)
	var order := s.supply.plant
	if not market or market.stock_of(CivilianSupply.COMPONENT)+order.quantity<=base_capacity(s):
		return false
	for id in order.inputs:
		if market.stock_of(id)<int(order.inputs[id]): return false
	return true

func may_file(s: UniverseState) -> bool:
	var bill := material_price(s)
	return phase in [Phase.IDLE,Phase.REJECTED,Phase.EXPIRED,Phase.WITHDRAWN] and serial<ID_LIMIT \
		and _at_site(s,&"player") and _rights(s) and congestion(s) \
		and bill>0 and bill<=MAX_MATERIAL_BILL

static func _answer(ok: bool,code: StringName) -> Dictionary:
	return {"ok":ok,"code":code}

func _updated(s: UniverseState,code: StringName) -> Dictionary:
	last_reason = code
	s.market_changed.emit()
	return _answer(true,code)

func file(s: UniverseState,actor: StringName) -> Dictionary:
	if not _at_site(s,actor) or not _rights(s): return _answer(false,&"authority")
	if phase not in [Phase.IDLE,Phase.REJECTED,Phase.EXPIRED,Phase.WITHDRAWN] or serial>=ID_LIMIT:
		return _answer(false,&"already")
	if not congestion(s): return _answer(false,&"not_bound")
	var quote := material_price(s)
	if quote<1 or quote>MAX_MATERIAL_BILL or s.ledger.cash(ESCROW)!=0: return _answer(false,&"price")
	serial += 1
	term = s.governance.region(WELL).term
	title_revision = int(s.facilities.titles[STATION].serial)
	filed = s.clock.cycle
	review_at = filed+REVIEW_TICKS
	expires = filed+OFFER_TICKS
	finish_at = 0
	material_bill = quote
	reserve_at_signing = 0
	completed_at = 0
	held.clear()
	custody.clear()
	receipt.clear()
	phase = Phase.FILED
	return _updated(s,&"filed")

func _refund(s: UniverseState,successor: int,reason: StringName) -> bool:
	if phase==Phase.FUNDED:
		if s.ledger.cash(ESCROW)!=material_bill+WORK_FEE or not s.ledger.transfer(ESCROW,TREASURY,material_bill+WORK_FEE,
				"三叉公共堆架 · 原金库退款",project_ref(),s.actor_context(String(SIGNER),"退还未使用托管金","赤铁自治政府")):
			return false
		_fiscal(s,"rack_refit_refunded",material_bill+WORK_FEE)
	phase = successor
	_updated(s,reason)
	return true

func withdraw(s: UniverseState,actor: StringName,number: int) -> Dictionary:
	if not _at_site(s,actor) or serial!=number or phase not in [Phase.FILED,Phase.FUNDED]:
		return _answer(false,&"stale")
	return _answer(_refund(s,Phase.WITHDRAWN,&"withdrawn"),last_reason)

func delivery_quote(s: UniverseState) -> Dictionary:
	if phase!=Phase.FUNDED or s.clock.cycle>=expires: return _answer(false,&"expired")
	if not _at_site(s,&"player") or not _current_terms(s): return _answer(false,&"authority")
	var pay := s.governance.quote_sale(s,WELL,material_bill)
	if not pay.ok or pay.net<=0 or s.ledger.cash(ESCROW)!=material_bill+WORK_FEE: return _answer(false,&"ledger")
	var stamp := [serial,expires,title_revision] + pay.signature()
	var complete := true
	for id in MATERIALS:
		stamp.append(s.cargo_qty(id))
		if s.cargo_qty(id)<int(MATERIALS[id]): complete = false
	return {"ok":complete,"code":&"ready" if complete else &"materials","signature":stamp,"receipt":pay}

func deliver(s: UniverseState,actor: StringName,expected: Array) -> Dictionary:
	if not _at_site(s,actor): return _answer(false,&"authority")
	var quote := delivery_quote(s)
	if not quote.ok: return _answer(false,quote.code)
	if expected.is_empty() or expected!=quote.signature: return _answer(false,&"stale")
	var pay := quote.receipt as RegionalSaleQuote
	var rows: Array = []
	var contexts: Array = []
	var authorization := s.governance.region_authority_context(s,WELL,"三叉共用堆架 · 受领实物")
	s.governance.append_payment(rows,pay,STATION,actor,project_ref()+"/materials","三叉公共堆架 · 验收材料",s,
		authorization,contexts,ESCROW)
	if not s.ledger.batch(rows,"",contexts): return _answer(false,&"ledger")
	for id in MATERIALS:
		var remaining := s.cargo_qty(id)-int(MATERIALS[id])
		if remaining==0: s.cargo.erase(id)
		else: s.cargo[id] = remaining
	held = MATERIALS.duplicate()
	receipt = {"reference":project_ref()+"/materials","gross":pay.gross,"tax":pay.tax,"net":pay.net,"cycle":s.clock.cycle}
	s.governance.record_construction_tax(s,pay)
	_fiscal(s,"rack_refit_paid",pay.gross)
	phase = Phase.BUILDING
	finish_at = s.clock.cycle+BUILD_TICKS
	s._sync_cargo_quests()
	return _updated(s,&"building")

func advance(s: UniverseState,cycle: int) -> void:
	if phase in [Phase.FILED,Phase.FUNDED]:
		if not _current_terms(s):
			_refund(s,Phase.REJECTED,&"lost_consent")
			return
		if cycle>=expires:
			_refund(s,Phase.EXPIRED,&"expired")
			return
	if phase==Phase.FILED and cycle>=review_at:
		if not congestion(s):
			_refund(s,Phase.REJECTED,&"not_bound")
			return
		var retained := fiscal_reserve(s)
		var total := material_bill+WORK_FEE
		if s.ledger.cash(TREASURY)<retained+total or s.ledger.cash(ESCROW)!=0:
			_refund(s,Phase.REJECTED,&"no_funds")
			return
		# 正式辖区现任授权人按此一项政策审查，玩家提交申请不等于批准。
		if not s.ledger.transfer(TREASURY,ESCROW,total,"三叉公共堆架 · 地方批准托管",project_ref(),
				s.governance.region_authority_context(s,WELL,"赤铁自治政府 · 批准公用设施")):
			_refund(s,Phase.REJECTED,&"ledger")
			return
		reserve_at_signing = retained
		phase = Phase.FUNDED
		_fiscal(s,"rack_refit_reserved",total)
		_updated(s,&"funded")
	elif phase==Phase.BUILDING:
		if not _current_terms(s):
			_transfer_to_public_custody(s,cycle)
			return
		if cycle<finish_at: return
		if held!=MATERIALS or s.ledger.cash(ESCROW)!=WORK_FEE: return
		if not s.ledger.transfer(ESCROW,String(OPERATOR),WORK_FEE,"三叉公共堆架 · 完工工费",project_ref()+"/work",
				s.governance.region_authority_context(s,WELL,"赤铁自治政府 · 验收公用设施")):
			return
		held.clear()
		completed_at = cycle
		phase = Phase.COMPLETE
		_fiscal(s,"rack_refit_paid",WORK_FEE)
		_updated(s,&"complete")

## 可附于公开联络申请的已完工材料验收。看实际账证，不把申报、现货或承包商工费算给本人。
func liaison_evidence(s: UniverseState) -> Array[int]:
	if not _current_terms(s) or not _completed_liaison_receipt(s): return []
	var actual := _liaison_entries(s)
	if actual[0]<=0 or actual[1]<=actual[0] or actual[2]<=actual[1]:
		return []
	return actual


## 审签案卷引用原三张账证。仍在保存窗口的记录必须逐张匹配；
## 有界流水真正淘汰的旧行不阻止读取历史案卷，也不能据此申请新权利。
func retained_liaison_evidence(s: UniverseState, ids: Array[int], allow_retirement: bool) -> bool:
	if ids.size()!=3 or not _completed_liaison_receipt(s): return false
	var actual := _liaison_entries(s)
	var accounts := [TREASURY,"player",String(OPERATOR)]
	for i in accounts.size():
		if actual[i]>0:
			if actual[i]!=ids[i]: return false
		elif actual[i]<0 or not allow_retirement:
			return false
		else:
			var rows := s.ledger.journal.history(accounts[i])
			if rows.size()!=FundsJournal.ACCOUNT_LIMIT or int(rows.back().get("seq",0))<=ids[i]:
				return false
	return true


func _completed_liaison_receipt(s: UniverseState) -> bool:
	return phase==Phase.COMPLETE and completed_at>0 and held.is_empty() and custody.is_empty() \
		and s.ledger.cash(ESCROW)==0 and receipt.get("reference")==project_ref()+"/materials" \
		and receipt.get("gross")==material_bill and int(receipt.get("tax",-1))>=0 \
		and int(receipt.get("net",0))+int(receipt.get("tax",-1))==material_bill \
		and int(receipt.get("cycle",-1))>=filed+REVIEW_TICKS and int(receipt.get("cycle",-1))<expires \
		and completed_at>=int(receipt.get("cycle",-1))+BUILD_TICKS


func _liaison_entries(s: UniverseState) -> Array[int]:
	var ref := project_ref()
	return [
		_liaison_row(s,TREASURY,ref,TREASURY,ESCROW,material_bill+WORK_FEE,
			"三叉公共堆架 · 地方批准托管",filed+REVIEW_TICKS),
		_liaison_row(s,"player",ref+"/materials",ESCROW,"player",int(receipt.get("net",0)),
			"三叉公共堆架 · 验收材料",int(receipt.get("cycle",-1))),
		_liaison_row(s,String(OPERATOR),ref+"/work",ESCROW,String(OPERATOR),WORK_FEE,
			"三叉公共堆架 · 完工工费",completed_at),
	]


# 0 is absent; -1 is present but contradictory (or has an impossible amount).
func _liaison_row(s: UniverseState, account: String, ref: String, src: String, dst: String, amount: int,
		reason: String, at: int) -> int:
	if amount<=0: return -1
	var id := 0
	for row: Dictionary in s.ledger.journal.history(account):
		if row.get("ref")!=ref: continue
		if id>0 or row.get("src")!=src or row.get("dst")!=dst or row.get("actor")!=String(SIGNER) \
			or row.get("reason")!=reason or row.get("cycle")!=at or row.get("amount")!=amount \
			or row.get("delta")!=(amount if account==dst else -amount) or int(row.get("seq",0))<1:
			return -1
		id = int(row.seq)
	return id


func _transfer_to_public_custody(s: UniverseState,cycle: int) -> void:
	# The supplier was paid once on acceptance. Cancel only the unpaid work, and preserve the goods
	# already acquired for this public project under their original authority; they are not new market stock.
	if held!=MATERIALS or s.ledger.cash(ESCROW)!=WORK_FEE: return
	if not s.ledger.transfer(ESCROW,TREASURY,WORK_FEE,"三叉公共堆架 · 退未用工费",project_ref()+"/custody",
			s.actor_context(String(SIGNER),"原项目授权失效 · 按原约退未用工费","赤铁自治政府")):
		return
	custody = {"authority":GOVERNMENT,"treasury":TREASURY,"reference":project_ref()+"/custody",
		"exact_materials":held.duplicate(),"recorded_at":cycle}
	held.clear()
	phase = Phase.CUSTODY
	_fiscal(s,"rack_refit_refunded",WORK_FEE)
	_updated(s,&"custody")
	var target := TabletOpenRequest.new(&"governance",&"message",String(WELL))
	target.well_id = WELL
	target.page = &"forge_refit"
	target.term_id = term
	s.tablet.messages.economy_receipt(s,custody.reference,"三叉工程 · 物料转原公共保管",
		"已验收材料留在原公共项目。未付 %d Cr 工费退回同一琥珀炉地区金库。" % WORK_FEE,target)

func _fiscal(s: UniverseState,key: String,amount: int) -> void:
	var r := s.governance.region(WELL)
	if r: r.activity[key] = int(r.activity.get(key,0))+amount

func valid_state(s: UniverseState) -> bool:
	if not s.ledger.balances.has(ESCROW) or phase<Phase.IDLE or phase>Phase.CUSTODY or serial<0 or serial>ID_LIMIT:
		return false
	var balance := s.ledger.cash(ESCROW)
	if phase==Phase.IDLE:
		return serial==0 and term==0 and title_revision==0 and filed==0 and review_at==0 and expires==0 \
			and finish_at==0 and material_bill==0 and reserve_at_signing==0 and completed_at==0 \
			and held.is_empty() and custody.is_empty() and receipt.is_empty() and balance==0 and last_reason.is_empty()
	if serial<1 or term<1 or title_revision<1 or filed<0 or filed>s.clock.cycle or review_at!=filed+REVIEW_TICKS \
			or expires!=filed+OFFER_TICKS or material_bill<1 or material_bill>MAX_MATERIAL_BILL or last_reason.is_empty():
		return false
	if phase in [Phase.BUILDING,Phase.COMPLETE,Phase.CUSTODY]:
		if receipt.size()!=5 or receipt.get("reference")!=project_ref()+"/materials" \
				or receipt.get("gross")!=material_bill or not receipt.get("tax") is int or not receipt.get("net") is int \
				or not receipt.get("cycle") is int or receipt.net<=0 or receipt.tax<0 or receipt.net+receipt.tax!=material_bill \
				or receipt.cycle<review_at or receipt.cycle>=expires or receipt.cycle>s.clock.cycle \
				or reserve_at_signing<FISCAL_RESERVE or finish_at!=receipt.cycle+BUILD_TICKS:
			return false
		if phase==Phase.COMPLETE:
			return balance==0 and held.is_empty() and custody.is_empty() and completed_at>=finish_at and completed_at<=s.clock.cycle
		if phase==Phase.CUSTODY:
			return held.is_empty() and balance==0 and completed_at==0 and custody.size()==5 				and custody.get("authority")==GOVERNMENT and custody.get("treasury")==TREASURY 				and custody.get("reference")==project_ref()+"/custody" and custody.get("exact_materials")==MATERIALS 				and custody.get("recorded_at") is int and custody.recorded_at>=receipt.cycle and custody.recorded_at<=s.clock.cycle
		return held==MATERIALS and custody.is_empty() and balance==WORK_FEE and completed_at==0
	return receipt.is_empty() and held.is_empty() and custody.is_empty() and finish_at==0 and completed_at==0 \
		and (balance==material_bill+WORK_FEE and reserve_at_signing>=FISCAL_RESERVE if phase==Phase.FUNDED else balance==0)
