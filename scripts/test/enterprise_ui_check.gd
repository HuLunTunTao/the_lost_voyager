extends "res://scripts/test/enterprise_checks.gd"

const Voyages := preload("res://scripts/ui/component/tablet/app/enterprise/enterprise_voyages.gd")

func _contains_label(node: Node, value: String) -> bool:
	for item in node.find_children("*","Label",true,false):
		if item.is_visible_in_tree() and item.text.contains(value):
			return true
	return false

func _funding_sheet(app: Control, company: String, amount: int) -> Control:
	app._choose(company,EnterprisePanel.Section.MONEY)
	var opened := false
	for button: Button in app.main.find_children("*","Button",true,false):
		if button.text=="同比补资":
			button.pressed.emit()
			opened = true
			break
	if not opened: return null
	var inputs: Array[Node] = app.main.find_children("*","SpinBox",true,false)
	if inputs.size()!=1: return null
	(inputs[0] as SpinBox).value = amount
	for button: Button in app.main.find_children("*","Button",true,false):
		if button.text=="预览":
			button.pressed.emit()
			break
	return app.get_node("Confirm") as Control if app.pending else null


func _receipt_value(sheet: Control, key: String) -> String:
	if not sheet or not sheet.is_visible_in_tree(): return ""
	for node in sheet.get_node("Sheet/Lines").get_children():
		if node is HBoxContainer and node.get_child(0).get_child(0).text==key:
			return node.get_child(1).text
	return ""


func _funding_rebuild_preflight(state: UniverseState, app: Control, company: String, ship: ConvoyState) -> void:
	var co := state.enterprise.company(state,company)
	var actor := co.manager
	var initial_cash := state.ledger.cash(company)
	var second_id := &"fixture_rebuild_preview_second"
	check(state.ledger.external(company,398-initial_cash,"待修资金预览专用夹具"),"准备公司资金预览边界，不运行修复")
	var seq := state.ledger.sequence
	var personal := state.credits
	var sheet := _funding_sheet(app,company,1)
	check(_receipt_value(sheet,"距首笔自动重建费还差")=="1 Cr"
		and _receipt_value(sheet,"预计自动扣重建费").is_empty(),"399 预览只提示距首笔重建尚差 1")
	sheet = _funding_sheet(app,company,2)
	check(_receipt_value(sheet,"入资后企业余额")=="398 Cr → 400 Cr"
		and _receipt_value(sheet,"预计自动扣重建费")=="-400 Cr"
		and _receipt_value(sheet,"扣重建费后预计余额")=="0 Cr"
		and _contains_label(sheet,"不预留开航资金"),"400 预览展示本次入资和随后自动扣费，而不是保证能派单")
	sheet = _funding_sheet(app,company,9)
	check(_receipt_value(sheet,"扣重建费后预计余额")=="7 Cr","正余额照实估算，不把余款说成开航储备")
	co.manager = ""
	sheet = _funding_sheet(app,company,402)
	check(sheet and _receipt_value(sheet,"预计自动扣重建费").is_empty()
		and _receipt_value(sheet,"距首笔自动重建费还差").is_empty(),"需经理却缺位，不虚报可扣")
	co.manager = "ajiu"
	sheet = _funding_sheet(app,company,2)
	check(_receipt_value(sheet,"预计自动扣重建费")=="-400 Cr","已有受托经理仍呈现同一自动扣款风险")
	co.manager = actor
	ship.waiting_repair = false
	ship.remaining = 43.0
	sheet = _funding_sheet(app,company,402)
	check(sheet and _receipt_value(sheet,"预计自动扣重建费").is_empty(),"已扣款的倒计时不再纳入预览")
	ship.phase = ConvoyState.Phase.DOCKED
	sheet = _funding_sheet(app,company,402)
	check(sheet and _receipt_value(sheet,"预计自动扣重建费").is_empty() and _receipt_value(sheet,"距首笔自动重建费还差").is_empty(),
		"普通船况不加重建行")
	ship.phase = ConvoyState.Phase.REBUILD
	ship.waiting_repair = true
	state.economy.fleet.add(state,second_id,"第二艘待重建夹具",co.id,&"qiming_hub",8)
	var second := state.economy.fleet.ships[second_id] as ConvoyState
	second.phase = ConvoyState.Phase.REBUILD
	second.waiting_repair = true
	sheet = _funding_sheet(app,company,401)
	check(_receipt_value(sheet,"预计自动扣重建费")=="-400 Cr" and _receipt_value(sheet,"扣重建费后预计余额")=="399 Cr"
		and _contains_label(sheet,"预计处理 1 / 2 艘"),"两艘候办但余额 799 只估净支出一份")
	sheet = _funding_sheet(app,company,402)
	check(_receipt_value(sheet,"预计自动扣重建费")=="-800 Cr" and _receipt_value(sheet,"扣重建费后预计余额")=="0 Cr"
		and _contains_label(sheet,"预计处理 2 / 2 艘"),"两艘候办且余额足够才估两笔")
	second.physical = true
	sheet = _funding_sheet(app,company,402)
	check(_receipt_value(sheet,"预计自动扣重建费")=="-400 Cr" and _receipt_value(sheet,"扣重建费后预计余额")=="400 Cr"
		and _contains_label(sheet,"预计处理 1 / 1 艘"),"不把当前跳过后台推进的船算入本次估算")
	app.get_node("Confirm/Actions/No").pressed.emit()
	check(state.ledger.cash(company)==398 and state.credits==personal and state.ledger.sequence==seq
		and ship.waiting_repair and second.waiting_repair,"从真实财务入口看完并取消不扣钱、不改变两艘船")
	state.economy.fleet.ships.erase(second_id)
	state.equity.operates.erase(second_id)
	state.equity.invalidate()
	state.ledger.external(company,initial_cash-398,"撤销资金预览夹具")


func _picker(state: UniverseState) -> void:
	var paths := ["res://scene/world/wells/qiming_hub.tscn","res://scene/world/wells/red_iron_belt.tscn","res://scene/world/wells/shattered_rim.tscn"]
	for i in 200:
		var wid := StringName("research_%03d" % i)
		var w := state.get_well(wid)
		var station := WellStationDef.new()
		station.station_id = StringName("research_station_%03d" % i)
		station.display_name = "勘探港 %03d" % i
		state.add_station(wid,station)
		w.primary_station_id = station.station_id
		if i != 198:
			state.markets[station.station_id] = state.market_for(&"qiming_station")
		else: state.markets.erase(station.station_id)
		if i == 199: station.dockable = false
	state.get_well(&"research_197").primary_station_id = &""
	var picker := EnterpriseDeliveryPicker.new()
	picker.setup(state,&"")
	root.add_child(picker)
	await process_frame
	check(picker._matches.size()>=200 and picker.rows.get_child_count()<=EnterpriseDeliveryPicker.PAGE_SIZE,"200+井下只展示分页窗口")
	if picker._matches.size()>=3:
		check(picker._matches[0].well_id==state.current_well_id and picker._matches[1].well_id in state.current_well().connected_wells,"当前井和相邻井优先")
	var first_id: StringName = picker.rows.get_child(0).get_meta("well_id",&"")
	picker._next.pressed.emit()
	check(picker.page==1 and picker.rows.get_child_count()<=EnterpriseDeliveryPicker.PAGE_SIZE and picker.rows.get_child(0).get_meta("well_id",&"")!=first_id,"分页按键实际导航并保持可见行上界")
	for id: String in ["research_station_194","research_194","  RESEARCH_194   勘探港  "]:
		picker.search.text = id
		picker.search.text_changed.emit(id)
		check(picker._matches.size()==1 and picker._matches[0].well_id==&"research_194","按实际井或站却不是名称猜测："+id)
	if picker.rows.get_child(0) is Button:
		picker.rows.get_child(0).grab_focus()
		picker.refresh()
		check(picker.rows.get_child(0).has_focus(),"刷新后同一井保留键盘／手柄焦点")
		picker.rows.get_child(0).pressed.emit()
		picker.refresh()
		check(picker.selected_id==&"research_194","真实选择保持稳定井 ID")
		state.markets.erase(&"research_station_194")
		picker.refresh()
		check(picker.selected_id==&"research_194" and picker._matches.is_empty(),"原目标失效保留错误提示而不自动换船址")
	for forbidden: String in ["research_197","research_198","research_199"]:
		picker.search.text = forbidden
		picker.search.text_changed.emit(forbidden)
		check(picker._matches.is_empty(),"不存在合规交付条件："+forbidden)
	check(paths.all(func(path: String) -> bool: return not ResourceLoader.has_cached(path)),"大型交付选择不加载可玩场景")
	picker.queue_free()
	await process_frame

func _manager_picker(state: UniverseState, app: Control, id: String) -> void:
	for i in 60:
		var key := "fixture_person_%03d" % i
		var person := PersonState.new(key,"测试雇员 %03d" % i,1)
		person.known = true
		person.can_manage_enterprise = true
		state.people[key] = person
	var candidate: PersonState = state.people["fixture_person_059"]
	candidate.job = "在职"
	candidate.employer = "red_iron_mining"
	app._choose(id,3)
	var open := app.find_child("OpenManagerPicker",true,false) as Button
	check(open!=null and not open.disabled,"授权股东可按实际按钮打开候选列表")
	if not open: return
	open.pressed.emit()
	var panel := app.find_child("ManagerPicker",true,false)
	var search := app.find_child("ManagerSearch",true,false) as LineEdit
	var rows := app.find_child("ManagerRows",true,false)
	check(panel!=null and search!=null and rows!=null,"经理选择器有独立搜索与候选列表")
	if not search or not rows: return
	check(state.enterprise.manager_roster(state).size()>=60,"资格名录实际包含60名以上，而非固定四人")
	check(rows.get_child_count()<20,"经理名录限制可见行而不展示全部60人")
	search.text = "fixture_person_059"
	search.text_changed.emit(search.text)
	var entry := rows.find_child("Candidate_fixture_person_059",true,false)
	check(entry!=null,"经理选择可按身份 ID 搜索")
	if not entry: return
	var appoint := entry.find_child("Appoint",true,false) as Button
	check(appoint!=null and appoint.disabled and (_contains_label(entry,"冲突") or _contains_label(entry,"任职")),"岗位冲突持续可查但不允许任命")
	check(state.enterprise.company(state,id).manager=="player","切换候选未改变持权和经理")

## 模拟确认窗打开后另一个合法命令先提交；按钮不得把无关字段恢复为旧值。
func _policy_commands(state: UniverseState, app: Control, id: String) -> void:
	var service := state.enterprise
	var co := service.company(state, id)
	var old_mode := co.policy
	var old_allowed := co.expansion
	var old_manager := co.manager
	var old_dividends := co.auto_dividend
	var old_configured := co.auto_dividend_configured
	service.policy(state,"player",id,1,true)
	app._choose(id,EnterprisePanel.Section.POLICY)
	var mode_button := app.main.find_child(String(service.POLICIES[2]).validate_node_name(),true,false) as Button
	check(mode_button != null, "企业方针页有可提交的单项方针")
	if mode_button:
		mode_button.pressed.emit()
		service.policy(state,"player",id,1,false)
		app.get_node("Confirm/Actions/Yes").pressed.emit()
		check(co.policy == 2 and not co.expansion, "确认经营方针不会覆盖期间已变更的扩张授权")
	service.policy(state,"player",id,2,false)
	app._choose(id,EnterprisePanel.Section.POLICY)
	var expansion_button := app.main.find_child("允许受托扩张",true,false) as Button
	check(expansion_button != null, "企业方针页有可提交的扩张授权")
	if expansion_button:
		expansion_button.pressed.emit()
		service.policy(state,"player",id,0,false)
		app.get_node("Confirm/Actions/Yes").pressed.emit()
		check(co.policy == 0 and co.expansion, "确认扩张授权不会覆盖期间已变更的经营方针")
	service.set_auto_dividend(state,"player",id,false)
	app._choose(id,EnterprisePanel.Section.POLICY)
	var toggle := app.main.find_child("AutoDividendPolicy",true,false) as CheckButton
	check(toggle != null, "企业方针页展示自动派息开关")
	if toggle:
		co.manager = "ajiu" # 按钮渲染与事件送达间，权限已被撤回。
		toggle.button_pressed = true
		var current := app.main.find_child("AutoDividendPolicy",true,false) as CheckButton
		check(not co.auto_dividend and current and not current.button_pressed and current.disabled
			and app.feedback.text.contains("只有现任经理"), "拒绝陈旧派息命令后恢复权威状态并显示原因")
	co.manager = old_manager
	service.policy(state,old_manager,id,old_mode,old_allowed)
	co.auto_dividend = old_dividends
	co.auto_dividend_configured = old_configured


func _run() -> void:
	_voyage_query_check()
	var state := KnowledgeFixtures.large()
	await _picker(state)
	state.credits = 70000
	state.docked_station_id = &"qiming_station"
	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(state,{"station_id":state.docked_station_id,"allow_trade":true,"allow_refit":true})
	root.add_child(shell)
	await process_frame
	shell.select_app(&"enterprise")
	var app: Control = shell.get_active_app_node()
	var before := state.credits
	var company_name := "测试零出资联合运输"
	app._register()
	app.company_name.text = company_name
	app.capital.value = 0
	app.company_name.text_changed.emit(company_name)
	var registration_preview := app.find_child("Preview",true,false) as Button
	check(registration_preview != null and not registration_preview.disabled,"公开注册表单允许零出资并显示登记结果")
	if registration_preview: registration_preview.pressed.emit()
	# 编辑控件不是确认页的输入，原登记请求的名称及零出资不得被后台改写。
	app.company_name.text = "确认后改写的草稿"
	app.capital.value = 123
	check(app.pending and state.credits==before,"实际企业表单预览零资本，无扣款")
	app.get_node("Confirm/Actions/Yes").pressed.emit()
	var id := ""
	for cid: String in state.equity.companies.keys():
		if state.equity.title(cid)==company_name:
			id = cid
			break
	check(not id.is_empty(),"确认后真实创建公司")
	if id.is_empty():
		shell.queue_free()
		await process_frame
		done("enterprise_ui")
		return
	check(state.credits==before-EnterpriseService.FEE and state.ledger.cash(id)==0,"零资本只扣正式登记费")
	var payment: Array = state.ledger.page("player")
	check(not payment.is_empty() and payment[0].amount==EnterpriseService.FEE and payment[0].dst=="sys:ISA" and payment[0].ref==id and state.ledger.page(id).is_empty(),"账本确认为 ISA 登记费，不将零出资伪记为股本")
	_policy_commands(state,app,id)
	state.ledger.external(id,5000,"测试首船资金")
	var buy := state.enterprise.buy_ship(state,"player",id,"qiming_hub",state.enterprise.quote(state))
	check(buy.ok,"真实首船")
	var ships := state.economy.fleet.ships
	var ship_id := ""
	for sid: String in ships:
		var vessel: ConvoyState = ships[sid]
		if str(vessel.company)==id:
			ship_id = sid
			break
	check(not ship_id.is_empty(),"船只归属注册公司")
	if not ship_id.is_empty():
		var ship: ConvoyState = ships[ship_id]
		for i in range(20):
			ship.history.append({"trip":9000+i,"from":&"qiming_hub","to":&"red_iron_belt","item":&"fusion_cell","qty":5,"cost":100,"fee":20,"sale":200,"repair":0,"net":80,"loss":false,"wage":0,"captain":"player"})
		app._choose(id,0)
		check(not _contains_label(app,"#9000") and app.main.get_child_count()<20,"总览不展开整套逐船航次记录，节点量有限")
		var operating := app.find_child("OperatingLines",true,false)
		check(operating!=null,"企业摘要独立经营业务区")
		if operating:
			var buttons := operating.find_children("*","Button",true,false)
			check(buttons.size()==2 and buttons[0].text.contains("货运资产") and buttons[1].text.contains("货运航次"),"仅列两项真实运营入口，不伪装未来业务")
			if buttons.size()==2:
				buttons[0].pressed.emit()
				check(app.section==1,"经营业务的货运资产按钮打开实际资产页")
		shell._navigate(TabletOpenRequest.new(&"enterprise",&"message",id,ship_id,-1))
		check(app.selected==id and app.asset==ship_id and app.section==1,"真实船舶深链打开资产")
		shell._navigate(TabletOpenRequest.new(&"enterprise",&"message",id,ship_id,9007))
		check(app.selected==id and app.asset==ship_id and app.trip_target==9007 and app.section==2,"真实航次深链恢复相关企业、船舶、航次及分页")
		# Display-only existing unserviceable-state fixture; never simulate damage.
		ship.phase = ConvoyState.Phase.REBUILD
		ship.trip = 9044
		ship.waiting_repair = true
		var co := state.enterprise.company(state,id)
		var actor := co.manager
		var original_cash := state.ledger.cash(id)
		var original_sequence := state.ledger.sequence
		co.manager = ""
		app._choose(id,EnterprisePanel.Section.ASSETS)
		var wait := app.find_child("RecoveryState",true,false)
		check(wait and _contains_label(wait,"暂无经理") and _contains_label(wait,"400 Cr")
			and not _contains_label(wait,"经理在任"),"余额足时人员缺位仍是单独未扣款状态")
		co.manager = actor
		app._choose(id,EnterprisePanel.Section.ASSETS)
		wait = app.find_child("RecoveryState",true,false)
		check(wait and _contains_label(wait,"等待后台处理") and _contains_label(wait,"尚未扣款")
			and state.ledger.cash(id)==original_cash and state.ledger.sequence==original_sequence,
			"经理与资金条件满足仍只显示候办，不从资产页收费")
		_funding_rebuild_preflight(state,app,id,ship)
		ship.waiting_repair = false
		ship.remaining = 43.0
		app._choose(id,EnterprisePanel.Section.ASSETS)
		wait = app.find_child("RecoveryState",true,false)
		check(wait and _contains_label(wait,"已扣重建费") and _contains_label(wait,"43 模拟秒"),
			"有付款状态的重建显示游戏时间，不当作现实秒数")
		app._choose(id,2)
		var filters := app.find_child("VoyageFilter",true,false) as OptionButton
		check(filters!=null,"航次页具备实际历史和进行中筛选")
		if filters:
			filters.item_selected.emit(1)
			check(not _contains_label(app,"#9044") and not _contains_label(app,"进行中 ·"),"重建中的货船不被显示成在途航次")
			filters = app.find_child("VoyageFilter",true,false) as OptionButton
			filters.item_selected.emit(2)
			check(_contains_label(app,"#9019"),"重建中的货船仍保有真实历史")
		for query: String in ["聚变电池","赤铁矿带",ship_id,"不存在的航次词"]:
			var input := app.find_child("VoyageSearch",true,false) as LineEdit
			check(input!=null,"航次搜索入口："+query)
			if not input: break
			input.text = query
			input.text_changed.emit(query)
			var found := _contains_label(app,"#9019")
			check(found == (query!="不存在的航次词"),"航次可按货物、航线、船 ID 查找且无结果正常："+query)
		ship.phase = ConvoyState.Phase.DOCKED
		state.economy.fleet.add(state,"rival_fixture","外公司测试货船",&"red_iron_mining",&"qiming_hub",8)
		app._choose(id,1)
		check(_contains_label(app,ship.title) and _contains_label(app,"船长") and not _contains_label(app,"外公司测试货船"),"资产只展示本企业货船和可辨认船长角色")
		var open := app.find_child("OpenDelivery",true,false) as Button
		check(open!=null and not open.disabled,"实际资产购船可选择交付井")
		if open: open.pressed.emit()
		var picker := app.find_child("DeliveryPicker",true,false)
		check(picker != null,"真实资产页使用分页交付界面")
		if picker:
			var delivery := picker as EnterpriseDeliveryPicker
			if not delivery:
				for child in picker.find_children("*","",true,false):
					if child is EnterpriseDeliveryPicker:
						delivery = child
						break
			check(delivery!=null,"资产页挂载实际选择器")
			if delivery:
				delivery.search.text = "red_iron_station"
				delivery.search.text_changed.emit(delivery.search.text)
				if delivery.rows.get_child(0) is Button:
					delivery.rows.get_child(0).pressed.emit()
				check(app._delivery_choice==&"red_iron_belt","实际交付选中站所属井")
				var count := ships.size()
				var reserve := state.ledger.cash(id)
				app._purchase(state.enterprise.company(state,id))
				check(app.pending,"从实际资产页确认配送购船")
				var market: Variant = state.markets[&"red_iron_station"]
				state.markets.erase(&"red_iron_station")
				app.get_node("Confirm/Actions/Yes").pressed.emit()
				state.markets[&"red_iron_station"] = market
				check(ships.size()==count and state.ledger.cash(id)==reserve,"确认后竞态重新验证目的地，不交船不扣款")
	await _manager_picker(state,app,id)
	shell.queue_free()
	await process_frame
	done("enterprise_ui")


## U03：航次查询（收集/排序/定向/搜索）在提取后维持原结果。
func _voyage_query_check() -> void:
	var commodities := UniverseState.create_new().commodities
	var wells := {&"qiming_hub": "启明港", &"red_iron_belt": "赤铁矿带"}
	var a := ConvoyState.new()
	a.id = &"alpha"; a.title = "甲船"; a.phase = ConvoyState.Phase.OUTBOUND
	a.origin = &"qiming_hub"; a.destination = &"red_iron_belt"; a.commodity = &"fusion_cell"; a.trip = 7
	a.history = [
		{"trip": 3, "from": &"qiming_hub", "to": &"red_iron_belt", "item": &"fusion_cell"},
		{"trip": 5, "from": &"red_iron_belt", "to": &"qiming_hub", "item": &"compute_chip"},
	]
	var b := ConvoyState.new()
	b.id = &"beta"; b.title = "乙船"; b.phase = ConvoyState.Phase.JUMPING
	b.origin = &"qiming_hub"; b.destination = &"red_iron_belt"; b.commodity = &"fusion_cell"; b.trip = 5
	b.history = [{"trip": 9, "from": &"qiming_hub", "to": &"red_iron_belt", "item": &"fusion_cell"}]
	var ships: Array = [a, b]
	var collected := Voyages.collect(ships, "")
	var in_flight: Array = collected.in_flight
	var history: Array = collected.history
	check(history.size() == 3 and in_flight.size() == 2, "航次收集：历史 3 条、在途 2 条")
	check(history[0].ship.id == &"alpha" and history[0].trip == 5 and history[1].trip == 3
		and history[2].ship.id == &"beta" and history[2].trip == 9, "历史按船 ID、同船 trip 倒序")
	var plain := Voyages.rows(history, in_flight, 0, "", commodities, wells)
	check(plain.size() == 5 and plain[0].ship.id == &"alpha" and plain[0].trip == 7
		and plain[1].ship.id == &"beta" and plain[1].trip == 5 and plain[2].trip == 5
		and plain[2].ship.id == &"alpha", "普通列表先在途，历史在后")
	check(Voyages.rows(history, in_flight, 1, "", commodities, wells).size() == 2
		and Voyages.rows(history, in_flight, 2, "", commodities, wells).size() == 3, "仅进行中/仅历史过滤")
	check(Voyages.locate(history, in_flight, 5).ship.id == &"alpha"
		and Voyages.locate(history, in_flight, 7).ship.id == &"alpha", "定向优先历史再在途")
	check(Voyages.locate(history, in_flight, 999).is_empty(), "记录淘汰或缺失航次不串")
	check(Voyages.collect(ships, "missing").history.is_empty()
		and Voyages.rows([], [], 0, "", commodities, wells).is_empty(), "缺船无结果")
	var multi := Voyages.rows(history, in_flight, 0, "甲船 廉价聚变电池", commodities, wells)
	check(multi.size() == 2 and multi.all(func(item: Dictionary) -> bool: return item.ship.id == &"alpha"),
		"多词搜索同时命中船名与货物")
	check(Voyages.rows(history, in_flight, 0, "不存在词", commodities, wells).is_empty(), "无匹配返回空")
	# 当前航次已入历史时不重复出现在在途。
	a.history.append({"trip": 7, "from": &"qiming_hub", "to": &"red_iron_belt", "item": &"fusion_cell"})
	var dedup := Voyages.collect(ships, "")
	check(dedup.in_flight.size() == 1 and dedup.in_flight[0].ship.id == &"beta"
		and dedup.history.size() == 4, "当前航次已入历史不重复")
	check(Voyages.collect(ships, "alpha").in_flight.is_empty() and Voyages.collect(ships, "alpha").history.size() == 3,
		"按船筛选只看该船")
