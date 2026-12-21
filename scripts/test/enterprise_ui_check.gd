extends "res://scripts/test/enterprise_checks.gd"

func _contains_label(node: Node, value: String) -> bool:
	for item in node.find_children("*","Label",true,false):
		if item.is_visible_in_tree() and item.text.contains(value):
			return true
	return false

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
	for id: String in ["research_station_194","research_194"]:
		picker.search.text = id
		picker.search.text_changed.emit(id)
		check(picker._matches.size()==1 and picker._matches[0].well_id==&"research_194","按实际井或站却不是名称猜测："+id)
	if picker.rows.get_child(0) is Button:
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

func _run() -> void:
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
