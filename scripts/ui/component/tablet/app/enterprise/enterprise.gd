class_name EnterprisePanel
extends "res://scripts/ui/component/tablet/app/paged_list.gd"

enum Section { OVERVIEW, ASSETS, VOYAGES, PEOPLE, MONEY, POLICY, INVESTMENTS, MEETINGS }
const Activity := preload("res://scripts/rpg/company_activity.gd")
const Voyages := preload("res://scripts/ui/component/tablet/app/enterprise/enterprise_voyages.gd")
const Meeting := preload("res://scripts/ui/component/tablet/app/enterprise/enterprise_meeting.gd")
const CompanyLine := preload("res://scripts/ui/component/tablet/app/company_line.gd")
const PAGE_LENGTH := 8
const MANAGER_PAGE_LENGTH := 8
const TABS := ["概况","货运资产","货运航次","人事","财务与股权","经营方针","对外投资","股东会"]
const MEETING_GOLD := Meeting.GOLD
const MEETING_MINT := Meeting.MINT
const MEETING_PALE := Meeting.PALE
const MEETING_INK := Meeting.INK
const MEETING_NO := Meeting.NO
const MEETING_MUTED := Meeting.MUTED
## 每种已实现的业务用一个分组接入；不展示尚不存在的行业或按钮。
const OPERATIONS := [
	{"id":"freight","title":"货运","assets":Section.ASSETS,"voyages":Section.VOYAGES},
]

@onready var _form: EnterpriseRegistration = $Form
@onready var _picker_host: VBoxContainer = $PickerHost
var _managed_ids: Array[String] = []
var investor: StringName
var _investors: Array[StringName] = []
var alert_page := 0
var voyage_page := 0
var voyage_filter := 0
var _voyage_query := ""
var _voyage_rows: VBoxContainer
var _delivery_choice: StringName
var _picker_kind: StringName
var _picker_return: NodePath
var _manager_query := ""
var _manager_filter := 0
var _manager_page := 0
var _manager_rows: VBoxContainer
var _manager_pager: HBoxContainer
var _meeting_focus_id := 0
var _dividend_ref := ""
## 旧股息通知指向已并入公司时，凭条仍按原公司账户核对；页面主体是存续公司。
var _dividend_company := ""
var _berth_feedback := ""


func _ready() -> void:
	super()
	state.well_changed.connect(_well_changed)
	_form.setup(state)
	company_name = _form.company
	capital = _form.capital
	_form.preview_requested.connect(_preview_registration)
	for title in ["全部", "亲管", "其他经理", "个人持股", "我控制的"]:
		$Header/Filter.add_item(title)
	$Header/Investor.item_selected.connect(_select_investor)
	$Header/Filter.select(filter)
	$Header/Filter.item_selected.connect(_group)
	$Header/Register.pressed.connect(_register)
	$Header/List.pressed.connect(_list_all)
	$Header/Companies.item_selected.connect(func(i: int) -> void: _choose(_managed_ids[i]))
	$Header/Invite.pressed.connect(_jump.bind("contacts", "xiaohu"))
	for i in section_count():
		$Tabs.get_child(i).pressed.connect(_tab.bind(i))
	_update_ids()
	if mode.is_empty():
		mode = "enterprise"
		if selected.is_empty() and _managed_ids.size() == 1:
			selected = _managed_ids.front()
	_refresh()


func _well_changed(_well: StringName, flags: int) -> void:
	if not selected.is_empty() and flags & (UniverseState.Change.INFO | UniverseState.Change.OBJECTS):
		_queue()


func refresh_registration() -> void:
	_form.refresh()


func section_count() -> int:
	return TABS.size()


func _update_ids() -> void:
	var ids: Array[String] = []
	var access := OrganizationAccess.new(state)
	for id in state.equity.companies:
		if service.meetable(state,id,access):
			ids.append(String(id))
	if ids != _managed_ids:
		_managed_ids = ids
		$Header/Companies.clear()
		for id in ids:
			$Header/Companies.add_item(state.equity.title(id))
	if _managed_ids.has(selected):
		$Header/Companies.select(_managed_ids.find(selected))


func _tab(index: int) -> void:
	_choose(selected,index)


func _register() -> void:
	mode = "register"
	_choose("")


func _list_all() -> void:
	mode = "enterprise"
	_choose("")


func _choose(key: String, tab: int = Section.OVERVIEW) -> void:
	_dividend_ref = ""
	_dividend_company = ""
	_berth_feedback = ""
	_clear_picker()
	if key != selected:
		alert_page = 0
		_delivery_choice = &""
	voyage_page = 0
	voyage_filter = 0
	_voyage_query = ""
	super(key,tab)


func open_request(request: TabletOpenRequest) -> void:
	_dividend_ref = String(request.filter_id) if request.page==&"dividend" else ""
	if request.page == &"register":
		_register()
		return
	_clear_picker()
	if request.subject != selected:
		_delivery_choice = &""
		_payout_choice = -1
	var subject := String(request.subject)
	_dividend_company = ""
	# 被吸收方的旧通知直接落到存续公司，不把玩家送进已并入的空壳。
	if state.equity.merged(StringName(subject)):
		if request.page == &"dividend":
			# 股息凭条按原公司账户核对，仍展示被吸收方当年发出的那张凭条。
			_dividend_company = subject
		subject = String(state.equity.survivor(StringName(subject)))
	selected = subject
	asset = request.vessel
	trip_target = request.trip
	section = Section.VOYAGES if trip_target >= 0 else Section.ASSETS if not asset.is_empty() else Section.OVERVIEW
	match request.page:
		&"people": section = Section.PEOPLE
		&"money",&"dividend": section = Section.MONEY
		&"assets": section = Section.ASSETS
		&"voyages": section = Section.VOYAGES
		&"policy": section = Section.POLICY
		&"investments": section = Section.INVESTMENTS
		&"meeting": section = Section.MEETINGS
	voyage_page = 0
	voyage_filter = 0
	_voyage_query = ""
	mode = "enterprise"
	clear_query()
	cancel_pending()
	if request.page==&"dividend":
		_focus_dividend.call_deferred(selected,_dividend_ref)

func _focus_dividend(company: String, reference: String) -> void:
	if not is_inside_tree(): return
	await get_tree().process_frame
	await get_tree().process_frame
	if not is_inside_tree() or selected!=company or section!=Section.MONEY or _dividend_ref!=reference: return
	var heading := main.get_node_or_null("DividendBill/ReceiptBody/DividendHeading") as Control
	if heading and heading.is_visible_in_tree():
		($Scroll as ScrollContainer).ensure_control_visible(heading)
		heading.grab_focus()


func uses_form_focus() -> bool:
	var focus := get_viewport().gui_get_focus_owner()
	return mode == "register" or not _picker_kind.is_empty() or (focus is LineEdit and is_ancestor_of(focus))


func _focus_picker(root: Control, input: LineEdit) -> void:
	if InputPrompt.last_device == InputPrompt.Device.JOY:
		for node in root.find_children("*","Button",true,false):
			if node is Button and not node.disabled and not node is OptionButton and node.is_visible_in_tree():
				node.grab_focus()
				return
	input.grab_focus()


func close_local_overlay() -> bool:
	if pending:
		cancel_pending()
		return true
	if not _picker_kind.is_empty():
		_close_picker()
		return true
	if mode == "register":
		_list_all()
		return true
	return false


func _render() -> void:
	_update_ids()
	var detail := mode == "enterprise" and _managed_ids.has(selected)
	if not detail and mode == "enterprise":
		selected = ""
		asset = ""
	$Header/Companies.visible = detail and _managed_ids.size() > 1
	$Header/Invite.visible = service.pending()
	$Header/Register.visible = mode != "register"
	$Header/List.visible = detail or mode == "register"
	$Header/Filter.visible = not detail and mode != "register"
	search.visible = $Header/Filter.visible
	$Header/Investor.visible = false
	$Poster.visible = _managed_ids.is_empty() and mode != "register"
	_form.visible = mode == "register"
	$Tabs.visible = detail
	$CompanyTags.visible = detail and _picker_kind.is_empty()
	_picker_host.visible = detail and not _picker_kind.is_empty()
	if _form.visible:
		$Scroll.hide()
		refresh_registration()
	elif _picker_host.visible:
		$Scroll.hide()
		$Tabs.hide()
		$Header.hide()
		if _picker_kind == &"manager" and is_instance_valid(_manager_rows):
			_render_manager_rows()
	elif detail:
		var firm := service.company(state,selected)
		# 未委托经营的存续公司只开放股东会：没有经理、货船调度或经营方针可管。
		var limited := firm == null
		if limited:
			firm = service.active(state,selected)
			section = Section.MEETINGS
		section = clampi(section,0,section_count()-1)
		for i in section_count():
			$Tabs.get_child(i).visible = not limited or i == Section.MEETINGS
			$Tabs.get_child(i).theme_type_variation = &"Active" if section == i else &""
		_detail(firm)
	else:
		_list()


func _confirm(message: String, command: Callable, receipt: Dictionary = {}) -> void:
	super(message,command,receipt)
	$CompanyTags.hide()
	$Tabs.hide()
	_form.hide()
	_picker_host.hide()


func _preview_registration(title: String, amount: int, rows: Array) -> void:
	_confirm(title, service.register.bind(state,"player",title,amount,service.quote(state)), {
		"kicker":"确认付款", "lead":"经理是你，直接持股 100%。",
		"rows":rows + [{"label":"股权","value":"你 · 100%"}],
	})


func _title(parent: Control, text: String) -> Label:
	var heading := _note(parent,text,24)
	heading.add_theme_color_override("font_color",Color("#acd8d2"))
	return heading


func _card(parent: Control, id := "", accent := Color("#335462")) -> VBoxContainer:
	var panel := PanelContainer.new()
	if not id.is_empty(): panel.name = id
	var style := StyleBoxFlat.new()
	style.bg_color = Color("#122631")
	style.border_color = accent
	style.border_width_left = 2
	style.border_width_bottom = 1
	for side in [SIDE_LEFT,SIDE_RIGHT,SIDE_TOP,SIDE_BOTTOM]:
		style.set_content_margin(side,12.0 if side in [SIDE_LEFT,SIDE_RIGHT] else 8.0)
	panel.add_theme_stylebox_override("panel",style)
	parent.add_child(panel)
	var stack := VBoxContainer.new()
	stack.add_theme_constant_override("separation",6)
	panel.add_child(stack)
	return stack


func _pages(container: HBoxContainer, current: int, total: int, count: int, nav: Callable) -> void:
	_button(container,"上一页",nav.bind(-1)).disabled = current <= 0
	_note(container,"%d / %d 页  ·  %d 项" % [current+1,total,count],18)
	_button(container,"下一页",nav.bind(1)).disabled = current >= total-1


func _step_alerts(step: int) -> void:
	alert_page += step
	_refresh()


func _alerts(host: Control, company := "") -> void:
	var alerts: Array[Dictionary] = service.alerts(state,EnterpriseService.ALERT_SCAN_LIMIT)
	if not company.is_empty():
		alerts.assign(alerts.filter(func(a: Dictionary) -> bool: return a.company==company))
	if alerts.is_empty():
		if not company.is_empty():
			_note(host,"当前无需要处理的运输异常。",18)
		return
	var card := _card(host,"Alerts")
	_title(card,"待处理经营提醒")
	var pages := maxi(1,ceili(alerts.size()/float(PAGE_LENGTH)))
	alert_page = clampi(alert_page,0,pages-1)
	if pages > 1: _pages(_row(card),alert_page,pages,alerts.size(),_step_alerts)
	for alert: Dictionary in alerts.slice(alert_page*PAGE_LENGTH,(alert_page+1)*PAGE_LENGTH):
		var vessel: ConvoyState = state.economy.fleet.ships.get(alert.ship)
		if not vessel: continue
		var line := _row(card)
		var nameplate := "%s · %s · %s" % [state.equity.title(alert.company),vessel.title,alert.status]
		_button(line,nameplate,_jump.bind("enterprise",alert.company,alert.ship,alert.trip)).size_flags_horizontal = SIZE_EXPAND_FILL
		var person: PersonState = state.people.get(alert.person)
		if person and person.known and person.id != "player":
			_button(line,"联系人 · "+person.title,_jump.bind("contacts",person.id))


func _select_investor(index: int) -> void:
	investor = _investors[index]
	offset = 0
	_refresh()


func _investment_scope(access: OrganizationAccess) -> Dictionary:
	var choices: Array[StringName] = [&""]
	for id in access.principals:
		if id != &"player" and not state.equity.investments(id).is_empty():
			choices.append(id)
	var picker_node := $Header/Investor as OptionButton
	picker_node.visible = choices.size() > 1
	if choices != _investors:
		_investors = choices
		picker_node.clear()
		for id in choices:
			picker_node.add_item("全部持股主体" if id.is_empty() else OrganizationAccess.title(state,id))
	if not choices.has(investor):
		investor = &""
	picker_node.select(choices.find(investor))
	var scope := {}
	if not investor.is_empty():
		for entry in state.equity.portfolio(investor):
			scope[entry.id] = entry
	return scope


func _list() -> void:
	var access := OrganizationAccess.new(state)
	var scope := _investment_scope(access)
	if query.is_empty() and filter == 0 and investor.is_empty():
		_alerts(main)
	var ids: Array[String] = []
	for id in state.equity.companies:
		if not service.meetable(state,id,access):
			continue
		var firm := service.company(state,id)
		if firm == null:
			firm = service.active(state,id)
		if firm == null:
			continue
		if not investor.is_empty() and not scope.has(id):
			continue
		if not query.is_empty() and not (firm.title+str(id)).containsn(query):
			continue
		if (filter == 1 and firm.manager != "player") or (filter == 2 and firm.manager == "player"): continue
		if filter == 3 and state.equity.owners.get(id,{}).get("player",0) <= 0:
			continue
		if filter == 4 and not access.controls(id):
			continue
		ids.append(String(id))
	if ids.is_empty():
		_note(main,"当前筛选下没有可经营或个人持股的企业。")
		return
	var pages := ceili(ids.size()/20.0)
	offset = clampi(offset,0,pages-1)
	var header := VBoxContainer.new()
	main.add_child(header)
	if pages > 1:
		_pages(_row(header),offset,pages,ids.size(),_page)
	var labels := _row(header)
	var stake_title := "个人持股" if investor.is_empty() else "主体持股"
	CompanyLine.add(labels,"企业 / 经理","","我的身份",stake_title,"个人股息 Cr",Callable())
	_status_cell(labels,"经营状态")
	for id in ids.slice(offset*20,(offset+1)*20):
		var co := service.company(state,id)
		var firm := co if co else service.active(state,id)
		if firm == null:
			continue
		var row := _row(main)
		row.name = "Company_"+id.validate_node_name()
		var manage := service.authorized(state,id,access)
		var units := float(state.equity.owners[id].get("player",0))
		var role := "经理" if firm.manager == "player" else "投资者"
		if access.controls(id):
			role = "直接控股" if units > EquityGraph.TOTAL/2.0 else "表决控制"
		elif units == EquityGraph.TOTAL/2.0:
			role = "共同表决"
		var note := "未委托经营   ·   登记股东 %d 名   ·   股东会仅处理合并议案" % state.equity.owners[id].size()
		if co:
			note = "经理 %s   ·   出资 %s" % [state.equity.title(co.manager),TabletReceipt.credits(co.contributed.get("player",0))]
		if not investor.is_empty():
			units = scope[id].direct
			note = "%s  ·  %s  ·  经理 %s" % [state.equity.title(investor),
					CompanyLine.RELATIONS[scope[id].kind],state.equity.title(firm.manager)]
		elif co and access.sources.has(id) and units <= EquityGraph.TOTAL/2.0:
			var sources := PackedStringArray()
			for holder in access.sources[id]:
				sources.append(state.equity.title(holder))
			note = "表决来源  " + " + ".join(sources) + "   ·   " + note
		CompanyLine.add(row,firm.title,note,role,"%.2f%%" % (units/100.0),
				TabletReceipt.credits(firm.payouts.get("player",0)).trim_suffix(" Cr"),_open_company.bind(id))
		if manage:
			_status_cell(row,firm.status)
		elif co:
			_button(row,"同比补资",_show_top_up.bind(co)).custom_minimum_size.x = 154
		else:
			_status_cell(row,"股东会")


func _status_cell(parent: Control, value: String) -> void:
	var cell := Label.new()
	cell.text = value
	cell.tooltip_text = value
	cell.mouse_filter = Control.MOUSE_FILTER_PASS
	cell.custom_minimum_size.x = 154
	cell.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	cell.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	cell.add_theme_font_size_override("font_size",20)
	cell.add_theme_color_override("font_color",Color("#a2c8c5"))
	parent.add_child(cell)


func _open_company(id: StringName) -> void:
	if service.meetable(state,id):
		_jump("enterprise",id)
	else:
		_jump("organization",KnowledgeRef.key("company",id))


func _detail(co: CompanyState) -> void:
	var activity := Activity.new(state,co.id)
	$CompanyTags.bind(activity.tags)
	var banner := _row(main)
	banner.name = "CompanyHeading"
	_title(banner,co.title+"  /  "+TABS[section])
	_button(banner,"组织档案 〉",_jump.bind("organization",KnowledgeRef.key("company",co.id)))
	match section:
		Section.OVERVIEW: _overview(co,activity)
		Section.ASSETS: _assets(co,activity)
		Section.VOYAGES: _voyages(co)
		Section.PEOPLE: _people(co)
		Section.MONEY: _finance(co)
		Section.POLICY: _policy(co)
		Section.INVESTMENTS:
			var rows := activity.investments
			if rows.is_empty():
				_note(main,"暂无已披露的对外投资")
			else:
				CompanyLine.portfolio(main,state.equity,rows,_open_company)
			_button(main,"星查查",_jump.bind("eye",co.id))
		Section.MEETINGS: _meeting(co)


func _overview(co: CompanyState, activity: Activity) -> void:
	var summary := _card(main,"OverviewSummary")
	var metrics := _row(summary)
	for item: Array in [["可用资金",state.ledger.cash(co.id)],["累计利润",co.realized],["已派股息",co.paid]]:
		var column := VBoxContainer.new()
		column.size_flags_horizontal = SIZE_EXPAND_FILL
		metrics.add_child(column)
		_note(column,item[0],16).add_theme_color_override("font_color",Color("#afd2cb"))
		_note(column,TabletReceipt.credits(item[1]),36)
	var holder := state.equity.majority_holder(co.id)
	if not holder.is_empty():
		var units := float(state.equity.shareholders(co.id)[holder])
		var label := "控股股东  ·  %s   %.2f%%" % [state.equity.title(holder),units/100.0]
		var key := OrganizationAccess.key(state,holder)
		if key.is_empty():
			_note(summary,label)
		else:
			var link := _button(summary,label+" 〉",_jump.bind("organization",key))
			link.alignment = HORIZONTAL_ALIGNMENT_LEFT
			link.clip_text = true
			link.tooltip_text = label
	_note(summary,"经理 %s   ·   方针 %s   ·   %s" % [
		state.equity.title(co.manager),service.POLICIES[co.policy],co.status],18)
	var fleet := activity.fleet
	var underway := 0
	var repair := 0
	for ship: ConvoyState in fleet:
		if ship.waiting_repair or ship.phase == ConvoyState.Phase.REBUILD: repair += 1
		elif _on_voyage(ship): underway += 1
	_note(summary,"货船 %d 艘 · 在途 %d · 等候 %d · 待修／重建 %d" % [
		fleet.size(),underway,fleet.size()-underway-repair,repair],18)
	if not activity.direct.is_empty() or not activity.indirect.is_empty():
		var heading := _title(main,"区域治权    直接 %d  ·  间接 %d" % [activity.direct.size(),activity.indirect.size()])
		heading.name = "CharterHeading"
		for region: RegionalState in activity.direct + activity.indirect:
			var card := _card(main,"Charter_"+String(region.well))
			_title(card,_well_name(region.well))
			_note(card,activity.charter_note(state,region),18)
			var view := preload("res://scene/ui/component/tablet/app/governance/region_summary.tscn").instantiate() as RegionSummary
			card.add_child(view)
			view.bind(state,region.well)
			view.requested.connect(_jump.bind("governance",String(region.well)))
	var rows := activity.investments
	if not rows.is_empty():
		var investments := _card(main,"Investments")
		var heading := _row(investments)
		_title(heading,"对外投资")
		_button(heading,"全部投资 〉",_tab.bind(Section.INVESTMENTS))
		CompanyLine.portfolio(investments,state.equity,rows,_open_company,true)
	var operations := _card(main,"OperatingLines")
	_title(operations,"货运筹备" if fleet.is_empty() else "货运业务")
	for business: Dictionary in OPERATIONS:
		var row := _row(operations)
		row.name = String(business.id)
		_note(row,business.title,18)
		_button(row,business.title+"资产",_tab.bind(business.assets))
		_button(row,business.title+"航次",_tab.bind(business.voyages))
	_alerts(main,selected)


func _distribution(activity: Activity) -> void:
	var panel := _card(main,"FleetDistribution")
	var total := activity.fleet.size()
	_title(panel,"货船分布    %d 艘" % total)
	var counts := activity.fleet_distribution()
	var places := counts.keys()
	places.sort_custom(func(a: StringName, b: StringName) -> bool: return counts[a] > counts[b])
	for place: StringName in places:
		var row := _row(panel)
		var title: String
		if place == &"@jump":
			title = "跃迁中"
		elif place == &"@rebuild":
			title = "重建中"
		elif place.is_empty():
			title = "位置未知"
		else:
			title = _well_name(place)
		_note(row,title,18)
		var bar := ProgressBar.new()
		var fill := StyleBoxFlat.new()
		fill.bg_color = Color("#76cfba")
		bar.add_theme_stylebox_override("fill",fill)
		bar.show_percentage = false
		bar.max_value = total
		bar.value = counts[place]
		bar.size_flags_horizontal = SIZE_EXPAND_FILL
		bar.size_flags_stretch_ratio = 2
		bar.size_flags_vertical = SIZE_SHRINK_CENTER
		bar.custom_minimum_size.y = 12
		row.add_child(bar)
		_note(row,"%d 艘   %.1f%%" % [counts[place],100.0*counts[place]/total],18).horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT


func _assets(co: CompanyState, activity: Activity) -> void:
	var fleet := activity.fleet
	if asset.is_empty() and not fleet.is_empty():
		_distribution(activity)
	if asset.is_empty() and not activity.stations.is_empty():
		var stations := _card(main,"OperatedStations")
		_title(stations,"运营站点    %d 处" % activity.stations.size())
		for station in activity.stations:
			_note(stations,"%s   /   %s" % [_well_name(state.station_well(station.station_id)),station.display_name],18)
	if not asset.is_empty():
		_button(main,"查看企业全部资产",_choose.bind(selected,Section.ASSETS))
	if not _berth_feedback.is_empty():
		_note(main,_berth_feedback,18)
	var recovery_context := {}
	for ship: ConvoyState in fleet:
		if not asset.is_empty() and asset != ship.id: continue
		var card := _card(main,"Ship_"+str(ship.id).validate_node_name())
		_title(card,ship.title+"  /  "+str(ship.id))
		if not _rebuild_status(card,co,ship,recovery_context):
			_note(card,"%s   ·   %s" % [ship.status,ship.route(state)])
		_note(card,"船长：%s   ·   载量 %d / %d   ·   舰体 %d" % [
			"未分配" if ship.captain.is_empty() else state.equity.title(ship.captain),ship.quantity,ship.capacity,ship.hp],18)
		_button(card,"查看该船航次",_focus_voyages.bind(String(ship.id),-1))
		if co.manager=="player" and ship.phase==ConvoyState.Phase.DOCKED \
				and not state.civil_ops.excluded(ship.id):
			var current_well := state.get_well(ship.well)
			if current_well:
				for station in current_well.stations:
					if station.station_id==ship.station or not station.dockable or not state.market_for(station.station_id): continue
					if not state.civil_ops.permits_berth(state,co.id,station.station_id): continue
					var order := _button(card,"调往 %s · %d Cr" % [station.display_name,service.FARE],
						_order_berth.bind(ship.id,station.station_id))
					order.name = "OrderBerth_"+String(station.station_id).validate_node_name()
	if fleet.is_empty():
		_note(main,"企业尚无货船。由实际经理管理购船和运营。")
	elif not asset.is_empty() and not fleet.any(func(s: ConvoyState) -> bool: return s.id==asset):
		_note(main,"目标货船已不属于当前企业，或当前已不存在。")
	if co.manager != "player" or not asset.is_empty(): return
	CivilianOpsDesk.mount(main,state,co.id)
	var duty := preload("res://scene/ui/component/tablet/app/enterprise/civic_duty_desk.tscn").instantiate() as CivicDutyDesk
	main.add_child(duty)
	duty.bind(state,co.id)
	var purchase := _card(main,"ShipPurchase")
	_title(purchase,"采购与交付")
	_note(purchase,"公司账户 %d Cr · 标准货船价格 %d Cr · 已持有 %d / 3" % [
		state.ledger.cash(co.id),service.PRICE,fleet.size()],18)
	if state.ledger.cash(co.id) < service.PRICE:
		_note(purchase,"余额不足：还需 %d Cr。可以查看报价，但不能完成购买。" % (service.PRICE-state.ledger.cash(co.id)),18)
	var line := _row(purchase)
	var delivery := _effective_delivery()
	var location := "请选择交付井"
	if delivery != &"":
		var w := state.get_well(delivery)
		location = "%s / %s" % [w.display_name,w.station_name]
	_button(line,"选择交付井 · "+location,_show_delivery).name = "OpenDelivery"
	var buy := _button(line,"标准货船 · %d 件 · %s Cr" % [service.CAP,"1,200" if service.PRICE == 1200 else str(service.PRICE)],_purchase.bind(co))
	buy.name = "ConfirmShipPurchase"
	buy.disabled = delivery == &"" or fleet.size()>=3
	if delivery==CivilianSupply.YARD_WELL and not state.supply.can_claim_hull(co.id):
		buy.disabled = true
		_note(purchase,"双潮工程尚待验收，或船体已登记给其他企业。请在双潮转运市场查看工程。",18)


func _order_berth(ship_id: StringName, station_id: StringName) -> void:
	var result := service.order_berth(state,"player",selected,ship_id,station_id)
	_berth_feedback = result.get("reason","")
	_queue()


func _rebuild_status(card: VBoxContainer, co: CompanyState, ship: ConvoyState, context: Dictionary) -> bool:
	var direct_owner: bool = state.equity.owners.get(co.id,{}).has("player")
	if co.manager!="player" and not direct_owner: return false
	var cash := state.ledger.cash(co.id)
	var rebuilding := ship.phase==ConvoyState.Phase.REBUILD
	var latest: Dictionary = {} if ship.history.is_empty() else ship.history.front()
	var recovered_without_cash := (ship.phase==ConvoyState.Phase.DOCKED and not ship.waiting_repair
		and not state.civil_ops.excluded(ship.id) and int(latest.get("trip",-1))==ship.trip and int(latest.get("repair",0))==service.REPAIR
		and cash<service.FARE)
	if not rebuilding and not recovered_without_cash: return false
	var details := VBoxContainer.new()
	details.name = "RecoveryState"
	details.add_theme_constant_override("separation",4)
	card.add_child(details)
	_amount_row(details,"企业账户余额",cash)
	if recovered_without_cash:
		_note(details,"货船已重建；仍缺周转金，不能发货。",18)
		# Same operating reserve as the finance page, computed once when needed.
		if not context.has("reserve"): context.reserve = service.reserve(state,co)
		_amount_row(details,"营运留存参考",int(context.reserve))
		_note(details,ship.route(state),16)
	elif not ship.waiting_repair:
		_amount_row(details,"已扣重建费",service.REPAIR)
		_note(details,"重建中 · 剩余约 %d 模拟秒" % ceili(ship.remaining),18)
	else:
		var shortfall := maxi(0,service.REPAIR-cash)
		_amount_row(details,"重建费",service.REPAIR)
		if shortfall>0: _amount_row(details,"尚缺",shortfall)
		if co.managed and co.manager.is_empty():
			_note(details,"暂无经理，尚未扣款。",18)
		elif shortfall>0:
			_note(details,"经理在任；企业资金不足，尚未扣款。",18)
		else:
			_note(details,"资金与经理条件已满足；等待后台处理，尚未扣款。",18)
	if direct_owner and (recovered_without_cash or (ship.waiting_repair and cash<service.REPAIR)):
		_button(details,"查看账户与补资",_choose.bind(co.id,Section.MONEY))
	return true


func _can_deliver(id: StringName) -> bool:
	if service.has_method("can_deliver_to"): return service.call("can_deliver_to",state,id) == true
	var well := state.get_well(id)
	return well != null and well.primary() != null and well.primary().dockable and state.markets.has(well.station_id)


func _effective_delivery() -> StringName:
	if _delivery_choice != &"": return _delivery_choice if _can_deliver(_delivery_choice) else &""
	if _can_deliver(state.current_well_id): return state.current_well_id
	return &""


func _picker_begin(kind: StringName, title: String) -> void:
	_clear_picker()
	var focus := get_viewport().gui_get_focus_owner()
	_picker_return = get_path_to(focus) if focus and is_ancestor_of(focus) else NodePath()
	_picker_kind = kind
	var bar := _row(_picker_host)
	_title(bar,title)
	_button(bar,"〈 返回",_close_picker)
	_refresh()


func _show_delivery() -> void:
	_picker_begin(&"delivery","选择货船交付井")
	var picker := EnterpriseDeliveryPicker.new()
	picker.name = "DeliveryPicker"
	picker.setup(state,_effective_delivery())
	picker.destination_selected.connect(
		func(id: StringName) -> void:
			_delivery_choice = id
			_close_picker()
	)
	_picker_host.add_child(picker)
	_focus_picker(picker.rows,picker.search)


func _clear_picker() -> void:
	if not is_instance_valid(_picker_host): return
	for child in _picker_host.get_children():
		_picker_host.remove_child(child)
		child.queue_free()
	_picker_host.hide()
	_picker_kind = &""


func _close_picker() -> void:
	var focus := _picker_return
	_clear_picker()
	_refresh()
	var previous := get_node_or_null(focus) as Control if not focus.is_empty() else null
	if previous and previous.is_visible_in_tree(): previous.grab_focus()


func _focus_voyages(vessel: String, trip: int) -> void:
	section = Section.VOYAGES
	asset = vessel
	trip_target = trip
	voyage_page = 0
	voyage_filter = 0
	_voyage_query = ""
	_refresh()


func _filter_voyages(kind: int) -> void:
	voyage_filter = kind
	voyage_page = 0
	_render_voyage_rows()


func _step_voyages(step: int) -> void:
	voyage_page += step
	_render_voyage_rows()
	for button in _voyage_rows.find_children("*","Button",true,false):
		if not button.disabled:
			button.grab_focus()
			break


func _on_voyage(ship: ConvoyState) -> bool:
	return Voyages.on_voyage(ship)


func _voyages(_co: CompanyState) -> void:
	if not asset.is_empty():
		_button(main,"查看全部航次",_choose.bind(selected,Section.VOYAGES))
	if trip_target < 0:
		var bar := _row(main)
		var input := LineEdit.new()
		input.name = "VoyageSearch"
		input.placeholder_text = "搜索船名／船号、航线或货物"
		input.size_flags_horizontal = SIZE_EXPAND_FILL
		input.text = _voyage_query
		bar.add_child(input)
		input.text_changed.connect(func(q: String) -> void:
			_voyage_query = q
			voyage_page = 0
			_render_voyage_rows()
		)
		var filters := OptionButton.new()
		filters.name = "VoyageFilter"
		for choice in ["全部航次","仅进行中","仅历史"]: filters.add_item(choice)
		filters.select(voyage_filter)
		filters.item_selected.connect(_filter_voyages)
		bar.add_child(filters)
	_voyage_rows = VBoxContainer.new()
	_voyage_rows.name = "VoyageRows"
	_voyage_rows.add_theme_constant_override("separation",8)
	main.add_child(_voyage_rows)
	_render_voyage_rows()


func _render_voyage_rows() -> void:
	for child in _voyage_rows.get_children():
		_voyage_rows.remove_child(child)
		child.queue_free()
	if trip_target >= 0 and asset.is_empty():
		_note(_voyage_rows,"航次号须配合船舶定位。可用筛选器查阅全部航次。")
		return
	var found := Voyages.collect(service.assets(state,selected), asset)
	var in_flight: Array[Dictionary] = found.in_flight
	var history: Array[Dictionary] = found.history
	if trip_target >= 0:
		var located := Voyages.locate(history, in_flight, trip_target)
		if not located.is_empty():
			_voyage_card(located,true)
		else:
			_note(_voyage_rows,"该航次不再可查；可返回全部航次查看当前记录。")
		return
	var rows := Voyages.rows(history, in_flight, voyage_filter, _voyage_query, state.commodities, _well_names())
	if rows.is_empty():
		_note(_voyage_rows,"没有符合筛选条件的航次。")
		return
	var pages := ceili(rows.size()/float(PAGE_LENGTH))
	voyage_page = clampi(voyage_page,0,pages-1)
	if pages > 1: _pages(_row(_voyage_rows),voyage_page,pages,rows.size(),_step_voyages)
	for item: Dictionary in rows.slice(voyage_page*PAGE_LENGTH,(voyage_page+1)*PAGE_LENGTH):
		_voyage_card(item)

func _well_name(id: StringName) -> String:
	var well := state.get_well(id)
	return well.display_name if well else String(id)


func _well_names() -> Dictionary:
	var names := {}
	for well: GravityWellDef in state.wells.values():
		names[well.well_id] = well.display_name
	return names


func _voyage_card(item: Dictionary, highlighted := false) -> void:
	var ship: ConvoyState = item.ship
	var card := _card(_voyage_rows,"Voyage_%s_%d" % [ship.id,item.trip])
	var title := _title(card,("相关航次 · " if highlighted else "")+"#%d  /  %s" % [item.trip,ship.title])
	if highlighted: title.modulate = Color("#efbb69")
	if item.has("entry"):
		var trip: Dictionary = item.entry
		var commodity: CommodityDef = state.commodities.get(trip.item)
		_note(card,"%s → %s · %s · %s ×%d" % [
			_well_name(trip.from),_well_name(trip.to),"未交付" if trip.get("denied",false) else ("全损" if trip.loss else "已结算"),
			commodity.display_name if commodity else "空载",trip.qty])
		var data: Dictionary = trip.get("receipt",{})
		if not data.is_empty():
			var receipt := preload("res://scene/ui/component/tablet/app/governance/sale_receipt.tscn").instantiate() as RegionalReceiptPanel
			card.add_child(receipt)
			var holder: WellFactionDef = state.factions.get(data.holder)
			receipt.bind(data,holder.display_name if holder else (state.equity.title(data.holder) if not str(data.holder).is_empty() else ""))
			receipt.region_requested.connect(func(id: StringName): navigate.emit(&"governance",id,"",0))
			var forecast: Dictionary = trip.get("forecast",{})
			_note(card,"发航预计毛额 %s、税款 %s" % [GovernanceMoney.amount(forecast.get("gross",0)),GovernanceMoney.amount(forecast.get("tax",0))],18)
		_amount_row(card,"采购", -int(trip.cost))
		_amount_row(card,"航费", -int(trip.fee))
		if trip.repair: _amount_row(card,"重建", -int(trip.repair))
		_amount_row(card,"实际利润", int(trip.net))
	else:
		_note(card,"进行中 · "+ship.route(state))
		_note(card,"采购 %d + 已记航费 %d Cr · 尚未结算" % [ship.cost,ship.fee],18)
		if ship.contract==CivilianSupply.CONTRACT_ID:
			var ref := "%s/%d" % [ship.id,ship.trip]
			if state.supply.has_active_manifest(state,ref):
				_note(card,"已承接公共采购 · 尚未验收",18)
				var co := service.company(state,ship.company)
				if co and co.manager=="player":
					_button(card,"撤回公共订单",_confirm.bind("公开撤回将损害本公司履约信誉；继续？",
						service.withdraw_public_contract.bind(state,"player",co.id,ship.id,ship.trip)))
			else:
				_note(card,"原公共订单失效 · 货物仍随船，未按该订单结算",18)


func _people(co: CompanyState) -> void:
	var roles := _card(main,"RoleRoster")
	_title(roles,"在任经理")
	var manager_title := state.equity.title(co.manager) if not co.manager.is_empty() else "暂缺经理"
	_note(roles,manager_title+" · "+("本人亲管" if co.manager=="player" else "受托经营"),18)
	_title(roles,"舰船岗位")
	var fleet := service.assets(state,selected)
	if fleet.is_empty(): _note(roles,"目前无舰船岗位。",18)
	for ship: ConvoyState in fleet:
		_note(roles,"%s · %s" % [ship.title,"船长未分配" if ship.captain.is_empty() else "船长 "+state.equity.title(ship.captain)],18)
	_note(roles,"经理任免须由股东会表决。",18)
	_button(roles,"前往股东会",_choose.bind(selected,Section.MEETINGS)).name = "OpenShareholderMeeting"
	if not _proposal_proposer(co).is_empty():
		_button(roles,"发起经理任免议案",_show_manager_picker).name = "OpenManagerPicker"


func _show_manager_picker() -> void:
	_picker_begin(&"manager","经理候选人")
	var panel := VBoxContainer.new()
	panel.name = "ManagerPicker"
	panel.size_flags_vertical = SIZE_EXPAND_FILL
	_picker_host.add_child(panel)
	var filters := _row(panel)
	var input := LineEdit.new()
	input.name = "ManagerSearch"
	input.placeholder_text = "搜索姓名、身份或 ID"
	input.size_flags_horizontal = SIZE_EXPAND_FILL
	input.text = _manager_query
	filters.add_child(input)
	var kind := OptionButton.new()
	kind.name = "ManagerFilter"
	for label in ["全部候选","仅可委托","仅有职位冲突"]:
		kind.add_item(label)
	kind.select(_manager_filter)
	filters.add_child(kind)
	_manager_pager = _row(panel)
	_manager_pager.name = "ManagerPager"
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = SIZE_EXPAND_FILL
	scroll.follow_focus = true
	panel.add_child(scroll)
	_manager_rows = VBoxContainer.new()
	_manager_rows.name = "ManagerRows"
	_manager_rows.size_flags_horizontal = SIZE_EXPAND_FILL
	scroll.add_child(_manager_rows)
	input.text_changed.connect(func(q: String) -> void:
		_manager_query = q
		_manager_page = 0
		_render_manager_rows()
	)
	kind.item_selected.connect(func(index: int) -> void:
		_manager_filter = index
		_manager_page = 0
		_render_manager_rows()
	)
	_render_manager_rows()
	_focus_picker(_manager_rows,input)


func _manager_conflict(candidate: PersonState, co: CompanyState) -> String:
	if co.manager == candidate.id: return "已在本企业任职"
	if candidate.id == "player": return ""
	if not candidate.employer.is_empty(): return "已任职于 "+state.equity.title(candidate.employer)
	if candidate.job != "待聘": return "当前岗位："+candidate.job
	return ""


func _render_manager_rows() -> void:
	var focused := get_viewport().gui_get_focus_owner()
	var path := _manager_rows.get_path_to(focused) if focused and _manager_rows.is_ancestor_of(focused) else NodePath()
	for box in [_manager_rows,_manager_pager]:
		for child in box.get_children():
			box.remove_child(child)
			child.queue_free()
	var co := service.company(state,selected)
	if not co: return
	var ids := service.manager_roster(state)
	if not ids.has("player"):
		ids.append("player")
	var visible: Array[PersonState] = []
	var query := _manager_query.strip_edges()
	for id in ids:
		var person: PersonState = state.people.get(id)
		if not person: continue
		var conflict := _manager_conflict(person,co)
		if (_manager_filter == 1 and not conflict.is_empty()) or (_manager_filter == 2 and conflict.is_empty()): continue
		if not query.is_empty() and not (person.title+" "+person.id+" "+person.job+" "+conflict).containsn(query): continue
		visible.append(person)
	var pages := maxi(1,ceili(visible.size()/float(MANAGER_PAGE_LENGTH)))
	_manager_page = clampi(_manager_page,0,pages-1)
	_pages(_manager_pager,_manager_page,pages,visible.size(),_step_manager)
	for person: PersonState in visible.slice(_manager_page*MANAGER_PAGE_LENGTH,(_manager_page+1)*MANAGER_PAGE_LENGTH):
		var row := _row(_manager_rows)
		row.name = "Candidate_"+person.id.validate_node_name()
		var conflict := _manager_conflict(person,co)
		_note(row,"%s · 风险偏好 %d · %s" % [person.title,person.risk,"可提名" if conflict.is_empty() else conflict],18)
		var action := _button(row,"提名",_confirm_manager.bind(person.id,"提名 "+person.title+" 为企业经理"))
		action.name = "Appoint"
		action.disabled = not conflict.is_empty() or _proposal_proposer(co).is_empty()
	if visible.is_empty(): _note(_manager_rows,"没有符合条件的候选人。",18)
	if not path.is_empty():
		var replacement := _manager_rows.get_node_or_null(path) as Button
		if replacement and not replacement.disabled: replacement.grab_focus()
		else: (_picker_host.find_child("ManagerSearch",true,false) as LineEdit).grab_focus()


func _step_manager(step: int) -> void:
	_manager_page += step
	_render_manager_rows()
	for b: Node in _manager_pager.get_children():
		if b is Button and not b.disabled:
			b.grab_focus()
			break


func _confirm_manager(id: String, prompt: String) -> void:
	var co := service.company(state,selected)
	if not co or _proposal_proposer(co).is_empty(): return
	var person: PersonState = state.people.get(id)
	if not person: return
	var policy_index := 0 if person.risk < 35 else (2 if person.risk > 65 else 1)
	_confirm(prompt+" · 提交后由股东会表决 · 经营方针："+service.POLICIES[co.policy if id=="player" else policy_index],_propose_manager.bind(selected,id))


func _proposal_proposer(co: CompanyState) -> StringName:
	var owners: Dictionary = state.equity.owners.get(co.id,{})
	if float(owners.get("player",0.0)) > 0.0:
		return &"player"
	var holders := owners.keys()
	holders.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	for holder in holders:
		if float(owners[holder]) > 0.0 and state.corporate_governance.player_can_instruct(state,StringName(holder)):
			return StringName(holder)
	return &""


func _propose_manager(company: String, person: String) -> Dictionary:
	var co := service.company(state,company)
	if co == null: return {"ok":false,"reason":"企业不存在"}
	var result := state.corporate_governance.propose_manager(
		state,StringName(company),_proposal_proposer(co),StringName(person))
	if not result.ok: return result
	result = _commit_sole_owner(result.proposal)
	_clear_picker()
	section = Section.MEETINGS
	state.tablet.messages.sync(state)
	return result


func _commit_sole_owner(proposal: CompanyProposal) -> Dictionary:
	if proposal == null or not proposal.is_open() or proposal.eligible.size() != 1:
		return {"ok":true,"reason":"议案已提交"}
	var holder := StringName(proposal.eligible.keys()[0])
	if not state.corporate_governance.player_can_instruct(state,holder):
		return {"ok":true,"reason":"议案已提交"}
	return state.corporate_governance.cast_vote(state,proposal.id,holder,CompanyProposal.Vote.YES)


func _meeting_label(parent: Control, value: String, color: Color = MEETING_PALE, pixels: int = 18) -> Label:
	var label := Label.new()
	label.text = value
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.size_flags_horizontal = SIZE_EXPAND_FILL
	label.add_theme_font_size_override("font_size", pixels)
	label.add_theme_color_override("font_color", color)
	parent.add_child(label)
	return label


func _meeting_badge(parent: Control, value: String, tint: Color) -> Label:
	var label := Label.new()
	label.text = value
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.size_flags_horizontal = SIZE_SHRINK_BEGIN
	label.size_flags_vertical = SIZE_SHRINK_CENTER
	label.add_theme_font_size_override("font_size", 16)
	label.add_theme_color_override("font_color", tint)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(tint.r,tint.g,tint.b,0.14)
	style.border_color = Color(tint.r,tint.g,tint.b,0.55)
	style.set_border_width_all(1)
	style.set_corner_radius_all(8)
	style.set_content_margin(SIDE_LEFT,8.0)
	style.set_content_margin(SIDE_RIGHT,8.0)
	style.set_content_margin(SIDE_TOP,2.0)
	style.set_content_margin(SIDE_BOTTOM,2.0)
	label.add_theme_stylebox_override("normal",style)
	parent.add_child(label)
	return label


func _meeting_proposal_subject(proposal: CompanyProposal) -> String:
	return Meeting.proposal_subject(proposal, state)


func _meeting_proposal_short(proposal: CompanyProposal) -> String:
	return Meeting.proposal_short(proposal, state)


func _meeting_status_color(proposal: CompanyProposal) -> Color:
	return Meeting.status_color(proposal)


func _meeting_rule_label(proposal: CompanyProposal) -> String:
	return Meeting.rule_label(proposal)


func _meeting_select(proposal_id: int) -> void:
	_meeting_focus_id = proposal_id
	_refresh()


func _meeting(co: CompanyState) -> void:
	var header := _card(main,"ShareholderMeeting")
	var heading := _row(header)
	var title := _title(heading,"股东会")
	title.size_flags_horizontal = SIZE_EXPAND_FILL
	_meeting_badge(heading,"按登记日股权计票",MEETING_PALE)
	var rules := HFlowContainer.new()
	rules.name = "MeetingRules"
	rules.add_theme_constant_override("h_separation",8)
	rules.add_theme_constant_override("v_separation",6)
	header.add_child(rules)
	_meeting_badge(rules,"一股一票",MEETING_MINT)
	_meeting_badge(rules,"普通议案超过 50%",MEETING_GOLD)
	_meeting_badge(rules,"重大议案至少三分之二",MEETING_PALE)
	_meeting_label(header,"达到不可逆结果立即结算；截止时未投按弃权。",MEETING_PALE,16)
	var current := _row(header)
	var current_caption := _meeting_label(current,"现任经理",MEETING_PALE,16)
	current_caption.size_flags_horizontal = SIZE_SHRINK_BEGIN
	current_caption.autowrap_mode = TextServer.AUTOWRAP_OFF
	var seat_text := OrganizationAccess.title(state,co.manager) if not co.manager.is_empty() else "空缺"
	if not co.managed:
		seat_text = "未委托经营"
	_meeting_badge(current,seat_text,MEETING_GOLD)

	var active := state.corporate_governance.active_for(state,co.id)
	var agenda_heading := _row(main)
	var agenda_title := _title(agenda_heading,"待决议程")
	agenda_title.size_flags_horizontal = SIZE_EXPAND_FILL
	_meeting_badge(agenda_heading,"%d 项" % active.size(),MEETING_GOLD)
	if active.is_empty():
		_meeting_label(main,"暂无进行中的议案。",MEETING_PALE,18)
		_meeting_focus_id = 0
	else:
		var selected: CompanyProposal = active[0]
		for proposal in active:
			if proposal.id == _meeting_focus_id:
				selected = proposal
				break
		_meeting_focus_id = selected.id
		if active.size() > 1:
			var agenda := VBoxContainer.new()
			agenda.name = "ProposalAgenda"
			agenda.size_flags_horizontal = SIZE_EXPAND_FILL
			agenda.add_theme_constant_override("separation",6)
			if active.size() > 4:
				var scroller := ScrollContainer.new()
				scroller.name = "ProposalAgendaScroll"
				scroller.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
				scroller.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
				scroller.custom_minimum_size.y = 4 * 48
				scroller.size_flags_horizontal = SIZE_EXPAND_FILL
				scroller.size_flags_vertical = SIZE_SHRINK_BEGIN
				scroller.add_child(agenda)
				main.add_child(scroller)
			else:
				main.add_child(agenda)
			for proposal in active:
				var tab := _button(agenda,"#%04d   %s   ·   %s 截止" % [
					proposal.id,_meeting_proposal_short(proposal),GameCalendar.short_label(proposal.deadline_cycle)],
					_meeting_select.bind(proposal.id))
				tab.name = "AgendaProposal_%04d" % proposal.id
				tab.theme_type_variation = &"Active" if proposal.id == _meeting_focus_id else &""
				tab.add_theme_font_size_override("font_size",18)
				tab.custom_minimum_size.y = 36
				tab.size_flags_horizontal = SIZE_EXPAND_FILL
		_meeting_proposal(selected)

	_meeting_actions(co,active)
	_meeting_register(co)
	_meeting_history(co)


func _slot_busy(co: CompanyState, slot: StringName) -> bool:
	return state.corporate_governance.slot_busy(state, co.id, slot)


func _meeting_actions(co: CompanyState, _active: Array[CompanyProposal]) -> void:
	var card := _card(main,"ShareholderActions")
	var heading := _row(card)
	_title(heading,"发起议案")
	_meeting_badge(heading,"经理任免与合并各占 1 个槽位",MEETING_PALE)
	var can_propose := not _proposal_proposer(co).is_empty()
	if not can_propose:
		_meeting_label(card,"只有登记股东可以发起议案。",MEETING_GOLD,16)
	elif co.managed:
		_meeting_label(card,"不同事项可同时存在，并在待决议程中切换。",MEETING_PALE,16)
	else:
		_meeting_label(card,"未委托经营的公司没有在任经理，股东会只处理合并议案。",MEETING_PALE,16)
	var actions := _row(card)
	if co.managed:
		var open := _button(actions,"发起经理任命议案",_show_manager_picker)
		open.name = "OpenManagerPicker"
		open.disabled = not can_propose or _slot_busy(co,&"manager")
		open.theme_type_variation = &"Active" if not open.disabled else &""
		if not co.manager.is_empty():
			var dismiss := _button(actions,"发起罢免经理议案",_ask_dismissal.bind(co))
			dismiss.name = "OpenDismissal"
			dismiss.disabled = not can_propose or _slot_busy(co,&"manager")
	var merge := _button(actions,"发起合并议案",_show_merger_picker.bind(co))
	merge.name = "OpenMergerPicker"
	merge.disabled = not can_propose or _slot_busy(co,&"merger")
	merge.theme_type_variation = &"Active" if not merge.disabled else &""


## 合并候选：双方净资产、折股比例与承继清单在提交前预览；最终折股比例以执行时净资产重算。
func _show_merger_picker(co: CompanyState) -> void:
	_picker_begin(&"merger","企业合并 · 选择对方公司")
	var panel := VBoxContainer.new()
	panel.name = "MergerPicker"
	panel.size_flags_vertical = SIZE_EXPAND_FILL
	panel.add_theme_constant_override("separation",6)
	_picker_host.add_child(panel)
	_meeting_label(panel,"按双方净资产（账面现金 + 在营货船标准价）自动折股；双方股东会各需至少三分之二赞成，通过后于下一周期边界生效。",MEETING_PALE,16)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = SIZE_EXPAND_FILL
	scroll.follow_focus = true
	panel.add_child(scroll)
	var rows := VBoxContainer.new()
	rows.name = "MergerRows"
	rows.size_flags_horizontal = SIZE_EXPAND_FILL
	rows.add_theme_constant_override("separation",8)
	scroll.add_child(rows)
	var ids: Array[String] = []
	for id in state.equity.companies:
		if String(id) != String(co.id) and service.active(state,id) != null:
			ids.append(String(id))
	ids.sort_custom(func(a: String, b: String) -> bool:
		var left := state.equity.title(StringName(a))
		var right := state.equity.title(StringName(b))
		return left < right if left != right else a < b)
	var first: Button
	for id in ids:
		var other := service.active(state,id)
		if other == null or other == co:
			continue
		for absorb: bool in [true, false]:
			var acquirer := StringName(co.id) if absorb else StringName(id)
			var target := StringName(id) if absorb else StringName(co.id)
			var verdict := state.merger.check(state,acquirer,target)
			var row := _row(rows)
			row.name = ("Absorb_" if absorb else "Into_") + id.validate_node_name()
			var label := ("吸收 %s" if absorb else "并入 %s") % other.title
			var cell := _meeting_label(row,label+"   ·   净资产 "+TabletReceipt.credits(state.merger.net_assets(state,StringName(id))),
				MEETING_INK if verdict.ok else MEETING_MUTED,18)
			cell.size_flags_horizontal = SIZE_EXPAND_FILL
			if not verdict.ok:
				var why := _meeting_label(row,verdict.reason,MEETING_MUTED,16)
				why.size_flags_horizontal = SIZE_EXPAND_FILL
			var action := _button(row,"预览",_preview_merger.bind(acquirer,target))
			action.name = "PreviewMerger"
			action.disabled = not verdict.ok
			if verdict.ok and first == null:
				first = action
	if first != null:
		first.grab_focus()
	else:
		var back := _picker_host.find_child("〈 返回",true,false) as Button
		if back: back.grab_focus()


func _preview_merger(acquirer: StringName, target: StringName) -> void:
	var plan := state.merger.preview(state, acquirer, target)
	if not plan.ok:
		feedback.text = plan.reason
		_refresh()
		return
	var left := service.active(state,String(acquirer))
	var right := service.active(state,String(target))
	var rows: Array = [
		{"label": "%s 净资产" % left.title, "value": TabletReceipt.credits(plan.acquirer_assets)},
		{"label": "%s 净资产" % right.title, "value": TabletReceipt.credits(plan.target_assets)},
	]
	if is_inf(float(plan.ratio)):
		rows.append({"rule": true, "label": "折股", "detail": CompanyMergerService.ratio_text(float(plan.ratio)),
			"value": "—", "hero": true})
	else:
		rows.append({"rule": true, "label": "折股比例", "detail": "每 1 股 %s 换 %.4f 股 %s" % [right.title, float(plan.ratio), left.title],
			"value": "%.4f : 1" % float(plan.ratio), "hero": true})
	for item: Dictionary in plan.holders:
		if float(item.after) <= 0.0:
			continue
		var before := PackedStringArray()
		if float(item.acquirer) > 0.0:
			before.append("%s %.2f%%" % [left.title, float(item.acquirer) / 100.0])
		if float(item.target) > 0.0:
			before.append("%s %.2f%%" % [right.title, float(item.target) / 100.0])
		rows.append({
			"label": OrganizationAccess.title(state,item.holder),
			"detail": " + ".join(before) if not before.is_empty() else "仅对方股东",
			"value": "%.2f%%" % (float(item.after) / 100.0),
		})
	_confirm("提交 %s 与 %s 的合并议案？" % [left.title, right.title], _propose_merger.bind(acquirer, target), {
		"kicker": "提交股东会",
		"lead": "双方各自表决，均需至少三分之二赞成；任一方否决则协议作废。承继与承接：%s" % "；".join(PackedStringArray(plan.inherited)),
		"rows": rows,
	})


func _propose_merger(acquirer: StringName, target: StringName) -> Dictionary:
	var result := state.merger.propose(state, acquirer, target)
	if not result.ok:
		return result
	_clear_picker()
	state.tablet.messages.sync(state)
	# 当前看的是被并入方时切到吸收方，双方议案都能在议程里看到。
	if selected == String(target):
		_choose(String(acquirer), Section.MEETINGS)
	return result


func _meeting_table_header(parent: Control) -> void:
	var header := _row(parent)
	var name := _meeting_label(header,"股东",MEETING_MUTED,16)
	name.size_flags_horizontal = SIZE_EXPAND_FILL
	var share := _meeting_label(header,"表决权",MEETING_MUTED,16)
	share.custom_minimum_size.x = 90
	share.size_flags_horizontal = SIZE_SHRINK_END
	share.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	var state_cell := _meeting_label(header,"投票",MEETING_MUTED,16)
	state_cell.custom_minimum_size.x = 100
	state_cell.size_flags_horizontal = SIZE_SHRINK_END
	state_cell.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var action := _meeting_label(header,"操作",MEETING_MUTED,16)
	action.custom_minimum_size.x = 236
	action.size_flags_horizontal = SIZE_SHRINK_END
	action.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT


func _meeting_vote_button(parent: Control, value: String, tint: Color, action: Callable) -> Button:
	var button := Button.new()
	button.text = value
	button.name = value.validate_node_name()
	button.custom_minimum_size = Vector2(64,34)
	button.add_theme_font_size_override("font_size",16)
	button.add_theme_color_override("font_color",tint)
	button.add_theme_color_override("font_hover_color",MEETING_INK)
	button.add_theme_color_override("font_pressed_color",MEETING_INK)
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	for state_name in ["normal","hover","pressed"]:
		var style := StyleBoxFlat.new()
		style.bg_color = Color(tint.r,tint.g,tint.b,0.12 if state_name == "normal" else 0.24)
		style.border_color = Color(tint.r,tint.g,tint.b,0.55)
		style.set_border_width_all(1)
		style.set_corner_radius_all(6)
		style.set_content_margin(SIDE_LEFT,6.0)
		style.set_content_margin(SIDE_RIGHT,6.0)
		button.add_theme_stylebox_override(state_name,style)
	button.pressed.connect(action)
	parent.add_child(button)
	return button


func _proposal_voter_label(proposal: CompanyProposal, holder: StringName) -> String:
	if proposal.no_representative.has(holder):
		return "无表决代表"
	if not proposal.ballots.has(holder):
		return "未投票"
	match int(proposal.ballots[holder]):
		CompanyProposal.Vote.YES:
			return "赞成"
		CompanyProposal.Vote.NO:
			return "反对"
		CompanyProposal.Vote.ABSTAIN:
			return "主动弃权"
		CompanyProposal.Vote.UNREACHED:
			return "未及投票"
		CompanyProposal.Vote.UNVOTED:
			return "逾期未投"
	return "未知"


func _proposal_voter_color(proposal: CompanyProposal, holder: StringName) -> Color:
	if proposal.no_representative.has(holder) or not proposal.ballots.has(holder):
		return MEETING_MUTED
	match int(proposal.ballots[holder]):
		CompanyProposal.Vote.YES:
			return MEETING_MINT
		CompanyProposal.Vote.NO:
			return MEETING_NO
		CompanyProposal.Vote.ABSTAIN:
			return MEETING_GOLD
	return MEETING_MUTED


func _meeting_proposal(proposal: CompanyProposal) -> void:
	var card := _card(main,"Proposal_%04d" % proposal.id,_meeting_status_color(proposal))
	var top := _row(card)
	var title := _meeting_label(top,"第 %04d 号 · %s" % [proposal.id,_meeting_proposal_subject(proposal)],
		MEETING_INK,24)
	title.size_flags_horizontal = SIZE_EXPAND_FILL
	_meeting_badge(top,proposal.status_label(),_meeting_status_color(proposal))
	_meeting_badge(top,_meeting_rule_label(proposal),MEETING_PALE)
	_meeting_label(card,"提案人 %s   ·   %s 提出   ·   %s 截止" % [
		OrganizationAccess.title(state,proposal.proposer),
		GameCalendar.short_label(proposal.created_cycle),GameCalendar.short_label(proposal.deadline_cycle)],
		MEETING_PALE,16)
	_proposal_tally(card,proposal)
	card.add_child(HSeparator.new())
	_meeting_table_header(card)
	var all_holders := proposal.eligible.keys()
	all_holders.sort_custom(func(a: Variant, b: Variant) -> bool:
		var left := float(proposal.eligible[a])
		var right := float(proposal.eligible[b])
		return left > right if left != right else String(a) < String(b))
	for holder: StringName in all_holders:
		var row := _row(card)
		row.name = "Voter_" + String(holder)
		var weight := float(proposal.eligible[holder])
		var can_cast := (
			proposal.is_open()
			and not proposal.no_representative.has(holder)
			and state.corporate_governance.player_can_instruct(state,holder)
		)
		var name_box := HBoxContainer.new()
		name_box.size_flags_horizontal = SIZE_EXPAND_FILL
		name_box.add_theme_constant_override("separation",6)
		row.add_child(name_box)
		var name_label := _meeting_label(name_box,OrganizationAccess.title(state,holder),
			MEETING_MINT if can_cast else MEETING_INK,18)
		name_label.size_flags_horizontal = SIZE_SHRINK_BEGIN
		name_label.autowrap_mode = TextServer.AUTOWRAP_OFF
		if can_cast:
			_meeting_badge(name_box,"你",MEETING_MINT)
		var share := _meeting_label(row,"%.2f%%" % (weight / 100.0),MEETING_PALE,18)
		share.custom_minimum_size.x = 90
		share.size_flags_horizontal = SIZE_SHRINK_END
		share.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		var state_label := _meeting_badge(row,_proposal_voter_label(proposal,holder),
			_proposal_voter_color(proposal,holder))
		state_label.custom_minimum_size.x = 100
		state_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		if proposal.ballot_reasons.has(holder):
			state_label.tooltip_text = "投票理由：" + String(proposal.ballot_reasons[holder])
		if can_cast and not proposal.ballots.has(holder):
			var action_box := HBoxContainer.new()
			action_box.custom_minimum_size.x = 236
			action_box.alignment = BoxContainer.ALIGNMENT_END
			action_box.add_theme_constant_override("separation",6)
			row.add_child(action_box)
			var yes := _meeting_vote_button(action_box,"赞成",MEETING_MINT,
				_meeting_vote.bind(proposal.id,holder,CompanyProposal.Vote.YES))
			yes.name = "VoteYes_" + String(holder).validate_node_name()
			var no := _meeting_vote_button(action_box,"反对",MEETING_NO,
				_meeting_vote.bind(proposal.id,holder,CompanyProposal.Vote.NO))
			no.name = "VoteNo_" + String(holder).validate_node_name()
			var abstain := _meeting_vote_button(action_box,"弃权",MEETING_GOLD,
				_meeting_vote.bind(proposal.id,holder,CompanyProposal.Vote.ABSTAIN))
			abstain.name = "VoteAbstain_" + String(holder).validate_node_name()
		else:
			var spacer := Control.new()
			spacer.custom_minimum_size.x = 236
			row.add_child(spacer)
	if not proposal.is_open():
		_meeting_label(card,"决议 %s · %s" % [proposal.status_label(),proposal.reason],
			_meeting_status_color(proposal),18)
	elif state.corporate_governance.player_pending_weight(state,proposal) > 0.0:
		_meeting_label(card,"你还有可投表决权，已投出的票不能撤回。",MEETING_GOLD,16)


func _meeting_vote_parts(votes: Dictionary) -> Array[Dictionary]:
	return Meeting.vote_parts(votes)


func _meeting_stat(parent: Control, value: String, caption: String, color: Color) -> void:
	var box := VBoxContainer.new()
	box.size_flags_horizontal = SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation",0)
	parent.add_child(box)
	_meeting_label(box,value,color,24)
	_meeting_label(box,caption,MEETING_PALE,16)


func _proposal_tally(parent: Control, proposal: CompanyProposal) -> void:
	var parts := _meeting_vote_parts(proposal.tally())
	var bar := HBoxContainer.new()
	bar.name = "VoteBar"
	bar.custom_minimum_size.y = 14
	bar.add_theme_constant_override("separation",2)
	for part in parts:
		if float(part.value) <= 0.0:
			continue
		var segment := PanelContainer.new()
		var style := StyleBoxFlat.new()
		style.bg_color = part.color
		style.set_corner_radius_all(3)
		segment.add_theme_stylebox_override("panel",style)
		segment.mouse_filter = Control.MOUSE_FILTER_IGNORE
		segment.size_flags_horizontal = SIZE_EXPAND_FILL
		segment.size_flags_stretch_ratio = maxf(0.01,float(part.value))
		segment.custom_minimum_size.y = 14
		bar.add_child(segment)
	parent.add_child(bar)
	var stats := HBoxContainer.new()
	stats.name = "VoteStats"
	stats.add_theme_constant_override("separation",12)
	for part in parts:
		if float(part.value) <= 0.0 and part.label not in ["赞成","反对","主动弃权"]:
			continue
		_meeting_stat(stats,"%.2f%%" % (float(part.value) / 100.0),part.label,part.color)
	parent.add_child(stats)


func _meeting_register(co: CompanyState) -> void:
	var card := _card(main,"ShareholderRegister")
	var heading := _row(card)
	var title := _title(heading,"股东名册")
	title.size_flags_horizontal = SIZE_EXPAND_FILL
	var owners: Dictionary = state.equity.owners.get(co.id,{})
	_meeting_badge(heading,"%d 名" % owners.size(),MEETING_PALE)
	var columns := _row(card)
	var name_column := _meeting_label(columns,"股东",MEETING_MUTED,16)
	name_column.size_flags_horizontal = SIZE_EXPAND_FILL
	var share_column := _meeting_label(columns,"持股",MEETING_MUTED,16)
	share_column.custom_minimum_size.x = 90
	share_column.size_flags_horizontal = SIZE_SHRINK_END
	share_column.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	var role_column := _meeting_label(columns,"表决代表",MEETING_MUTED,16)
	role_column.custom_minimum_size.x = 130
	role_column.size_flags_horizontal = SIZE_SHRINK_END
	var holders := owners.keys()
	holders.sort_custom(func(a: Variant, b: Variant) -> bool:
		var left := float(owners[a])
		var right := float(owners[b])
		return left > right if left != right else String(a) < String(b))
	for holder in holders:
		if float(owners[holder]) <= 0.0:
			continue
		var row := _row(card)
		var can_cast := state.corporate_governance.player_can_instruct(state,StringName(holder))
		var name_box := HBoxContainer.new()
		name_box.size_flags_horizontal = SIZE_EXPAND_FILL
		name_box.add_theme_constant_override("separation",6)
		row.add_child(name_box)
		var name := _meeting_label(name_box,OrganizationAccess.title(state,StringName(holder)),
			MEETING_INK,18)
		name.size_flags_horizontal = SIZE_SHRINK_BEGIN
		name.autowrap_mode = TextServer.AUTOWRAP_OFF
		if StringName(co.manager) == StringName(holder):
			_meeting_badge(name_box,"经理",MEETING_GOLD)
		var share := _meeting_label(row,"%.2f%%" % (float(owners[holder]) / 100.0),MEETING_PALE,18)
		share.custom_minimum_size.x = 90
		share.size_flags_horizontal = SIZE_SHRINK_END
		share.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		var role_box := HBoxContainer.new()
		role_box.custom_minimum_size.x = 130
		row.add_child(role_box)
		var has_representative := not state.corporate_governance.representative_actor(state,holder).is_empty()
		_meeting_badge(role_box,
			"由你表决" if can_cast else ("其他股东" if has_representative else "无表决代表"),
			MEETING_MINT if can_cast else (MEETING_PALE if has_representative else MEETING_MUTED))


func _meeting_history(co: CompanyState) -> void:
	var history := state.corporate_governance.history_for(co.id)
	if history.is_empty():
		return
	var card := _card(main,"ShareholderHistory")
	var heading := _row(card)
	var title := _title(heading,"历史决议")
	title.size_flags_horizontal = SIZE_EXPAND_FILL
	_meeting_badge(heading,"%d 项" % history.size(),MEETING_PALE)
	var first := true
	for proposal in history:
		if not first:
			card.add_child(HSeparator.new())
		first = false
		var row := _row(card)
		var title_text := _meeting_label(row,"#%04d  %s" % [proposal.id,_meeting_proposal_subject(proposal)],
			MEETING_INK,18)
		title_text.size_flags_horizontal = SIZE_EXPAND_FILL
		_meeting_badge(row,proposal.status_label(),_meeting_status_color(proposal))
		var detail := _meeting_label(card,"%s · %s" % [
			proposal.reason,GameCalendar.range_label(proposal.created_cycle,proposal.closed_cycle)],
			MEETING_PALE,16)
		detail.size_flags_horizontal = SIZE_EXPAND_FILL
		var pills := HFlowContainer.new()
		pills.add_theme_constant_override("h_separation",6)
		pills.add_theme_constant_override("v_separation",4)
		card.add_child(pills)
		for part in _meeting_vote_parts(proposal.tally()):
			if float(part.value) <= 0.0:
				continue
			_meeting_badge(pills,"%s %.2f%%" % [part.label,float(part.value) / 100.0],part.color)


func _meeting_vote(proposal_id: int, holder: StringName, choice: int) -> void:
	var result := state.corporate_governance.cast_vote(state,proposal_id,holder,choice)
	feedback.text = result.reason
	state.tablet.messages.sync(state)
	_refresh()


func _ask_dismissal(co: CompanyState) -> void:
	if _proposal_proposer(co).is_empty():
		return
	_confirm("发起罢免现任经理 %s 的议案？" % state.equity.title(co.manager),_propose_dismissal.bind(co))


func _propose_dismissal(co: CompanyState) -> Dictionary:
	var result := state.corporate_governance.propose_dismissal(
		state,co.id,_proposal_proposer(co))
	if not result.ok: return result
	result = _commit_sole_owner(result.proposal)
	section = Section.MEETINGS
	state.tablet.messages.sync(state)
	return result


func _finance(co: CompanyState) -> void:
	var ledger := _card(main,"Ledger")
	_title(ledger,"账户与直接股权")
	_note(ledger,"个人余额 %d Cr · 企业余额 %d Cr · 已派股息 %d Cr" % [
		state.credits,state.ledger.cash(co.id),co.paid])
	for holder in state.equity.owners.get(co.id,{}):
		_note(ledger,"%s · %.2f%%" % [OrganizationAccess.title(state,holder),state.equity.owners[co.id][holder]/100.0],18)
	var line := _row(ledger)
	if state.equity.owners.get(co.id,{}).has("player"):
		_button(line,"同比补资",_show_top_up.bind(co))
	_button(line,"星查查",_jump.bind("eye",co.id))
	var readable := service.can_read_dividends(state,co.id)
	var held := service.reserve(state,co) if readable else 0
	if readable:
		_dividend_bill(co,held,_dividend_company)
	if co.manager != "player": return
	var payout := _card(main,"Payout")
	_title(payout,"按股派息")
	var cap := service.distributable(state,co)
	_note(payout,"可派 %d Cr · 留存 %d Cr · 每 10 周期一次" % [cap,held],18)
	var row := _row(payout)
	var amount := _number(row)
	amount.value = floori(cap*0.3) if _payout_choice < 0 else _payout_choice
	amount.value_changed.connect(func(value: float) -> void: _payout_choice = int(value))
	var action := _button(row,"预览派息",_pay.bind(co,amount))
	action.disabled = cap <= 0


func _dividend_bill(co: CompanyState, current_reserve: int, company_id := "") -> void:
	var card := _card(main,"DividendBill")
	card.name = "ReceiptBody"
	var head := _title(card,"股息入账凭条")
	head.name = "DividendHeading"
	head.focus_mode = Control.FOCUS_ALL
	var receipt_id := StringName(company_id) if not company_id.is_empty() else co.id
	var posted := service.dividend_receipt(state,receipt_id,_dividend_ref)
	if posted.is_empty():
		var message := "尚无已入账股息；买船、持仓估值和在途报价都不是已实现收益。"
		if co.paid>0 or not _dividend_ref.is_empty():
			message = "这笔股息的原凭条不可用；不能根据当前持股或余额重算。"
		_note(card,message,18)
		return
	var line := _note(card,GameCalendar.short_label(posted.cycle) + "  ·  " + state.equity.title(receipt_id),18)
	line.name = "DividendStamp"
	line.tooltip_text = posted.ref
	var rows: Array[Dictionary] = []
	rows.append({"label":"留存明细合计" if posted.partial else "实际派息",
		"value":TabletReceipt.credits(posted.total),"hero":true,"tone":"out"})
	var truncated: bool = posted.rows.size()>8
	for part: Dictionary in posted.rows.slice(0,8):
		rows.append({"label":OrganizationAccess.title(state,part.beneficiary),"wrap":true,
			"value":TabletReceipt.credits(part.amount),"tone":"in" if part.beneficiary==&"player" else ""})
	rows.append({"rule":true,"label":"派付后企业账面","value":TabletReceipt.credits(posted.company_after)})
	if posted.player_after>=0:
		rows.append({"label":"入账后个人账面","value":TabletReceipt.credits(posted.player_after)})
	rows.append({"label":"当前经营留存要求","value":TabletReceipt.credits(current_reserve)})
	var values := VBoxContainer.new()
	values.name = "DividendAmounts"
	values.add_theme_constant_override("separation",6)
	card.add_child(values)
	TabletReceipt.fill(values,rows)
	if posted.partial or truncated:
		_note(card,"此处只列可核对的部分原记录；不按当前股份推算其余分配。",18)
	else:
		_note(card,"受领人按原入账凭条列示，与当前持股分开。",18)


func _policy(co: CompanyState) -> void:
	var pane := _card(main,"OperatingPolicy")
	_title(pane,"当前经营方针："+service.POLICIES[co.policy])
	_note(pane,"受托自动扩张："+("允许" if co.expansion else "禁止"),18)
	var dividends := CheckButton.new()
	dividends.name = "AutoDividendPolicy"
	dividends.text = "自动按股派息"
	dividends.button_pressed = service.auto_dividend_enabled(co)
	dividends.disabled = co.manager != "player"
	dividends.tooltip_text = "每 10 周期审议，按留存资金和已实现利润派息，不需要确认。与扩张独立。"
	pane.add_child(dividends)
	dividends.toggled.connect(func(value: bool) -> void: _execute(service.set_auto_dividend.bind(state,"player",co.id,value)))
	if co.manager != "player":
		_note(pane,"当前由受托经理经营。经理任免须在股东会表决。",18)
		return
	for i in service.POLICIES.size():
		var value: String = service.POLICIES[i]
		var button := _button(pane,value,_confirm.bind("改用「"+value+"」经营方针？",service.set_operating_mode.bind(state,"player",co.id,i)))
		button.disabled = co.policy == i
	var permission := "禁止受托扩张" if co.expansion else "允许受托扩张"
	_button(pane,permission,_confirm.bind(permission+"？",service.set_expansion_allowed.bind(state,"player",co.id,not co.expansion)))


func _pay(co: CompanyState, amount: SpinBox) -> void:
	var units := int(amount.value)
	var cash := state.ledger.cash(co.id)
	_confirm(co.title, service.distribute.bind(state,"player",co.id,units,service.quote(state)), {
		"kicker": "确认派息",
		"lead": "按直接持股付给股东。",
		"rows": [
			{"label": "派息", "value": TabletReceipt.credits(units), "tone": "out", "hero": true},
			{"rule": true, "label": "企业余额", "value": "%s → %s" % [TabletReceipt.credits(cash), TabletReceipt.credits(cash - units)]},
		],
	})


func _purchase(co: CompanyState) -> void:
	var delivery := _effective_delivery()
	if delivery.is_empty(): return
	var cash := state.ledger.cash(co.id)
	var well := state.get_well(delivery)
	var after := cash - service.PRICE
	_confirm("标准货船", service.buy_ship.bind(state,"player",co.id,String(delivery),service.quote(state)), {
		"kicker": "确认付款",
		"lead": "%s · %s 交付。建议另留周转金 %s。" % [
			well.display_name, well.station_name, TabletReceipt.credits(service.working_capital(state, co.policy))],
		"rows": [
			{"label": "船价", "detail": co.title, "value": TabletReceipt.credits(service.PRICE), "tone": "out", "hero": true},
			{"rule": true, "label": "企业余额", "value": "%s → %s" % [
				TabletReceipt.credits(cash), TabletReceipt.credits(after) if after >= 0 else "不足"],
				"tone": "bad" if after < 0 else ""},
		],
	})


func _show_top_up(co: CompanyState) -> void:
	pending = true
	_clear()
	var step := 1
	if co.contributed.size() > 1:
		var a := int(co.contributed.player)
		var total := a+int(co.contributed.get("xiaohu",0))
		var b := total
		while b > 0:
			var mod := a%b
			a = b
			b = mod
		step = total/maxi(1,a)
	_note(main,co.title+" · 全体股东合计出资，须为 %d Cr 的整数倍。" % step)
	var row := _row(main)
	var amount := _number(row)
	amount.step = step
	amount.value = step
	_button(row,"预览",_top_up.bind(co,amount))
	_button(row,"取消",_choose.bind(selected,section))


func _pending_automatic_rebuilds(co: CompanyState) -> int:
	if co.managed and co.manager.is_empty(): return 0
	var count := 0
	for ship: ConvoyState in service.assets(state,co.id):
		# Match the unpaid candidates processed by the background fleet step.
		# A paid rebuild countdown must not be charged a second time in this estimate.
		if ship.phase==ConvoyState.Phase.REBUILD and ship.waiting_repair and not ship.physical \
				and not CivilianOreLift.waiting_for_market(ship):
			count += 1
	return count


func _top_up(co: CompanyState, amount: SpinBox) -> void:
	var total := int(amount.value)
	var share := roundi(total*state.equity.owners[co.id].player/EquityGraph.TOTAL)
	var partner := total - share
	var company_cash := state.ledger.cash(co.id)
	var rows: Array = [
		{"label": "你的出资", "value": TabletReceipt.credits(share), "tone": "out", "hero": true},
		{"label": "个人余额", "value": "%s → %s" % [TabletReceipt.credits(state.credits), TabletReceipt.credits(state.credits - share)]},
	]
	if partner > 0:
		rows.append({"rule": true, "label": "合伙人出资", "value": TabletReceipt.credits(partner)})
	var funded_cash := company_cash + total
	rows.append({"label": "入资后企业余额", "value": "%s → %s" % [
			TabletReceipt.credits(company_cash), TabletReceipt.credits(funded_cash)], "tone": "in"})
	var lead := "按当前持股比例补资。"
	var waiting := _pending_automatic_rebuilds(co)
	if waiting > 0:
		# Cr are whole units: estimate only whole rebuilds payable after this top-up.
		@warning_ignore("integer_division")
		var affordable := mini(waiting, funded_cash / service.REPAIR)
		if affordable > 0:
			var charge := affordable * service.REPAIR
			rows.append({"rule": true, "label": "预计自动扣重建费", "detail": "预计处理 %d / %d 艘" % [affordable,waiting],
				"value": TabletReceipt.credits(-charge), "tone": "out"})
			rows.append({"label": "扣重建费后预计余额", "value": TabletReceipt.credits(funded_cash - charge)})
			lead = "按当前持股比例补资。重建由后台自动扣费；本单不预留开航资金。"
		else:
			rows.append({"rule": true, "label": "距首笔自动重建费还差", "value": TabletReceipt.credits(service.REPAIR - funded_cash)})
			lead = "按当前持股比例补资。本次入资后预计仍不能支付首笔重建费。"
	_confirm(co.title, service.top_up.bind(state,"player",co.id,total,service.quote(state)), {
		"kicker": "确认出资",
		"lead": lead,
		"rows": rows,
	})


func _amount_row(host: Container, title: String, amount: int) -> void:
	var row := _row(host)
	var caption := _note(row,title,18)
	caption.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var value := _note(row,GovernanceMoney.amount(amount),20)
	value.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
