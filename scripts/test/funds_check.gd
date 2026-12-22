extends "res://scripts/test/governance_test_kit.gd"

const SHELL_PATH := "res://scene/ui/component/tablet/tablet_shell.tscn"


func _run() -> void:
	_data()
	await _ui()
	done("funds")


func _data() -> void:
	_ledger_and_journal()
	_company_attribution()
	_government_attribution()


func _ledger_and_journal() -> void:
	var s := UniverseState.create_new()
	var player_name := str(s.people.player.title)
	var before_income := s.ledger.journal.income_total("player")
	check(s.ledger.journal.income_sources("player").any(
		func(row: Dictionary) -> bool:
			return row.reason == "新局初始资金" and int(row.amount) == UniverseState.INITIAL_CREDITS and int(row.in_count) == 1),
		"初始资金计入收入来源")
	check(s.ledger.external("player", 350, "商业收入", "sale-1", s.actor_context("player", "个人决定")), "第一笔收入")
	check(s.ledger.external("player", 150, "商业收入", "sale-2", s.actor_context("player", "个人决定")), "第二笔收入")
	check(s.ledger.transfer("player", "xiaohu", 120, "采购支出", "po-1", s.actor_context("player", "个人决定")), "个人转账")
	var sources := s.ledger.journal.income_sources("player")
	var trade_source: Dictionary = {}
	for row in sources:
		if row.reason == "商业收入":
			trade_source = row
			break
	check(not trade_source.is_empty() and int(trade_source.amount) == 500 and int(trade_source.in_count) == 2,
		"收入按原因聚合且记录笔数")
	check(s.ledger.journal.income_total("player") == before_income + 500, "累计收入")
	check(s.ledger.journal.outflow_total("player") >= 120, "累计支出")
	var personal := s.ledger.journal.history("player")
	var latest: Dictionary = personal[0]
	check(latest.reason == "采购支出" and int(latest.delta) == -120 and int(latest.balance) == s.ledger.cash("player"),
		"个人流水余额与方向")
	check(latest.actor == "player" and latest.actor_name == player_name and latest.actor_title == "舰长"
		and latest.decision == "个人决定", "个人交易记录署名与职务快照")
	var system_row: Dictionary = {}
	for entry in personal:
		if entry.reason == "新局初始资金":
			system_row = entry
			break
	check(not system_row.is_empty() and system_row.actor.is_empty() and system_row.actor_name == "系统"
		and system_row.decision == "系统自动结算", "系统自动结算记录")
	var snapshot_title := str(latest.actor_title)
	s.people.player.job = "调职"
	check(str(s.ledger.journal.history("player")[0].actor_title) == snapshot_title, "调岗不改写历史职务")

	var s2 := UniverseState.create_new()
	for i in 300:
		s2.ledger.external("player", 1, "边界夹具")
	check(s2.ledger.history["player"].size() == 100 and s2.ledger.journal.history("player").size() == FundsJournal.ACCOUNT_LIMIT,
		"账本与流水分别有界")
	check(s2.ledger.journal.income_total("player") == UniverseState.INITIAL_CREDITS + 300, "流水截断不影响终身汇总")


func _company_attribution() -> void:
	var s := UniverseState.create_new()
	fixture(s)
	s.credits = 30000
	var e := s.enterprise
	var result := e.register(s, "player", "署名航运", 4000, e.quote(s))
	check(result.ok, "创建署名公司")
	var co_id := StringName(result.id)
	var capital_row: Dictionary = {}
	for row in s.ledger.journal.history(str(co_id)):
		if row.reason == "股本":
			capital_row = row
			break
	check(not capital_row.is_empty() and capital_row.actor == "player" and capital_row.actor_title == "创始人"
		and capital_row.decision == "创始人决定", "企业股本署名创始人")
	check(s.ledger.journal.actor_history("player").any(
		func(row: Dictionary) -> bool:
			return row.reason == "登记费" and row.actor_title == "创始人" and row.decision == "创始人决定"),
		"登记费计入人物经手交易")

	check(e.buy_ship(s, "player", str(co_id), "qiming_hub", e.quote(s)).ok, "购入第一艘船")
	var first_ship: Dictionary = s.ledger.journal.history(str(co_id))[0]
	check(first_ship.reason == "标准商船" and first_ship.actor == "player" and first_ship.actor_title == "经理"
		and first_ship.decision == "经理决定", "购船署名经理决定")
	var saved_name := str(first_ship.actor_name)

	check(pass_manager(s, co_id, &"ajiu").ok, "改聘经理")
	var old_ship: Dictionary = {}
	for row in s.ledger.journal.history(str(co_id)):
		if int(row.seq) == int(first_ship.seq):
			old_ship = row
			break
	check(not old_ship.is_empty() and old_ship.actor == "player" and old_ship.actor_name == saved_name
		and old_ship.actor_title == "经理" and old_ship.decision == "经理决定", "经理换届保留时任署名快照")
	check(e.buy_ship(s, "ajiu", str(co_id), "qiming_hub", e.quote(s)).ok, "继任经理购船")
	var new_ship: Dictionary = s.ledger.journal.history(str(co_id))[0]
	check(new_ship.reason == "标准商船" and new_ship.actor == "ajiu" and new_ship.actor_title == "经理"
		and new_ship.decision == "经理决定", "新交易署名继任经理")

	check(e.top_up(s, "player", str(co_id), 200, e.quote(s)).ok, "同比补资")
	var top_up_row: Dictionary = s.ledger.journal.history(str(co_id))[0]
	check(top_up_row.reason == "同比补资" and top_up_row.actor == "player" and top_up_row.actor_title == "股东"
		and top_up_row.decision == "股东决定", "补资署名股东决定")

	var orgs := FundsService.governed_organizations(s)
	var company_org: Dictionary = {}
	for org in orgs:
		if org.id == co_id:
			company_org = org
			break
	check(not company_org.is_empty() and company_org.kind == "company" and company_org.role == "控股",
		"玩家控股企业列入管辖组织")
	check(int(company_org.balance) == s.ledger.cash(str(co_id)), "组织余额来自账本")
	check(FundsService.organization_accounts(s, company_org).any(
		func(row: Dictionary) -> bool:
			return row.id == str(co_id) and int(row.balance) == s.ledger.cash(str(co_id))),
		"组织账户构成")
	var history := FundsService.organization_history(s, company_org)
	var seen := {}
	for row in history:
		check(not seen.has(int(row.seq)), "组织流水按序号去重")
		seen[int(row.seq)] = true
	check(history.size() == s.ledger.journal.history(str(co_id)).size(), "组织流水合并完整")
	check(history.any(
		func(row: Dictionary) -> bool:
			return row.reason == "标准商船" and row.actor == "ajiu" and row.decision == "经理决定" and row.actor_title == "经理"),
		"组织流水携带决策人")


func _government_attribution() -> void:
	var s := UniverseState.create_new()
	fixture(s)
	var gov: GovernmentState = s.governance.governments[&"qiming_civil"]
	gov.leader = &"player"
	s.people.player.employer = ""
	var capital: RegionalState = s.governance.region(gov.capital)
	var treasury := String(capital.treasury)
	check(s.ledger.external(treasury, 800, "测试拨款", "grant", s.actor_context("", "系统自动结算")), "财政拨款")
	var before := s.ledger.cash(treasury)
	var result := s.governance.project_influence(s, &"qiming_civil", &"twin_tide", 2)
	check(bool(result.get("ok", false)) and s.ledger.cash(treasury) == before - 10, "政府影响力支出")
	var row: Dictionary = {}
	for entry in s.ledger.journal.history(treasury):
		if entry.reason == "区域影响力投资":
			row = entry
			break
	check(not row.is_empty() and row.actor == "player" and row.actor_title == "政府首脑"
		and row.decision == "政府首脑决定", "政府交易署名政府首脑")
	var orgs := FundsService.governed_organizations(s)
	var gov_org: Dictionary = {}
	for org in orgs:
		if org.id == &"qiming_civil":
			gov_org = org
			break
	check(not gov_org.is_empty() and gov_org.kind == "government" and gov_org.role == "政府首脑",
		"玩家领导政府列入管辖组织")
	var expected_balance := 0
	for account in gov_org.accounts:
		expected_balance += s.ledger.cash(str(account))
	check(gov_org.accounts.has(treasury) and int(gov_org.balance) == expected_balance,
		"政府组织余额汇总全部辖区金库")
	check(FundsService.organization_history(s, gov_org).any(
		func(entry: Dictionary) -> bool:
			return entry.reason == "区域影响力投资" and entry.decision == "政府首脑决定"),
		"政府组织流水署名")


func _ui() -> void:
	var s := UniverseState.create_new()
	fixture(s)
	s.credits = 30000
	var e := s.enterprise
	var co := e.register(s, "player", "版面航运", 4000, e.quote(s))
	check(co.ok, "界面夹具公司")
	var co_id := StringName(co.id)
	check(e.buy_ship(s, "player", str(co_id), "qiming_hub", e.quote(s)).ok, "界面夹具商船")
	var gov: GovernmentState = s.governance.governments[&"qiming_civil"]
	gov.leader = &"player"
	var capital: RegionalState = s.governance.region(gov.capital)
	var treasury := String(capital.treasury)
	s.ledger.external(treasury, 800, "测试拨款")
	s.governance.project_influence(s, &"qiming_civil", &"twin_tide", 1)
	s.people.xiaohu.known = true

	var shell = load(SHELL_PATH).instantiate()
	shell.setup(s)
	root.add_child(shell)
	await process_frame
	check(shell.manager.definitions.has(&"funds") and s.tablet.desktop.has(&"funds"), "资金与交易安装到桌面")
	shell.select_app(&"funds")
	await process_frame
	var funds = shell.get_active_app_node()
	check(funds != null and funds.tab == 0, "打开资金与交易个人页")
	var personal_text := _label_texts(funds)
	check(personal_text.contains(TabletReceipt.credits(s.credits)), "个人页显示当前资金")
	check(personal_text.contains("收入来源与构成") and personal_text.contains("个人交易记录"), "个人页结构")
	var pie := funds.find_child("IncomePie", true, false) as InfluencePie
	check(pie != null and pie.funds_mode and not pie.entries.is_empty(), "收入构成图绑定数据")
	pie._select(0)
	var selected_income := str(pie.entries[0].get("id", ""))
	funds.refresh()
	var refreshed_pie := funds.find_child("IncomePie", true, false) as InfluencePie
	check(
		refreshed_pie != null and refreshed_pie.selected == 0
		and refreshed_pie._selected_id == StringName(selected_income),
		"收入构成选中项刷新后保留"
	)
	check(personal_text.contains("商业收入") or personal_text.contains("新局初始资金"), "收入来源列表")
	check(personal_text.contains("经营") or personal_text.contains("股息") or personal_text.contains("登记"),
		"个人流水行")

	funds._set_tab(1)
	await process_frame
	check(funds.tab == 1 and funds._orgs.size() >= 2, "组织账目页列出管辖组织")
	var org_index := -1
	for i in funds._orgs.size():
		if funds._orgs[i].id == co_id:
			org_index = i
			break
	check(org_index >= 0, "界面夹具公司出现在组织列表")
	funds._select_org(org_index)
	await process_frame
	check(funds.org_id == str(co_id), "切换组织")
	var org_text := _label_texts(funds)
	check(org_text.contains("版面航运") and org_text.contains("组织资金合计") and org_text.contains("账户构成"),
		"组织页显示余额与账户")
	check(org_text.contains("标准商船") and org_text.contains("经理决定") and org_text.contains("经理"),
		"组织流水显示决定与署名职务")
	var picker := funds.find_child("OrgPicker", true, false) as OptionButton
	check(picker != null and picker.item_count == funds._orgs.size(), "组织选择器完整")
	var jump := _find_button(funds, "社交档案")
	check(jump != null, "组织交易可跳转社交档案")
	if jump != null:
		jump.pressed.emit()
		await process_frame
	var social := shell.get_active_app_node() as SocialPanel
	check(shell.active_app_id() == &"social" and social != null and social._mode == &"person",
		"交易决策人跳转社交人物页")
	if social != null and social._dossier.visible:
		var dossier_title := social._dossier.find_child("Title", true, false) as Label
		check(dossier_title != null and not dossier_title.text.is_empty(), "社交人物页标题")
		var dossier_text := _label_texts(social._dossier)
		check(dossier_text.contains("公开档案") and dossier_text.contains("经手交易")
			and dossier_text.contains("经理决定"), "社交人物详情包含署名交易")
		var back := social._dossier.find_child("Back", true, false) as Button
		check(back != null and back.visible, "人物页返回按钮")
		if back != null:
			back.pressed.emit()
		check(social._mode == &"news", "人物页返回动态")
		check(social._people.has_focus(), "人物页返回后焦点回到顶部按钮")
		social.open_person("player")
		check(TabletApp.back(social) and social._mode == &"news", "系统返回键关闭社交人物档案")
		social._toggle_people()
		check(social._mode == &"people" and social.page.get_child_count() > 0, "人物目录")
		var card := social.page.get_child(0) as Control
		check(card != null and card.name.begins_with("Person_"), "人物目录条目")
		social._toggle_people()
		check(social._mode == &"news", "人物目录返回动态")

	shell.select_app(&"contacts")
	await process_frame
	var contacts = shell.get_active_app_node()
	var contact_text := _label_texts(contacts)
	check(contact_text.contains(s.people.xiaohu.title), "联系人列表显示小胡")
	var profile_button := _find_button(contacts, "查看档案")
	check(profile_button != null, "联系人可打开人物详情")
	if profile_button != null:
		profile_button.pressed.emit()
		check(contacts.profile_id == "xiaohu" and contacts._dossier.visible, "联系人打开人物档案")
		var contact_title := contacts._dossier.find_child("Title", true, false) as Label
		check(contact_title != null and contact_title.text == s.people.xiaohu.title, "联系人档案标题")
		var close := contacts._dossier.find_child("Back", true, false) as Button
		if close != null:
			close.pressed.emit()
		check(contacts.profile_id.is_empty() and not contacts._dossier.visible, "关闭联系人档案回到列表")
		contacts._open_profile("xiaohu")
		s.market_changed.emit()
		await process_frame
		check(
			not contacts._pending_refresh and contacts.profile_id == "xiaohu" and contacts._dossier.visible,
			"通讯档案打开时自动刷新不被卡住"
		)
		check(
			TabletApp.back(contacts) and contacts.profile_id.is_empty() and not contacts._dossier.visible,
			"系统返回键关闭联系人档案"
		)
	shell.select_app(&"funds")
	await process_frame
	check(shell.get_active_app_node() == funds and funds.tab == 1 and funds.org_id == str(co_id),
		"资金页跨应用保留组织与页签")
	# U01：分页、内部划转、无人物（系统自动结算、无社交跳转）与标题行排版。
	for i in 10:
		s.ledger.external("player", 100 + i, "分页夹具 %d" % i, "page-%d" % i, s.actor_context("player", "个人决定"))
	funds._set_tab(0)
	await process_frame
	check(s.ledger.journal.history("player").size() > 8, "个人流水超过一页夹具")
	funds._step_tx(1)
	await process_frame
	check(funds.tx_page == 1 and _label_texts(funds).contains("个人流水  2 / 2  ·  共 "), "个人流水分页前进")
	funds._step_tx(-1)
	await process_frame
	check(funds.tx_page == 0 and _label_texts(funds).contains("个人流水  1 / 2  ·  共 "), "个人流水分页后退")
	var gov_index := -1
	for i in funds._orgs.size():
		if funds._orgs[i].kind == "government":
			gov_index = i
			break
	check(gov_index >= 0, "界面夹具存在政府组织")
	if gov_index >= 0:
		funds._set_tab(1)
		funds._select_org(gov_index)
		await process_frame
		var accounts: Array = funds._org.get("accounts", [])
		check(accounts.size() >= 2, "政府组织至少两个账户用于内部划转")
		if accounts.size() >= 2:
			var probe := VBoxContainer.new()
			root.add_child(probe)
			funds._org_trade(probe, {"cycle": 1, "reason": "内部划转夹具", "src": str(accounts[0]),
				"dst": str(accounts[1]), "amount": 777, "actor": "", "actor_name": "", "actor_title": "",
				"decision": "", "ref": "internal-1"})
			var cycle_label: Label = null
			var reason_label: Label = null
			var amount_label: Label = null
			for raw in probe.find_children("*", "Label", true, false):
				var label := raw as Label
				if label.text == GameCalendar.short_label(1):
					cycle_label = label
				elif label.text == "内部划转夹具":
					reason_label = label
				elif label.text == TabletReceipt.credits(777):
					amount_label = label
			check(cycle_label != null and cycle_label.custom_minimum_size.x == 82
				and cycle_label.get_theme_font_size("font_size") == 18, "标题行周期 82 宽 18 号字")
			check(reason_label != null and reason_label.get_theme_font_size("font_size") == 21, "标题行原因 21 号字")
			check(amount_label != null and amount_label.get_theme_font_size("font_size") == 24
				and amount_label.horizontal_alignment == HORIZONTAL_ALIGNMENT_RIGHT
				and amount_label.text == TabletReceipt.credits(777), "内部划转金额无正负号且右对齐 24 号字")
			check(_label_texts(probe).contains("组织内部划转") and _label_texts(probe).contains("系统自动结算"),
				"内部划转标注且无人物行显示系统自动结算")
			check(probe.find_children("*", "Button", true, false).is_empty(), "无人物组织交易没有社交跳转")
			probe.queue_free()
	shell.restore_time()
	shell.queue_free()
	await process_frame


func _label_texts(node: Node) -> String:
	var result := ""
	for label in node.find_children("*", "Label", true, false):
		result += (label as Label).text + "\n"
	return result


func _find_button(node: Node, needle: String) -> Button:
	for raw in node.find_children("*", "Button", true, false):
		var button := raw as Button
		if button != null and button.text.contains(needle):
			return button
	return null
