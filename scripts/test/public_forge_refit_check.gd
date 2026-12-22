extends "res://scripts/test/forge_commerce_test_kit.gd"

const PILOT_WELL := PublicForgeRefit.WELL
const APPROVED := "user://voyager_r17_funded.sav"
const CONTROL := "user://voyager_r17_control.sav"
const WORK := "user://voyager_r17_work.sav"
const COMPLETE := "user://voyager_r17_completed.sav"

func _run() -> void:
	RpgSession.set_process(false)
	var mode := OS.get_environment("VOYAGER_PUBLIC_FORGE_STAGE")
	match mode:
		"guards": _guards()
		"write": await _petition_and_reserve()
		"control": await _without_racks()
		"deliver": await _deliver_materials()
		"build": await _inspect_and_sell()
		"reopen": await _read_completed()
		_: check(false,"输入 guards、write、control、deliver、build 或 reopen")
	_close()
	if current_scene: current_scene.queue_free()
	await process_frame
	done("public_forge_refit/"+mode)

func _control_site(seed: int,cycle: int) -> UniverseState:
	var s := UniverseState.create_new(seed)
	advance(s,cycle)
	s.current_well_id = PILOT_WELL
	s.docked_station_id = FORGE
	return s

func _guards() -> void:
	check(PublicForgeRefitDesk._margin_label(3)=="按当前余额余 3 Cr"
		and PublicForgeRefitDesk._margin_label(0)=="按当前余额余 0 Cr"
		and PublicForgeRefitDesk._margin_label(-1)=="按当前余额缺 1 Cr",
		"预算显示精确区分正、零和缺口，不把零余量写成审批通过")
	var poor := _control_site(9,120)
	var p := poor.forge_refit
	const E := PublicForgeRefit.ESCROW
	const T := PublicForgeRefit.TREASURY
	check(p.congestion(poor) and poor.ledger.cash(T)<p.material_price(poor)+PublicForgeRefit.WORK_FEE+p.fiscal_reserve(poor),
		"真实种子 9 仓满且有料，原金库不足而非其他权限条件")
	var seq := poor.ledger.sequence
	check(not p.file(poor,PublicForgeRefit.SIGNER).ok and poor.ledger.sequence==seq,"政府角色不能假冒实际申请人或预扣款")
	check(p.file(poor,&"player").ok and poor.ledger.sequence==seq,"普通民用发起只送申请，没有扣款")
	advance(poor,PublicForgeRefit.REVIEW_TICKS)
	check(p.phase==PublicForgeRefit.Phase.REJECTED and p.last_reason==&"no_funds" and poor.ledger.cash(E)==0 \
		and _journal(poor,T,p.project_ref()).is_empty() and p.capacity(poor)==16,"合法政府审核拒绝无法保留现有财政所需的申请")
	var s := _control_site(47,240)
	p = s.forge_refit
	check(p.file(s,&"player").ok,"仓满的原有案例正式提交")
	var ref := p.project_ref()
	advance(s,PublicForgeRefit.REVIEW_TICKS)
	var held := p.material_bill+PublicForgeRefit.WORK_FEE
	check(p.phase==PublicForgeRefit.Phase.FUNDED and s.ledger.cash(E)==held and p.delivery_quote(s).code==&"materials",
		"原地区一笔足额托管，物料不足仍不能交货或领取")
	seq = s.ledger.sequence
	p.advance(s,s.clock.cycle)
	check(not p.file(s,&"player").ok and not p.deliver(s,&"player",[]).ok and s.ledger.sequence==seq \
		and _journal(s,E,ref).size()==1,"同案通过、申请或收料不能重放")
	advance(s,p.expires-s.clock.cycle)
	var flows := _journal(s,E,ref)
	check(p.phase==PublicForgeRefit.Phase.EXPIRED and s.ledger.cash(E)==0 and flows.size()==2 \
		and flows[0].src==E and flows[0].dst==T and flows[0].amount==held and p.capacity(s)==16,
		"超期未受领时整个项目托管原路退回，一次退款不改变容量")
	s = _control_site(47,240)
	p = s.forge_refit
	check(p.file(s,&"player").ok,"批准前的产权/运营冲突候选")
	s.set_operator(FORGE,&"stlg")
	advance(s,2)
	check(p.phase==PublicForgeRefit.Phase.REJECTED and p.last_reason==&"lost_consent" and s.ledger.cash(E)==0 \
		and s.facilities.titles[FORGE].owner==PublicForgeRefit.OWNER,"条件变了则政府不拨款，也不占据他人产权")
	s = _control_site(47,240)
	p = s.forge_refit
	check(p.file(s,&"player").ok,"真实符合预算的撤回路径")
	advance(s,2)
	check(p.withdraw(s,&"player",p.serial).ok and p.phase==PublicForgeRefit.Phase.WITHDRAWN and s.ledger.cash(E)==0 \
		and not p.withdraw(s,&"player",p.serial).ok,"已托管未领料的项目主动撤回一次，不能再退")

func _petition_and_reserve() -> void:
	RpgSession.start_new_session()
	await _frames()
	var s := RpgSession.state
	check(s.credits==UniverseState.INITIAL_CREDITS and s.cargo_qty(ORE)==0 and s.cargo_qty(PART)==0,
		"新局无测试金、私有件或建设材料")
	advance(s,240)
	var p := s.forge_refit
	var forge := s.market_for(FORGE)
	check(forge.stock_of(PART)==16 and forge.stock_of(ORE)>=6 and forge.stock_of(CELL)>=2 \
		and p.congestion(s) and s.ledger.cash(PublicForgeRefit.TREASURY)==589,
		"未经干预的 T240 原容量 16、真实付价取得过的资源可供两批，既有地区金库 589")
	var tide := await _dock(YARD)
	if not tide: return
	var other := tide._supply.get_node("%PublicWork") as Button
	var shell := _tablet()
	check(not other.is_visible_in_tree(),"another docked station does not reveal the Forge local work entry")
	other.pressed.emit()
	check(shell.get_active_app_node()==tide,"hidden other-station action cannot switch the tablet")
	if not _trade(tide,PART,1,true): return
	var red := await _dock(POWERPORT)
	if not red or not _trade(red,ORE,2,true): return
	var station := await _dock(FORGE)
	if not station: return
	var desk := await _project_from_trade(true)
	if not desk: return
	check(s.forge_refit.may_file(s) and (desk.get_node("%Capacity") as Label).text.contains("16 / 16") \
		and not (desk.get_node("%File") as Button).disabled,
		"实际地区政府界面在三叉接入时显示普通堆架满仓且申请可用")
	var margin := s.ledger.cash(PublicForgeRefit.TREASURY)-p.material_price(s)-PublicForgeRefit.WORK_FEE-p.fiscal_reserve(s)
	check(desk.get_node("%Funding").is_visible_in_tree() and desk.get_node("%FundingMargin").text=="按当前余额余 %d Cr" % margin
		and desk.get_node("%ServiceBudget").text=="常规服务预算 %d Cr／周期" % GovernanceService.COST[s.governance.region(PILOT_WELL).service]
		and desk.get_node("%FundingNote").text.contains("不锁定") and desk.get_node("%FundingNote").text.contains("届时"),
		"实际工作台在提交前同时显示当前余量、常规服务预算，不把快照说成正式拨款")
	var control := RpgSession.save_game(CONTROL)
	check(control.ok,"把完全相同、未申请的正式游戏存成独立对照")
	var seq := s.ledger.sequence
	var funds := s.ledger.cash(PublicForgeRefit.TREASURY)
	(desk.get_node("%File") as Button).pressed.emit()
	check(p.phase==PublicForgeRefit.Phase.FILED and s.ledger.sequence==seq and p.capacity(s)==16 \
		and s.ledger.cash(PublicForgeRefit.TREASURY)==funds and s.cargo_qty(ORE)==2 and s.cargo_qty(PART)==1,
		"实际政府界面提交申请没有签发金、扩容或扣玩家材料")
	check(desk.get_node("%Funding").is_visible_in_tree() and desk.get_node("%Next").text.contains("不是拨款授权"),
		"正在审核时保留当前快照和还未拨款的说明")
	advance(s,PublicForgeRefit.REVIEW_TICKS)
	var bill := p.material_bill+PublicForgeRefit.WORK_FEE
	var balance := s.ledger.cash(PublicForgeRefit.TREASURY)
	var cashflows := _journal(s,PublicForgeRefit.ESCROW,p.project_ref())
	check(p.phase==PublicForgeRefit.Phase.FUNDED and bill==490 and s.ledger.cash(PublicForgeRefit.ESCROW)==bill \
		and balance>=PublicForgeRefit.FISCAL_RESERVE and cashflows.size()==1 and cashflows[0].actor==PublicForgeRefit.SIGNER,
		"真实政府授权人按现有财政拨 490 Cr，留足至少 60 Cr，且未把申请人冒充授权人")
	check(_fiscal_identity(s) and int(s.governance.region(PILOT_WELL).activity.get("rack_refit_reserved",0))==bill,
		"公共堆架托管实际进入辖区周期财政恒等式")
	check(not desk.get_node("%Funding").is_visible_in_tree(),
		"正式托管后撤下申请快照，避免把已经预留的钱误读为新缺口")
	check(p.capacity(s)==16 and s.cargo_qty(ORE)==2 and s.cargo_qty(PART)==1 and p.held.is_empty(),
		"批准不是完工或接收实物，资金与材料独立")
	var saved := RpgSession.save_game(APPROVED)
	check(saved.ok,"正式游戏保存已批准、尚未收料："+saved.get("reason",""))

func _fiscal_identity(s: UniverseState) -> bool:
	var region := s.governance.region(PILOT_WELL)
	var rows: Array = region.periods.duplicate()
	rows.append(region.activity)
	for index in rows.size():
		var row: Dictionary = rows[index]
		var expected: int = int(row.opening) + int(row.get("retained",0)) - int(row.get("cost",0)) \
			- int(row.get("procurement_reserved",0)) + int(row.get("procurement_refund",0)) \
			- int(row.get("peer_paid",0)) + int(row.get("peer_received",0)) \
			- int(row.get("facility_paid",0)) + int(row.get("facility_received",0)) \
			- int(row.get("aid_paid",0)) + int(row.get("aid_refunded",0)) \
			- int(row.get("handover_paid",0)) + int(row.get("handover_received",0)) \
			- int(row.get("rack_refit_reserved",0)) + int(row.get("rack_refit_refunded",0))
		var actual := int(row.closing) if index < rows.size()-1 else s.ledger.cash(region.treasury)
		if expected != actual: return false
	return true


func _without_racks() -> void:
	var loaded := RpgSession.continue_saved_game(CONTROL)
	check(loaded.ok,"另一进程恢复完全相同的未改建新局状态")
	if not loaded.ok: return
	await _frames()
	var s := RpgSession.state
	var forge := s.market_for(FORGE)
	var batches := s.supply.plant.batches
	var ore := forge.stock_of(ORE)
	var power := forge.stock_of(CELL)
	advance(s,2+PublicForgeRefit.BUILD_TICKS+8)
	check(s.forge_refit.phase==PublicForgeRefit.Phase.IDLE and s.forge_refit.capacity(s)==16 \
		and forge.stock_of(PART)==16 and s.supply.plant.batches==batches and forge.stock_of(ORE)>=ore and forge.stock_of(CELL)>=power,
		"不给工程时同样时钟下原产线因实际满仓停工，不是因为缺原料")
	print("R17 CONTROL ",JSON.stringify({"cycle":s.clock.cycle,"parts":forge.stock_of(PART),"batches":batches,"ore":forge.stock_of(ORE),"power":forge.stock_of(CELL)}))

func _deliver_materials() -> void:
	var loaded := RpgSession.continue_saved_game(APPROVED)
	check(loaded.ok,"另一独立进程恢复第一笔真实公共资金托管："+loaded.get("reason",""))
	if not loaded.ok: return
	await _frames()
	var s := RpgSession.state
	var p := s.forge_refit
	var desk := await _open_government()
	if not desk: return
	check(p.phase==PublicForgeRefit.Phase.FUNDED and s.ledger.cash(PublicForgeRefit.ESCROW)==490 \
		and s.docked_station_id==FORGE and p.capacity(s)==16,"读档政府签署与资金收据无重复，待实物")
	var goods := _public(s)
	var money := s.credits
	var q := p.delivery_quote(s)
	check(q.ok and q.receipt.gross==340,"实际个人持有普通交易取得的二矿一件，可以查看报价")
	if not q.ok: return
	(desk.get_node("%Deliver") as Button).pressed.emit()
	var yes := desk.get_node("%Confirm") as Button
	check(yes.is_visible_in_tree() and not yes.disabled,"真实政府窗显示材料付款和原辖区税，须独立确认")
	yes.pressed.emit()
	var spent := p.receipt
	var currency := _journal(s,PublicForgeRefit.ESCROW,p.project_ref()+"/materials")
	var tax := _journal(s,PublicForgeRefit.TREASURY,p.project_ref()+"/materials")
	check(p.phase==PublicForgeRefit.Phase.BUILDING and spent.gross==340 and spent.net==323 and spent.tax==17 \
		and s.credits==money+323 and currency.size()==2 and tax.size()==1 and tax[0].amount==17 \
		and s.cargo_qty(ORE)==0 and s.cargo_qty(PART)==0 and p.held==PublicForgeRefit.MATERIALS \
		and s.ledger.cash(PublicForgeRefit.ESCROW)==150 and _public(s)==goods,
		"验收只从托管扣两笔既有现金，玩家真实货物移入施工库，公共市场没被凭空拿货")
	var seq := s.ledger.sequence
	check(not p.deliver(s,&"player",q.signature).ok and not p.withdraw(s,&"player",p.serial).ok \
		and s.ledger.sequence==seq and p.capacity(s)==16,"支付已发生，但未完工且不可再验收或退款")
	var result := RpgSession.save_game(WORK)
	check(result.ok,"用正式保存保留等待施工验收的托管工费和实物："+result.get("reason",""))

func _inspect_and_sell() -> void:
	var loaded := RpgSession.continue_saved_game(WORK)
	check(loaded.ok,"另一进程恢复真实在建公共设施："+loaded.get("reason",""))
	if not loaded.ok: return
	await _frames()
	var s := RpgSession.state
	var p := s.forge_refit
	var forge := s.market_for(FORGE)
	check(p.held==PublicForgeRefit.MATERIALS and p.phase==PublicForgeRefit.Phase.BUILDING and p.capacity(s)==16 \
		and s.ledger.cash(PublicForgeRefit.ESCROW)==150,"恢复在建库存和未付工费，而不是提前解锁")
	var isolated := RpgSaveStore.snapshot(s)
	var recovered := RpgSaveStore.from_snapshot(isolated.data)
	check(recovered.ok,"真实在建图可独立验证")
	if recovered.ok:
		var test: UniverseState = recovered.state
		test.set_operator(FORGE,&"stlg")
		var player_cash := test.credits
		var project := test.forge_refit
		advance(test,10)
		var refund := _journal(test,PublicForgeRefit.TREASURY,project.project_ref()+"/custody")
		check(project.phase==PublicForgeRefit.Phase.CUSTODY and project.held.is_empty()
			and project.custody.exact_materials==PublicForgeRefit.MATERIALS and project.custody.authority==PublicForgeRefit.GOVERNMENT
			and project.custody.treasury==PublicForgeRefit.TREASURY and project.capacity(test)==16
			and test.ledger.cash(PublicForgeRefit.ESCROW)==0 and test.credits==player_cash,
			"原同意失效，确切已付款物料转入原公共保管，工费托管清零，卖家不退款，不交新企业")
		check(refund.size()==1 and refund[0].amount==150 and refund[0].src==PublicForgeRefit.ESCROW
			and _journal(test,String(PublicForgeRefit.OPERATOR),project.project_ref()+"/work").is_empty(),
			"只退尚未支付的 150 工费，不能既退又发施工款")
		var refunded := false
		var test_region := test.governance.region(PILOT_WELL)
		for row: Dictionary in test_region.periods + [test_region.activity]:
			if int(row.get("rack_refit_refunded",0))>=150: refunded = true
		check(_fiscal_identity(test) and refunded,
			"未使用堆架托管退款回到原金库并计入财政恒等式")
		var dark := "user://voyager_r17_custody.sav"
		check(RpgSaveStore.write(test,dark).ok,"付款后失效的案卷可带完整保管存盘")
		var paused_file := RpgSaveStore.read(dark)
		check(paused_file.ok,"政府保管记录可重新读取")
		if paused_file.ok:
			var after: UniverseState = paused_file.state
			var custody := after.forge_refit.custody.duplicate(true)
			advance(after,2)
			check(after.forge_refit.custody==custody and after.ledger.cash(PublicForgeRefit.ESCROW)==0
				and _journal(after,PublicForgeRefit.TREASURY,after.forge_refit.project_ref()+"/custody").size()==1
				and not after.forge_refit.file(after,&"player").ok and not after.forge_refit.deliver(after,&"player",[]).ok,
				"重启后保管记录不可重放、再申请或重复退款")
	var batches := s.supply.plant.batches
	var public_before := forge.stock_of(PART)
	advance(s,p.finish_at-s.clock.cycle)
	check(p.phase==PublicForgeRefit.Phase.COMPLETE and p.capacity(s)==22 and p.held.is_empty() \
		and s.ledger.cash(PublicForgeRefit.ESCROW)==0 and forge.stock_of(PART)==public_before and same_accounts(s),
		"验收后容量 22，实物支出不等于凭空新增零件")
	var labor := _journal(s,String(PublicForgeRefit.OPERATOR),p.project_ref()+"/work")
	check(labor.size()==1 and labor[0].amount==150 and labor[0].src==PublicForgeRefit.ESCROW \
		and s.get_station_operator(FORGE)==PublicForgeRefit.OPERATOR and s.facilities.titles[FORGE].owner==PublicForgeRefit.OWNER,
		"完工工费只付真实经营施工方一次，站点经营和原产权不移转")
	var received: Array = []
	var processed: Array = []
	for tick in 8:
		advance(s,1)
	for line: Dictionary in s.supply.trace:
		if line.station!=FORGE or line.cycle<p.completed_at or line.item!=PART: continue
		if line.action==&"production": processed.append(line)
		elif line.action==&"materials": received.append(line)
	check(s.supply.plant.batches==batches+2 and received.size()==2 and processed.size()==2 \
		and forge.stock_of(PART)==22 and received.all(func(row: Dictionary) -> bool: return row.inputs=={ORE:3,CELL:1})
		and processed.all(func(row: Dictionary) -> bool: return row.quantity==3),
		"同一初始条件下多容纳两批真实领料、投产和验收的普通零件；不是建成奖励")
	print("R17 UPGRADE ",JSON.stringify({"cycle":s.clock.cycle,"capacity":p.capacity(s),"before":public_before,
		"stock":forge.stock_of(PART),"new_batches":s.supply.plant.batches-batches,"receipt":p.receipt,"labor":labor}))
	check(s.forge_commerce.batch==0 and s.ledger.cash(CASH_EARNED)==0,
		"公共改建未开启私有三叉批次，也未给赤铁私有专账塞资金")
	var mark := s.ledger.sequence
	check(not p.deliver(s,&"player",[]).ok and not p.file(s,&"player").ok and s.ledger.sequence==mark,
		"完成后不重复验收、付款或申请扩下一个堆架")
	var completed_graph := RpgSaveStore.snapshot(s)
	var different_file := RpgSaveStore.from_snapshot(completed_graph.data)
	check(different_file.ok,"已建堆架可复制入隔离保供演练")
	if different_file.ok:
		var different: UniverseState = different_file.state
		var area := different.governance.region(PILOT_WELL)
		area.term += 1
		area.holder = &"qiming_civil"
		var title := different.facilities.titles[FORGE] as FacilityTitle
		title.serial += 1
		title.owner = &"stlg"
		different.set_operator(FORGE,&"stlg")
		advance(different,2)
		check(different.forge_refit.capacity(different)==22 and different.forge_refit.valid_state(different)
			and _journal(different,String(PublicForgeRefit.OPERATOR),p.project_ref()+"/work").size()==1,
			"完成后即使辖区、任期、产权及经营人依法变化，真实堆架仍在，不重付工费")
	var saved := RpgSession.save_game(COMPLETE)
	check(saved.ok,"完工首次付款后正式保存："+saved.get("reason",""))

func _read_completed() -> void:
	var loaded := RpgSession.continue_saved_game(COMPLETE)
	check(loaded.ok,"重启动工程完工档")
	if not loaded.ok: return
	await _frames()
	var s := RpgSession.state
	var p := s.forge_refit
	var plant := await _project_from_trade(false)
	if not plant: return
	check(p.capacity(s)==22 and p.phase==PublicForgeRefit.Phase.COMPLETE and p.valid_state(s) \
		and (plant.get_node("%Capacity") as Label).text.contains("22 / 22") and same_accounts(s),
		"在实际政府界面恢复专属完成容量及真实财政凭据")
	var actual_sale := s.credits
	var red := await _dock(POWERPORT)
	if not red or not _trade(red,ORE,3,true) or not _trade(red,CELL,1,true): return
	var station := await _dock(FORGE)
	if not station: return
	var desk := _open_desk(station)
	if not desk: return
	var private := s.forge_commerce
	var before := _public(s)
	check(_button_checkout(desk) and private.phase==ForgeCommerce.Phase.PROCESSING and _public(s)==before \
		and _valid_tax(s,private.last_input) and p.capacity(s)==22,
		"完工后来到原私有柜台仍可正常付料纳税，不占用公用堆架或原现金托管")
	advance(s,2)
	if not _buy_private(s,desk): return
	check(s.cargo_qty(PART)==3 and private.earned_total>0 and s.credits<actual_sale \
		and s.ledger.cash(PublicForgeRefit.ESCROW)==0 and _journal(s,String(PublicForgeRefit.OPERATOR),p.project_ref()+"/work").size()==1,
		"私有零件可售、实际付款与税不变，公用工费不重付")

func _open_government() -> PublicForgeRefitDesk:
	var ground := current_scene as GravityWellGround
	if not ground: return null
	var request := GovernanceMoney.request(PILOT_WELL,0)
	ground.open_tablet(&"governance",false,{"request":request})
	await _frames()
	var tablet := _tablet()
	var view := tablet.get_active_app_node() as RegionalDashboard if tablet else null
	var panel := view.get_node("%ForgeRefit") as PublicForgeRefitDesk if view else null
	check(panel!=null and panel.is_visible_in_tree() and view.well_id==PILOT_WELL and RpgSession.state.docked_station_id==FORGE,
		"从实际三叉原政府 app 入口看到同一地区及可接入的公用工程")
	return panel

func _project_from_trade(first_visit: bool) -> PublicForgeRefitDesk:
	var s := RpgSession.state
	var shell := _tablet()
	if not shell:
		(current_scene as GravityWellGround).open_tablet(&"trade",false)
		await _frames()
		shell = _tablet()
	if not shell:
		check(false,"actual station tablet restored")
		return null
	shell.select_app(&"trade")
	await _frames()
	var market := shell.get_active_app_node() as TradePanel
	if not market:
		check(false,"ordinary docked market is open")
		return null
	var button := market._supply.get_node("%PublicWork") as Button
	var before := [s.ledger.sequence,s.credits,s.cargo.duplicate(),s.forge_refit.phase,
		s.peer_claims.rack_liaison.phase,s.ledger.cash(PublicForgeRefit.ESCROW)]
	var selected := market._selected
	check(button.is_visible_in_tree() and not button.disabled
		and button.text==("公用堆架工程 · 当前可送审" if first_visit else "查看公用堆架工程"),
		"local public information remains discoverable with/without a currently eligible filing")
	button.grab_focus()
	button.pressed.emit()
	await _frames()
	var view := shell.get_active_app_node() as RegionalDashboard
	var project := view.get_node("%ForgeRefit") as PublicForgeRefitDesk if view else null
	if not project:
		check(false,"actual project entry routes to the existing government app")
		return null
	var anchor := project.get_node("%ProjectHeading" if first_visit else "%AuditHeading") as Control
	check(view.well_id==PILOT_WELL and project.is_visible_in_tree() and anchor.has_focus()
		and before==[s.ledger.sequence,s.credits,s.cargo.duplicate(),s.forge_refit.phase,
			s.peer_claims.rack_liaison.phase,s.ledger.cash(PublicForgeRefit.ESCROW)],
		"opens and focuses exact local project without cash, cargo or status mutations")
	if not first_visit: return project
	shell.go_back()
	await _frames()
	check(shell.get_active_app_node()==market and market._selected==selected and button.has_focus(),
		"back returns to the same goods selection and the public project controller focus")
	button.pressed.emit()
	await _frames()
	return project if shell.get_active_app_node()==view else null
