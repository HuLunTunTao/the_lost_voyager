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
