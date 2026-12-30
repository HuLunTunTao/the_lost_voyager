class_name CivilianFabrication
extends RefCounted

const SOURCE := &"sunny_river"
const DEST := &"mirror_center"
const FEED := &"recovered_substrate"
const POWER := &"fusion_cell"
const CHIPS := &"compute_chip"
const CAPACITY := 540
const RATE := 4

var reserve := CAPACITY
var reclaimed := 0
var batch := IndustryOrder.new(DEST,{FEED:2,POWER:1},CHIPS,3,1)
var last_cycle := 0

func configure(s: UniverseState) -> void:
	var source := s.market_for(SOURCE)
	var target := s.market_for(DEST)
	if source and not source.has_commodity(FEED):
		source.configure_entry(FEED,s.commodities[FEED].base_price,0,12,0.68)
	if target and not target.has_commodity(FEED):
		target.configure_entry(FEED,s.commodities[FEED].base_price,0,20,1.52)

func advance(s: UniverseState, cycle: int, reserved: Variant = null) -> void:
	if cycle<=last_cycle: return
	last_cycle = cycle
	var source := s.market_for(SOURCE)
	if source and source.has_commodity(FEED):
		var qty := source.release_from_reserve(FEED,reserve,mini(RATE,FreightRoutes.material_room(s,source,FEED,reserved)))
		reclaimed += qty
		reserve -= qty
	batch.advance_repeating_stock(s.market_for(DEST), cycle)
