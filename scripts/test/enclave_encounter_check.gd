extends "res://scripts/test/governance_test_kit.gd"

const SITE := EnclaveWatch.SITE
const OTHER := CivilianOperations.FIELD
const FILE := "user://enclave_r09_pending.sav"
const DONE := "user://enclave_r09_relief.sav"
const GOV := &"qiming_civil"

func _run() -> void:
	var stage := OS.get_environment("VOYAGER_ENCLAVE_STAGE")
	match stage:
		"write": await _report_at_scene()
		"resume": await _confirm_with_public_duty()
		"done": await _continue_completed()
		_: check(false,"缺少明确测试阶段")
	done("enclave_encounter/"+stage)

func _report_at_scene() -> void:
	var old := OS.get_environment("VOYAGER_AUTHENTIC_V7")
	var digest := FileAccess.get_sha256(old)
	var sample := RpgSaveStore.read(old)
	check(sample.ok and sample.get("migrated_from",0)==7 and FileAccess.get_sha256(old)==digest,
		"上一版真实游戏 v7 写盘迁移，不更改文件："+sample.get("reason",""))
	if not sample.ok: return
	var s: UniverseState = sample.state
	var watch := s.enclave_watch
	check(watch.episode==1 and watch.stage==EnclaveWatch.Stage.OBSERVED and watch.members.size()==3
		and not s.people.silt_nacre.known and PersonDirectory.for_interactable(&"silt_relay_keeper")=="silt_nacre",
		"实际拥有三位固定值班者；人物目录不给旧档虚构已认识的履历")
	check(not watch.contact(s,&"player").ok,"井外拒绝伪造现场联络")
	RpgSession.state = s
	var ground := await _visit(SITE)
	check(ground and ground._station_nodes.is_empty() and ground._world_objects.has_node("PublicGreyRoster"),
		"走正式航线到真实无站场景，作者放置的公开联络标志存在")
	if not ground: return
	var marker := ground._world_objects.get_node("PublicGreyRoster") as EnclaveRosterMarker
	var origin := ground._player.global_position
	ground._player.global_position = Vector2(-4000,-3200)
	await process_frame
	var open := ground._top_bar.find_child("EnclaveContact",true,false) as Button
	check(open and not open.visible and not ground._can_contact_enclave(),"飞离可联系区后真正的驾驶舱入口不可用")
	ground._player.global_position = origin
	await process_frame
	var exchange := await _open(ground)
	check(exchange and exchange.get_node("%Roster").get_child_count()==3 and s.people.silt_nacre.known
		and marker.get_child(0).text.contains("珂汐"),"驾驶舱按钮打开实际名册，发现前后人物身份对应")
	if not exchange: return
	var account := s.credits
	(exchange.get_node("%Pass") as Button).pressed.emit()
	await process_frame
	check(watch.stage==EnclaveWatch.Stage.DEFERRED and ground._active_modal==null and s.credits==account,
		"自愿挂断不夺控制权，不扣钱或捏造指控")
	exchange = await _open(ground)
	if not exchange: return
	var stale := watch.revision
	(exchange.get_node("%Handshake") as Button).pressed.emit()
	check(watch.stage==EnclaveWatch.Stage.OFFERED and not watch.respond(s,&"player",watch.episode,stale,&"talk").ok,
		"通过实际面板提出通行，拒绝复用过期的值班记录")
	(exchange.get_node("%Close") as Button).pressed.emit()
	await process_frame
	advance(s,2)
	check(watch.stage==EnclaveWatch.Stage.PASSAGE and s.governance.region(SITE)==null and same_accounts(s) and _watch_ledger_empty(s),
		"真正按游戏时间获得双方和平通行，同意不接管井也不要求付款")
	var previous := ground.get_instance_id()
	var left := await _visit(OTHER)
	var exited := left!=null and not left._world_objects.has_node("PublicGreyRoster")
	ground = await _visit(SITE)
	check(ground and ground.get_instance_id()!=previous and exited and watch.episode==1 and watch.stage==EnclaveWatch.Stage.PASSAGE,
		"进出两个正式场景，身份和通行记录与现场重新载入无关")
	if not ground: return
	var owed := int(watch.next_at)-s.clock.cycle
	if owed>0: advance(s,owed)
	check(watch.episode==2 and not watch.greeted and watch.members[&"silt_relay_keeper"]==1 and s.people.silt_nacre.known,
		"只随时间开启下一班：换值班角色，人物履历保留")
	exchange = await _open(ground)
	if not exchange: return
	var credit_before := s.reputation.rating(GOV,&"player")
	(exchange.get_node("%Report") as Button).pressed.emit()
	check(watch.stage==EnclaveWatch.Stage.REPORTED and watch.approved_by==&"" and s.reputation.rating(GOV,&"player")==credit_before,
		"报告本身不给信誉、不归责、还没核验")
	(exchange.get_node("%Close") as Button).pressed.emit()
	await process_frame
	var save := RpgSession.save_game(FILE)
	check(save.ok,"由真实驾驶舱保存待核验的 v8 联络："+save.get("reason",""))
	current_scene.queue_free()
	await process_frame

func _confirm_with_public_duty() -> void:
	var read := RpgSession.continue_saved_game(FILE)
	check(read.ok,"新进程从待核验联络继续："+read.get("reason",""))
	if not read.ok: return
	var ground := await _current(SITE)
	var s := RpgSession.state
	var watch := s.enclave_watch
	check(ground and watch.stage==EnclaveWatch.Stage.REPORTED and watch.episode==2 and s.people.silt_nacre.known,
		"现场入口、重开前报告和班组档案原样进入新进程")
	if not ground: return
	s.reputation.record(s,GOV,&"player",12,"已有公开履约资格（测试夹具）","r09/continued-authorization")
	var rep := s.reputation.rating(GOV,&"player")
	var request := TabletOpenRequest.new(&"governance",&"link",String(SITE))
	request.well_id = SITE
	ground.open_tablet(&"governance",false,{"request":request})
	await process_frame
	var tablet := ground._active_modal as TabletShell
	var board := tablet.get_active_app_node().get_node("%PublicSecurity") as PublicSecurityDesk if tablet else null
	check(board and board.visible,"由真实平板到公开通航任务，不需要物理争斗")
	if not board: return
	(board.get_node("%Authorize") as Button).pressed.emit()
	(board.get_node("%Assign") as Button).pressed.emit()
	ground.close_active_modal()
	await process_frame
	check(watch.stage==EnclaveWatch.Stage.REPORTED and s.public_security.crews[&"qing_one"].phase==PublicSecurityCrew.Phase.TRANSIT,
		"公开船队仅授令时不立即确认报告，须按航路与值勤时长完成")
	for tick in 20:
		if watch.stage==EnclaveWatch.Stage.RELIEVED: break
		advance(s,1)
	check(watch.stage==EnclaveWatch.Stage.RELIEVED and watch.approved_by==GOV and s.public_security.visits_resolved>0,
		"只有既有授权公共船队实际验收，才确认本班的观察和通航救援")
	var filed := s.reputation.events.filter(func(row: Dictionary) -> bool:
		return row.ref=="enclave_watch/%d/verified" % watch.episode and row.observer==GOV and row.subject==&"player")
	check(filed.size()==1 and filed[0].delta==4 and s.reputation.rating(GOV,&"player")>=rep+4 and _watch_ledger_empty(s) and same_accounts(s),
		"真核验后一次性公开信誉，不能产生钱款或侵占资产")
	var credited := s.reputation.rating(GOV,&"player")
	advance(s,2)
	check(s.reputation.rating(GOV,&"player")==credited and watch.stage==EnclaveWatch.Stage.RELIEVED,
		"同一历史记录不会自动再次确认或再次发奖")
	check(RpgSession.save_game(DONE).ok,"真实场景保存已核验结果")
	current_scene.queue_free()
	await process_frame

func _continue_completed() -> void:
	var read := RpgSession.continue_saved_game(DONE)
	check(read.ok,"再一个冷进程正式加载已核验文件："+read.get("reason",""))
	if not read.ok: return
	var ground := await _current(SITE)
	var s := RpgSession.state
	var watch := s.enclave_watch
	check(ground and watch.episode==2 and watch.stage==EnclaveWatch.Stage.RELIEVED and watch.approved_by==GOV,
		"正式恢复已核验结果，无法再提交相同报告")
	check(not watch.respond(s,&"player",watch.episode,watch.revision,&"report").ok,"同一班已结束，拒绝重复报送")
	var before := s.reputation.rating(GOV,&"player")
	advance(s,watch.next_at-s.clock.cycle)
	check(watch.episode==3 and watch.stage==EnclaveWatch.Stage.OBSERVED and watch.approved_by==&"" and s.reputation.rating(GOV,&"player")==before,
		"只凭公开日程开启下一轮，不因场景切换而重刷奖励")
	if current_scene: current_scene.queue_free()
	await process_frame

func _watch_ledger_empty(s: UniverseState) -> bool:
	# 真实时间推进不阻止既有公司分红；只核对本次值班资金子账。
	for row: Dictionary in s.ledger.journal.history("player"):
		if String(row.ref).begins_with("enclave_watch/"): return false
	return true

func _open(ground: GravityWellGround) -> EnclaveExchange:
	var button := ground._top_bar.find_child("EnclaveContact",true,false) as Button
	if not button: return null
	button.pressed.emit()
	await process_frame
	return ground._active_modal as EnclaveExchange

func _visit(target: StringName) -> GravityWellGround:
	if not RpgSession.enter_gravity_well(target): return null
	return await _current(target)

func _current(target: StringName) -> GravityWellGround:
	for frame in 86:
		var view := current_scene as GravityWellGround
		if view and view._well and view._well.well_id==target: return view
		await process_frame
	return null
