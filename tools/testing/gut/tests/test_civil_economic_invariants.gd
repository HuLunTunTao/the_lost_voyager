extends GutTest

const Rule := preload("res://scripts/test/civil_economic_invariants.gd")

func _ledger() -> AccountLedger:
	var ledger := AccountLedger.new()
	for id in ["buyer", "operator", "treasury"]:
		ledger.open(id)
	ledger.external("buyer", 5000, "opening")
	return ledger

func test_cash_window_reconciles_split_settlement_external_flow_and_pruned_history() -> void:
	var ledger := _ledger()
	var before := Rule.cash_point(ledger)
	# 分账的两条腿有相同 ref；同一个付款人不能因为按 ref 去重而少记税款。
	var ok := true
	for cycle in 130:
		ledger.cycle = cycle
		var ref := "sale/%d" % cycle
		ok = ledger.batch([["buyer", "operator", 7, "net", ref], ["buyer", "treasury", 2, "tax", ref]]) and ok
	ok = ledger.external("operator", -3, "outside-cost") and ok
	assert_true(ok)
	assert_eq(ledger.history.buyer.size(), 100)
	assert_eq(ledger.journal.history("buyer").size(), FundsJournal.ACCOUNT_LIMIT)
	assert_eq(ledger.cash("buyer"), 5000-130*9)
	assert_eq(ledger.cash("operator"), 130*7-3)
	assert_eq(ledger.cash("treasury"), 130*2)
	assert_eq(Rule.cash_window(before, Rule.cash_point(ledger)), PackedStringArray())

func test_rejected_batch_is_atomic_and_balanced_replay_is_still_forbidden() -> void:
	var ledger := _ledger()
	var before := Rule.cash_point(ledger)
	var valid := ["buyer", "operator", 7, "net", "order/only"]
	assert_false(ledger.batch([valid, ["buyer", "treasury", 99999, "tax", "order/only"]], "new_escrow"))
	assert_false(ledger.balances.has("new_escrow"))
	assert_eq(Rule.no_payment(before, Rule.cash_point(ledger)), PackedStringArray())
	assert_true(ledger.batch([valid]))
	var settled := Rule.cash_point(ledger)
	# 账本不是业务幂等器：收支仍然平衡的第二次付款也必须被“不可再次结算”检查捉住。
	assert_true(ledger.batch([valid]))
	var replay := Rule.cash_point(ledger)
	assert_eq(Rule.cash_window(settled, replay), PackedStringArray())
	assert_false(Rule.no_payment(settled, replay).is_empty())
	# 将余额错误地打给另一账户，总量和总来源仍对，逐账户分录必须指出两方错误。
	var corrupted := replay.duplicate(true)
	corrupted.balances.operator -= 1
	corrupted.balances.treasury += 1
	var diagnostics := ";".join(Rule.cash_window(settled, corrupted))
	assert_string_contains(diagnostics, "cash.journal/operator")
	assert_string_contains(diagnostics, "cash.journal/treasury")

func _stock(market: StationMarketState, order: IndustryOrder) -> Dictionary:
	# 这里的是状态机验收凭证，不把凭证误报成实际买方已收货；实际生产入库另做集成验证。
	return {"plant": {"ore": market.stock_of(&"ore"), "power": market.stock_of(&"power")},
		"accepted": {"plates": order.batches * order.quantity}}

func test_recipe_consumption_and_single_handover_have_exact_per_good_deltas() -> void:
	var market := StationMarketState.new()
	market.configure_entry(&"ore", 10, 9, 9)
	market.configure_entry(&"power", 8, 3, 3)
	var order := IndustryOrder.new(&"works", {&"ore": 3, &"power": 1}, &"plates", 2, 2)
	var opening := _stock(market, order)
	assert_false(order.advance(market, 5, false))
	assert_eq(Rule.material_window(opening, _stock(market, order), {}), PackedStringArray())
	assert_false(order.advance(market, 5, true))
	var charged := _stock(market, order)
	assert_eq(Rule.material_window(opening, charged, {"ore": -3, "power": -1}), PackedStringArray())
	assert_false(order.advance(market, 5, true))
	assert_false(order.advance(market, 7, true))
	assert_false(order.advance(market, 8, false))
	assert_eq(Rule.material_window(charged, _stock(market, order), {}), PackedStringArray())
	assert_true(order.advance(market, 8, true))
	var closed := _stock(market, order)
	assert_eq(Rule.material_window(charged, closed, {"plates": 2}), PackedStringArray())
	assert_false(order.advance(market, 8, true))
	assert_false(order.advance(market, 80, true))
	assert_eq(Rule.material_window(closed, _stock(market, order), {}), PackedStringArray())
	var minted := closed.duplicate(true)
	minted.accepted.plates += 1
	assert_string_contains(";".join(Rule.material_window(closed, minted, {})), "material.delta/plates")

func test_title_identity_is_per_asset_not_per_owner() -> void:
	var first := FacilityTitle.new()
	var second := FacilityTitle.new()
	first.station = &"forge"
	second.station = &"silver"
	first.owner = &"civil_firm"
	second.owner = first.owner
	var titles := {&"forge": first, &"silver": second}
	assert_eq(Rule.titles(titles, [&"forge", &"silver"]), PackedStringArray())
	# 同一企业有两座厂合法，同一资产被两个登记键冒领不合法。
	titles[&"silver"] = first
	assert_string_contains(";".join(Rule.titles(titles, [&"forge", &"silver"])), "title.identity")
	titles.erase(&"silver")
	assert_string_contains(";".join(Rule.titles(titles, [&"forge", &"silver"])), "title.missing/silver")

func _green_custody(model: CivilProvisioningModel, market: StationMarketState) -> Dictionary:
	return {"finite_depot": {"culture_base": model.stored[&"green_ear"]},
		"green_ear": {"culture_base": market.stock_of(&"culture_base"), "fusion_cell": market.stock_of(&"fusion_cell"),
			"synth_milk_tea": market.stock_of(&"synth_milk_tea")}}

func test_real_provisioning_reconciles_depot_market_inputs_output_and_duplicate_tick() -> void:
	var model := CivilProvisioningModel.new()
	var market := StationMarketState.new()
	market.station_id = &"green_ear"
	market.configure_entry(&"culture_base", 1, 0, 10)
	market.configure_entry(&"fusion_cell", 1, 1, 10)
	market.configure_entry(&"synth_milk_tea", 1, 0, 10)
	var markets := {&"green_ear": market}
	var opening := _green_custody(model, market)
	# 真实生产入口：只给仓位 3。仓储向市场搬运本身净变化为零；领料消耗 2 原浆及 1 电池。
	model.step(1, markets, {&"green_ear": 3})
	var charged := _green_custody(model, market)
	assert_eq(int(charged.finite_depot.culture_base), int(opening.finite_depot.culture_base)-3)
	assert_eq(market.stock_of(&"culture_base"), 1)
	assert_eq(Rule.material_window(opening, charged, {"culture_base": -2, "fusion_cell": -1}), PackedStringArray())
	model.step(2, markets, {&"green_ear": 0})
	assert_eq(_green_custody(model, market), charged)
	model.step(3, markets, {&"green_ear": 0})
	var delivered := _green_custody(model, market)
	assert_eq(market.stock_of(&"synth_milk_tea"), 4)
	assert_eq(Rule.material_window(charged, delivered, {"synth_milk_tea": 4}), PackedStringArray())
	# 重放/倒序不应再次发料、扣储量或交付，且市场中的实物不能同时被算作买方实收。
	model.step(3, markets)
	model.step(2, markets)
	assert_eq(_green_custody(model, market), delivered)
	assert_eq(model.orders[&"green_drink"].batches, 1)
