class_name GovernmentPeerDesk
extends PanelContainer

var _state: UniverseState
var _well: StringName
var _revision := ""
var _rack_intent: StringName
var _rack_ref := ""
var _rack_proof: Array[int] = []
var _rack_case_id := 0
var _rack_case_revision := 0
var _confirming := false
var _shown_case := ""

func _ready() -> void:
	%Principal.item_selected.connect(func(_index: int) -> void:
		_confirming = false
		_choices())
	%Fee.value_changed.connect(func(_value: float) -> void: _choices())
	%Authorize.pressed.connect(_authorize)
	%Revoke.pressed.connect(_revoke)
	%Claim.pressed.connect(_file.bind(PeerClaim.Kind.CLAIM))
	%Mediate.pressed.connect(_file.bind(PeerClaim.Kind.MEDIATION))
	%Pact.pressed.connect(_file.bind(PeerClaim.Kind.PACT))
	%Invite.pressed.connect(_invite)
	%Accept.pressed.connect(_ask_accept)
	%ConfirmAccept.pressed.connect(_confirm_accept)
	%ConfirmCancel.pressed.connect(_cancel_confirm)
	%Counter.pressed.connect(_respond.bind(&"counter"))
	%Reject.pressed.connect(_respond.bind(&"reject"))
	%RackAction.pressed.connect(_rack_action)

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
	var relation := s.peer_claims.relation(well)
	%State.text = GovernmentPeerService.relation_label(relation)
	var disputed := not s.peer_claims.civilian_dispute_parties(s,well).is_empty()
	var item := s.peer_claims.current(well)
	var region := s.governance.region(well)
	var old_term := relation==GovernmentPeerService.Relation.LOCAL_DISPUTE and item and region and item.term!=region.term
	%CivilStanding.visible = (relation!=GovernmentPeerService.Relation.LOCAL_DISPUTE and disputed) or old_term
	%CivilStanding.text = "这条争议属于旧任期，不自动限制新任期的公域援助。" if old_term else 		"原民事争议仍未解决：未签署的会谈不会开启新一轮公域援助。"
	var active := item!=null and item.active()
	var invitation := active and item.kind==PeerClaim.Kind.INVITE
	var signature := "%d/%d" % [item.id,item.revision] if item else ""
	if signature != _shown_case:
		_shown_case = signature
		_confirming = false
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
	var invitation := active and item.kind==PeerClaim.Kind.INVITE
	%Authorize.visible = not qualified and party!=&""
	%Authorize.disabled = s.reputation.rating(party,&"player")<12 \
		or not s.peer_claims.conflicting_party(s,party).is_empty()
	%Revoke.visible = s.peer_claims.can_revoke_mandate(s,party)
	%Claim.visible = qualified and r.holder!=party \
		and (not active or (invitation and item.awaiting==party))
	%Invite.visible = not active and qualified and r.holder==party
	var pair := s.peer_claims.available_pair(s,_well)
	var other := (pair[1] if pair[0]==party else pair[0]) if pair.size()==2 else &""
	%Mediate.visible = not active and qualified and s.peer_claims.can_mediate_civilian_dispute(s,_well,party,other)
	%Pact.visible = not active and qualified and stage==GovernmentPeerService.Relation.SETTLED
	%Pact.text = "提出港务合作（各 %d Cr）" % GovernmentPeerService.PACT_SHARE
	_submit_preview(s,party,other,item,active,invitation,r)
	var can_reply := active and qualified and item.awaiting==party and not s.peer_claims.is_rack_case(item)
	%Accept.visible = can_reply and not invitation and not _confirming
	%ConfirmBox.visible = can_reply and not invitation and _confirming
	%Counter.visible = can_reply and not invitation and not _confirming and item.kind==PeerClaim.Kind.CLAIM
	%Counter.disabled = can_reply and item.revision>=5
	%Reject.visible = can_reply and not _confirming
	%Terms.visible = %Claim.visible or %Counter.visible
	if _confirming and can_reply and not invitation:
		_show_accept_terms(s,item)
	var conflict := s.peer_claims.conflicting_party(s,party)
	%Rights.text = ("同一人不能为双方签署；请先撤回另一方联络权。" if not conflict.is_empty()
		else ("本方有本案有效联络权" if qualified else "可凭至少 +12 的本地具名履约信誉申请民事联络权。"))

	var history: PackedStringArray = []
	for past: PeerClaim in s.peer_claims.cases:
		if past.well!=_well: continue
		if history.size()>=5: break
		history.append("#%03d %s · %s ↔ %s · %s · 任期 %d" % [past.id,past.label(),
			s.governance.polity_name(s,past.claimant),s.governance.polity_name(s,past.counterpart),
			past.status_label(),past.term])
	%History.text = "历史案卷（只读）\n" + ("\n".join(history) if not history.is_empty() else "暂无")
	_rack_choices(s,party,item)


func _rack_choices(s: UniverseState, party: StringName, item: PeerClaim) -> void:
	_rack_intent = &""
	%RackCard.visible = _well==PublicForgeRefit.WELL and party==PublicForgeRefit.GOVERNMENT
	if not %RackCard.visible: return
	var service := s.peer_claims
	var dossier := service.rack_liaison
	_rack_ref = s.forge_refit.project_ref()
	%RackRecord.text = "民用堆架 #%d · 任期 %d" % [s.forge_refit.serial,s.forge_refit.term] if s.forge_refit.serial>0 else "尚无公用堆架项目"
	%RackAction.hide()
	var signer := PersonDirectory.title(s,String(PublicForgeRefit.SIGNER))
	var r := s.governance.region(_well)
	var government := s.governance.governments.get(party) as GovernmentState
	if dossier.phase!=RackLiaison.Phase.NONE:
		%RackSigner.text = "案卷审签人：%s · 第 %d 任期" % [signer,dossier.term]
	elif r and r.holder==party and government and government.leader==PublicForgeRefit.SIGNER:
		%RackSigner.text = "受理：%s · 赤铁自治政府" % signer
	else:
		%RackSigner.text = "原项目审签主体当前不受理"
	match dossier.phase:
		RackLiaison.Phase.REVIEW:
			%RackStatus.text = "已报送公用堆架验收凭据 · 第 %d 周期审签" % (dossier.filed+RackLiaison.REVIEW_TICKS)
			return
		RackLiaison.Phase.DENIED:
			%RackStatus.text = "审签未通过：本人收据、管辖或该任期条件已失效。"
			return
		RackLiaison.Phase.ISSUED:
			if not service.rack_active(s,_well,party):
				%RackStatus.text = "已失效：不再满足原期权限。原记录仍在。"
				return
			if dossier.referral>0:
				%RackStatus.text = "已转送原听证案 #%d 至零补偿调停案 #%d。" % [dossier.hearing,dossier.referral]
			elif service.can_refer_rack(s,_well,party,item):
				%RackStatus.text = "听证案 #%d 尚未签署，可登记意见并转送零补偿调停。" % item.id
				_rack_case_id = item.id
				_rack_case_revision = item.revision
				_rack_intent = &"refer"
				%RackAction.text = "登记意见并转送调停"
			elif service.can_convene_rack(s,_well,party):
				%RackStatus.text = "本任期联络权获签。只可召集一次本区听证。"
				_rack_intent = &"convene"
				%RackAction.text = "召集本区公开听证"
			elif dossier.hearing==0:
				%RackStatus.text = "联络权已获签；等待对方有独立预算且本区没有待决案件。"
			else:
				%RackStatus.text = "本期听证案 #%d 不再接受转送；未另开新案。" % dossier.hearing
		_:
			_rack_proof = service.rack_offer(s,_well,party)
			if not _rack_proof.is_empty():
				%RackStatus.text = "公共堆架已验收，你是这张材料凭据的受领人；可提交独立审签。"
				_rack_intent = &"apply"
				%RackAction.text = "以完工项目申请本区联络"
			else:
				%RackStatus.text = "需本任期正式完工，以及可核对的本人材料凭据。申报、现货或在建均不足。"
	%RackAction.visible = not _rack_intent.is_empty()


func _rack_action() -> void:
	if not _state: return
	var s := _state
	var party := _principal()
	var result: Dictionary
	match _rack_intent:
		&"apply": result = s.peer_claims.apply_rack_liaison(s,&"player",_well,party,_rack_ref,_rack_proof)
		&"convene": result = s.peer_claims.convene_rack(s,&"player",_well,party,_rack_ref)
		&"refer": result = s.peer_claims.refer_rack(s,&"player",_well,party,_rack_case_id,_rack_case_revision)
		_: return
	%Feedback.text = result.reason


func _submit_preview(s: UniverseState, party: StringName, other: StringName, item: PeerClaim,
		active: bool, invitation: bool, region: RegionalState) -> void:
	var lines := PackedStringArray()
	if %Claim.visible:
		var payer := s.peer_claims.capital_account(s,party)
		lines.append("提交前：%s 将向现任 %s 发出移交主张。付款账户 %s；补偿 %d Cr。NPC 第 %d 周期答复：达到 %d Cr 自动接受并进入签署结算，达到 %d Cr 可还价到 %d Cr，否则拒绝。提交时不扣款、不改治权、产权或运营权。" % [
			s.governance.polity_name(s,party),s.governance.polity_name(s,region.holder),payer,
			int(%Fee.value),GovernmentPeerService.ANSWER_DELAY,GovernmentPeerService.MIN_ACCEPT,
			GovernmentPeerService.MIN_COUNTER,GovernmentPeerService.MIN_ACCEPT])
	if %Invite.visible:
		lines.append("邀请前：现任 %s 只向 %s 发出请求。对方第 %d 周期独立决定是否提出 %d Cr 条件；邀请不生成主张、不授权、不扣款。" % [
			s.governance.polity_name(s,party),s.governance.polity_name(s,other),
			GovernmentPeerService.ANSWER_DELAY,GovernmentPeerService.MIN_ACCEPT])
	if %Mediate.visible:
		lines.append("调停前：零补偿；接受后只撤下当前局部争议，不移交治权、产权或运营权。")
	if %Pact.visible:
		lines.append("合作前：双方首府账户各向 %s 支付 %d Cr；签署后不转移治权、产权或运营权。" % [
			region.treasury,GovernmentPeerService.PACT_SHARE])
	if active and not invitation and item and item.awaiting==party:
		lines.append("答复前：拒绝只登记局部争议；还价使旧条款失效；同意仍须在独立确认框核对治权去向、付款账户和金额。")
	%SubmitPreview.visible = not lines.is_empty()
	%SubmitPreview.text = "\n".join(lines)


func _show_accept_terms(s: UniverseState,item: PeerClaim) -> void:
	var region := s.governance.region(_well)
	var left := s.governance.governments.get(item.claimant) as GovernmentState
	var right := s.governance.governments.get(item.counterpart) as GovernmentState
	var left_region := s.governance.region(left.capital) if left else null
	var right_region := s.governance.region(right.capital) if right else null
	match item.kind:
		PeerClaim.Kind.CLAIM:
			%ConfirmText.text = "确认前请核对：治权将由 %s 移交给 %s。\n付款：%s 首府金库（%s）支付补偿 %d Cr 至 %s 首府金库（%s）。\n站点运营方、产权、股份与其他辖区不变；确认后立即生效且只可执行一次。" % [
				s.governance.polity_name(s,region.holder),s.governance.polity_name(s,item.claimant),
				s.governance.polity_name(s,item.claimant),left_region.treasury if left_region else "—",
				item.amount,s.governance.polity_name(s,region.holder),
				right_region.treasury if right_region else "—"]
		PeerClaim.Kind.PACT:
			%ConfirmText.text = "确认前请核对：双方首府金库各支付 %d Cr 至试点地方金库（%s），合计 %d Cr。\n不转移治权、产权或站点运营权；确认后立即生效且只可执行一次。" % [
				GovernmentPeerService.PACT_SHARE,region.treasury,GovernmentPeerService.PACT_SHARE*2]
		PeerClaim.Kind.MEDIATION:
			%ConfirmText.text = "确认前请核对：接受零补偿调停并撤下当前局部争议，不移交治权、不支付补偿或托管资金；确认后立即生效且只可执行一次。"
		_:
			%ConfirmText.text = "确认前请核对本项条款；确认后立即生效且只可执行一次。"

func _ask_accept() -> void:
	var item := _state.peer_claims.current(_well)
	if not item or not item.active() or item.kind==PeerClaim.Kind.INVITE: return
	_confirming = true
	%Feedback.text = "尚未移交或付款，请核对下方签署后果。"
	_choices()

func _confirm_accept() -> void:
	if not _confirming: return
	_confirming = false
	_respond(&"accept")

func _cancel_confirm() -> void:
	_confirming = false
	%Feedback.text = "已取消签署，未移交或付款。"
	_choices()

func _authorize() -> void:
	%Feedback.text = _state.peer_claims.authorize(_state,&"player",_principal()).reason


func _revoke() -> void:
	%Feedback.text = _state.peer_claims.revoke_mandate(_state,&"player",_principal()).reason

func _file(kind: int) -> void:
	%Feedback.text = _state.peer_claims.propose(_state,&"player",_principal(),_well,kind,int(%Fee.value)).reason

func _invite() -> void:
	%Feedback.text = _state.peer_claims.invite(_state,&"player",_well).reason

func _respond(action: StringName) -> void:
	var item := _state.peer_claims.current(_well)
	if not item: return
	_confirming = false
	%Feedback.text = _state.peer_claims.respond(_state,&"player",_well,item.id,item.revision,action,int(%Fee.value)).reason
	_choices()
