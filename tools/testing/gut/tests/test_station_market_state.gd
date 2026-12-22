extends GutTest

const ORE := &"red_iron_ore"


func test_bulk_quote_caps_at_stock_and_prices_each_unit_without_mutation() -> void:
	var market := StationMarketState.new()
	market.configure_entry(ORE, 100, 2, 2)
	var quote := market.preview_trade(ORE, 5, true)
	assert_eq(quote.quantity, 2)
	assert_eq(quote.stock_before, 2)
	assert_eq(quote.stock_after, 0)
	assert_eq(quote.total, 220)
	assert_eq(quote.rows, [
		{"quantity": 1, "unit_price": 100, "subtotal": 100},
		{"quantity": 1, "unit_price": 120, "subtotal": 120},
	])
	assert_eq(quote.next_buy_price, 150)
	assert_eq(quote.next_sell_price, 110)
	assert_eq(market.stock_of(ORE), 2, "报价不扣库存")
	assert_eq(market.execute_buy(ORE, 5), quote.total, "执行与报价走同一路径")
	assert_eq(market.stock_of(ORE), 0)


func test_extreme_scarcity_and_oversupply_are_bounded() -> void:
	var market := StationMarketState.new()
	market.configure_entry(ORE, 100, 0, 40)
	assert_eq(market.buy_price_at_stock(ORE, -50), 190)
	assert_eq(market.buy_price_at_stock(ORE, 0), 190)
	assert_eq(market.buy_price_at_stock(ORE, 10000), 45)
	assert_eq(market.stock_of(ORE), 0)


func test_invalid_or_absent_trade_has_no_effect() -> void:
	var market := StationMarketState.new()
	market.configure_entry(ORE, 100, 3, 2)
	assert_eq(market.preview_trade(ORE, 0, true).quantity, 0)
	assert_eq(market.execute_sell(ORE, -2), 0)
	assert_eq(market.preview_trade(&"missing", 5, true).total, 0)
	assert_eq(market.execute_sell(&"missing", 5), 0)
	assert_eq(market.stock_of(ORE), 3)
	assert_false(market.has_commodity(&"missing"))


func test_paired_buy_sell_respects_spread_and_restores_quantity() -> void:
	var market := StationMarketState.new()
	market.configure_entry(ORE, 100, 2, 2)
	assert_eq(market.execute_buy(ORE, 1), 100)
	assert_eq(market.execute_sell(ORE, 1), 92)
	assert_eq(market.stock_of(ORE), 2)


func test_release_from_reserve_caps_at_room_limit_and_remaining() -> void:
	var market := StationMarketState.new()
	assert_eq(market.release_from_reserve(&"missing", 5, 5), 0, "未挂牌不出库")
	assert_eq(market.stock_of(&"missing"), 0)
	market.configure_entry(ORE, 100, 10, 10)
	assert_eq(market.release_from_reserve(ORE, 0, 5), 0, "储备为 0 不出库")
	assert_eq(market.stock_of(ORE), 10)
	assert_eq(market.release_from_reserve(ORE, 5, 0), 0, "限额为 0 不出库")
	assert_eq(market.stock_of(ORE), 10)
	var released := market.release_from_reserve(ORE, 5, 3)
	assert_eq(released, 3, "限额小于余量时按限额出库")
	assert_eq(market.stock_of(ORE), 10 + released)
	market.configure_entry(ORE, 100, 19, 10)
	released = market.release_from_reserve(ORE, 5, 5)
	assert_eq(released, 1, "只余 1 位时只补到两倍目标")
	assert_eq(market.stock_of(ORE), 20)
	assert_eq(market.release_from_reserve(ORE, 5, 5), 0, "刚满不出库")
	assert_eq(market.stock_of(ORE), 20)
	market.configure_entry(ORE, 100, 25, 10)
	assert_eq(market.release_from_reserve(ORE, 5, 5), 0, "超上限不出库")
	assert_eq(market.stock_of(ORE), 25)
