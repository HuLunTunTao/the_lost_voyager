class_name IndustryOrder
extends RefCounted

## 一个批次只能完整领料一次，交验和交付由同一状态机防止重放。
enum Stage { MATERIALS, BUILDING, INSPECTION, COMPLETE }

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

func missing(market: StationMarketState, item: StringName) -> int:
	return maxi(0, int(inputs.get(item, 0)) - (market.stock_of(item) if market else 0)) if stage == Stage.MATERIALS else 0
