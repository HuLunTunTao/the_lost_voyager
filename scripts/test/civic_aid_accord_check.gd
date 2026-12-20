extends "res://scripts/test/governance_test_kit.gd"

const FIRST := &"qiming_civil"
const SECOND := &"iron_civil"
const FIELD := CivicAffairs.REGION
const SAVE := "user://v6_duty_and_aid.sav"
var shell: TabletShell

func _run() -> void:
	var stage := OS.get_environment("VOYAGER_AID_STAGE")
	if stage=="resume":
		await _resume()
		await _recall()
	else:
		await _write()
	done("civic_aid_accord/"+stage)

func _write() -> void:
	var old := OS.get_environment("VOYAGER_AUTHENTIC_V5")
	var digest := FileAccess.get_sha256(old)
	var sample := RpgSaveStore.read(old)
	check(sample.ok and sample.get("migrated_from",0)==5 and FileAccess.get_sha256(old)==digest,"真实 v5 不改文件地迁入 v6："+sample.get("reason",""))
	if not sample.ok: return
	var s: UniverseState = sample.state
	var aid := s.civic_affairs
	check(aid.posture(s)==CivicAffairs.Posture.NEUTRAL and s.ledger.cash(CivicAffairs.ESCROW)==0
		and s.governance.region(FIELD)==null and s.get_well(FIELD).stations.is_empty(),"无站公域政治中立、与观察者何时进入无关")
	s.reputation.record(s,FIRST,&"player",12,"测试受托人的真实已完成资历","aid_fixture/reputation")
	var board := await _accord(s)
	check(board and board.visible,"治理应用在无站公域显示实际条款工作台")
	if not board: return
	_pick(board.get_node("%Side"),FIRST)
	check(not aid.propose(s,&"player",FIRST,CivicAccord.Grade.COOPERATION,12).ok,"未授权不能代公方签")
	(board.get_node("%Authorize") as Button).pressed.emit()
	check(aid.can_represent(s,FIRST) and not aid.can_represent(s,SECOND)
		and not aid.authorize(s,&"xiaohu",SECOND).ok,"实际按钮只授予正当一方、不是治权授权")
	var left := _capital(s,FIRST)
	var right := _capital(s,SECOND)
	s.ledger.external(left.treasury,400,"测试地方公开预算")
	s.ledger.external(right.treasury,400,"测试地方公开预算")
	var duration := board.get_node("%Term") as SpinBox
	duration.value = 12
	(board.get_node("%Send") as Button).pressed.emit()
	var treaty := aid.current
	check(treaty.pending() and aid.posture(s)==CivicAffairs.Posture.NEUTRAL and s.ledger.cash(CivicAffairs.ESCROW)==0,
		"提出合作意向不是生效、安全权限或付款")
	advance(s,2)
	check(treaty.phase==CivicAccord.Phase.COUNTERED and treaty.term==24 and treaty.awaiting==FIRST
		and (board.get_node("%Accept") as Button).visible,"真实对手还价后，实际 UI 只对本方开放确认")
	var l0 := s.ledger.cash(left.treasury)
	var r0 := s.ledger.cash(right.treasury)
	var version := treaty.revision
	check(not aid.respond(s,&"player",FIRST,treaty.id,version-1,&"accept",24).ok,"不能签已失效版本")
	(board.get_node("%Accept") as Button).pressed.emit()
	check(treaty.phase==CivicAccord.Phase.ACTIVE and aid.posture(s)==CivicAffairs.Posture.COOPERATION
		and s.ledger.cash(CivicAffairs.ESCROW)==48 and l0-24==s.ledger.cash(left.treasury)
		and r0-24==s.ledger.cash(right.treasury) and same_accounts(s),"双签后原财政各实付 24，援助获得公共预算")
	var company := charter_company(s,"玻璃浅滩民护队")
	var asset := s.enterprise.assets(s,company).front() as ConvoyState
	var port := s.market_for(asset.station)
	port.entries[&"fusion_cell"].stock = 20
	for item in [CivilianProvisioning.FOOD,CivilianProvisioning.WAFER]:
		port.entries[item].stock = 0
	for vessel: ConvoyState in s.economy.fleet.ships.values(): vessel.ready_cycle = 1200
	var duty := await _office(s,company)
	check(duty!=null,"企业资产页挂载真实值班表")
	if not duty: return
	var cap := duty.get_node("%Cap") as SpinBox
	var repeat := duty.get_node("%Repeat") as CheckBox
	cap.value = 1
	var initial := s.ledger.cash(company)
	(duty.get_node("%Schedule") as Button).pressed.emit()
	advance(s,1)
	var plan := aid.plans.get(company) as CivicDutyPlan
	check(plan and plan.job==0 and s.ledger.cash(company)==initial,
		"超过本人单班预算时不采购、不派舰、不占用货运")
	duty = await _office(s,company)
	(duty.get_node("%Stop") as Button).pressed.emit()
	duty = await _office(s,company)
	(duty.get_node("%Cap") as SpinBox).value = 500
	(duty.get_node("%Repeat") as CheckBox).button_pressed = true
	(duty.get_node("%Schedule") as Button).pressed.emit()
	check(not aid.schedule(s,&"player",company,asset.id,true,500).ok,"同一企业不能并发第二个值班表")
	var stock := port.stock_of(&"fusion_cell")
	var quote := port.buy_price(&"fusion_cell")
	advance(s,1)
	var job := s.civil_ops.jobs.get(asset.id) as CivilianJob
	check(job and plan.job==job.id and plan.price_paid==quote and s.ledger.cash(company)==initial-quote
		and port.stock_of(&"fusion_cell")==stock-1 and s.civil_ops.excluded(asset.id),"只付一组真实电池并占用原来的企业船")
	if not job: return
	advance(s,job.due-s.clock.cycle)
	check(job.phase==CivilianJob.Phase.WORKING and s.civil_ops.field_presence(s).ship==asset.id,"在非作战区域实际上岗")
	await _close()
	RpgSession.state = s
	check(RpgSession.enter_gravity_well(FIELD),"从会话真实进入玻璃浅滩现场")
	for i in 60:
		if current_scene is GravityWellGround: break
		await process_frame
	var save := RpgSession.save_game(SAVE)
	check(save.ok,"共同援助和工作船进入同一实际存档："+save.get("reason",""))
	var record := FileAccess.open("user://v6_aid_expected.txt",FileAccess.WRITE)
	record.store_string("%s/%s/%d/%d" % [company,asset.id,job.id,s.ledger.cash(company)])
	record.close()

func _resume() -> void:
	var record := FileAccess.open("user://v6_aid_expected.txt",FileAccess.READ)
	if not record:
		check(false,"独立的第一进程记录未找到")
		return
	var items := record.get_as_text().split("/")
	var result := RpgSaveStore.read(SAVE)
	check(result.ok,"独立 Godot 进程恢复协议、援助款和派遣："+result.get("reason",""))
	if not result.ok: return
	var s: UniverseState = result.state
	var id := StringName(items[0])
	var aid := s.civic_affairs
	var job := s.civil_ops.jobs.get(StringName(items[1])) as CivilianJob
	var plan := aid.plans.get(id) as CivicDutyPlan
	check(job and plan and plan.job==int(items[2]) and aid.current.phase==CivicAccord.Phase.ACTIVE
		and job.phase==CivilianJob.Phase.WORKING and s.ledger.cash(id)==int(items[3]),"恢复同一现场和已经支付的电池，不重复采购")
	if not job or not plan: return
	var treaty := aid.current
	var case_id := treaty.id
	advance(s,job.due-s.clock.cycle)
	check(plan.paid_job==job.id and s.ledger.cash(id)==int(items[3])+12 and s.ledger.cash(CivicAffairs.ESCROW)==36 and same_accounts(s),
		"真实现场完成后才给公共补贴；双方各扣 6 Cr，一笔公司入账")
	advance(s,1)
	check(s.ledger.cash(CivicAffairs.ESCROW)==36 and s.ledger.cash(id)==int(items[3])+12,"再次经过同一结算条件不重复付款")
	var board := await _accord(s)
	_pick(board.get_node("%Side"),FIRST)
	var left := _capital(s,FIRST)
	var right := _capital(s,SECOND)
	var l0 := s.ledger.cash(left.treasury)
	var r0 := s.ledger.cash(right.treasury)
	(board.get_node("%Withdraw") as Button).pressed.emit()
	check(treaty.phase==CivicAccord.Phase.WITHDRAWN and s.ledger.cash(left.treasury)==l0+18
		and s.ledger.cash(right.treasury)==r0+18 and s.ledger.cash(CivicAffairs.ESCROW)==0,
		"退出后按双方原本金库各退其 18，已付款的服务不回滚")
	check(not aid.respond(s,&"player",FIRST,case_id,treaty.revision,&"accept",24).ok,
		"旧公域案在第二个 Godot 进程也不能重复签署")
	(board.get_node("%Grade") as OptionButton).select(1)
	(board.get_node("%Grade") as OptionButton).item_selected.emit(1)
	(board.get_node("%Term") as SpinBox).value = 48
	(board.get_node("%Send") as Button).pressed.emit()
	advance(s,2)
	check(aid.posture(s)==CivicAffairs.Posture.MUTUAL_AID_ALLIANCE and s.public_security.relation(s)==PublicSecurityOrder.Relation.ALLIANCE
		and s.ledger.cash(CivicAffairs.ESCROW)==72
		and s.governance.region(FIELD)==null,"一次成功协作后可签民用联盟，法定治权仍未变化")
	for iteration in 40:
		if aid.current.first_left<36: break
		var asset := s.economy.fleet.ships.get(StringName(items[1])) as ConvoyState
		asset.ready_cycle = 1200
		advance(s,1)
	var grants := s.ledger.journal.history(String(id)).filter(func(row: Dictionary) -> bool: return String(row.ref).begins_with(aid.current.ref()+"/duty/"))
	check(grants.size()==1 and grants[0].amount==20 and aid.current.first_left==26 and aid.current.other_left==26,
		"民用联盟实际提高已验收支援拨款，普通航行与产权不变")
	if aid.current.ends>s.clock.cycle: advance(s,aid.current.ends-s.clock.cycle)
	check(aid.posture(s)==CivicAffairs.Posture.NEUTRAL and aid.current.phase==CivicAccord.Phase.ENDED
		and s.ledger.cash(CivicAffairs.ESCROW)==0,"联盟有期满回归和现金释放")
	check(s.peer_claims.authorize(s,&"player",FIRST).ok and s.peer_claims.propose(s,&"player",FIRST,&"amber_forge",PeerClaim.Kind.CLAIM,0).ok,
		"既有合法局部政治争端与公域权利保持独立")
	advance(s,2)
	check(aid.posture(s)==CivicAffairs.Posture.DISPUTE and not aid.propose(s,&"player",FIRST,CivicAccord.Grade.COOPERATION,24).ok,
		"未解决的局部争议只拦公开援助，不自动占据公域")
	(board.get_node("%Restrict") as Button).pressed.emit()
	check(aid.posture(s)==CivicAffairs.Posture.PUBLIC_RESTRICTION and s.get_well(FIELD).connected_wells.has(&"shattered_rim")
		and not s.market_for(&"qiming_station").entries.is_empty() and s.ledger.cash(CivicAffairs.ESCROW)==0,
		"公开敌对仅暂停公共权限，航路、私有市场和资金保持")
	(board.get_node("%Restrict") as Button).pressed.emit()
	check(aid.posture(s)==CivicAffairs.Posture.DISPUTE and s.governance.region(FIELD)==null,
		"可解除本方限制并回到有记录的争议，不替他方退出")
	await _close()

func _recall() -> void:
	var s := UniverseState.create_new()
	var id := charter_company(s,"临时民用协助队")
	var rival := charter_company(s,"第二值班公司")
	var other_ship := s.enterprise.assets(s,rival).front() as ConvoyState
	var ship := s.enterprise.assets(s,id).front() as ConvoyState
	s.market_for(ship.station).entries[&"fusion_cell"].stock = 20
	for unit: ConvoyState in s.economy.fleet.ships.values(): unit.ready_cycle = 600
	var desk := await _office(s,id)
	(desk.get_node("%Cap") as SpinBox).value = 500
	(desk.get_node("%Repeat") as CheckBox).button_pressed = true
	(desk.get_node("%Schedule") as Button).pressed.emit()
	var other_cash := s.ledger.cash(rival)
	check(s.civic_affairs.schedule(s,&"player",rival,other_ship.id,true,500).ok,"第二组织可登记待命")
	advance(s,1)
	check(s.civic_affairs.plans[rival].job==0 and s.ledger.cash(rival)==other_cash,
		"两个授权组织争同一值班窗口，只派一船，不重复买补给")
	s.enterprise.company(s,rival).manager = "bailu"
	var plan := s.civic_affairs.plans.get(id) as CivicDutyPlan
	var job := s.civil_ops.jobs.get(ship.id) as CivilianJob
	check(plan and job and job.phase==CivilianJob.Phase.OUTBOUND,"第二家公司可独立安排自费非战斗值守")
	if not job: return
	var fuel_payment := s.ledger.cash(id)
	desk = await _office(s,id)
	(desk.get_node("%Stop") as Button).pressed.emit()
	check(not plan.enabled and job.phase==CivilianJob.Phase.RETURNING and s.civil_ops.field.status==4
		and not s.civil_ops.incidents.has(CivilianOperations.FIELD_TASK) and s.ledger.cash(id)==fuel_payment,
		"正式撤回停止排班和名册并安排安全返航；没有当场凭空退款")
	advance(s,8)
	check(not s.civic_affairs.plans[rival].enabled and s.ledger.cash(rival)==other_cash,"当值经理更换暂停后续开班授权")
	var expenses := s.ledger.journal.history(String(id)).filter(func(row: Dictionary) -> bool: return String(row.ref).begins_with("civil-duty/"))
	check(job.phase==CivilianJob.Phase.COMPLETE and not s.civil_ops.excluded(ship.id)
		and expenses.size()==1 and expenses[0].amount==plan.price_paid and plan.paid_job==0 and s.ledger.cash(CivicAffairs.ESCROW)==0,
		"船返港可恢复正常货运；援助账簿仅有原补给，不重复扣或虚构退款与奖励")
	await _close()

func _capital(s: UniverseState,who: StringName) -> RegionalState:
	return s.governance.region(s.governance.governments[who].capital)

func _pick(button: OptionButton,id: StringName) -> void:
	for i in button.item_count:
		if button.get_item_metadata(i)==id:
			button.select(i)
			button.item_selected.emit(i)
			break

func _close() -> void:
	if is_instance_valid(shell):
		shell.restore_time()
		shell.queue_free()
		await process_frame

func _open(s: UniverseState,request: TabletOpenRequest) -> void:
	await _close()
	shell = load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s)
	root.add_child(shell)
	shell._navigate(request)
	await process_frame

func _accord(s: UniverseState) -> CivicAccordDesk:
	var request := TabletOpenRequest.new(&"governance",&"link",String(FIELD))
	request.well_id = FIELD
	await _open(s,request)
	return shell.get_active_app_node().get_node("%CivicAccord") as CivicAccordDesk

func _office(s: UniverseState,id: StringName) -> CivicDutyDesk:
	var request := TabletOpenRequest.new(&"enterprise",&"link",id)
	request.page = &"assets"
	await _open(s,request)
	var app := shell.get_active_app_node()
	return app.find_child("CivicDutyDesk",true,false) as CivicDutyDesk
