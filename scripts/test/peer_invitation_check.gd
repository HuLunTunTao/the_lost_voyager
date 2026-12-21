extends "res://scripts/test/governance_test_kit.gd"

const WELL := &"amber_forge"
const LEFT := &"qiming_civil"
const RIGHT := &"iron_civil"


func _run() -> void:
	await _desk_invitation()
	_expired_invitation()
	done("peer_invitation")


func _choose(desk: GovernmentPeerDesk, gov: StringName) -> void:
	var picker := desk.get_node("%Principal") as OptionButton
	for index in picker.item_count:
		if picker.get_item_metadata(index) == gov:
			picker.select(index)
			picker.item_selected.emit(index)
			return


func _desk_invitation() -> void:
	var s := UniverseState.create_new()
	var service := s.peer_claims
	s.governance.governments[RIGHT].leader = &"player"
	var region := s.governance.region(WELL)
	var left := s.governance.region(s.governance.governments[LEFT].capital) as RegionalState
	s.ledger.external(left.treasury, 500, "测试受邀政府可用预算")
	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s)
	root.add_child(shell)
	await process_frame
	var request := TabletOpenRequest.new(&"governance", &"link", String(WELL))
	request.well_id = WELL
	shell._navigate(request)
	await process_frame
	var dash := shell.get_active_app_node() as RegionalDashboard
	var desk := dash.get_node("%PeerDesk") as GovernmentPeerDesk if dash else null
	check(desk != null and desk.visible, "真实双边工作台可发起邀请")
	if not desk:
		return
	_choose(desk, RIGHT)
	var preview := String(desk.get_node("%SubmitPreview").text)
	check((desk.get_node("%SubmitPreview") as Control).is_visible_in_tree()
		and preview.contains("不生成主张") and preview.contains("不授权")
		and preview.contains(str(GovernmentPeerService.MIN_ACCEPT)),
		"邀请前明确只发请求、对方独立提条件且不授权")
	var before_seq := s.ledger.sequence
	(desk.get_node("%Invite") as Button).pressed.emit()
	var invite := service.current(WELL)
	check(invite != null and invite.kind == PeerClaim.Kind.INVITE and invite.active()
		and invite.claimant == RIGHT and invite.counterpart == LEFT and invite.awaiting == LEFT
		and invite.amount == 0 and s.ledger.sequence == before_seq
		and service.relation(WELL) == GovernmentPeerService.Relation.ORDINARY,
		"邀请只是请求对方独立提出条件，未生成对方名义主张、未立案争议、未扣款")
	check(not (desk.get_node("%Accept") as Button).visible
		and not (desk.get_node("%Reject") as Button).visible
		and not (desk.get_node("%Claim") as Button).visible,
		"发出邀请的现任方没有一键同意或代对方提交入口")
	var snap := RpgSaveStore.snapshot(s)
	var decoded := RpgSaveStore.from_snapshot(bytes_to_var(var_to_bytes(snap.data)))
	check(decoded.ok and decoded.state.peer_claims.current(WELL).kind == PeerClaim.Kind.INVITE,
		"待答复邀请可正常存档和读回")
	advance(s, 2)
	var claim: PeerClaim = service.current(WELL)
	var paid := _paid(s, invite.case_ref(), left, region) \
		or (claim != null and _paid(s, claim.case_ref(), left, region))
	check(claim != null and claim.kind == PeerClaim.Kind.CLAIM and claim.active()
		and claim.claimant == LEFT and claim.counterpart == RIGHT and claim.awaiting == RIGHT
		and claim.amount == GovernmentPeerService.MIN_ACCEPT
		and invite.status == PeerClaim.Status.SUPERSEDED
		and region.holder == RIGHT and region.term == 1 and not paid,
		"受邀方独立提出正式条款后才形成待签主张，仍未移交或付款")
	check((desk.get_node("%Accept") as Button).visible,
		"正式主张形成后现任方看到独立答复入口")
	shell.restore_time()
	shell.queue_free()
	await process_frame


func _expired_invitation() -> void:
	var s := UniverseState.create_new()
	var service := s.peer_claims
	s.governance.governments[RIGHT].leader = &"player"
	var left := s.governance.region(s.governance.governments[LEFT].capital) as RegionalState
	s.ledger.external(left.treasury, 500, "测试受邀政府可用预算")
	check(service.invite(s, &"player", WELL).ok, "正常发出邀请")
	var invite: PeerClaim = service.current(WELL)
	s.ledger.external(left.treasury, -450, "测试受邀预算在答复前失效")
	advance(s, 2)
	check(invite.status == PeerClaim.Status.EXPIRED and service.current(WELL) == invite
		and s.governance.region(WELL).holder == RIGHT
		and service.relation(WELL) == GovernmentPeerService.Relation.ORDINARY
		and not _paid(s, invite.case_ref(), left, s.governance.region(WELL)),
		"受邀方没有足额预算时不产生正式主张或移交")


func _paid(s: UniverseState, ref: String, one: RegionalState, other: RegionalState) -> bool:
	for account in [one.treasury, other.treasury]:
		for row in s.ledger.journal.history(account):
			if row.get("ref", "") == ref:
				return true
	return false
