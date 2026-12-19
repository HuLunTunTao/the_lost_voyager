extends VBoxContainer

signal navigate(request: TabletOpenRequest)

const ICONS := {
	"mine": preload("res://resource/ui/tablet/icons/profile.svg"),
	"company": preload("res://resource/ui/tablet/icons/enterprise.svg"),
	"military": preload("res://resource/ui/tablet/icons/starmap.svg"),
}
const TYPES := {"company":"企业", "military":"军事组织", "faction":"政府"}
const GOLD := Color("#f0d490")
const MINT := Color("#89dbcc")
const PALE := Color("#b4ced6")
var state: UniverseState
var subject := "mine"
var section := ""
var _access: OrganizationAccess
var _id: StringName
var _kind := ""
var _animation: Tween

func _ready() -> void:
	%Directory.pressed.connect(_go.bind("mine"))
	%Codex.pressed.connect(func() -> void:
		var request := TabletOpenRequest.new(&"codex",&"link",subject)
		request.page = &"entry"
		navigate.emit(request))
	%Pie.equity_mode = true
	%Pie.sample_changed.connect(_sample)
	refresh()

func open_subject(key: String) -> void:
	subject = key
	section = ""
	%Side.get_node("Scroll").scroll_vertical = 0
	%Content.scroll_vertical = 0
	refresh()

func _go(key: String) -> void:
	navigate.emit(TabletOpenRequest.new(&"organization",&"link",key))

func _select(tab: String) -> void:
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
	%Title.text = "组织管理" if subject == "mine" else OrganizationAccess.title(state,_id)
	%Title.tooltip_text = %Title.text
	%Badge.texture = ICONS.get(_kind)
	%Pie.visible = _kind == "company"
	%Art.visible = _kind in ["mine","faction"]
	%CommandBadge.visible = _kind == "military"
	_clear(%Metrics)
	var tabs := ["概况"]
	match _kind:
		"mine":
			tabs = ["我的组织","个人投资","全部组织"]
			%Subtitle.text = "自由舰长  /  职务与权益"
			%Caption.text = "我的组织\n列出你领导、控股或受托管理的组织。\n\n个人投资\n只统计你直接持有的股份。"
		"faction":
			var gov: GovernmentState = state.governance.governments[_id]
			%Badge.texture = gov.profile.badge
			%Subtitle.text = "政府  /  " + _role(_id)
			%Caption.text = gov.profile.summary
			_budget(gov)
			tabs.append("内阁")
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
	if _kind in ["company","faction"]:
		tabs.append("组织关系")
	%Tabs.visible = tabs.size() > 1
	_clear(%Tabs)
	if section not in tabs:
		section = tabs[0]
	for tab: String in tabs:
		var button := Button.new()
		button.text = tab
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
	_clear(%Rows)
	%Columns.visible = section != "内阁"
	%Cabinet.visible = section == "内阁"
	match section:
		"内阁":
			%Cabinet.bind(state,_id)
		"我的组织","全部组织","个人投资":
			_directory()
		"组织关系":
			_relations()
		"股东":
			for entry: Dictionary in %Pie.entries:
				_link(entry.id,"%.2f%%" % (float(entry.value)/100.0))
			_card("星查查","查看股权穿透与交叉持股",_eye)
		_:
			_overview()
	if _animation:
		_animation.kill()
	var target: Control = %Cabinet if %Cabinet.visible else %Columns
	target.modulate.a = 0.25
	_animation = create_tween().set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_animation.tween_property(target,"modulate:a",1.0,0.22)
	for row: Control in %Rows.get_children():
		row.modulate.a = 0.0
		_animation.parallel().tween_property(row,"modulate:a",1.0,0.20).set_delay(mini(row.get_index(),6)*0.035)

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
	style.set_content_margin_all(12)
	style.border_width_left = 3
	style.border_color = MINT if action.is_valid() else Color("#49626e")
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

func _directory() -> void:
	for group: Dictionary in [state.governance.governments,state.equity.companies,state.military]:
		var started := false
		for id in group:
			var key := OrganizationAccess.key(state,id)
			if key.is_empty():
				continue
			var co: CompanyState = state.equity.companies.get(id)
			var unit: MilitaryOrganization = state.military.get(id)
			var units := float(state.equity.owners.get(id,{}).get("player",0))
			if section == "我的组织" and not (_access.controls(id) or (co and (co.manager == "player" or units == EquityGraph.TOTAL / 2.0)) or (unit and _access.commands(unit))):
				continue
			if section == "个人投资" and units <= 0:
				continue
			if not started:
				_heading(TYPES[key.get_slice("/",0)])
				started = true
			_link(id,"个人持股 %.2f%%" % (units/100.0) if section == "个人投资" else _role(id))
	if section == "我的组织":
		for region: RegionalState in state.governance.regions.values():
			if region.administrator == &"player" and state.governance.can_manage(state,region):
				_region(region)
	if %Rows.get_child_count() == 0:
		_heading("暂无个人持股" if section == "个人投资" else "尚未担任组织职务")
		_label(%Rows,"在「全部组织」中查阅政府、企业和军事组织的公开档案。")

func _region(region: RegionalState) -> void:
	var status := "正式辖区" if region.kind == RegionalState.Authority.GOVERNMENT else "企业治权"
	if not region.recognized:
		status += " · 未获承认"
	if region.deadline >= 0:
		status += " · 剩余 %d 周期" % maxi(0,region.deadline-state.economy.cycle)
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
				_link(unit.superior,"直属上级")
				_sources(unit.superior)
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
			return
		"faction":
			var gov: GovernmentState = state.governance.governments[_id]
			_heading("政府首脑")
			_card(OrganizationAccess.title(state,gov.leader),"首府 · "+state.get_well(gov.capital).display_name if not gov.capital.is_empty() else "未设首府")
		"company":
			_company()
	var count := 0
	for region: RegionalState in state.governance.regions.values():
		if region.holder != _id:
			continue
		if count == 0:
			_heading("辖区" if _kind == "faction" else "区域治权")
		count += 1
		_region(region)
	_units()

func _company() -> void:
	var co: CompanyState = state.equity.companies[_id]
	var fleet := state.enterprise.assets(state,_id)
	if not co.managed:
		_heading("企业概况")
		_card("经营成果","营业损益 %+d Cr    合并损益 %+.2f Cr" % [co.operating_result,co.consolidated_result])
		_investments()
	_sources(_id)
	if co.managed:
		_heading("企业管理")
		var manager := OrganizationAccess.title(state,co.manager)
		if state.enterprise.authorized(state,_id,_access):
			_manage("人事","经理 · "+manager,&"people")
			_manage("财务","余额 %d Cr    累计分红 %d Cr" % [state.ledger.cash(_id),co.paid],&"money")
		else:
			_card("经理 · "+manager,co.status)
	if not fleet.is_empty() or co.stats.ships > 0:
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
	_investments()
	if %Rows.get_child_count() == 0:
		_label(%Rows,"暂无公开组织关系")

func _investments() -> void:
	var started := false
	for child in state.equity.companies:
		var units := float(state.equity.shareholders(child).get(_id,0))
		if units > 0 and state.equity.visible(child):
			if not started:
				_heading("对外投资")
				started = true
			_link(child,"持股 %.2f%%" % (units/100.0))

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

func _budget(gov: GovernmentState) -> void:
	var total := state.governance.government_balance(state,_id)
	_label(%Metrics,"辖区金库合计    %d Cr" % total,GOLD,21)
	for region: RegionalState in state.governance.regions.values():
		if region.holder != _id or region.kind != RegionalState.Authority.GOVERNMENT:
			continue
		var cash := state.ledger.cash(region.treasury)
		_label(%Metrics,"%s    %d Cr" % [state.get_well(region.well).display_name,cash])
		var bar := ProgressBar.new()
		bar.custom_minimum_size.y = 8
		bar.show_percentage = false
		bar.max_value = maxi(total,1)
		var fill := StyleBoxFlat.new()
		fill.bg_color = gov.profile.color
		bar.add_theme_stylebox_override("fill",fill)
		%Metrics.add_child(bar)
		bar.create_tween().tween_property(bar,"value",float(cash),0.42).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	if _access.controls(_id):
		_label(%Metrics,"政府持股账户    %d Cr" % state.ledger.cash(_id),MINT)
