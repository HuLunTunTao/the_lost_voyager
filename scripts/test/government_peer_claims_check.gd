extends "res://scripts/test/governance_test_kit.gd"

const WELL := &"amber_forge"
const LEFT := &"qiming_civil"
const RIGHT := &"iron_civil"
const SAVE := "user://verification_peer_v3.sav"

func _run() -> void:
	await _migrated_playthrough()
	await _incumbent_reply()
	done("government_peer_claims")

func _tablet(s: UniverseState) -> TabletShell:
	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s)
	root.add_child(shell)
	return shell

func _panel(shell: TabletShell) -> GovernmentPeerDesk:
	var request := TabletOpenRequest.new(&"governance",&"link",String(WELL))
	request.well_id = WELL
	shell._navigate(request)
	await process_frame
	var view := shell.get_active_app_node() as RegionalDashboard
	return view.get_node("%PeerDesk") as GovernmentPeerDesk if view else null

func _choose(desk: GovernmentPeerDesk,gov: StringName) -> void:
	var party := desk.get_node("%Principal") as OptionButton
	for index in party.item_count:
		if party.get_item_metadata(index)==gov:
			party.select(index)
			party.item_selected.emit(index)
			return

func _migrated_playthrough() -> void:
	var path := OS.get_environment("VOYAGER_AUTHENTIC_V2")
	if path.is_empty():
		check(false,"没有过去正式 v2 游戏写出的样本")
		return
	var fingerprint := FileAccess.get_sha256(path)
	var migrated := RpgSaveStore.read(path)
	check(migrated.ok and migrated.get("migrated_from",0)==2 and FileAccess.get_sha256(path)==fingerprint,
		"真正 v2 写盘文件迁移时不改源文件：" + String(migrated.get("reason","")))
	if not migrated.ok: return
	var s: UniverseState = migrated.state
	var r := s.governance.region(WELL)
	var gov := s.peer_claims
	check(s.reputation.rating(LEFT,&"player")>=12 and gov.cases.is_empty() and r.holder==RIGHT,
		"旧档的真实履约信誉保留，双边新数据不冒造关系")
	var zone_operators := {}
	for id in s.markets:
		zone_operators[id] = s.get_station_operator(id)
	var claims_before := s.equity.owners.duplicate(true)
	var initial_terms := r.term
	check(not gov.propose(s,&"player",LEFT,WELL,PeerClaim.Kind.CLAIM,0).ok,"不能无授权借政府名义主张")
	var shell := _tablet(s)
	await process_frame
	var desk := await _panel(shell)
	check(desk and desk.visible,"真实区域治理挂载政府同级工作台")
	if not desk: return
	_choose(desk,LEFT)
	var authorize := desk.get_node("%Authorize") as Button
	check(authorize.visible and not authorize.disabled,"游戏内真实履约可请求限定联络授权")
	authorize.pressed.emit()
	check(gov.qualified(s,LEFT) and not gov.qualified(s,RIGHT),"限定联络不等于充当对手或接管政府")
	var fee := desk.get_node("%Fee") as SpinBox
	fee.value = 0
	(desk.get_node("%Claim") as Button).pressed.emit()
	var first := gov.current(WELL)
	check(first and first.active() and first.counterpart==RIGHT and r.holder==RIGHT,"提出主张不等于移交，明确现任回应")
	if not first: return
	advance(s,2)
	check(first.status==PeerClaim.Status.REJECTED and gov.relation(WELL)==GovernmentPeerService.Relation.LOCAL_DISPUTE
		and r.holder==RIGHT and r.term==initial_terms,"对手拒绝只登记本辖区政治争议，无强制移交")
	check(gov.relation(&"twin_tide")==GovernmentPeerService.Relation.ORDINARY and s.get_station_operator(&"forge_station")==zone_operators[&"forge_station"],
		"政治争议不扩散到其他区或改变工厂运营")
	(desk.get_node("%Mediate") as Button).pressed.emit()
	advance(s,2)
	check(gov.current(WELL).status==PeerClaim.Status.AGREED and gov.relation(WELL)==GovernmentPeerService.Relation.SETTLED
		and r.holder==RIGHT,"双方调停后实际降级，维持现有法定归属")
	var lp := s.governance.region(s.governance.governments[LEFT].capital) as RegionalState
	var rp := s.governance.region(s.governance.governments[RIGHT].capital) as RegionalState
	s.ledger.external(lp.treasury,500,"测试既有政府财力")
	s.ledger.external(rp.treasury,500,"测试既有政府财力")
	(desk.get_node("%Pact") as Button).pressed.emit()
	advance(s,2)
	var pact := gov.current(WELL)
	var rows := s.ledger.journal.history(r.treasury).filter(func(row: Dictionary) -> bool: return row.ref==pact.case_ref())
	check(pact.kind==PeerClaim.Kind.PACT and gov.relation(WELL)==GovernmentPeerService.Relation.COOPERATION
		and rows.size()==2 and rows[0].amount==12 and rows[1].amount==12 and r.holder==RIGHT,
		"双边非战斗合作从两地预算各实付 12，留在当地，不改变治权")
	check(s.reputation.rating(RIGHT,LEFT)>0 and s.reputation.rating(LEFT,RIGHT)>0,"双边同意留下有归因信誉记录")
	fee.value = 100
	(desk.get_node("%Claim") as Button).pressed.emit()
	advance(s,2)
	var counter := gov.current(WELL)
	check(counter.status==PeerClaim.Status.COUNTERED and counter.amount==GovernmentPeerService.MIN_ACCEPT
		and counter.awaiting==LEFT and (desk.get_node("%Accept") as Button).visible,"对方还价，原条件不可直接结算")
	var revisions := counter.revision
	check(not gov.respond(s,&"player",WELL,counter.id,revisions-1,&"accept").ok,"旧协议版本被拒绝")
	check(RpgSaveStore.write(s,SAVE).ok,"将双边还价中间态写盘")
	var file := RpgSaveStore.read(SAVE)
	check(file.ok and file.state.peer_claims.current(WELL).revision==revisions and file.state.peer_claims.qualified(file.state,LEFT),
		"存档保留真实联络权、有效条款和答复顺序")
	shell.restore_time()
	shell.queue_free()
	await process_frame
	if not file.ok: return
	s = file.state
	gov = s.peer_claims
	r = s.governance.region(WELL)
	counter = gov.current(WELL)
	lp = s.governance.region(s.governance.governments[LEFT].capital)
	rp = s.governance.region(s.governance.governments[RIGHT].capital)
	shell = _tablet(s)
	await process_frame
	desk = await _panel(shell)
	_choose(desk,LEFT)
	var left_before := s.ledger.cash(lp.treasury)
	var right_before := s.ledger.cash(rp.treasury)
	(desk.get_node("%Accept") as Button).pressed.emit()
	check(r.holder==RIGHT and r.term==initial_terms and counter.status==PeerClaim.Status.COUNTERED
		and s.ledger.cash(lp.treasury)==left_before and s.ledger.cash(rp.treasury)==right_before
		and (desk.get_node("%ConfirmBox") as Control).is_visible_in_tree()
		and String(desk.get_node("%ConfirmText").text).contains("治权")
		and String(desk.get_node("%ConfirmText").text).contains("不变"),
		"首次同意只预览治权去向、付款账户和权利不变，不立即移交或划款")
	(desk.get_node("%ConfirmAccept") as Button).pressed.emit()
	check(r.holder==LEFT and r.term==initial_terms+1 and r.recognized and r.authority_source==&"government"
		and counter.status==PeerClaim.Status.AGREED,"双方批准后才完成法定政府移交")
	check(s.ledger.cash(lp.treasury)==left_before-counter.amount and s.ledger.cash(rp.treasury)==right_before+counter.amount
		and lp.activity.peer_paid==counter.amount and rp.activity.peer_received==counter.amount,
		"双方资本区真实款项及当期财政对账")
	var no_assets := s.equity.owners==claims_before
	for station in zone_operators:
		no_assets = no_assets and s.get_station_operator(station)==zone_operators[station]
	check(no_assets,"不触碰任何工厂股权、资产或站点运营方")
	var seq := s.ledger.sequence
	check(not gov.respond(s,&"player",WELL,counter.id,revisions,&"accept").ok and seq==s.ledger.sequence
		and same_accounts(s),"重复接受无法再扣款，账本仍守恒")
	check(gov.relation(&"twin_tide")==GovernmentPeerService.Relation.ORDINARY,"合法交接不扩大对峙范围")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE))
	shell.restore_time()
	shell.queue_free()
	await process_frame

func _incumbent_reply() -> void:
	var s := UniverseState.create_new()
	var gov := s.peer_claims
	s.governance.governments[RIGHT].leader = &"player"
	var r := s.governance.region(WELL)
	var left := s.governance.region(s.governance.governments[LEFT].capital) as RegionalState
	s.ledger.external(left.treasury,500,"测试对方可用政府预算")
	var shell := _tablet(s)
	await process_frame
	var desk := await _panel(shell)
	_choose(desk,RIGHT)
	var before_invite := s.ledger.sequence
	(desk.get_node("%Invite") as Button).pressed.emit()
	var invitation := gov.current(WELL)
	check(invitation and invitation.kind==PeerClaim.Kind.INVITE and invitation.active()
		and invitation.awaiting==LEFT and invitation.claimant==RIGHT
		and not (desk.get_node("%Accept") as Button).visible
		and not (desk.get_node("%Reject") as Button).visible
		and s.ledger.sequence==before_invite,
		"邀请只向对方发出请求，不生成对方名义的可收款主张，也不给现任同意按钮")
	advance(s,2)
	var incoming := gov.current(WELL)
	check(incoming and incoming.kind==PeerClaim.Kind.CLAIM and incoming.awaiting==RIGHT
		and incoming.claimant==LEFT and incoming.amount==GovernmentPeerService.MIN_ACCEPT
		and invitation.status==PeerClaim.Status.SUPERSEDED
		and (desk.get_node("%Reject") as Button).visible,
		"受邀方经过独立答复期后才提出自己的正式条件，等待现任决定")
	if incoming:
		(desk.get_node("%Reject") as Button).pressed.emit()
		check(incoming.status==PeerClaim.Status.REJECTED and r.holder==RIGHT and gov.relation(WELL)==GovernmentPeerService.Relation.LOCAL_DISPUTE,
			"守方主动拒绝仍只登记政治争议，不自动移交")
	# Isolate a real revocation between inviting a proposal and any consent.
	var reopened := gov.invite(s,&"player",WELL)
	var pending := gov.current(WELL)
	check(reopened.ok and pending and pending.kind==PeerClaim.Kind.INVITE and pending.active()
		and pending.awaiting==LEFT and pending.player_signatory==RIGHT,
		"拒绝后可依法另发邀请，不把邀请当成对方已经提出的条款")
	if pending and pending.active():
		var prior_term := r.term
		var ref := pending.case_ref()
		s.governance.governments[RIGHT].leader = PersonDirectory.leader(RIGHT)
		advance(s,2)
		var same_case_payment := s.ledger.journal.history(left.treasury).any(
			func(row: Dictionary) -> bool: return row.ref==ref)
		check(pending.status==PeerClaim.Status.SUPERSEDED
			and gov.relation(WELL)==GovernmentPeerService.Relation.LOCAL_DISPUTE
			and r.holder==RIGHT and r.term==prior_term and not same_case_payment,
			"现任代表失去资格，未答复邀请只能失效，不能由 NPC 代签、转账或抹掉既有争议")
		check(same_accounts(s) and not gov.qualified(s,RIGHT), "保持权限撤回及账本真实可核")

	shell.restore_time()
	shell.queue_free()
	await process_frame
