class_name InfluenceSheet
extends VBoxContainer

const ENTERPRISE_COLORS := [
	Color("#7caee6"), Color("#d38cf0"), Color("#e88a8a"),
	Color("#9ad16f"), Color("#f0c06c"), Color("#74c9b5"),
]
const OTHER_COLOR := Color("#66777e")

var state: UniverseState
var well_id: StringName
var _company: StringName = &""
var _feedback := ""
var _influence_total := 0

func _ready() -> void:
	%Company.item_selected.connect(func(_i: int) -> void:
		_company = StringName(%Company.get_item_metadata(%Company.selected))
		refresh()
	)
	%Project.pressed.connect(_project)
	%Occupy.pressed.connect(_occupy)
	%Pie.sample_changed.connect(_on_pie_sample)
	var detail: Label = %PieDetail
	var detail_font: Font = detail.get_theme_font("font")
	var detail_size: int = detail.get_theme_font_size("font_size")
	detail.custom_minimum_size.y = ceilf(detail_font.get_height(detail_size) * 3.0)
	resized.connect(_layout)
	_layout()

func _layout() -> void:
	(%Top as BoxContainer).vertical = size.x < 720.0

func bind(s: UniverseState, id: StringName) -> void:
	if state != s or well_id != id:
		_feedback = ""
	state = s
	well_id = id
	refresh()

func refresh() -> void:
	if not state or not well_id:
		return
	_fill_companies()
	var governance := state.governance
	var r := governance.region(well_id)
	if not r:
		%Standings.text = "这处重力井没有地方治权记录。"
		%Breakdown.text = ""
		_influence_total = 0
		%Pie.bind([])
		%Project.disabled = true
		%Occupy.disabled = true
		%Message.text = _feedback
		return
	var parts := PackedStringArray()
	for entry: Dictionary in governance.influence_table(state,well_id):
		parts.append("%s %d" % [
			governance.polity_name(state,StringName(entry.id)),int(entry.score)])
	%Standings.text = "当前影响力  " + (" · ".join(parts) if not parts.is_empty() else "—")
	%Pie.bind(_build_pie_entries(governance,r))
	if r.kind == RegionalState.Authority.GOVERNMENT:
		%Breakdown.text = "政府影响力 %d  =  行政基础 %d + 军事 %d + 经济 %d + 行政 %d" % [
			governance.government_influence(state,r.holder),
			GovernanceService.GOVERNMENT_BASE_INFLUENCE,
			governance.office_effect(state,r.holder,&"military"),
			governance.office_effect(state,r.holder,&"economy"),
			governance.office_effect(state,r.holder,&"administration"),
		]
	else:
		%Breakdown.text = "企业治权基础影响力 %d" % GovernanceService.ENTERPRISE_BASE_INFLUENCE
	var company := _selected_company()
	if company.is_empty():
		%Projection.text = "需要一家玩家控制的在营企业才能投射或接管。"
		%Project.disabled = true
		%Occupy.disabled = true
		%Message.text = _feedback
		return
	var quote := governance.conquest_quote(state,company,well_id)
	var current := governance.influence_of(state,well_id,company)
	var project_cost := GovernanceService.INFLUENCE_PRICE * 5
	%Projection.text = "企业影响力 %d  ·  投射 5 点需 %d Cr%s" % [
		current,project_cost,
		"  ·  接管门槛 %d" % int(quote.required) if quote.ok else "",
	]
	%Project.disabled = current >= GovernanceService.INFLUENCE_LIMIT or state.ledger.cash(company) < project_cost
	%Occupy.disabled = (
		not quote.ok or current < int(quote.required) or state.ledger.cash(company) < int(quote.cost)
		or r.holder == company
	)
	%Message.text = _feedback

func focus_first() -> void:
	if not is_visible_in_tree():
		return
	if %Company.item_count > 0:
		%Company.grab_focus()
	elif not %Project.disabled:
		%Project.grab_focus()
	else:
		%Pie.grab_focus()

func _build_pie_entries(governance: GovernanceService, r: RegionalState) -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	var total := 0
	var company_index := 0
	for row: Dictionary in governance.influence_table(state,well_id):
		var id := StringName(row.id)
		var is_government := governance.governments.has(id)
		var color := OTHER_COLOR
		if is_government:
			color = (governance.governments[id] as GovernmentState).profile.color
		else:
			color = ENTERPRISE_COLORS[company_index % ENTERPRISE_COLORS.size()]
			company_index += 1
		entries.append({
			"id":id, "label":governance.polity_name(state,id), "value":int(row.score),
			"kind":"政府" if is_government else "企业", "holder":id == r.holder, "color":color,
		})
		total += int(row.score)
	_influence_total = total
	if entries.size() <= 5:
		return entries
	var visible: Array[Dictionary] = []
	var keep := {}
	var holder_entry: Dictionary = {}
	for entry in entries:
		if entry.holder:
			holder_entry = entry
		if visible.size() < 4:
			visible.append(entry)
			keep[entry.id] = true
	if not holder_entry.is_empty() and not keep.has(holder_entry.id):
		var removed: Dictionary = visible.pop_back()
		keep.erase(removed.id)
		visible.append(holder_entry)
		keep[holder_entry.id] = true
	var others := 0
	for entry in entries:
		if not keep.has(entry.id):
			others += int(entry.value)
	visible.append({
		"id":&"__others", "label":"其他 %d 个组织" % (entries.size() - visible.size()),
		"value":others, "kind":"其他", "holder":false, "color":OTHER_COLOR,
	})
	return visible

func _on_pie_sample(entry: Dictionary) -> void:
	if entry.is_empty():
		%PieDetail.text = "悬停或点击扇区查看组织、影响力和占比。"
		return
	var share := 100.0 * float(entry.value) / maxf(1.0,float(_influence_total))
	%PieDetail.text = "%s  ·  %s\n影响力 %d  ·  占比 %.1f%%%s" % [
		String(entry.label),String(entry.kind),int(entry.value),share,
		"  ·  当前治权持有者" if bool(entry.holder) else "",
	]

func _fill_companies() -> void:
	%Company.clear()
	var ids: Array[StringName] = []
	var access := OrganizationAccess.new(state)
	for id in state.equity.companies:
		if state.enterprise.company(state,id) and state.governance.majority(state,id,access):
			ids.append(StringName(id))
	ids.sort()
	var selected := -1
	for i in ids.size():
		var id := ids[i]
		%Company.add_item(state.equity.title(id))
		%Company.set_item_metadata(i,id)
		if id == _company:
			selected = i
	if ids.is_empty():
		%Company.add_item("（尚无玩家控制的在营企业）")
		%Company.set_item_metadata(0,&"")
		selected = 0
	elif selected < 0:
		selected = 0
	%Company.select(selected)
	_company = StringName(%Company.get_item_metadata(selected))

func _selected_company() -> StringName:
	if %Company.selected < 0:
		return &""
	return StringName(%Company.get_item_metadata(%Company.selected))

func _project() -> void:
	var company := _selected_company()
	if company.is_empty():
		return
	var result := state.governance.project_influence(state,company,well_id,5)
	_feedback = result.reason
	refresh()

func _occupy() -> void:
	var company := _selected_company()
	if company.is_empty():
		return
	var result := state.governance.occupy(state,company,well_id)
	_feedback = result.reason
	refresh()
