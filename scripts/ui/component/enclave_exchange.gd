class_name EnclaveExchange
extends CenterContainer

signal closed
signal relief_requested
var _state: UniverseState
var _watch: int
var _revision: int

func setup(s: UniverseState) -> void:
	_state = s

func _ready() -> void:
	%Handshake.pressed.connect(_action.bind(&"talk"))
	%Pass.pressed.connect(_action.bind(&"defer"))
	%Report.pressed.connect(_action.bind(&"report"))
	%FollowUp.pressed.connect(relief_requested.emit)
	%Close.pressed.connect(closed.emit)
	_state.market_changed.connect(refresh)
	refresh()
	%Close.grab_focus()

func refresh() -> void:
	var watch := _state.enclave_watch
	_watch = watch.episode
	_revision = watch.revision
	%Shift.text = "值班 %02d / 记录版 %02d" % [_watch,_revision]
	%State.text = watch.title()
	%Pressure.text = "%d / 100" % _state.public_security.pressure
	%Timing.text = "第 %d 周期更新；退出界面让时间继续" % watch.next_at if watch.next_at>0 else "可自行决定是否回复"
	%Note.text = watch.note
	var buttons := watch.choices()
	%Handshake.disabled = not buttons.talk
	%Pass.disabled = not buttons.defer
	%Report.disabled = not buttons.report
	var region := _state.governance.region(FacilityRelief.WELL)
	%FollowUp.visible = watch.stage==EnclaveWatch.Stage.RELIEVED and region!=null and watch.approved_by==region.holder
	var idx := 0
	for key in EnclaveWatch.CONTACTS:
		var seed: Dictionary = EnclaveWatch.CONTACTS[key]
		var row := %Roster.get_child(idx) as HBoxContainer
		var person := PersonDirectory.visible_person(_state,PersonDirectory.for_interactable(key))
		row.get_node("Name").text = person.title if person and person.id==seed.person else seed.role
		row.get_node("Role").text = seed.role
		row.get_node("Duty").text = EnclaveWatch.duty_label(watch.members[key])
		idx += 1
	var history: Dictionary = watch.entries.front() if not watch.entries.is_empty() else {}
	%Last.text = "最近记录   /   "+String(history.get("reason","未有历史公示"))

func _action(action: StringName) -> void:
	var result := _state.enclave_watch.respond(_state,&"player",_watch,_revision,action)
	%Result.text = result.reason
	refresh()
	if action==&"defer" and result.ok: closed.emit()
