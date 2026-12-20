class_name EnclaveRosterMarker
extends Node2D

@export var public_contacts: Array[StringName]
var _state: UniverseState

func bind(s: UniverseState) -> void:
	_state = s
	for issue in PersonDirectory.validate_cast(s,"沉沙湾公开联络",public_contacts,EnclaveWatch.CONTACTS):
		push_error("无站联络引用无效："+issue)
	s.market_changed.connect(_refresh)
	_refresh()

func _refresh() -> void:
	for index in public_contacts.size():
		var id := public_contacts[index]
		var marker := get_child(index) as Label
		if not marker or not _state.enclave_watch.members.has(id): continue
		var key := PersonDirectory.for_interactable(id)
		var person := PersonDirectory.visible_person(_state,key)
		var binding: Dictionary = EnclaveWatch.CONTACTS.get(id,{})
		var display := person.title if person and person.id==binding.get("person","") else String(binding.get("role","联络员"))
		marker.text = "%s · %s" % [display, EnclaveWatch.duty_label(_state.enclave_watch.members[id])]
	queue_redraw()

func _draw() -> void:
	if not _state: return
	for index in public_contacts.size():
		var row := get_child(index) as Label
		if not row: continue
		var center := row.position - Vector2(21,-10)
		var tint := Color("#9adac3") if _state.enclave_watch.members.get(public_contacts[index],-1)==EnclaveWatch.Watch.AVAILABLE else Color("#e2a96d")
		draw_arc(center,12,0,TAU,16,tint,2.2,true)
		draw_circle(center,3.5,tint)
		if _state.enclave_watch.stage in [EnclaveWatch.Stage.REPORTED,EnclaveWatch.Stage.OFFERED]:
			draw_arc(center,17,-0.5,3.4,15,Color(tint,0.7),1.7,true)
