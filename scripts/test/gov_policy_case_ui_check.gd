extends "res://scripts/test/counted_check_tree.gd"

## 信誉案件 → 统一政府政策面板历史只读版本：正常平板入口、案发时与当前版本不同、无适用政策、返回案情。
const PolicyBook := preload("res://scripts/rpg/rpg_policy_book.gd")
const Defense := preload("res://scripts/rpg/rpg_defense.gd")
const GOV_QIMING := &"qiming_civil"
const WELL := &"qiming_hub"
const COMPANY := &"stlg"

var _shell: TabletShell
var _state: UniverseState
var _book: PolicyBook
var _defense: Defense

func _frames(count := 2) -> void:
	for i in count:
		await process_frame

func _cycles(s: UniverseState, count: int) -> void:
	s.advance_time(float(count * GameClock.PERIOD))

func _inject_defense(s: UniverseState, defense: Defense) -> void:
	for row in s.get_property_list():
		if String(row.get("name", "")) == "defense" and int(row.get("usage", 0)) & PROPERTY_USAGE_SCRIPT_VARIABLE:
			# UniverseState 由原生 worker 注入 defense 字段时写入权威字段；否则回退 meta 注入。
			s.set("defense", defense)
			break
	s.set_meta("defense", defense)

func _sheet(page: Node) -> ReputationSheet:
	return page.get_node("%Rows").find_child("Reputation", true, false) as ReputationSheet

func _run() -> void:
	_state = UniverseState.create_new()
	_state.governance.governments[GOV_QIMING].leader = &"player"
	_book = _state.governance.policy_book(_state)
	_defense = Defense.new()
	_defense.setup(_state)
	_inject_defense(_state, _defense)
	# 案发时（星历 0）保护贸易关闭：案件 #1 记录事发政府、关闭状态与版本 0。
	_defense.advance(_state, 100)
	var first := _defense.report_attack(_state, {"attacker": &"player", "ship": &"player_fighter", "target": &"express1",
		"victim_org": COMPANY, "well": WELL, "tick": 100, "event": 1, "kind": &"hit", "damage": 24, "weapon": &"projectile"})
	check(bool(first.ok) and bool(first.opened) and int(first.case_id) == 1, "夹具：案发时成立袭商案件 #1")
	var snapshot1: Dictionary = _defense.attack_case(1).get("snapshot", {})
	check(snapshot1.well == WELL and snapshot1.government == GOV_QIMING and snapshot1.policy_on == false and int(snapshot1.policy_version) == 0 and int(snapshot1.government_region_version) == 1, "防务案件快照字段：井、责任政府、开关、政策版本与辖区版本")
	# 案发后下周期开启保护贸易：当前版与案发版不同。
	_cycles(_state, 1)
	var batch := _state.governance.submit_policy_batch(_state, GOV_QIMING, &"player", [
		{"well": WELL, "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false}], {"command_id": "case-ui-protect"})
	check(batch.ok and int(batch.cycle) == 2, "夹具：保护贸易批次排程至星历 2")
	_cycles(_state, 1)
	check(_state.clock.cycle == 2 and _book.protects(WELL), "当前现行保护贸易已开启")
	var current_source := _book.effective_source(WELL, PolicyBook.PROTECT_TRADE)
	check(int(current_source.version) == 2 and int(current_source.batch) == int(batch.batch_id), "当前政策版本与批次已变化")
	check(not bool(_defense.attack_case(1).snapshot.policy_on) and int(_defense.attack_case(1).snapshot.policy_version) == 0, "已成立案件保留案发时快照，不被新政策改写")
	# 无适用政策：企业治权井（碎星边缘）案发时没有有效政府。
	_defense.advance(_state, 150)
	var second := _defense.report_attack(_state, {"attacker": &"player", "target": &"express2", "victim_org": COMPANY,
		"well": &"shattered_rim", "tick": 150, "event": 2, "kind": &"hit", "damage": 12})
	check(bool(second.ok) and bool(second.opened) and int(second.case_id) == 2, "夹具：企业治权井成立案件 #2 且无政府观察者")
	var snapshot2: Dictionary = _defense.attack_case(2).get("snapshot", {})
	check(StringName(String(snapshot2.government)) == &"" and snapshot2.policy_on == false and int(snapshot2.policy_version) == 0, "无适用政府政策案件快照政府为空")
	# 正常平板入口：组织页 → 受害企业 stlg → 信誉记录 → 查看信誉案件。
	_shell = load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	_shell.setup(_state, {"station_id": _state.docked_station_id})
	root.add_child(_shell)
	await _frames(2)
	_shell.select_app(&"organization")
	await _frames(2)
	var page = _shell.get_active_app_node()
	check(page != null and page.has_method("open_subject"), "组织页已加载")
	page.open_subject("company/" + String(COMPANY))
	await _frames(2)
	check(_shell.manager.active == &"organization" and page.subject == "company/" + String(COMPANY) and page.section == "概况", "进入受害企业组织概况")
	var sheet := _sheet(page)
	check(sheet != null, "组织页嵌入履约信誉与案件记录面板")
	if sheet == null:
		done("gov_policy_case_ui")
		return
	var case_links := sheet.get_node("%CaseLinks") as HFlowContainer
	check(case_links.visible and case_links.get_child_count() == 2 and sheet.find_child("CaseLink_1", true, false) != null \
		and sheet.find_child("CaseLink_2", true, false) != null, "信誉面板默认方向即可看到相关信誉案件入口")
	var hand := sheet.get_node("%Hand") as OptionButton
	hand.select(1)
	hand.item_selected.emit(1)
	await _frames()
	var view1 := sheet.find_child("ViewCase_1", true, false) as Button
	var view2 := sheet.find_child("ViewCase_2", true, false) as Button
	check(view1 != null and view2 != null and view1.text.contains("查看案件"), "信誉事件按攻击案件编号提供「查看案件」入口")
	if view1 == null or view2 == null:
		done("gov_policy_case_ui")
		return
	# 通过默认可见的案件入口打开案件 #1，核对案情与事发时法规/当前法规对照。
	(sheet.find_child("CaseLink_1", true, false) as Button).pressed.emit()
	await _frames()
	check(sheet.open_case_id() == 1 and page.open_case_id == 1 and (sheet.get_node("%CaseBox") as Control).visible, "点击查看案件在信誉面板内展开案情")
	check((sheet.get_node("%CaseTitle") as Label).text.contains("信誉案件 #1") and (sheet.get_node("%CaseTitle") as Label).text.contains("首次有效命中"), "案情标题显示案件号与阶段")
	var summary := (sheet.get_node("%CaseSummary") as Label).text
	check(summary.contains("责任人") and summary.contains("受害船") and summary.contains("事发井") and summary.contains("tick 100") and summary.contains("政府裁决"), "案情列出责任人、受害船、事发井与政府裁决")
	var view: Dictionary = sheet.case_view()
	var aligned: Dictionary = view.get("snapshot", {})
	check(StringName(String(aligned.get("government", &""))) == GOV_QIMING and aligned.get("policy_on") == false \
		and int(aligned.get("policy_version", -1)) == 0 and int(aligned.get("government_region_version", -1)) == 1 \
		and StringName(String(aligned.get("well", &""))) == WELL and int(view.get("opened_tick", -1)) == 100,
		"案件视图直接对齐防务快照字段（政府/开关/版本/井/事发 tick）")
	var policy_note := (sheet.get_node("%CasePolicyNote") as Label).text
	check(policy_note.contains("事发时法规") and policy_note.contains("关闭") and policy_note.contains("政策版本 0") and policy_note.contains("辖区版本 1"), "案情显示案发时保护贸易关闭与政策版本 0")
	check(policy_note.contains("当前法规") and policy_note.contains("开启") and policy_note.contains("政策版本 2") and policy_note.contains("与案发时不同"), "案情显示当前保护贸易开启与政策版本 2，并标明与案发时不同")
	var policy_button := sheet.get_node("%CasePolicy") as Button
	check(not policy_button.disabled and policy_button.text.contains("事发时法规"), "有有效政府与快照的案件提供「事发时法规」入口")
	# 点击「事发时法规」：进入统一政府政策面板历史只读版本。
	policy_button.pressed.emit()
	await _frames(3)
	var request := sheet.last_history_request()
	check(request != null and request.app == &"governance" and request.page == &"policy_history" \
		and request.well_id == WELL and request.term_id == 0 and request.filter_id == PolicyBook.PROTECT_TRADE \
		and StringName(request.subject) == GOV_QIMING, "复用 GovernanceMoney.policy_history_request 填井、案发星历、政策与事发政府")
	check(_shell.manager.active == &"governance", "事件入口正常导航到治理应用承载的统一面板")
	var dash := _shell.get_active_app_node() as RegionalDashboard
	check(dash != null and dash._policy_active and dash.get_node("%PolicyPanel").visible, "历史只读版本由同一 PolicyPanel 打开")
	if dash == null:
		done("gov_policy_case_ui")
		return
	var history_panel = dash.get_node("%PolicyPanel")
	check(history_panel.is_history_mode() and history_panel.selected_policy() == PolicyBook.PROTECT_TRADE \
		and history_panel.government_id() == GOV_QIMING and history_panel.scope_wells() == [WELL], "历史只读版本定位事发政府、井与保护贸易")
	var banner := history_panel.get_node("%HistoryBanner") as Label
	check(banner.visible and banner.text.contains("历史版本") and banner.text.contains("星历"), "历史版本标识案发星历且不可覆盖")
	var history_values := "\n".join((history_panel.get_node("%CurrentValues") as VBoxContainer).get_children().map(
		func(node: Node) -> String: return (node as Label).text))
	check(history_values.contains("关闭") and history_values.contains("初始设定") and history_values.contains("责任政府"), "历史只读版本显示案发时关闭状态与初始来源，而非当前开启")
	check(not history_values.contains("开启") and not history_values.contains("政府政策批次 #1"), "案发时版本与当前版不同：历史面板不混入当前批次")
	var meta_text := (history_panel.get_node("%DetailMeta") as Label).text
	check(meta_text.contains("历史版本") and meta_text.contains("启明星域政府"), "历史详情元信息写明责任政府")
	check(not (history_panel.get_node("%Tabs") as Control).visible and not (history_panel.get_node("%ValueEditor") as Control).visible \
		and not (history_panel.get_node("%AddDraft") as Control).visible and not (history_panel.get_node("%PreviewButton") as Control).visible,
		"历史只读版本没有政策草案、编辑或提交通道")
	# 返回案情：平板返回键回到来源企业组织页，并恢复打开的案件 #1。
	_shell._back()
	await _frames(4)
	check(_shell.manager.active == &"organization", "返回键回到来源组织页")
	page = _shell.get_active_app_node()
	check(page.subject == "company/" + String(COMPANY) and page.section == "概况" and page.open_case_id == 1, "返回后恢复来源组织、页签与当前案件编号")
	sheet = _sheet(page)
	check(sheet != null and sheet.open_case_id() == 1 and (sheet.get_node("%CaseBox") as Control).visible, "返回后信誉面板重新展开同一案件")
	if sheet == null:
		done("gov_policy_case_ui")
		return
	check((sheet.get_node("%CaseTitle") as Label).text.contains("信誉案件 #1") and not (sheet.get_node("%CasePolicy") as Button).disabled, "返回后的案情标题与「事发时法规」入口保持可用")
	check(sheet.case_view().get("snapshot", {}) == aligned, "返回后案情快照与离开前一致")
	# 面板内「〈 返回」按钮走同一历史返回，回到案情。
	(sheet.get_node("%CasePolicy") as Button).pressed.emit()
	await _frames(3)
	dash = _shell.get_active_app_node() as RegionalDashboard
	check(dash != null and dash.get_node("%PolicyPanel").visible and dash.get_node("%PolicyPanel").is_history_mode(), "再次进入历史只读版本")
	(dash.get_node("%PolicyPanel").get_node("%CloseButton") as Button).pressed.emit()
	await _frames(4)
	check(_shell.manager.active == &"organization", "面板〈返回〉按钮回到来源组织页")
	page = _shell.get_active_app_node()
	sheet = _sheet(page)
	check(page.open_case_id == 1 and sheet != null and sheet.open_case_id() == 1 and (sheet.get_node("%CaseBox") as Control).visible, "面板返回后同样恢复案情")
	if sheet == null:
		done("gov_policy_case_ui")
		return
	# 无适用政策案件 #2：案情可查看，但「事发时法规」禁用并说明原因，不产生导航。
	var case2_button := sheet.find_child("CaseLink_2", true, false) as Button
	check(case2_button != null, "无政府案件仍在信誉案件入口中可定位")
	if case2_button == null:
		done("gov_policy_case_ui")
		return
	case2_button.pressed.emit()
	await _frames()
	check(sheet.open_case_id() == 2 and page.open_case_id == 2 and (sheet.get_node("%CaseBox") as Control).visible, "打开无适用政府政策案件 #2")
	var case2_title := (sheet.get_node("%CaseTitle") as Label).text
	check(case2_title.contains("信誉案件 #2"), "案件标题切换到 #2")
	var case2_button_policy := sheet.get_node("%CasePolicy") as Button
	check(case2_button_policy.disabled and case2_button_policy.text.contains("无适用政策"), "无有效政府案件禁用「事发时法规」并标注无适用政策")
	var case2_note := (sheet.get_node("%CasePolicyNote") as Label).text
	check(case2_note.contains("无有效政府") and case2_note.contains("保护贸易 关闭"), "无适用政策案件说明事发时无有效政府与关闭状态")
	check(sheet.case_view().get("snapshot", {}).get("government", &"") == &"" and sheet._incident_well == &"shattered_rim", "无适用政策案件保留事发井但不伪造责任政府")
	var before_request := sheet.last_history_request()
	var active_before := _shell.manager.active
	case2_button_policy.pressed.emit()
	await _frames(2)
	check(sheet.last_history_request() == before_request and _shell.manager.active == active_before, "无适用政策时不会打开历史法规或切换应用")
	(sheet.get_node("%CaseClose") as Button).pressed.emit()
	await _frames()
	check(sheet.open_case_id() == -1 and page.open_case_id == -1 and not (sheet.get_node("%CaseBox") as Control).visible, "关闭案件收起案情并清除组织页案件编号")
	_shell.queue_free()
	await _frames()
	done("gov_policy_case_ui")
