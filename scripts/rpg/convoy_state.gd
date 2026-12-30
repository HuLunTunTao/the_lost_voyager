class_name ConvoyState
extends RefCounted

enum Phase { DOCKED, OUTBOUND, JUMPING, INBOUND, REBUILD }
const HP := 380
const LEG := 12.0
const JUMP_SECONDS := 6.0
var id: StringName
var title: String
var company: StringName
var well: StringName
var destination: StringName
var station: StringName
var origin_station: StringName
var destination_station: StringName
var planned_station: StringName
var contract := ""
var commodity: StringName
var capacity: int
var quantity := 0
var cost := 0
var phase := Phase.DOCKED
var remaining := 0.0
var trip := 0
var hp := HP
var physical := false
var targeted := false
var attacked := false
var location := Vector2.INF
var velocity := Vector2.ZERO

func airborne() -> bool:
	return phase == Phase.OUTBOUND or phase == Phase.INBOUND

func route(s: UniverseState) -> String:
	if phase == Phase.REBUILD:
		return "重建中"
	if phase == Phase.DOCKED:
		return "%s · 待装货" % station_name(s,station,well)
	var freight := "空载调度" if quantity == 0 else "%s ×%d" % [s.commodities[commodity].display_name, quantity]
	return "%s → %s · %s" % [station_name(s,origin_station,origin),station_name(s,destination_station,destination),freight]

func station_name(s: UniverseState, id: StringName, wid: StringName) -> String:
	var site := s.get_station(id)
	var region := s.get_well(wid)
	return site.display_name if site else (region.display_name if region else "—")

signal captain_changed(person_id: String)
var captain := "":
	set(value):
		if captain == value: return
		var previous := captain
		captain = value
		if not previous.is_empty(): captain_changed.emit(previous)
		if not value.is_empty(): captain_changed.emit(value)
var trip_captain := ""
var origin: StringName
var fee := 0
var waiting_repair := false
var history: Array[Dictionary] = []
var status := ""
var ready_cycle := 0

## 自动扩张预留的首航目的井。开航前以实时价格、余额和市场重新校验。
var planned_destination: StringName = &""

var forecast: Dictionary = {}
