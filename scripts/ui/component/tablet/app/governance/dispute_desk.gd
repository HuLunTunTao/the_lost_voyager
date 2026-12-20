class_name DisputeDesk
extends PanelContainer

var _state: UniverseState
var _well: StringName
var _last := 0

func _ready() -> void:
	%Start.pressed.connect(_start)
	%Approve.pressed.connect(_respond.bind(&"accept"))
	%Counter.pressed.connect(_respond.bind(&"counter"))
	%Reject.pressed.connect(_respond.bind(&"reject"))
	%Actor.item_selected.connect(func(_i: int) -> void: _funds())
	%Fee.value_changed.connect(func(_v: float) -> void: _funds())
	%Service.value_changed.connect(func(_v: float) -> void: _funds())

func bind(s: UniverseState, well: StringName) -> void:
	_state = s
	_well = well
	visible = well==JurisdictionDisputes.WELL
	if not visible: return
	var hub := s.governance.region(well)
	if not hub:
		visible = false
		return
	var item := s.disputes.current(well)
	var active := item!=null and item.active()
	var action := active and s.disputes.represents(s,item.awaiting) and item.revision>0
	var selected := _selected()
	var ids: Array[StringName] = []
	if not active:
		ids = s.disputes.participants(s,well)
	%Actor.clear()
	for id: StringName in ids:
		%Actor.add_item(s.governance.polity_name(s,id))
		%Actor.set_item_metadata(%Actor.item_count-1,id)
		if id==selected: %Actor.select(%Actor.item_count-1)
	%Actor.visible = not active and not ids.is_empty()
	%Start.visible = not active
	%Approve.visible = action
	%Counter.visible = action
	%Reject.visible = action
	%Negotiation.visible = active or not ids.is_empty()
	%Terms.visible = action or (not active and not ids.is_empty())
	%Round.text = "尚无主张" if not item else item.title() + " · #%03d" % item.id
	var holder := s.governance.polity_name(s,hub.holder)
	%Parties.text = "现任  " + holder
	%Offer.text = "受理条件：申请企业需具有现行特许资格，双方不能由同一玩家代理。"
	%Next.text = "双方未同意不会换治权、没收站点或触发冲突。"
	if item:
		%Parties.text = "%s  →  %s" % [s.governance.polity_name(s,item.applicant),s.governance.polity_name(s,item.incumbent)]
		%Offer.text = "补偿 %d Cr  ·  港务保障 %d 期" % [item.compensation,item.service_periods]
		%Next.text = "等待 %s · 第 %d 周期截止" % [s.governance.polity_name(s,item.awaiting),item.expires] if active else item.reason
		if active and item.revision!=_last:
			_last = item.revision
			%Fee.set_value_no_signal(item.compensation)
			%Service.set_value_no_signal(item.service_periods)
	%Delivery.text = "已结算港务 %d 期  ·  尚有 %d 期已预付" % [hub.handover_service_periods,hub.handover_service_remaining]
	_funds()

func _selected() -> StringName:
	var pick := %Actor as OptionButton
	return StringName(pick.get_item_metadata(pick.selected)) if pick.selected>=0 else &""

func _funds() -> void:
	if not _state: return
	var item := _state.disputes.current(_well)
	var id := item.applicant if item and item.active() else _selected()
	var due := int(%Fee.value)+int(%Service.value)*JurisdictionDisputes.CIVIC_FARE
	var cash := _state.disputes.headroom(_state,id)
	%Funds.text = "新条款需 %d Cr · 扣除留存后可支 %d Cr" % [due,cash]
	%Start.disabled = id==&"" or cash<due
	%Counter.disabled = not item or item.revision>=5

func _start() -> void:
	var result := _state.disputes.propose(_state,&"player",_well,_selected(),int(%Fee.value),int(%Service.value))
	%Feedback.text = result.reason

func _respond(action: StringName) -> void:
	var item := _state.disputes.current(_well)
	if not item: return
	var result := _state.disputes.respond(_state,&"player",item.id,item.revision,action,int(%Fee.value),int(%Service.value))
	%Feedback.text = result.reason
