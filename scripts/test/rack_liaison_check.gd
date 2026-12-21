extends "res://scripts/test/refit_handoff_check.gd"

func _run() -> void:
	RpgSession.set_process(false)
	var mode := OS.get_environment("VOYAGER_RACK_LIAISON")
	for seed: int in DEFAULT_SEEDS:
		match mode:
			"write": await _play_to_claim(seed)
			"apply": await _apply_at_completion(seed)
			"hear": await _hold_hearing(seed)
			"refer": await _refer_or_expire(seed)
			"reopen": await _reopen_decision(seed)
			"legacy": await _legacy_qualified_document(seed)
			_: check(false,"须明确本次联络验收的进程阶段")
		_close()
		if current_scene: current_scene.queue_free()
		await process_frame
	done("rack_liaison/"+mode)

func _apply_at_completion(seed: int) -> void:
	var s := await _reload("pending",seed)
	if not s: return
	var desk := await _peer()
	if not desk: return
	var p := s.forge_refit
	var peer := s.peer_claims
	var stake := _rights_facts(s)
	if p.phase==PublicForgeRefit.Phase.BUILDING:
		check(peer.rack_offer(s,PILOT_WELL,HANDOFF_R).is_empty() and not desk.get_node("%RackAction").visible
			and not peer.apply_rack_liaison(s,&"player",PILOT_WELL,HANDOFF_R,p.project_ref(),[1,2,3]).ok,
			"已收材料款而未完工，既无申请控件也无后门授权")
		advance(s,p.finish_at-s.clock.cycle)
	var actual := p.liaison_evidence(s)
	check(p.phase==PublicForgeRefit.Phase.COMPLETE and p.capacity(s)==22 and actual.size()==3
		and _rights_facts(s)==stake and not s.peer_claims.qualified(s,HANDOFF_R)
		and not s.peer_claims.qualified(s,HANDOFF_L) and s.supply.procurement_seller==&"stlg",
		"已由实际有预算的工程完工取得三张关联票；无资格赠送或占走双潮订单")
	if actual.size()!=3: return
	var civil_before := s.ledger.sequence
	check(not peer.apply_rack_liaison(s,&"someone_else",PILOT_WELL,HANDOFF_R,p.project_ref(),actual).ok
		and not peer.apply_rack_liaison(s,&"player",&"twin_tide",HANDOFF_R,p.project_ref(),actual).ok
		and not peer.apply_rack_liaison(s,&"player",PILOT_WELL,HANDOFF_L,p.project_ref(),actual).ok
		and not peer.apply_rack_liaison(s,&"player",PILOT_WELL,HANDOFF_R,p.project_ref()+"/other",actual).ok
		and s.ledger.sequence==civil_before and peer.rack_liaison.phase==RackLiaison.Phase.NONE,
		"他人、他区、对方政府或他项工程不可凭真票签到本地权")
	if seed==47:
		var model: UniverseState = RpgSaveStore.from_snapshot(RpgSaveStore.snapshot(s).data).state
		var malformed := _journal(model,"player",p.receipt.reference)
		if malformed.size()==1: malformed[0].actor = "administration_qiming_civil"
		check(malformed.size()==1 and model.forge_refit.liaison_evidence(model).is_empty()
			and not model.peer_claims.apply_rack_liaison(model,&"player",PILOT_WELL,HANDOFF_R,p.project_ref(),actual).ok,
			"独立对照：篡假个人材料凭据的签署人时，不采纳历史收据")
	var button := desk.get_node("%RackAction") as Button
	check(button.visible and button.text.contains("申请") and desk.get_node("%RackSigner").text.contains("闻铸"),
		"实际地方政府工作台列别现任签署人和明确手动申请")
	button.pressed.emit()
	var letter := peer.rack_liaison
	check(letter.phase==RackLiaison.Phase.REVIEW and letter.evidence==actual and letter.signer==PublicForgeRefit.SIGNER
		and letter.person==&"player" and letter.term==p.term and s.ledger.sequence==civil_before,
		"签名申请进入等待，不动预算，也不自动签发")
	check(not peer.rack_active(s,PILOT_WELL,HANDOFF_R) and not peer.convene_rack(s,&"player",PILOT_WELL,HANDOFF_R,p.project_ref()).ok
		and not peer.apply_rack_liaison(s,&"player",PILOT_WELL,HANDOFF_R,p.project_ref(),actual).ok,
		"待审批未获权且重复申请无效")
	print("R30 OPEN seed=",seed," at=",s.clock.cycle," evidence=",actual," project=",letter.project," authority=",letter.authority," signer=",letter.signer," term=",letter.term)
	check(RpgSession.save_game(_save_name("liaison_applied",seed)).ok,"通过正常现场保存待审案卷")

func _hold_hearing(seed: int) -> void:
	var s := await _reload("liaison_applied",seed)
	if not s: return
	var desk := await _peer()
	if not desk: return
	var peer := s.peer_claims
	var letter := peer.rack_liaison
	check(letter.phase==RackLiaison.Phase.REVIEW and not peer.rack_active(s,PILOT_WELL,HANDOFF_R),
		"新进程恢复待审，而不是恢复时直接授权")
	var wait := letter.filed+RackLiaison.REVIEW_TICKS-s.clock.cycle
	if wait>0: advance(s,wait)
	check(letter.phase==RackLiaison.Phase.ISSUED and letter.reviewed>=letter.filed+RackLiaison.REVIEW_TICKS
		and peer.rack_active(s,PILOT_WELL,HANDOFF_R) and not peer.rack_active(s,&"twin_tide",HANDOFF_R)
		and not peer.rack_active(s,PILOT_WELL,HANDOFF_L) and peer.mandates.is_empty()
		and not s.civic_affairs.can_represent(s,HANDOFF_R) and s.reputation.rating(HANDOFF_R,&"player")==0,
		"实际获得听证权限，而非机关、公域代表、跨区权或声望奖励")
	var original := _rights_facts(s)
	var ledger_before := s.ledger.sequence
	var button := desk.get_node("%RackAction") as Button
	check(button.visible and button.text.contains("召集") and not desk.get_node("%Accept").visible
		and not desk.get_node("%Counter").visible and not desk.get_node("%Reject").visible
		and not desk.get_node("%Pact").visible and not s.governance.can_manage(s,s.governance.region(PILOT_WELL)),
		"局部听证界面绝不出现主权和拨款动作")
	button.pressed.emit()
	var hearing := peer.current(PILOT_WELL)
	check(hearing and hearing.id==letter.hearing and hearing.claimant==HANDOFF_L and hearing.counterpart==HANDOFF_R
		and hearing.amount==180 and hearing.awaiting==HANDOFF_R and hearing.player_signatory==HANDOFF_R
		and hearing.status==PeerClaim.Status.FILED and s.ledger.sequence==ledger_before and original==_rights_facts(s),
		"本区真的提请听证，对方拿出已具备预算的条款，但是没有批准、移交或扣款")
	if not hearing or letter.hearing!=hearing.id: return
	check(not peer.convene_rack(s,&"player",PILOT_WELL,HANDOFF_R,letter.project).ok
		and not peer.refer_rack(s,&"player",PILOT_WELL,HANDOFF_R,hearing.id,hearing.revision+1).ok
		and not peer.refer_rack(s,&"player",&"twin_tide",HANDOFF_R,hearing.id,hearing.revision).ok,
		"重复召集、错案版本或某个他区都不获转送权")
	print("R30 HEAR seed=",seed," case=",hearing.case_ref()," issuer=",letter.signer," sponsor=",hearing.claimant," local=",hearing.counterpart," term=",letter.term)
	check(RpgSession.save_game(_save_name("liaison_hearing",seed)).ok,"实际保存未签署听证")

func _refer_or_expire(seed: int) -> void:
	var s := await _reload("liaison_hearing",seed)
	if not s: return
	var desk := await _peer()
	if not desk: return
	var peer := s.peer_claims
	var old := peer.current(PILOT_WELL)
	var dossier := peer.rack_liaison
	var rights := _rights_facts(s)
	check(old and old.id==dossier.hearing and old.active() and peer.rack_active(s,PILOT_WELL,HANDOFF_R),
		"有效案卷的未签署条件在第二次独立恢复中仍正确识别")
	if not old: return
	var before := s.ledger.sequence
	for reply in [&"accept",&"reject",&"counter"]:
		check(not peer.respond(s,&"player",PILOT_WELL,old.id,old.revision,reply,180).ok,
			"有限联络无法代签、驳回或还价原治权方案")
	check(s.ledger.sequence==before and rights==_rights_facts(s),"拒绝越权提交时账本和责任主体完全没变化")
	advance(s,old.answer_at-s.clock.cycle)
	check(old.active() and old.awaiting==HANDOFF_R and not _has_case_payments(s,old.case_ref()),
		"经过一般 NPC 回应时点后依然未签署；不得自动代玩家接受")
	if seed==131:
		_stale_hearing(s,old)
	if seed==56:
		advance(s,old.deadline-s.clock.cycle)
		check(old.status==PeerClaim.Status.EXPIRED and peer.relation(PILOT_WELL)==GovernmentPeerService.Relation.ORDINARY
			and rights==_rights_facts(s) and not _has_case_payments(s,old.case_ref())
			and not peer.convene_rack(s,&"player",PILOT_WELL,HANDOFF_R,dossier.project).ok,
			"常态放任到期无移交、不造争议，也不能用同一案卷刷听证")
	else:
		var button := desk.get_node("%RackAction") as Button
		check(button.visible and button.text.contains("转送") and not desk.get_node("%Reject").visible,
			"真实平板只有登记意见并转送，无隐藏主权按钮")
		var original_revision := old.revision
		button.pressed.emit()
		var follow := peer.current(PILOT_WELL)
		check(old.status==PeerClaim.Status.SUPERSEDED and old.note.contains("未获批准或驳回")
			and follow!=null and follow.id==dossier.referral and follow.id!=old.id
			and follow.kind==PeerClaim.Kind.MEDIATION and follow.amount==0 and follow.awaiting==HANDOFF_L,
			"原请求未批准或驳回，真实转走后另开零补偿调停")
		if not follow or follow.id!=dossier.referral: return
		check(not peer.refer_rack(s,&"player",PILOT_WELL,HANDOFF_R,old.id,original_revision).ok
			and not peer.refer_rack(s,&"player",PILOT_WELL,HANDOFF_L,old.id,original_revision).ok
			and peer.current(PILOT_WELL)==follow,
			"精确重放同一原提案、当事方和旧版本不能重复，另一当事方也不能冒用")
		advance(s,follow.answer_at-s.clock.cycle)
		check(follow.status==PeerClaim.Status.AGREED and peer.relation(PILOT_WELL)==GovernmentPeerService.Relation.ORDINARY
			and not _has_case_payments(s,old.case_ref()) and not _has_case_payments(s,follow.case_ref())
			and rights==_rights_facts(s),"真实对方确认非转让调停；不自动开启港务合作，权、钱及开放采购不变")
		if seed==47:
			var saved := RpgSaveStore.snapshot(s)
			var broken := RpgSaveStore.from_snapshot(saved.data)
			check(broken.ok,"案卷含原编号与零付款终态，可用正式格式重开")
			if broken.ok:
				var forged: Dictionary = RpgSaveStore.snapshot(s).data
				forged.state.fields.peer_claims.fields.rack_liaison.fields.term += 1
				check(not RpgSaveStore.from_snapshot(forged).ok,"案卷含未来或错配任期时拒绝该存档")
				_retained_proof_controls(s)
	print("R30 OUTCOME seed=",seed," case=",old.case_ref()," old_status=",old.status," referral=",dossier.referral,
		" region=",s.governance.region(PILOT_WELL).holder," term=",dossier.term)
	check(RpgSession.save_game(_save_name("liaison_done",seed)).ok,"存下正式终态，不虚构付款/转让")

func _retained_proof_controls(s: UniverseState) -> void:
	var reference := RpgSaveStore.snapshot(s)
	var wrong: Dictionary = RpgSaveStore.snapshot(s).data
	wrong.state.fields.peer_claims.fields.rack_liaison.fields.evidence[1] += 1
	var wrong_result := RpgSaveStore.from_snapshot(wrong)
	check(not wrong_result.ok and wrong_result.reason.contains("联络案卷"),"仍保存原件时拒绝虽有序但错录的材料票号")
	for change in ["ref","actor","amount","missing"]:
		var copy: UniverseState = RpgSaveStore.from_snapshot(reference.data).state
		var rows := copy.ledger.journal.history("player")
		for i in rows.size():
			if rows[i].ref!=copy.forge_refit.receipt.reference: continue
			match change:
				"ref": rows[i].ref = "其他地方的凭条"
				"actor": rows[i].actor = "administration_qiming_civil"
				"amount":
					rows[i].amount += 1
					rows[i].delta += 1
				"missing": rows.remove_at(i)
			break
		var rejected := RpgSaveStore.from_snapshot(RpgSaveStore.snapshot(copy).data)
		check(not rejected.ok and rejected.reason.contains("联络案卷"),
			"原收款流水还在保存窗口时，不容错 " + change)

	# Serial control in the ordinary economy: let genuinely posted transactions
	# evict the older fiscal rows instead of editing, deleting or filling the history.
	var aged: UniverseState = RpgSaveStore.from_snapshot(reference.data).state
	var ledger_ids := aged.peer_claims.rack_liaison.evidence
	var started := aged.clock.cycle
	var retired := 0
	var accounts := [PublicForgeRefit.TREASURY,"player",String(PublicForgeRefit.OPERATOR)]
	for i in 120:
		advance(aged,10)
		for j in accounts.size():
			var rows := aged.ledger.journal.history(accounts[j])
			if rows.size()==FundsJournal.ACCOUNT_LIMIT and int(rows.back().seq)>ledger_ids[j]:
				retired |= (1 << j)
		if (retired & 5)==5: break
	check(retired>0 and aged.forge_refit.liaison_evidence(aged).is_empty()
		and not aged.forge_refit.retained_liaison_evidence(aged,ledger_ids,false),
		"自然流水真正覆盖部分旧凭条；没有原件不能再作新审签")
	var archived := RpgSaveStore.from_snapshot(RpgSaveStore.snapshot(aged).data)
	check(archived.ok and archived.state.peer_claims.rack_active(archived.state,PILOT_WELL,HANDOFF_R)
		and not archived.state.peer_claims.can_convene_rack(archived.state,PILOT_WELL,HANDOFF_R),
		"正常滚动淘汰后保留真实签发和同任期已办结事实，不过期重发")
	print("R30 AGING start=",started," end=",aged.clock.cycle," retired_mask=",retired," original=",ledger_ids)


func _stale_hearing(s: UniverseState, old: PeerClaim) -> void:
	for kind in ["term","signer","holder","revocation"]:
		var copy: UniverseState = RpgSaveStore.from_snapshot(RpgSaveStore.snapshot(s).data).state
		var r := copy.governance.region(PILOT_WELL)
		match kind:
			"term": r.term += 1
			"signer": copy.governance.governments[HANDOFF_R].leader = &"office_applicant_2"
			"holder": r.holder = HANDOFF_L
			"revocation":
				copy.reputation.record(copy,HANDOFF_R,&"player",-18,"隔离对照：本地既有承接资格丧失","rack_liaison/probe_revocation")
		var authorized_holder := r.holder
		var state := copy.peer_claims
		var stamp := state.rack_liaison
		var replaced := state.current(PILOT_WELL)
		var elsewhere := state.current(&"twin_tide")
		var elsewhere_relation := state.relation(&"twin_tide")
		var treasury := copy.ledger.sequence
		check(not state.rack_active(copy,PILOT_WELL,HANDOFF_R) and not state.rack_active(copy,&"twin_tide",HANDOFF_R)
			and not state.refer_rack(copy,&"player",PILOT_WELL,HANDOFF_R,old.id,old.revision).ok
			and not state.convene_rack(copy,&"player",PILOT_WELL,HANDOFF_R,stamp.project).ok,
			"隔离对照 " + kind + "：本人旧案失权；他区也没有误授")
		state.advance(copy)
		check(replaced.status==PeerClaim.Status.SUPERSEDED and copy.ledger.sequence==treasury
			and r.holder==authorized_holder and not _has_case_payments(copy,old.case_ref())
			and state.current(&"twin_tide")==elsewhere and state.relation(&"twin_tide")==elsewhere_relation,
			"活跃旧案失权撤下，无回退自行接受、资金变化或他区结案")

func _reopen_decision(seed: int) -> void:
	var s := await _reload("liaison_done",seed)
	if not s: return
	var letter := s.peer_claims.rack_liaison
	var case := s.peer_claims.current(PILOT_WELL)
	var expected_status := PeerClaim.Status.EXPIRED if seed==56 else PeerClaim.Status.AGREED
	check(letter.phase==RackLiaison.Phase.ISSUED and letter.hearing>0 and case and not case.active()
		and case.status==expected_status and s.peer_claims.relation(PILOT_WELL)==GovernmentPeerService.Relation.ORDINARY
		and s.governance.region(PILOT_WELL).holder==HANDOFF_R
		and not _has_case_payments(s,case.case_ref()) and s.reputation.rating(HANDOFF_R,&"player")==0,
		"第四次进程际读档保留同一案卷与真实结局，不重放权力、付款或评分")
	check(not s.peer_claims.convene_rack(s,&"player",PILOT_WELL,HANDOFF_R,letter.project).ok
		and not s.peer_claims.apply_rack_liaison(s,&"player",PILOT_WELL,HANDOFF_R,letter.project,letter.evidence).ok
		and same_accounts(s),"旧完工证和旧案号不可再次发放或起案")

func _legacy_qualified_document(seed: int) -> void:
	var path := OS.get_environment("VOYAGER_RACK_LEGACY_DIR").path_join("refit_handoff_natural_complete_%d.sav" % seed)
	var digest := FileAccess.get_sha256(path)
	var read := RpgSession.continue_saved_game(path)
	check(read.ok and read.migrated_from==RpgSaveStore.PUBLIC_RACK_VERSION and FileAccess.get_sha256(path)==digest,
		"真正上一发布版正常完工档无损迁移，无改写旧档")
	if not read.ok: return
	await _frames()
	var s := RpgSession.state
	check(s.forge_refit.phase==PublicForgeRefit.Phase.COMPLETE and s.forge_refit.liaison_evidence(s).size()==3
		and s.peer_claims.rack_liaison.phase==RackLiaison.Phase.NONE and not s.peer_claims.rack_active(s,PILOT_WELL,HANDOFF_R),
		"旧账证存在，但读取不会替本人申请或自动生成联络权")

func _reload(slot: String,seed: int) -> UniverseState:
	var read := RpgSession.continue_saved_game(_save_name(slot,seed))
	check(read.ok,"原始平板场景按同一盘上档案重开 "+slot)
	if not read.ok: return null
	await _frames()
	return RpgSession.state

func _peer() -> GovernmentPeerDesk:
	var pilot := await _open_government()
	if not pilot: return null
	var dash := _tablet().get_active_app_node() as RegionalDashboard
	var desk := dash.get_node("%PeerDesk") as GovernmentPeerDesk if dash else null
	check(desk!=null and desk.visible,"真实琥珀炉政府界面存在双边工作台")
	if not desk: return null
	var principal := desk.get_node("%Principal") as OptionButton
	for i in principal.item_count:
		if principal.get_item_metadata(i)==HANDOFF_R:
			principal.select(i)
			principal.item_selected.emit(i)
			return desk
	check(false,"本地当前政府不存在于可见列表")
	return null

func _rights_facts(s: UniverseState) -> Array:
	var r := s.governance.region(PILOT_WELL)
	return [r.holder,r.term,r.treasury,s.get_station_operator(FORGE),s.facilities.titles[FORGE].owner,
		s.supply.procurement,s.supply.procurement_seller,
		s.supply.procurement_receipt.duplicate(),s.reputation.rating(HANDOFF_L,&"player"),
		s.reputation.rating(HANDOFF_R,&"player"),s.reputation.rating(HANDOFF_R,HANDOFF_L),s.reputation.rating(HANDOFF_L,HANDOFF_R)]

func _has_case_payments(s: UniverseState,ref: String) -> bool:
	for account in ["treasury:qiming_hub","treasury:red_iron_belt",PublicForgeRefit.TREASURY,"player"]:
		if not _journal(s,account,ref).is_empty(): return true
	return false
