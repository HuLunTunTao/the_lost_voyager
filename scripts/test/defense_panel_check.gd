extends "res://scripts/test/counted_check_tree.gd"

## 平板军事操作面板回归：公开档案只读、按井筛选/勾选与驻防提示、任务预览拒绝原因、确认下达、
## 追加/重排/替换/撤回、政府驻防面板与增援草案/增援令、跳转组织页。
const Support := preload("res://scripts/test/defense_test_support.gd")
const Defense := preload("res://scripts/rpg/rpg_defense.gd")
const PANEL_SCENE := "res://scene/ui/component/tablet/app/defense/defense_command.tscn"
const PanelScript := preload("res://scripts/ui/component/tablet/app/defense/defense_command.gd")

var _panel: PanelScript
var _s: UniverseState
var _d: Defense
var _navigated: Array = []

func _run() -> void:
	var w := Support.new_world([&"qiming_hub"])
	if not (w.get("s") is UniverseState) or not (w.get("d") is Defense):
		check(false, "无法创建军令面板测试世界")
		done("defense_panel")
		return
	_s = w.s
	_d = w.d
	_panel = (load(PANEL_SCENE) as PackedScene).instantiate() as PanelScript
	root.add_child(_panel)
	await process_frame
	_panel.notice.connect(func(_text: String) -> void: pass)
	_panel.navigate.connect(func(request: TabletOpenRequest) -> void: _navigated.append(request))
	_panel.bind(_s, _d)
	await process_frame
	await _check_public_and_fleet()
	await _check_order_form_and_submit()
	await _check_queue_operations()
	await _check_garrison_panel()
	await _check_other_orgs()
	_panel.queue_free()
	await process_frame
	done("defense_panel")

func _select_org(org_id: StringName) -> void:
	var opt := _panel.get_node("%Org") as OptionButton
	for i in opt.item_count:
		if StringName(opt.get_item_metadata(i)) == org_id:
			opt.select(i)
			opt.item_selected.emit(i)
			return
	check(false, "组织下拉缺少 " + String(org_id))

func _select_meta(opt: OptionButton, id: Variant) -> bool:
	for i in opt.item_count:
		if opt.get_item_metadata(i) == id:
			opt.select(i)
			opt.item_selected.emit(i)
			return true
	return false

func _ship_box(ship_id: StringName) -> CheckBox:
	return _panel.find_child("Ship_" + String(ship_id), true, false) as CheckBox

func _check_public_and_fleet() -> void:
	var org_opt := _panel.get_node("%Org") as OptionButton
	check(org_opt.item_count >= 6 and org_opt.selected == 0, "组织下拉列出五个军事组织与犯罪组织")
	var role := _panel.get_node("%Role") as Label
	var tabs := _panel.get_node("%Tabs") as HFlowContainer
	check(tabs.get_child_count() == 4 and tabs.get_node_or_null("Tab_fleet") != null and tabs.get_node_or_null("Tab_order") != null and tabs.get_node_or_null("Tab_queue") != null and tabs.get_node_or_null("Tab_garrison") != null, "面板提供部队/下达任务/任务队列/驻防四个页签")
	check(role.text.contains("公开档案"), "初始非指挥官只看到公开档案")
	var kind_opt := _panel.get_node("%TaskKind") as OptionButton
	check(kind_opt.item_count == 6 and kind_opt.get_item_text(0) == "守站" and kind_opt.get_item_text(4) == "进攻", "任务类型下拉包含六类任务")
	_select_org(&"qiming_guard")
	await process_frame
	check(role.text.contains("公开档案"), "无军权者选卫队仍为公开档案")
	var subtitle := _panel.get_node("%Subtitle") as Label
	check(subtitle.text.contains("启明星域卫队") and subtitle.text.contains("上级") and subtitle.text.contains("长官"), "公开档案显示组织上级与长官")
	check((_ship_box(&"qiming_guard_a") as CheckBox).disabled and (_ship_box(&"qiming_guard_c") as CheckBox).disabled, "无权者不能勾选调舰")
	# 授予政府首脑：可调兵，按井筛选并勾选编队/单舰。
	Support.make_player_leader(_s)
	_d.register_ship(_s, &"qiming_guard_far", {"org": &"qiming_guard", "name": "卫队远舰", "well": &"red_iron_belt",
		"station": &"red_iron_station", "state": &"station"})
	_panel.refresh()
	await process_frame
	check(role.text.contains("指挥官"), "政府首脑显示指挥官身份")
	check(subtitle.text.contains("可用舰"), "指挥官可见实际可用舰统计")
	var well_filter := _panel.get_node("%WellFilter") as OptionButton
	check(well_filter.item_count == 3, "井筛选列出全部与组织所在井")
	_select_meta(well_filter, &"red_iron_belt")
	await process_frame
	check(_ship_box(&"qiming_guard_a") == null and _ship_box(&"qiming_guard_far") != null, "按井筛选只显示该井舰船")
	_select_meta(well_filter, &"")
	await process_frame
	var box_a := _ship_box(&"qiming_guard_a")
	var box_b := _ship_box(&"qiming_guard_b")
	var box_c := _ship_box(&"qiming_guard_c")
	check(box_a != null and box_b != null and box_c != null and not box_a.disabled and not box_c.disabled, "指挥官可勾选舰船（守站舰可明确点名，非无提示禁用）")
	check(box_a.text.contains("守站") and box_c.text.contains("待命") and box_a.text.contains("HP 120/120"), "舰船行显示当前任务与战损")
	# 勾选守站舰：摘要提示调走后驻防缺口与补给。
	box_a.button_pressed = true
	box_b.button_pressed = true
	var info := _panel.get_node("%SelectedInfo") as Label
	check(info.text.contains("已选 2 艘") and info.text.contains("缺编 2") and info.text.contains("50 Cr"), "选中守站 A/B 时摘要显示调走后驻防缺口与补给费用")
	box_a.button_pressed = false
	box_b.button_pressed = false
	box_c.button_pressed = true
	check(info.text.contains("已选 1 艘") and info.text.contains("不造成最低驻防缺口"), "选中空闲 C 时提示不造成驻防缺口")
	# 编队选择：登记编队后一键勾选成员。
	_d.set_squad(_s, &"qg_couple", {"org": &"qiming_guard", "name": "启明一号编队", "ships": [&"qiming_guard_a", &"qiming_guard_b"]})
	_panel.refresh()
	await process_frame
	var squad_btn := _panel.find_child("Squad_qg_couple", true, false) as Button
	check(squad_btn != null and squad_btn.text == "选择编队", "面板列出自组织编队")
	squad_btn.pressed.emit()
	await process_frame
	var info2 := _panel.get_node("%SelectedInfo") as Label
	check((_ship_box(&"qiming_guard_a") as CheckBox).button_pressed and (_ship_box(&"qiming_guard_b") as CheckBox).button_pressed and info2.text.contains("已选 3 艘"), "选择编队勾选全部成员并累加已选")
	squad_btn.pressed.emit()
	await process_frame
	check(not (_ship_box(&"qiming_guard_a") as CheckBox).button_pressed and (_ship_box(&"qiming_guard_c") as CheckBox).button_pressed, "取消编队保留单舰选择")

func _check_order_form_and_submit() -> void:
	_panel.call("_set_tab", "order")
	await process_frame
	var preview := _panel.get_node("%Preview") as Label
	var kind := _panel.get_node("%TaskKind") as OptionButton
	var well_opt := _panel.get_node("%TaskWell") as OptionButton
	var station_opt := _panel.get_node("%TaskStation") as OptionButton
	# 默认守站（已选 C）：可下达。
	check(preview.text.contains("可下达") and preview.text.contains("守站") and preview.text.contains("路线"), "默认守站表单显示路线与可下达预览")
	check(station_opt.item_count >= 2, "目标站按所选井列出")
	# 进攻：无合法目标 → 预览拒绝；登记通缉并选碎星边缘后出现合法目标。
	Select_index(kind, 4)
	await process_frame
	var target_opt := _panel.get_node("%AttackTarget") as OptionButton
	check(target_opt.item_count == 1 and target_opt.get_item_text(0).contains("无合法进攻目标"), "无交战许可时进攻目标列表为空并说明")
	check(preview.text.contains("不可下达") and preview.text.contains("不可下达（bad_target）") and preview.text.contains("合法目标"), "无合法目标时预览显示拒绝原因与错误码")
	_d.add_wanted(_s, &"qiming_civil", &"crimson_chain", &"shattered_rim", [], -1, 1, "fixture")
	_select_meta(well_opt, &"shattered_rim")
	await process_frame
	check(target_opt.item_count >= 1 and target_opt.get_item_metadata(0) == &"crimson_chain", "导入通缉许可后列出合法进攻对象")
	check(preview.text.contains("可下达") and preview.text.contains("交战许可") and preview.text.contains("追击边界"), "进攻预览展示交战许可、路线、ETA 与追击边界")
	# 改为巡逻并只选 A 单舰：无紧急权限调走守站舰 → 预览最低驻防缺口。
	Select_index(kind, 2)
	await process_frame
	(_ship_box(&"qiming_guard_c") as CheckBox).button_pressed = false
	(_ship_box(&"qiming_guard_a") as CheckBox).button_pressed = true
	_select_meta(well_opt, &"qiming_hub")
	await process_frame
	check(preview.text.contains("不可下达") and preview.text.contains("garrison_shortage") and preview.text.contains("缺编 1"), "调走 A 的巡逻令预览显示最低驻防缺口")
	check((_panel.get_node("%Submit") as Button).disabled == false, "预览失败时仍可提交以查看权威端拒绝反馈")
	(_panel.get_node("%Submit") as Button).pressed.emit()
	await process_frame
	var notice := _panel.get_node("%Notice") as Label
	check(notice.text.contains("下达任务被拒") and notice.text.contains("garrison_shortage"), "提交被拒时面板显示拒绝原因")
	check(_d.orders_for(&"qiming_guard", false).size() == 1, "被拒提交不产生新军令")
	# 勾选上级紧急令与期限 → 预览风险 → 下达成功。
	(_panel.get_node("%Emergency") as CheckBox).button_pressed = true
	await process_frame
	check(preview.text.contains("可下达") and preview.text.contains("风险：") and preview.text.contains("突破最低驻防"), "勾选紧急令与期限后预览显示风险")
	(_panel.get_node("%Submit") as Button).pressed.emit()
	await process_frame
	check(notice.text.contains("下达任务成功") and notice.text.contains("命令 #"), "确认后返回命令编号与状态")
	check(_panel.active_tab() == "queue", "下达后切到任务队列展示新军令")
	var qopt := _panel.get_node("%Queue") as OptionButton
	check(qopt.item_count == 2, "任务队列列出默认守站令与新紧急令")
	var detail := _panel.get_node("%QueueDetail") as Label
	check(detail.text.contains("当前段") and detail.text.contains("进度") and detail.text.contains("风险"), "任务队列展示当前段、进度与风险")
	check(int(_d.ships.qiming_guard_a.order_id) == 3 and _d.garrison_status(_s, &"qiming_station").on_count == 1, "面板下达真实占用 A 并立即体现驻防缺口")
	# 用同一表单下达巡逻（选 C）供后续队列表操作。
	_panel.call("_set_tab", "order")
	Select_index(kind, 2)
	await process_frame
	(_ship_box(&"qiming_guard_a") as CheckBox).button_pressed = false
	(_ship_box(&"qiming_guard_c") as CheckBox).button_pressed = true
	(_panel.get_node("%Emergency") as CheckBox).button_pressed = false
	(_panel.get_node("%Duration") as SpinBox).value = 5
	_select_meta(well_opt, &"qiming_hub")
	await process_frame
	check(preview.text.contains("可下达") and preview.text.contains("巡逻"), "巡逻表单预览可下达")
	(_panel.get_node("%Submit") as Button).pressed.emit()
	await process_frame
	check(notice.text.contains("下达任务成功") and qopt.item_count == 3, "面板下达巡逻令 #4")

func Select_index(opt: OptionButton, index: int) -> void:
	if index >= 0 and index < opt.item_count:
		opt.select(index)
		opt.item_selected.emit(index)

func _pending_kinds(order_id: int) -> Array:
	var view: Dictionary = _d.order_view(_s, order_id)
	var kinds: Array = []
	for i in range(int(view.current_index) + 1, (view.segments as Array).size()):
		if view.segments[i].state == &"pending":
			kinds.append(view.segments[i].kind)
	return kinds

func _check_queue_operations() -> void:
	var qopt := _panel.get_node("%Queue") as OptionButton
	var pending_opt := _panel.get_node("%PendingSegment") as OptionButton
	var notice := _panel.get_node("%Notice") as Label
	var detail := _panel.get_node("%QueueDetail") as Label
	var patrol_id := int(qopt.get_item_metadata(qopt.selected))
	check(patrol_id == 4 and (_panel.get_node("%Append") as Button).disabled == false, "队列选中新巡逻令，可追加任务段")
	# 追加两段：巡逻（无显式舰，启用时自动选派）与返航；之后重排。
	_panel.call("_set_tab", "order")
	Select_index(_panel.get_node("%TaskKind") as OptionButton, 2)
	await process_frame
	(_panel.get_node("%Duration") as SpinBox).value = 4
	(_panel.get_node("%Append") as Button).pressed.emit()
	await process_frame
	check(notice.text.contains("追加任务段成功"), "追加巡逻段成功")
	Select_index(_panel.get_node("%TaskKind") as OptionButton, 5)
	await process_frame
	(_panel.get_node("%Append") as Button).pressed.emit()
	await process_frame
	check(notice.text.contains("追加任务段成功"), "追加返航段成功")
	check(_pending_kinds(patrol_id) == [&"patrol", &"return"], "队列追加后待执行段顺序为 巡逻→返航")
	check(pending_opt.item_count == 2, "待执行段下拉列出两段")
	check((_panel.get_node("%QueueDetail") as Label).text.contains("下一段：巡逻"), "详情显示下一段与占用兵力")
	# 上移/下移：选第 1 个待执行段并下移。
	pending_opt.select(0)
	pending_opt.item_selected.emit(0)
	await process_frame
	(_panel.get_node("%Down") as Button).pressed.emit()
	await process_frame
	check(notice.text.contains("重排待执行段成功") and _pending_kinds(patrol_id) == [&"return", &"patrol"], "下移待执行段后顺序变为 返航→巡逻")
	check(((_panel.get_node("%QueueDetail") as Label).text).contains("下一段：返航"), "重排后队列详情同步")
	# 替换待执行段：选第 3 段（巡逻）替换成增援。
	pending_opt.select(1)
	pending_opt.item_selected.emit(1)
	await process_frame
	_panel.call("_set_tab", "order")
	Select_index(_panel.get_node("%TaskKind") as OptionButton, 3)
	await process_frame
	(_panel.get_node("%Duration") as SpinBox).value = 3
	(_panel.get_node("%Replace") as Button).pressed.emit()
	await process_frame
	check(notice.text.contains("替换待执行段成功"), "替换待执行段成功")
	var view: Dictionary = _d.order_view(_s, patrol_id)
	check(view.segments[2].kind == &"reinforce" and int(view.segments[2].duration_ticks) == 180 and view.segments[1].kind == &"return", "替换后第 3 段变为增援（180 tick），第 2 段仍为返航")
	# 撤回：等待实际返航；推进至抵达后状态为已撤回。
	(_panel.get_node("%Withdraw") as Button).pressed.emit()
	await process_frame
	check(notice.text.contains("撤回军令成功") and _d.order(patrol_id).state == &"withdrawing", "撤回国令后进入撤回中（等待返航抵达）")
	check((_panel.get_node("%QueueDetail") as Label).text.contains("撤回中"), "撤回期间队列详情显示撤回中")
	_d.advance(_s, _d.tick + 320)
	_panel.refresh()
	await process_frame
	_panel.call("_select_order_in_queue", patrol_id)
	await process_frame
	check(_d.order(patrol_id).state == &"withdrawn" and (_panel.get_node("%QueueDetail") as Label).text.contains("已撤回"), "返航抵达后面板显示已撤回")
	check((_panel.get_node("%Withdraw") as Button).disabled, "已结束军令撤回按钮置灰")
	check((_panel.get_node("%Up") as Button).disabled and (_panel.get_node("%Down") as Button).disabled, "已结束军令重排按钮置灰")

func _check_garrison_panel() -> void:
	_panel.call("_set_tab", "garrison")
	await process_frame
	var gov_opt := _panel.get_node("%Government") as OptionButton
	var protect := _panel.get_node("%ProtectTrade") as Label
	var summary := _panel.get_node("%GarrisonSummary") as Label
	var req_opt := _panel.get_node("%Requirement") as OptionButton
	check(gov_opt.item_count == 2 and _select_meta(gov_opt, &"qiming_civil"), "驻防面板列出政府并选中启明政府")
	await process_frame
	check(summary.text.contains("在岗") and summary.text.contains("缺编") and summary.text.contains("保护贸易井"), "驻防总览分列在岗、在途、缺编与保护贸易井")
	check(req_opt.item_count == 4, "驻防下拉列出启明政府四个辖区站")
	var pick_btn := _panel.find_child("GarrisonRow_qiming_station", true, false) as Button
	check(pick_btn != null and pick_btn.text.contains("在岗") and pick_btn.text.contains("缺编"), "驻防行列出每站在岗/在途/缺编与紧急风险")
	pick_btn.pressed.emit()
	await process_frame
	check(protect.text.contains("保护贸易") and protect.text.contains("开启") and protect.text.contains("政策版本 1"), "保护贸易标签显示开关与政策版本")
	var detail := _panel.get_node("%GarrisonDetail") as Label
	check(detail.text.contains("在岗") and detail.text.contains("缺编") and detail.text.contains("站炮不计入"), "驻防详情说明在岗/在途/缺编与计数规则")
	check((_panel.get_node("%MinShips") as SpinBox).value == 2 and (_panel.get_node("%DelegateOrg") as OptionButton).selected >= 0, "选中驻防站后回填最低舰数与委托部队")
	# 修改最低舰数/优先级并应用。
	(_panel.get_node("%MinShips") as SpinBox).value = 3
	(_panel.get_node("%Priority") as OptionButton).select(2)
	(_panel.get_node("%ApplyGarrison") as Button).pressed.emit()
	await process_frame
	var req: Dictionary = _d.garrison_requirement(&"qiming_station")
	check(int(req.min_ships) == 3 and int(req.priority) == 2 and (_panel.get_node("%Notice") as Label).text.contains("应用驻防设置成功"), "面板应用驻防设置写入真实需求")
	# 增援草案不占船；下达增援令后 C 到场在岗。
	var before_order_count: int = _d.orders_for(&"qiming_guard", true).size()
	(_panel.get_node("%Draft") as Button).pressed.emit()
	await process_frame
	check(detail.text.contains("增援草案") and detail.text.contains("建议"), "生成增援草案并展示建议兵力与 ETA")
	check(_d.orders_for(&"qiming_guard", true).size() == before_order_count and int(_d.ships.qiming_guard_c.order_id) == 0, "增援草案不占船不发令")
	check((_panel.get_node("%RequestReinforce") as Button).disabled == false, "有可用增援舰时下达增援令按钮可用")
	(_panel.get_node("%RequestReinforce") as Button).pressed.emit()
	await process_frame
	check((_panel.get_node("%Notice") as Label).text.contains("驻防增援成功"), "面板下达增援令成功")
	var st: Dictionary = _d.garrison_status(_s, &"qiming_station")
	check(st.on_count == 2 and st.transit_count == 1 and int(st.gap) == 1, "增援 C 到岗后 2/3 在岗、1 艘在途、仍缺编 1")
	check(_panel.get_node("%GarrisonDetail") != null, "增援后驻防详情仍可读")
	# 跳转组织页。
	_navigated.clear()
	_panel.call("_pick_requirement", &"qiming_station")
	await process_frame
	(_panel.get_node("%ViewOrg") as Button).pressed.emit()
	await process_frame
	check(_navigated.size() == 1 and (_navigated[0] as TabletOpenRequest).app == &"organization" and (_navigated[0] as TabletOpenRequest).subject == "military/qiming_guard", "查看委托部队发出组织页跳转请求")
	# 无权政府：只读提示，编辑按钮禁用。
	_select_meta(gov_opt, &"iron_civil")
	await process_frame
	check((_panel.get_node("%ApplyGarrison") as Button).disabled, "非控制政府的驻防设置按钮置灰")
	(_panel.get_node("%ApplyGarrison") as Button).pressed.emit()
	await process_frame
	check(int(_d.garrison_requirement(&"red_iron_station").priority) == 1, "无权操作不改变赤铁驻防")

func _check_other_orgs() -> void:
	_select_org(&"crimson_chain")
	await process_frame
	_panel.call("_set_tab", "order")
	await process_frame
	check((_panel.get_node("%Role") as Label).text.contains("公开档案"), "犯罪组织默认显示公开档案")
	check((_panel.get_node("%Submit") as Button).disabled, "无权查看犯罪组织时下达按钮禁用")
	var preview := _panel.get_node("%Preview") as Label
	check(preview.text.contains("公开档案只读"), "无权者看不到可操作预览")
	var subtitle := _panel.get_node("%Subtitle") as Label
	check(subtitle.text.contains("赤链会") and subtitle.text.contains("犯罪组织"), "公开档案显示犯罪组织类型")
