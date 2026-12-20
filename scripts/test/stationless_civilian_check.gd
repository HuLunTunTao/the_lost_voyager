extends "res://scripts/test/governance_test_kit.gd"

const FIELD := CivilianOperations.FIELD
const JOB := CivilianOperations.FIELD_TASK
const HOME := &"shattered_rim"
const SAVE := "user://v5_stationless_duty.sav"

func _run() -> void:
	var stage := OS.get_environment("VOYAGER_FIELD_STAGE")
	if stage=="resume":
		await _resume()
	else:
		await _write()
	done("stationless_civilian/"+stage)

func _write() -> void:
	var filename := OS.get_environment("VOYAGER_AUTHENTIC_V4")
	var digest := FileAccess.get_sha256(filename)
	var legacy := RpgSaveStore.read(filename)
	check(legacy.ok and legacy.get("migrated_from",0)==4 and FileAccess.get_sha256(filename)==digest,
		"实际 v4 启动续档新增声明世界但不写回原文件："+legacy.get("reason",""))
	if not legacy.ok: return
	var s: UniverseState = legacy.state
	check(s.get_well(FIELD) and s.get_well(FIELD).stations.is_empty() and s.get_well(HOME).connected_wells.has(FIELD)
		and s.get_well(FIELD).connected_wells.has(HOME) and s.market_for(&"")==null,
		"正式星区只有航门没有伪造主站市场，老档迁移有双向航线")
	check(s.civil_ops.field.status==0 and s.provisioning.stored[&"green_ear"]==CivilianProvisioning.SOURCES[&"green_ear"].limit,
		"无虚构驻守任务和仓库消耗历史")
	var firm := charter_company(s,"环境测量联合队")
	var ship := s.enterprise.assets(s,firm).front() as ConvoyState
	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s)
	root.add_child(shell)
	await process_frame
	var request := TabletOpenRequest.new(&"enterprise",&"link",firm)
	request.page = &"assets"
	shell._navigate(request)
	await process_frame
	var desk := shell.get_active_app_node().find_child("CivilianOps",true,false) as CivilianOpsDesk
	check(desk!=null,"企业资产页实际加载民用派遣")
	if not desk: return
	var options := desk.get_node("%Task") as OptionButton
	for i in options.item_count:
		if options.get_item_metadata(i)==JOB:
			options.select(i)
			options.item_selected.emit(i)
			break
	var assign := desk.get_node("%Assign") as Button
	check(options.get_selected_metadata()==JOB and not assign.disabled and "无站" in options.get_item_text(options.selected),
		"通过工作台可选择无目的泊位的值守")
	assign.pressed.emit()
	var order := s.civil_ops.jobs.get(ship.id) as CivilianJob
	check(order and order.site==&"" and order.phase==CivilianJob.Phase.OUTBOUND and s.civil_ops.excluded(ship.id),
		"授权派遣占用真实经营船，不进入货运排程")
	shell.restore_time()
	shell.queue_free()
	await process_frame
	if not order: return
	advance(s,order.due-s.clock.cycle)
	check(order.phase==CivilianJob.Phase.WORKING and s.civil_ops.field_presence(s).ship==ship.id,
		"服务队无需玩家进井也能到场")
	RpgSession.state = s
	var first := await _visit(FIELD)
	check(first and first._world_objects.get_node("CivilianField").ship_id==ship.id and first._station_nodes.is_empty(),
		"实际井场景显示在场船标记，始终无空间站")
	var first_id := first.get_instance_id() if first else 0
	var leave := await _visit(HOME)
	var stepped_out := leave!=null and not leave._world_objects.has_node("CivilianField")
	var revisit := await _visit(FIELD)
	check(stepped_out and revisit and revisit.get_instance_id()!=first_id and s.civil_ops.field_presence(s).ship==ship.id
		and revisit._world_objects.get_node("CivilianField").ship_id==ship.id,
		"离开再进仍读同一值守记录，非场景临时生成")
	check(RpgSession.save_game(SAVE).ok,"由游戏保存入口在现场写盘")
	var exp := FileAccess.open("user://v5_field_expected.txt", FileAccess.WRITE)
	exp.store_string("%s/%d" % [ship.id,order.due])
	exp.close()
	current_scene.queue_free()
	await process_frame

func _resume() -> void:
	var file := FileAccess.open("user://v5_field_expected.txt",FileAccess.READ)
	if not file:
		check(false,"未找到写盘阶段的独立记录")
		return
	var expected := file.get_as_text()
	var read := RpgSession.continue_saved_game(SAVE)
	check(read.ok,"另一实际 Godot 会话进入原来现场："+read.get("reason",""))
	if not read.ok: return
	var ground := await _current(FIELD)
	var s := RpgSession.state
	var value := s.civil_ops.field_presence(s)
	var order := s.civil_ops.jobs.get(value.ship) as CivilianJob
	check(ground and order and "%s/%d" % [value.ship,order.due]==expected
		and ground._world_objects.get_node("CivilianField").ship_id==value.ship,
		"新进程恢复原船标记、工作截止时间和实地场景")
	if not order: return
	var closed_port := order.home
	var operator := s.get_station_operator(closed_port)
	check(s.remove_station(closed_port),"故障母港测试")
	advance(s,order.due-s.clock.cycle)
	check(order.phase==CivilianJob.Phase.RETURNING and order.home!=closed_port and s.civil_ops.permits_berth(s,order.company,order.home)
		and s.civil_ops.field.status==3 and s.civil_ops.field_presence(s).ship==&"","目标没有泊位也能完成，回程避开失效母港")
	var beacon := ground._world_objects.get_node("CivilianField") as CivilianFieldMarker
	check(beacon.ship_id==&"" and not beacon.get_node("%CivilianShip").visible
		and beacon.get_node("%Brief").text.contains("浮标持续在线"),"完成后船标消失，公共设施状态仍可见")
	advance(s,order.due-s.clock.cycle)
	check(order.phase==CivilianJob.Phase.COMPLETE and not s.civil_ops.excluded(order.ship)
		and s.ledger.balances.has(operator) and same_accounts(s),"完成后船归还资产而非新生成")
	check(not s.civil_ops.available(s,JOB),"冷却期间不能重复领取")
	advance(s,26)
	check(s.civil_ops.available(s,JOB) and s.civil_ops.field.departures==1,"重新值守资格与持久历史分开")
	current_scene.queue_free()
	await process_frame

func _visit(target: StringName) -> GravityWellGround:
	if not RpgSession.enter_gravity_well(target): return null
	return await _current(target)

func _current(target: StringName) -> GravityWellGround:
	for i in 85:
		var scene := current_scene as GravityWellGround
		if scene and scene._well.well_id==target: return scene
		await process_frame
	return null
