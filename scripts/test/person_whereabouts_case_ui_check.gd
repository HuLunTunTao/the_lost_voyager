extends "res://scripts/test/person_whereabouts_test_kit.gd"

## 人物档案（通讯录与社交）信誉案件 → 统一政策面板历史只读版本 → 返回同一案情的两类 UI 回归。
const IRON := &"iron_civil"
const WELL := &"red_iron_belt"

var _shell: TabletShell
var _state: UniverseState
var _book: PolicyBook
var _snapshot: Dictionary = {}

func _frames(count := 2) -> void:
	for i in count:
		await process_frame

func _make_policy_case() -> bool:
	_state = UniverseState.create_new()
	_inject_services(_state)
	_state.people.xiaohu.known = true
	_state.governance.governments[IRON].leader = &"player"
	check(_prepare_native_world(_state), "原生世界模拟与人物映射夹具就绪")
	_book = _state.governance.policy_book(_state)
	# 案发时（星历 0）铁带保护贸易关闭；随后下周期开启，形成案发版与当前版不同。
	var attack := _state.defense.report_attack(_state, {"attacker": &"xiaohu", "target": &"express2",
		"victim_org": &"stlg", "well": WELL, "tick": 100, "event": 1, "kind": &"hit", "damage": 12})
	check(bool(attack.ok) and int(attack.case_id) == 1, "信誉案件 #1 由已知 NPC 小胡为责任人成立")
	_snapshot = _state.defense.attack_case(1).get("snapshot", {})
	check(StringName(String(_snapshot.get("government", &""))) == IRON and _snapshot.get("policy_on") == false \
		and int(_snapshot.get("policy_version", -1)) == 0 and int(_snapshot.get("government_region_version", -1)) == 1 \
		and StringName(String(_snapshot.get("well", &""))) == WELL, "案发快照记录星历 0 铁带政府、保护贸易关闭与版本 0")
	_cycles(_state, 1)
	var batch := _state.governance.submit_policy_batch(_state, IRON, &"player", [
		{"well": WELL, "policy_id": PolicyBook.PROTECT_TRADE, "value": true, "old": false}], {"command_id": "person-case-protect"})
	check(batch.ok and int(batch.cycle) == 2, "保护贸易批次排程到星历 2 生效")
	_cycles(_state, 1)
	check(_state.clock.cycle == 2 and _book.protects(WELL), "当前星历 2 铁带保护贸易已开启")
	var source := _book.effective_source(WELL, PolicyBook.PROTECT_TRADE)
	check(int(source.version) == 2 and int(source.batch) == int(batch.batch_id), "当前政策版本 2 与案发时版本 0 不同")
	check(not bool(_state.defense.attack_case(1).snapshot.policy_on), "案件仍保留案发时关闭快照")
	return true

func _dossier_sheet(dossier: PersonDossier) -> ReputationSheet:
	return dossier.find_child("Reputation", true, false) as ReputationSheet

func _run() -> void:
	if not _make_policy_case():
		done("person_whereabouts_case_ui")
		return
	await _contacts_case_round_trip()
	await _social_case_round_trip()
	_shell.queue_free()
	await _frames()
	done("person_whereabouts_case_ui")

func _contacts_case_round_trip() -> void:
	_shell = load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	_shell.setup(_state, {"station_id": _state.docked_station_id})
	root.add_child(_shell)
	await _frames(2)
	_shell.select_app(&"contacts")
	await _frames(2)
	var contacts := _shell.get_active_app_node()
	check(contacts != null and contacts.find_child("Contact_xiaohu", true, false) != null, "通讯录列出已知 NPC 小胡")
	var contact_row := contacts.find_child("Contact_xiaohu", true, false) as Control
	var dossier_button: Button = null
	for candidate in contact_row.find_children("*", "Button", true, false):
		if (candidate as Button).text == "查看档案":
			dossier_button = candidate as Button
			break
	check(dossier_button != null, "通讯录提供小胡档案入口")
	if dossier_button == null:
		return
	dossier_button.pressed.emit()
	await _frames(2)
	var dossier := contacts._dossier as PersonDossier
	check(dossier.visible and dossier.person_id == "xiaohu", "通讯录打开小胡人物档案")
	check(dossier.find_child("WhereaboutsCard", true, false) != null, "人物档案保留实时位置与活动卡片")
	var sheet := _dossier_sheet(dossier)
	check(sheet != null, "人物档案嵌入信誉与案件面板")
	if sheet == null:
		return
	var case_link := sheet.find_child("CaseLink_1", true, false) as Button
	check(case_link != null and case_link.is_visible_in_tree(), "人物档案信誉面板默认列出相关案件 #1 入口")
	if case_link == null:
		return
	case_link.pressed.emit()
	await _frames()
	check(dossier.open_case_id == 1 and contacts.open_case_id == 1 and sheet.open_case_id() == 1, "人物档案内展开信誉案件 #1 并同步通讯录状态")
	check((sheet.get_node("%CaseBox") as Control).visible and (sheet.get_node("%CaseTitle") as Label).text.contains("信誉案件 #1"), "案情标题显示 #1")
	var policy_note := (sheet.get_node("%CasePolicyNote") as Label).text
	check(policy_note.contains("事发时法规") and policy_note.contains("关闭") and policy_note.contains("政策版本 0") \
		and policy_note.contains("当前法规") and policy_note.contains("开启") and policy_note.contains("政策版本 2") \
		and policy_note.contains("与案发时不同"), "人物档案案情对照案发关闭/版本 0 与当前开启/版本 2")
	var policy_button := sheet.get_node("%CasePolicy") as Button
	check(not policy_button.disabled and policy_button.text.contains("事发时法规"), "有适用政府案件提供事发时法规入口")
	check(ReputationSheet.incident_cycle(sheet.case_view()) == 0, "案件事发 tick 100 换算为星历 0")
	policy_button.pressed.emit()
	await _frames(3)
	check(_shell.manager.active == &"governance", "人物档案事发时法规正常导航到治理应用")
	var dash := _shell.get_active_app_node() as RegionalDashboard
	check(dash != null and dash._policy_active and dash.get_node("%PolicyPanel").visible, "同一 PolicyPanel 打开历史只读版本")
	if dash == null:
		return
	var history_panel = dash.get_node("%PolicyPanel")
	check(history_panel.is_history_mode() and history_panel.selected_policy() == PolicyBook.PROTECT_TRADE \
		and history_panel.government_id() == IRON and history_panel.scope_wells() == [WELL], "历史只读版本定位铁带政府、井与保护贸易")
	var history_text := "\n".join((history_panel.get_node("%CurrentValues") as VBoxContainer).get_children().map(
		func(node: Node) -> String: return (node as Label).text))
	check(history_text.contains("关闭") and history_text.contains("初始设定") and history_text.contains("责任政府") \
		and not history_text.contains("开启") and not history_text.contains("政府政策批次 #1"), "历史面板显示案发时关闭/初始来源而非当前开启批次")
	check((history_panel.get_node("%HistoryBanner") as Label).text.contains("历史版本") \
		and (history_panel.get_node("%HistoryBanner") as Label).text.contains("星历"), "历史横幅标识案发星历与只读")
	# 平板返回键：回到通讯录人物档案并恢复同一案情。
	_shell._back()
	await _frames(4)
	check(_shell.manager.active == &"contacts", "平板返回键回到通讯录")
	contacts = _shell.get_active_app_node()
	check(contacts != null and contacts.profile_id == "xiaohu" and contacts.open_case_id == 1, "通讯录快照恢复人物小胡与案件编号 #1")
	dossier = contacts._dossier as PersonDossier
	check(dossier.visible and dossier.person_id == "xiaohu" and dossier.open_case_id == 1, "返回后重新展开小胡人物档案与案件状态")
	sheet = _dossier_sheet(dossier)
	check(sheet != null and sheet.open_case_id() == 1 and (sheet.get_node("%CaseBox") as Control).visible \
		and (sheet.get_node("%CaseTitle") as Label).text.contains("信誉案件 #1"), "通讯录人物档案返回后恢复同一案情")
	if sheet == null:
		return
	check(not (sheet.get_node("%CasePolicy") as Button).disabled and sheet.case_view().get("snapshot", {}) == _snapshot, "返回后案情快照与入口保持一致")
	# 面板〈返回〉按钮：同样回到通讯录同一案情。
	(sheet.get_node("%CasePolicy") as Button).pressed.emit()
	await _frames(3)
	dash = _shell.get_active_app_node() as RegionalDashboard
	check(dash != null and dash.get_node("%PolicyPanel").is_history_mode(), "再次进入历史只读版本")
	(dash.get_node("%PolicyPanel").get_node("%CloseButton") as Button).pressed.emit()
	await _frames(4)
	check(_shell.manager.active == &"contacts", "面板返回按钮回到通讯录")
	contacts = _shell.get_active_app_node()
	dossier = contacts._dossier as PersonDossier
	sheet = _dossier_sheet(dossier)
	check(contacts.open_case_id == 1 and dossier.person_id == "xiaohu" and sheet != null \
		and sheet.open_case_id() == 1 and (sheet.get_node("%CaseBox") as Control).visible, "面板返回后通讯录人物档案恢复同一案情")
	# 切换到另一人物档案不沿用旧案件编号，再切回不串案件。
	contacts._open_profile("administration_qiming_civil")
	await _frames(2)
	check(contacts.open_case_id == -1 and contacts._dossier.open_case_id == -1 \
		and _dossier_sheet(contacts._dossier).open_case_id() == -1, "打开另一人物档案清除旧案件展开状态")

func _social_case_round_trip() -> void:
	_shell._navigate(TabletOpenRequest.new(&"social", &"link", "xiaohu"))
	await _frames(3)
	check(_shell.manager.active == &"social", "社交应用打开小胡人物档案")
	var social := _shell.get_active_app_node() as SocialPanel
	check(social != null and social._person_id == "xiaohu" and social._dossier.visible, "社交人物档案绑定小胡")
	if social == null:
		return
	var sheet := _dossier_sheet(social._dossier)
	check(sheet != null and social._dossier.find_child("WhereaboutsCard", true, false) != null, "社交人物档案同时含实时位置卡片与信誉面板")
	if sheet == null:
		return
	var case_link := sheet.find_child("CaseLink_1", true, false) as Button
	check(case_link != null, "社交人物档案列出信誉案件 #1 入口")
	if case_link == null:
		return
	case_link.pressed.emit()
	await _frames()
	check(sheet.open_case_id() == 1 and social.open_case_id == 1 and (sheet.get_node("%CaseBox") as Control).visible, "社交人物档案展开同一信誉案件 #1")
	(sheet.get_node("%CasePolicy") as Button).pressed.emit()
	await _frames(3)
	check(_shell.manager.active == &"governance", "社交人物档案事发时法规进入治理应用")
	var dash := _shell.get_active_app_node() as RegionalDashboard
	check(dash != null and dash.get_node("%PolicyPanel").is_history_mode() \
		and dash.get_node("%PolicyPanel").government_id() == IRON and dash.get_node("%PolicyPanel").scope_wells() == [WELL], "社交入口历史只读版本定位同一政府与井")
	if dash == null:
		return
	var history_text := "\n".join((dash.get_node("%PolicyPanel").get_node("%CurrentValues") as VBoxContainer).get_children().map(
		func(node: Node) -> String: return (node as Label).text))
	check(history_text.contains("关闭") and history_text.contains("初始设定") and not history_text.contains("开启"), "社交入口历史版本显示案发时关闭/初始来源")
	# 平板返回：回到社交人物档案并恢复同一案情。
	_shell._back()
	await _frames(4)
	check(_shell.manager.active == &"social", "平板返回键回到社交应用")
	social = _shell.get_active_app_node() as SocialPanel
	check(social != null and social._person_id == "xiaohu" and social.open_case_id == 1 and social._dossier.visible, "社交快照恢复小胡档案与案件编号 #1")
	if social == null:
		return
	sheet = _dossier_sheet(social._dossier)
	check(sheet != null and sheet.open_case_id() == 1 and (sheet.get_node("%CaseBox") as Control).visible \
		and (sheet.get_node("%CaseTitle") as Label).text.contains("信誉案件 #1") \
		and sheet.case_view().get("snapshot", {}) == _snapshot, "社交人物档案返回后恢复同一案情与快照")
	check(not (sheet.get_node("%CasePolicy") as Button).disabled, "返回后的社交案情仍可再次查看历史法规")
