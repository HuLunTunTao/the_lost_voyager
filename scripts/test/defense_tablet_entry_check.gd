extends "res://scripts/test/counted_check_tree.gd"

## 平板军事指挥入口端到端：defense.tres 注册进 TabletShell/AppManager、正常入口绑定权威 defense、
## 操作者权限、政府驻防（查看/改需求/草案/增援/跳转组织页）、发令与历史、组织页入口状态带入、切页保持。
const Support := preload("res://scripts/test/defense_test_support.gd")
const Defense := preload("res://scripts/rpg/rpg_defense.gd")
const PanelScript := preload("res://scripts/ui/component/tablet/app/defense/defense_command.gd")

var _shell: TabletShell
var _s: UniverseState
var _d: Defense

func _run() -> void:
	var w := Support.new_world([&"qiming_hub"])
	_s = w.s
	_d = w.d
	_shell = (load("res://scene/ui/component/tablet/tablet_shell.tscn") as PackedScene).instantiate() as TabletShell
	_shell.setup(_s, {"station_id": _s.docked_station_id})
	root.add_child(_shell)
	await process_frame
	await process_frame
	await _check_registration_and_binding()
	await _check_organization_entries()
	await _check_operator_permissions_and_order()
	await _check_garrison_and_history()
	await _check_request_entry_and_switch()
	_shell.queue_free()
	await process_frame
	await process_frame
	done("defense_tablet_entry")

func _page() -> PanelScript:
	return _shell.get_active_app_node() as PanelScript

func _check_registration_and_binding() -> void:
	check(_shell.manager.definitions.has(&"defense") and _s.tablet.desktop.has(&"defense"), "defense 应用注册进平板并出现在新局桌面")
	check(_shell.manager.available(&"defense"), "军事指挥应用可打开")
	var def: TabletAppDefinition = _shell.manager.definitions[&"defense"]
	check(def.title == "军事指挥" and def.id == &"defense" and def.service == false, "应用定义 id/标题/常驻属性正确")
	check(not def.icon.resource_path.is_empty() and def.icon.resource_path.contains("military"), "应用图标复用军事图标")
	_shell.select_app(&"defense")
	await process_frame
	await process_frame
	check(_shell.active_app_id() == &"defense", "桌面入口打开军事指挥")
	var page := _page()
	check(page != null and page.defense_service() != null, "军事指挥页面实例化成功")
	check(page.defense_service() == _d, "正常入口绑定的是权威 RpgDefense 实例（非临时只读实例）")
	check(page.defense_service().tick == _d.tick and page.defense_service().orgs.has(&"qiming_guard"), "绑定的权威实例已完成 setup（含默认驻防/组织）")
	check(page._org_id == &"qiming_guard", "默认选中启明星域卫队")
	check((page.get_node("%Tabs") as HFlowContainer).get_child_count() == 4, "面板四个页签可用")
	check((page.get_node("%Role") as Label).text.contains("公开档案"), "初始非指挥官显示公开档案")

func _organization_page():
	return _shell.get_active_app_node()

func _check_organization_entries() -> void:
	# 政府页「军事力量」→「军事指挥 · 驻防与军令」入口：带入政府与当前井，进入驻防页。
	_shell.manager.open(TabletOpenRequest.new(&"organization", &"link", "faction/qiming_civil"))
	await process_frame
	await process_frame
	var org: Variant = _organization_page()
	check(_shell.active_app_id() == &"organization" and org.subject == "faction/qiming_civil", "平板组织页打开启明政府")
	org._select("军事力量")
	await process_frame
	var entries: Array = org.get_node("%Rows").find_children("MilitaryDefense", "Button", true, false)
	check(entries.size() == 1, "政府军事力量页提供军事指挥入口")
	if entries.is_empty():
		return
	(entries[0] as Button).pressed.emit()
	await process_frame
	await process_frame
	check(_shell.active_app_id() == &"defense", "点击政府页入口跳到军事指挥应用")
	var page := _page()
	check(page.active_tab() == "garrison" and page._government == &"qiming_civil", "入口带入政府和驻防页签")
	check((page.get_node("%Requirement") as OptionButton).item_count == 4, "驻防页列出该政府四个驻防站")
	# 军事组织概况页的「军事指挥」卡片：带入该军事组织，进入部队页。
	_shell.manager.open(TabletOpenRequest.new(&"organization", &"link", "military/qiming_guard"))
	await process_frame
	await process_frame
	org = _organization_page()
	check(org.subject == "military/qiming_guard", "组织页打开启明星域卫队")
	var found := false
	var open_button: LinkButton = null
	for child in org.get_node("%Rows").get_children():
		if child is PanelContainer:
			for label in child.find_children("*", "Label", true, false):
				if (label as Label).text.contains("军事指挥 · 舰队与军令"):
					found = true
					open_button = child.find_child("Open", true, false) as LinkButton
					break
	check(found and open_button != null, "军事组织概况页提供军事指挥卡片")
	if open_button != null:
		open_button.pressed.emit()
		await process_frame
		await process_frame
		check(_shell.active_app_id() == &"defense" and _page()._org_id == &"qiming_guard" and _page().active_tab() == "fleet", "军事组织卡片带入该组织并打开部队页")
	# 政策页入口仍存在（与政策 worker 的改动共存）。
	_shell.manager.open(TabletOpenRequest.new(&"organization", &"link", "faction/qiming_civil"))
	await process_frame
	await process_frame
	org = _organization_page()
	org._select("军事力量")
	await process_frame
	check(org.get_node("%Rows").find_children("MilitaryProtectTrade", "Button", true, false).size() == 1, "既有保护贸易政策入口未被破坏")

func _check_operator_permissions_and_order() -> void:
	_shell.select_app(&"defense")
	await process_frame
	var page := _page()
	page.call("_set_tab", "order")
	await process_frame
	check((page.get_node("%Submit") as Button).disabled, "无权者提交按钮禁用")
	check((page.get_node("%Preview") as Label).text.contains("公开档案只读"), "无权者预览显示只读")
	# 切换组织到赤铁防卫军（不归玩家控制）仍只读；随后让玩家任启明政府首脑。
	_shell.select_app(&"profile")
	await process_frame
	_shell.select_app(&"defense")
	await process_frame
	page = _page()
	Support.make_player_leader(_s)
	page.refresh()
	await process_frame
	check((page.get_node("%Role") as Label).text.contains("指挥官"), "授予政府首脑后页面刷新为指挥官")
	check((page.get_node("%Submit") as Button).disabled == false, "指挥官可下达任务")
	# 通过面板真实下达一条巡逻令（选空闲 C）。
	page.call("_set_tab", "order")
	Select_index(page.get_node("%TaskKind") as OptionButton, 2)
	await process_frame
	var box_c := page.find_child("Ship_qiming_guard_c", true, false) as CheckBox
	check(box_c != null and not box_c.disabled, "指挥官可勾选空闲 C 舰")
	box_c.button_pressed = true
	(page.get_node("%Duration") as SpinBox).value = 3
	(page.get_node("%Submit") as Button).pressed.emit()
	await process_frame
	await process_frame
	var notice := page.get_node("%Notice") as Label
	check(notice.text.contains("下达任务成功") and notice.text.contains("命令 #"), "面板确认下达并返回命令编号")
	check(_page().active_tab() == "queue", "下达后进入任务队列")
	check(_d.orders_for(&"qiming_guard", true).size() == 2 and int(_d.ships.qiming_guard_c.order_id) == 3, "军令写入权威 defense 并占用 C")
	var detail := (_page().get_node("%QueueDetail") as Label).text
	check(detail.contains("军令 #3") and detail.contains("巡逻") and detail.contains("执行中") and detail.contains("进度"), "队列详情显示当前段/状态/进度/占用兵力")
	var history := (_page().get_node("%QueueHistory") as Label).text
	check(history.contains("命令历史") and history.contains("巡逻军令 #3"), "队列历史显示签发记录")
	# 推进世界 tick 到巡逻完成；面板刷新后未完成→完成。
	_d.advance(_s, 400)
	_page().refresh()
	await process_frame
	_page().call("_select_order_in_queue", 3)
	await process_frame
	check(_d.order(3).state == &"completed", "权威时钟推进后巡逻令完成")
	check((_page().get_node("%QueueDetail") as Label).text.contains("完成"), "面板显示真实完成状态")
	check((_page().get_node("%QueueHistory") as Label).text.contains("巡逻完成"), "历史保留完成记录")
	check(int(_d.ships.qiming_guard_c.order_id) == 0, "任务完成后释放 C")

func _check_garrison_and_history() -> void:
	var page := _page()
	page._org_id = &"qiming_guard"
	page.call("_set_tab", "garrison")
	await process_frame
	check(page._government == &"qiming_civil", "驻防页按组织上级默认选中启明政府")
	var req_opt := page.get_node("%Requirement") as OptionButton
	check(req_opt.item_count == 4, "驻防页列出启明政府四站")
	var pick := page.find_child("GarrisonRow_qiming_station", true, false) as Button
	check(pick != null, "驻防行可点选")
	if pick != null:
		pick.pressed.emit()
		await process_frame
	var protect := (page.get_node("%ProtectTrade") as Label).text
	check(protect.contains("保护贸易") and protect.contains("开启") and protect.contains("政策版本 1"), "保护贸易显示开关与政策版本（读取注入政策簿）")
	var summary := (page.get_node("%GarrisonSummary") as Label).text
	check(summary.contains("在岗 2") and summary.contains("缺编 6") and summary.contains("驻防站 4") and summary.contains("保护贸易井：启明港"), "驻防总览分列在岗、在途、缺编与保护贸易井")
	check((req_opt.get_item_text(req_opt.selected)).contains("在岗 2/2") and (req_opt.get_item_text(req_opt.selected)).contains("缺编 0"), "所选驻防站行显示 2/2 在岗、无缺编")
	(page.get_node("%MinShips") as SpinBox).value = 3
	(page.get_node("%Priority") as OptionButton).select(2)
	(page.get_node("%ApplyGarrison") as Button).pressed.emit()
	await process_frame
	await process_frame
	var req: Dictionary = _d.garrison_requirement(&"qiming_station")
	check(int(req.min_ships) == 3 and int(req.priority) == 2, "面板修改驻防需求写入权威 defense")
	pick = page.find_child("GarrisonRow_qiming_station", true, false) as Button
	if pick != null:
		pick.pressed.emit()
		await process_frame
	check((page.get_node("%GarrisonSummary") as Label).text.contains("缺编 7"), "最低驻防提高后总览缺编增加 1（7）")
	check(((page.get_node("%Requirement") as OptionButton).get_item_text((page.get_node("%Requirement") as OptionButton).selected)).contains("在岗 2/3"), "所选驻防站行更新为在岗 2/3")
	(page.get_node("%Draft") as Button).pressed.emit()
	await process_frame
	var detail := (page.get_node("%GarrisonDetail") as Label).text
	check(detail.contains("增援草案") and detail.contains("建议") and detail.contains("C") and detail.contains("5.0 秒"), "增援草案建议空闲 C 舰并给出 ETA（同井井内转泊 5 秒）")
	check(_d.orders_for(&"qiming_guard", true).size() == 2, "增援草案不产生军令")
	check((page.get_node("%RequestReinforce") as Button).disabled == false, "草案授权后可下达增援令")
	(page.get_node("%RequestReinforce") as Button).pressed.emit()
	await process_frame
	await process_frame
	check((page.get_node("%Notice") as Label).text.contains("驻防增援成功") and (page.get_node("%Notice") as Label).text.contains("秒"), "面板下达增援令成功并显示预计抵达")
	var st_mid: Dictionary = _d.garrison_status(_s, &"qiming_station")
	check(int(st_mid.on_count) == 2 and int(st_mid.transit_count) == 1 and (st_mid.in_transit as Array).has(&"qiming_guard_c"), "增援 C 尚在井内转泊时只算在途，不计在岗")
	check(_d.orders_for(&"qiming_guard", true).size() == 3 and _d.order(4).type == &"guard", "增援写入权威军令（守站增援段）")
	# 推进到 C 实际抵达（tick 400 + 300 = 700）后才计入在岗。
	_d.advance(_s, 700)
	page.refresh()
	await process_frame
	_page().call("_pick_requirement", &"qiming_station")
	await process_frame
	check(_page().active_tab() == "garrison", "刷新后保持驻防页")
	var st: Dictionary = _d.garrison_status(_s, &"qiming_station")
	check(int(st.on_count) == 3 and int(st.gap) == 0 and (st.on_station as Array).has(&"qiming_guard_c"), "增援 C 实际抵达后 3/3 在岗、缺口归零")
	check((_page().get_node("%GarrisonDetail") as Label).text.contains("在岗 3/3"), "驻防详情显示 3/3 在岗")
	# 跳转委托部队（组织页）。
	(_page().get_node("%ViewOrg") as Button).pressed.emit()
	await process_frame
	await process_frame
	check(_shell.active_app_id() == &"organization" and _organization_page().subject == "military/qiming_guard", "驻防页跳转组织页的委托部队")
	_shell.go_back()
	await process_frame
	await process_frame
	check(_shell.active_app_id() == &"defense" and _page().active_tab() == "garrison", "返回后仍在军事指挥驻防页")

func _check_request_entry_and_switch() -> void:
	# 通知/外部按井带入：subject=faction，page=garrison，well_id=qiming_hub → 选定该政府与井内驻防站。
	var req := TabletOpenRequest.new(&"defense", &"link", "faction/qiming_civil")
	req.page = &"garrison"
	req.well_id = &"qiming_hub"
	_shell.manager.open(req)
	await process_frame
	await process_frame
	var page := _page()
	check(_shell.active_app_id() == &"defense" and page.active_tab() == "garrison" and page._government == &"qiming_civil", "按政府+页签请求打开驻防页")
	check(page._garrison_station == &"qiming_station", "按井带入定位到该井驻防站")
	# 再按军事组织+页签请求：切回该组织并打开队列。
	var req2 := TabletOpenRequest.new(&"defense", &"link", "military/iron_guard")
	req2.page = &"queue"
	_shell.manager.open(req2)
	await process_frame
	await process_frame
	page = _page()
	check(page._org_id == &"iron_guard" and page.active_tab() == "queue", "按军事组织请求切换组织与页签")
	check((page.get_node("%Role") as Label).text.contains("公开档案"), "赤铁防卫军对玩家为公开档案")
	check((page.get_node("%Withdraw") as Button).disabled, "无权组织的撤回按钮禁用")
	# 切到其他应用再回来：面板选择与页签保持。
	var req3 := TabletOpenRequest.new(&"defense", &"link", "military/qiming_guard")
	req3.page = &"garrison"
	_shell.manager.open(req3)
	await process_frame
	await process_frame
	_shell.select_app(&"profile")
	await process_frame
	_shell.select_app(&"defense")
	await process_frame
	await process_frame
	page = _page()
	check(page._org_id == &"qiming_guard" and page.active_tab() == "garrison", "切换应用后返回军事指挥保持原组织与页签")
	check((page.get_node("%Role") as Label).text.contains("指挥官"), "返回后仍按真实权限显示指挥官")

func Select_index(opt: OptionButton, index: int) -> void:
	if index >= 0 and index < opt.item_count:
		opt.select(index)
		opt.item_selected.emit(index)
