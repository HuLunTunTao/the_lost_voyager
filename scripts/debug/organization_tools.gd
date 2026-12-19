extends VBoxContainer

signal inspect_requested(subject: String)
signal status_changed(message: String)

const HOLDING := &"debug_holding"
const FREIGHT := &"debug_freight"
const GUARD := &"debug_guard"
const PLAYER := &"player"
const PRESETS := [
	["政府联合控股 55%", "就任所选政府首脑。政府持有控股公司 60%，政府与控股公司分别持有运输企业 25% 和 30%。"],
	["政府逐层控股", "就任所选政府首脑。政府持有控股公司 60%，控股公司持有运输企业 70%。"],
	["个人控股 65%", "玩家持有运输企业 65%，其余由小胡持有。"],
	["各持一半 50%", "玩家与小胡各持一半，可在股东会提议任免，50% 不能独自通过；控制权不向下传递。"],
	["少数股东 10%", "玩家拥有少数股权，无控股权。"],
	["无持股", "小胡全资持有运输企业。可单独切换经理职务。"],
]

var state: UniverseState

func _ready() -> void:
	for id in state.governance.governments:
		_add(%Gov,id)
	for preset: Array in PRESETS:
		%Preset.add_item(preset[0])
	%Preset.item_selected.connect(func(_i: int) -> void: _preview())
	%Gov.item_selected.connect(func(_i: int) -> void: _refresh())
	%Unit.item_selected.connect(func(_i: int) -> void: _refresh())
	%Lead.pressed.connect(_lead)
	%GovPage.pressed.connect(func() -> void: _open(_selected(%Gov)))
	%Apply.pressed.connect(_apply)
	%ParentPage.pressed.connect(_open.bind(HOLDING))
	%FirmPage.pressed.connect(_open.bind(FREIGHT))
	%Manager.pressed.connect(_manager)
	%Ship.pressed.connect(_ship)
	%Profit.pressed.connect(_profit)
	%Command.pressed.connect(_command)
	%UnitPage.pressed.connect(func() -> void: _open(_selected(%Unit)))
	%Reassign.pressed.connect(_reassign)
	%Browse.pressed.connect(inspect_requested.emit.bind("mine"))
	visibility_changed.connect(_shown)
	%Preset.select(state.get_meta(&"debug_equity_preset",0))
	_select(%Gov,state.get_meta(&"debug_government",&""))
	_preview()
	_reload()

func _shown() -> void:
	if is_visible_in_tree():
		_reload()

func _preview() -> void:
	%Preview.text = PRESETS[%Preset.selected][1]

func _selected(picker: OptionButton) -> StringName:
	return picker.get_item_metadata(picker.selected) if picker.selected >= 0 else &""

func _add(picker: OptionButton, id: StringName) -> void:
	picker.add_item(OrganizationAccess.title(state,id) if id else "独立建制")
	picker.set_item_metadata(picker.item_count-1,id)

func _select(picker: OptionButton, id: StringName) -> void:
	for i in picker.item_count:
		if picker.get_item_metadata(i) == id:
			picker.select(i)
			return
	picker.select(0 if picker.item_count else -1)

func _reload() -> void:
	var previous := _selected(%Unit)
	if previous.is_empty():
		previous = state.get_meta(&"debug_unit",&"")
	%Unit.clear()
	for id in state.military:
		_add(%Unit,id)
	_select(%Unit,previous)
	%Superior.clear()
	_add(%Superior,&"")
	for id in state.governance.governments:
		_add(%Superior,id)
	for id in state.equity.companies:
		if state.equity.visible(id):
			_add(%Superior,id)
	_refresh()

func _refresh() -> void:
	var gov: GovernmentState = state.governance.governments[_selected(%Gov)]
	%Lead.text = "卸任首脑" if gov.leader == PLAYER else "就任首脑"
	var access := OrganizationAccess.new(state)
	var co: CompanyState = state.equity.companies.get(FREIGHT)
	%Sample.visible = co != null
	%Rights.text = "首次应用创建两家测试企业和一支直属警备队。"
	if co:
		var units := float(state.equity.owners[FREIGHT].get(PLAYER,0))
		%Rights.text = "运输企业 · 个人 %.2f%% · %s · %d 艘货船" % [
			units/100.0,"已控股" if access.controls(FREIGHT) else "未控股",state.enterprise.assets(state,FREIGHT).size()]
		%Manager.text = "卸任经理" if co.manager == PLAYER else "兼任经理"
		%Manager.disabled = co.manager not in ["","player"]
		%Ship.disabled = co.manager != PLAYER
	var unit: MilitaryOrganization = state.military[_selected(%Unit)]
	%Command.text = "卸任" if unit.commander == PLAYER else "就任"
	%Command.disabled = unit.commander not in [&"",PLAYER]
	%CommandInfo.text = "%s · %s · %s" % [unit.office,OrganizationAccess.title(state,unit.commander),
		"本人指挥" if unit.commander == PLAYER else "上级控制" if access.commands(unit) else "无控制权"]
	_select(%Superior,unit.superior)
	state.set_meta(&"debug_unit",unit.id)
	state.set_meta(&"debug_government",gov.profile.id)

func _open(id: StringName) -> void:
	inspect_requested.emit(OrganizationAccess.key(state,id))

func _changed(message: String) -> void:
	state.knowledge_changed.emit()
	state.market_changed.emit()
	_refresh()
	status_changed.emit(message)

func _lead() -> void:
	var id := _selected(%Gov)
	var gov: GovernmentState = state.governance.governments[id]
	gov.leader = StringName("administration_"+String(id)) if gov.leader == PLAYER else PLAYER
	_changed("政府首脑 · "+OrganizationAccess.title(state,gov.leader))

func _create_company(id: StringName, title: String) -> void:
	if state.equity.companies.has(id):
		return
	var co := CompanyState.new(id,title)
	co.managed = id == FREIGHT
	state.equity.companies[id] = co
	state.ledger.open(id)
	state.ledger.external(id,10000,"组织调试启动金")

func _apply() -> void:
	var id := _selected(%Gov)
	var preset: int = %Preset.selected
	state.set_meta(&"debug_equity_preset",preset)
	_create_company(HOLDING,"远航控股（测试）")
	_create_company(FREIGHT,"远航运输（测试）")
	if not state.military.has(GUARD):
		state.military[GUARD] = MilitaryOrganization.new(GUARD,"远航警备队（测试）",FREIGHT,"警备队长")
	var owners := state.equity.owners
	owners[HOLDING] = {"xiaohu":10000.0}
	if preset <= 1:
		state.governance.governments[id].leader = PLAYER
		owners[HOLDING] = {id:6000.0,"xiaohu":4000.0}
		owners[FREIGHT] = {id:2500.0,HOLDING:3000.0,"xiaohu":4500.0} if preset == 0 else {HOLDING:7000.0,"xiaohu":3000.0}
	else:
		var units := float([6500,5000,1000,0][preset-2])
		owners[FREIGHT] = {"xiaohu":EquityGraph.TOTAL-units}
		if units > 0:
			owners[FREIGHT]["player"] = units
	state.equity.invalidate()
	state.corporate_governance.discard_company(state,FREIGHT)
	state.corporate_governance.discard_company(state,HOLDING)
	_reload()
	_select(%Unit,GUARD)
	_changed("已应用 · "+PRESETS[preset][0]+"。已有经理和资产保留。")

func _manager() -> void:
	var co: CompanyState = state.equity.companies[FREIGHT]
	if co.manager not in ["","player"]:
		return
	co.manager = "" if co.manager == PLAYER else "player"
	state.governance.manager_changed(state,FREIGHT)
	_changed("运输企业经理 · "+OrganizationAccess.title(state,co.manager))

func _ship() -> void:
	var result := state.enterprise.buy_ship(state,"player",FREIGHT,state.current_well_id,state.enterprise.quote(state))
	_changed(result.reason)

func _profit() -> void:
	if not state.ledger.external(FREIGHT,1000,"组织调试利润"):
		status_changed.emit("测试利润入账失败")
		return
	var co: CompanyState = state.equity.companies[FREIGHT]
	co.realized += 1000
	state.equity.settle(FREIGHT,1000)
	_changed("已入账 1000 Cr · 目前可分红 %d Cr" % state.enterprise.distributable(state,co))

func _command() -> void:
	var unit: MilitaryOrganization = state.military[_selected(%Unit)]
	if unit.commander not in [&"",PLAYER]:
		return
	unit.commander = &"" if unit.commander == PLAYER else PLAYER
	_changed(unit.title+" · "+unit.office+" · "+OrganizationAccess.title(state,unit.commander))

func _reassign() -> void:
	var unit: MilitaryOrganization = state.military[_selected(%Unit)]
	unit.superior = _selected(%Superior)
	_changed(unit.title+" · "+%Superior.text)
