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

func advance(s: UniverseState, cycle: int) -> void:
	if cycle<=last_cycle: return
	last_cycle = cycle
	var source := s.market_for(SOURCE)
	if source and source.has_commodity(FEED):
		var qty := mini(reserve,mini(RATE,FreightRoutes.material_room(s,source,FEED)))
		source.entries[FEED].stock += qty
		reclaimed += qty
		reserve -= qty
	var target := s.market_for(DEST)
	if not target: return
	if batch.stage==IndustryOrder.Stage.COMPLETE:
		batch.stage = IndustryOrder.Stage.MATERIALS
	if batch.advance(target,cycle,target.stock_of(CHIPS)+batch.quantity<=2*target.target_stock_of(CHIPS)):
		target.entries[CHIPS].stock += batch.quantity
