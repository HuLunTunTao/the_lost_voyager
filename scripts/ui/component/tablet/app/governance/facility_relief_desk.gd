class_name FacilityReliefDesk
extends PanelContainer

var _state: UniverseState
var _view_id := 0
var _view_version := 0

func _ready() -> void:
	%File.pressed.connect(_file)
	%Counter.pressed.connect(_respond.bind(&"counter"))
	%Apply.pressed.connect(_respond.bind(&"apply"))
	%Withdraw.pressed.connect(_respond.bind(&"withdraw"))

func bind(state: UniverseState, scope: StringName) -> void:
	visible = scope==FacilityRelief.WELL
	if not visible: return
	_state = state
	var legal := state.facility_relief
	var item := legal.current()
	var title := state.facilities.titles.get(FacilityRelief.SITE) as FacilityTitle
	var territory := state.governance.region(FacilityRelief.WELL)
	var operator := state.get_station_operator(FacilityRelief.SITE)
	var market := state.market_for(FacilityRelief.SITE)
	%Owner.text = state.equity.title(title.owner) if title else "无有效产权登记"
	%Operator.text = state.equity.title(operator) if operator!=&"" else "无已登记运营方"
	%Authority.text = state.governance.polity_name(state,territory.holder) if territory else "无有效地方政府"
	%Evidence.text = "现场核验第 %d 班" % state.enclave_watch.episode if state.enclave_watch.stage==EnclaveWatch.Stage.RELIEVED else "等待公开值守核验"
	%Procedure.text = item.label() if item else "尚未送达告知"
	%Compensation.text = "%d Cr（拟付）" % item.offered if item and item.pending() else ("%d Cr（已付）" % item.paid if item else "—")
	%Note.text = item.note if item else "本站在册民用设备：须有真实公域核验、独立审查和明确支付，不接管设施。"
	%Deadline.text = "第 %d 周期止" % item.deadline if item and item.pending() else "—"
	var changed := item!=null and (item.id!=_view_id or item.version!=_view_version)
	if changed and item.phase==FacilityReliefCase.Phase.CONTESTED:
		%Offer.value = item.floor
	_view_id = item.id if item else 0
	_view_version = item.version if item else 0
	var lawful := legal.qualified(state)
	var open := item!=null and item.pending()
	%File.visible = not open
	%File.disabled = not lawful or not territory or state.enclave_watch.stage!=EnclaveWatch.Stage.RELIEVED \
		or state.enclave_watch.approved_by!=territory.holder or state.enclave_watch.episode<=legal.served_episode or not market \
		or market.stock_of(FacilityRelief.MATERIAL)<1
	%Counter.visible = open and item.phase==FacilityReliefCase.Phase.CONTESTED
	%Counter.disabled = not lawful
	%Apply.visible = open and item.phase==FacilityReliefCase.Phase.APPROVED
	%Apply.disabled = not lawful
	%Withdraw.visible = open
	%Withdraw.disabled = not lawful
	%OfferLine.visible = %File.visible or %Counter.visible

func focus_first() -> void:
	for control: Button in [%Apply,%Counter,%File,%Withdraw]:
		if control.is_visible_in_tree() and not control.disabled:
			control.grab_focus()
			return

func _file() -> void:
	%Feedback.text = _state.facility_relief.file(_state,&"player",int(%Offer.value)).reason

func _respond(action: StringName) -> void:
	%Feedback.text = _state.facility_relief.respond(_state,&"player",_view_id,_view_version,action,int(%Offer.value)).reason
