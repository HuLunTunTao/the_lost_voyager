class_name DisputeDesk
extends PanelContainer

var _state: UniverseState
var _well: StringName
var _last := 0
var _confirming := false
var _shown_signature := ""

func _ready() -> void:
	%Start.pressed.connect(_start)
	%Approve.pressed.connect(_ask_accept)
	%ConfirmAccept.pressed.connect(_confirm_accept)
	%ConfirmCancel.pressed.connect(_cancel_confirm)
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
	var signature := "%d/%d" % [item.id,item.revision] if item else ""
	if signature != _shown_signature:
		_shown_signature = signature
		_confirming = false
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
	%Approve.visible = action and not _confirming
	%ConfirmBox.visible = action and _confirming
	%Counter.visible = action and not _confirming
	%Reject.visible = action and not _confirming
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
		if active and s.disputes.represents(s,item.awaiting):
			%Next.text = "请本方答复 · 第 %d 周期截止" % item.expires
		else:
			%Next.text = "等待 %s · 第 %d 周期截止" % [s.governance.polity_name(s,item.awaiting),item.expires] if active else item.reason
		if active and _confirming:
			_show_accept_terms(s,item)
		if active and item.revision!=_last:
			_last = item.revision
			%Fee.set_value_no_signal(item.compensation)
			%Service.set_value_no_signal(item.service_periods)
	%Delivery.text = "已结算港务 %d 期  ·  尚有 %d 期已预付" % [hub.handover_service_periods,hub.handover_service_remaining]
	var history: PackedStringArray = []
	for past: JurisdictionCase in s.disputes.cases:
		if history.size()>=5: break
		history.append("#%03d %s · %s → %s · 任期 %d" % [past.id,past.title(),
			s.governance.polity_name(s,past.applicant),s.governance.polity_name(s,past.incumbent),past.term])
	%History.text = "历史案卷（只读）\n" + ("\n".join(history) if not history.is_empty() else "暂无")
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
	var can_submit: bool = %Start.is_visible_in_tree() and id!=&""
	%SubmitPreview.visible = can_submit
	if can_submit:
		%SubmitPreview.text = "提交前：申请人 %s 将从账户 %s 承诺补偿 %d Cr，并托管 %d 期港务资金 %d Cr。NPC 第 %d 周期答复：补偿达到 %d Cr 且保障达到 %d 期才会自动接受并移交；补偿达到 %d Cr 会还价，否则拒绝。提交时不扣款、不改治权、产权或运营权。" % [
			_state.governance.polity_name(_state,id),_state.disputes.account(_state,id),int(%Fee.value),
			int(%Service.value),int(%Service.value)*JurisdictionDisputes.CIVIC_FARE,JurisdictionDisputes.ANSWER_DELAY,
			JurisdictionDisputes.NPC_ACCEPT_MIN,JurisdictionDisputes.NPC_ACCEPT_SUPPORT,JurisdictionDisputes.NPC_COUNTER_MIN]
	else:
		%SubmitPreview.text = ""
	%Start.disabled = id==&"" or cash<due
	%Counter.disabled = not item or item.revision>=5

func _show_accept_terms(s: UniverseState,item: JurisdictionCase) -> void:
	var applicant := s.governance.polity_name(s,item.applicant)
	var incumbent := s.governance.polity_name(s,item.incumbent)
	var payer := s.disputes.account(s,item.applicant)
	var receiver := s.disputes.account(s,item.incumbent)
	var bond := item.service_periods*JurisdictionDisputes.CIVIC_FARE
	%ConfirmText.text = "确认前请核对：治权将由 %s 移交给 %s。\n付款：%s（%s）支付补偿 %d Cr 至 %s（%s），另托管 %d 期港务资金 %d Cr。\n站点运营方与产权不变；确认后立即生效且只可执行一次。" % [
		incumbent,applicant,applicant,payer,item.compensation,incumbent,receiver,item.service_periods,bond]

func _ask_accept() -> void:
	var item := _state.disputes.current(_well)
	if not item or not item.active(): return
	_confirming = true
	%Feedback.text = "尚未移交或付款，请核对下方签署后果。"
	bind(_state,_well)

func _confirm_accept() -> void:
	if not _confirming: return
	_confirming = false
	_respond(&"accept")

func _cancel_confirm() -> void:
	_confirming = false
	%Feedback.text = "已取消签署，未移交或付款。"
	bind(_state,_well)

func _start() -> void:
	_confirming = false
	var result := _state.disputes.propose(_state,&"player",_well,_selected(),int(%Fee.value),int(%Service.value))
	%Feedback.text = result.reason

func _respond(action: StringName) -> void:
	var item := _state.disputes.current(_well)
	if not item: return
	_confirming = false
	var result := _state.disputes.respond(_state,&"player",item.id,item.revision,action,int(%Fee.value),int(%Service.value))
	%Feedback.text = result.reason
	bind(_state,_well)
