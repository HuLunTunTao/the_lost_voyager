extends GutTest

const ORE := &"red_iron_ore"
const POWER := &"fusion_cell"
const COMPONENT := &"freight_component"


func _market(ore: int, power: int) -> StationMarketState:
	var market := StationMarketState.new()
	market.configure_entry(ORE, 20, ore, 6)
	market.configure_entry(POWER, 30, power, 6)
	return market


func _order() -> IndustryOrder:
	return IndustryOrder.new(&"forge_station", {ORE: 2, POWER: 1}, COMPONENT, 3, 2)


func test_missing_only_reports_material_shortfall_before_collection() -> void:
	var order := _order()
	var market := _market(1, 1)
	assert_eq(order.missing(null, ORE), 2, "没有货源时仍显示配方缺口")
	assert_eq(order.missing(market, ORE), 1)
	assert_eq(order.missing(market, POWER), 0)
	assert_eq(order.missing(market, COMPONENT), 0, "产出并不是原料")
	market.configure_entry(ORE, 20, 2, 6)
	assert_false(order.advance(market, 10, true), "领料不是完工")
	assert_eq(order.stage, IndustryOrder.Stage.BUILDING)
	assert_eq(market.stock_of(ORE), 0)
	assert_eq(order.missing(market, ORE), 0, "领料后不重新向库存索要")


func test_no_partial_withdrawal_when_one_input_is_short() -> void:
	var order := _order()
	var market := _market(3, 0)
	assert_false(order.advance(market, 10, true))
	assert_eq(order.stage, IndustryOrder.Stage.MATERIALS)
	assert_eq(order.next_cycle, 0)
	assert_eq(order.batches, 0)
	assert_eq(market.stock_of(ORE), 3, "不得先扣足量的一项再发现下一项缺货")
	assert_eq(market.stock_of(POWER), 0)


func test_missing_market_or_blocked_output_does_not_start_work() -> void:
	var order := _order()
	var market := _market(2, 1)
	assert_false(order.advance(null, 10, true))
	assert_false(order.advance(market, 10, false))
	assert_eq(order.stage, IndustryOrder.Stage.MATERIALS)
	assert_eq(order.next_cycle, 0)
	assert_eq(market.stock_of(ORE), 2)
	assert_eq(market.stock_of(POWER), 1)


func test_inspection_and_handover_require_their_cycle_and_commit_once() -> void:
	var order := _order()
	var market := _market(6, 4)
	assert_false(order.advance(market, 10, true))
	assert_eq(order.stage, IndustryOrder.Stage.BUILDING)
	assert_eq(order.next_cycle, 12)
	assert_false(order.advance(market, 11, true))
	assert_eq(order.stage, IndustryOrder.Stage.BUILDING)
	assert_false(order.advance(market, 12, true))
	assert_eq(order.stage, IndustryOrder.Stage.INSPECTION)
	assert_eq(order.next_cycle, 13)
	assert_false(order.advance(market, 12, true), "同周期不能完成验收")
	assert_false(order.advance(market, 13, false), "到点但没有交付空间")
	assert_eq(order.stage, IndustryOrder.Stage.INSPECTION)
	assert_eq(order.batches, 0)
	assert_true(order.advance(market, 14, true))
	assert_eq(order.stage, IndustryOrder.Stage.COMPLETE)
	assert_eq(order.batches, 1)
	assert_false(order.advance(market, 14, true), "同周期不可重放")
	assert_false(order.advance(market, 20, true), "以后也不可重放")
	assert_eq(order.batches, 1)
	assert_eq(market.stock_of(ORE), 4)
	assert_eq(market.stock_of(POWER), 3)

func test_public_stock_batch_observes_only_first_withdrawal_and_whole_delivery() -> void:
	var market := _market(4,2)
	market.configure_entry(COMPONENT,1,0,2)
	var order := _order()
	assert_eq(order.advance_repeating_stock(market,1),IndustryOrder.StockEvent.INPUTS_TAKEN)
	assert_eq(order.advance_repeating_stock(market,2),IndustryOrder.StockEvent.NONE)
	assert_eq(order.advance_repeating_stock(market,3),IndustryOrder.StockEvent.NONE)
	market.entries[COMPONENT].stock = 2
	assert_eq(order.advance_repeating_stock(market,4),IndustryOrder.StockEvent.NONE)
	assert_eq(order.stage,IndustryOrder.Stage.INSPECTION)
	market.entries[COMPONENT].stock = 1
	assert_eq(order.advance_repeating_stock(market,5),IndustryOrder.StockEvent.OUTPUT_DELIVERED)
	assert_eq([market.stock_of(COMPONENT),order.batches],[4,1])
	assert_eq(order.advance_repeating_stock(null,6),IndustryOrder.StockEvent.NONE)
	assert_eq(order.stage,IndustryOrder.Stage.COMPLETE)
	assert_eq(order.advance_repeating_stock(market,7),IndustryOrder.StockEvent.NONE)
	assert_eq([market.stock_of(COMPONENT),market.stock_of(ORE),order.batches,order.stage],
		[4,2,1,IndustryOrder.Stage.MATERIALS])
