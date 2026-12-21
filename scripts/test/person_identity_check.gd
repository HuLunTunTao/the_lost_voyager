extends "res://scripts/test/governance_test_kit.gd"

const QUEST := &"quest_startup_cells"
const SITE := EnclaveWatch.SITE
const FILE := "user://person_identity_discovered.sav"

func _run() -> void:
	RpgSession.set_process(false)
	var stage := OS.get_environment("VOYAGER_IDENTITY_STAGE")
	match stage:
		"write": await _meet_and_revisit()
		"resume": await _resume()
		"legacy": await _legacy()
		"guards": _guards()
		_: check(false,"需要明确的独立运行阶段")
	if current_scene: current_scene.queue_free()
	await process_frame
	done("person_identity/"+stage)

func _meet_and_revisit() -> void:
	RpgSession.start_new_session()
	var station := await _station()
	check(station!=null,"正式新局进入有角色的启明港")
	if not station: return
	var s := RpgSession.state
	var population := s.people.size()
	check(station.validate_cast().is_empty(),"站内实际四个具名交互与同一目录及委托 ID 一致")
	check(not s.people.xingjian.known and s.quest_for(QUEST).status==RpgQuestState.Status.AVAILABLE
		and not s.knowledge().can_open("person/xingjian"),"初次到港没有预先解锁人物任务或档案")
	station.trigger_interactable(&"news_board")
	await process_frame
	var tablet := station._active_modal as TabletShell
	var social := tablet.get_active_app_node() as SocialPanel if tablet else null
	check(social!=null,"由公共资讯入口进入原社交应用")
	if not social: return
	for id in ["xingjian","npc_xingjian","小明","person/xingjian","ghost","silt_nacre"]:
		social.open_person(id)
	check(not social._dossier.visible and social._person_id.is_empty() and not s.people.xingjian.known
		and not s.people.silt_nacre.known and s.people.size()==population,
		"深链、场景别名和姓名不能越过发现，也不生成新人")
	social.open_person("player")
	check(social._dossier.visible and social._dossier.person_id=="player","本人档案仍可查看")
	station.close_active_modal()
	await process_frame
	station.trigger_interactable(&"npc_xingjian")
	await process_frame
	var dialogue := station._active_modal as DialoguePanel
	var person := s.people.xingjian as PersonState
	check(dialogue and dialogue._name_label.text=="小明" and dialogue.speaker_person_id==person.id
		and person.known and s.knowledge().can_open("person/xingjian"),"真实对话同时公开同一 ID 的社交和知识库档案")
	if not dialogue: return
	(dialogue._choices_box.get_child(0) as Button).pressed.emit()
	await process_frame
	check(s.quest_for(QUEST).status==RpgQuestState.Status.ACTIVE and s.quest_for(QUEST).giver_person_id==StringName(person.id),
		"真实接单的委托人不是显示名或交互节点别名")
	station.open_tablet(&"quest",String(QUEST))
	await process_frame
	tablet = station._active_modal as TabletShell
	check(await _giver_dossier(tablet,s),"已接任务名牌打开同一真实社交档案")
	station.close_active_modal()
	await process_frame
	station.trigger_interactable(&"npc_xingjian")
	await process_frame
	dialogue = station._active_modal as DialoguePanel
	check(dialogue and dialogue.speaker_person_id==person.id and s.people.xingjian==person and s.people.size()==population,
		"用场景别名再次对话不建立重复人物")
	station.close_active_modal()
	await process_frame
	var ground := await _visit(SITE)
	check(ground and ground._world_objects.has_node("PublicGreyRoster"),"真实无站场景有实际放置的公开值班标志")
	if not ground: return
	var marker := ground._world_objects.get_node("PublicGreyRoster") as EnclaveRosterMarker
	check(marker.get_child(0).text.begins_with("公开通联") and not s.people.silt_nacre.known,"初访只公开岗位，不提前解锁具名档案")
	var button := ground._top_bar.find_child("EnclaveContact",true,false) as Button
	if not button:
		check(false,"真实驾驶舱公开联络按钮未载入")
		return
	button.pressed.emit()
	await process_frame
	var exchange := ground._active_modal as EnclaveExchange
	check(exchange and s.people.silt_nacre.known and marker.get_child(0).text.begins_with("珂汐")
		and exchange.get_node("%Roster").get_child(0).get_node("Name").text=="珂汐",
		"真实联络后名牌、面板与目录显示同一已发现身份")
	if not exchange: return
	(exchange.get_node("%Handshake") as Button).pressed.emit()
	(exchange.get_node("%Close") as Button).pressed.emit()
	await process_frame
	advance(s,2)
	check(s.enclave_watch.stage==EnclaveWatch.Stage.PASSAGE,"通过现有公开对话开始一次非作战轮值交接")
	advance(s,s.enclave_watch.next_at-s.clock.cycle)
	check(s.enclave_watch.episode==2 and not s.enclave_watch.greeted and marker.get_child(0).text.begins_with("珂汐"),
		"换班改变当值岗，不重新匿名化已认识的人")
	check(await _visit(CivilianOperations.FIELD)!=null,"进入另一实际场景后重新创建原来的值班标志")
	ground = await _visit(SITE)
	check(_known_enclave(ground) and s.people.size()==population and not s.people.bailu.known,
		"再次进入场景仍用原身份，不给其他人自动解锁")
	check(RpgSession.save_game(FILE).ok,"通过真正现场入口保存发现与当班状态")

func _resume() -> void:
	var result := RpgSession.continue_saved_game(FILE)
	check(result.ok,"另一 Godot 进程正式打开同一现场存档")
	if not result.ok: return
	var ground := await _ground(SITE)
	var s := RpgSession.state
	check(_known_enclave(ground) and s.enclave_watch.episode==2 and not s.enclave_watch.greeted
		and s.people.silt_nacre.known and not s.people.bailu.known,"续档保留见过的人，不揭开没见过的人")
	if not ground: return
	var target := TabletOpenRequest.new(&"quest",&"link",String(QUEST))
	ground.open_tablet(&"quest",false,{"request":target})
	await process_frame
	check(await _giver_dossier(ground._active_modal as TabletShell,s),"保存前的真实委托续档仍连接相同人物档案")
	ground.close_active_modal()
	await process_frame

func _legacy() -> void:
	var filename := OS.get_environment("VOYAGER_IDENTITY_LEGACY")
	var digest := FileAccess.get_sha256(filename)
	var result := RpgSession.continue_saved_game(filename)
	check(result.ok and result.migrated_from==RpgSaveStore.PUBLIC_RACK_VERSION and digest==FileAccess.get_sha256(filename),
		"真实旧版 v16 在内存补入空联络案卷，既有人物档源文件不改")
	if not result.ok: return
	var station := await _station()
	var s := RpgSession.state
	check(s.people.xiaohu.known and s.people.xiaohu.willing and s.people.xiaohu.health_of_relation==20
		and s.people.xiaohu.job=="船长" and s.people.xiaohu.vessel=="express1"
		and s.people.xingjian.known and not s.people.bailu.known and not s.people.silt_nacre.known,
		"旧档保留合作、20 关系、职务、所驾资产及未认识状态")
	if not station: return
	station.open_tablet(&"quest",String(QUEST))
	await process_frame
	check(await _giver_dossier(station._active_modal as TabletShell,s),"正式旧档里的委托连到同一档案")
	station.close_active_modal()
	await process_frame

func _guards() -> void:
	var s := UniverseState.create_new()
	var named := StationInterior.NAMED_DIALOGUES.duplicate(true)
	var ids: Array[StringName] = [&"npc_lingyin",&"npc_xingjian",&"npc_ajiu",&"npc_bailu"]
	check(PersonDirectory.validate_cast(s,"authoring",ids,named).is_empty(),"正式角色与明确的任务归属一致")
	ids.append(&"npc_xingjian")
	check(not PersonDirectory.validate_cast(s,"authoring",ids,named).is_empty(),"重复交互放置不能被忽略")
	ids.pop_back()
	named[&"npc_xingjian"].person = "bailu"
	check(PersonDirectory.validate_cast(s,"authoring",ids,named).size()==2,"不得冒用其他人的交互和委托")
	named[&"npc_xingjian"].person = "xingjian"
	named[&"npc_xingjian"].quest = &"unknown_quest"
	check(PersonDirectory.validate_cast(s,"authoring",ids,named).size()==1,"禁止未登记的委托引用")
	named[&"npc_xingjian"].quest = QUEST
	named[27] = false
	check(PersonDirectory.validate_cast(s,"authoring",ids,named).size()==1,"异常类型的作者绑定给出校验错误")
	named.erase(27)
	ids.append(&"anonymous_broadcast")
	check(PersonDirectory.validate_cast(s,"authoring",ids,named).size()==1,"新增演员必须明确具名或匿名")
	check(PersonDirectory.validate_cast(s,"authoring",ids,named,[&"anonymous_broadcast"]).is_empty()
		and not PersonDirectory.discover(s,"anonymous_broadcast") and not PersonDirectory.discover(s,"npc_xingjian")
		and not PersonDirectory.discover(s,"小明") and not s.people.xingjian.known,
		"匿名、别名或显示名不是创建身份或发现人物的权限")
	check(not PersonDirectory.validate_cast(s,"authoring",ids,named,[&"npc_xingjian"]).is_empty(),"具名角色不能同时宣称匿名")

func _giver_dossier(tablet: TabletShell,s: UniverseState) -> bool:
	if not tablet or tablet.active_app_id()!=&"quest": return false
	var board := tablet.get_active_app_node()
	var link := board.get_node("%Giver") as LinkButton
	if not link or not link.is_visible_in_tree() or link.disabled or not link.text.contains("小明"): return false
	link.pressed.emit()
	await process_frame
	var social := tablet.get_active_app_node() as SocialPanel
	return tablet.active_app_id()==&"social" and social and social._dossier.visible \
		and social._dossier.person_id==String(s.quest_for(QUEST).giver_person_id) and social._dossier.get_node("%Title").text=="小明"

func _known_enclave(ground: GravityWellGround) -> bool:
	if not ground: return false
	var marker := ground._world_objects.get_node_or_null("PublicGreyRoster") as EnclaveRosterMarker
	return marker!=null and marker.get_child(0).text.begins_with("珂汐")

func _station() -> StationInterior:
	for frame in 85:
		if current_scene is StationInterior: return current_scene as StationInterior
		await process_frame
	return null

func _visit(well: StringName) -> GravityWellGround:
	if not RpgSession.enter_gravity_well(well): return null
	return await _ground(well)

func _ground(well: StringName) -> GravityWellGround:
	for frame in 85:
		var ground := current_scene as GravityWellGround
		if ground and ground._well and ground._well.well_id==well:
			await process_frame
			return ground
		await process_frame
	return null
