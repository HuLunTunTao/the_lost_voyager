extends "res://scripts/test/governance_test_kit.gd"

const COMPANY := "银环出厂验证"
const SITE := &"silver_ring"
const SAVE_FIRST := "user://silver_ring_first_order.sav"
const SAVE_SECOND := "user://silver_ring_second_order.sav"
const EXPECTED := "user://silver_ring_first_expected.bin"


func _run() -> void:
	var mode := OS.get_environment("VOYAGER_SILVER_ORDER_STAGE")
	if mode == "resume":
		await _resume()
	elif mode == "write" or mode.is_empty():
		await _write()
	else:
		check(false, "VOYAGER_SILVER_ORDER_STAGE 只接受 write 或 resume")
	done("silver_ring_orders/" + (mode if not mode.is_empty() else "run"))


func _dock(s: UniverseState, site: StringName) -> void:
	s.current_well_id = s.station_well(site)
	s.docked_station_id = site


func _round(s: UniverseState, from: StringName, item: StringName, qty: int, to: StringName) -> void:
	_dock(s, from)
	# 同一路线的价差会反转，按本轮实际进价和目的地税后收入选择是否出货。
	var buy := s.preview_buy(from, item, qty)
	var sale := s.market_for(to).preview_trade(item, qty, false)
	if buy.quantity != qty or s.governance.quote_sale(s, s.station_well(to), sale.total).net <= buy.total:
		return
	var before := s.credits
	if not s.buy_commodity(from, item, qty).ok:
		check(false, "按当轮报价购买 %s" % item)
		return
	_dock(s, to)
	check(s.sell_commodity(to, item, qty).ok and s.credits > before, "按当轮报价售出 %s 并获利" % item)


func _clean_ready() -> Dictionary:
	var s := UniverseState.create_new()
	check(s.credits == UniverseState.INITIAL_CREDITS, "从当代干净新局开始")
	check(s.accept_quest(&"quest_startup_cells"), "接取真实启动委托")
	_dock(s, &"red_iron_station")
	check(s.buy_commodity(&"red_iron_station", &"fusion_cell", 4).get("ok", false), "用初始资金购买四组电池")
	_dock(s, &"qiming_station")
	check(s.turn_in_quest(&"quest_startup_cells").get("ok", false), "交付真实货物取得启动奖励")
	var formed := s.enterprise.register(s, "player", COMPANY, 0, s.enterprise.quote(s))
	check(formed.get("ok", false), "按正常流程登记具名公司")
	var id := StringName(formed.get("id", ""))
	for round in 7:
		_round(s, &"qiming_station", &"compute_chip", 4, &"forge_station")
		advance(s, 4)
		_round(s, &"red_iron_station", &"red_iron_ore", 4, &"qiming_station")
		advance(s, 4)
		_round(s, &"red_iron_station", &"fusion_cell", 2, &"forge_station")
		advance(s, 4)
	check(s.credits >= 4500, "仅靠真实交易积累企业出资")
	check(s.enterprise.policy(s, "player", String(id), 2, false).get("ok", false), "设置合法经营方针")
	check(s.enterprise.top_up(s, "player", String(id), 4200, s.enterprise.quote(s)).get("ok", false), "从个人真实余额补资")
	s.current_well_id = &"mirror_sea"
	s.docked_station_id = &"mirror_center"
	var bought := s.enterprise.buy_ship(s, "player", String(id), "mirror_sea", s.enterprise.quote(s))
	check(bought.get("ok", false), "登记企业购买标准货船")
	var ship := s.economy.fleet.ships.get(StringName(bought.get("id", ""))) as ConvoyState
	if not ship:
		return {}
	check(s.civic_affairs.schedule(s, "player", id, ship.id, true, 500).get("ok", false), "登记持续值守班表")
	var order := s.enterprise.order_berth(s, "player", id, ship.id, SITE)
	check(order.get("ok", false), "按同井转泊规则派往银环")
	s.advance_time(12.0)
	s.advance_time(12.0)
	s.advance_time(12.0)
	s.advance_time(6.0)
	var co := s.enterprise.company(s, id)
	var cash := s.ledger.cash(id)
	var reserve := s.enterprise.reserve(s, co)
	check(ship.phase == ConvoyState.Phase.DOCKED and ship.station == SITE and ship.well == &"mirror_sea"
		and cash - reserve >= 500 and s.civic_affairs.plans.has(ship.id),
		"第一道门通过：货船实际靠泊银环，保留值守资格与可用预算")
	return {"s":s,"firm":id,"ship":ship}


func _load_inputs(s: UniverseState) -> void:
	_dock(s, &"shepherd")
	var feed := s.buy_commodity(&"shepherd", CivilianRefinery.FEED, 2)
	_dock(s, &"red_iron_station")
	var ore := s.buy_commodity(&"red_iron_station", CivilianRefinery.ORE, 1)
	_dock(s, SITE)
	check(feed.get("ok", false) and ore.get("ok", false)
		and s.cargo_qty(CivilianRefinery.FEED) == 2 and s.cargo_qty(CivilianRefinery.ORE) == 1
		and s.docked_station_id == SITE and s.current_well_id == &"mirror_sea",
		"通过正常交易购入实际到货的 2 组牧神原料和 1 组矿石并停靠银环交付")


func _rows(s: UniverseState, account: String, ref: String) -> Array:
	return s.ledger.journal.history(account).filter(func(row: Dictionary) -> bool: return row.ref == ref)


func _buy_via_ui(s: UniverseState, firm: StringName, ship: ConvoyState) -> Dictionary:
	var quote := s.refinery.factory_quote(s, firm, ship.id)
	check(quote.ok, "银环出厂报价在支付前可核对：" + String(quote.get("reason", "")))
	if not quote.ok:
		return {}
	check(quote.covers_next and int(quote.next_required) == int(quote.next_inputs) + int(quote.turnover)
		and int(quote.margin) == int(quote.net) - int(quote.next_required)
		and int(quote.next_inputs) == int(quote.next_feed_unit)*2 + int(quote.next_ore_unit),
		"按公开现价另算：本批实收覆盖下一批 2+1 原料与一次周转费用")
	var seller := StringName(quote.seller)
	var region := s.governance.region(&"mirror_sea")
	var market := s.market_for(SITE)
	var before := {"company":s.ledger.cash(firm),"seller":s.ledger.cash(seller),
		"treasury":s.ledger.cash(region.treasury),"seq":s.ledger.sequence,
		"private":int(region.activity.get("private_gross",0)),"tax":int(region.activity.tax),
		"batches":s.refinery.batch.batches,"feed":market.stock_of(CivilianRefinery.FEED),
		"ore":market.stock_of(CivilianRefinery.ORE),"fuel":market.stock_of(CivilianRefinery.FUEL),
		"feed_cargo":s.cargo_qty(CivilianRefinery.FEED),"ore_cargo":s.cargo_qty(CivilianRefinery.ORE)}
	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s)
	root.add_child(shell)
	await process_frame
	var request := TabletOpenRequest.new(&"enterprise", &"link", String(firm))
	request.page = &"assets"
	shell._navigate(request)
	await process_frame
	var page := shell.get_active_app_node() as EnterprisePanel
	var desk := page.find_child("CivicDutyDesk", true, false) as CivicDutyDesk if page else null
	var button := desk.get_node("%Factory") as Button if desk else null
	check(button != null and button.visible and not button.disabled, "真实企业值班表提供银环出厂批次预览入口")
	if not button or button.disabled:
		shell.restore_time()
		shell.queue_free()
		await process_frame
		return {}
	button.pressed.emit()
	await process_frame
	check(s.ledger.sequence == before.seq and s.ledger.cash(firm) == before.company
		and String(button.text).begins_with("确认支付") and String(desk.get_node("%Feedback").text).contains("尚未付款")
		and String(desk.get_node("%FactoryNote").text).contains("实收可覆盖"),
		"首次点击只展示出厂价格、税、实收、下批投入覆盖和受控库存，不扣款或出货")
	button.pressed.emit()
	await process_frame
	var plan := s.civic_affairs.plans.get(ship.id) as CivicDutyPlan
	var trace := s.supply.trace.front() as Dictionary
	check(plan.held == 3 and plan.home == SITE and plan.price_paid == ceili(float(int(quote.gross))/3.0)
		and s.ledger.sequence > before.seq,
		"确认后实际付款并交付三组受控电池")
	shell.restore_time()
	shell.queue_free()
	await process_frame
	return {"quote":quote,"seller":seller,"region":region,"before":before,"ref":String(trace.get("ref",""))}


func _verify_order(s: UniverseState, firm: StringName, info: Dictionary) -> bool:
	var quote: Dictionary = info.quote
	var seller: StringName = info.seller
	var region: RegionalState = info.region
	var before: Dictionary = info.before
	var ref: String = info.ref
	var market := s.market_for(SITE)
	var trace_prod: Array = s.supply.trace.filter(func(row: Dictionary) -> bool:
		return row.action == &"production" and row.ref == ref)
	var trace_used: Array = s.supply.trace.filter(func(row: Dictionary) -> bool:
		return row.action == &"materials" and row.ref == ref)
	var ok: bool = ref.begins_with("refinery/private/") \
		and s.cargo_qty(CivilianRefinery.FEED) == int(before.feed_cargo) - 2 \
		and s.cargo_qty(CivilianRefinery.ORE) == int(before.ore_cargo) - 1 \
		and market.stock_of(CivilianRefinery.FEED) == int(before.feed) \
		and market.stock_of(CivilianRefinery.ORE) == int(before.ore) \
		and market.stock_of(CivilianRefinery.FUEL) == int(before.fuel) \
		and s.refinery.batch.batches == int(before.batches) \
		and s.ledger.cash(firm) == int(before.company) - int(quote.gross) \
		and s.ledger.cash(seller) == int(before.seller) + int(quote.net) \
		and s.ledger.cash(region.treasury) == int(before.treasury) + int(quote.tax) \
		and int(region.activity.get("private_gross", 0)) == int(before.private) + int(quote.gross) \
		and int(region.activity.tax) == int(before.tax) + int(quote.tax) \
		and _rows(s, String(firm), ref).size() == 2 \
		and _rows(s, String(seller), ref).size() == 1 \
		and int(_rows(s, String(seller), ref)[0].amount) == int(quote.net) \
		and _rows(s, region.treasury, ref).size() == 1 \
		and int(_rows(s, region.treasury, ref)[0].amount) == int(quote.tax) \
		and trace_prod.size() == 1 and int(trace_prod[0].quantity) == 3 \
		and trace_prod[0].actor == firm and trace_prod[0].origin == seller \
		and trace_used.size() == 1 and trace_used[0].inputs == {CivilianRefinery.FEED:2,CivilianRefinery.ORE:1} \
		and same_accounts(s)
	check(ok, "出厂批次 %s：实扣 2+1 原料、产 3 电池入受控库存，买方扣款、生产方只收一次、税款对账且未进公共库存" % ref)
	return ok


func _consume_three(s: UniverseState, plan: CivicDutyPlan, ship: ConvoyState, target_rounds: int) -> bool:
	var start_purchase := s.ledger.journal.history(String(plan.company)).filter(func(row: Dictionary) -> bool:
		return String(row.ref).begins_with("civil-duty/")).size()
	for step in 700:
		advance(s, 1)
		if plan.rounds >= target_rounds and plan.held == 0 and plan.job == 0 \
				and ship.phase == ConvoyState.Phase.DOCKED and ship.station == SITE:
			break
	var later_purchase := s.ledger.journal.history(String(plan.company)).filter(func(row: Dictionary) -> bool:
		return String(row.ref).begins_with("civil-duty/")).size()
	check(plan.rounds == target_rounds and plan.held == 0 and plan.job == 0
		and ship.phase == ConvoyState.Phase.DOCKED and ship.station == SITE
		and later_purchase == start_purchase,
		"三组受控电池由三次真实值守航次逐组实耗，不重复采购")
	return plan.rounds == target_rounds and plan.held == 0


func _write() -> void:
	var data := _clean_ready()
	if data.is_empty():
		return
	var s: UniverseState = data.s
	var firm: StringName = data.firm
	var ship: ConvoyState = data.ship
	check(not s.refinery.factory_quote(s, firm, ship.id).ok,
		"未携实际到料或未停靠银环时，不能借公共旧库存凭空生成出厂批次")
	_load_inputs(s)
	var info := await _buy_via_ui(s, firm, ship)
	if info.is_empty() or not _verify_order(s, firm, info):
		return
	print("P2 EVIDENCE order=1 ref=", info.ref, " buyer=player_managed_company demand=player_confirmed_not_autonomous ",
		"gross=", info.quote.gross, " tax=", info.quote.tax, " net=", info.quote.net,
		" next_inputs=", info.quote.next_inputs, " turnover=", info.quote.turnover,
		" next_required=", info.quote.next_required, " margin=", info.quote.margin,
		" covers_next=", info.quote.covers_next)
	var expected := {"ref":info.ref,"gross":int(info.quote.gross),"tax":int(info.quote.tax),
		"net":int(info.quote.net),"company":s.ledger.cash(firm),"seller":s.ledger.cash(info.seller),
		"treasury":s.ledger.cash(info.region.treasury),"seq":s.ledger.sequence}
	var file := FileAccess.open(EXPECTED, FileAccess.WRITE)
	if file:
		file.store_var(expected)
		file.close()
	check(RpgSaveStore.write(s, SAVE_FIRST).ok, "第一笔出厂结算后保存当代独立存档")


func _resume() -> void:
	var loaded := RpgSaveStore.read(SAVE_FIRST)
	check(loaded.ok, "新进程独立读回第一笔出厂结算后的存档")
	if not loaded.ok:
		return
	var s: UniverseState = loaded.state
	var firm := &"isa_000001"
	var ship := s.enterprise.assets(s, firm).front() as ConvoyState
	var plan := s.civic_affairs.plans.get(ship.id) as CivicDutyPlan if ship else null
	var file := FileAccess.open(EXPECTED, FileAccess.READ)
	var expected: Variant = file.get_var(false) if file else null
	if file:
		file.close()
	check(expected is Dictionary and plan != null and ship != null and plan.held == 3
		and plan.home == SITE and ship.station == SITE and ship.well == &"mirror_sea"
		and s.ledger.cash(firm) == int(expected.company) and s.ledger.sequence == int(expected.seq),
		"独立进程保留第一笔批次编号、三组受控库存和全部账户余额")
	if not expected is Dictionary or not plan or not ship:
		return
	var ref1 := String(expected.ref)
	check(_rows(s, String(firm), ref1).size() == 2 and _rows(s, String(info_seller(s, firm)), ref1).size() == 1,
		"重启后第一笔交易各账户流水仍各只有一笔")
	var seq := s.ledger.sequence
	check(not s.refinery.buy_factory_batch(s, &"player", firm, ship.id).ok
		and s.ledger.sequence == seq and plan.held == 3,
		"第一笔库存未实耗前不能重复付款或重复出货")
	if not _consume_three(s, plan, ship, 3):
		return
	# 第二笔必须使用同一存档、同一公司和同一值守船；重新到料后才生成新批次号。
	check(not s.refinery.factory_quote(s, firm, ship.id).ok,
		"第一笔后仅剩公共旧库存、无本人新到料时不能生成第二笔")
	_load_inputs(s)
	var info2 := await _buy_via_ui(s, firm, ship)
	if info2.is_empty():
		return
	check(String(info2.ref) != ref1, "第二笔出厂结算生成独立批次编号")
	if not _verify_order(s, firm, info2):
		return
	print("P2 EVIDENCE order=2 ref=", info2.ref, " buyer=player_managed_company demand=player_confirmed_not_autonomous ",
		"gross=", info2.quote.gross, " tax=", info2.quote.tax, " net=", info2.quote.net,
		" next_inputs=", info2.quote.next_inputs, " turnover=", info2.quote.turnover,
		" next_required=", info2.quote.next_required, " margin=", info2.quote.margin,
		" covers_next=", info2.quote.covers_next)
	var private_trace := s.supply.trace.filter(func(row: Dictionary) -> bool:
		return row.action == &"production" and String(row.ref).begins_with("refinery/private/"))
	check(_rows(s, String(firm), ref1).size() == 2
		and _rows(s, String(firm), String(info2.ref)).size() == 2
		and String(info2.ref) != ref1 and private_trace.size() >= 1
		and private_trace.any(func(row: Dictionary) -> bool: return String(row.ref) == String(info2.ref)),
		"两笔结算各有编号和独立流水，第一笔不因第二笔重复或改写")
	check(RpgSaveStore.write(s, SAVE_SECOND).ok, "第二笔出厂结算后写盘")
	var reopened := RpgSaveStore.read(SAVE_SECOND)
	check(reopened.ok and reopened.state.civic_affairs.plans[ship.id].held == 3
		and _rows(reopened.state, String(firm), ref1).size() == 2
		and _rows(reopened.state, String(firm), String(info2.ref)).size() == 2,
		"重开第二笔存档仍只有两笔付款与两批受控库存")
	if not reopened.ok:
		return
	s = reopened.state
	ship = s.enterprise.assets(s, firm).front() as ConvoyState
	plan = s.civic_affairs.plans[ship.id] as CivicDutyPlan
	_consume_three(s, plan, ship, 6)


func info_seller(s: UniverseState, _firm: StringName) -> StringName:
	return s.get_station_operator(SITE)
