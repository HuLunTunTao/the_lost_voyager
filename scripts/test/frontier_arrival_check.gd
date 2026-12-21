extends "res://scripts/test/supply_route_playthrough_check.gd"

const RIM := &"shattered_rim"
const OUTPOST := &"shattered_outpost"
const SILT := &"silt_haven"
const BUY := &"fusion_cell"
const DOCK_FILE := "user://frontier_safe_dock.sav"
const SILT_FILE := "user://frontier_safe_radio.sav"

func _run() -> void:
	RpgSession.set_process(false)
	var mode := OS.get_environment("VOYAGER_FRONTIER_STAGE")
	match mode:
		"rim": await _first_dock()
		"silt": await _ordinary_arrival()
		"reopen": await _reopen_radio()
		_: check(false,"需明确到港、到访或续档阶段")
	_close()
	if current_scene: current_scene.queue_free()
	await process_frame
	done("frontier_arrival/"+mode)

func _first_dock() -> void:
	RpgSession.start_new_session()
	await _frames()
	var s := RpgSession.state
	var station := current_scene as StationInterior
	check(station and s.credits==UniverseState.INITIAL_CREDITS and s.cargo.is_empty()
		and s.current_well_id==&"qiming_hub","常规启明港开局，不预置货物、权限或身份")
	if not station: return
	station.open_tablet(&"starmap")
	await _frames()
	var shell := _tablet()
	var map := shell.get_active_app_node() as StarmapPanel if shell else null
	check(map!=null,"从真实开局打开当前星图")
	if not map: return
	map._select_well(SILT)
	var fictional := s.get_well(SILT)
	var rim := s.get_well(RIM)
	var from_map := map.get_node("%Summary") as Label
	var facts := map.get_node("%FieldPresence") as Label
	check(fictional and fictional.stations.is_empty() and not s.governance.region(SILT)
		and map.get_node("%MainStation/Value").text=="无主站"
		and from_map.text.contains("无站") and facts.text.contains("灰帆"),
		"沉沙湾是星图上的无站公开活动区，不是停靠点或默认治权组织")
	var local_brief := String(from_map.text)+" "+String(facts.text)
	var candidate_brief := map.get_node_or_null("%CivilianArrival") as Control
	if candidate_brief:
		for child in candidate_brief.find_children("*","Label",true,false):
			if child.is_visible_in_tree(): local_brief += " "+child.text
	print("FRONTIER MAP siltharbor=",local_brief.replace("\n"," | "))
	check(candidate_brief and candidate_brief.is_visible_in_tree()
		and local_brief.contains("驾驶舱") and local_brief.contains(EnclaveWatch.RADIO_TITLE)
		and local_brief.contains("不能停靠") and candidate_brief.find_children("*","Button",true,false).is_empty(),
		"出发前只读提示对应实际驾驶舱联络，明确不能停靠且未发明远程按钮")
	map._select_well(RIM)
	check(rim and rim.primary() and rim.primary_station_id==OUTPOST and rim.primary().dockable
		and not rim.primary().walkable and map.get_node("%MainStation/Value").text.contains("接驳站")
		and s.get_station_operator(OUTPOST)==&"shattered_freeport",
		"碎星边缘是有实体、可接驳而非步行的旧港市场，不等于沉沙湾")
	check(not candidate_brief or not candidate_brief.visible,"切换目的地后不把沉沙湾公开联络贴到真实港口")
	_close()
	var terminal := await _dock(OUTPOST)
	if not terminal: return
	var market := s.market_for(OUTPOST)
	check(terminal._station_id==OUTPOST and s.docked_station_id==OUTPOST and market!=null,
		"实际碎星接驳进入正常市场，而不是剧情页或沉沙湾")
	var commodity := BUY
	if s.buy_limits(OUTPOST,commodity).max<1:
		commodity = &"red_iron_ore"
	check(s.buy_limits(OUTPOST,commodity).max>=1,"真实有可购买的现货与余额")
	var funds := s.credits
	var price := int(s.preview_buy(OUTPOST,commodity,1).total)
	if not _trade(terminal,commodity,1,true): return
	check(s.credits==funds-price and s.cargo_qty(commodity)==1 and same_accounts(s),"接驳真实收货，玩家余额与本地报价同一笔")
	check(not s.people.silt_nacre.known and s.enclave_watch.episode==1
		and s.enclave_watch.stage==EnclaveWatch.Stage.OBSERVED,
		"停靠碎星市场不解锁另一个井空域的灰帆人物，也不启动报告")
	check(RpgSession.save_game(DOCK_FILE).ok,"保留真实碎星接驳现场、货物和行情票据")
	print("FRONTIER RIM station=",s.docked_station_id," cargo=",s.cargo," cash=",s.credits)

func _ordinary_arrival() -> void:
	var result := RpgSession.continue_saved_game(DOCK_FILE)
	check(result.ok,"新进程从已购买货物的实际碎星泊位继续")
	if not result.ok: return
	await _frames()
	var s := RpgSession.state
	var shell := _tablet()
	var terminal := shell.get_active_app_node() as TradePanel if shell else null
	check(current_scene is GravityWellGround and s.docked_station_id==OUTPOST and terminal
		and terminal._station_id==OUTPOST and not s.cargo.is_empty(),
		"真实碎星泊位续档重新进入原市场终端；未跳去步行场景或另一口岸")
	check(not s.people.silt_nacre.known and s.enclave_watch.episode==1,
		"港口读档不先公开陌生的通信成员")
	check(await _travel(SILT),"沿现有星门逐跳实际从碎星到沉沙湾")
	var ground := current_scene as GravityWellGround
	if not ground or s.current_well_id!=SILT: return
	await _frames()
	var marker := ground._world_objects.get_node_or_null("PublicGreyRoster") as EnclaveRosterMarker
	var radio := ground._top_bar.find_child("EnclaveContact",true,false) as Button
	check(marker and radio and radio.text==EnclaveWatch.RADIO_TITLE and radio.is_visible_in_tree()
		and s.last_well_entry_mode==&"jump_gate"
		and ground._station_nodes.is_empty() and s.docked_station_id==&"",
		"真正跃迁抵达后未搬动新场景船位：公开联络已在驾驶舱可用，且没有泊位")
	check(marker and marker.get_child(0).text.begins_with("公开通联")
		and not s.people.silt_nacre.known and not s.knowledge().can_open("person/silt_nacre"),
		"到达只看得见匿名公共值班标记；没有先解锁具名档案")
	var wallet := s.credits
	var carried := s.cargo.duplicate(true)
	ground.request_dock()
	check(s.docked_station_id==&"" and not _tablet() and s.cargo==carried and s.credits==wallet,
		"在无站区按停靠不会假开港口/市场或改动资金货物")
	if not radio: return
	radio.pressed.emit()
	await _frames()
	var channel := ground._active_modal as EnclaveExchange
	check(channel and channel.get_node("%Roster").get_child_count()==3
		and s.people.silt_nacre.known and s.knowledge().can_open("person/silt_nacre")
		and marker.get_child(0).text.begins_with("珂汐"),
		"和平联络通过真实界面认识三位值班人员，标志、面板和公开档案同一 ID")
	if not channel: return
	var contacted := s.enclave_watch.entries.size()
	radio.pressed.emit()
	await process_frame
	check(not ground._can_contact_enclave() and ground._active_modal==channel and s.enclave_watch.entries.size()==contacted,
		"即使旧按钮还在底层，同一个联络模态不重复开启或登记")
	var cash := s.credits
	var row_count := s.enclave_watch.entries.size()
	(channel.get_node("%Handshake") as Button).pressed.emit()
	(channel.get_node("%Close") as Button).pressed.emit()
	await _frames()
	check(s.enclave_watch.stage==EnclaveWatch.Stage.OFFERED and s.enclave_watch.entries.size()==row_count+1
		and s.credits==cash and s.cargo==carried,
		"自愿通行询问只记本班一条公开记录，不扣费、不锁定船舶或货物")
	check(RpgSession.save_game(SILT_FILE).ok,"写下无站现场待回应对话")
	print("FRONTIER SILT entered=",s.last_well_entry_mode," marker=",marker!=null," unresolved=",s.enclave_watch.stage," local_stations=",ground._station_nodes.size()," radio=",radio.visible)

func _reopen_radio() -> void:
	var read := RpgSession.continue_saved_game(SILT_FILE)
	check(read.ok,"第三个正常速度 Godot 进程重开现场待回应")
	if not read.ok: return
	await _frames()
	var s := RpgSession.state
	var ground := current_scene as GravityWellGround
	var marker := ground._world_objects.get_node_or_null("PublicGreyRoster") as EnclaveRosterMarker if ground else null
	var radio := ground._top_bar.find_child("EnclaveContact",true,false) as Button if ground else null
	check(s.current_well_id==SILT and ground and marker and radio and radio.is_visible_in_tree()
		and s.docked_station_id==&"" and s.enclave_watch.stage==EnclaveWatch.Stage.OFFERED
		and s.people.silt_nacre.known and marker.get_child(0).text.begins_with("珂汐"),
		"真正无站现场续档仍显示之前认识的联络团队，待回应不重放为新认识")
	if not ground or not radio: return
	var before := s.enclave_watch.entries.size()
	var remain := s.enclave_watch.next_at-s.clock.cycle
	if remain>0: advance(s,remain)
	check(s.enclave_watch.stage==EnclaveWatch.Stage.PASSAGE and s.enclave_watch.entries.size()==before+1
		and not s.governance.region(SILT),
		"只随游戏时钟得到本班和平通行，未创建地方治权")
	var revision := s.enclave_watch.revision
	radio.pressed.emit()
	await _frames()
	var channel := ground._active_modal as EnclaveExchange
	check(channel and s.enclave_watch.revision==revision and s.people.silt_nacre.known
		and channel.get_node("%State").text.contains("通行"),"同一公开状态重开可见，不再次生成询问")
	if channel:
		(channel.get_node("%Close") as Button).pressed.emit()
		await _frames()
	if not await _travel(&"glass_shoal"): return
	var passage_unchanged := s.enclave_watch.stage==EnclaveWatch.Stage.PASSAGE and s.enclave_watch.revision==revision
	var away := current_scene as GravityWellGround
	check(away and not away._world_objects.has_node("PublicGreyRoster") and passage_unchanged,
		"离开不会把只属于沉沙湾的公开人物标记复制到邻井，也不会撤销该记录")
	check(await _travel(SILT),"从实际归航路径再次进入原井")
	await _frames()
	ground = current_scene as GravityWellGround
	marker = ground._world_objects.get_node_or_null("PublicGreyRoster") as EnclaveRosterMarker if ground else null
	check(marker and marker.get_child(0).text.begins_with("珂汐")
		and s.enclave_watch.stage==EnclaveWatch.Stage.PASSAGE and s.enclave_watch.revision==revision,
		"真实返航重建实体标志，仍使用唯一持久名单、现场剧情及当前班次")
