class_name CivilianRefinery
extends RefCounted

const SOURCE := &"shepherd"
const DEST := &"silver_ring"
const FEED := &"fusion_feedstock"
const FUEL := &"fusion_cell"
const ORE := &"red_iron_ore"
const CAPACITY := 420
const RATE := 4

var reserve := CAPACITY
var harvested := 0
var batch := IndustryOrder.new(DEST,{FEED:2,ORE:1},FUEL,3,1)
var last_cycle := 0

func configure(s: UniverseState) -> void:
	var source := s.market_for(SOURCE)
	var target := s.market_for(DEST)
	if source and not source.has_commodity(FEED):
		source.configure_entry(FEED,s.commodities[FEED].base_price,12,12,0.70)
	if target and not target.has_commodity(FEED):
		target.configure_entry(FEED,s.commodities[FEED].base_price,0,22,1.45)

func advance(s: UniverseState, cycle: int) -> void:
	if cycle<=last_cycle: return
	last_cycle = cycle
	var source := s.market_for(SOURCE)
	if source and source.has_commodity(FEED):
		var units := mini(reserve,mini(RATE,maxi(0,2*source.target_stock_of(FEED)-source.stock_of(FEED))))
		source.entries[FEED].stock += units
		harvested += units
		reserve -= units
	var target := s.market_for(DEST)
	if target:
		if batch.stage==IndustryOrder.Stage.COMPLETE:
			batch.stage = IndustryOrder.Stage.MATERIALS
		var before := batch.stage
		if batch.advance(target,cycle,target.stock_of(FUEL)+batch.quantity<=2*target.target_stock_of(FUEL)):
			target.entries[FUEL].stock += batch.quantity
			s.supply.note_processing(s,batch,true)
		elif before==IndustryOrder.Stage.MATERIALS and batch.stage==IndustryOrder.Stage.BUILDING:
			s.supply.note_processing(s,batch,false)
