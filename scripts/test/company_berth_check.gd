extends "res://scripts/test/governance_test_kit.gd"

const COMPANY := "靠泊验证公司"
const SITE := &"silver_ring"


func _run() -> void:
	await _ui_order_berth()
	_same_well_transfer()
	done("company_berth")


func _setup() -> Dictionary:
	var s := UniverseState.create_new()
	var firm := charter_company(s, COMPANY)
	var ship := s.enterprise.assets(s, firm).front() as ConvoyState
	# Isolated placement fixture: the transfer rule below only sees a docked ship in mirror_sea.
	ship.well = &"mirror_sea"
	ship.station = &"mirror_center"
	ship.ready_cycle = s.clock.cycle
	s.current_well_id = &"mirror_sea"
	s.docked_station_id = &"mirror_center"
	return {"s":s,"firm":firm,"ship":ship}


func _ui_order_berth() -> void:
	var data := _setup()
	var s: UniverseState = data.s
	var firm: StringName = data.firm
	var ship: ConvoyState = data.ship
	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s)
	root.add_child(shell)
	await process_frame
	var request := TabletOpenRequest.new(&"enterprise", &"link", String(firm))
	request.page = &"assets"
	shell._navigate(request)
	await process_frame
	var page := shell.get_active_app_node() as EnterprisePanel
	var button := page.find_child("OrderBerth_silver_ring", true, false) as Button if page else null
	check(button != null and button.is_visible_in_tree() and not button.disabled,
		"企业资产页为同井其他可接入站点提供明确转泊入口")
	if button:
		var cash := s.ledger.cash(firm)
		button.pressed.emit()
		await process_frame
		check(ship.phase == ConvoyState.Phase.OUTBOUND and ship.destination == &"mirror_sea"
			and ship.destination_station == SITE and ship.quantity == 0 and ship.cost == 0
			and s.ledger.cash(firm) == cash - EnterpriseService.FARE,
			"实际转泊按钮只收一次航费，不采购或销售货物")
	shell.restore_time()
	shell.queue_free()
	await process_frame


func _same_well_transfer() -> void:
	var data := _setup()
	var s: UniverseState = data.s
	var firm: StringName = data.firm
	var ship: ConvoyState = data.ship
	check(not s.enterprise.order_berth(s, &"player", firm, ship.id, &"qiming_station").ok,
		"拒绝跨井站点的同井转泊请求")
	check(not s.enterprise.order_berth(s, &"player", firm, ship.id, ship.station).ok,
		"拒绝已停靠站点的重复转泊")
	var before := s.ledger.cash(firm)
	var stock := s.market_for(SITE).stock_of(&"fusion_cell")
	var ordered := s.enterprise.order_berth(s, &"player", firm, ship.id, SITE)
	check(ordered.ok and ship.phase == ConvoyState.Phase.OUTBOUND
		and ship.destination == &"mirror_sea" and ship.destination_station == SITE
		and ship.origin == &"mirror_sea" and ship.origin_station == &"mirror_center"
		and s.ledger.cash(firm) == before - EnterpriseService.FARE,
		"同井转泊绑定真实起终站并只扣一次航费")
	var snapshot := RpgSaveStore.snapshot(s)
	var decoded := RpgSaveStore.from_snapshot(bytes_to_var(var_to_bytes(snapshot.data)))
	check(decoded.ok and decoded.state.economy.fleet.ships[ship.id].destination == &"mirror_sea",
		"在途同井转泊存档可通过校验并读回")
	advance(s, 1)
	check(ship.phase == ConvoyState.Phase.JUMPING, "同井转泊离泊后进入短程航行")
	advance(s, 1)
	check(ship.phase == ConvoyState.Phase.INBOUND, "同井转泊进入进港阶段")
	s.advance_time(6.0)
	check(ship.phase == ConvoyState.Phase.DOCKED and ship.station == SITE and ship.well == &"mirror_sea"
		and ship.history[0].from_station == &"mirror_center"
		and ship.history[0].to_station == SITE and ship.history[0].qty == 0
		and ship.history[0].net == -EnterpriseService.FARE
		and s.ledger.cash(firm) == before - EnterpriseService.FARE
		and s.market_for(SITE).stock_of(&"fusion_cell") == stock
		and same_accounts(s),
		"转泊完成实际靠泊银环，只结算航费且不产生市场买卖或额外扣款")
