class_name CivicAccordDesk
extends PanelContainer

var _state: UniverseState
var _initialized := false
var _shown_id := -1
var _shown_revision := -1

func _ready() -> void:
	%Detail.hide()
	%Expand.toggled.connect(func(value: bool) -> void: %Detail.visible = value)
	%Side.item_selected.connect(func(_index: int) -> void: _draw_actions())
	%Grade.item_selected.connect(func(_index: int) -> void: _draw_actions())
	%Authorize.pressed.connect(_authorize)
	%Send.pressed.connect(_propose)
	%Accept.pressed.connect(_respond.bind(&"accept"))
	%Counter.pressed.connect(_respond.bind(&"counter"))
	%Decline.pressed.connect(_respond.bind(&"decline"))
	%Withdraw.pressed.connect(_withdraw)
	%Restrict.pressed.connect(_restrict)

func bind(state: UniverseState, well: StringName) -> void:
	visible = well==CivicAffairs.REGION
	if not visible:
		_shown_id = -1
		return
	if _state != state: _shown_id = -1
	_state = state
	if not _initialized:
		for id in CivicAffairs.PARTIES:
			%Side.add_item(state.governance.polity_name(state,id))
			%Side.set_item_metadata(%Side.item_count-1,id)
		%Grade.add_item("公共协作")
		%Grade.add_item("民用互助联盟")
		_initialized = true
	%Posture.text = CivicAffairs.posture_title(state.civic_affairs.posture(state))
	var term := state.civic_affairs.current
	%Funds.text = "%d Cr" % state.ledger.cash(CivicAffairs.ESCROW)
	%TermStatus.text = ("至第 %d 周期" % term.ends if term.phase==CivicAccord.Phase.ACTIVE else (
		"第 %d 周期应答" % term.deadline if term.pending() else "无生效承诺"))
	%Case.text = term.note if term.id>0 else "未签署公域民用援助协议。"
	if term.pending() and (_shown_id != term.id or _shown_revision != term.revision):
		%Term.value = term.term
	_shown_id = term.id
	_shown_revision = term.revision
	_draw_actions()

func _principal() -> StringName:
	var pick := %Side as OptionButton
	return StringName(pick.get_item_metadata(pick.selected)) if pick.selected>=0 else &""

func _draw_actions() -> void:
	if not _state: return
	var affairs := _state.civic_affairs
	var principal := _principal()
	var citizen := affairs.can_represent(_state,principal)
	var pact := affairs.current
	var grade: int = %Grade.selected
	var live := pact.phase==CivicAccord.Phase.ACTIVE
	var pending := pact.pending()
	var state := affairs.posture(_state)
	%OfferTerms.visible = citizen and not live and not pending and state in [CivicAffairs.Posture.NEUTRAL,CivicAffairs.Posture.COOPERATION]
	%TermRow.visible = %OfferTerms.visible or (pending and citizen and pact.awaiting==principal)
	%Cost.text = "每方签署时托管 %d Cr" % affairs.share(grade)
	%Authorize.visible = not citizen
	%Authorize.disabled = _state.reputation.rating(principal,&"player")<12
	%Send.visible = %OfferTerms.visible
	%Send.disabled = grade==CivicAccord.Grade.MUTUAL_AID_ALLIANCE and not affairs.qualified_for_alliance
	%Answer.visible = citizen and pending and pact.awaiting==principal
	%Counter.disabled = pact.revision>=4
	%Withdraw.visible = citizen and (live or pending)
	var barred := affairs.restrictions.has(principal)
	%Restrict.visible = citizen and (barred or (not live and state==CivicAffairs.Posture.DISPUTE))
	%Restrict.text = "解除本方公开限制" if barred else "暂停本方公共援助"

func _authorize() -> void:
	%Feedback.text = _state.civic_affairs.authorize(_state,&"player",_principal()).reason

func _propose() -> void:
	%Feedback.text = _state.civic_affairs.propose(_state,&"player",_principal(),%Grade.selected,int(%Term.value)).reason

func _terms_current() -> bool:
	if not visible or not _state: return false
	var current := _state.civic_affairs.current
	if _shown_id == current.id and _shown_revision == current.revision: return true
	bind(_state,CivicAffairs.REGION)
	%Feedback.text = "条款已更新；本次操作未提交，请重新核对。"
	return false

func _respond(choice: StringName) -> void:
	if _terms_current():
		%Feedback.text = _state.civic_affairs.respond(_state,&"player",_principal(),_shown_id,_shown_revision,choice,int(%Term.value)).reason

func _withdraw() -> void:
	if _terms_current():
		%Feedback.text = _state.civic_affairs.withdraw(_state,&"player",_principal()).reason

func _restrict() -> void:
	var principal := _principal()
	%Feedback.text = _state.civic_affairs.restrict(_state,&"player",principal,not _state.civic_affairs.restrictions.has(principal)).reason
