extends "res://scripts/test/governance_test_kit.gd"

func _run() -> void:
	for seed in [47,9,131]:
		for case_id in ["zero","natural","maximum","service","rotation"]:
			_simulate(seed,case_id)
		await process_frame
	done("governance_long")

func _simulate(seed: int, case_id: String) -> void:
	var s := UniverseState.create_new(seed,case_id!="zero")
	var r := s.governance.region(GovernanceService.RIM)
	var shortage := 0
	var modeled_share := 0
	var earliest_share := 0
	var assigned_share := 0
	var firm: StringName
	if case_id=="maximum":
		for each: RegionalState in s.governance.regions.values(): each.tax_bps=800
	elif case_id=="service":
		r.service=2
	elif case_id=="rotation":
		firm=charter_company(s,"长测轮任")
	for i in 1000:
		advance(s,1)
		shortage += s.economy.shortages.size()
		var collected: int = r.periods.back().share
		if i < 30: earliest_share += collected
		if i < 120: modeled_share += collected
		if case_id=="rotation" and i >= 30 and i < 150: assigned_share += collected
		check(same_accounts(s), "账本守恒")
		for each: RegionalState in s.governance.regions.values():
			var row: Dictionary = each.periods.back()
			check(row.opening+row.retained-row.cost-row.procurement_reserved+row.procurement_refund-row.peer_paid+row.peer_received-row.facility_paid+row.facility_received-row.aid_paid+row.aid_refunded-row.handover_paid+row.handover_received-row.rack_refit_reserved+row.rack_refit_refunded==row.closing and row.tax==row.retained+row.share,
				"财政、税款拆分守恒")
		if case_id=="rotation" and s.clock.cycle==20:
			var quote := s.governance.charter_quote(s,r.well,firm)
			check(quote.ok and s.governance.reserve_charter(s,quote).ok,"长测有效预约")
		if case_id=="rotation" and s.clock.cycle==30:
			check(r.holder==firm,"长测已接任")
		if case_id=="rotation" and s.clock.cycle==150:
			check(r.holder==GovernanceService.FALLBACK,"长测期满归还")
	var stops := {}
	var totals := {}
	for co: CompanyState in s.equity.companies.values():
		if co.stats.deliveries: totals[co.id]=[co.stats.deliveries,co.realized]
	for ship: ConvoyState in s.economy.fleet.ships.values():
		stops[ship.status]=int(stops.get(ship.status,0))+1
	var share := 0
	for history: Array in s.ledger.history.values():
		for receipt in history:
			if receipt.reason=="商品税 · 企业分成": share+=int(receipt.amount)
	print("RESULT ",seed,"/",case_id, " arrivals/profit=",totals," shortage_period_items=",shortage,
		" rim=",s.ledger.cash(r.treasury)," share_first30=",earliest_share," share_first120=",modeled_share," share_during_assignment=",assigned_share," share_recent=",share," holder=",r.holder," founder=",s.enterprise.founded," stops=",stops)
