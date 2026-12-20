class_name GovernmentPeerDesk
extends PanelContainer

var _state: UniverseState
var _well: StringName
var _revision := ""

func _ready() -> void:
	%Principal.item_selected.connect(func(_index: int) -> void: _choices())
	%Authorize.pressed.connect(_authorize)
	%Claim.pressed.connect(_file.bind(PeerClaim.Kind.CLAIM))
	%Mediate.pressed.connect(_file.bind(PeerClaim.Kind.MEDIATION))
	%Pact.pressed.connect(_file.bind(PeerClaim.Kind.PACT))
	%Invite.pressed.connect(_invite)
	%Accept.pressed.connect(_respond.bind(&"accept"))
	%Counter.pressed.connect(_respond.bind(&"counter"))
	%Reject.pressed.connect(_respond.bind(&"reject"))

func bind(s: UniverseState, well: StringName) -> void:
	_state = s
	_well = well
	var parties := s.peer_claims.available_pair(s,well)
	visible = parties.size()==2
	if not visible: return
	var was := _principal()
	%Principal.clear()
	for id in parties:
		%Principal.add_item(s.governance.polity_name(s,id))
		%Principal.set_item_metadata(%Principal.item_count-1,id)
		if id==was: %Principal.select(%Principal.item_count-1)
	%Scope.text = "%s  /  %s ↔ %s" % [s.get_well(well).display_name,
		s.governance.polity_name(s,parties[0]),s.governance.polity_name(s,parties[1])]
	%State.text = GovernmentPeerService.relation_label(s.peer_claims.relation(well))
	var item := s.peer_claims.current(well)
	var active := item!=null and item.active()
	if item:
		%Case.text = "#%03d · %s · %s" % [item.id,item.label(),item.status_label()]
		%Reason.text = item.note + (" 等待 %s，第 %d 周期截止。" % [
			s.governance.polity_name(s,item.awaiting),item.deadline] if active else "")
		var selection := "%d/%d" % [item.id,item.revision]
		if active and item.kind==PeerClaim.Kind.CLAIM and _revision!=selection:
			%Fee.set_value_no_signal(item.amount)
		_revision = selection
	else:
		%Case.text = "未提出双边主张"
		%Reason.text = "对方可以还价或拒绝。拒绝仅登记本辖区政治争议，可再提调停。"
	_choices()

func _principal() -> StringName:
	var pick := %Principal as OptionButton
	return StringName(pick.get_item_metadata(pick.selected)) if pick.selected>=0 else &""

func _choices() -> void:
	if not _state or not visible: return
	var s := _state
	var party := _principal()
	var item := s.peer_claims.current(_well)
	var active := item!=null and item.active()
	var qualified := s.peer_claims.qualified(s,party)
	var r := s.governance.region(_well)
	var stage := s.peer_claims.relation(_well)
	%Authorize.visible = not qualified and party!=&""
	%Authorize.disabled = s.reputation.rating(party,&"player")<12
	%Claim.visible = not active and qualified and r.holder!=party
	%Invite.visible = not active and qualified and r.holder==party
	%Mediate.visible = not active and qualified and stage==GovernmentPeerService.Relation.LOCAL_DISPUTE
	%Pact.visible = not active and qualified and stage==GovernmentPeerService.Relation.SETTLED
	var can_reply := active and qualified and item.awaiting==party
	%Accept.visible = can_reply
	%Counter.visible = can_reply and item.kind==PeerClaim.Kind.CLAIM
	%Counter.disabled = can_reply and item.revision>=5
	%Reject.visible = can_reply
	%Terms.visible = %Claim.visible or %Counter.visible
	%Rights.text = "本方有本案有效联络权" if qualified else "可凭至少 +12 的本地具名履约信誉申请民事联络权。"

func _authorize() -> void:
	%Feedback.text = _state.peer_claims.authorize(_state,&"player",_principal()).reason

func _file(kind: int) -> void:
	%Feedback.text = _state.peer_claims.propose(_state,&"player",_principal(),_well,kind,int(%Fee.value)).reason

func _invite() -> void:
	%Feedback.text = _state.peer_claims.invite(_state,&"player",_well).reason

func _respond(action: StringName) -> void:
	var item := _state.peer_claims.current(_well)
	if item: %Feedback.text = _state.peer_claims.respond(_state,&"player",_well,item.id,item.revision,action,int(%Fee.value)).reason
