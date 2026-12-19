extends "res://scripts/test/enterprise_checks.gd"

func _run() -> void:
	var s := UniverseState.create_new()
	var ids := setup_firms(s)
	var e := s.enterprise
	check(not pass_manager(s, StringName(ids[0]), &"ajiu").ok,"重复任职")
	check(not pass_manager(s, &"stlg", &"bailu").ok,"上市公司")
	check(not e.buy_ship(s,"player",ids[1],"qiming_hub",e.quote(s)).ok,"委托后购船")
	check(pass_manager(s, StringName(ids[1]), &"player").ok,"撤回")
	check(not e.policy(s,"ajiu",ids[1],0,true).ok,"旧授权")
	check(pass_manager(s, StringName(ids[0]), &"bailu").ok and not s.recruit_wingmate("bailu").ok,"岗位冲突")
	RpgSession.start_new_session()
	for i in 6:
		await process_frame
	var station := current_scene as StationInterior
	s = RpgSession.state
	e = s.enterprise
	var old_scale := Engine.time_scale
	station.trigger_interactable(&"npc_lingyin")
	_press(station._active_modal,"请介绍小胡（免费）")
	await process_frame
	var shell := station._active_modal as TabletShell
	check(shell!=null and shell.active_app_id()=="contacts" and s.people.xiaohu.known,"介绍入口")
	_press(shell.get_active_app_node(),"愿意一起做生意")
	check(s.people.xiaohu.willing,"意向")
	shell.select_app("home")
	await process_frame
	check(shell.active_app_id()=="home" and Engine.time_scale==0.2,"主页")
	var shoulder := InputEventJoypadButton.new()
	shoulder.button_index = JOY_BUTTON_RIGHT_SHOULDER
	shoulder.pressed = true
	Input.parse_input_event(shoulder)
	await process_frame
	check(shell.active_app_id()=="contacts","肩键")
	var key := InputEventKey.new()
	key.keycode = KEY_Q
	key.pressed = true
	Input.parse_input_event(key)
	await process_frame
	check(shell.active_app_id()=="contacts","单个运行应用不应切换到桌面")
	shell.select_app("home")
	_press(shell.get_active_app_node(),"企业管理")
	_press(shell.get_active_app_node(),"注册企业")
	var form = shell.get_active_app_node()
	form.company_name.grab_focus()
	key.keycode = KEY_E
	Input.parse_input_event(key)
	await process_frame
	check(shell.get_active_app_node()==form,"输入时误切应用")
	form.company_name.release_focus()
	form.company_name.text = "启明航运"
	form.capital.value = 600
	_press(form,"预览登记")
	_press(form,"取消")
	check(s.credits==1200,"取消扣款")
	_press(form,"预览登记")
	_press(form,"确认")
	await process_frame
	check(s.credits==400 and e.can_manage(s),"登记入口")
	check(form.selected == "isa_000001","注册后直接进入企业")
	var detail = shell.get_active_app_node()
	_press(detail,"资产")
	_press(detail,"标准货船 · 8 件 · 1,200 Cr")
	_press(detail,"确认")
	check(s.credits==400 and detail.feedback.text.contains("还缺"),"购船失败")
	for title in ["资产","航次","人事","财务与股权","经营方针","概况"]:
		_press(detail,title)
	_press(detail,"财务与股权")
	_press(detail,"星查查")
	var browser := (shell.get_active_app_node() as SpaceNetPanel).eye
	check(browser.subject=="isa_000001" and browser.detail.text.contains("启明航运"),"星查查跳转")
	shell._navigate(TabletOpenRequest.new(&"enterprise",&"link","isa_000001"))
	detail = shell.get_active_app_node()
	s.credits=60000
	for i in 60:
		e.register(s,"player","测试 %d"%i,0,e.quote(s))
	_press(detail,"〈 企业列表")
	check(detail.main.get_child_count()<=21,"分页")
	_press(detail,"下一页")
	check(detail.offset==1,"翻页")
	detail._filter("启明航运")
	check(detail.main.get_child_count()==2,"搜索")
	var co_id := "isa_000001"
	e.top_up(s,"player",co_id,4000,e.quote(s))
	e.buy_ship(s,"player",co_id,"qiming_hub",e.quote(s))
	var freighter := e.assets(s,co_id)[0]
	freighter.waiting_repair = true
	freighter.status = "待修"
	freighter.history.append({"trip":1, "from":&"qiming_hub","to":&"red_iron_belt","item":&"compute_chip","qty":6,"cost":600,"fee":30,"sale":0,"repair":0,"net":-630,"loss":true})
	pass_manager(s, StringName(co_id), &"lingyin")
	shell.select_app("home")
	shell._toggle("Messages")
	_press(shell.inbox,"联系 小红")
	check(shell.active_app_id()=="contacts" and shell.get_active_app_node().selected=="lingyin","异常跳转到经理")
	shell.select_app("home")
	shell._toggle("Messages")
	_press(shell.inbox, "启明航运 · " + freighter.title + " · 待修")
	detail = shell.get_active_app_node()
	check(detail.selected==co_id and detail.asset==freighter.id and detail.trip_target==1 and detail.section==EnterprisePanel.Section.VOYAGES,"异常跳转到具体船舶和航次")
	var open_trips: Array = detail.find_children("*","Label",true,false)
	check(open_trips.any(func(n): return n.text.begins_with("相关航次 · #1")),"目标航次未显示")
	var view := RpgAccountLedgerView.new()
	view.original = s
	root.add_child(view)
	check(view.picker.item_count==20,"账户分页上界")
	view._account_step(1)
	check(view.account_page==1 and view.picker.item_count<=20,"账户翻页")
	view._filter("player")
	for i in 105:
		s.ledger.external("player",1,"分页夹具")
	view._refresh()
	view._entry_step(4)
	check(view.entries.get_child_count()<=21 and view.entry_page==4 and view.next_ledger.disabled,"流水有界且第五页可到达")
	view._use_isolated()
	check(view.world!=s,"调试快进不应修改正式会话")
	view.queue_free()
	station.close_active_modal()
	await process_frame
	check(is_equal_approx(Engine.time_scale,old_scale) and PlayerInputService.modal_depth()==0,"模态与时间")
	s.credits = 0
	check(RpgSession.emergency_rescue_to_hub()==0 and s.credits==0,"零余额救援")
	for i in 5:
		await process_frame
	done("rpg_management")

func _press(node: Node, label: String) -> void:
	for btn in node.find_children("*","Button",true,false):
		var current: bool = btn.text.ends_with(label)
		var card: bool = btn.has_meta("message_id") and btn.tooltip_text.ends_with(label)
		if (current or card) and not btn.disabled and btn.is_visible_in_tree():
			btn.pressed.emit()
			return
	print("missing=",label, " actual=",node.find_children("*","Button",true,false).map(func(b): return b.text))
	check(false,"找不到按钮 "+label)
