class_name CivilianFieldMarker
extends Node2D

var _state: UniverseState
var ship_id: StringName

func setup(s: UniverseState) -> void:
	_state = s

func _ready() -> void:
	if not _state: return
	_state.market_changed.connect(_refresh)
	_refresh()

func _refresh() -> void:
	var view := _state.civil_ops.field_presence(_state)
	ship_id = view.ship
	%CivilianShip.visible = not ship_id.is_empty()
	%Vessel.text = view.name
	%Brief.text = _state.civil_ops.field_message(_state)
	queue_redraw()

func _draw() -> void:
	var lamp := Color("#eabb72") if ship_id.is_empty() else Color("#98dfbf")
	draw_arc(Vector2.ZERO,46.0,0.0,TAU,36,lamp,2.0,true)
	draw_arc(Vector2.ZERO,62.0,0.4,1.7,15,lamp,2.0,true)
	draw_arc(Vector2.ZERO,62.0,3.6,4.9,15,lamp,2.0,true)
	draw_dashed_line(Vector2(58,0),Vector2(104,0),lamp,1.5,8.0)
	if not ship_id.is_empty():
		var center := Vector2(126,0)
		draw_colored_polygon(PackedVector2Array([center+Vector2(0,-13),center+Vector2(12,0),
			center+Vector2(0,13),center+Vector2(-12,0)]),lamp)
