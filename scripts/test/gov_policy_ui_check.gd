extends "res://scripts/test/counted_check_tree.gd"

## 第 4.4 节统一政府政策面板：真实平板页面接入、混合值、草案、预览、提交、待生效、历史、军令入口与只读。
const PolicyBook := preload("res://scripts/rpg/rpg_policy_book.gd")
const PolicyDefinition := preload("res://scripts/rpg/rpg_policy_definition.gd")
const GOV_QIMING := &"qiming_civil"
const GOV_IRON := &"iron_civil"
const WELL_A := &"red_iron_belt"
const WELL_B := &"amber_forge"
const WELL_C := &"ember_gate"

var _shell: TabletShell
var _state: UniverseState

func _frames(count := 2) -> void:
	for i in count:
		await process_frame

func _select_option(option: OptionButton, metadata: Variant) -> bool:
	for index in option.item_count:
		if option.get_item_metadata(index) == metadata:
			option.select(index)
			option.item_selected.emit(index)
			return true
	return false

func _category_button(panel: Node, text: String) -> Button:
	for row in panel.get_node("%CategoryBar").get_children():
		if row is Button and (row as Button).text == text:
			return row as Button
	return null

func _run() -> void:
	_state = UniverseState.create_new()
	_state.governance.governments[GOV_IRON].leader = &"player"
	_state.governance.governments[GOV_QIMING].leader = &"player"
	var book := _state.governance.policy_book(_state)
	# 真实防务已由 UniverseState 注入：保护贸易预检应读取并显示真实可用兵力，而不是未接入提示。
	check(_state.defense != null, "真实防务服务已注入世界状态")
	var real_ready_a := _state.governance.policy_readiness(_state, GOV_IRON, WELL_A)
	var real_ready_b := _state.governance.policy_readiness(_state, GOV_IRON, WELL_B)
	check(bool(real_ready_a.get("linked", false)) and bool(real_ready_b.get("linked", false)) \
		and real_ready_a.get("source", "") == "defense" and real_ready_b.get("source", "") == "defense" \
		and int(real_ready_a.get("available", 0)) > 0 and int(real_ready_b.get("available", 0)) > 0,
		"真实防务就绪查询已联动并返回可用巡逻舰")
	var real_force_text := "可响应 %d 艘空闲巡逻舰，在岗/在途 %d 艘" % [int(real_ready_a.available), int(real_ready_a.committed)]
	_shell = load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	_shell.setup(_state, {"station_id": _state.docked_station_id})
	root.add_child(_shell)
	await _frames(2)
	_shell.select_app(&"organization")
	await _frames(2)
	var page = _shell.get_active_app_node()
	check(page != null and page.has_method("open_policy_tab"), "平板组织页已加载")
	# 正常入口：平板 → 组织 → 我的组织 → 赤铁自治政府 tile → 政府政策页签。
	page._select("我的组织")
	await _frames()
	var gov_tile: Button = null
	for candidate in page.get_node("%Rows").find_children("*", "Button", true, false):
		var title_node := (candidate as Button).get_node_or_null("Line/Copy/Title") as Label
		if title_node != null and title_node.text == "赤铁自治政府":
			gov_tile = candidate as Button
			break
	check(gov_tile != null, "组织页我的组织列出玩家领导的政府 tile")
	if gov_tile == null:
		done("gov_policy_ui")
		return
	gov_tile.pressed.emit()
	await _frames(2)
	page = _shell.get_active_app_node()
	check(page.subject == "faction/iron_civil", "点击政府 tile 进入该政府组织页")
	var tab_texts: Array[String] = []
	for tab_button in page.get_node("%Tabs").get_children():
		if tab_button is Button:
			tab_texts.append((tab_button as Button).text)
	check(tab_texts.has("政府政策"), "政府组织页签包含「政府政策」入口")
	var policy_tab_button: Button = null
	for tab_button in page.get_node("%Tabs").get_children():
		if tab_button is Button and (tab_button as Button).text == "政府政策":
			policy_tab_button = tab_button as Button
	check(policy_tab_button != null, "政府政策页签按钮存在")
	if policy_tab_button == null:
		done("gov_policy_ui")
		return
	policy_tab_button.pressed.emit()
	await _frames()
	var panel = page.get_node("%PolicyPanel")
	check(panel.visible and panel.government_id() == GOV_IRON and page.get_node("%Columns").visible == false, "平板 → 组织 → 某政府 → 政府政策 打开统一面板")
	check(not page.get_node("%Cabinet").visible, "政策面板不与内阁页重叠显示")
	# 顶部政府、范围与搜索。
	var gov_option := panel.get_node("%GovernmentOption") as OptionButton
	var scope_option := panel.get_node("%ScopeOption") as OptionButton
	check(gov_option.item_count == 2 and gov_option.get_item_text(gov_option.selected) == "赤铁自治政府", "顶部可切换政府")
	check(scope_option.item_count == 5 and scope_option.get_item_text(0) == "全部直属辖区" and scope_option.get_item_text(4) == "多选辖区…", "范围支持全辖区、单井与多选井")
	check(panel.current_policy_ids() == [&"tax_rate", &"service_level", &"protect_trade"], "面板按登记定义生成内置政策行")
	var row_tax := panel.get_node("%PolicyList/Row_tax_rate") as Button
	var row_protect := panel.get_node("%PolicyList/Row_protect_trade") as Button
	check(row_tax != null and row_protect != null, "现行政行具备稳定节点名")
	check(row_tax.text.contains("各地不同"), "多选辖区值不同时显示「各地不同」")
	check(row_protect.text.contains("关闭") and row_protect.text.contains("待生效 —"), "保护贸易行显示现行值与待生效占位")
	# 混合值保持原样：未触碰不产生草案。
	row_tax.pressed.emit()
	await _frames()
	check(panel.selected_policy() == &"tax_rate", "选择一行在右侧查看详情")
	var current_values := panel.get_node("%CurrentValues") as VBoxContainer
	var current_text := "\n".join(current_values.get_children().map(func(node: Node) -> String: return (node as Label).text))
	check(current_text.contains("3%") and current_text.contains("5%") and current_text.contains("初始设定") and current_text.contains("生效星历"), "详情逐井列出现行值、来源、生效时间与发布人")
	check((panel.get_node("%DetailTitle") as Label).text.contains("交易税率"), "详情标题对应当前政策")
	var add_draft := panel.get_node("%AddDraft") as Button
	check(add_draft.disabled and panel.get_node("%PreviewButton").disabled, "未触碰的混合值保持原样，不能直接提交空草案")
	panel._add_to_draft()
	check(panel.draft_count() == 0 and (panel.get_node("%Feedback") as Label).text.contains("请先选择"), "未触碰时加入草案被拒绝并给出说明")
	var edit_control := panel.get_node("%ValueEditor/ValueControl") as SpinBox
	check(edit_control != null and is_equal_approx(edit_control.min_value, 0.0) and is_equal_approx(edit_control.max_value, 8.0) and is_equal_approx(edit_control.step, 1.0) and (is_equal_approx(edit_control.value, 3.0) or is_equal_approx(edit_control.value, 5.0)), "税率编辑复用范围控件 0%～8%，未触碰混合值取首井原值")
	edit_control.value = 6.0
	await _frames()
	check(not add_draft.disabled, "设置新值后可加入草案")
	var impact_text := (panel.get_node("%ImpactPreview") as Label).text
	check(impact_text.contains("3% → 6%") and impact_text.contains("5% → 6%") and impact_text.contains("不保证"), "影响预览按井显示原值→新值并仅按既有成交额估算税款")
	add_draft.pressed.emit()
	await _frames()
	check(panel.draft_count() == 3, "三井统一调至 6% 生成三条草案")
	check((panel.get_node("%DraftSummary") as Label).text.contains("已修改 3 项") and (panel.get_node("%DraftSummary") as Label).text.contains("3 个辖区"), "底部汇总草案项数与辖区数")
	# 切换分类不丢草案。
	var category_finance := _category_button(panel, "财政")
	check(category_finance != null, "分类页签按定义生成")
	category_finance.pressed.emit()
	await _frames()
	check(panel.current_policy_ids().size() == 1 and panel.current_policy_ids()[0] == &"tax_rate", "切换分类筛选政策行")
	check(panel.draft_count() == 3, "切换分类不丢草案")
	_category_button(panel, "全部").pressed.emit()
	await _frames()
	# 放弃整份未提交草案。
	(panel.get_node("%DiscardDraft") as Button).pressed.emit()
	await _frames()
	check(panel.draft_count() == 0 and (panel.get_node("%Feedback") as Label).text.contains("放弃"), "可放弃整份未提交草案")
	# 多选辖区：只勾选甲、乙两井。
	check(_select_option(scope_option, "multi"), "切换到多选辖区")
	await _frames()
	check(panel.get_node("%MultiScope").visible and panel.get_node("%MultiScope").get_child_count() == 3, "多选模式列出各直属辖区复选")
	var check_c := panel.get_node("%MultiScope/Multi_ember_gate") as CheckBox
	check(check_c != null and check_c.button_pressed, "多选默认包含全部直属辖区")
	check_c.button_pressed = false
	await _frames()
	check(panel.scope_wells() == [WELL_B, WELL_A] or panel.scope_wells() == [WELL_A, WELL_B], "取消勾选后范围缩为甲、乙两井")
	check(panel.scope_wells().size() == 2 and not panel.scope_wells().has(WELL_C), "未勾选辖区不进入草案范围")
	var row_tax_mixed := panel.get_node("%PolicyList/Row_tax_rate") as Button
	check(row_tax_mixed.text.contains("各地不同"), "甲乙两井 3% 与 5% 仍显示各地不同")
	# 验收示例：只勾两井保护贸易，另单独把甲井服务调至充足 -> 共三条改动，税率不变。
	(panel.get_node("%PolicyList/Row_protect_trade") as Button).pressed.emit()
	await _frames()
	var trade_control := panel.get_node("%ValueEditor/ValueControl") as OptionButton
	check(trade_control != null and trade_control.item_count == 2 and trade_control.get_item_text(0) == "关闭" and trade_control.get_item_text(1) == "开启", "保护贸易复用开关式枚举控件")
	trade_control.select(1)
	trade_control.item_selected.emit(1)
	await _frames()
	var trade_impact := (panel.get_node("%ImpactPreview") as Label).text
	check(trade_impact.contains("保护本方、友好与中立") and trade_impact.contains("明确敌对") \
		and trade_impact.contains(real_force_text) and not trade_impact.contains("防务调度尚未接入") \
		and not trade_impact.contains("警告（可继续提交）"),
		"保护贸易影响预览列出保护群体、敌对例外，并在真实防务可用时显示已联动：" + real_force_text)
	(panel.get_node("%AddDraft") as Button).pressed.emit()
	await _frames()
	check(panel.draft_count() == 2 and (panel.get_node("%TabDraft") as Button).text == "我的草案 2", "两井保护贸易形成两条草案并更新页签计数")
	# 单井范围：甲井服务调至充足。
	check(_select_option(scope_option, String(WELL_A)), "切换单井范围")
	await _frames()
	(panel.get_node("%PolicyList/Row_service_level") as Button).pressed.emit()
	await _frames()
	var service_control := panel.get_node("%ValueEditor/ValueControl") as OptionButton
	check(service_control != null and service_control.item_count == 3 and service_control.get_item_text(2) == "充足", "服务档位复用三档枚举控件")
	service_control.select(2)
	service_control.item_selected.emit(2)
	await _frames()
	(panel.get_node("%AddDraft") as Button).pressed.emit()
	await _frames()
	check(panel.draft_count() == 3, "验收示例：共三条草案，税率未加入")
	check((panel.get_node("%DraftSummary") as Label).text.contains("已修改 3 项") and (panel.get_node("%DraftSummary") as Label).text.contains("2 个辖区"), "草案汇总三条涉及两辖区")
	# 切换政府不丢草案。
	check(_select_option(gov_option, GOV_QIMING), "顶部切换政府")
	await _frames()
	check(panel.government_id() == GOV_QIMING and panel.draft_count(GOV_IRON) == 3 and panel.draft_count(GOV_QIMING) == 0, "切换政府不丢失原政府草案")
	check(_select_option(gov_option, GOV_IRON), "切回赤铁政府")
	await _frames()
	check(panel.government_id() == GOV_IRON and panel.draft_count() == 3, "切回后原草案仍在")
	# 我的草案页签可单项还原/放弃。
	(panel.get_node("%TabDraft") as Button).pressed.emit()
	await _frames()
	check(panel.get_node("%PolicyList").get_child_count() == 3, "我的草案页签逐项列出三条草案")
	(panel.get_node("%TabCurrent") as Button).pressed.emit()
	await _frames()
	# 预览并提交。
	(panel.get_node("%PreviewButton") as Button).pressed.emit()
	await _frames()
	var preview_confirm := panel.get_node("%PreviewConfirm") as Button
	check(preview_confirm.visible and not preview_confirm.disabled, "预览页签显示可提交的确认按钮")
	var impact_rows := panel.get_node("%PolicyList").get_children().filter(func(node: Node) -> bool: return String(node.name).begins_with("Impact_"))
	check(impact_rows.size() == 3, "提交预览逐项列出三条原值→草案值")
	check(panel.get_node("%PolicyList").get_node_or_null("Impact_%s_tax_rate" % String(WELL_A)) == null and panel.get_node("%PolicyList").get_node_or_null("Impact_%s_tax_rate" % String(WELL_B)) == null, "预览不含未触碰的税率")
	var trade_preview_text := (panel.get_node("%%PolicyList/Impact_%s_protect_trade" % String(WELL_A)) as Label).text
	check(trade_preview_text.contains("关闭 → 开启") and trade_preview_text.contains("保护本方、友好与中立") \
		and trade_preview_text.contains("受影响站点") and trade_preview_text.contains(real_force_text),
		"预览显示保护贸易原值→草案值、保护群体、受影响站点与真实可用防务兵力")
	var warning_labels := panel.get_node("%PolicyList").get_children().filter(func(node: Node) -> bool: return String(node.name).begins_with("Warning_"))
	check(warning_labels.is_empty(), "真实可用防务时不显示未接入或缺兵警告")
	var preview_result: Dictionary = panel._preview
	var preview_warnings: Array = preview_result.get("warnings", [])
	check(preview_warnings.is_empty(), "真实可用防务时预检警告为空")
	var protect_preview_rows: Array = (preview_result.get("impact", []) as Array).filter(func(row: Dictionary) -> bool: return row.policy_id == PolicyBook.PROTECT_TRADE)
	check(protect_preview_rows.size() == 2 and protect_preview_rows.all(func(row: Dictionary) -> bool:
		var ready: Dictionary = row.impact.readiness
		return bool(ready.get("linked", false)) and ready.get("source", "") == "defense" \
			and int(ready.get("available", 0)) == int(real_ready_a.available)), "预检影响标记真实防务已联动与可用兵力")
	var service_preview_text := (panel.get_node("%%PolicyList/Impact_%s_service_level" % String(WELL_A)) as Label).text
	check(service_preview_text.contains("标准 → 充足") and service_preview_text.contains("预算变化") and service_preview_text.contains("受保护") == false, "预览显示服务档位旧→新与预算变化")
	preview_confirm.pressed.emit()
	await _frames()
	check((panel.get_node("%Feedback") as Label).text.contains("批次 #1") and (panel.get_node("%Feedback") as Label).text.contains("星历"), "提交后返回批次号与预定周期")
	check(panel.get_node("%TabPending").text == "待生效 3" and panel.draft_count() == 0, "提交成功后草案清空并转入待生效页签")
	var pending_panel := panel.get_node("%PolicyList/PendingBatch_1")
	check(pending_panel != null, "待生效页签列出批次 #1")
	var pending_texts: Array[String] = []
	for child in pending_panel.find_children("*", "Label", true, false):
		pending_texts.append((child as Label).text)
	for child in pending_panel.find_children("*", "Button", true, false):
		pending_texts.append((child as Button).text)
	var pending_blob := "\n".join(pending_texts)
	check(pending_blob.contains("保护贸易") and pending_blob.contains("公共服务") and pending_blob.contains("星历") and pending_blob.contains("撤回批次 #1"), "待生效批次列出三项差异、生效周期与撤回入口")
	check(_state.governance.region(WELL_A).tax_bps == 300 and _state.governance.region(WELL_B).tax_bps == 500, "提交后现行税率保持 3% 与 5%")
	check(_state.governance.region(WELL_A).service == 1 and not book.protects(WELL_A) and not book.protects(WELL_B), "提交后现行服务与保护贸易未变")
	check(_state.governance.region(WELL_A).pending_item(PolicyBook.PROTECT_TRADE).batch == 1, "提交生成逐项待生效记录")
	# 周期边界生效，界面随政策簿信号刷新。
	_state.advance_time(float(GameClock.PERIOD))
	await _frames(4)
	check(book.protects(WELL_A) and book.protects(WELL_B) and not book.protects(WELL_C), "下周期保护贸易仅对甲、乙两井生效")
	check(_state.governance.region(WELL_A).service == 2 and _state.governance.region(WELL_B).service == 1, "下周期服务仅甲井调至充足")
	check(_state.governance.region(WELL_A).tax_bps == 300 and _state.governance.region(WELL_B).tax_bps == 500, "下周期税率仍保持不变")
	check((panel.get_node("%TabPending") as Button).text == "待生效 0", "生效后待生效计数清零")
	(panel.get_node("%TabCurrent") as Button).pressed.emit()
	await _frames()
	check((panel.get_node("%PolicyList/Row_protect_trade") as Button).text.contains("开启"), "现行政策列表刷新为开启")
	(panel.get_node("%PolicyList/Row_protect_trade") as Button).pressed.emit()
	await _frames()
	var after_text := "\n".join((panel.get_node("%CurrentValues") as VBoxContainer).get_children().map(func(node: Node) -> String: return (node as Label).text))
	check(after_text.contains("政府政策批次 #1") and after_text.contains("开启"), "现行值来源与发布批次在生效后刷新")
	(panel.get_node("%TabHistory") as Button).pressed.emit()
	await _frames()
	var history_rows := panel.get_node("%PolicyList").get_children().filter(func(node: Node) -> bool: return String(node.name).begins_with("History_"))
	var history_blob := "\n".join(history_rows.map(func(node: Node) -> String: return (node as Button).text))
	check(history_rows.size() == 3 and history_blob.contains("已生效") and history_blob.contains("关闭 → 开启") and history_blob.contains("标准 → 充足"), "变更历史逐项显示差异与结果")
	check(_state.tablet.messages.entries.any(func(row: Dictionary) -> bool: return String(row.title).contains("批次 #1 已生效")), "生效后向签发者发送通知")
	# 信誉案件「事发时法规」入口：同一面板历史只读版本。
	var history_request := GovernanceMoney.policy_history_request(WELL_A, 0, PolicyBook.PROTECT_TRADE)
	_shell._navigate(history_request)
	await _frames(3)
	var dash := _shell.get_active_app_node() as RegionalDashboard
	check(dash != null and dash._policy_active and dash.get_node("%PolicyPanel").visible, "事发时法规请求进入区域页承载的统一政策面板")
	var history_panel = dash.get_node("%PolicyPanel")
	check(history_panel.is_history_mode() and history_panel.selected_policy() == PolicyBook.PROTECT_TRADE and history_panel.government_id() == GOV_IRON, "历史只读版本定位政府、井与政策")
	check((history_panel.get_node("%HistoryBanner") as Label).visible and (history_panel.get_node("%HistoryBanner") as Label).text.contains("历史版本") and (history_panel.get_node("%HistoryBanner") as Label).text.contains("星历"), "历史只读版本显著标识星历与不可覆盖")
	var history_current := "\n".join((history_panel.get_node("%CurrentValues") as VBoxContainer).get_children().map(func(node: Node) -> String: return (node as Label).text))
	check(history_current.contains("关闭") and history_current.contains("初始设定") and history_current.contains("责任政府"), "历史版本显示事发周期当时的法规、来源与发布人")
	check(not (history_panel.get_node("%Tabs") as Control).visible and not (history_panel.get_node("%ValueEditor") as Control).visible and not (history_panel.get_node("%AddDraft") as Control).visible, "历史只读版本无编辑与提交通道")
	_shell._back()
	await _frames(3)
	check(_shell.manager.active == &"organization", "历史只读入口从其它页面进入时，返回键回到来源页")
	check(not dash._policy_active and not dash.get_node("%PolicyPanel").visible and dash.get_node("%Scroll").visible, "离开历史版本后区域页收起政策面板并恢复来源状态")
	# 重新进入区域治理页：「调整政策」带入当前井，返回恢复来源页。
	_shell._navigate(GovernanceMoney.request(WELL_A))
	await _frames(3)
	dash = _shell.get_active_app_node() as RegionalDashboard
	check(dash != null and not dash._policy_active and dash.well_id == WELL_A and dash.get_node("%Policy").visible, "区域治理页可编辑辖区显示快捷政策与统一入口")
	var editor := dash.get_node("%Policy") as RegionalPolicyEditor
	editor.get_node("%OpenPanel").pressed.emit()
	await _frames()
	check(dash._policy_active and dash.get_node("%PolicyPanel").visible and dash.get_node("%PolicyPanel").government_id() == GOV_IRON and dash.get_node("%PolicyPanel").scope_wells() == [WELL_A], "区域治理页「调整政策」带入当前井打开统一面板")
	(dash.get_node("%PolicyPanel").get_node("%CloseButton") as Button).pressed.emit()
	await _frames(2)
	check(not dash._policy_active and dash.well_id == WELL_A and dash.pane == &"" and dash.get_node("%Scroll").visible, "面板返回后恢复原区域页与筛选条件")
	# 旧快捷编辑器只提交增量项，不覆盖保护贸易。
	editor = dash.get_node("%Policy") as RegionalPolicyEditor
	(editor.get_node("%Rate") as SpinBox).value = 4.0
	editor.get_node("%Apply").pressed.emit()
	await _frames(2)
	var region_a := _state.governance.region(WELL_A)
	check(int(region_a.pending.get("rate", 0)) == 400 and region_a.pending_item(PolicyBook.SERVICE).is_empty() and region_a.pending_item(PolicyBook.PROTECT_TRADE).is_empty(), "区域快捷编辑器只提交税率增量，不重写其他待生效项")
	check(region_a.tax_bps == 300 and region_a.pending_item(PolicyBook.TAX).batch == 2, "快捷编辑器排程为下周期独立批次")
	# 军事组织页接入点 + 政府「军事力量 → 查看保护贸易」带当前井与政策。
	_state.current_well_id = WELL_A
	_shell.select_app(&"organization")
	await _frames(2)
	page = _shell.get_active_app_node()
	page.open_subject("faction/iron_civil")
	await _frames()
	page._select("军事力量")
	await _frames()
	var hook_button := page.get_node("%Rows").find_child("MilitaryProtectTrade", true, false) as Button
	check(hook_button != null and hook_button.text.contains("查看保护贸易"), "政府军事力量页提供查看保护贸易接入点")
	hook_button.pressed.emit()
	await _frames(2)
	panel = page.get_node("%PolicyPanel")
	check(page.section == "政府政策" and panel.visible and panel.selected_policy() == PolicyBook.PROTECT_TRADE and panel.government_id() == GOV_IRON, "驻防入口带入当前政府与保护贸易政策")
	check(panel.scope_wells() == [WELL_A], "驻防入口带入当前井")
	(panel.get_node("%CloseButton") as Button).pressed.emit()
	await _frames(2)
	check(page.section == "军事力量" and not panel.visible, "从驻防入口返回恢复政府军事力量页")
	# 军事组织页面（如启明星域卫队）提供上级政府政策入口。
	page.open_subject("military/qiming_guard")
	page._select("概况")
	await _frames()
	check(page.get_node("%Rows").find_children("*", "Label", true, false).any(func(node: Node) -> bool: return (node as Label).text.contains("上级政府政策")), "军事组织页为直属政府留出政府政策接入点")
	# 新增测试枚举政策：只需登记定义与执行器，面板自动生成行与通用枚举控件，无需第二个政策页面。
	var def := PolicyDefinition.new()
	def.policy_id = &"test_enum_notice"
	def.category = "贸易与治安"
	def.title = "测试通航通告"
	def.description = "用于验证新增枚举政策复用统一草案与面板。"
	def.value_type = &"enum"
	def.options = [{"value": 0, "label": "关闭"}, {"value": 1, "label": "观察"}, {"value": 2, "label": "严管"}]
	def.default_value = 0
	def.rule_id = &"test_enum_notice_rule"
	def.order = 90
	check(book.register_definition(def) and book.register_executor(&"test_enum_notice_rule"), "登记测试枚举政策与执行器")
	page.open_policy_tab(GOV_QIMING, &"qiming_hub", &"")
	await _frames(2)
	panel = page.get_node("%PolicyPanel")
	check(page.section == "政府政策", "政策面板入口切换到政府政策页签")
	check(panel.government_id() == GOV_QIMING, "政策面板入口切换到目标政府")
	check(panel.current_policy_ids().has(&"test_enum_notice"), "新增枚举政策自动出现在同一面板列表：ids=%s cat=%s search=%s defs=%s" % [str(panel.current_policy_ids()), panel._category, panel._search, str(book.definitions().map(func(d: PolicyDefinition) -> String: return String(d.policy_id)))])
	if not panel.get_node("%PolicyList").has_node("Row_test_enum_notice"):
		panel.refresh()
		await _frames()
	(panel.get_node("%PolicyList/Row_test_enum_notice") as Button).pressed.emit()
	await _frames()
	var custom_control := panel.get_node("%ValueEditor/ValueControl") as OptionButton
	check(custom_control != null and custom_control.item_count == 3 and custom_control.get_item_text(2) == "严管", "新增枚举政策复用通用枚举控件")
	custom_control.select(2)
	custom_control.item_selected.emit(2)
	await _frames()
	(panel.get_node("%AddDraft") as Button).pressed.emit()
	await _frames()
	check(panel.draft_count(GOV_QIMING) == 1, "新增枚举政策沿用统一草案")
	(panel.get_node("%DiscardDraft") as Button).pressed.emit()
	await _frames()
	# 只读访客：可查公开规则、待生效与历史，不能发布，也看不到内部兵力与预算细目。
	_state.governance.governments[GOV_QIMING].leader = &"isa"
	panel.refresh()
	await _frames()
	check((panel.get_node("%ReadOnlyNote") as Label).visible and (panel.get_node("%ReadOnlyNote") as Label).text.contains("不显示内部兵力与预算细目"), "只读访客看到公开档案说明")
	check(not (panel.get_node("%ValueEditor") as Control).visible and not (panel.get_node("%AddDraft") as Control).visible and not (panel.get_node("%PreviewButton") as Control).visible, "只读访客没有编辑与提交通道")
	check((panel.get_node("%TabDraft") as Button).disabled, "只读访客不能打开草案页签")
	(panel.get_node("%PolicyList/Row_protect_trade") as Button).pressed.emit()
	await _frames()
	check((panel.get_node("%ImpactPreview") as Label).text == "" and not (panel.get_node("%ImpactPreview") as Label).visible, "只读访客不显示预算与兵力影响细节")
	var read_only_history := panel.get_node("%TabHistory") as Button
	check(not read_only_history.disabled, "只读访客仍可查阅变更历史")
	read_only_history.pressed.emit()
	await _frames()
	check(read_only_history.theme_type_variation == &"Active" and panel.get_node("%PolicyList").get_child_count() > 0, "只读访客可查看公开变更历史")
	(panel.get_node("%TabCurrent") as Button).pressed.emit()
	await _frames()
	check(panel.get_node("%PolicyList").get_children().any(func(node: Node) -> bool: return String(node.name) == "Row_protect_trade"), "只读访客仍可查阅现行政策列表")
	_check_world_unchanged_by_read_only()
	await _check_unlinked_defense_hint()
	_shell.queue_free()
	await _frames()
	done("gov_policy_ui")

## 缺少防务服务时的 UI 提示：同一面板在未注入防务的独立状态上必须提示未接入与按 0 艘估算，警告不阻断提交。
func _check_unlinked_defense_hint() -> void:
	var s := UniverseState.create_new()
	s.governance.governments[GOV_IRON].leader = &"player"
	s.defense = null
	if s.has_meta("defense"):
		s.remove_meta("defense")
	var ready := s.governance.policy_readiness(s, GOV_IRON, WELL_A)
	check(not bool(ready.get("linked", true)) and ready.get("source", "") == "unlinked", "缺少防务时就绪查询标记未接入")
	var panel := (load("res://scene/ui/component/tablet/app/governance/policy_panel.tscn") as PackedScene).instantiate()
	root.add_child(panel)
	await _frames()
	panel.bind(s, GOV_IRON)
	await _frames()
	var scope_option := panel.get_node("%ScopeOption") as OptionButton
	check(_select_option(scope_option, String(WELL_A)), "缺少防务夹具：切换甲井单井范围")
	await _frames()
	(panel.get_node("%PolicyList/Row_protect_trade") as Button).pressed.emit()
	await _frames()
	var control := panel.get_node("%ValueEditor/ValueControl") as OptionButton
	check(control != null and control.item_count == 2, "缺少防务夹具：保护贸易开关控件可用")
	if control == null:
		panel.queue_free()
		return
	control.select(1)
	control.item_selected.emit(1)
	await _frames()
	var impact_text := (panel.get_node("%ImpactPreview") as Label).text
	check(impact_text.contains("保护本方、友好与中立") and impact_text.contains("防务调度尚未接入") \
		and impact_text.contains("按 0 艘可用巡逻舰估算") and impact_text.contains("警告（可继续提交）"),
		"缺少防务时影响预览明确提示防务调度尚未接入与按 0 艘估算的缺兵警告")
	(panel.get_node("%AddDraft") as Button).pressed.emit()
	await _frames()
	(panel.get_node("%PreviewButton") as Button).pressed.emit()
	await _frames()
	var warnings := panel.get_node("%PolicyList").get_children().filter(func(node: Node) -> bool: return String(node.name).begins_with("Warning_"))
	check(warnings.size() == 1 and (warnings[0] as Label).text.contains("尚未接入防务调度") \
		and (warnings[0] as Label).text.contains("按 0 艘可用巡逻舰估算") \
		and (warnings[0] as Label).text.contains("可继续提交"), "缺少防务时提交预览给出未接入提示与可继续提交警告")
	var confirm := panel.get_node("%PreviewConfirm") as Button
	check(confirm.visible and not confirm.disabled, "缺少防务警告不阻断提交")
	var preview: Dictionary = panel._preview
	var preview_warnings: Array = preview.get("warnings", [])
	check(preview_warnings.size() == 1 and preview_warnings[0].code == "readiness_unlinked" \
		and preview_warnings[0].well == WELL_A, "缺少防务时预检返回 readiness_unlinked 警告")
	var rows: Array = preview.get("impact", [])
	check(rows.size() == 1 and not bool(rows[0].impact.readiness.get("linked", true)) \
		and String(rows[0].impact.force_note).contains("防务调度尚未接入") \
		and String(rows[0].impact.force_note).contains("按 0 艘可用巡逻舰估算"), "缺少防务时预检影响标注未联动与 0 艘估算")
	panel.queue_free()
	await _frames()

func _check_world_unchanged_by_read_only() -> void:
	var g := _state.governance
	var region := g.region(WELL_A)
	check(region.tax_bps == 300 and region.service == 2 and bool(region.protect_trade), "只读浏览不会修改现行政策")
	check(g.pending_policies(_state, GOV_QIMING).is_empty(), "只读浏览不产生待生效批次")
