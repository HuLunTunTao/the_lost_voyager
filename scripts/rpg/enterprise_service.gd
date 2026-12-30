class_name EnterpriseService
extends RefCounted

const FEE := 200
const PRICE := 1200
const CAP := 8
const FARE := CivilFreightTerms.FARE
const WAGE := CivilFreightTerms.WAGE
const REPAIR := 400
const POLICIES := ["保守", "均衡", "激进"]
const RISKS := [30, 20, 10]
const RETAIN := [2.0, 1.5, 1.0]
var offer := {}
var inbox: Array[Dictionary] = []
var founded := ""
var _number := 0
var _vessel := 0
var _message := 0
var _ticket := 0
var _used := {}
var _sample := 0

func setup(s: UniverseState) -> void:
	s.ledger.open("escrow")
	for id in s.equity.companies:
		s.ledger.open(id)
	# 流通股池也是直接股东；分红必须能进入它的账户。
	s.ledger.open("float")
	for ship: ConvoyState in s.economy.fleet.ships.values():
		s.ledger.external(ship.company, 5000, "开局经营金", ship.id)
	s.people.player.job = "舰长"
	s.people.xingjian.job = "创始人"
	s.people.xingjian.employer = "startup"
	var hu: PersonState = s.people.xiaohu
	hu.ambition = 85
	hu.social = 65
	hu.job = "船长"
	hu.employer = "stlg"
	hu.vessel = "express1"
	s.economy.fleet.ships.express1.captain = hu.id
	s.ledger.external(hu.id, 1900, "初始储蓄")

func introduce(s: UniverseState) -> void:
	var hu: PersonState = s.people.xiaohu
	if not hu.known:
		hu.known = true
		s.knowledge_changed.emit()
		hu.health_of_relation = 10
		hu.note("小红向我提过你，你好，舰长！")
		s.market_changed.emit()

func cooperate(s: UniverseState) -> void:
	var hu: PersonState = s.people.xiaohu
	if hu.known and not hu.willing:
		hu.willing = true
		hu.health_of_relation += 10
		hu.note("已收到你的合作意向。")
		s.market_changed.emit()

func quote(s: UniverseState) -> Dictionary:
	_ticket += 1
	return {"id":_ticket, "until":s.clock.cycle + 2}

func _claim(s: UniverseState, actor: String, q: Dictionary) -> bool:
	var seq := int(q.get("id", 0))
	if seq <= int(_used.get(actor, 0)) or seq > _ticket or s.clock.cycle > int(q.get("until",-1)):
		return false
	_used[actor] = seq
	return true

func _fail(reason: String) -> Dictionary:
	return {"ok":false, "code":"rejected", "reason":reason}

func _ok(s: UniverseState, id: String, reason: String) -> Dictionary:
	s.market_changed.emit()
	return {"ok":true, "code":"ok", "id":id, "reason":reason}

func manager_context(s: UniverseState, co: CompanyState, decision: String = "经理决定") -> Dictionary:
	if co == null or co.manager.is_empty():
		return s.actor_context("", "系统自动结算")
	return s.actor_context(co.manager, decision, "经理")

func shareholder_context(s: UniverseState, actor: String) -> Dictionary:
	return s.actor_context(actor, "股东决定", "股东")

func register(s: UniverseState, actor: String, title: String, capital: int, q: Dictionary) -> Dictionary:
	if actor != "player" or not _claim(s, actor, q):
		return _fail("登记请求重复或已过期")
	return _found(s, actor, title, capital, 0)

func _found(s: UniverseState, actor: String, title: String, capital: int, partner: int) -> Dictionary:
	if title.contains("\n") or title.contains("\r") or title.contains("\t"):
		return _fail("名称不能包含控制字符")
	title = title.strip_edges()
	if title.is_empty() or title.length() > 24 or title.to_lower() in ["isa","icb","unknown","星际管理局","星际中央银行","未披露代持"]:
		return _fail("请输入 1～24 字的非保留名称")
	for key in EquityGraph.NAMES.keys() + s.equity.companies.keys() + s.people.keys():
		var label: String = EquityGraph.NAMES.get(key, s.equity.title(key))
		if label.nocasecmp_to(title) == 0 or str(key).nocasecmp_to(title) == 0:
			return _fail("名称已被使用")
	if capital < 0 or capital > AccountLedger.LIMIT or partner < 0 or partner > AccountLedger.LIMIT or (partner > 0 and (actor == "player" or capital == 0)):
		return _fail("出资无效")
	if s.ledger.cash(actor) < capital + FEE:
		return _fail("创始人还缺 %d Cr" % (capital + FEE - s.ledger.cash(actor)))
	var id := "isa_%06d" % (_number + 1)
	var founder := s.actor_context(actor, "创始人决定", "创始人")
	var rows := [[actor, "sys:ISA", FEE, "登记费", id]]
	var contexts := [founder]
	if capital > 0:
		rows.append([actor, id, capital, "股本", id])
		contexts.append(founder)
	if partner > 0:
		rows.append(["player", id, partner, "合伙出资", id])
		contexts.append(s.actor_context("player", "股东决定", "投资人"))
	if not s.ledger.batch(rows, id, contexts):
		return _fail("出资不足，未扣款")
	_number += 1
	var co := CompanyState.new(id, title)
	co.managed = true
	co.manager = actor
	co.contributed[actor] = capital
	s.equity.companies[id] = co
	s.knowledge_changed.emit()
	var row := {}
	row[actor] = EquityGraph.TOTAL
	if partner > 0:
		row[actor] = EquityGraph.TOTAL * capital / (capital + partner)
		row.player = EquityGraph.TOTAL - row[actor]
		co.contributed.player = partner
	s.equity.owners[id] = row
	s.equity.invalidate()
	if actor == "xiaohu":
		founded = id
		var hu: PersonState = s.people.xiaohu
		s.economy.fleet.ships[hu.vessel].captain = ""
		hu.vessel = ""
		hu.employer = id
		hu.job = "经理"
		co.policy = 2
	s.push_news("ISA 登记", title + " 已成立", "创始人：" + s.equity.title(actor), {"company":id})
	return _ok(s, id, "企业登记成功")

func assets(s: UniverseState, id: String) -> Array[ConvoyState]:
	var result: Array[ConvoyState] = []
	for c: ConvoyState in s.economy.fleet.ships.values():
		if c.company == id and not s.civil_ops.lost(c.id):
			result.append(c)
	return result

func _group_fleet(s: UniverseState) -> Dictionary:
	var groups := {}
	for vessel: ConvoyState in s.economy.fleet.ships.values():
		if s.civil_ops.lost(vessel.id): continue
		var id := String(vessel.company)
		if not groups.has(id):
			var ships: Array[ConvoyState] = []
			groups[id] = ships
		groups[id].append(vessel)
	return groups

func can_deliver_to(s: UniverseState, well_id: StringName) -> bool:
	return FreightRoutes.market_at(s, well_id) != null

## 返回可参与遴选的真实人物；已在岗者仍可显示为不可任命。
func manager_roster(s: UniverseState) -> Array[String]:
	var ids: Array[String] = []
	for person: PersonState in s.people.values():
		if person.can_manage_enterprise and person.id != "player":
			ids.append(person.id)
	ids.sort()
	return ids

func company(s: UniverseState, id: String) -> CompanyState:
	var co: CompanyState = s.equity.companies.get(id)
	return co if co and co.managed and s.equity.owners.has(id) else null


## 存续企业：仍在股权图上有股权行的公司，含未委托经营的预定义公司；已并入的空壳不算。
func active(s: UniverseState, id: String) -> CompanyState:
	var co: CompanyState = s.equity.companies.get(id)
	return co if co and s.equity.owners.has(id) else null

func authorized(s: UniverseState, id: String, access: OrganizationAccess = null) -> bool:
	var co := company(s, id)
	if not co:
		return false
	if co.manager == "player" or s.equity.owners[id].get("player", 0) >= EquityGraph.TOTAL / 2:
		return true
	return (access if access else OrganizationAccess.new(s)).controls(id)


## 持股、被代表的持股以及议案登记日投票人，都能进入企业详情参与治理。
func accessible(s: UniverseState, id: String, access: OrganizationAccess = null) -> bool:
	if authorized(s, id, access):
		return true
	if not company(s, id):
		return false
	var key := StringName(id)
	return (
		s.corporate_governance.player_has_interest(s, key)
		or s.corporate_governance.player_has_snapshot_ballot(s, key)
	)


func can_manage(s: UniverseState) -> bool:
	var access := OrganizationAccess.new(s)
	for id in s.equity.companies:
		if authorized(s, id, access):
			return true
	return false


## 股东会入口：委托经营的公司沿用原判定；未委托经营的存续公司只要玩家有表决权也可进入。
func meetable(s: UniverseState, id: String, access: OrganizationAccess = null) -> bool:
	if accessible(s, id, access):
		return true
	if active(s, id) == null:
		return false
	var key := StringName(id)
	return (
		s.corporate_governance.player_has_interest(s, key)
		or s.corporate_governance.player_has_snapshot_ballot(s, key)
	)

func buy_ship(s: UniverseState, actor: String, id: String, well: String, q: Dictionary) -> Dictionary:
	var co := company(s, id)
	if not co or actor.is_empty() or co.manager != actor or not _claim(s, actor, q):
		return _fail("无购船权限或报价已过期")
	var purchase := _purchase_ship(s, co, well, assets(s, id).size())
	if purchase.ok:
		s.market_changed.emit()
	return purchase

## 经理审议批量完成后再发信号，期间买船/派息都不修改现货市场。
func _purchase_ship(s: UniverseState, co: CompanyState, well: StringName, count: int, home_station: StringName = &"") -> Dictionary:
	var berth := s.station_in(well,home_station)
	if home_station == &"":
		if not can_deliver_to(s,well):
			return _fail("交付井无主站市场")
	elif not berth or not berth.dockable or not s.market_for(home_station):
		return _fail("交付站没有可接入的市场")
	if count >= 3:
		return _fail("已达三艘上限")
	var building := well == CivilianSupply.YARD_WELL
	if building:
		if (not home_station.is_empty() and home_station!=CivilianSupply.YARD) or not s.market_for(CivilianSupply.YARD):
			return _fail("双潮货船工程只能在双潮转运站办理交付")
		if not s.supply.hull_ready():
			return _fail("双潮港尚无通过验收的民用货船；请查看交易所的造船工程")
		if not s.supply.can_claim_hull(co.id):
			return _fail("该验收货船已登记给另一家委托企业")
	var key := "carrier_%06d" % (_vessel + 1)
	if s.economy.fleet.ships.has(key) or not s.ledger.external(co.id, -PRICE, "标准商船", key, manager_context(s, co)):
		return _fail("公司还缺 %d Cr" % (PRICE - s.ledger.cash(co.id)))
	_vessel += 1
	var label := "民用货船 · " + s.supply.hull_serial if building else "货运 %06d" % _vessel
	s.economy.fleet.add(s,key,label,co.id,well,CAP,CivilianSupply.YARD if building else home_station)
	if building:
		s.supply.note_handover(s,co.id,key,PRICE)
	s.economy.fleet.ships[key].ready_cycle = s.clock.cycle + 1
	co.stats.ships += 1
	co.status = "待派单"
	return {"ok":true, "code":"ok", "id":key, "reason":"货船已交付"}

func order_berth(s: UniverseState, actor: String, id: String, ship_id: StringName, station_id: StringName) -> Dictionary:
	var co := company(s,id)
	var ship := s.economy.fleet.ships.get(ship_id) as ConvoyState
	if actor!="player" or not co or co.manager!="player" or not ship or ship.company!=co.id:
		return _fail("只有当值经理可调度本企业货船")
	if ship.phase!=ConvoyState.Phase.DOCKED or s.civil_ops.excluded(ship.id):
		return _fail("货船尚未靠泊就绪，不能转泊")
	if station_id==ship.station:
		return _fail("货船已在该站点")
	var berth := s.station_in(ship.well,station_id)
	if not berth or not berth.dockable or not s.market_for(station_id):
		return _fail("只能调往同一重力井内可接入的站点")
	if not s.civil_ops.permits_berth(s,co.id,station_id):
		return _fail("目的站点当前不接受本企业靠泊")
	if s.ledger.cash(co.id)<=FARE:
		return _fail("企业余额不足以支付 %d Cr 航费" % FARE)
	ship.planned_destination = ship.well
	ship.planned_station = station_id
	if ship.ready_cycle>s.clock.cycle:
		ship.status = "待转泊 · "+berth.display_name
		s.market_changed.emit()
		return {"ok":true,"code":"ok","reason":"已预约同井转泊 %s，就绪后扣 %d Cr 航费" % [berth.display_name,FARE]}
	s.economy.fleet.dispatch(s,ship)
	if ship.phase==ConvoyState.Phase.DOCKED:
		return _fail(ship.status if not ship.status.is_empty() else "靠泊调度未生效")
	s.market_changed.emit()
	return {"ok":true,"code":"ok","reason":"已排程同井转泊 %s，航费 %d Cr；不采购或销售货物" % [berth.display_name,FARE]}

func top_up(s: UniverseState, actor: String, id: String, amount: int, q: Dictionary) -> Dictionary:
	var co := company(s, id)
	if not co or actor != "player" or not s.equity.owners[id].has(actor) or not _claim(s, actor, q):
		return _fail("非直接股东或确认已失效")
	if amount <= 0 or amount > 100000000:
		return _fail("请输入有效补资额")
	var rows := []
	var contexts := []
	var portions := {}
	for holder in s.equity.owners[id]:
		var exact: float = amount * s.equity.owners[id][holder] / EquityGraph.TOTAL
		var part := roundi(exact)
		if absf(exact - part) > 0.000001 or part <= 0:
			return _fail("请调整金额，按持股比例整分")
		if holder != actor and (s.ledger.cash(id) >= reserve(s, co) or s.ledger.cash(holder) < part + 200):
			return _fail("合伙人拒绝：无周转缺口或储蓄不足")
		portions[holder] = part
		rows.append([holder, id, part, "同比补资", id])
		contexts.append(shareholder_context(s, String(holder)))
	if not s.ledger.batch(rows, "", contexts):
		return _fail("出资账户不足")
	for holder in portions:
		co.contributed[holder] = int(co.contributed.get(holder,0)) + int(portions[holder])
	return _ok(s, id, "补资到账")

## 只供股东会已通过的经理任免议案调用；权限判断在议案层。
func manager_appointment_error(s: UniverseState, id: String, person: String) -> String:
	var co := company(s, id)
	if co == null:
		return "企业不存在或不在营"
	var p: PersonState = s.people.get(person)
	if p == null or (person != "player" and not p.can_manage_enterprise):
		return "无效人选"
	if co.manager == person:
		return "已任职"
	if person != "player" and (p.job != "待聘" or not p.employer.is_empty()
			or s.governance.has_assignment(person)):
		return "岗位冲突"
	return ""


func apply_manager_appointment(s: UniverseState, id: String, person: String) -> Dictionary:
	var error := manager_appointment_error(s, id, person)
	if not error.is_empty():
		return _fail(error)
	var co := company(s, id)
	if co.manager not in ["","player"]:
		var old: PersonState = s.people[co.manager]
		old.employer = ""
		old.job = "待聘"
	co.manager = person
	if co.status == "经理缺位":
		co.status = "待派单"
	s.governance.manager_changed(s,id)
	if person != "player":
		var p: PersonState = s.people[person]
		p.employer = id
		p.known = true
		s.knowledge_changed.emit()
		p.job = "经理"
		co.policy = 0 if p.risk < 35 else (2 if p.risk > 65 else 1)
	return _ok(s, id, "经理已更新")


func apply_manager_dismissal(s: UniverseState, id: String) -> Dictionary:
	var co := company(s, id)
	if co == null:
		return _fail("企业不存在或不在营")
	if co.manager.is_empty():
		return _fail("经理已经空缺")
	if co.manager not in ["","player"]:
		var old: PersonState = s.people.get(co.manager)
		if old:
			old.employer = ""
			old.job = "待聘"
	co.manager = ""
	co.status = "经理缺位"
	s.governance.manager_changed(s, StringName(id))
	return _ok(s, id, "经理已卸任")


## 成对设置供确实要同时替换两项的调用方使用；单项确认不可携带另一项的旧快照。
func policy(s: UniverseState, actor: String, id: String, mode: int, allowed: bool) -> Dictionary:
	var co := _policy_manager(s, actor, id)
	if not co or mode not in [0,1,2]:
		return _fail("经理权限或方针无效")
	co.policy = mode
	co.expansion = allowed
	return _ok(s, id, "方针已更新")


func _policy_manager(s: UniverseState, actor: String, id: String) -> CompanyState:
	var co := company(s, id)
	return co if co and not actor.is_empty() and co.manager == actor else null


## 确认时重新检查现任经理；只修改玩家这次选择的项目。
func set_operating_mode(s: UniverseState, actor: String, id: String, mode: int) -> Dictionary:
	var co := _policy_manager(s, actor, id)
	if not co or mode not in [0,1,2]:
		return _fail("经理权限或方针无效")
	co.policy = mode
	return _ok(s, id, "方针已更新")


func set_expansion_allowed(s: UniverseState, actor: String, id: String, allowed: bool) -> Dictionary:
	var co := _policy_manager(s, actor, id)
	if not co:
		return _fail("经理权限或方针无效")
	co.expansion = allowed
	return _ok(s, id, "方针已更新")


func reserve(s: UniverseState, co: CompanyState) -> int:
	return _reserve(co.policy, working_capital(s, co.policy), assets(s, co.id))

func _reserve(mode: int, capital: int, ships: Array[ConvoyState]) -> int:
	var result := ceili(capital * float(RETAIN[mode]))
	if ships.is_empty():
		result += PRICE
	for ship in ships:
		if ship.waiting_repair:
			result += REPAIR
	return result

func auto_dividend_enabled(co: CompanyState) -> bool:
	return co.auto_dividend if co.auto_dividend_configured else co.manager not in ["","player"]

func set_auto_dividend(s: UniverseState, actor: String, id: String, value: bool) -> Dictionary:
	var co := company(s,id)
	if not co or co.manager != actor or actor != "player":
		return _fail("只有现任经理可以设置自动派息")
	co.auto_dividend = value
	co.auto_dividend_configured = true
	return _ok(s,id,"自动派息方针已更新")

func _dividend_due(s: UniverseState, co: CompanyState) -> bool:
	return s.clock.cycle - co.last_dividend >= 10 and co.realized > co.paid

func distributable(s: UniverseState, co: CompanyState) -> int:
	if not _dividend_due(s, co):
		return 0
	return _dividend_room(s, co, reserve(s, co))

func _dividend_room(s: UniverseState, co: CompanyState, held_cash: int) -> int:
	return maxi(0, mini(co.realized - co.paid, s.ledger.cash(co.id) - held_cash))

func distribute(s: UniverseState, actor: String, id: String, amount: int, q: Dictionary) -> Dictionary:
	var co := company(s, id)
	if not co or co.manager != actor or actor.is_empty() or not _claim(s, actor, q):
		return _fail("经理权限或报价已失效")
	if amount <= 0 or amount > distributable(s, co):
		return _fail("超出本周期可分配盈余")
	var result := _pay_dividend(s, co, amount)
	if result.ok:
		s.market_changed.emit()
	return result

func _pay_dividend(s: UniverseState, co: CompanyState, amount: int, automatic := false) -> Dictionary:
	var id := co.id
	for holder in s.equity.owners[id]:
		if not s.ledger.balances.has(holder):
			return _fail("股东账户不存在")
	var split := DividendSplit.split(amount, s.equity.owners[id], EquityGraph.TOTAL)
	if split.is_empty():
		return _fail("股权行异常")
	var parts: Dictionary = split.parts
	var ids: Array = split.order
	var rows := []
	var contexts := []
	var decision := s.actor_context("","按企业自动派息方针结算") if automatic else manager_context(s,co,"经理决定")
	var ref := "dividend/%s/%d" % [id,s.clock.cycle]
	for holder in ids:
		if parts[holder] > 0:
			rows.append([id, holder, parts[holder], "股息", ref])
			contexts.append(decision)
	if not s.ledger.batch(rows, "", contexts):
		return _fail("分红未入账")
	co.last_dividend = s.clock.cycle
	co.paid += amount
	for holder in ids:
		co.payouts[holder] = int(co.payouts.get(holder, 0)) + int(parts[holder])
		# 公司股东收到的股息是可再分配的已实现利润，不能只停在现金余额里。
		var holder_company: CompanyState = s.equity.companies.get(holder)
		if holder_company and holder != id:
			holder_company.realized += int(parts[holder])
	if automatic and int(parts.get("player",0)) > 0:
		var target := TabletOpenRequest.new(&"enterprise",&"message",co.id)
		target.page = &"dividend"
		target.filter_id = StringName(ref)
		s.tablet.messages.economy_receipt(s,ref,co.title+" · 股息到账","自动入账 %d Cr（本期共派 %d Cr）" % [parts.player,amount],target)
	return {"ok":true,"code":"ok","id":id,"reason":"已按直接持股分红","ref":ref}

## Read-only: earned receipts survive changes in management and the share register.
## A record-date vote alone is not current permission to browse financial receipts.
func can_read_dividends(s: UniverseState, id: StringName) -> bool:
	if company(s,id)!=null:
		return authorized(s,id) or s.corporate_governance.player_has_interest(s,id)
	if not s.equity.merged(id):
		return false
	# 被吸收方的原凭条按原账户保留；对存续公司有表决权者可继续查阅。
	var heir := s.equity.survivor(id)
	return active(s,String(heir))!=null and (authorized(s,heir) or s.corporate_governance.player_has_interest(s,heir))

func dividend_receipt(s: UniverseState, id: StringName, reference := "") -> Dictionary:
	# 被吸收方保留原账户与原股权行记录，股息凭条仍按原前缀核对。
	var co: CompanyState = s.equity.companies.get(id)
	if co==null or co.paid<=0 or not can_read_dividends(s,id):
		return {}
	var prefix := "dividend/%s/" % id
	var ref := reference if not reference.is_empty() else prefix+str(co.last_dividend)
	if not ref.begins_with(prefix): return {}
	var cycle_text := ref.trim_prefix(prefix)
	if not cycle_text.is_valid_int(): return {}
	var cycle := int(cycle_text)
	if cycle<0 or cycle>mini(co.last_dividend,s.clock.cycle) or ref!=prefix+str(cycle): return {}
	var book := s.ledger.journal.history(String(id))
	var rows: Array[Dictionary] = []
	var distinct := {}
	var total := 0
	var closing := 0
	for row: Dictionary in book:
		if row.ref!=ref or row.cycle!=cycle or row.src!=String(id) or row.reason!="股息" or row.amount<=0:
			continue
		if rows.is_empty():
			closing = row.balance
		if distinct.has(row.dst): return {}
		distinct[row.dst] = true
		total += row.amount
		rows.append({"beneficiary":StringName(row.dst),"amount":int(row.amount)})
	if rows.is_empty() or total>co.paid: return {}
	rows.sort_custom(func(left: Dictionary,right: Dictionary) -> bool:
		if left.beneficiary==&"player": return right.beneficiary!=&"player"
		if right.beneficiary==&"player": return false
		return String(left.beneficiary)<String(right.beneficiary))
	var player_balance := -1
	if rows[0].beneficiary==&"player":
		for row: Dictionary in s.ledger.journal.history("player"):
			if row.ref==ref and row.cycle==cycle and row.src==String(id) and row.dst=="player" \
					and row.reason=="股息" and row.amount==rows[0].amount:
				player_balance = row.balance
				break
	# Journals are bounded. At the trimming boundary do not advertise a whole historic distribution.
	var incomplete: bool = book.size()>=FundsJournal.ACCOUNT_LIMIT and book.back().ref==ref
	return {"ref":ref,"cycle":cycle,"rows":rows,"total":total,"company_after":closing,
		"player_after":player_balance,"partial":incomplete}

func working_capital(s: UniverseState, mode: int) -> int:
	var route := FreightRoutes.opportunity(s, RISKS[mode])
	return maxi(800, int(route.get("cost",0)) + FARE)

func _prospect(s: UniverseState) -> Dictionary:
	var hu: PersonState = s.people.xiaohu
	var ship: ConvoyState = s.economy.fleet.ships.express1
	# 雇主公司被合并后小胡随船转入存续公司；只要雇主仍在营，创业判断不变。
	if not founded.is_empty() or hu.vessel != ship.id or active(s,hu.employer) == null or ship.captain != hu.id or hu.job != "船长" or hu.ambition < 60 or ship.history.size() < 3:
		return {}
	var sample := ship.history.slice(0,5)
	var total := 0
	for row in sample:
		total += int(row.net)
	if total <= sample.size() * (WAGE + 100 - hu.risk):
		return {}
	var route := FreightRoutes.opportunity(s, RISKS[2])
	if route.is_empty():
		return {}
	var budget := PRICE + maxi(800, int(route.cost) + FARE)
	var own := mini(budget, s.ledger.cash(hu.id) - FEE)
	if own <= 0:
		return {}
	return {"own":own, "partner":budget-own, "well":route.origin}

func _close_offer(s: UniverseState, result: String) -> void:
	offer.status = result
	s.people.xiaohu.note(result)
	s.people.xiaohu.next_review = s.clock.cycle + (12 if result == "已拒绝" else 1)
	s.market_changed.emit()

func pending() -> bool:
	return offer.get("status","") in ["待答复","等待靠港"]

func answer(s: UniverseState, actor: String, request: int, accept: bool) -> Dictionary:
	if actor != "player" or offer.get("id",-1) != request or offer.get("status","") != "待答复":
		return _fail("无效或重复回复")
	if s.clock.cycle >= offer.until:
		_close_offer(s,"已过期")
		return _fail("邀约已过期")
	if not accept:
		_close_offer(s,"已拒绝")
		return _ok(s,"xiaohu","已拒绝")
	if s.economy.fleet.ships.express1.phase != ConvoyState.Phase.DOCKED:
		offer.status = "等待靠港"
		return _ok(s,"xiaohu","待靠港复核，暂未扣款")
	return _accept(s)

func _accept(s: UniverseState) -> Dictionary:
	var plan := _prospect(s)
	# 航行中新领取的工资留在个人账户。只要原报价仍可履行，不改变任何一方出资。
	if not s.people.xiaohu.willing or not s.people.xiaohu.known or plan.is_empty() or plan.partner + plan.own > offer.partner + offer.own or s.ledger.cash("xiaohu") < offer.own + FEE or s.credits < offer.partner:
		_close_offer(s,"条件变化")
		return _fail("资金或报价变化，请等待重新邀约")
	plan.own = offer.own
	plan.partner = offer.partner
	offer.status = "已接受"
	var result := _launch(s, plan)
	if result.ok:
		offer.company = result.id
	else:
		_close_offer(s,"条件变化")
	return result

func _launch(s: UniverseState, plan: Dictionary) -> Dictionary:
	var label := "小胡货运"
	var serial := 0
	while not s.equity.directory(label).is_empty():
		serial += 1
		label = "小胡货运 %d" % serial
	var result := _found(s,"xiaohu",label,plan.own,plan.partner)
	if result.ok:
		var purchase := buy_ship(s, "xiaohu", founded, plan.well, quote(s))
		s.people.xiaohu.note("开业：" + label + " · " + purchase.reason)
	return result

func consider(s: UniverseState) -> void:
	var hu: PersonState = s.people.xiaohu
	var ship: ConvoyState = s.economy.fleet.ships.express1
	if founded != "" or ship.phase != ConvoyState.Phase.DOCKED or hu.vessel != ship.id:
		return
	if pending():
		if s.clock.cycle >= offer.until:
			_close_offer(s,"已过期")
		elif offer.status == "等待靠港":
			_accept(s)
		return
	if s.clock.cycle < hu.next_review or _sample == ship.trip:
		return
	_sample = ship.trip
	var plan := _prospect(s)
	if plan.is_empty():
		hu.note("继续受雇：样本不足、风险过高或无盈利货源")
	elif plan.partner == 0:
		_launch(s, plan)
	elif hu.known and hu.willing and hu.health_of_relation + hu.social >= 80:
		_message += 1
		offer = plan.merged({"id":_message,"until":s.clock.cycle+8,"status":"待答复","founder":"xiaohu","recipient":"player"})
		inbox.push_front(offer)
		if inbox.size() > 10:
			inbox.pop_back()
		hu.note("有一份新合伙邀约")
	else:
		hu.note("储蓄尚不足，继续受雇")

func withdraw_public_contract(s: UniverseState, actor: String, id: String, ship_id: StringName, trip: int) -> Dictionary:
	var co := company(s,id)
	var ship := s.economy.fleet.ships.get(ship_id) as ConvoyState
	var r := s.governance.region(CivilianSupply.YARD_WELL)
	var ref := "%s/%d" % [ship_id,trip]
	if actor!="player" or not co or co.manager!=actor or not ship or ship.company!=co.id or ship.trip!=trip:
		return _fail("经理权限或航次已失效")
	if not r or ship.contract!=CivilianSupply.CONTRACT_ID or not s.supply.has_active_manifest(s,ref):
		return _fail("公共订单已失效，不再需要撤回；未记信誉扣分")
	s.supply.release_manifest(ref)
	ship.contract = ""
	s.reputation.public_contract(s,r.holder,ship.company,false,CivilianSupply.CONTRACT_ID+"/withdraw/"+ref)
	return _ok(s,id,"已公开撤回；货物仍按普通航次运送，采购托管未支付")

func _can_expand(co: CompanyState, ships: Array[ConvoyState], cycle: int) -> bool:
	# 禁用也涵盖首艘船；由玩家手动购买或签署创业协议仍不受影响。
	if not co.expansion or ships.size() >= 3 or co.last_expansion == cycle:
		return false
	if ships.is_empty():
		return true
	if co.completed.size() < 3 or co.completed.min() <= 0:
		return false
	for ship in ships:
		if ship.waiting_repair or ship.phase == ConvoyState.Phase.REBUILD:
			return false
	return true

func _occupied_lanes(s: UniverseState) -> Dictionary:
	var occupied := {}
	for ship: ConvoyState in s.economy.fleet.ships.values():
		if ship.quantity > 0 and ship.phase in [ConvoyState.Phase.OUTBOUND, ConvoyState.Phase.JUMPING, ConvoyState.Phase.INBOUND]:
			occupied[FreightRoutes.lane_key(ship.origin, ship.destination)] = true
		elif ship.phase == ConvoyState.Phase.DOCKED and ship.planned_destination != &"":
			occupied[FreightRoutes.lane_key(ship.well, ship.planned_destination)] = true
	return occupied

func review(s: UniverseState, reserved: Variant = null) -> void:
	if pending() and s.clock.cycle >= offer.until:
		_close_offer(s,"已过期")
	var ids := s.equity.companies.keys()
	ids.sort()
	# 先做不依赖全船队扫描的资格预筛：没有任何可扩张/自动派息企业时无需重建 4000 船分组与占用航道。
	var eligible: Array = []
	var need_resize := false
	for id in ids:
		var co := company(s,id)
		if not co:
			continue
		var cash := s.ledger.cash(id)
		var dividend := auto_dividend_enabled(co) and _dividend_due(s,co) and mini(co.realized-co.paid,cash-800) >= 4
		var may_resize := co.manager not in ["","player"] and cash >= PRICE + 800 and co.expansion and co.last_expansion != s.clock.cycle
		if not dividend and not may_resize:
			continue
		eligible.append([id, co, cash, dividend, may_resize])
		if may_resize:
			need_resize = true
	if eligible.is_empty():
		return
	var groups := _group_fleet(s)
	var occupied := _occupied_lanes(s) if need_resize else {}
	var scan := {}
	var cursors := {}
	var changed := false
	var reservations: Variant = reserved
	for entry: Array in eligible:
		var id: Variant = entry[0]
		var co: CompanyState = entry[1]
		var cash: int = entry[2]
		var dividend: bool = entry[3]
		var may_resize: bool = entry[4]
		var fleet: Array[ConvoyState] = []
		if groups.has(String(id)):
			fleet = groups[String(id)]
		var resize: bool = may_resize and _can_expand(co,fleet,s.clock.cycle)
		if not resize and not dividend:
			continue
		# 审议期间市场不变; 仅为有资格行动的方针求值，每档每次至多一次。
		if not scan.has(co.policy):
			if reservations == null:
				reservations = FreightRoutes.material_reservations(s)
			scan[co.policy] = FreightRoutes.lanes(s, RISKS[co.policy], reservations)
		var candidates: Array[Dictionary] = scan[co.policy]
		var working := maxi(800, int(candidates[0].cost) + FARE) if not candidates.is_empty() else 800
		var held_cash := _reserve(co.policy, working, fleet)
		if resize:
			var index: int = cursors.get(co.policy, 0)
			var reserved_index := -1
			while index < candidates.size():
				var candidate := candidates[index]
				if not occupied.has(FreightRoutes.lane_key(candidate.origin,candidate.dest)):
					if candidate.origin != CivilianSupply.YARD_WELL:
						break
					if candidate.from_station==CivilianSupply.YARD and s.supply.hull_ready():
						if s.supply.can_claim_hull(co.id):
							break
						if reserved_index<0: reserved_index = index
				index += 1
			# 某公司的委托不能把别家尚可用的同方针航线一起跳过。
			cursors[co.policy] = index if reserved_index<0 else reserved_index
			if index < candidates.size():
				var route := candidates[index]
				var new_capital := maxi(working, int(route.cost) + FARE)
				if cash >= PRICE + new_capital + (0 if fleet.is_empty() else held_cash):
					var purchase := _purchase_ship(s,co,route.origin,fleet.size(),route.from_station)
					if purchase.ok:
						var vessel: ConvoyState = s.economy.fleet.ships[purchase.id]
						vessel.planned_destination = route.dest
						vessel.planned_station = route.to_station
						fleet.append(vessel)
						groups[String(id)] = fleet
						occupied[FreightRoutes.lane_key(route.origin, route.dest)] = true
						co.last_expansion = s.clock.cycle
						held_cash = maxi(_reserve(co.policy, working, fleet), new_capital + (held_cash if fleet.size() > 1 else 0))
						changed = true
		if dividend:
			var amount := floori(_dividend_room(s, co, held_cash) * 0.3)
			if amount > 0 and _pay_dividend(s,co,amount,true).ok:
				changed = true
	if changed:
		s.market_changed.emit()

## 桌面计数、消息中心和企业列表共用这一上限，避免「7 项提醒」旁边只画出 6 条。
const ALERT_SCAN_LIMIT := 2147483647

## 摘要只包含玩家有管理/任免权的企业。同一艘船只给出一条当前异常。
## 不传 limit 时只取前 6 条，供短预览使用。
func alerts(s: UniverseState, limit: int = 6) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if limit <= 0:
		return result
	var access := OrganizationAccess.new(s)
	var allowed: Array = []
	for id in s.equity.companies:
		if authorized(s, id, access):
			allowed.append(id)
	if allowed.is_empty():
		return result
	var groups := _group_fleet(s)
	for id in allowed:
		var co := company(s, id)
		for vessel: ConvoyState in groups.get(String(id), []):
			if not vessel.waiting_repair and vessel.status not in ["缺周转金", "结算失败", "经理缺位"]:
				continue
			var person := String(vessel.captain if not vessel.captain.is_empty() else co.manager)
			var last := int(vessel.history.front().trip) if not vessel.history.is_empty() else -1
			result.append({"company":id, "ship":vessel.id, "trip":last, "person":person, "status":vessel.status})
			if result.size() >= limit:
				return result
	return result
