extends "res://scripts/test/governance_test_kit.gd"

const WELL := &"amber_forge"
const LEFT := &"qiming_civil"
const RIGHT := &"iron_civil"
const SAVE := "user://governance_consent_pending.sav"
const AFTER := "user://governance_consent_signed.sav"


func _run() -> void:
	var mode := OS.get_environment("VOYAGER_CONSENT_STAGE")
	if mode == "resume":
		await _resume()
	elif mode == "write" or mode.is_empty():
		_write()
	else:
		check(false, "VOYAGER_CONSENT_STAGE 只接受 write 或 resume")
	done("governance_consent/" + (mode if not mode.is_empty() else "run"))


func _choose(desk: GovernmentPeerDesk, gov: StringName) -> void:
	var picker := desk.get_node("%Principal") as OptionButton
	for index in picker.item_count:
		if picker.get_item_metadata(index) == gov:
			picker.select(index)
			picker.item_selected.emit(index)
			return


func _write() -> void:
	var s := UniverseState.create_new()
	var service := s.peer_claims
	s.governance.governments[LEFT].leader = &"player"
	var left := s.governance.region(s.governance.governments[LEFT].capital) as RegionalState
	var right := s.governance.region(s.governance.governments[RIGHT].capital) as RegionalState
	s.ledger.external(left.treasury, 500, "测试申请方政府已有预算")
	s.ledger.external(right.treasury, 100, "测试现任政府已有预算")
	check(service.propose(s, &"player", LEFT, WELL, PeerClaim.Kind.CLAIM, 100).ok,
		"具名政府代表通过正常规则提出正式移交主张")
	advance(s, 2)
	var item := service.current(WELL)
	check(item != null and item.status == PeerClaim.Status.COUNTERED
		and item.awaiting == LEFT and item.amount == GovernmentPeerService.MIN_ACCEPT
		and s.governance.region(WELL).holder == RIGHT,
		"对方独立还价后形成待签条款，未移交或扣款")
	check(RpgSaveStore.write(s, SAVE).ok, "写入独立进程继续的待签政府案卷")


func _facts(s: UniverseState, item: PeerClaim) -> Array:
	var region := s.governance.region(WELL)
	var left := s.governance.region(s.governance.governments[LEFT].capital) as RegionalState
	var right := s.governance.region(s.governance.governments[RIGHT].capital) as RegionalState
	return [region.holder, region.term, s.ledger.sequence, s.ledger.balances.duplicate(true),
		s.facilities.titles[ForgeCommerce.STATION].owner, s.get_station_operator(ForgeCommerce.STATION),
		s.equity.owners.duplicate(true), item.status, item.awaiting, item.amount,
		s.ledger.cash(left.treasury), s.ledger.cash(right.treasury)]


func _resume() -> void:
	var loaded := RpgSaveStore.read(SAVE)
	check(loaded.ok, "独立进程读回待签政府案卷")
	if not loaded.ok:
		return
	var s: UniverseState = loaded.state
	var service := s.peer_claims
	var item := service.current(WELL)
	check(item != null and item.active() and item.status == PeerClaim.Status.COUNTERED
		and item.awaiting == LEFT and item.amount == GovernmentPeerService.MIN_ACCEPT,
		"读档后保留原案号、待签条款和本方答复权")
	if not item:
		return
	var region := s.governance.region(WELL)
	var left := s.governance.region(s.governance.governments[LEFT].capital) as RegionalState
	var right := s.governance.region(s.governance.governments[RIGHT].capital) as RegionalState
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
	check(desk != null and desk.visible, "读档后真实区域工作台可打开待签双边案")
	if not desk:
		return
	_choose(desk, LEFT)
	var before := _facts(s, item)
	var left_before := s.ledger.cash(left.treasury)
	var right_before := s.ledger.cash(right.treasury)
	(desk.get_node("%Accept") as Button).pressed.emit()
	var preview := String(desk.get_node("%ConfirmText").text)
	check(_facts(s, item) == before
		and (desk.get_node("%ConfirmBox") as Control).is_visible_in_tree()
		and preview.contains(s.governance.polity_name(s, RIGHT))
		and preview.contains(s.governance.polity_name(s, LEFT))
		and preview.contains(left.treasury) and preview.contains(right.treasury)
		and preview.contains(str(item.amount)) and preview.contains("不变"),
		"首次同意仅预览治权去向、双方首府付款账户、补偿和权利不变")
	(desk.get_node("%ConfirmCancel") as Button).pressed.emit()
	check(_facts(s, item) == before and not (desk.get_node("%ConfirmBox") as Control).visible,
		"取消确认后案卷、治权、账户和资产完全不变")
	(desk.get_node("%Accept") as Button).pressed.emit()
	(desk.get_node("%ConfirmAccept") as Button).pressed.emit()
	check(region.holder == LEFT and region.term == int(before[1]) + 1 and region.recognized
		and region.authority_source == &"government" and item.status == PeerClaim.Status.AGREED,
		"第二次明确确认后才执行唯一一次法定移交")
	check(s.ledger.cash(left.treasury) == left_before - item.amount
		and s.ledger.cash(right.treasury) == right_before + item.amount
		and left.activity.peer_paid == item.amount and right.activity.peer_received == item.amount
		and s.facilities.titles[ForgeCommerce.STATION].owner == before[4]
		and s.get_station_operator(ForgeCommerce.STATION) == before[5]
		and s.equity.owners == before[6] and same_accounts(s),
		"补偿只扣付一次并准确对账，产权、站点运营和股份不变")
	var seq := s.ledger.sequence
	check(not service.respond(s, &"player", WELL, item.id, item.revision, &"accept").ok
		and s.ledger.sequence == seq and same_accounts(s),
		"重复确认不能再次付款或移交")
	check(RpgSaveStore.write(s, AFTER).ok, "签署结果写入新的存档")
	var reopened := RpgSaveStore.read(AFTER)
	check(reopened.ok and reopened.state.governance.region(WELL).holder == LEFT
		and reopened.state.governance.region(WELL).term == int(before[1]) + 1
		and reopened.state.peer_claims.current(WELL).status == PeerClaim.Status.AGREED,
		"重开签署后的存档仍读到同一案卷和任期，不重复结算")
	shell.restore_time()
	shell.queue_free()
	await process_frame
