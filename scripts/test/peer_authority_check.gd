extends "res://scripts/test/governance_test_kit.gd"

const WELL := &"amber_forge"
const LEFT := &"qiming_civil"
const RIGHT := &"iron_civil"


func _run() -> void:
	await _ui_conflict_and_revoke()
	_revoking_signatory_releases_case()
	done("peer_authority")


func _prepared() -> UniverseState:
	var s := UniverseState.create_new()
	# Isolated authority fixture: only the named public standing is seeded.
	check(s.reputation.record(s, LEFT, &"player", 12, "测试具名履约资历", "peer_authority/left")
		and s.reputation.record(s, RIGHT, &"player", 12, "测试具名履约资历", "peer_authority/right"),
		"建立双方各自达到 +12 的具名信誉夹具")
	return s


func _choose(desk: GovernmentPeerDesk, gov: StringName) -> void:
	var picker := desk.get_node("%Principal") as OptionButton
	for index in picker.item_count:
		if picker.get_item_metadata(index) == gov:
			picker.select(index)
			picker.item_selected.emit(index)
			return


func _ui_conflict_and_revoke() -> void:
	var s := _prepared()
	var service := s.peer_claims
	check(service.authorize(s, &"player", LEFT).ok and service.qualified(s, LEFT),
		"正常流程可为一方法人取得联络授权")
	check(not service.authorize(s, &"player", RIGHT).ok and not service.mandates.has(RIGHT),
		"第二方授权被同一人不得代双方签署规则拒绝")
	check(service.propose(s, &"player", LEFT, WELL, PeerClaim.Kind.CLAIM, 0).ok,
		"取得单方授权后可在该辖区提出正式主张")
	var pending := service.current(WELL)
	# Reproduce a legacy save that already carried both mandates; do not route this through authorize().
	service.mandates[RIGHT] = true
	var seq := s.ledger.sequence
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
	check(desk != null and desk.visible, "真实区域工作台打开双边柜台")
	if desk:
		_choose(desk, LEFT)
		check(not (desk.get_node("%Authorize") as Button).visible
			and (desk.get_node("%Revoke") as Button).visible
			and (desk.get_node("%Rights") as Label).text.contains("同一人不能为双方签署"),
			"旧档冲突授权显示冲突说明和撤回入口")
		(desk.get_node("%Revoke") as Button).pressed.emit()
		check(not service.mandates.has(LEFT) and service.mandates.has(RIGHT)
			and service.qualified(s, LEFT) == false and service.qualified(s, RIGHT),
			"撤回本方授权只清除该方，不自动替玩家处理另一方")
		check(pending and pending.status == PeerClaim.Status.SUPERSEDED
			and s.ledger.sequence == seq and same_accounts(s),
			"被撤回代表签署的待决案失效且没有付款或移交")
		_choose(desk, RIGHT)
		check((desk.get_node("%Revoke") as Button).visible
			and not (desk.get_node("%Authorize") as Button).visible,
			"仍持有授权的另一方显示自己的撤回入口")
		(desk.get_node("%Revoke") as Button).pressed.emit()
		_choose(desk, LEFT)
		check(not service.mandates.has(RIGHT)
			and not (desk.get_node("%Revoke") as Button).visible
			and (desk.get_node("%Authorize") as Button).visible
			and not (desk.get_node("%Authorize") as Button).disabled,
			"双方冲突授权撤回后恢复独立申请入口")
	shell.restore_time()
	shell.queue_free()
	await process_frame


func _revoking_signatory_releases_case() -> void:
	var s := _prepared()
	var service := s.peer_claims
	check(service.authorize(s, &"player", LEFT).ok
		and service.propose(s, &"player", LEFT, WELL, PeerClaim.Kind.CLAIM, 0).ok,
		"单独授权的待决案可以正常建立")
	var pending := service.current(WELL)
	# Legacy conflicting save shape: both mandates already present.
	service.mandates[RIGHT] = true
	check(service.conflicting_party(s, LEFT) == RIGHT and service.conflicting_party(s, RIGHT) == LEFT,
		"历史冲突存档在读档后能明确识别双方冲突")
	var seq := s.ledger.sequence
	check(service.revoke_mandate(s, &"player", RIGHT).ok
		and service.current(WELL) == pending and pending.active()
		and service.conflicting_party(s, LEFT) == &"" and s.ledger.sequence == seq,
		"撤回未签署该案的一方即可解除冲突，原合法待决案保留")
	check(not service.authorize(s, &"player", RIGHT).ok and not service.mandates.has(RIGHT)
		and service.current(WELL) == pending and pending.active(),
		"冲突解除后仍禁止再次为另一方授权，原待决案继续由合法代表处理")
