extends "res://scripts/test/governance_test_kit.gd"

const SILT := PublicSecurityOrder.ENCLAVE
const GLASS := CivilianOperations.FIELD
const GOVERNMENT := &"qiming_civil"
const A := &"qing_one"
const B := &"qing_two"
const AMBER := &"amber_forge"
const FOCUS := "user://public_security_v7.sav"
const POLITICS := "user://public_security_politics_v7.sav"
var shell: TabletShell

func _run() -> void:
	var stage := OS.get_environment("VOYAGER_SECURITY_STAGE")
	if stage=="resume":
		await _resume()
	elif stage=="politics":
		await _politics()
	else:
		await _write()
	done("public_security_scope/"+stage)

func _write() -> void:
	var path := OS.get_environment("VOYAGER_AUTHENTIC_V6")
	var original := FileAccess.get_sha256(path)
	var migrated := RpgSaveStore.read(path)
	check(migrated.ok and migrated.get("migrated_from",0)==6 and FileAccess.get_sha256(path)==original,
		"上一版正式游戏写出的 v6 只读迁移："+migrated.get("reason",""))
	if not migrated.ok: return
	var s: UniverseState = migrated.state
	var sec := s.public_security
	var crew := sec.crews[A] as PublicSecurityCrew
	check(s.get_well(SILT)!=null and s.get_well(SILT).stations.is_empty() and s.get_well(SILT).pirate_count==0
		and s.governance.region(SILT)==null and s.get_well(GLASS).connected_wells.has(SILT)
		and s.get_well(SILT).connected_wells.has(GLASS),"实有无站双向航线；只有公共阵营档案，没有强行增设实体")
	check(sec.relation(s)==PublicSecurityOrder.Relation.NEUTRAL and sec.crews.size()==4 and sec.pressure==68,
		"初始架构无玩家进井也有公开压力、队籍和政治状态")
	s.reputation.record(s,GOVERNMENT,&"player",12,"具名公开履约记录","scope/test_cert")
	var board := await _board(s,SILT)
	check(board and board.visible and board.get_node("%Scope").text.contains("灰帆"),"治理真实页面显示虚构阵营和无站公开秩序")
	if not board: return
	check(not sec.assign(s,&"player",A,SILT).ok and not sec.authorize(s,&"xiaohu",GOVERNMENT).ok,
		"无本方协调权或冒名不能分配")
	(board.get_node("%Authorize") as Button).pressed.emit()
	_pick(board.get_node("%Crew"),A)
	_pick(board.get_node("%Target"),SILT)
	(board.get_node("%Assign") as Button).pressed.emit()
	check(crew.location!=SILT and crew.target==SILT and crew.phase==PublicSecurityCrew.Phase.TRANSIT,
		"正式工作台授权已有队伍，不在目标即时出现")
	check(not sec.assign(s,&"player",B,SILT).ok,"同一区域同一时段不能重复排两队")
	_pick(board.get_node("%Target"),GLASS)
	(board.get_node("%Assign") as Button).pressed.emit()
	check(crew.target==GLASS and crew.phase==PublicSecurityCrew.Phase.TRANSIT
		and sec.docket[0].action==&"reassigned","实际 UI 改派到另一公域而不是开出第二队")
	advance(s,crew.due-s.clock.cycle)
	_pick(board.get_node("%Target"),SILT)
	(board.get_node("%Assign") as Button).pressed.emit()
	advance(s,crew.due-s.clock.cycle)
	check(crew.location==SILT and crew.phase==PublicSecurityCrew.Phase.ON_DUTY,
		"玩家未进入时真实计时到达，待抽象通航验证")
	await _close()
	RpgSession.state = s
	var ground := await _visit(SILT)
	var first_id := ground.get_instance_id() if ground else 0
	var step_out := await _visit(GLASS)
	var left := step_out!=null
	var again := await _visit(SILT)
	check(left and again and again.get_instance_id()!=first_id and again._station_nodes.is_empty() and crew.location==SILT
		and sec.airspace_brief(s,SILT).contains("灰帆"),"正式场景进出不清除公域名册/记录，没有把它冒称物理舰队")
	await _open(s,TabletOpenRequest.new(&"starmap",&"link",String(SILT)))
	var chart := shell.get_active_app_node() as StarmapPanel
	if chart: (chart._well_buttons[SILT] as Button).pressed.emit()
	check(chart and chart.get_node("%FieldPresence").visible and chart.get_node("%FieldPresence").text.contains("灰帆")
		and chart.get_node("%MainStation/Value").text=="无主站","真正星图点选新井，独立显示虚构阵营、压力和无站")
	await _close()
	var save := RpgSession.save_game(FOCUS)
	check(save.ok,"从实际 RPG 场景写入任务处理中档："+save.get("reason",""))
	var reference := FileAccess.open("user://expected_security_v7.txt",FileAccess.WRITE)
	reference.store_string("%d/%d/%d" % [crew.due,sec.serial,sec.pressure])
	reference.close()
	if current_scene: current_scene.queue_free()
	await process_frame

func _resume() -> void:
	var reference := FileAccess.open("user://expected_security_v7.txt",FileAccess.READ)
	if not reference:
		check(false,"没有前一 Godot 进程的独立对照数据")
		return
	var expected := reference.get_as_text()
	var loaded := RpgSession.continue_saved_game(FOCUS)
	check(loaded.ok,"另一进程按正式继续进入原公开区域："+loaded.get("reason",""))
	if not loaded.ok: return
	var s := RpgSession.state
	var sec := s.public_security
	var crew := sec.crews[A] as PublicSecurityCrew
	var on_scene := await _current(SILT)
	check(on_scene and crew.location==SILT and crew.phase==PublicSecurityCrew.Phase.ON_DUTY
		and "%d/%d/%d" % [crew.due,sec.serial,sec.pressure]==expected,"船队任务、现场和称号独立恢复，没有重置压力")
	var before := sec.pressure
	for attempt in 6:
		if crew.phase!=PublicSecurityCrew.Phase.ON_DUTY: break
		advance(s,1)
	check(crew.phase==PublicSecurityCrew.Phase.RETURNING and crew.completed==1 and sec.visits_resolved==1 and sec.pressure<before,
		"仅确认抽象秩序进度降低压力，记录一次公开验收")
	# 选一个真实港，故障后测试公共队伍不会进不可用的港。
	var old_base := crew.base
	check(s.remove_station(old_base),"测试港口被关闭")
	advance(s,crew.due-s.clock.cycle)
	check(crew.phase==PublicSecurityCrew.Phase.RETURNING and crew.base!=old_base and sec.public_berth(s,GOVERNMENT,crew.base),
		"在返航时自动选择可接收的非敌对母港")
	advance(s,crew.due-s.clock.cycle)
	check(crew.phase==PublicSecurityCrew.Phase.REPAIR and crew.due==s.clock.cycle+12,"免费维修照实际周期")
	s.current_well_id = s.station_well(crew.base)
	s.docked_station_id = crew.base
	check(not sec.expedite(s,&"player",A).ok,"没有普通物资不会加速")
	s.cargo[CivilianSupply.COMPONENT] = 2
	var repair_board := await _board(s,SILT)
	_pick(repair_board.get_node("%Crew"),A)
	(repair_board.get_node("%Repair") as Button).pressed.emit()
	check(crew.due==s.clock.cycle+3 and s.cargo_qty(CivilianSupply.COMPONENT)==0
		and not sec.expedite(s,&"player",A).ok,"真实 UI 消耗两组零件并禁止重复加速")
	await _close()
	advance(s,3)
	check(crew.phase==PublicSecurityCrew.Phase.READY and crew.condition==100,"三周期实际恢复原队而非产生新资产")
	var low := sec.crews[B] as PublicSecurityCrew
	low.condition = 14 # 可控低可用度夹具，结果仍经实际抽象值勤状态机。
	check(sec.assign(s,&"player",B,SILT).ok,"低可用度备用队仍由当前代表明示授权")
	for step in 30:
		if low.phase==PublicSecurityCrew.Phase.LOST: break
		advance(s,1)
	check(low.phase==PublicSecurityCrew.Phase.LOST and not sec.assign(s,&"player",B,GLASS).ok
		and not sec.expedite(s,&"player",B).ok,"永久损失不可通过改派或物资复活，其它民用船不受影响")
	# 政治链以既有政府对外民事提案为来源。
	var cabinet := s.governance.governments[GOVERNMENT] as GovernmentState
	var capital := s.governance.region(cabinet.capital)
	s.ledger.external(capital.treasury,250,"测试地方对等协商实有财政")
	var authority := s.peer_claims.authorize(s,&"player",GOVERNMENT)
	var claim := s.peer_claims.propose(s,&"player",GOVERNMENT,AMBER,PeerClaim.Kind.CLAIM,0)
	check(authority.ok and claim.ok,"走既有政府对等协商产生实际争议："+authority.reason+" / "+claim.reason)
	advance(s,2)
	check(sec.relation(s)==PublicSecurityOrder.Relation.DISPUTE
		and not sec.escalate(s,&"player",GOVERNMENT,AMBER,false,false).ok,"局部争议不是战争，缺明确确认不升级")
	var political := await _board(s,AMBER)
	var private_operator := s.get_station_operator(&"forge_station")
	var holder := s.governance.region(AMBER).holder
	(political.get_node("%Confirm") as CheckBox).button_pressed = true
	(political.get_node("%Regional") as Button).pressed.emit()
	check(sec.relation(s)==PublicSecurityOrder.Relation.REGIONAL_WAR and not sec.public_berth(s,GOVERNMENT,&"forge_station")
		and sec.public_berth(s,GOVERNMENT,&"red_iron_station") and not sec.escalate(s,&"player",GOVERNMENT,AMBER,true,true).ok,
		"实际页面限定本区公共权限，不能立刻扩大到其他井")
	advance(s,4)
	(political.get_node("%Confirm") as CheckBox).button_pressed = true
	(political.get_node("%Whole") as Button).pressed.emit()
	check(sec.relation(s)==PublicSecurityOrder.Relation.GLOBAL_WAR and not sec.public_berth(s,GOVERNMENT,&"red_iron_station")
		and sec.public_berth(s,GOVERNMENT,&"tide_port") and s.get_station_operator(&"forge_station")==private_operator
		and s.governance.region(AMBER).holder==holder and same_accounts(s),"再次明确授权只变双边公共权限，不动私产、治权或总账")
	await _close()
	var world := await _visit(SILT)
	var conflict_save := RpgSession.save_game(POLITICS)
	check(world and conflict_save.ok,"政治标记从正式星区写入实际磁盘："+conflict_save.get("reason",""))
	political = await _board(s,AMBER)
	(political.get_node("%Truce") as Button).pressed.emit()
	check(not sec.truce_request.is_empty() and sec.relation(s)==PublicSecurityOrder.Relation.GLOBAL_WAR,
		"提交停战不等于对等同意")
	advance(s,2)
	check(sec.relation(s)==PublicSecurityOrder.Relation.TRUCE and sec.public_berth(s,GOVERNMENT,&"red_iron_station")
		and sec.truce_request.is_empty(),"对方明确签署后恢复公共泊位，不改变原机构/资产")
	advance(s,24)
	check(sec.relation_state==PublicSecurityOrder.Relation.NEUTRAL and sec.relation(s)==PublicSecurityOrder.Relation.DISPUTE
		and s.governance.region(SILT)==null,"停战期满按已有争议审视，不自动升级、也不宣称控有无站区域")
	await _close()
	if current_scene: current_scene.queue_free()
	await process_frame

func _politics() -> void:
	var persisted := RpgSession.continue_saved_game(POLITICS)
	check(persisted.ok,"第三独立进程继续政治存档："+persisted.get("reason",""))
	if not persisted.ok: return
	var actual := await _current(SILT)
	var s := RpgSession.state
	var board := s.public_security
	check(actual and board.relation(s)==PublicSecurityOrder.Relation.GLOBAL_WAR \
		and board.relation_scope==AMBER and board.docket[0].action==&"global" and s.governance.region(SILT)==null,
		"政治状态、范围与公示记录跨进程保留，不把无站区改写成认可辖区")
	check(not board.public_berth(s,GOVERNMENT,&"red_iron_station") and board.public_berth(s,GOVERNMENT,&"tide_port")
		and s.market_for(&"red_iron_station")!=null,"继续后只恢复公方准入限制，私人市场没有关闭")
	advance(s,1)
	check(board.relation(s)==PublicSecurityOrder.Relation.GLOBAL_WAR,"单次进入/时间流逝不会自动改写已授权政治状态")
	if current_scene: current_scene.queue_free()
	await process_frame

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

func _board(s: UniverseState,zone: StringName) -> PublicSecurityDesk:
	var request := TabletOpenRequest.new(&"governance",&"link",String(zone))
	request.well_id = zone
	await _open(s,request)
	return shell.get_active_app_node().get_node("%PublicSecurity") as PublicSecurityDesk

func _pick(picker: OptionButton, item: StringName) -> void:
	for index in picker.item_count:
		if picker.get_item_metadata(index)==item:
			picker.select(index)
			picker.item_selected.emit(index)
			break

func _visit(target: StringName) -> GravityWellGround:
	if not RpgSession.enter_gravity_well(target): return null
	return await _current(target)

func _current(target: StringName) -> GravityWellGround:
	for frame in 86:
		var view := current_scene as GravityWellGround
		if view and view._well and view._well.well_id==target: return view
		await process_frame
	return null
