extends "res://scripts/test/enterprise_checks.gd"

func _key(code: Key) -> void:
	for down: bool in [true,false]:
		var event := InputEventKey.new()
		event.keycode = code
		event.pressed = down
		root.push_input(event,true)
	await process_frame

func _capture(label: String) -> void:
	if DisplayServer.get_name() == "headless":
		return
	await create_timer(0.4).timeout
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("res://.godot/"+label+".png")

func _run() -> void:
	RpgSession.start_new_session()
	for i in 8:
		await process_frame
	var station := current_scene as StationInterior
	var s := RpgSession.state
	var dev: Node = station._developer_tools
	var tabs := dev.find_children("*","TabContainer",true,false)[0] as TabContainer
	var ui := dev.find_child("OrganizationTools",true,false)
	check(tabs.get_tab_count() == 5 and dev._entity_marker == null,"港内不建飞行工具")
	await _key(KEY_F10)
	check(dev._open and PlayerInputService.top_modal() == &"developer_tools","F10 打开")
	await _key(KEY_ESCAPE)
	check(not dev._open and not PlayerInputService.has_open_modal(),"Esc 恢复行走")
	await _key(KEY_F10)
	var cash := s.credits
	var rows := s.equity.owners.duplicate(true)
	ui.get_node("%Apply").pressed.emit()
	var access := OrganizationAccess.new(s)
	check(access.controls(ui.HOLDING) and access.controls(ui.FREIGHT),"联合控股")
	check(access.commands(s.military[ui.GUARD]),"间接控制警备队")
	check(s.knowledge().can_open("military/debug_guard"),"新军团入库")
	var funds := s.ledger.cash(ui.FREIGHT)
	ui.get_node("%Apply").pressed.emit()
	check(funds == s.ledger.cash(ui.FREIGHT) and cash == s.credits,"重复应用不增资")
	ui.get_node("%Profit").pressed.emit()
	ui.get_node("%Manager").pressed.emit()
	var payout := s.enterprise.distribute(s,"player",ui.FREIGHT,1000,s.enterprise.quote(s))
	check(payout.ok and s.ledger.cash("qiming_civil") == 250 and s.credits == cash,"政府股息单独入账")
	ui.get_node("%Manager").pressed.emit()
	await _capture("station_tools")
	ui.get_node("%Lead").pressed.emit()
	check(not OrganizationAccess.new(s).controls(ui.FREIGHT),"卸任失权")
	for index in range(1,6):
		ui.get_node("%Preset").select(index)
		ui.get_node("%Apply").pressed.emit()
		check(OrganizationAccess.new(s).controls(ui.FREIGHT) == (index <= 2),"预设 %d" % index)
	for id in rows:
		check(s.equity.owners[id] == rows[id],"原企业股权 "+str(id))
	ui.get_node("%Manager").pressed.emit()
	check(s.enterprise.authorized(s,ui.FREIGHT),"无持股经理")
	ui.get_node("%Ship").pressed.emit()
	check(s.enterprise.assets(s,ui.FREIGHT).size() == 1,"交付首艘船")
	ui.get_node("%Manager").pressed.emit()
	check(not s.enterprise.authorized(s,ui.FREIGHT),"退出经理")
	ui.get_node("%Superior").select(0)
	ui.get_node("%Reassign").pressed.emit()
	check(s.military[ui.GUARD].superior == &"","独立建制")
	ui.get_node("%Command").pressed.emit()
	check(OrganizationAccess.new(s).commands(s.military[ui.GUARD]),"直接指挥")
	ui.get_node("%UnitPage").pressed.emit()
	await process_frame
	check(not dev._open and PlayerInputService.modal_depth() == 1,"转入平板不残留工具层")
	check(station.notification_tablet().get_active_app_node().subject == "military/debug_guard","港内直达档案")
	await _key(KEY_F10)
	check(not dev._open,"不覆盖平板")
	station.close_active_modal()
	await process_frame
	await _key(KEY_F10)
	for i in tabs.get_tab_count():
		tabs.current_tab = i
		await process_frame
	await _key(KEY_F10)
	check(not dev._open,"F10 关闭")
	RpgSession.undock_to_well()
	for i in 8:
		await process_frame
	var well := current_scene as GravityWellGround
	dev = well._developer_tools
	tabs = dev.find_children("*","TabContainer",true,false)[0]
	check(tabs.get_tab_count() == 9 and dev._entity_marker != null,"太空井保留飞行功能")
	await _key(KEY_F10)
	check(dev._open,"出港打开工具")
	ui = dev.find_child("OrganizationTools",true,false)
	tabs.current_tab = 1
	await process_frame
	check(ui.get_node("%Sample").visible,"出港保留测试企业")
	check(ui.get_node("%Preset").selected == 5,"出港保持预设")
	check(ui.get_node("%Command").text == "卸任","出港保持军团选择")
	await _capture("well_tools")
	ui.get_node("%FirmPage").pressed.emit()
	await process_frame
	check(well.notification_tablet().get_active_app_node().subject == "company/debug_freight","井内直达企业")
	well.close_active_modal()
	await process_frame
	check(not PlayerInputService.has_open_modal(),"恢复飞行")
	done("ORGANIZATION_TOOLS")
