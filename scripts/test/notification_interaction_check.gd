extends "res://scripts/test/enterprise_checks.gd"

const ACTION: StringName = &"open_notification"

func _key(code: Key, pressed: bool) -> void:
	var event := InputEventKey.new()
	event.physical_keycode = code
	event.pressed = pressed
	root.push_input(event,true)

func _joy(pressed: bool) -> void:
	var event := InputEventJoypadButton.new()
	event.button_index = JOY_BUTTON_RIGHT_STICK
	event.pressed = pressed
	root.push_input(event,true)

func _mouse(point: Vector2, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.pressed = pressed
	event.position = point
	event.global_position = point
	root.push_input(event,true)

func _wait_ms(ms: int) -> void:
	var end := Time.get_ticks_msec()+ms
	while Time.get_ticks_msec()<end:
		await process_frame
	await process_frame

func _visible_frame() -> void:
	await _wait_ms(140)

func _blocked_surface(hud: NotificationHud, req: TabletOpenRequest, label: String) -> void:
	var styles: Array[int] = []
	var capture := func(style: int) -> void: styles.append(style)
	hud.item_presented.connect(capture)
	NotificationService.show(label,"",0.5,NotificationHud.Style.URGENT,true,req)
	await _wait_ms(210)
	check(not hud.is_showing() and hud._progress.value==1.0 and styles.is_empty(),label+"：卡片、计时和首次音效均延后")
	_key(KEY_J,true)
	_key(KEY_J,false)
	check(hud.current_title()==label,label+"：阻塞状态不消费动作")
	hud.item_presented.disconnect(capture)

func _run() -> void:
	RpgSession.start_new_session(true)
	await process_frame
	await process_frame
	var station := current_scene as StationInterior
	check(station != null,"实际开局进入站内")
	if not station:
		done("notification_interaction")
		return
	NotificationService.show("被动","无需打开",0.45,NotificationHud.Style.NEUTRAL)
	var hud := NotificationService.peek_hud() as NotificationHud
	await _visible_frame()
	check(hud.layer==49 and hud.is_showing() and hud._progress.visible and hud._progress.value>0 and hud._progress.value<1,"通知层级及实时时间进度")
	check(not hud._key.visible,"被动通知无跳转提示")
	_key(KEY_J,true)
	_key(KEY_J,false)
	check(station.notification_tablet()==null,"被动消息不打开平板")
	NotificationService.show("排队","",0,NotificationHud.Style.CONTROL,false)
	check(hud.current_title()=="被动","排队不顶掉现有通知")
	await _wait_ms(550)
	check(hud.current_title()=="排队" and not hud._progress.visible,"短通知到期展示下一条，无期限不显示倒计时")
	var before: StyleBoxFlat = hud._progress.get_theme_stylebox("fill")
	var neutral := NotificationService._tone(NotificationHud.Style.NEUTRAL)
	var urgent := NotificationService._tone(NotificationHud.Style.URGENT)
	check(neutral.data!=urgent.data and urgent.data.size()>neutral.data.size(),"不同通知音理论波形独立")
	var req := TabletOpenRequest.new(&"codex",&"message","well/qiming_hub")
	NotificationService.show("操作提示","",2.8,NotificationHud.Style.URGENT,true,req)
	await _visible_frame()
	check(hud.current_title()=="操作提示" and hud._key.visible and before.bg_color!=hud._progress.get_theme_stylebox("fill").bg_color,"替换、分类色与行动提示")
	var focus_before := root.gui_get_focus_owner()
	_mouse(Vector2(10,10),true)
	_mouse(Vector2(10,10),false)
	check(station.notification_tablet()==null and root.gui_get_focus_owner()==focus_before,"卡片外点击不触发动作")
	var point := hud._panel.get_global_rect().get_center()
	_mouse(point,true)
	check(hud._mouse_claimed,"卡片按下被保护")
	_mouse(point,false)
	check(not hud._mouse_claimed,"同次释放被消费且清除捕获")
	var tablet := station.notification_tablet()
	check(tablet!=null and tablet.manager.active==&"codex","真实鼠标打开准确应用")
	if tablet:
		NotificationService.show("边缘操作","",3,NotificationHud.Style.TRACK,true,req)
		await _visible_frame()
		check(hud.is_showing() and hud._progress.visible and hud._progress.value < 1.0,"标题栏显示实时倒计时")
		check(tablet.notification_region().encloses(hud._panel.get_global_rect()),"通知完整落在标题栏中间")
		NotificationService.show("旧提示","",3,0,false)
		NotificationService.show("边缘操作","",3,NotificationHud.Style.TRACK,false,req)
		await _visible_frame()
		check(hud._visible.size()==1 and hud.current_title()=="边缘操作","平板只显示最新一条")
		var codex := tablet.get_active_app_node() as CodexPage
		codex.search_box.grab_focus()
		await process_frame
		check(codex.search_box.has_focus() and hud.is_showing() and not hud._key.visible,"输入框保焦，隐藏动作提示")
		_key(KEY_J,true)
		_key(KEY_J,false)
		check(codex.search_box.has_focus() and hud.current_title()=="边缘操作","文本输入中的快捷键不会消费消息")
		codex.search_box.release_focus()
		for overlay in ["Tasks","Messages","Menu"]:
			if overlay=="Menu": tablet._menu(&"codex")
			else: tablet._toggle(overlay)
			await _blocked_surface(hud,req,overlay)
			tablet._dismiss()
			await _visible_frame()
			check(hud.is_showing() and hud._progress.value<1.0,overlay+"：解除后从完整时长继续")
		tablet.select_app(&"enterprise")
		var enterprise: Control = tablet.get_active_app_node()
		enterprise._confirm("测试待确认",func() -> void: pass)
		await _blocked_surface(hud,req,"交易式确认")
		enterprise.cancel_pending()
		await _visible_frame()
		check(hud.is_showing(),"取消确认后恢复通知")
	station.close_active_modal()
	await process_frame
	var events := InputMap.action_get_events(ACTION)
	InputMap.action_erase_events(ACTION)
	var key := InputEventKey.new()
	key.physical_keycode = KEY_F7
	InputMap.action_add_event(ACTION,key)
	NotificationService.show("重绑定","",3,NotificationHud.Style.FINANCE,true,req)
	await _visible_frame()
	check(hud._key.visible and hud._key.text.contains("F7"),"提示随当前按键实时变化")
	_key(KEY_J,true)
	_key(KEY_J,false)
	check(station.notification_tablet()==null,"旧按键重映射后不触发")
	_key(KEY_F7,true)
	_key(KEY_F7,false)
	check(station.notification_tablet()!=null,"新按键通过真实路径导航")
	InputMap.action_erase_events(ACTION)
	for event in events: InputMap.action_add_event(ACTION,event)
	station.close_active_modal()
	await process_frame
	hud.clear()
	var pending := RpgSession.state.tablet.messages._add(0,"待处理通知",req,true)
	await _visible_frame()
	check(hud.current_title()=="待处理通知" and hud._key.visible,"实际待处理消息经会话信号展示可操作通知")
	pending.pending = false
	await process_frame
	await process_frame
	check(not hud.is_showing(),"待处理消息取消后自动撤掉旧动作")
	var messages := RpgSession.state.tablet.messages
	NotificationService.show("跨界面进度","",3)
	await _wait_ms(400)
	var before_open := hud._progress.value
	station.open_tablet()
	await _visible_frame()
	check(hud._progress.value < before_open and hud.is_showing(),"展开平板延续剩余时长")
	var before_close := hud._progress.value
	station.close_active_modal()
	await _visible_frame()
	check(hud._progress.value < before_close and hud.is_showing(),"收起平板延续剩余时长")
	hud.clear()
	var older := messages._add(0,"较早消息",req,true)
	var latest := messages._add(0,"最新消息",req,true)
	station.open_tablet()
	await _wait_ms(250)
	tablet = station.notification_tablet()
	check(hud.current_title()=="最新消息" and hud._visible.size()==1,"开平板时折叠已有队列")
	_key(KEY_J,true)
	_key(KEY_J,false)
	await _visible_frame()
	check(latest.read and not older.read and not hud.is_showing(),"打开只读对应消息，旧消息不回放")
	var inbox_button := tablet.status.get_node("Inbox/Messages") as Button
	var anchor := inbox_button.get_global_rect()
	check(inbox_button.text=="%02d" % messages.unread(),"未读角标同步")
	check(anchor.end.x == tablet.notification_region().position.x,"通知紧贴消息入口")
	var before_hint := messages.entries.size()
	NotificationService.show("操作提示","",0.35,NotificationHud.Style.URGENT)
	await _wait_ms(240)
	check(messages.entries.size()==before_hint and inbox_button.icon==TabletShell.Look.icon(&"alert"),"临时警报切换图标但不写入消息中心")
	await _wait_ms(530)
	check(inbox_button.icon==TabletShell.ENVELOPE,"到期恢复信封图标")
	var dismissed := messages._add(0,"收起保留未读",req,true)
	await _wait_ms(85)
	var partial := hud._reveal.size.x
	check(partial > 0 and partial < tablet.notification_region().size.x,"消息从入口向右展开")
	await _wait_ms(200)
	_key(KEY_K,true)
	_key(KEY_K,false)
	await _wait_ms(75)
	check(hud._reveal.size.x > 0 and hud._reveal.size.x < tablet.notification_region().size.x,"关闭时逐步收回")
	await _wait_ms(140)
	check(inbox_button.get_node("Plate").offset_right==0.0 and not inbox_button.get_node("Divider").visible,"收回后只保留入口底板")
	check(not dismissed.read and not hud.is_showing() and inbox_button.get_global_rect()==anchor,"关闭后保留未读和入口位置")
	NotificationService.show("自动收回","",0.4)
	await _wait_ms(260)
	NotificationService.show("更新正文","",0.4)
	check(hud._reveal.size.x==tablet.notification_region().size.x,"替换正文保持完全展开")
	await _wait_ms(620)
	check(not hud.is_showing() and hud._reveal.size.x==0,"计时结束自动收回")
	var receipt := messages._add(0,"消息中心联动",req,true)
	await _wait_ms(250)
	var motion := InputEventMouseMotion.new()
	motion.position = Vector2(10,10)
	motion.global_position = motion.position
	root.push_input(motion,true)
	await _wait_ms(50)
	check(not hud._key.visible and not hud._tag.visible and not hud._icon.visible,"默认隐藏重复分类、图标和快捷键")
	check(inbox_button.get_node("Plate").offset_right==tablet.notification_region().size.x,"展开后入口和正文共用完整底板")
	motion.position = tablet.notification_region().get_center()
	motion.global_position = motion.position
	root.push_input(motion,true)
	await _wait_ms(50)
	check(hud._key.visible and hud._key.text.contains("J"),"悬停正文显示打开快捷键")
	check(inbox_button.icon==TabletShell.Look.icon(&"codex"),"标题栏使用消息类型图标")
	tablet._category = 3
	_mouse(anchor.get_center(),true)
	_mouse(anchor.get_center(),false)
	await process_frame
	check(tablet._panel=="Messages" and not receipt.read,"点击入口打开消息中心，不触发正文跳转")
	var list := tablet.inbox.get_node("Scroll/List")
	var focused := root.gui_get_focus_owner()
	check(tablet._category==0 and focused and focused.get_meta("message_id",0)==receipt.id,"点击图标跨筛选定位原消息")
	check(list.get_child(0).get_node("Row/Icon").texture==TabletShell.Look.icon(&"codex"),"消息列表与标题栏使用同一图标")
	tablet._filter(3)
	check(tablet.inbox.get_node("Empty").visible,"私信筛选空状态")
	tablet._filter(0)
	tablet._read_all()
	check(receipt.pending and messages.unread()==0,"全部已读不解除待处理")
	tablet._dismiss()
	await _visible_frame()
	check(receipt.read and not hud.is_showing(),"消息中心已读撤下对应通知")
	var state := RpgSession.state
	state.accept_quest(&"quest_rim_pirates")
	state.record_pirate_kill(&"shattered_rim")
	await _wait_ms(260)
	var progress: Dictionary = messages.entries[0]
	check(progress.kind==&"quest" and progress.title.contains("1/3") and progress.target.app==&"quest" and progress.target.subject=="quest_rim_pirates","任务进度指向待办")
	check(RpgSession.valid_notification_target(progress.target),"待办通知通过真实会话校验")
	check(inbox_button.icon==TabletShell.Look.icon(&"quest"),"任务图标独立于目标应用")
	check(hud._icon.texture==load("res://resource/ui/tablet/aviation_icons/quest.svg"),"待办通知在 HUD 使用待办图标")
	_key(KEY_J,true)
	_key(KEY_J,false)
	await _visible_frame()
	check(
		progress.read and tablet.manager.active==&"quest"
		and tablet.get_active_app_node().selected=="quest_rim_pirates",
		"HUD 动作打开对应待办"
	)
	state.reveal_intel(0)
	var intel: Dictionary = messages.entries[0]
	state.reveal_intel(0)
	await _wait_ms(260)
	check(intel.kind==&"intel" and intel.target.subject=="spv" and messages.entries[0].id==intel.id,"重复解密不重复入库")
	var direct := messages._add(7,"联系人测试",req,false,true,&"contacts","小胡","测试私信","第一行摘要")
	await _wait_ms(240)
	tablet._open_inbox()
	await _wait_ms(220)
	tablet._filter(3)
	check(list.get_child_count()==1 and tablet.inbox.get_node("Tabs/Tab3").text.contains("01"),"私信筛选与计数一致")
	check(list.get_child(0).get_node("Row/Content/Title").text==direct.title and list.get_child(0).get_node("Row/Content/Summary").text==direct.summary,"标题与摘要分层")
	tablet._filter(1)
	check(list.get_child_count()>0 and list.get_node_or_null("Message%d" % direct.id)==null,"待处理和私信独立筛选")
	tablet._filter(2)
	var quest_item := list.get_node("Message%d" % progress.id) as Button
	quest_item.pressed.emit()
	await _visible_frame()
	check(progress.read and not direct.read and tablet.manager.active==&"quest","消息中心再次打开待办不误读其他记录")
	var board = tablet.get_active_app_node()
	check(board.selected=="quest_rim_pirates" and board.get_node("DetailHost/Sheet/Content/Title").text=="清理碎星边缘劫掠者","待办打开消息对应的任务")
	check(board.get_node("DetailHost/Sheet/Content/ProgressText").text=="1 / 3","待办显示击毁进度")
	hud.clear()
	station.close_active_modal()
	await process_frame
	check(RpgSession.enter_gravity_well(&"qiming_hub"),"从站内进入实际重力井")
	await process_frame
	await process_frame
	var ground := current_scene as GravityWellGround
	check(ground!=null,"通知可在真实空间场景中使用")
	if ground:
		NotificationService.show("手柄导航","",3,NotificationHud.Style.SOCIAL,true,req)
		await _visible_frame()
		check(hud._icon.visible and hud._tag.visible and hud._key.visible,"平板外恢复完整通知卡片")
		var rect := hud._panel.get_global_rect()
		check(rect.position.y>=148 and root.get_visible_rect().encloses(rect),"座舱通知位于顶部按钮下且不超视口")
		_joy(true)
		_joy(false)
		var space_tablet := ground.notification_tablet()
		check(space_tablet!=null and space_tablet.manager.active==&"codex","真实 R3 经重力井打开知识库")
	_check_notice_request_fields()
	_check_dividend_receipts()
	await _check_notification_matrix()
	hud.clear()
	done("notification_interaction")


## 通知副本不共享可变状态：十个业务字段原值原类型，source 改 notice，previous 重新起步。
func _check_notice_request_fields() -> void:
	var original := TabletOpenRequest.new(&"enterprise", &"message", "isa_000001", "ship_7", 3)
	original.filter_id = &"dividend"
	original.page = &"money"
	original.station_id = &"qiming_station"
	original.well_id = &"qiming_hub"
	original.company_id = &"isa_000001"
	original.term_id = 2
	original.previous = {"app": &"funds", "page": &"overview", "nested": {"depth": [1, 2]}}
	var inbox := {"id": 1, "target": original}
	var copy := RpgSession.notice_request(original)
	check(copy != null and not is_same(copy, original), "通知请求副本是另一个对象")
	check(copy.app == original.app and typeof(copy.app) == TYPE_STRING_NAME
		and copy.subject == original.subject and typeof(copy.subject) == TYPE_STRING
		and copy.vessel == original.vessel and typeof(copy.vessel) == TYPE_STRING
		and copy.trip == original.trip and typeof(copy.trip) == TYPE_INT
		and copy.filter_id == original.filter_id and typeof(copy.filter_id) == TYPE_STRING_NAME
		and copy.page == original.page and typeof(copy.page) == TYPE_STRING_NAME
		and copy.station_id == original.station_id and typeof(copy.station_id) == TYPE_STRING_NAME
		and copy.well_id == original.well_id and typeof(copy.well_id) == TYPE_STRING_NAME
		and copy.company_id == original.company_id and typeof(copy.company_id) == TYPE_STRING_NAME
		and copy.term_id == original.term_id and typeof(copy.term_id) == TYPE_INT,
		"通知请求保留原应用、对象、航次、筛选、站点、企业与任期及类型")
	check(copy.source == &"notice" and original.source == &"message", "通知请求来源改为 notice 且不改原请求")
	check(copy.previous.is_empty() and not is_same(copy.previous, original.previous)
		and original.previous.get("nested", {}).get("depth", []) == [1, 2], "副本以新的空快照起步，原嵌套快照不受影响")
	copy.subject = "changed"
	copy.trip = 99
	copy.page = &"overview"
	copy.filter_id = &"other"
	copy.previous["app"] = &"trade"
	check(original.app == &"enterprise" and original.source == &"message" and original.subject == "isa_000001"
		and original.vessel == "ship_7" and original.trip == 3 and original.filter_id == &"dividend"
		and original.page == &"money" and original.station_id == &"qiming_station"
		and original.well_id == &"qiming_hub" and original.company_id == &"isa_000001"
		and original.term_id == 2 and original.previous.get("app") == &"funds"
		and inbox.target == original, "修改副本不改变原请求 12 项及收件箱目标")


## 自动分红回执靠 page/filter_id 定位同一企业的不同周期凭条，通知副本不得串单。
func _check_dividend_receipts() -> void:
	var s := UniverseState.create_new()
	var service := s.enterprise
	var before := s.credits
	var made := service.register(s, "player", "股息凭条核对", 500, service.quote(s))
	check(made.ok and s.credits == before - 500 - EnterpriseService.FEE, "建立自动派息核对用企业")
	if not made.ok:
		return
	var co := service.company(s, made.id)
	co.realized = 300
	var first := service._pay_dividend(s, co, 100, true)
	s.clock.cycle += 1
	co.realized = 600
	var second := service._pay_dividend(s, co, 100, true)
	check(first.ok and second.ok and String(first.ref) != String(second.ref)
		and String(first.ref) == "dividend/%s/%d" % [co.id, s.clock.cycle - 1]
		and String(second.ref) == "dividend/%s/%d" % [co.id, s.clock.cycle],
		"同一企业两个周期自动派息各有独立凭条引用")
	var entries := s.tablet.messages.entries.filter(func(row: Dictionary) -> bool:
		return row.get("economic_ref", "") in [first.get("ref", ""), second.get("ref", "")])
	check(entries.size() == 2, "自动分红回执各入一条通知")
	if entries.size() != 2:
		return
	var one: Dictionary = entries[1] if entries[1].get("economic_ref", "") == first.ref else entries[0]
	var two: Dictionary = entries[0] if not is_same(entries[0], one) else entries[1]
	check(one.target.page == &"dividend" and one.target.filter_id == StringName(first.ref)
		and two.target.page == &"dividend" and two.target.filter_id == StringName(second.ref)
		and not is_same(one.target, two.target), "自动分红回执页与凭条引用对应各自周期")
	var first_copy := RpgSession.notice_request(one.target)
	var second_copy := RpgSession.notice_request(two.target)
	check(first_copy.page == &"dividend" and first_copy.filter_id == StringName(first.ref)
		and second_copy.page == &"dividend" and second_copy.filter_id == StringName(second.ref)
		and String(first_copy.filter_id) != String(second_copy.filter_id)
		and String(second_copy.filter_id) == String(second.ref),
		"通知请求副本保留凭条页与筛选引用，同公司两张凭条不串")
	first_copy.filter_id = &"tampered"
	check(one.target.filter_id == StringName(first.ref) and two.target.filter_id == StringName(second.ref),
		"修改一张凭条副本不影响同公司另一张凭条")


## W01：航行场景通知接入矩阵——跨站失效、不可见人物、过期会话、玩家死亡、已有平板、关闭后重开。
func _check_notification_matrix() -> void:
	var s := RpgSession.state
	var ground := current_scene as GravityWellGround
	check(ground != null and s != null, "通知矩阵在真实航行场景")
	if ground == null or s == null:
		return
	var target := TabletOpenRequest.new(&"codex", &"message", "well/qiming_hub")
	check(ground.can_open_notification(target), "航行：合法目标可打开")
	var wrong_station := TabletOpenRequest.new(&"codex", &"message", "well/qiming_hub")
	wrong_station.station_id = &"red_iron_station"
	check(not ground.can_open_notification(wrong_station), "航行：跨站目标失效")
	check(not RpgSession.valid_notification_target(TabletOpenRequest.new(&"contacts", &"message", "ghost_person")),
		"不可见人物目标无效")
	var live := RpgSession.state
	RpgSession.state = UniverseState.create_new()
	check(not ground.can_open_notification(target), "过期会话拒绝打开")
	RpgSession.state = live
	ground._player.is_dead = true
	check(not ground.can_open_notification(target), "玩家死亡拒绝打开")
	ground._player.is_dead = false
	check(ground.can_open_notification(target), "存活后恢复可打开")
	ground.open_tablet()
	await process_frame
	var first_tablet := ground.notification_tablet()
	check(first_tablet != null, "航行：已有平板")
	check(ground.open_notification(target), "已有平板时交给 shell 打开通知")
	check(ground.notification_tablet() == first_tablet, "同次通知只打开一个平板")
	ground.close_active_modal()
	await process_frame
	check(ground.notification_tablet() == null, "关闭平板")
	check(ground.open_notification(target), "关闭后可重开通知")
	await process_frame
	check(ground.notification_tablet() != null, "重开后存在平板")
	ground.close_active_modal()
	await process_frame
