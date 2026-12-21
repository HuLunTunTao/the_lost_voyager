extends "res://scripts/test/public_forge_refit_check.gd"

const HANDOFF_L := &"qiming_civil"
const HANDOFF_R := PublicForgeRefit.GOVERNMENT
const DEFAULT_SEEDS := [47,56,131]

func _run() -> void:
	RpgSession.set_process(false)
	var mode := OS.get_environment("VOYAGER_REFIT_HANDOFF_STAGE")
	for seed: int in DEFAULT_SEEDS:
		match mode:
			"write": await _play_to_claim(seed)
			"resume": await _resolve(seed)
			"reopen": await _audit(seed)
			_: check(false,"write / resume / reopen required")
		_close()
		if current_scene: current_scene.queue_free()
		await process_frame
	done("refit_handoff/"+mode)

func _save_name(stage: String,seed: int) -> String:
	return "user://refit_handoff_%s_%d.sav" % [stage,seed]

func _play_to_claim(seed: int) -> void:
	if seed==47:
		RpgSession.start_new_session()
	else:
		# The UI start has a fixed default seed. Write a genuine untouched constructor from
		# the alternate seed, then use the same production continue/scene flow.
		var vanilla := UniverseState.create_new(seed)
		var init := RpgSaveStore.write(vanilla,_save_name("new",seed))
		check(init.ok and RpgSession.continue_saved_game(_save_name("new",seed)).ok,
			"另一个原始经济种子经正式存档开始；不改现金、库存、角色或辖权")
	await _frames()
	var s := RpgSession.state
	check(s and s.credits==UniverseState.INITIAL_CREDITS and s.cargo_qty(PART)==0,"普通初始底账")
	if not s: return
	advance(s,180)
	check(s.supply.procurement_seller!=&"player" and s.reputation.rating(HANDOFF_L,&"player")==0,
		"普通前史由原有运力履约并纳税，不拿走订单或加信用")
	var yard := await _dock(YARD)
	if not yard or not _trade(yard,PART,1,true): return
	var red := await _dock(POWERPORT)
	if not red or not _trade(red,ORE,2,true): return
	var berth := await _dock(FORGE)
	if not berth: return
	var panel := await _open_government()
	if not panel: return
	var p := s.forge_refit
	var forge := s.governance.region(PILOT_WELL)
	var capital := s.governance.region(s.governance.governments[HANDOFF_L].capital)
	var liable := 0
	for t in 180:
		liable = p.material_price(s)+PublicForgeRefit.WORK_FEE
		if p.may_file(s) and s.ledger.cash(forge.treasury)>=liable+p.fiscal_reserve(s) and s.ledger.cash(capital.treasury)>=GovernmentPeerService.MIN_ACCEPT+GovernmentPeerService.MIN_RESERVE:
			var book := RpgSaveStore.snapshot(s)
			var probe: UniverseState = RpgSaveStore.from_snapshot(book.data).state
			if probe.forge_refit.file(probe,&"player").ok:
				advance(probe,2)
				if probe.forge_refit.phase==PublicForgeRefit.Phase.FUNDED: break
		advance(s,1)
	check(s.clock.cycle<360 and p.may_file(s) and s.ledger.cash(forge.treasury)>=liable+p.fiscal_reserve(s)
		and s.ledger.cash(capital.treasury)>=GovernmentPeerService.MIN_ACCEPT+GovernmentPeerService.MIN_RESERVE,
		"真实地区累计税收能在留存后批准，另一独立资本区能付协商补偿")
	if not p.may_file(s) or s.clock.cycle>=360:
		print("R25 BLOCK seed=",seed," cycle=",s.clock.cycle," treasury=",s.ledger.cash(forge.treasury)," capital=",s.ledger.cash(capital.treasury)," liable=",liable," market=",_public(s))
		return
	print("R25 START seed=",seed," cycle=",s.clock.cycle," treasury=",s.ledger.cash(forge.treasury)," capital=",s.ledger.cash(capital.treasury)," liable=",liable)
	(panel.get_node("%File") as Button).pressed.emit()
	var filed := p.filed
	advance(s,2)
	check(p.phase==PublicForgeRefit.Phase.FUNDED and s.ledger.cash(PublicForgeRefit.ESCROW)==p.material_bill+150
		and p.filed==filed and p.term==forge.term and s.cargo_qty(ORE)==2 and s.cargo_qty(PART)==1,
		"实际地区批准托管，钱货未提前混账")
	if p.phase!=PublicForgeRefit.Phase.FUNDED: return
	(panel.get_node("%Deliver") as Button).pressed.emit()
	(panel.get_node("%Confirm") as Button).pressed.emit()
	check(p.phase==PublicForgeRefit.Phase.BUILDING and p.held==PublicForgeRefit.MATERIALS and s.ledger.cash(PublicForgeRefit.ESCROW)==150,
		"真实采购凭条：验收后钱、税、施工材料归属独立")
	if p.phase!=PublicForgeRefit.Phase.BUILDING: return
	check(s.reputation.rating(HANDOFF_L,&"player")==0 and s.reputation.rating(HANDOFF_R,&"player")==0,
		"正式履约不冒添名望或机关授权")
	if seed==131:
		advance(s,PublicForgeRefit.BUILD_TICKS)
		check(p.phase==PublicForgeRefit.Phase.COMPLETE and p.capacity(s)==22,"普通实机对照已经验收")
	_assert_panel(s,panel)
	check(RpgSession.save_game(_save_name("pending",seed)).ok,"正式写盘：正常来料与财政，自然段不含任何虚拟授权")
	print("R25 NATURAL_PAID seed=",seed," project=",p.project_ref()," cycle=",s.clock.cycle," state=",p.phase," receipt=",p.receipt)

func _resolve(seed: int) -> void:
	var loaded := RpgSession.continue_saved_game(_save_name("pending",seed))
	check(loaded.ok,"真正另一进程读取实际在建或完工项目；另设民事权限对照")
	if not loaded.ok: return
	await _frames()
	var s := RpgSession.state
	var p := s.forge_refit
	var desk := await _open_government()
	if not desk: return
	_assert_panel(s,desk)
	var dash := _tablet().get_active_app_node() as RegionalDashboard
	var peer := dash.get_node("%PeerDesk") as GovernmentPeerDesk
	var parties := peer.get_node("%Principal") as OptionButton
	for i in parties.item_count:
		if parties.get_item_metadata(i)==HANDOFF_L:
			parties.select(i)
			parties.item_selected.emit(i)
			break
	var authorize := peer.get_node("%Authorize") as Button
	check(authorize.is_visible_in_tree() and authorize.disabled and not s.peer_claims.qualified(s,HANDOFF_L),
		"普通获准和交料不赋予任何辖区签署资格")
	# Isolated authorization boundary only: this previously completed attribution is not
	# reachable together with the untouched funded rack on these ordinary routes.
	# No money, goods, titles, claims, or political outcomes are altered here.
	check(s.reputation.record(s,HANDOFF_L,&"player",12,"隔离测试：假定已从别处获得民事资历","r25_fixture/mandate"),
		"单独注入已核实资历作为权限对照，不用于报告普通新局路径")
	s.market_changed.emit()
	authorize.pressed.emit()
	var claim := peer.get_node("%Claim") as Button
	check(claim.is_visible_in_tree() and s.peer_claims.qualified(s,HANDOFF_L) and not s.peer_claims.qualified(s,HANDOFF_R),
		"按现有真实 UI 取得单边、有限联络权；既有立场不变")
	(peer.get_node("%Fee") as SpinBox).value = GovernmentPeerService.MIN_ACCEPT
	claim.pressed.emit()
	var case := s.peer_claims.current(PILOT_WELL)
	var current := s.governance.region(PILOT_WELL)
	check(case!=null and case.active() and current.holder==HANDOFF_R and case.amount==180 and case.term==p.term,
		"按正式入口递交独立公开要约；付款与移交均不发生在申请时")
	if not case or not case.active(): return
	var before := p.receipt.duplicate()
	var player_cash := s.credits
	var title := (s.facilities.titles[FORGE] as FacilityTitle).serial
	var region := s.governance.region(PILOT_WELL)
	var old_term := region.term
	advance(s, case.answer_at-s.clock.cycle)
	check(region.holder==HANDOFF_L and region.term==old_term+1 and case.status==PeerClaim.Status.AGREED
		and region.treasury==PublicForgeRefit.TREASURY and same_accounts(s),"真实双方签署：仅地方治权转移，同一金库地址与账本守恒")
	check(s.facilities.titles[FORGE].owner==PublicForgeRefit.OWNER and (s.facilities.titles[FORGE] as FacilityTitle).serial==title
		and s.get_station_operator(FORGE)==PublicForgeRefit.OPERATOR,"三叉产权与经营者均未交接")
	var compensation := _journal(s,"treasury:qiming_hub",case.case_ref())
	check(compensation.size()==1 and compensation[0].amount==180 and compensation[0].dst=="treasury:red_iron_belt",
		"新旧政府资本金库补偿 180 Cr，和三叉工费不是同一笔")
	var canceled := seed!=131
	var refund := _journal(s,PublicForgeRefit.TREASURY,p.project_ref()+"/custody")
	var work := _journal(s,String(PublicForgeRefit.OPERATOR),p.project_ref()+"/work")
	if canceled:
		check(p.phase==PublicForgeRefit.Phase.CUSTODY and refund.size()==1 and refund[0].amount==150
			and p.custody.exact_materials==PublicForgeRefit.MATERIALS and p.custody.authority==HANDOFF_R
			and p.custody.treasury==region.treasury and work.is_empty() and p.capacity(s)==16,
			"换届使原同意不续行：只退款至同一地区金库，实物进入原项目保管，没有安装")
	else:
		check(p.phase==PublicForgeRefit.Phase.COMPLETE and refund.is_empty() and work.size()==1 and work[0].amount==150
			and p.custody.is_empty() and p.capacity(s)==22,"已完工不撤回设施，不重新付款")
	check(s.credits==player_cash and p.receipt==before and s.ledger.cash(PublicForgeRefit.ESCROW)==0,
		"卖家已收料款不会被追回，原凭条没有变")
	_assert_panel(s,desk)
	await _organization_back(s)
	await _open_government()
	var notices := _refit_notices(s)
	check(notices.size()==(1 if canceled else 0),"仅在实物划入保管时推送一条与真实入账号相符的通知")
	if canceled and notices.size()==1:
		var row: Dictionary = notices[0]
		var target := row.target as TabletOpenRequest
		check(row.economic_ref==p.custody.reference and target.term_id==p.term
			and row.summary.contains("150 Cr") and row.summary.contains("地区金库"),"原任期、实际收据身份与通知金额一致")
		await _open_notice(s,row)
	print("R25 OUTCOME seed=",seed," cycle=",s.clock.cycle," terms=",[old_term,region.term]," phase=",p.phase,
		" receipt=",p.receipt," custody=",p.custody," ref=",p.project_ref())
	check(RpgSession.save_game(_save_name("done",seed)).ok,"治理与项目双重结论由原会话写入")

func _audit(seed: int) -> void:
	var loaded := RpgSession.continue_saved_game(_save_name("done",seed))
	check(loaded.ok,"第三个独立进程读入真正换届后的项目")
	if not loaded.ok: return
	await _frames()
	var s := RpgSession.state
	var p := s.forge_refit
	var state := p.phase
	var evidence := p.custody.duplicate(true)
	var notice_refs := _refit_notices(s).size()
	var ref := p.project_ref()
	advance(s,3)
	check(p.phase==state and p.project_ref()==ref and p.custody==evidence
		and _journal(s,PublicForgeRefit.TREASURY,ref+"/custody").size()==(0 if seed==131 else 1)
		and _journal(s,String(PublicForgeRefit.OPERATOR),ref+"/work").size()==(1 if seed==131 else 0)
		and _refit_notices(s).size()==notice_refs and same_accounts(s),"重启后一次付款/退款且原项目同一凭条")

	var panel := await _open_government()
	if not panel: return
	_assert_panel(s,panel)
	if seed!=131 and notice_refs==1: await _open_notice(s,_refit_notices(s)[0])

func _assert_panel(s: UniverseState,desk: PublicForgeRefitDesk) -> void:
	var p := s.forge_refit
	var governor := s.governance.region(PILOT_WELL)
	var owner := s.governance.polity_name(s,PublicForgeRefit.OWNER)
	var origin := s.governance.polity_name(s,HANDOFF_R)
	var title := desk.get_node("%AuditHeading") as Label
	check(title.is_visible_in_tree() and title.tooltip_text==p.project_ref()
		and desk.get_node("%Governor").text==s.governance.polity_name(s,governor.holder)
		and desk.get_node("%GovernorLabel").text.contains("第 %d 任" % governor.term)
		and desk.get_node("%Owner").text==owner and desk.get_node("%Operator").text==owner
		and desk.get_node("%Filed").text=="%s · 第 %d 任" % [origin,p.term],
		"同一工程案卷明确区分在册产权、现场经营、当下治权与原任期")
	check(desk.get_node("%Gross").text==GovernanceMoney.amount(p.receipt.gross)
		and desk.get_node("%Net").text==GovernanceMoney.amount(p.receipt.net)
		and desk.get_node("%Tax").text==GovernanceMoney.amount(p.receipt.tax)
		and not desk.get_node("%Proposal").visible,
		"准确显示原已验收材料毛额、实得与税，而不是使用今天的参考报价")
	if p.phase==PublicForgeRefit.Phase.CUSTODY:
		check(desk.get_node("%FinalCash").text==GovernanceMoney.amount(150)
			and desk.get_node("%FinalAccount").tooltip_text==p.custody.treasury
			and desk.get_node("%MaterialHolder").text==origin and desk.get_node("%ExactGoods").text=="2 矿 · 1 零件",
			"真实物料原项目保管；未付工费回原地区金库，而非直接付给前政府、现政府或卖家")
	elif p.phase==PublicForgeRefit.Phase.COMPLETE:
		check(desk.get_node("%FinalCash").text==GovernanceMoney.amount(150)
			and desk.get_node("%FinalAccount").tooltip_text==String(PublicForgeRefit.OPERATOR)
			and desk.get_node("%ExactGoods").text=="+6 组上限" and p.capacity(s)==22,
			"确为完工工费归运营施工方，已安装容量在新任下仍存在")
	else:
		check(not desk.get_node("%Disposition").visible,"正在施工，不假定完工或退款")

func _open_notice(s: UniverseState,row: Dictionary) -> void:
	var shell := _tablet()
	shell.inbox_button.pressed.emit()
	await _frames()
	var entry := shell.inbox.get_node_or_null("Scroll/List/Message%d" % row.id) as Button
	check(entry!=null and entry.is_visible_in_tree() and not entry.disabled,"独立读档后能从真正消息中心打开以前的项目凭条")
	if not entry: return
	entry.pressed.emit()
	await _frames()
	var dash := shell.get_active_app_node() as RegionalDashboard
	var desk := dash.get_node("%ForgeRefit") as PublicForgeRefitDesk if dash else null
	check(desk!=null and dash.well_id==PILOT_WELL and dash._show_stale and desk._read_only
		and (desk.get_node("%AuditHeading") as Control).has_focus()
		and not desk.get_node("%File").is_visible_in_tree() and not desk.get_node("%Confirm").is_visible_in_tree() and row.read,
		"原任期通知直接导航并聚焦工程档案，进入只读且不能再次申请或确认")
	if desk: _assert_panel(s,desk)

func _organization_back(s: UniverseState) -> void:
	var shell := _tablet()
	var firm := KnowledgeRef.key("faction",HANDOFF_L)
	shell._navigate(TabletOpenRequest.new(&"organization",&"link",firm))
	await _frames()
	var org := shell.get_active_app_node()
	check(org and org.get_node("%Nation").text==s.governance.polity_name(s,HANDOFF_L),"组织视图打开同一实际现任政府")
	if not org: return
	var tile: Button
	for child in org.get_node("%Rows").find_children("*","Button",true,false):
		var title := child.get_node_or_null("Line/Copy/Title") as Label
		if title and title.text==s.get_well(PILOT_WELL).display_name:
			tile = child as Button
			break
	check(tile!=null,"组织视图在现任辖区清单列琥珀炉，不将它当作企业产权")
	if tile:
		tile.pressed.emit()
		await _frames()
		var dash := shell.get_active_app_node() as RegionalDashboard
		check(dash!=null and dash.well_id==PILOT_WELL and dash.get_node("%Holder").text==s.governance.polity_name(s,HANDOFF_L),
			"用组织辖区卡片返回本地区看工程及当下权限")

func _refit_notices(s: UniverseState) -> Array:
	return s.tablet.messages.entries.filter(func(row: Dictionary) -> bool: return String(row.get("economic_ref","")).begins_with(s.forge_refit.project_ref()+"/custody"))
