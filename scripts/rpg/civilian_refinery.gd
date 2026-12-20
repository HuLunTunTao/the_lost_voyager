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

## 只为这条新物料链留仓位。NPC 派单先占用在途余量，玩家也不能抢占已承诺泊位。
func feed_room(s: UniverseState, station: StationMarketState) -> int:
	var room := 2*station.target_stock_of(FEED)-station.stock_of(FEED)
	for vessel: ConvoyState in s.economy.fleet.ships.values():
		if vessel.destination_station==station.station_id and vessel.commodity==FEED and vessel.quantity>0 				and vessel.phase in [ConvoyState.Phase.OUTBOUND,ConvoyState.Phase.JUMPING,ConvoyState.Phase.INBOUND]:
			room -= vessel.quantity
	return maxi(0,room)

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
		if batch.advance(target,cycle,target.stock_of(FUEL)+batch.quantity<=2*target.target_stock_of(FUEL)):
			target.entries[FUEL].stock += batch.quantity
