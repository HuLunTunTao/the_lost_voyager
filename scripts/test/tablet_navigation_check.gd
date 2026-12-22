extends "res://scripts/test/enterprise_checks.gd"

func _side(which: MouseButton) -> void:
	for pressed in [true,false]:
		var event := InputEventMouseButton.new()
		event.button_index = which
		event.pressed = pressed
		root.push_input(event,true)

func _run() -> void:
	var s := UniverseState.create_new()
	var shell: TabletShell = load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate()
	shell.setup(s)
	root.add_child(shell)
	await process_frame
	await process_frame
	shell.select_app(&"starmap")
	await process_frame
	shell._navigate(GovernanceMoney.request(&"qiming_hub"))
	await process_frame
	var back := shell.status.get_node("Nav/Back") as Button
	var forward := shell.status.get_node("Nav/Forward") as Button
	check(back.text=="〈 返回" and forward.text=="前进 〉","统一返回与前进按钮")
	check(shell.manager.active==&"governance" and forward.disabled,
		"从星图进入治理后只有返回可用")
	var governance := shell.get_active_app_node() as RegionalDashboard
	governance._show(&"influence")
	await process_frame
	check(governance.pane==&"influence","治理子面板打开")
	_side(MOUSE_BUTTON_XBUTTON1)
	await process_frame
	check(shell.manager.active==&"governance" and governance.pane.is_empty(),
		"鼠标后退键先收起子面板")
	back.pressed.emit()
	await process_frame
	check(shell.manager.active==&"starmap","标题栏返回按钮回到来源星图")
	check(not forward.disabled,"返回后前进按钮启用")
	_side(MOUSE_BUTTON_XBUTTON2)
	await process_frame
	check(shell.manager.active==&"governance" and forward.disabled,
		"鼠标前进键恢复治理页")
	_side(MOUSE_BUTTON_XBUTTON1)
	await process_frame
	check(shell.manager.active==&"starmap","鼠标后退键在非知识库页面生效")
	forward.pressed.emit()
	await process_frame
	check(shell.manager.active==&"governance","标题栏前进按钮恢复治理页")
	shell._toggle("Tasks")
	await process_frame
	check(shell.overlay.visible,"任务面板打开")
	_side(MOUSE_BUTTON_XBUTTON1)
	await process_frame
	check(not shell.overlay.visible and shell.manager.active==&"governance",
		"鼠标后退键优先关闭浮层")
	# --- U05：导航栈与可见性 ---
	# 51 次入栈：历史栈只保留最近 50 项。
	shell.select_app(&"starmap")
	await process_frame
	check(shell.manager.history.is_empty() and shell.manager.forward_history.is_empty(), "选择应用清空导航栈")
	for i in 51:
		shell._navigate(TabletOpenRequest.new(&"funds" if i % 2 == 0 else &"starmap"))
	await process_frame
	check(shell.manager.history.size() == 50, "51 次入栈后历史栈保留最近 50 项")
	# 跨站失效：无效历史项被跳过，回到更早的有效项。
	shell.select_app(&"starmap")
	await process_frame
	var stale := TabletOpenRequest.new(&"trade")
	stale.station_id = &"red_iron_station"
	shell.manager.history.append(TabletOpenRequest.new(&"funds"))
	shell.manager.history.append(stale)
	shell._back()
	await process_frame
	check(shell.manager.active == &"funds" and shell.manager.history.is_empty(), "跨站失效的历史项被跳过")
	check(shell.manager.forward_history.size() == 1, "后退把有效当前页压入前进栈")
	# 后退后新跳转清空前进栈。
	shell._navigate(TabletOpenRequest.new(&"governance"))
	await process_frame
	check(shell.manager.active == &"governance" and shell.manager.forward_history.is_empty(), "后退后新跳转清空前进栈")
	# 从消息后退：回到来源并打开消息浮层。
	shell.select_app(&"starmap")
	await process_frame
	shell._navigate(TabletOpenRequest.new(&"funds", &"message"))
	await process_frame
	check(shell.manager.active == &"funds", "消息来源跳转")
	shell._back()
	await process_frame
	check(shell.manager.active == &"starmap" and shell.overlay.visible, "从消息后退回到来源并打开消息浮层")
	shell._dismiss()
	await process_frame
	# 重复知识库条目请求：不重复入栈，也不清前进栈。
	shell.select_app(&"codex")
	await process_frame
	var key := KnowledgeRef.key("well", s.current_well_id)
	check(s.knowledge().can_open(key), "知识库条目可打开")
	var entry := TabletOpenRequest.new(&"codex", &"link", key)
	entry.page = &"entry"
	shell._navigate(entry)
	await process_frame
	var codex_history := shell.manager.history.size()
	shell._navigate(entry)
	await process_frame
	check(shell.manager.history.size() == codex_history, "重复知识库条目请求不重复入栈")
	shell.manager.forward_history.append(TabletOpenRequest.new(&"funds"))
	shell._navigate(entry)
	await process_frame
	check(shell.manager.history.size() == codex_history and shell.manager.forward_history.size() == 1,
		"重复知识库请求不清前进栈")
	shell.manager.forward_history.clear()
	# 遮罩与确认框优先关闭（确认框优先于历史返回）。
	shell.select_app(&"enterprise")
	await process_frame
	shell._toggle("Tasks")
	await process_frame
	shell._back()
	await process_frame
	check(not shell.overlay.visible and shell.manager.active == &"enterprise", "标题栏返回优先关闭遮罩")
	shell._navigate(TabletOpenRequest.new(&"funds"))
	await process_frame
	shell._navigate(TabletOpenRequest.new(&"enterprise"))
	await process_frame
	var enterprise := shell.get_active_app_node()
	enterprise._confirm("测试确认", func() -> void: pass)
	check(enterprise.pending, "确认框进入待确认")
	var before_history := shell.manager.history.size()
	shell._back()
	await process_frame
	check(not enterprise.pending and shell.manager.active == &"enterprise"
		and shell.manager.history.size() == before_history, "确认框优先于历史返回关闭")
	shell.restore_time()
	shell.queue_free()
	await process_frame
	done("tablet_navigation")
