class_name PublicSecurityDesk
extends PanelContainer

var _state: UniverseState
var _zone: StringName
var _initialized := false

func _ready() -> void:
	%Side.item_selected.connect(func(_index: int) -> void: _roster())
	%Crew.item_selected.connect(func(_index: int) -> void: _details())
	%Target.item_selected.connect(func(_index: int) -> void: _details())
	%Confirm.toggled.connect(func(_enabled: bool) -> void: _details())
	%Authorize.pressed.connect(func() -> void: _answer(_state.public_security.authorize(_state,&"player",_id(%Side))))
	%Assign.pressed.connect(func() -> void: _answer(_state.public_security.assign(_state,&"player",_id(%Crew),_id(%Target))))
	%Withdraw.pressed.connect(func() -> void: _answer(_state.public_security.withdraw(_state,&"player",_id(%Crew))))
	%Repair.pressed.connect(func() -> void: _answer(_state.public_security.expedite(_state,&"player",_id(%Crew))))
	%Regional.pressed.connect(_escalate.bind(false))
	%Whole.pressed.connect(_escalate.bind(true))
	%Truce.pressed.connect(func() -> void: _answer(_state.public_security.ask_truce(_state,&"player",_id(%Side))))

func _id(items: OptionButton) -> StringName:
	return StringName(items.get_item_metadata(items.selected)) if items.selected>=0 else &""

func _add(items: OptionButton, label: String, id: StringName) -> void:
	items.add_item(label)
	items.set_item_metadata(items.item_count-1,id)

func bind(state: UniverseState, zone: StringName) -> void:
	visible = zone in PublicSecurityOrder.SCOPES or zone in PublicSecurityOrder.SITES
	if not visible: return
	if zone!=_zone: %Confirm.set_pressed_no_signal(false)
	_state = state
	_zone = zone
	if not _initialized:
		_initialized = true
		for party in PublicSecurityOrder.PARTIES: _add(%Side,state.governance.polity_name(state,party),party)
		for site in PublicSecurityOrder.SITES: _add(%Target,state.get_well(site).display_name,site)
	if zone==PublicSecurityOrder.ENCLAVE:
		%Scope.text = PublicSecurityOrder.AFFILIATION
	else:
		%Scope.text = "%s · 公共权限" % state.get_well(zone).display_name
	_roster()

func _roster() -> void:
	if not _state: return
	var last := _id(%Crew)
	var owner := _id(%Side)
	%Crew.clear()
	for unit: PublicSecurityCrew in _state.public_security.crews.values():
		if unit.owner!=owner: continue
		_add(%Crew,unit.title,unit.id)
		if unit.id==last: %Crew.select(%Crew.item_count-1)
	_details()

func _details() -> void:
	if not _state or not visible: return
	var security := _state.public_security
	var unit := security.crews.get(_id(%Crew)) as PublicSecurityCrew
	var gov := _id(%Side)
	var target := _id(%Target)
	var lawful := security.qualified(_state,gov)
	%Relation.text = PublicSecurityOrder.relation_title(security.relation(_state))
	%Gauge.value = security.pressure
	%MeterReadout.text = "%d / 100" % security.pressure
	var news: Dictionary = security.docket[0] if not security.docket.is_empty() else {}
	%News.text = String(news.get("reason","公域档案独立于进出场景；任务仅影响抽象通航秩序。"))
	%Permit.text = "独立本方授权" if lawful else "尚未授予本方公共安全协调权"
	var brief := security.outlook(_state,unit,target) if unit else {}
	var base := _state.get_station(brief.get("base",&""))
	%Home.text = base.display_name if base else "尚无接受港"
	%ETA.text = "%d 周期" % int(brief.get("cycles",0)) if brief.get("reachable",false) else "不可达"
	%Status.text = unit.label() if unit else "无队籍可选"
	%Condition.text = "%d%%" % unit.condition if unit else "—"
	%Result.text = unit.result if unit and not unit.result.is_empty() else "现场秩序低于阈值不等于领土交接。"
	%Authorize.visible = not lawful
	%Authorize.disabled = _state.reputation.rating(gov,&"player")<12
	%Assign.text = "改派到另一值守区" if unit and unit.phase in [PublicSecurityCrew.Phase.TRANSIT,PublicSecurityCrew.Phase.ON_DUTY] else "授权公共值勤"
	%Assign.disabled = not lawful or not unit or not brief.get("reachable",false) or unit.phase not in [
		PublicSecurityCrew.Phase.READY,PublicSecurityCrew.Phase.TRANSIT,PublicSecurityCrew.Phase.ON_DUTY]
	%Withdraw.disabled = not lawful or not unit or unit.phase not in [PublicSecurityCrew.Phase.TRANSIT,PublicSecurityCrew.Phase.ON_DUTY]
	%Repair.visible = unit!=null and unit.phase==PublicSecurityCrew.Phase.REPAIR
	%Repair.disabled = not lawful or not unit or unit.expedited or _state.docked_station_id!=unit.base
	%Politics.visible = _zone in PublicSecurityOrder.SCOPES
	%Regional.disabled = not lawful or not %Confirm.button_pressed or security.relation_state!=PublicSecurityOrder.Relation.NEUTRAL \
		or _state.peer_claims.relation(_zone)!=GovernmentPeerService.Relation.LOCAL_DISPUTE
	%Whole.disabled = not lawful or not %Confirm.button_pressed or security.relation_state!=PublicSecurityOrder.Relation.REGIONAL_WAR \
		or security.relation_scope!=_zone or security.relation_party!=gov or _state.clock.cycle-security.relation_since<4
	%Truce.disabled = not lawful or not security.truce_request.is_empty() or security.relation_state not in [
		PublicSecurityOrder.Relation.REGIONAL_WAR,PublicSecurityOrder.Relation.GLOBAL_WAR]

func _escalate(whole: bool) -> void:
	var approved: bool = %Confirm.button_pressed
	%Confirm.set_pressed_no_signal(false)
	_answer(_state.public_security.escalate(_state,&"player",_id(%Side),_zone,whole,approved))

func _answer(result: Dictionary) -> void:
	%Feedback.text = result.reason
	_details()
