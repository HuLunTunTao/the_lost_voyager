class_name EnclaveRosterMarker
extends Node2D

@export var public_contacts: Array[StringName]
var _state: UniverseState

func bind(s: UniverseState) -> void:
	_state = s
	s.market_changed.connect(_refresh)
	_refresh()

func _refresh() -> void:
	for index in public_contacts.size():
		var id := public_contacts[index]
		var marker := get_child(index) as Label
		if not marker or not _state.enclave_watch.members.has(id): continue
		var key := PersonDirectory.for_interactable(id)
		var display := PersonDirectory.title(_state,key) if _state.enclave_watch.greeted else String(EnclaveWatch.CONTACTS[id].role)
		marker.text = "%s · %s" % [display, EnclaveWatch.duty_label(_state.enclave_watch.members[id])]
	queue_redraw()

func _draw() -> void:
	if not _state: return
	for index in public_contacts.size():
		var row := get_child(index) as Label
		if not row: continue
		var center := row.position - Vector2(21,-10)
		var tint := Color("#9adac3") if _state.enclave_watch.members[public_contacts[index]]==EnclaveWatch.Watch.AVAILABLE else Color("#e2a96d")
		draw_arc(center,12,0,TAU,16,tint,2.2,true)
		draw_circle(center,3.5,tint)
		if _state.enclave_watch.stage in [EnclaveWatch.Stage.REPORTED,EnclaveWatch.Stage.OFFERED]:
			draw_arc(center,17,-0.5,3.4,15,Color(tint,0.7),1.7,true)
