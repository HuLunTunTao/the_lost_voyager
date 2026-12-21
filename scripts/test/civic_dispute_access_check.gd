extends "res://scripts/test/parts_delivery_intent_check.gd"

const RIGHT := &"iron_civil"
const LEFT := &"qiming_civil"
const WELL := PublicForgeRefit.WELL
const PUBLIC := CivilianSupply.CONTRACT_ID
const CASH := CivicAffairs.ESCROW
const STATE := "user://r41-owned-refusal.sav"
const CIVIC_PENDING := "user://r41-owned-counter.sav"
const UNSIGNED := "user://r41-old-unsigned.sav"
const A := GovernmentPeerService.Relation

func _run() -> void:
	RpgSession.set_process(false)
	var step := OS.get_environment("VOYAGER_R41_STEP")
	match step:
		"refuse": await _refuse()
		"counter": await _counter()
		"resolve": await _resolve()
		"old-unsigned": await _older(false)
		"old-paid": await _older(true)
		"old-term": await _old_term()
		_: check(false,"R41 numeric stage")
	_close()
	if current_scene: current_scene.queue_free()
	await process_frame
	done("r41/"+step)


func _scene_desk(scope: StringName) -> RegionalDashboard:
	var shell := _tablet()
	if not shell:
		if current_scene is StationInterior:
			(current_scene as StationInterior)._open_trade_panel()
		elif current_scene is GravityWellGround:
			(current_scene as GravityWellGround).open_tablet(&"governance",false)
		await _frames()
		shell = _tablet()
	if not shell: return null
	var req := TabletOpenRequest.new(&"governance",&"link",String(scope))
	req.well_id=scope
	shell._navigate(req)
	await _frames()
	return shell.get_active_app_node() as RegionalDashboard


func _select_principal(picker: OptionButton, gov: StringName) -> void:
	for i in picker.item_count:
		if picker.get_item_metadata(i)==gov:
			picker.select(i)
			picker.item_selected.emit(i)
			return


func _true_held(s: UniverseState) -> bool:
	return s.supply.procurement==CivilianSupply.Procurement.FULFILLED and s.supply.procurement_seller==&"player" \
		and s.supply.procurement_receipt.get("gross",0)==660 and s.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT)==0 \
		and _journal(s,CivilianSupply.CONTRACT_ACCOUNT,PUBLIC).size()==3


func _scope_facts(s: UniverseState) -> Array:
	var quote := s.governance.quote_sale(s,WELL,200)
	var forge := s.get_station(FORGE)
	return [quote.holder,quote.term,quote.rate,quote.treasury,forge.dockable,s.get_station_operator(FORGE),
		s.facilities.titles[FORGE].owner,s.supply.procurement_seller,s.supply.procurement_receipt.duplicate(true)]


func _rows(s: UniverseState,which: String) -> Array:
	return _journal(s,CASH,which)


func _refuse() -> void:
	var requested := int(OS.get_environment("VOYAGER_R41_SEED"))
	var yard := await _fresh_parts(true) if requested in [0,47] else await _alternate_start(requested)
	if not yard: return
	var s := RpgSession.state
	var spare := s.cargo_qty(PART)-CivilianSupply.CONTRACT_QTY
	(yard._supply.get_node("%Contract") as Button).pressed.emit()
	yard._ticket._confirm_btn.pressed.emit()
	check(_true_held(s) and s.reputation.rating(LEFT,&"player")==12 and s.cargo_qty(PART)==spare,
		"normal actual public procurement pays six and player earns named +12, independent of any remaining stock")
	if not _true_held(s): return
	# County and ordinary market remain usable even when prospective civic authority differs.
	var via := await _dock(FORGE)
	if not via: return
	var region := await _scene_desk(WELL)
	var desk := region.get_node("%PeerDesk") as GovernmentPeerDesk if region else null
	check(desk and desk.is_visible_in_tree(),"normal region desk at Forge available")
	if not desk: return
	_select_principal(desk.get_node("%Principal") as OptionButton,LEFT)
	var grant := desk.get_node("%Authorize") as Button
	check(grant.visible and not grant.disabled,"actual +12 allows only Qiming local representative")
	grant.pressed.emit()
	check(s.peer_claims.qualified(s,LEFT) and not s.peer_claims.qualified(s,RIGHT),"no authorizing either side by proxy or inventing office")
	var before := _scope_facts(s)
	var fee := desk.get_node("%Fee") as SpinBox
	fee.value=0
	(desk.get_node("%Claim") as Button).pressed.emit()
	var proposal := s.peer_claims.current(WELL)
	check(proposal and proposal.active() and proposal.awaiting==RIGHT and proposal.amount==0,
		"real authorized terms sent to independent current government")
	if not proposal: return
	advance(s,2)
	await _frames()
	check(proposal.status==PeerClaim.Status.REJECTED and s.peer_claims.relation(WELL)==A.LOCAL_DISPUTE
		and s.civic_affairs.posture(s)==CivicAffairs.Posture.DISPUTE and _scope_facts(s)==before and _true_held(s),
		"lawful explicit rejection does not handover, amend local tax, or reverse already accepted paid shipment")
	var aid := await _aid()
	if not aid: return
	var button := aid.get_node("%Authorize") as Button
	check(button.visible and not button.disabled,"same named ordinary +12 allows separately requesting aid representative, no sovereign role")
	button.pressed.emit()
	var denied := s.civic_affairs.propose(s,&"player",LEFT,CivicAccord.Grade.COOPERATION,24)
	check(not denied.ok and _rows(s,s.civic_affairs.current.ref()).is_empty() and s.ledger.cash(CASH)==0
		and not (aid.get_node("%Send") as Button).visible,"actual civic aid contract is blocked while underlying dispute explicitly displayed")
	print("R41 REFUSED t=",s.clock.cycle," case=",proposal.case_ref()," role=",s.peer_claims.qualified(s,LEFT),
		" local=",_scope_facts(s)," status=",proposal.status_label()," civil=",s.civic_affairs.posture(s),
		" escrow=",s.ledger.cash(CASH)," reason=",denied.reason)
	check(RpgSession.save_game(STATE).ok and same_accounts(s),"write real refusal with player authority, market, tender and no new public aid")


func _aid() -> CivicAccordDesk:
	var region := await _scene_desk(CivicAffairs.REGION)
	var desk := region.get_node("%CivicAccord") as CivicAccordDesk if region else null
	check(desk and desk.is_visible_in_tree(),"actual public aid agreement panel reachable in the neutral civic-scope view")
	if desk: _select_principal(desk.get_node("%Side") as OptionButton,LEFT)
	return desk


func _counter() -> void:
	var old := RpgSession.continue_saved_game(STATE)
	check(old.ok,"fresh Godot reads genuine prior refusal")
	if not old.ok: return
	await _frames()
	var s := RpgSession.state
	var facts := _scope_facts(s)
	check(s.peer_claims.relation(WELL)==A.LOCAL_DISPUTE and s.civic_affairs.can_represent(s,LEFT) and _true_held(s),
		"fresh process retains actual initial dispute and authorized identity")
	var region := await _scene_desk(WELL)
	var desk := region.get_node("%PeerDesk") as GovernmentPeerDesk if region else null
	check(desk and desk.visible,"actual pending negotiation region panel")
	if not desk: return
	_select_principal(desk.get_node("%Principal") as OptionButton,LEFT)
	(desk.get_node("%Fee") as SpinBox).value=100
	(desk.get_node("%Claim") as Button).pressed.emit()
	var next := s.peer_claims.current(WELL)
	check(next and next.active() and next.amount==100,"renewed offer requests 100 Cr terms but does not settle dispute")
	if not next: return
	check(RpgSession.save_game(UNSIGNED).ok,"actual pending talk before new public aid was sent")
	var aid := await _aid()
	if not aid: return
	var send := aid.get_node("%Send") as Button
	(aid.get_node("%Term") as SpinBox).value=24
	var shown := send.visible
	if shown: send.pressed.emit()
	var bypass := s.civic_affairs.current.pending()
	print("R41 BEFORE counter=",next.status_label()," posture=",s.civic_affairs.posture(s)," showing_send=",shown,
		" aid_enqueued=",bypass," aid_status=",(aid.get_node("%Posture") as Label).text)
	advance(s,2)
	await _frames()
	var payments := _rows(s,s.civic_affairs.current.ref())
	var actual := s.ledger.cash(CASH)
	print("R41 WHILE DISPUTED t=",s.clock.cycle," peer=",next.case_ref()," at=",next.status_label()," awaiting=",next.awaiting,
		" compensation=",next.amount," status=",s.peer_claims.relation(WELL)," civic=",s.civic_affairs.posture(s),
		" escrow=",actual," payment=",payments)
	check(next.active() and next.status==PeerClaim.Status.COUNTERED and next.awaiting==LEFT and next.amount==180
		and _scope_facts(s)==facts and _true_held(s),"counter still unsigned; independent ordinary tax, berth, accepted delivery and titles unaffected")
	check(not shown and not bypass and actual==0 and payments.is_empty(),"unresolved dispute does not open an aid approval or actually move 24+24")
	var desk_again := await _scene_desk(WELL)
	var panel := desk_again.get_node("%PeerDesk") as GovernmentPeerDesk if desk_again else null
	check(panel!=null and (panel.get_node("%State") as Label).text.contains("会谈")
		and (panel.get_node("%CivilStanding") as Label).visible and (panel.get_node("%CivilStanding") as Label).text.contains("仍未解决"),
		"actual current talks and underlying civil dispute are distinct readable facts on the same board")
	check(s.peer_claims.civilian_dispute_parties(s,&"twin_tide").is_empty()
		and s.peer_claims.civilian_dispute_parties(s,&"qiming_hub").is_empty(),"unrelated wells have no inherited dispute or false source scope")
	var actual_port := await _dock(FORGE)
	check(actual_port and s.docked_station_id==FORGE and _scope_facts(s)==facts
		and s.market_for(FORGE).has_commodity(ORE),"normal berth authorization and ordinary market remain usable while the valid dispute is still open")
	check(RpgSession.save_game(CIVIC_PENDING).ok and same_accounts(s),"separate authentic save of counter, unresolved dispute and resulting aid register")


func _resolve() -> void:
	var result := RpgSession.continue_saved_game(CIVIC_PENDING)
	check(result.ok,"new process resumes ongoing counter without accepting it")
	if not result.ok: return
	await _frames()
	var s := RpgSession.state
	var before := _scope_facts(s)
	var case := s.peer_claims.current(WELL)
	check(case and case.active() and case.awaiting==LEFT and _true_held(s),"persisted terms remain pending; old settled shipment invariant")
	if not case: return
	advance(s,maxi(0,case.deadline-s.clock.cycle))
	check(case.status==PeerClaim.Status.EXPIRED and s.peer_claims.relation(WELL)==A.LOCAL_DISPUTE
		and _scope_facts(s)==before and s.ledger.cash(CASH)==0,"expiry leaves actual dispute intact, no term transfer or contracted rights changed")
	var region := await _scene_desk(WELL)
	var desk := region.get_node("%PeerDesk") as GovernmentPeerDesk if region else null
	if not desk:
		check(false,"actual mediation button")
		return
	_select_principal(desk.get_node("%Principal") as OptionButton,LEFT)
	(desk.get_node("%Mediate") as Button).pressed.emit()
	var older := s.peer_claims.current(WELL)
	check(older and older.active() and older.kind==PeerClaim.Kind.MEDIATION,"ordinary lawful mediation is pending from actual desk")
	if not older: return
	var before_mediation := s.civic_affairs.propose(s,&"player",LEFT,CivicAccord.Grade.COOPERATION,24)
	check(not before_mediation.ok,"opening unsigned mediation still cannot approve aid")
	advance(s,2)
	check(older.status==PeerClaim.Status.AGREED and s.peer_claims.relation(WELL)==A.SETTLED and _scope_facts(s)==before,
		"actual zero-compensation accepted mediation, no transfer or tax settings change")
	var desk2 := await _aid()
	if not desk2: return
	(desk2.get_node("%Term") as SpinBox).value=24
	var send := desk2.get_node("%Send") as Button
	check(send.visible,"only accepted mediation restores legitimate aid approval action")
	send.pressed.emit()
	advance(s,2)
	var rows := _rows(s,s.civic_affairs.current.ref())
	check(s.civic_affairs.current.phase==CivicAccord.Phase.ACTIVE and s.ledger.cash(CASH)==48 and rows.size()==2,
		"eligible public aid after consent pays both real 24 Cr shares once")
	var id := s.civic_affairs.current.ref()
	if await _dock(FORGE):
		var trade := _tablet().get_active_app_node() as TradePanel
		var sale := s.preview_sell(FORGE,PART,1,SPOT)
		var prior := s.credits
		check(await _trade(trade,PART,1,false) and s.credits==prior+int(sale.receipt.net) and sale.receipt.holder==RIGHT
			and sale.receipt.term==int(before[1]) and sale.receipt.rate==int(before[2]) and _true_held(s)
			and _rows(s,id)==rows,"actual same berth, taxes and ordinary sale, accepted public cargo still not paid again")
	print("R41 MEDIATED t=",s.clock.cycle," case=",older.case_ref()," aid=",id," rows=",rows," scope=",_scope_facts(s))
	var later := await _scene_desk(WELL)
	var panel := later.get_node("%PeerDesk") as GovernmentPeerDesk if later else null
	check(panel!=null and not (panel.get_node("%CivilStanding") as Label).visible,
		"after lawful settlement no old pending standing remains on the regional board")
	if not panel: return
	_select_principal(panel.get_node("%Principal") as OptionButton,LEFT)
	(panel.get_node("%Fee") as SpinBox).value=100
	(panel.get_node("%Claim") as Button).pressed.emit()
	var independent := s.peer_claims.current(WELL)
	advance(s,2)
	check(independent.active() and independent.status==PeerClaim.Status.COUNTERED and s.peer_claims.relation(WELL)==A.TALKS
		and s.peer_claims.civilian_dispute_parties(s,WELL).is_empty()
		and _rows(s,id)==rows and s.civic_affairs.current.phase==CivicAccord.Phase.ACTIVE and s.ledger.cash(CASH)==48,
		"new talks with no unresolved dispute do not freeze unrelated eligibility, cancel or duplicate the legitimate active 48 Cr agreement")

func _alternate_start(seed: int) -> TradePanel:
	# A deterministic ordinary opening state, no grant of role, funds, stock or ship.
	var init := UniverseState.create_new(seed)
	init.docked_station_id=&"qiming_station"
	var initial := "user://r41-ordinary-seed-opening.sav"
	check(RpgSaveStore.write(init,initial).ok and RpgSession.continue_saved_game(initial).ok,
		"additional seed resumes exact new-game standing/stock/starting balances")
	await _frames()
	var port := await _dock(FORGE)
	if not port: return null
	var s := RpgSession.state
	for _until in 24:
		if s.buy_limits(FORGE,PART).max>=6: break
		advance(s,1)
	check(s.buy_limits(FORGE,PART).max>=6 and s.supply.tender_state(s,&"player")==CivilianSupply.TenderState.READY,
		"actual six components and funded tender both naturally available before competing carrier")
	if s.buy_limits(FORGE,PART).max<6: return null
	if not await _trade(port,PART,6,true): return null
	return await _dock(YARD)


func _older(paid: bool) -> void:
	var filename := OS.get_environment("VOYAGER_R41_OLD")
	var sha := FileAccess.get_sha256(filename)
	var old := RpgSession.continue_saved_game(filename)
	check(old.ok and not sha.is_empty(),"genuine old v17 read in independent process without modifying source")
	if not old.ok: return
	await _frames()
	var s := RpgSession.state
	var item := s.peer_claims.current(WELL)
	var region := s.governance.region(WELL)
	var before := _scope_facts(s)
	check(item and item.active() and not s.peer_claims.relations[WELL].has("civil_dispute")
		and s.peer_claims.civilian_dispute_parties(s,WELL).has(LEFT)
		and s.peer_claims.civilian_dispute_parties(s,WELL).has(RIGHT) and _true_held(s),
		"older v17 TALKS recovers explicit retained same-term prior refusal without schema or mythical evidence")
	if not item: return
	if paid:
		var id := s.civic_affairs.current.ref()
		var rows := _rows(s,id).duplicate(true)
		check(s.civic_affairs.current.phase==CivicAccord.Phase.ACTIVE and rows.size()==2 and s.ledger.cash(CASH)==48 and s.civic_affairs.current.starts==s.clock.cycle,
			"baseline earlier already funded 48 Cr before candidate loaded, not newly issued by candidate")
		advance(s,1)
		check(s.civic_affairs.current.phase==CivicAccord.Phase.ACTIVE and _rows(s,id)==rows
			and s.ledger.cash(CASH)==48 and _scope_facts(s)==before,
			"corrected eligibility does not retroactively end already active legacy agreement, refund or duplicate payment")
	else:
		check(s.civic_affairs.posture(s)==CivicAffairs.Posture.DISPUTE
			and not s.civic_affairs.propose(s,&"player",LEFT,CivicAccord.Grade.COOPERATION,24).ok and s.ledger.cash(CASH)==0,
			"unpaid old talk may not create fresh civic agreement after resume")
		s.peer_claims.mandates.erase(LEFT) # Isolated test-only role revocation, not a title or territory action.
		advance(s,1)
		check(item.status==PeerClaim.Status.SUPERSEDED and s.peer_claims.relation(WELL)==A.ORDINARY
			and s.civic_affairs.posture(s)==CivicAffairs.Posture.DISPUTE and _scope_facts(s)==before,
			"same-term permission revocation closes draft, not prior dispute")
		check(s.peer_claims.authorize(s,&"player",LEFT).ok,"real existing +12 authorizes fresh lawful mediation")
		var panel_scope := await _scene_desk(WELL)
		var panel := panel_scope.get_node("%PeerDesk") as GovernmentPeerDesk if panel_scope else null
		if panel:
			_select_principal(panel.get_node("%Principal") as OptionButton,LEFT)
		check(panel and (panel.get_node("%Mediate") as Button).visible
			and s.peer_claims.can_mediate_civilian_dispute(s,WELL,LEFT,RIGHT)
			and not s.peer_claims.can_mediate_civilian_dispute(s,&"twin_tide",LEFT,RIGHT),
			"old dispute can still be mediated by fresh valid representative, never in an unrelated region")
		var standing: Dictionary = s.peer_claims.relations[WELL].civil_dispute
		var backup := standing.duplicate(true)
		standing["term"] = "not a term"
		var bad_path := "user://r41-malformed-standing.sav"
		check(not RpgSaveStore.write(s,bad_path).ok and not FileAccess.file_exists(bad_path),
			"owned malformed new marker is rejected without creating invalid save")
		s.peer_claims.relations[WELL]["civil_dispute"] = backup
		region.term += 1 # Isolated reader boundary: only the old marker is under test, not a simulated forced takeover.
		check(s.peer_claims.civilian_dispute_parties(s,WELL).is_empty() and s.civic_affairs.posture(s)==CivicAffairs.Posture.NEUTRAL
			and not s.peer_claims.can_mediate_civilian_dispute(s,WELL,LEFT,RIGHT),
			"an old term may neither gate new aid nor supply mediation standing")
	check(FileAccess.get_sha256(filename)==sha and same_accounts(s),"old physical file unchanged and all accounts reconcile")
	print("R41 LEGACY paid=",paid," sha=",sha," remaining=",s.ledger.cash(CASH))

func _old_term() -> void:
	var filename := OS.get_environment("VOYAGER_R41_OLD")
	if filename.is_empty(): filename = STATE
	var sha := FileAccess.get_sha256(filename)
	var old := RpgSession.continue_saved_game(filename)
	check(old.ok and not sha.is_empty(),"old recorded explicit refusal loads")
	if not old.ok: return
	await _frames()
	var s := RpgSession.state
	var region := s.governance.region(WELL)
	check(s.peer_claims.relation(WELL)==A.LOCAL_DISPUTE
		and s.peer_claims.civilian_dispute_parties(s,WELL).size()==2,
		"original signed refusal was a real applicable dispute")
	region.term += 1 # Isolated administrative generation rollover; no live mandate, payment or assets changed.
	check(s.peer_claims.relation(WELL)==A.LOCAL_DISPUTE and s.peer_claims.civilian_dispute_parties(s,WELL).is_empty()
		and s.civic_affairs.posture(s)==CivicAffairs.Posture.NEUTRAL,"raw prior dispute is retained solely as history")
	var aid := await _aid()
	if not aid: return
	(aid.get_node("%Term") as SpinBox).value=24
	var send := aid.get_node("%Send") as Button
	check(send.visible and not send.disabled,"new term opens lawful public aid option")
	if not send.visible or send.disabled: return
	send.pressed.emit()
	advance(s,2)
	var id := s.civic_affairs.current.ref()
	var cash := s.ledger.cash(CASH)
	check(s.civic_affairs.current.phase==CivicAccord.Phase.ACTIVE and cash==48 and _rows(s,id).size()==2,
		"real agreement received both ordinary escrow shares after the old refusal term")
	advance(s,1)
	print("R41 OLD TERM recorded=",region.term-1," current=",region.term," escrow_before=",cash,
		" escrow_after=",s.ledger.cash(CASH)," rows=",_rows(s,id))
	check(s.civic_affairs.current.phase==CivicAccord.Phase.ACTIVE and s.ledger.cash(CASH)==48 and _rows(s,id).size()==2,
		"prior term history does not close lawful new active agreement or refund funded installments")
	check(FileAccess.get_sha256(filename)==sha and _true_held(s) and same_accounts(s),
		"original file, already paid public goods, and actual account balances unchanged")

	var hud := await _scene_desk(WELL)
	var desk := hud.get_node("%PeerDesk") as GovernmentPeerDesk if hud else null
	check(desk!=null,"new term can still submit independent case from actual regional desk")
	if not desk: return
	_select_principal(desk.get_node("%Principal") as OptionButton,LEFT)
	(desk.get_node("%Fee") as SpinBox).value=0
	(desk.get_node("%Claim") as Button).pressed.emit()
	advance(s,2)
	var current := s.peer_claims.current(WELL)
	var rows := _rows(s,id)
	var iron := "treasury:red_iron_belt"
	var qiming := "treasury:qiming_hub"
	check(current and current.status==PeerClaim.Status.REJECTED and current.term==region.term
		and s.civic_affairs.current.phase==CivicAccord.Phase.ENDED and s.ledger.cash(CASH)==0 and rows.size()==4
		and rows[0].src==CASH and rows[0].dst==iron and rows[0].amount==24
		and rows[1].src==CASH and rows[1].dst==qiming and rows[1].amount==24,
		"a real explicit current-term refusal still closes and refunds only original remaining budget")
	advance(s,1)
	check(_rows(s,id)==rows and same_accounts(s) and _true_held(s) and FileAccess.get_sha256(filename)==sha,
		"normal termination refunds each share once without reversing earlier genuine unrelated tender")
