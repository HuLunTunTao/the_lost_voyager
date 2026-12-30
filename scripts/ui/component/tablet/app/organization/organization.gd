extends VBoxContainer

signal navigate(request: TabletOpenRequest)

const ICONS := {
	"company": preload("res://resource/ui/tablet/aviation_icons/enterprise.svg"),
	"military": preload("res://resource/ui/tablet/aviation_icons/military.svg"),
}
const TYPES := {"company":"企业", "military":"军事组织", "faction":"政府"}
const GOLD := Color("#f0d490")
const MINT := Color("#89dbcc")
const PALE := Color("#b4ced6")
const TILE := preload("res://scene/ui/component/tablet/app/organization/government_tile.tscn")
var visuals: WellVisualService
var _expanded := false
var _region_toggle: Button
var _world_icons := {}
var state: UniverseState
var subject := "mine"
var section := ""
var _portfolio: Array[Dictionary] = []
var _controlled := {}
var _access: OrganizationAccess
var _id: StringName
var _kind := ""
const Activity := preload("res://scripts/rpg/company_activity.gd")
var _activity: Activity
var _refresh_pending := false
var _policy_focus: Dictionary = {}
var _policy_return_section := "行政概况"
## 当前展开的信誉案件编号（由 ReputationSheet 同步，随组织页快照保存以支持从历史法规返回案情）。
var open_case_id := -1
const CompanyLine := preload("res://scripts/ui/component/tablet/app/company_line.gd")
const PolicyBook := preload("res://scripts/rpg/rpg_policy_book.gd")

func _ready() -> void:
	%Browse.get_node("Investments").pressed.connect(_select.bind("个人投资"))
	%Browse.get_node("Directory").pressed.connect(_select.bind("全部组织"))
	%Directory.pressed.connect(_go.bind("mine"))
	%Codex.pressed.connect(func() -> void:
		var request := TabletOpenRequest.new(&"codex",&"link",subject)
		request.page = &"entry"
		navigate.emit(request))
	state.well_changed.connect(_well_changed)
	state.market_changed.connect(_company_changed)
	%Pie.equity_mode = true
	%Pie.sample_changed.connect(_sample)
	%PolicyPanel.close_requested.connect(_close_policy_panel)
	refresh()

func _well_changed(_well: StringName, flags: int) -> void:
	if flags & (UniverseState.Change.INFO | UniverseState.Change.OBJECTS):
		_company_changed()

func _company_changed() -> void:
	if _kind == "company" and is_visible_in_tree() and not _refresh_pending:
		_refresh_pending = true
		_refresh_activity.call_deferred()

func _refresh_activity() -> void:
	_refresh_pending = false
	if _kind != "company" or not is_visible_in_tree():
		return
	var scroll: int = %Content.scroll_vertical
	var focus := get_viewport().gui_get_focus_owner()
	var path := get_path_to(focus) if focus and is_ancestor_of(focus) else NodePath()
	refresh()
	%Content.scroll_vertical = scroll
	var restored := get_node_or_null(path) as Control if not path.is_empty() else null
	if restored and restored.is_visible_in_tree() and restored.focus_mode != FOCUS_NONE:
		restored.grab_focus()

func open_subject(key: String) -> void:
	subject = key
	section = ""
	open_case_id = -1
	%Side.get_node("Scroll").scroll_vertical = 0
	%Content.scroll_vertical = 0
	refresh()

func _go(key: String) -> void:
	navigate.emit(TabletOpenRequest.new(&"organization",&"link",key))

func _select(tab: String) -> void:
	if tab != section:
		_expanded = false
		if tab == "政府政策" and _kind == "faction" and section in ["行政概况","政府内阁","军事力量"]:
			_policy_return_section = section
	section = tab
	%Content.scroll_vertical = 0
	_render()
	for button: Button in %Tabs.get_children():
		button.theme_type_variation = &"Active" if button.text == tab else &""

func refresh() -> void:
	_access = OrganizationAccess.new(state)
	if not OrganizationAccess.supports(state,subject):
		subject = "mine"
	_kind = subject.get_slice("/",0)
	_id = &"" if subject == "mine" else StringName(KnowledgeRef.parse(subject)[1])
	%Codex.visible = subject != "mine" and state.knowledge().can_open(subject)
	%Directory.visible = subject != "mine"
	%Browse.visible = subject == "mine"
	if subject == "mine":
		var app := load("res://resource/ui/tablet/apps/organization.tres") as TabletAppDefinition
		%Title.text = app.title
		%Badge.texture = app.icon
	else:
		%Title.text = OrganizationAccess.title(state,_id)
		%Badge.texture = ICONS.get(_kind)
	%Title.tooltip_text = %Title.text
	%Pie.visible = _kind == "company"
	var government := _kind == "faction"
	%Government.visible = government
	%Side.visible = _kind in ["company","military"]
	%Badge.visible = not government
	%Title.visible = not government
	%Subtitle.visible = not government
	$Header.move_child(%Directory,0 if government else 2)
	%CommandBadge.visible = _kind == "military"
	_clear(%Metrics)
	var tabs := ["概况"]
	match _kind:
		"mine":
			tabs = ["我的组织","指挥关系","职务一览"]
			var governments := 0
			var companies := 0
			var commands := 0
			for id in _access.principals:
				if state.governance.governments.has(id):
					governments += 1
				elif state.equity.companies.has(id) and state.equity.visible(id):
					companies += 1
			for unit: MilitaryOrganization in state.military.values():
				if _access.commands(unit):
					commands += 1
			%Subtitle.text = "%s     政府首脑 %d     控股企业 %d     指挥军事组织 %d" % [
					state.equity.title(&"player"),governments,companies,commands]
		"faction":
			var gov: GovernmentState = state.governance.governments[_id]
			%Crest.texture = gov.profile.badge
			%Nation.text = gov.profile.display_name
			%Nation.tooltip_text = gov.profile.summary
			%Leader.text = "政府首脑    " + OrganizationAccess.title(state,gov.leader)
			%Capital.text = "首府        " + (state.get_well(gov.capital).display_name if not gov.capital.is_empty() else "未设首府")
			tabs = ["行政概况","政府内阁","政府政策","军事力量","政府投资"]
		"company":
			%Subtitle.text = "企业  /  " + _role(_id)
			_equity()
			tabs.append("股东")
		"military":
			%Subtitle.text = "军事组织  /  " + _role(_id)
			var unit: MilitaryOrganization = state.military[_id]
			var gov: GovernmentState = state.governance.governments.get(unit.superior)
			var independent := unit.superior.is_empty()
			%CommandBadge.reveal(gov.profile.color if gov else GOLD if independent else MINT,3 if gov else 1 if independent else 2)
			%Caption.text = "独立建制" if independent else "政府直属" if gov else "企业直属"
			_label(%Metrics,unit.title,GOLD,24)
	if _kind == "company":
		tabs.append("对外投资")
		tabs.append("组织关系")
	%Tabs.visible = tabs.size() > 1
	_clear(%Tabs)
	if section not in tabs and not (_kind == "mine" and section in ["个人投资","全部组织"]):
		_expanded = false
		section = tabs[0]
	for tab: String in tabs:
		var button := Button.new()
		button.text = tab
		if government or _kind == "mine":
			button.size_flags_horizontal = SIZE_EXPAND_FILL
		button.pressed.connect(_select.bind(tab))
		%Tabs.add_child(button)
	_select(section)

func _role(id: StringName) -> String:
	if state.governance.governments.has(id):
		return "政府首脑" if _access.controls(id) else "公开档案"
	if state.military.has(id):
		var unit: MilitaryOrganization = state.military[id]
		if unit.commander == &"player":
			return unit.office
		return "上级控制" if _access.commands(unit) else "独立组织" if unit.superior.is_empty() else "直属组织"
	var co: CompanyState = state.equity.companies[id]
	if state.equity.merged(id):
		return "已并入 " + state.equity.title(state.equity.survivor(id))
	var units := float(state.equity.owners.get(id,{}).get("player",0))
	var roles := PackedStringArray()
	if _access.controls(id):
		roles.append("直接控股" if units > EquityGraph.TOTAL / 2.0 else "间接控制")
	elif units > 0:
		roles.append("个人持股 %.2f%%" % (units / 100.0))
	if units == EquityGraph.TOTAL / 2.0 and not _access.controls(id):
		roles.append("共同表决")
	if co.manager == "player":
		roles.append("经理")
	return " · ".join(roles) if not roles.is_empty() else "公开档案"

func _clear(host: Node) -> void:
	for child in host.get_children():
		host.remove_child(child)
		child.queue_free()

func _render() -> void:
	_release_icons()
	_clear(%Rows)
	# 只统计当前主体独立拥有的控制权，不能混入玩家个人或其他政府的表决权。
	_controlled.clear()
	$CompanyTags.visible = _kind == "company"
	if _kind == "company":
		_activity = Activity.new(state,_id)
		$CompanyTags.bind(_activity.tags)
		_portfolio = _activity.investments
	elif _kind == "faction":
		_portfolio = state.equity.portfolio(_id)
		for stake in _portfolio:
			if stake.kind != 2:
				_controlled[stake.id] = stake
	%Columns.visible = section not in ["政府内阁","政府政策"]
	%Cabinet.visible = section == "政府内阁"
	%PolicyPanel.visible = section == "政府政策" and _kind == "faction"
	match section:
		"行政概况":
			_government_overview()
		"军事力量":
			_military_group(false)
			_military_policy_hook()
		"政府内阁":
			%Cabinet.bind(state,_id)
		"政府政策":
			_bind_policy_panel()
		"指挥关系":
			_commands()
		"职务一览":
			_positions()
		"我的组织":
			_my_organizations()
		"全部组织","个人投资":
			_directory()
		"政府投资","对外投资":
			_investments(false)
		"组织关系":
			_relations()
		"股东":
			for entry: Dictionary in %Pie.entries:
				_link(entry.id,"%.2f%%" % (float(entry.value)/100.0))
			_card("星查查","查看股权穿透与交叉持股",_eye)
		_:
			_overview()
	_restore_open_case()

func _reputation_sheet() -> ReputationSheet:
	var sheet := ReputationSheet.append_to(%Rows,state,_id)
	sheet.navigate_requested.connect(func(request: TabletOpenRequest) -> void: navigate.emit(request))
	sheet.case_changed.connect(_on_reputation_case_changed)
	return sheet

func _on_reputation_case_changed(case_id: int) -> void:
	open_case_id = case_id

func _restore_open_case() -> void:
	if open_case_id <= 0 or not _kind in ["company","faction"] or section not in ["概况","行政概况"]:
		return
	var sheet := %Rows.find_child("Reputation", true, false) as ReputationSheet
	if sheet == null:
		return
	if not sheet.open_case(open_case_id):
		open_case_id = -1

func _label(host: Control, message: String, color: Color = PALE, pixels: int = 18) -> Label:
	var label := Label.new()
	label.text = message
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.size_flags_horizontal = SIZE_EXPAND_FILL
	label.add_theme_color_override("font_color",color)
	label.add_theme_font_size_override("font_size",pixels)
	host.add_child(label)
	return label

func _heading(title: String) -> void:
	_label(%Rows,title,GOLD,21)

func _card(title: String, note: String, action: Callable = Callable()) -> void:
	var panel := PanelContainer.new()
	panel.name = "Row%d" % %Rows.get_child_count()
	var style := StyleBoxFlat.new()
	style.bg_color = Color("#152d37")
	if _kind == "faction":
		style.bg_color = Color("#17283e")
		style.border_width_bottom = 1
	elif _kind == "military":
		style.bg_color = Color("#292f32")
		style.corner_radius_top_right = 12
	elif _kind == "company":
		style.bg_color = Color("#112b31")
	style.set_content_margin_all(12)
	style.border_width_left = 3
	style.border_color = GOLD if _kind == "faction" else MINT if action.is_valid() else Color("#49626e")
	panel.add_theme_stylebox_override("panel",style)
	%Rows.add_child(panel)
	var line := HBoxContainer.new()
	line.name = "Line"
	panel.add_child(line)
	var text := VBoxContainer.new()
	text.size_flags_horizontal = SIZE_EXPAND_FILL
	line.add_child(text)
	_label(text,title,Color("#e5eee9"),21)
	if not note.is_empty():
		_label(text,note)
	if action.is_valid():
		var link := LinkButton.new()
		link.name = "Open"
		link.text = "查看 〉"
		link.size_flags_vertical = SIZE_SHRINK_CENTER
		link.underline = LinkButton.UNDERLINE_MODE_ON_HOVER
		link.add_theme_color_override("font_color",MINT)
		link.pressed.connect(action)
		line.add_child(link)

func _link(id: StringName, note: String) -> void:
	var key := OrganizationAccess.key(state,id)
	_card(OrganizationAccess.title(state,id),note,_go.bind(key) if not key.is_empty() else Callable())

func _commands() -> void:
	for unit: MilitaryOrganization in state.military.values():
		if not _access.commands(unit):
			continue
		var origin := "独立建制" if unit.superior.is_empty() else OrganizationAccess.title(state,unit.superior)
		var source := "直接任职" if unit.commander == &"player" else "通过上级指挥"
		_link(unit.id,"%s  /  %s  ·  %s %s" % [origin,source,unit.office,OrganizationAccess.title(state,unit.commander)])
	if %Rows.get_child_count() == 0:
		_heading("暂无可指挥的军事组织")

func _positions() -> void:
	# 控股和通过上级指挥并不意味着本人在下属组织任职。
	for id in state.governance.governments:
		var gov: GovernmentState = state.governance.governments[id]
		if gov.leader == &"player":
			_link(id,"政府首脑")
		for role in GovernanceService.OFFICE_ORDER:
			if gov.offices.get(role,{}).get("holder","") == "player":
				_link(id,GovernanceService.OFFICE_INFO[role].title)
	for unit: MilitaryOrganization in state.military.values():
		if unit.commander == &"player":
			_link(unit.id,unit.office)
	for co: CompanyState in state.equity.companies.values():
		if co.manager == "player" and state.equity.visible(co.id):
			_link(co.id,"经理")
	for region: RegionalState in state.governance.regions.values():
		if region.administrator == &"player":
			_card(state.get_well(region.well).display_name,"区域负责人",navigate.emit.bind(GovernanceMoney.request(region.well)))
	if %Rows.get_child_count() == 0:
		_heading("尚未担任组织职务")

func _my_organizations() -> void:
	var military_grid: GridContainer
	var has_government := false
	for id in state.governance.governments:
		if not _access.controls(id):
			continue
		if not has_government:
			_heading("政府")
			has_government = true
		var gov: GovernmentState = state.governance.governments[id]
		var regions := 0
		var forces := 0
		for region: RegionalState in state.governance.regions.values():
			if region.holder == id:
				regions += 1
		for unit: MilitaryOrganization in state.military.values():
			if unit.superior == id:
				forces += 1
		var note := "政府首脑    ·    %d 个辖区    ·    %d 支直属部队" % [regions,forces]
		_tile(%Rows,gov.profile.badge,gov.profile.display_name,note,_go.bind(OrganizationAccess.key(state,id)))
	for unit: MilitaryOrganization in state.military.values():
		if not _access.commands(unit):
			continue
		if not military_grid:
			_heading("军事组织")
			military_grid = GridContainer.new()
			military_grid.columns = 2
			military_grid.add_theme_constant_override("h_separation",16)
			%Rows.add_child(military_grid)
		var note := "直接任职  ·  "+unit.office if unit.commander == &"player" else "通过"+OrganizationAccess.title(state,unit.superior)+"指挥"
		var gov: GovernmentState = state.governance.governments.get(unit.superior)
		_unit_tile(military_grid,unit,note,gov.profile.color if gov else GOLD)
	var has_company := false
	for co: CompanyState in state.equity.companies.values():
		if not state.equity.visible(co.id):
			continue
		var units := float(state.equity.owners.get(co.id,{}).get("player",0))
		if not _access.controls(co.id) and co.manager != "player" and units != EquityGraph.TOTAL / 2.0:
			continue
		if not has_company:
			_heading("控股、共同表决与受托经营的企业")
			has_company = true
		CompanyLine.add(%Rows,co.title,"",_role(co.id),"〉","",_investment_open.bind(co.id))
	for region: RegionalState in state.governance.regions.values():
		if region.administrator == &"player" and state.governance.can_manage(state,region):
			_region(region)
	if %Rows.get_child_count() == 0:
		_heading("尚未担任组织职务")
		_label(%Rows,"在「全部组织」中查阅政府、企业和军事组织的公开档案。")

func _directory() -> void:
	_heading(section)
	for group: Dictionary in [state.governance.governments,state.military,state.equity.companies]:
		var started := false
		for id in group:
			var key := OrganizationAccess.key(state,id)
			if key.is_empty():
				continue
			var units := float(state.equity.owners.get(id,{}).get("player",0))
			if section == "个人投资" and units <= 0:
				continue
			if not started:
				_heading(TYPES[key.get_slice("/",0)])
				started = true
			_link(id,"个人持股 %.2f%%" % (units/100.0) if section == "个人投资" else _role(id))
	if %Rows.get_child_count() == 1:
		_label(%Rows,"暂无个人持股" if section == "个人投资" else "暂无公开组织")

func _region(region: RegionalState) -> void:
	var status := "正式辖区" if region.kind == RegionalState.Authority.GOVERNMENT else "企业治权"
	if not region.recognized:
		status += " · 未获承认"
	if region.deadline >= 0:
		status += " · 至 %s · 剩 %d 周期" % [
			GameCalendar.short_label(region.deadline),maxi(0,region.deadline-state.clock.cycle)]
	if state.governance.can_manage(state,region):
		status += " · 可治理"
	_card(state.get_well(region.well).display_name,status,navigate.emit.bind(GovernanceMoney.request(region.well)))

func _overview() -> void:
	match _kind:
		"military":
			var unit: MilitaryOrganization = state.military[_id]
			_heading("隶属关系")
			if unit.superior.is_empty():
				_card("独立军事组织","无上级组织")
			else:
				if state.equity.companies.has(unit.superior):
					for government in state.governance.governments:
						for stake in state.equity.portfolio(government):
							if stake.id == unit.superior and stake.kind != 2:
								_link(government,"通过控股企业指挥  ·  "+_control_note(stake))
				_link(unit.superior,"直属上级")
			if not unit.superior.is_empty():
				var stem := ColorRect.new()
				stem.custom_minimum_size = Vector2(3,22)
				stem.size_flags_horizontal = SIZE_SHRINK_CENTER
				stem.color = MINT
				%Rows.add_child(stem)
				_card(unit.title,"直属军事组织")
			_heading("指挥权")
			_card(unit.office,OrganizationAccess.title(state,unit.commander))
			if _access.commands(unit):
				_label(%Rows,"你担任指挥职务" if unit.commander == &"player" else "你通过上级组织行使控制权",MINT)
			_military_policy_entry(unit)
			return
		"company":
			var holder := state.equity.majority_holder(_id)
			if not holder.is_empty():
				_link(holder,"控股股东  ·  %.2f%%" % (state.equity.shareholders(_id)[holder]/100.0))
			_company()
	_units()

func _company() -> void:
	var co: CompanyState = state.equity.companies[_id]
	if state.equity.merged(_id):
		var heir := state.equity.survivor(_id)
		_heading("合并登记")
		_link(heir,"存续公司  ·  承继股份、资产与治权")
		_card(co.title,"已并入 " + state.equity.title(heir) + "。原始登记、账户与历史流水保留，不再持有货船、治权或站务。")
		return
	OperatingFacts.mount(%Rows,state,_id)
	_reputation_sheet()
	var fleet := _activity.fleet
	if not _activity.direct.is_empty() or not _activity.indirect.is_empty():
		_heading("区域治权    直接 %d  ·  间接 %d" % [_activity.direct.size(),_activity.indirect.size()])
		for region: RegionalState in _activity.direct + _activity.indirect:
			_card(state.get_well(region.well).display_name,_activity.charter_note(state,region),
					navigate.emit.bind(GovernanceMoney.request(region.well,region.term)))
	_investments(true)
	_sources(_id)
	if co.managed:
		_heading("企业管理")
		var manager := OrganizationAccess.title(state,co.manager)
		if state.enterprise.authorized(state,_id,_access):
			_manage("人事","经理 · "+manager,&"people")
			_manage("财务","余额 %d Cr    累计分红 %d Cr" % [state.ledger.cash(_id),co.paid],&"money")
		else:
			_card("经理 · "+manager,co.status)
	if not fleet.is_empty():
		_heading("星际运输")
		var summary := "%d 艘货船" % fleet.size()
		if co.managed and state.enterprise.authorized(state,_id,_access):
			_manage("运输资产",summary,&"assets")
			_manage("运输航次","累计交付 %d 次" % co.stats.deliveries,&"voyages")
			_manage("经营方针",EnterpriseService.POLICIES[co.policy],&"policy")
		else:
			_card("运输船队",summary)
	elif co.managed and co.manager == "player":
		_heading("可开展的业务")
		_manage("星际运输","交付首艘货船",&"assets")
	elif co.managed and state.enterprise.authorized(state,_id,_access):
		_manage("运输筹备",co.status,&"policy")

func _eye() -> void:
	var request := TabletOpenRequest.new(&"finance",&"link",_id)
	request.page = &"eye"
	navigate.emit(request)

func _manage(title: String, note: String, page: StringName) -> void:
	var request := TabletOpenRequest.new(&"enterprise",&"link",_id)
	request.page = page
	_card(title,note,navigate.emit.bind(request))

func _sources(id: StringName) -> void:
	if not _access.sources.has(id):
		return
	_heading("控制来源 · "+OrganizationAccess.title(state,id))
	for holder in _access.sources[id]:
		_link(holder,"表决权 %.2f%%" % (float(_access.sources[id][holder])/100.0))

func _units() -> void:
	var started := false
	for unit: MilitaryOrganization in state.military.values():
		if unit.superior == _id:
			if not started:
				_heading("下属军事组织")
				started = true
			_link(unit.id,unit.office+" · "+OrganizationAccess.title(state,unit.commander))

func _relations() -> void:
	_sources(_id)
	_units()
	if %Rows.get_child_count() == 0:
		_label(%Rows,"暂无公开组织关系")

func _investment_open(id: StringName) -> void:
	_go(KnowledgeRef.key("company",id))

func _investments(preview: bool) -> void:
	var rows := _portfolio
	if rows.is_empty():
		if not preview:
			_label(%Rows,"暂无已披露的对外投资")
		return
	var title := "政府投资" if _kind == "faction" else "对外投资"
	if preview:
		_heading(title)
	CompanyLine.portfolio(%Rows,state.equity,rows,_investment_open,preview)
	if preview:
		var more := Button.new()
		more.text = "查看全部投资 〉"
		more.pressed.connect(_select.bind(title))
		%Rows.add_child(more)
	elif _kind == "company":
		_card("星查查","分析持股路径与交叉持股",_eye)

func _equity() -> void:
	var entries: Array[Dictionary] = []
	var owners := state.equity.shareholders(_id)
	for holder in owners:
		if owners[holder] <= 0:
			continue
		entries.append({"id":holder,"label":OrganizationAccess.title(state,holder),"value":owners[holder],
			"color":Color.from_hsv(float(hash(String(holder)) % 360)/360.0,0.48,0.90),
			"holder":_access.controls(holder)})
	%Pie.bind(entries)
	var direct := float(owners.get("player",0))
	_label(%Metrics,"个人持股    %.2f%%" % (direct / 100.0),MINT)
	if _access.sources.has(_id):
		var votes := 0.0
		for units in _access.sources[_id].values():
			votes += float(units)
		_label(%Metrics,"控股表决权    %.2f%%" % (votes / 100.0),GOLD)

func _sample(entry: Dictionary) -> void:
	if entry.is_empty():
		%Caption.text = "选择扇区查看持股比例"
	else:
		%Caption.text = "%s   %.2f%%" % [entry.label,float(entry.value)/100.0]
		if entry.holder:
			%Caption.text += "\n你可以代表该股东表决"

func _exit_tree() -> void:
	_release_icons()

func _release_icons() -> void:
	if not _world_icons.is_empty() and is_instance_valid(visuals):
		visuals.ready_texture.disconnect(_world_ready)
		visuals.detach_consumer(self)
	_world_icons.clear()

func _world_ready(generation: int, id: StringName, kind: StringName, _version: int) -> void:
	if generation == visuals.generation and kind == &"icon" and _world_icons.has(id):
		_world_icons[id].texture = visuals.get_icon(id)

func _group_grid(title: String, count: int, columns: int, action: Callable, caption: String, focus_after_toggle := false) -> GridContainer:
	var header := HBoxContainer.new()
	%Rows.add_child(header)
	_label(header,title,GOLD,25)
	if action.is_valid():
		var link := Button.new()
		link.flat = true
		link.text = caption
		link.pressed.connect(action)
		header.add_child(link)
		if focus_after_toggle: _region_toggle = link
	var rule := ColorRect.new()
	rule.color = Color("#43586a")
	rule.custom_minimum_size.y = 2
	%Rows.add_child(rule)
	var grid := GridContainer.new()
	grid.columns = columns
	grid.add_theme_constant_override("h_separation",16)
	grid.add_theme_constant_override("v_separation",12)
	%Rows.add_child(grid)
	if count == 0:
		_label(grid,"暂无"+title)
	return grid

func _tile(grid: Container, texture: Texture2D, title: String, note: String, action: Callable) -> TextureRect:
	var button := TILE.instantiate() as Button
	grid.add_child(button)
	button.get_node("Line/Copy/Title").text = title
	button.get_node("Line/Copy/Note").text = note
	button.tooltip_text = title + "  ·  " + note
	button.pressed.connect(action)
	var icon := button.get_node("Line/Icon") as TextureRect
	icon.texture = texture
	return icon

func _toggle_regions() -> void:
	_expanded = not _expanded
	_render()
	%Content.scroll_vertical = 0
	if is_instance_valid(_region_toggle) and _region_toggle.is_visible_in_tree():
		_region_toggle.grab_focus()

func _control_note(stake: Dictionary) -> String:
	if stake.kind == 1:
		return "间接控制  ·  直接持股 %.2f%%" % (stake.direct/100.0)
	return "政府全资  100%" if stake.direct == EquityGraph.TOTAL else "政府控股  %.2f%%" % (stake.direct/100.0)

func _region_tile(grid: GridContainer, region: RegionalState, note: String) -> void:
	var icon := _tile(grid,ICONS.military,state.get_well(region.well).display_name,note,
			navigate.emit.bind(GovernanceMoney.request(region.well)))
	if is_instance_valid(visuals):
		if _world_icons.is_empty():
			visuals.attach_consumer(self)
			visuals.ready_texture.connect(_world_ready)
		_world_icons[region.well] = icon
		icon.texture = visuals.get_icon(region.well)
		visuals.request_icon(region.well)

func _government_overview() -> void:
	_reputation_sheet()
	var gov: GovernmentState = state.governance.governments[_id]
	var regions: Array[RegionalState] = []
	var charters: Array[RegionalState] = []
	for region: RegionalState in state.governance.regions.values():
		if region.kind == RegionalState.Authority.ENTERPRISE:
			if _controlled.has(region.holder) and (region.deadline < 0 or region.deadline > state.clock.cycle):
				charters.append(region)
		elif region.holder == _id:
			if region.well == gov.capital:
				regions.push_front(region)
			else:
				regions.append(region)
	var caption := "正式辖区 %d    控股企业治权 %d  〉" % [regions.size(),charters.size()]
	var grid := _group_grid("区域治权",regions.size()+charters.size(),3,_toggle_regions,"收起治权" if _expanded else caption,true)
	var shown := regions.size() if _expanded else mini(regions.size(),3 if charters.is_empty() else 2)
	for region in regions.slice(0,shown):
		var note := "首府" if region.well == gov.capital else "正式辖区"
		if not region.recognized:
			note += "  ·  未获承认"
		if _expanded:
			note += "  ·  金库 " + TabletReceipt.credits(state.ledger.cash(region.treasury))
		_region_tile(grid,region,note)
	if _expanded:
		_label(%Rows,"正式辖区金库合计    " + TabletReceipt.credits(state.governance.government_balance(state,_id)),GOLD,22)
		if not charters.is_empty():
			grid = _group_grid("控股企业治权",charters.size(),2,Callable(),"")
	for region in charters if _expanded else charters.slice(0,3-shown):
		var note := "企业治权  ·  " + state.equity.title(region.holder)
		if not region.recognized:
			note += "  ·  未获承认"
		if region.deadline >= 0:
			note += "  ·  至 %s  ·  剩 %d 周期" % [
				GameCalendar.short_label(region.deadline),region.deadline-state.clock.cycle]
		_region_tile(grid,region,note)
	_military_group(true)
	var controlled := _controlled.values()
	var invest := _select.bind("政府投资")
	grid = _group_grid("政府控股企业",controlled.size(),2,invest,"%d 家  〉" % controlled.size())
	for row in controlled.slice(0,2):
		var note := _control_note(row)
		var title := state.equity.title(row.id)
		var icon := _tile(grid,null,title,note,_investment_open.bind(row.id))
		# 企业数据尚无独立徽标，以字号首字和稳定的企业色作为识别标记。
		var mark := icon.get_node("Mark") as Label
		mark.text = title.left(1)
		var color := Color.from_hsv(float(String(row.id).hash() % 360)/360.0,0.38,0.96)
		var frame := StyleBoxFlat.new()
		frame.bg_color = color.darkened(0.78)
		frame.border_color = color
		frame.set_border_width_all(2)
		frame.set_corner_radius_all(14)
		mark.add_theme_stylebox_override("normal",frame)
		mark.add_theme_color_override("font_color",color)
		mark.show()
	var aid := HBoxContainer.new()
	%Rows.add_child(aid)
	_label(aid,"玻璃浅滩 · 未设地方治理 · "+CivicAffairs.posture_title(state.civic_affairs.posture(state)),PALE,18)
	var articles := Button.new()
	articles.flat = true
	articles.text = "查看公开援助条款 〉"
	articles.pressed.connect(navigate.emit.bind(GovernanceMoney.request(CivicAffairs.REGION)))
	aid.add_child(articles)
	var security := HBoxContainer.new()
	%Rows.add_child(security)
	_label(security,"沉沙湾 · 灰帆活动公开档案",PALE,18)
	var duties := Button.new()
	duties.text = "公共安全与区域政治 〉"
	duties.flat = true
	duties.pressed.connect(navigate.emit.bind(GovernanceMoney.request(PublicSecurityOrder.ENCLAVE)))
	security.add_child(duties)
	var footer := HBoxContainer.new()
	%Rows.add_child(footer)
	var minority := _portfolio.size()-controlled.size()
	var text := "另有 %d 家参股企业" % minority if minority > 0 else ""
	if _access.controls(_id):
		text += ("     " if minority > 0 else "") + "政府持股账户  " + TabletReceipt.credits(state.ledger.cash(_id))
	_label(footer,text,PALE,20)
	var more := Button.new()
	more.flat = true
	more.text = "查看政府投资 〉"
	more.pressed.connect(invest)
	footer.add_child(more)

func _military_group(preview: bool) -> void:
	var direct: Array[MilitaryOrganization] = []
	var affiliated: Array[MilitaryOrganization] = []
	for unit: MilitaryOrganization in state.military.values():
		if unit.superior == _id:
			direct.append(unit)
		elif _controlled.has(unit.superior):
			affiliated.append(unit)
	var tint: Color = state.governance.governments[_id].profile.color
	var grid: GridContainer
	var shown := direct.size()
	if preview:
		var caption := "政府直属 %d    控股企业下属 %d  〉" % [direct.size(),affiliated.size()]
		grid = _group_grid("军事力量",direct.size()+affiliated.size(),2,_select.bind("军事力量"),caption)
		shown = mini(shown,2 if affiliated.is_empty() else 1)
	else:
		grid = _group_grid("政府直属部队",direct.size(),2,Callable(),"")
	for unit in direct.slice(0,shown):
		var note: String = "政府直属  ·  "+unit.office+"  "+OrganizationAccess.title(state,unit.commander)
		_unit_tile(grid,unit,note,tint)
	if not preview:
		grid = _group_grid("控股企业下属部队",affiliated.size(),2,Callable(),"")
	for unit in affiliated if not preview else affiliated.slice(0,2-shown):
		var note := state.equity.title(unit.superior)+"  ·  "+_control_note(_controlled[unit.superior])
		_unit_tile(grid,unit,note,GOLD)

func _unit_tile(grid: GridContainer, unit: MilitaryOrganization, note: String, tint: Color) -> void:
	var icon := _tile(grid,null,unit.title,note,_go.bind(KnowledgeRef.key("military",unit.id)))
	var badge := icon.get_node("Badge")
	badge.show()
	badge.reveal(tint,3 if not unit.superior.is_empty() else 1)

## 统一政府政策面板入口：供组织页政府页签、军事组织页与未来驻防页带入政府、井与政策。
func open_policy_tab(government_id: StringName, well_id: StringName = &"", policy_id: StringName = &"") -> void:
	if not state.governance.governments.has(government_id):
		return
	var key := OrganizationAccess.key(state,government_id)
	if key.is_empty():
		return
	if subject != key:
		subject = key
	if section != "政府政策":
		_policy_return_section = section if section in ["军事力量","政府内阁","政府政策"] else "行政概况"
	_policy_focus = {"well": well_id, "policy": policy_id}
	section = "政府政策"
	%Side.get_node("Scroll").scroll_vertical = 0
	%Content.scroll_vertical = 0
	refresh()

func _bind_policy_panel() -> void:
	if _kind != "faction":
		return
	var focus := _policy_focus
	_policy_focus = {}
	%PolicyPanel.bind(state,_id,focus.get("well",&""),focus.get("policy",&""),-1)

func _close_policy_panel() -> void:
	var target := _policy_return_section if _policy_return_section in ["行政概况","政府内阁","军事力量"] else "行政概况"
	_select(target)

## 军事力量页的「查看保护贸易」接入点：带入当前政府辖区与保护贸易政策。
func _military_policy_hook() -> void:
	if _kind != "faction" or not state.governance.governments.has(_id):
		return
	var focus := _policy_focus_well(_id)
	var line := HBoxContainer.new()
	%Rows.add_child(line)
	_label(line,"保护贸易与驻防调度",PALE,18)
	var button := Button.new()
	button.name = "MilitaryProtectTrade"
	button.flat = true
	button.text = "查看保护贸易  〉"
	button.pressed.connect(open_policy_tab.bind(_id,focus,PolicyBook.PROTECT_TRADE))
	line.add_child(button)
	# 防务线入口：从政府「军事力量」带入当前政府与井，进入军事指挥的驻防页。
	var defend := Button.new()
	defend.name = "MilitaryDefense"
	defend.flat = true
	defend.text = "军事指挥 · 驻防与军令  〉"
	defend.pressed.connect(open_defense_tab.bind(_id, focus, &"garrison"))
	line.add_child(defend)

func _military_policy_entry(unit: MilitaryOrganization) -> void:
	if unit.superior.is_empty() or not state.governance.governments.has(unit.superior):
		_pass_defense_entry(unit)
		return
	var focus := _policy_focus_well(unit.superior)
	_card("上级政府政策 · 保护贸易","查看辖区开关、可用巡逻力量与历史；调舰与军令仍在军事组织页执行。",
		open_policy_tab.bind(unit.superior,focus,PolicyBook.PROTECT_TRADE))
	_pass_defense_entry(unit)

## 防务线入口：军事组织概况页的「军事指挥」卡片（按实际操作者权限显示公开档案或指挥官操作）。
func _pass_defense_entry(unit: MilitaryOrganization) -> void:
	_card("军事指挥 · 舰队与军令","按权限调舰、守站/护航/巡逻/增援/进攻/返航、任务队列与历史；无权者仅见公开档案。",
		open_defense_tab.bind(unit.id, &"", &"fleet"))

## 军事指挥入口：带入组织/政府、当前井与页签，由平板打开 defense 应用（权威 RpgDefense 由 AppManager 绑定）。
func open_defense_tab(org_id: StringName, well_id: StringName = &"", tab: StringName = &"fleet") -> void:
	var request := TabletOpenRequest.new(&"defense", &"link", "")
	if state.governance.governments.has(org_id):
		request.subject = KnowledgeRef.key("faction", org_id)
	elif state.military.has(org_id):
		request.subject = KnowledgeRef.key("military", org_id)
	elif state.equity.companies.has(org_id) or state.people.has(String(org_id)):
		request.subject = OrganizationAccess.key(state, org_id)
	request.well_id = well_id
	request.page = tab
	navigate.emit(request)

func _policy_focus_well(government_id: StringName) -> StringName:
	var wells := state.governance.government_wells(state,government_id)
	if wells.has(state.current_well_id):
		return state.current_well_id
	if not wells.is_empty():
		return wells[0]
	return state.governance.governments[government_id].capital
