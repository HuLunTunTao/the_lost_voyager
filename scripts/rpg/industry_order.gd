class_name IndustryOrder
extends RefCounted

## 一个批次只能完整领料一次，交验和交付由同一状态机防止重放。
enum Stage { MATERIALS, BUILDING, INSPECTION, COMPLETE }
enum StockEvent { NONE, INPUTS_TAKEN, OUTPUT_DELIVERED }

var station: StringName
var inputs: Dictionary
var output: StringName
var quantity: int
var duration: int
var stage := Stage.MATERIALS
var next_cycle := 0
var batches := 0

func _init(site: StringName, required: Dictionary, item: StringName, count: int, cycles: int) -> void:
	station = site
	inputs = required
	output = item
	quantity = count
	duration = cycles

func advance(market: StationMarketState, cycle: int, room: bool) -> bool:
	if market == null:
		return false
	match stage:
		Stage.MATERIALS:
			if not room:
				return false
			for item in inputs:
				if market.stock_of(item) < int(inputs[item]):
					return false
			for item in inputs:
				market.entries[item].stock -= int(inputs[item])
			stage = Stage.BUILDING
			next_cycle = cycle + duration
		Stage.BUILDING:
			if cycle >= next_cycle:
				stage = Stage.INSPECTION
				next_cycle = cycle + 1
		Stage.INSPECTION:
			if cycle >= next_cycle and room:
				stage = Stage.COMPLETE
				batches += 1
				return true
	return false

## 面向公共库存的循环生产；定制工程仍可直接 advance，由其指定容量和交付去向。
func advance_repeating_stock(market: StationMarketState, cycle: int) -> StockEvent:
	if not market: return StockEvent.NONE
	if stage == Stage.COMPLETE: stage = Stage.MATERIALS
	var before := stage
	if advance(market, cycle, market.stock_of(output) + quantity <= 2 * market.target_stock_of(output)):
		market.entries[output].stock += quantity
		return StockEvent.OUTPUT_DELIVERED
	if before == Stage.MATERIALS and stage == Stage.BUILDING: return StockEvent.INPUTS_TAKEN
	return StockEvent.NONE

func missing(market: StationMarketState, item: StringName) -> int:
	return maxi(0, int(inputs.get(item, 0)) - (market.stock_of(item) if market else 0)) if stage == Stage.MATERIALS else 0
