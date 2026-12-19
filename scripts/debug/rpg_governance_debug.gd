class_name RpgGovernanceDebug
extends VBoxContainer

## 仅在调试面板。命令作用于当前显示的正式或隔离会话，不改场景资源。
var original: UniverseState
var sample: UniverseState
var search := LineEdit.new()
var picker := OptionButton.new()
var summary := Label.new()
var notice := Label.new()
var role_picker := OptionButton.new()
var source_picker := OptionButton.new()
var candidate_picker := OptionButton.new()
var payer_picker := OptionButton.new()
var company_picker := OptionButton.new()
var well: StringName = &"shattered_rim"
var _company: StringName = &""
const ROLE_TITLES := {&"military":"军事负责人", &"economy":"经济负责人", &"administration":"行政负责人"}
const SOURCE_TITLES := {&"public":"公共招聘", &"retainer":"门客", &"invite":"邀请 NPC"}
const PAYER_TITLES := {&"treasury":"政府金库", &"personal":"个人支付"}

func _ready() -> void:
	add_theme_constant_override("separation", 10)
	search.placeholder_text = "搜索治理区域名、站名或 ID"
	search.clear_button_enabled = true
	search.text_changed.connect(func(_text: String) -> void: _fill_picker())
	add_child(search)
	add_child(picker)
	picker.item_selected.connect(func(i: int): well=picker.get_item_metadata(i); _refresh())
	add_child(summary)
	summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(notice)
	notice.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	notice.add_theme_color_override("font_color", Color("#efc27c"))
	_option_row("岗位",role_picker)
	for role in GovernanceService.OFFICE_ORDER:
		role_picker.add_item(ROLE_TITLES[role])
		role_picker.set_item_metadata(role_picker.item_count-1,role)
	role_picker.select(0)
	_option_row("来源",source_picker)
	for source in GovernanceService.OFFICE_SOURCES:
		source_picker.add_item(SOURCE_TITLES[source])
		source_picker.set_item_metadata(source_picker.item_count-1,source)
	source_picker.select(0)
	_option_row("人选",candidate_picker)
	source_picker.item_selected.connect(func(_i: int) -> void: _fill_candidates())
	_option_row("薪资",payer_picker)
	for payer in GovernanceService.OFFICE_PAYERS:
		payer_picker.add_item(PAYER_TITLES[payer])
		payer_picker.set_item_metadata(payer_picker.item_count-1,payer)
	payer_picker.select(0)
	_option_row("企业",company_picker)
	company_picker.item_selected.connect(func(_i: int) -> void:
		_company = StringName(company_picker.get_item_metadata(company_picker.selected))
		_refresh()
	)
	_button("玩家就任/恢复当前政府首脑", _toggle_player_leader)
	_button("任命所选负责人", _appoint_office)
	_button("撤任所选岗位", _dismiss_office)
	_button("所选企业投射 +10 影响力（公司支付）", _project_company)
	_button("当前政府投射 +5 影响力（首府金库支付）", _project_government)
	_button("所选企业 +10 测试影响力（不扣款）", _force_company_influence)
	_button("清空当前井测试影响力", _clear_influence)
	_button("所选企业强制接管当前井", _occupy)
	_button("切回正式会话（可修改）", func(): sample=null; _refresh())
	_button("隔离新局 · 快进至申请窗口", _window)
	_button("隔离新局 · 推进 30 周期（观察预算）", _periods.bind(30))
	_button("隔离新局 · ISA 交接至赤铁自治政府", _transfer)
	_refresh()

func _option_row(caption: String, option: OptionButton) -> void:
	var row := HBoxContainer.new()
	var label := Label.new()
	label.text = caption
	label.custom_minimum_size = Vector2(64,0)
	row.add_child(label)
	option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(option)
	add_child(row)

func _fill_picker() -> void:
	var query := search.text.strip_edges().to_lower()
	picker.clear()
	var selected := -1
	for id: StringName in original.governance.regions:
		var definition := original.get_well(id)
		if not definition:
			continue
		if not query.is_empty():
			var haystack := "%s %s %s" % [definition.display_name,definition.station_name,String(id)]
			if not haystack.to_lower().contains(query):
				continue
		picker.add_item(definition.display_name)
		picker.set_item_metadata(picker.item_count-1,id)
		if id == well:
			selected = picker.item_count-1
	if selected < 0 and picker.item_count > 0:
		well = picker.get_item_metadata(0)
		selected = 0
	if selected >= 0:
		picker.select(selected)
	_refresh()

func _fill_candidates() -> void:
	var world := _world()
	var previous := _selected_candidate()
	candidate_picker.clear()
	var selected := -1
	var index := 0
	for id in world.governance.office_candidates(world,_selected_source()):
		var person: PersonState = world.people.get(id)
		if not person:
			continue
		candidate_picker.add_item("%s · 军 %d 经 %d 行 %d" % [
			person.title,person.military_skill,person.economy_skill,person.administration_skill])
		candidate_picker.set_item_metadata(index,id)
		if previous == StringName(id):
			selected = index
		index += 1
	if index == 0:
		candidate_picker.add_item("（当前来源无人可任命）")
		candidate_picker.set_item_metadata(0,&"")
		selected = 0
	elif selected < 0:
		selected = 0
	candidate_picker.select(selected)

func _fill_companies() -> void:
	var world := _world()
	company_picker.clear()
	var ids: Array[StringName] = []
	for id: StringName in world.equity.companies:
		if world.enterprise.company(world,id):
			ids.append(id)
	ids.sort()
	var selected := -1
	for i in ids.size():
		var id := ids[i]
		company_picker.add_item(world.equity.title(id))
		company_picker.set_item_metadata(i,id)
		if id == _company:
			selected = i
	if ids.is_empty():
		company_picker.add_item("（尚无玩家在营企业）")
		company_picker.set_item_metadata(0,&"")
		selected = 0
	elif selected < 0:
		selected = 0
	company_picker.select(selected)
	_company = StringName(company_picker.get_item_metadata(selected))

func _selected_role() -> StringName:
	return StringName(role_picker.get_item_metadata(role_picker.selected)) if role_picker.selected >= 0 else &""

func _selected_source() -> StringName:
	return StringName(source_picker.get_item_metadata(source_picker.selected)) if source_picker.selected >= 0 else &""

func _selected_candidate() -> StringName:
	return StringName(candidate_picker.get_item_metadata(candidate_picker.selected)) if candidate_picker.selected >= 0 else &""

func _selected_payer() -> StringName:
	return StringName(payer_picker.get_item_metadata(payer_picker.selected)) if payer_picker.selected >= 0 else &""

func _selected_company() -> StringName:
	return StringName(company_picker.get_item_metadata(company_picker.selected)) if company_picker.selected >= 0 else &""

func _button(title: String, callback: Callable) -> Button:
	var item := Button.new()
	item.text = title
	add_child(item)
	item.pressed.connect(callback)
	return item

func _world() -> UniverseState:
	return sample if sample else original

func _government() -> GovernmentState:
	var world := _world()
	var r := world.governance.region(well)
	if not r or r.kind != RegionalState.Authority.GOVERNMENT:
		return null
	return world.governance.governments.get(r.holder) as GovernmentState

func _say(text: String) -> void:
	notice.text = text

func _toggle_player_leader() -> void:
	var world := _world()
	var government := _government()
	if not government:
		_say("当前井不是政府治权，不能任命政府首脑。")
		return
	if government.leader == &"player":
		var fallback := StringName("administration_" + String(government.profile.id))
		if not world.people.has(String(fallback)):
			_say("没有可恢复的 NPC 首脑。")
			return
		government.leader = fallback
		_say("已恢复 NPC 首脑：" + world.people[String(fallback)].title)
	else:
		government.leader = &"player"
		_say("玩家已就任该政府首脑。")
	world.market_changed.emit()
	_refresh()

func _appoint_office() -> void:
	var world := _world()
	var government := _government()
	if not government:
		_say("当前井没有政府内阁。")
		return
	if _selected_candidate().is_empty():
		_say("请选择候选人。")
		return
	var result := world.governance.appoint_office(
		world,government.leader,government.profile.id,_selected_role(),
		String(_selected_candidate()),_selected_source(),_selected_payer())
	_say(result.reason)
	_refresh()

func _dismiss_office() -> void:
	var world := _world()
	var government := _government()
	if not government:
		_say("当前井没有政府内阁。")
		return
	var result := world.governance.dismiss_office(world,government.leader,government.profile.id,_selected_role())
	_say(result.reason)
	_refresh()

func _project_company() -> void:
	var company := _selected_company()
	if company.is_empty():
		_say("请先选择玩家在营企业。")
		return
	var result := _world().governance.project_influence(_world(),company,well,10)
	_say(result.reason)
	_refresh()

func _project_government() -> void:
	var world := _world()
	var government := _government()
	if not government:
		_say("当前井没有政府治权。")
		return
	var result := world.governance.project_influence(world,government.profile.id,well,5)
	_say(result.reason)
	_refresh()

func _force_company_influence() -> void:
	var world := _world()
	var company := _selected_company()
	if company.is_empty():
		_say("请先选择玩家在营企业。")
		return
	var before := world.governance.influence_of(world,well,company)
	var add := mini(10,GovernanceService.INFLUENCE_LIMIT - before)
	if add <= 0:
		_say("该企业在此井的影响力已达上限。")
		return
	if not world.governance.influence_points.has(well):
		world.governance.influence_points[well] = {}
	var bonus: Dictionary = world.governance.influence_points[well]
	bonus[company] = int(bonus.get(company,0)) + add
	_say("已为 %s 增加 %d 点测试影响力。" % [world.equity.title(company),add])
	world.market_changed.emit()
	_refresh()

func _clear_influence() -> void:
	var world := _world()
	world.governance.influence_points.erase(well)
	_say("已清空当前井的额外影响力。")
	world.market_changed.emit()
	_refresh()

func _occupy() -> void:
	var world := _world()
	var company := _selected_company()
	if company.is_empty():
		_say("请先选择玩家在营企业。")
		return
	var result := world.governance.occupy(world,company,well)
	_say(result.reason)
	_refresh()

func _sample() -> UniverseState:
	if not sample: sample=UniverseState.create_new()
	return sample

func _window() -> void:
	var world := _sample()
	var r := world.governance.region(GovernanceService.RIM)
	var cycles := maxi(0,r.deadline-GovernanceService.WINDOW-world.clock.cycle)
	world.advance_time(cycles*GameClock.PERIOD)
	_refresh()

func _periods(count: int) -> void:
	_sample().advance_time(count*GameClock.PERIOD)
	_refresh()

func _transfer() -> void:
	var world := _sample()
	world.governance.force_transfer(world,well,&"iron_civil")
	_refresh()

func _refresh() -> void:
	var world := _world()
	if picker.item_count == 0:
		summary.text = "没有匹配的治理区域。"
		return
	var r := world.governance.region(well)
	if not r:
		summary.text = "当前井没有地方治权记录。"
		return
	_fill_candidates()
	_fill_companies()
	var influence_parts := PackedStringArray()
	for entry: Dictionary in world.governance.influence_table(world,well):
		influence_parts.append("%s %d" % [
			world.governance.polity_name(world,StringName(entry.id)),int(entry.score)])
	var text := "%s · T+%d · %s · 任期 %d\n截止 T+%d · 实际风险 %d · 金库 %s\n%s\n%s\n%s" % [
		"隔离试验" if sample else "正式会话",world.clock.cycle,
		world.get_controlling_faction(well).display_name,r.term,r.deadline,world.get_well_danger(well),
		GovernanceMoney.amount(world.ledger.cash(r.treasury)),r.note,
		" · ".join(influence_parts) if not influence_parts.is_empty() else "区域影响力：无",
		"治权来源：%s%s" % [String(r.authority_source)," · 未获承认" if not r.recognized else ""],
	]
	if r.kind == RegionalState.Authority.GOVERNMENT:
		var government: GovernmentState = world.governance.governments.get(r.holder)
		if government:
			var leader: PersonState = world.people.get(String(government.leader))
			text += "\n政府首脑：%s · 政府影响力 %d" % [
				leader.title if leader else "空缺",world.governance.government_influence(world,r.holder)]
			for role in GovernanceService.OFFICE_ORDER:
				var holder: PersonState = world.governance.office_holder(world,r.holder,role)
				text += "\n%s：%s" % [
					ROLE_TITLES[role],
					"空缺" if not holder else "%s（影响力 +%d）" % [holder.title,world.governance.office_effect(world,r.holder,role)],
				]
	elif r.kind == RegionalState.Authority.ENTERPRISE:
		text += "\n企业治权：%s%s" % [world.equity.title(r.holder),"（强制接管）" if r.authority_source == &"conquest" else ""]
	var company := _selected_company()
	if not company.is_empty():
		var quote := world.governance.conquest_quote(world,company,well)
		if quote.ok:
			text += "\n强制接管：现有 %d，门槛 %d，费用 %d Cr" % [
				int(quote.current),int(quote.required),int(quote.cost)]
	summary.text = text
