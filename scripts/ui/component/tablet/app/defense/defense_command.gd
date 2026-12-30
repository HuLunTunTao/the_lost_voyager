class_name RpgDefensePanel
extends VBoxContainer

## 平板「军事指挥」页：部队与调舰、下达任务（预览后确认）、任务队列（追加/重排/替换/撤回）、政府驻防。
## 只调用 RpgDefense / OrganizationAccess 公开接口，不直接改船位或世界状态；无权者仅见公开档案且操作被禁用。
signal navigate(request: TabletOpenRequest)
signal notice(text: String)

const Defense := preload("res://scripts/rpg/rpg_defense.gd")
const NetGateway := preload("res://scripts/net/rpg_net_gateway.gd")
const KINDS := [&"guard", &"escort", &"patrol", &"reinforce", &"attack", &"return"]
const KIND_LABELS := {"guard": "守站", "escort": "护航", "patrol": "巡逻", "reinforce": "增援", "attack": "进攻", "return": "返航整补"}
const ORG_KIND_LABELS := {"government": "政府军", "company": "企业军", "independent": "独立部队", "criminal": "犯罪组织",
	"pirate": "海盗团"}
const TABS := [["fleet", "部队与调舰"], ["order", "下达任务"], ["queue", "任务队列"], ["garrison", "驻防"]]
const ON_FAIL_VALUES := ["abort", "next", "return"]

var _state: UniverseState
var _defense: Defense
var _actor: StringName = &"player"
var _org_id: StringName = &""
var _tab := "fleet"
var _selected_ships: Array = []
var _ship_checks: Dictionary = {}
var _filling := false
var _last_preview: Dictionary = {}
var _last_draft: Dictionary = {}
var _government: StringName = &""
var _garrison_station: StringName = &""
var _connected := false
var _net_connected := false

func _ready() -> void:
	if _connected:
		return
	_connected = true
	(%Refresh as Button).pressed.connect(refresh)
	(%Org as OptionButton).item_selected.connect(_on_org_selected)
	(%WellFilter as OptionButton).item_selected.connect(func(_i: int) -> void: _rebuild_fleet())
	(%TaskKind as OptionButton).item_selected.connect(_on_task_kind)
	(%TaskWell as OptionButton).item_selected.connect(_on_task_well)
	(%TaskStation as OptionButton).item_selected.connect(func(_i: int) -> void: _update_preview())
	(%EscortConvoy as OptionButton).item_selected.connect(func(_i: int) -> void: _update_preview())
	(%AttackTarget as OptionButton).item_selected.connect(func(_i: int) -> void: _update_preview())
	(%Duration as SpinBox).value_changed.connect(func(_v: float) -> void: _update_preview())
	(%Hold as CheckBox).toggled.connect(func(_p: bool) -> void: _update_preview())
	(%OnFail as OptionButton).item_selected.connect(func(_i: int) -> void: _update_preview())
	(%Emergency as CheckBox).toggled.connect(func(_p: bool) -> void: _update_preview())
	(%EmergencyDeadline as SpinBox).value_changed.connect(func(_v: float) -> void: _update_preview())
	(%Relief as CheckBox).toggled.connect(func(_p: bool) -> void: _update_preview())
	(%Submit as Button).pressed.connect(_on_submit)
	(%Append as Button).pressed.connect(_on_append)
	(%Replace as Button).pressed.connect(_on_replace)
	(%Queue as OptionButton).item_selected.connect(func(_i: int) -> void: _on_queue_selected())
	(%Up as Button).pressed.connect(_on_reorder.bind(-1))
	(%Down as Button).pressed.connect(_on_reorder.bind(1))
	(%Withdraw as Button).pressed.connect(_on_withdraw)
	(%Government as OptionButton).item_selected.connect(_on_government_selected)
	(%Requirement as OptionButton).item_selected.connect(func(_i: int) -> void: _on_requirement_selected())
	(%ApplyGarrison as Button).pressed.connect(_on_apply_garrison)
	(%Draft as Button).pressed.connect(_on_draft)
	(%RequestReinforce as Button).pressed.connect(_on_request_reinforce)
	(%ViewOrg as Button).pressed.connect(_on_view_org)
	_build_static_choices()
	_build_tabs()
	_ensure_net_signals()
	if _state != null:
		refresh()

func _build_static_choices() -> void:
	var kind: OptionButton = %TaskKind
	kind.clear()
	for k in KINDS:
		kind.add_item(String(KIND_LABELS[k]))
		kind.set_item_metadata(kind.item_count - 1, k)
	var fail: OptionButton = %OnFail
	fail.clear()
	fail.add_item("中止并失败")
	fail.add_item("跳过下一段")
	fail.add_item("失败后返航整补")
	var prio: OptionButton = %Priority
	prio.clear()
	prio.add_item("常规")
	prio.add_item("重点")
	prio.add_item("要塞")

func _build_tabs() -> void:
	var tabs: HFlowContainer = %Tabs
	for child in tabs.get_children():
		tabs.remove_child(child)
		child.queue_free()
	for row in TABS:
		var button := Button.new()
		button.name = "Tab_" + String(row[0])
		button.text = String(row[1])
		button.pressed.connect(_set_tab.bind(String(row[0])))
		tabs.add_child(button)

## 绑定世界状态与防务服务；不传 defense 时使用 RpgDefense.of(state)，都没有则建只读临时实例。
func bind(state: UniverseState, defense: Defense = null, actor: StringName = &"player") -> void:
	_state = state
	_actor = actor
	_defense = defense
	if _defense == null:
		_defense = Defense.of(state)
	if _defense == null:
		push_warning("RpgDefensePanel: 世界状态未注入 defense，面板使用临时实例（不会持久化）")
		_defense = Defense.new()
		_defense.setup(state)
	_selected_ships.clear()
	_org_id = &""
	_ensure_net_signals()
	refresh()

func defense_service() -> Defense:
	return _defense

## 平板跳转入口：subject 可为 military/<org>、faction/<gov> 或组织 ID；page 可为 fleet/order/queue/garrison；
## well_id 用于驻防页定位该井的驻防站。不改变数据，只切换选择并刷新。
func open_request(request: TabletOpenRequest) -> void:
	if request == null or _state == null or _defense == null:
		return
	var target_org: StringName = &""
	var target_gov: StringName = &""
	if not request.subject.is_empty():
		var parts := KnowledgeRef.parse(request.subject)
		var raw_id := StringName(parts[1] if parts.size() == 2 else request.subject)
		if _state.governance.governments.has(raw_id):
			target_gov = raw_id
		elif _defense.orgs.has(raw_id):
			target_org = raw_id
		elif _state.military.has(raw_id):
			target_org = raw_id
	if target_org.is_empty() and not target_gov.is_empty():
		target_org = _org_for_government(target_gov)
	if not target_org.is_empty() and _defense.orgs.has(target_org):
		_org_id = target_org
		_selected_ships.clear()
	var superior := StringName(_org_meta().get("superior", &""))
	if not target_gov.is_empty():
		_government = target_gov
	elif _state.governance.governments.has(superior):
		_government = superior
	if not request.well_id.is_empty() and not _government.is_empty():
		var station_id := _requirement_for_well(request.well_id, _government)
		if not station_id.is_empty():
			_garrison_station = station_id
	var tab := String(request.page)
	if tab in ["fleet", "order", "queue", "garrison"]:
		_tab = tab
	refresh()
	if not _org_id.is_empty():
		_say("军事指挥：" + OrganizationAccess.title(_state, _org_id), false)

## 外部（组织页/通知）跳转的便捷入口。
func open_organization(org_id: StringName, tab: String = &"fleet", well_id: StringName = &"") -> void:
	var key := OrganizationAccess.key(_state, org_id)
	var request := TabletOpenRequest.new(&"defense", &"link", key)
	request.page = StringName(tab)
	request.well_id = well_id
	open_request(request)

func _org_for_government(government_id: StringName) -> StringName:
	var fallback: StringName = &""
	for id in _defense.orgs:
		var meta: Dictionary = _defense.orgs[id]
		if meta.get("kind", &"") == &"government" and meta.get("superior", &"") == government_id:
			if id == &"qiming_guard":
				return id
			if fallback.is_empty():
				fallback = id
	return fallback

func _requirement_for_well(well_id: StringName, government_id: StringName) -> StringName:
	if _defense == null:
		return &""
	for station_id in _defense.garrison.requirements:
		var req: Dictionary = _defense.garrison.requirements[station_id]
		if StringName(req.get("well", &"")) == well_id and StringName(req.get("government", &"")) == government_id:
			return StringName(station_id)
	return &""

func _set_tab(tab: String) -> void:
	_tab = tab
	(%FleetTab as VBoxContainer).visible = tab == "fleet"
	(%OrderTab as VBoxContainer).visible = tab == "order"
	(%QueueTab as VBoxContainer).visible = tab == "queue"
	(%GarrisonTab as VBoxContainer).visible = tab == "garrison"
	for button: Button in (%Tabs as HFlowContainer).get_children():
		button.theme_type_variation = &"Active" if button.name == "Tab_" + tab else &""
	match tab:
		"fleet":
			_rebuild_fleet()
		"order":
			_update_preview()
		"queue":
			_rebuild_queue()
		"garrison":
			_rebuild_garrison()

func active_tab() -> String:
	return _tab

func _say(text: String, announce: bool = true) -> void:
	(%Notice as Label).text = text
	if announce:
		notice.emit(text)

func refresh() -> void:
	if _state == null or _defense == null or not is_node_ready():
		return
	_fill_orgs()
	var org_opt: OptionButton = %Org
	var index := org_opt.selected
	if index >= 0 and index < org_opt.item_count:
		_org_id = StringName(org_opt.get_item_metadata(index))
	_render_org()

func _fill_orgs() -> void:
	var org_opt: OptionButton = %Org
	_filling = true
	org_opt.clear()
	var ids: Array = []
	for id in _state.military:
		if _defense.orgs.has(id):
			ids.append(id)
	for id in _defense.orgs:
		if not _state.military.has(id) and _defense.orgs[id].get("kind", &"") in [&"government", &"company", &"independent"]:
			ids.append(id)
	var extras: Array = []
	for id in _defense.orgs:
		if not ids.has(id):
			extras.append(id)
	extras.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	ids.append_array(extras)
	var selected := -1
	for id in ids:
		var meta: Dictionary = _defense.orgs[id]
		var kind_text := String(meta.get("kind", &""))
		var label := "%s  ·  %s" % [String(meta.get("title", String(id))), String(ORG_KIND_LABELS.get(kind_text, kind_text))]
		if meta.get("status", &"active") == &"collapsed":
			label += "（已覆灭）"
		org_opt.add_item(label)
		org_opt.set_item_metadata(org_opt.item_count - 1, id)
		if id == _org_id:
			selected = org_opt.item_count - 1
	if selected < 0 and org_opt.item_count > 0:
		selected = 0
		if _state.military.has(&"qiming_guard"):
			for i in org_opt.item_count:
				if StringName(org_opt.get_item_metadata(i)) == &"qiming_guard":
					selected = i
					break
	if selected >= 0:
		org_opt.select(selected)
		_filling = false
		_org_id = StringName(org_opt.get_item_metadata(selected))
	_filling = false

func _on_org_selected(index: int) -> void:
	if _filling:
		return
	_org_id = StringName((%Org as OptionButton).get_item_metadata(index))
	_selected_ships.clear()
	_render_org()

func _can_command() -> bool:
	return _state != null and not _org_id.is_empty() and OrganizationAccess.can_command_org(_state, _org_id, _actor)

func _org_meta() -> Dictionary:
	return _defense.orgs.get(_org_id, {}) if _defense != null else {}

func _render_org() -> void:
	var meta := _org_meta()
	if meta.is_empty():
		return
	var can_command := _can_command()
	var role: Label = %Role
	role.text = "指挥官 · 可调兵" if can_command else "公开档案 · 只读"
	role.add_theme_color_override("font_color", Color("#89dbcc") if can_command else Color("#f0d490"))
	var ships_total: int = _defense.org_ships(_org_id).size()
	var free_count: int = _defense.free_ships(_state, _org_id).size() if can_command else 0
	var superior := StringName(meta.get("superior", &""))
	var superior_text := OrganizationAccess.title(_state, superior) if not superior.is_empty() else "独立建制"
	var commander := StringName(meta.get("commander", &""))
	var commander_text := OrganizationAccess.title(_state, commander) if not commander.is_empty() else "空缺"
	var garrison_text := ""
	for station_id in _defense.garrison.requirements:
		var req: Dictionary = _defense.garrison.requirements[station_id]
		if req.get("delegate", &"") == _org_id:
			var st: Dictionary = _defense.garrison_status(_state, StringName(station_id))
			garrison_text += "  %s %d/%d" % [String(st.get("station", station_id)), int(st.get("on_count", 0)), int(st.get("min_ships", 0))]
	(%Subtitle as Label).text = "%s  /  %s  /  上级 %s  /  长官 %s  /  可用舰 %d/%d%s" % [
		String(meta.get("title", _org_id)), String(ORG_KIND_LABELS.get(String(meta.get("kind", &"")), "")), superior_text, commander_text,
		free_count, ships_total, ("  /  驻防" + garrison_text) if not garrison_text.is_empty() else ""]
	# 选择跟着组织走：任务井默认母港或当前井；驻防页默认选组织的上级政府。
	_fill_task_wells()
	_fill_convoys()
	_fill_well_filter()
	if meta.get("kind", &"") == &"government" and _state.governance.governments.has(_org_id):
		_government = _org_id
	_fill_governments()
	# 刷新时同步重建部队行：权限/任务变化后即使当前在其它页签，勾选状态与可调遣性也保持最新。
	_rebuild_fleet()
	_set_tab(_tab)

# ---------------------------------------------------------------------------
# 部队与调舰

func _fill_well_filter() -> void:
	var opt: OptionButton = %WellFilter
	var previous: StringName = &""
	if opt.item_count > 0 and opt.selected >= 0:
		previous = StringName(opt.get_item_metadata(opt.selected))
	_filling = true
	opt.clear()
	opt.add_item("全部重力井")
	opt.set_item_metadata(0, &"")
	var wells: Array = []
	for sid in _defense.org_ships(_org_id):
		var w: StringName = StringName(_defense.ships[sid].get("well", &""))
		if not w.is_empty() and not wells.has(w):
			wells.append(w)
	wells.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	var selected := 0
	for w in wells:
		var well := _state.get_well(w)
		opt.add_item(well.display_name if well != null else String(w))
		opt.set_item_metadata(opt.item_count - 1, w)
		if w == previous:
			selected = opt.item_count - 1
	opt.select(selected)
	_filling = false

func _clear_children(host: Node) -> void:
	for child in host.get_children():
		host.remove_child(child)
		child.queue_free()

func _rebuild_fleet() -> void:
	if not is_node_ready() or _state == null or _defense == null or _org_id.is_empty():
		return
	var rows: VBoxContainer = %FleetRows
	_clear_children(rows)
	_ship_checks.clear()
	# 只保留仍属于本组织且仍存在的已选舰。
	var still_selected: Array = []
	for sid in _selected_ships:
		if _defense.ships.has(sid) and _defense.ships[sid].org == _org_id:
			still_selected.append(sid)
	_selected_ships = still_selected
	var can_command := _can_command()
	var filter: StringName = &""
	var filter_opt: OptionButton = %WellFilter
	if filter_opt.item_count > 0 and filter_opt.selected >= 0:
		filter = StringName(filter_opt.get_item_metadata(filter_opt.selected))
	var shown := 0
	for sid in _defense.org_ships(_org_id):
		var view: Dictionary = _defense.ship_view(_state, sid)
		if not filter.is_empty() and StringName(view.well) != filter:
			continue
		shown += 1
		var line := HBoxContainer.new()
		line.name = "ShipLine_" + String(sid)
		rows.add_child(line)
		var cb := CheckBox.new()
		cb.name = "Ship_" + String(sid)
		cb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		cb.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		var place := String(view.well_name)
		if not String(view.station_name).is_empty():
			place += "·" + String(view.station_name)
		else:
			place += "（井内）"
		var status_text := String(view.task_label)
		if not bool(view.available) and not String(view.unavailable_reason).is_empty():
			status_text += " · 不可选：" + String(view.unavailable_reason)
		elif String(view.guarding_station) != "":
			status_text += " · " + String(view.unavailable_reason)
		if int(view.get("order_eta_tick", -1)) > 0 and bool(view.available) == false:
			status_text += " · ETA " + String(view.get("order_eta_label", ""))
		cb.text = "%s  [%s]  %s  HP %d/%d  ·  %s" % [String(view.name), String(view.class), place,
			int(view.hp), int(view.max_hp), status_text]
		cb.button_pressed = _selected_ships.has(sid)
		cb.disabled = not can_command or not bool(view.available)
		cb.tooltip_text = "可调遣" if bool(view.available) and can_command else ("无权调兵" if not can_command else String(view.unavailable_reason))
		cb.toggled.connect(_on_ship_toggled.bind(sid))
		line.add_child(cb)
		_ship_checks[sid] = cb
	if shown == 0:
		var empty := Label.new()
		empty.text = "该筛选下没有舰船"
		rows.add_child(empty)
	# 编队行：按编队整体勾选成员。
	for qid in _defense.squads:
		var squad: Dictionary = _defense.squads[qid]
		if squad.org != _org_id:
			continue
		var line := HBoxContainer.new()
		line.name = "SquadLine_" + String(qid)
		rows.add_child(line)
		var label := Label.new()
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		label.text = "编队 %s（%d 艘）· 队长 %s · 集结点 %s" % [String(squad.name), (squad.ships as Array).size(),
			OrganizationAccess.title(_state, StringName(squad.leader)) if not StringName(squad.leader).is_empty() else "空缺",
			OrganizationAccess.title(_state, StringName(squad.rally_well))]
		line.add_child(label)
		var button := Button.new()
		button.name = "Squad_" + String(qid)
		button.text = "选择编队" if not _squad_selected(squad) else "取消编队"
		button.disabled = not can_command
		button.pressed.connect(_toggle_squad.bind(qid))
		line.add_child(button)
	_update_selection_summary()

func _squad_selected(squad: Dictionary) -> bool:
	var members: Array = _selectable_squad_members(squad)
	if members.is_empty():
		return false
	for sid in members:
		if not _selected_ships.has(sid):
			return false
	return true

func _selectable_squad_members(squad: Dictionary) -> Array:
	var result: Array = []
	for sid in squad.ships:
		if _ship_checks.has(sid) and not (_ship_checks[sid] as CheckBox).disabled:
			result.append(sid)
	return result

func _toggle_squad(squad_id: StringName) -> void:
	var squad: Dictionary = _defense.squad(squad_id)
	var members := _selectable_squad_members(squad)
	if members.is_empty():
		_say("编队中没有可调遣的舰船")
		return
	var select := not _squad_selected(squad)
	for sid in members:
		var cb: CheckBox = _ship_checks[sid]
		cb.button_pressed = select
		_on_ship_toggled(select, sid)

func _on_ship_toggled(pressed: bool, ship_id: StringName) -> void:
	if pressed:
		if not _selected_ships.has(ship_id):
			_selected_ships.append(ship_id)
	else:
		_selected_ships.erase(ship_id)
	_update_selection_summary()
	_update_queue_actions()
	_update_preview()

func _update_selection_summary() -> void:
	if not is_node_ready():
		return
	var info: Label = %SelectedInfo
	if _selected_ships.is_empty():
		info.text = "未选择舰船：可在「下达任务」中按空闲舰自动选派；守站舰需明确勾选并满足最低驻防。"
		return
	var names := PackedStringArray()
	var supply := 0
	for sid in _selected_ships:
		var view: Dictionary = _defense.ship_view(_state, sid)
		names.append(String(view.get("name", String(sid))))
		supply += int(view.get("supply_cost", 25))
	var text := "已选 %d 艘：%s · 预估补给 %d Cr" % [_selected_ships.size(), "、".join(names), supply]
	var shortage: Dictionary = _defense.garrison.shortage_if_removed(_state, _defense, _selected_ships, _defense.tick)
	if shortage.is_empty():
		text += " · 不造成最低驻防缺口"
	else:
		text += " · 调走后 %s 驻防 %d/%d，缺编 %d（需上级紧急令与期限）" % [OrganizationAccess.title(_state, StringName(shortage.station)),
			int(shortage.remaining), int(shortage.min_ships), int(shortage.gap)]
	info.text = text

# ---------------------------------------------------------------------------
# 下达任务

func _fill_task_wells() -> void:
	var opt: OptionButton = %TaskWell
	var previous: StringName = &""
	if opt.item_count > 0 and opt.selected >= 0:
		previous = StringName(opt.get_item_metadata(opt.selected))
	var meta := _org_meta()
	var preferred: StringName = previous
	if preferred.is_empty():
		preferred = StringName(meta.get("home_well", &""))
	if preferred.is_empty() or _state.get_well(preferred) == null:
		preferred = _state.current_well_id
	_filling = true
	opt.clear()
	var wells: Array = []
	for well: GravityWellDef in _state.wells.values():
		wells.append(well.well_id)
	wells.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	var selected := 0
	for w in wells:
		var well := _state.get_well(w)
		opt.add_item(well.display_name)
		opt.set_item_metadata(opt.item_count - 1, w)
		if w == preferred:
			selected = opt.item_count - 1
	if opt.item_count > 0:
		opt.select(selected)
	_filling = false
	_fill_stations()
	_fill_targets()
	_update_preview()

func _current_task_well() -> StringName:
	var opt: OptionButton = %TaskWell
	if opt.item_count == 0 or opt.selected < 0:
		return &""
	return StringName(opt.get_item_metadata(opt.selected))

func _fill_stations() -> void:
	var opt: OptionButton = %TaskStation
	var previous: StringName = &""
	if opt.item_count > 0 and opt.selected >= 0:
		previous = StringName(opt.get_item_metadata(opt.selected))
	var well_id := _current_task_well()
	_filling = true
	opt.clear()
	opt.add_item("（不指定站 / 井内）")
	opt.set_item_metadata(0, &"")
	var selected := 0
	var well := _state.get_well(well_id)
	if well != null:
		var stations: Array = []
		for station: WellStationDef in well.stations:
			stations.append(station.station_id)
		stations.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
		for station_id in stations:
			var station: WellStationDef = _state.get_station(station_id)
			opt.add_item(station.display_name)
			opt.set_item_metadata(opt.item_count - 1, station_id)
			if station_id == previous:
				selected = opt.item_count - 1
		if selected == 0 and previous.is_empty():
			# 守站默认选首要站；其他任务默认不指定站。
			var kind := _selected_kind()
			if kind == &"guard" and not StringName(well.primary_station_id).is_empty():
				for i in opt.item_count:
					if StringName(opt.get_item_metadata(i)) == well.primary_station_id:
						selected = i
						break
	opt.select(selected)
	_filling = false

func _selected_kind() -> StringName:
	var opt: OptionButton = %TaskKind
	if opt.item_count == 0 or opt.selected < 0:
		return &"guard"
	return StringName(opt.get_item_metadata(opt.selected))

func _selected_meta_id(opt: OptionButton) -> StringName:
	if opt.item_count == 0 or opt.selected < 0:
		return &""
	return StringName(opt.get_item_metadata(opt.selected))

func _fill_convoys() -> void:
	var opt: OptionButton = %EscortConvoy
	var previous := _selected_meta_id(opt)
	_filling = true
	opt.clear()
	var rows: Array = []
	for convoy: ConvoyState in _state.economy.fleet.ships.values():
		rows.append({"id": convoy.id, "label": "%s · %s · %s" % [convoy.title, OrganizationAccess.title(_state, convoy.company),
			_well_name(convoy.well)]})
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return String(a.id) < String(b.id))
	var selected := 0
	for row in rows:
		opt.add_item(String(row.label))
		opt.set_item_metadata(opt.item_count - 1, row.id)
		if row.id == previous:
			selected = opt.item_count - 1
	if opt.item_count > 0:
		opt.select(selected)
	_filling = false

func _fill_targets() -> void:
	var opt: OptionButton = %AttackTarget
	var previous := _selected_meta_id(opt)
	var well_id := _current_task_well()
	_filling = true
	opt.clear()
	var targets: Array = []
	if not well_id.is_empty() and not _org_id.is_empty():
		targets = _defense.legal_targets(_state, _org_id, well_id)
	var selected := 0
	for target in targets:
		opt.add_item("%s（%s）" % [String(target.title), String(target.reason)])
		opt.set_item_metadata(opt.item_count - 1, target.id)
		if target.id == previous:
			selected = opt.item_count - 1
	if targets.is_empty():
		opt.add_item("（该井无合法进攻目标）")
		opt.set_item_metadata(0, &"")
	else:
		opt.select(selected)
	_filling = false

func _on_task_kind(index: int) -> void:
	if _filling:
		return
	var kind := _selected_kind()
	var hold: CheckBox = %Hold
	_filling = true
	hold.button_pressed = kind in [&"guard", &"escort"]
	_filling = false
	(%Relief as CheckBox).visible = kind == &"guard"
	var station_opt: OptionButton = %TaskStation
	station_opt.disabled = kind in [&"escort", &"return"]
	(%EscortConvoy as OptionButton).disabled = kind != &"escort"
	(%AttackTarget as OptionButton).disabled = kind != &"attack"
	(%Duration as SpinBox).editable = not hold.button_pressed and kind != &"return"
	if kind in [&"guard", &"reinforce", &"attack"]:
		# 切到守站/增援/进攻时优先落到组织母港。
		var meta := _org_meta()
		var home: StringName = StringName(meta.get("home_well", &""))
		var well_opt: OptionButton = %TaskWell
		if not home.is_empty():
			for i in well_opt.item_count:
				if StringName(well_opt.get_item_metadata(i)) == home:
					if well_opt.selected != i:
						well_opt.select(i)
						_fill_stations()
						_fill_targets()
					break
	if kind == &"guard":
		_fill_stations()
	_update_preview()

func _on_task_well(index: int) -> void:
	if _filling:
		return
	_fill_stations()
	_fill_targets()
	_update_preview()

func _main_spec_from_form() -> Dictionary:
	var kind := _selected_kind()
	var well_id := _current_task_well()
	var station := _selected_meta_id(%TaskStation)
	var meta := _org_meta()
	var spec := {"kind": kind, "well": well_id, "ships": _selected_ships.duplicate()}
	match kind:
		&"guard":
			spec["station"] = station
			spec["relief"] = (%Relief as CheckBox).button_pressed
			spec["duration_ticks"] = -1 if (%Hold as CheckBox).button_pressed else int((%Duration as SpinBox).value * 60.0)
		&"escort":
			spec["convoy"] = _selected_meta_id(%EscortConvoy)
			spec["duration_ticks"] = -1 if (%Hold as CheckBox).button_pressed else int((%Duration as SpinBox).value * 60.0)
		&"patrol", &"reinforce":
			spec["duration_ticks"] = int((%Duration as SpinBox).value * 60.0)
		&"attack":
			spec["target_org"] = _selected_meta_id(%AttackTarget)
			spec["duration_ticks"] = int((%Duration as SpinBox).value * 60.0)
		&"return":
			if well_id.is_empty():
				spec["well"] = StringName(meta.get("home_well", &""))
			if station.is_empty():
				spec["station"] = StringName(meta.get("home_station", &""))
			spec["duration_ticks"] = 0
	spec["on_fail"] = ON_FAIL_VALUES[maxi(0, (%OnFail as OptionButton).selected)] if (%OnFail as OptionButton).selected < ON_FAIL_VALUES.size() else "abort"
	if spec.on_fail == "return":
		spec["on_fail"] = {"goto": 1}
	return spec

func _return_spec() -> Dictionary:
	var meta := _org_meta()
	return {"kind": &"return", "well": StringName(meta.get("home_well", &"")), "station": StringName(meta.get("home_station", &"")),
		"duration_ticks": 0, "on_fail": "abort"}

func _segments_for_form() -> Array:
	var spec := _main_spec_from_form()
	if spec.on_fail is Dictionary:
		return [spec, _return_spec()]
	return [spec]

func _form_options() -> Dictionary:
	var emergency := (%Emergency as CheckBox).button_pressed
	return {"emergency": emergency,
		"emergency_until": _defense.tick + int((%EmergencyDeadline as SpinBox).value * 60.0) if emergency else -1}

func _update_preview() -> void:
	if not is_node_ready() or _state == null or _defense == null or _org_id.is_empty():
		return
	var label: Label = %Preview
	if not _can_command():
		_last_preview = {}
		label.text = "公开档案只读：仅指挥官可调兵与下达任务。"
		_update_order_actions()
		return
	var segments := _segments_for_form()
	var res: Dictionary = _defense.preview_order(_state, _actor, _org_id, segments, _form_options())
	_last_preview = res
	if bool(res.get("ok", false)):
		var p: Dictionary = res.preview
		var route_names := PackedStringArray()
		for w in p.route:
			route_names.append(_well_name(StringName(w)))
		var lines := PackedStringArray()
		lines.append("可下达：%s · %s · 路线 %s · 预计抵达 %.1f 秒 · 时长 %s · 失败分支：%s" % [
			String(p.kind_label), OrganizationAccess.title(_state, StringName(p.org)), " → ".join(route_names),
			float(p.eta_seconds), _duration_text(int(p.duration_ticks)), String(p.on_fail_label)])
		if not p.engagement.is_empty():
			lines.append("交战许可：%s（%s）" % [String(p.engagement.basis), String(p.engagement.reason)])
		if p.kind == &"attack":
			lines.append("追击边界：仅限 %s，不自动越境" % _well_name(StringName(p.well)))
		var ga: Dictionary = p.garrison_after
		if not ga.is_empty():
			var parts := PackedStringArray()
			for station_id in ga:
				if bool(ga[station_id].get("relieved_if_guard_same_station", false)):
					parts.append("%s 由本令同站接替/增援，在岗以抵达结果为准" % OrganizationAccess.title(_state, StringName(station_id)))
				else:
					parts.append("%s 调走前 %d/%d → 调走后 %d/%d（缺 %d）" % [OrganizationAccess.title(_state, StringName(station_id)),
						int(ga[station_id].on_before), int(ga[station_id].min_ships), int(ga[station_id].on_after),
						int(ga[station_id].min_ships), int(ga[station_id].gap_after)])
			lines.append("调走后驻防：" + "；".join(parts))
		lines.append("占用兵力：%s · 预估补给 %d Cr%s" % [_ship_names(p.ships), int(p.supply_cost),
			("\n风险：" + String(p.risk)) if not String(p.risk).is_empty() else ""])
		label.text = "\n".join(lines)
		label.add_theme_color_override("font_color", Color("#c8e6a0"))
	else:
		var text := "不可下达（%s）：%s" % [String(res.get("code", "rejected")), String(res.get("reason", ""))]
		var shortage: Dictionary = res.get("shortage", {})
		if not shortage.is_empty():
			if shortage.has("free"):
				text += "\n空闲舰 %d/%d 艘，在守站 %s" % [int(shortage.free), int(shortage.need), str(shortage.get("guarding", []))]
			if shortage.has("station") and shortage.has("remaining"):
				text += "\n%s 调走后驻防 %d/%d，缺编 %d" % [OrganizationAccess.title(_state, StringName(shortage.station)),
					int(shortage.remaining), int(shortage.min_ships), int(shortage.gap)]
		label.text = text
		label.add_theme_color_override("font_color", Color("#f0a090"))
	_update_order_actions()

func _update_order_actions() -> void:
	var can_command := _can_command()
	(%Submit as Button).disabled = not can_command
	var order_id := _selected_order_id()
	var order_state := &""
	if order_id > 0 and _defense.order(order_id).get("state", &"") != null:
		order_state = StringName(_defense.order(order_id).get("state", &""))
	(%Append as Button).disabled = not can_command or order_id <= 0 or order_state != &"active"
	(%Replace as Button).disabled = not can_command or order_id <= 0 or order_state != &"active" or _selected_pending_index() < 0
	(%PendingSegment as OptionButton).disabled = not can_command or order_id <= 0 or order_state != &"active"

func _ship_names(ship_ids: Array) -> String:
	if ship_ids.is_empty():
		return "（无）"
	var names := PackedStringArray()
	for sid in ship_ids:
		var ship: Dictionary = _defense.ships.get(sid, {})
		names.append(String(ship.get("name", String(sid))))
	return "、".join(names)

static func _duration_text(ticks: int) -> String:
	if ticks < 0:
		return "持续执行"
	return "%.1f 秒" % (float(ticks) / 60.0)

func _well_name(well_id: StringName) -> String:
	if well_id.is_empty():
		return "未指定"
	var well := _state.get_well(well_id)
	return well.display_name if well != null else String(well_id)

func _show_result(action: String, res: Dictionary) -> void:
	if bool(res.get("queued", false)):
		_say("%s已提交至权威端（序号 %d，目标版本 %d），等待权威 tick 确认…" % [action, int(res.get("seq", 0)), int(res.get("target_version", -1))])
		return
	if bool(res.get("ok", false)):
		var extra := ""
		var detail: Dictionary = res.get("result", {}) if res.get("result", {}) is Dictionary else {}
		var order_id := int(res.get("order_id", detail.get("order_id", 0)))
		if order_id > 0:
			var view: Dictionary = _defense.order_view(_state, order_id)
			extra = "命令 #%d · %s · 预计抵达 %s" % [order_id, String(view.get("state_label", "")),
				_eta_text(int(view.get("eta_tick", -1)), String(view.get("state", &"")))]
		else:
			extra = String(res.get("reason", ""))
		_say("%s成功：%s" % [action, extra])
	else:
		_say("%s被拒（%s）：%s" % [action, String(res.get("code", "rejected")), String(res.get("reason", ""))])

## 多人房间：平板写操作统一走 RpgNetGateway（序号 + 目标版本）；回执到达后刷新面板并显示结果。
func _ensure_net_signals() -> void:
	if _net_connected:
		return
	var room: Variant = NetGateway.active_room()
	if room == null:
		return
	_net_connected = true
	if room.has_signal("receipt_received") and not room.receipt_received.is_connected(_on_net_receipt):
		room.receipt_received.connect(_on_net_receipt)

func _net_action_label(kind: StringName, receipt: Dictionary) -> String:
	var op := String(receipt.get("result", {}).get("op", "")) if receipt.get("result", {}) is Dictionary else ""
	match kind:
		&"military_order":
			return "下达任务"
		&"military_order_edit":
			match op:
				"append": return "追加任务段"
				"replace": return "替换待执行段"
				"reorder": return "重排待执行段"
				"withdraw": return "撤回军令"
			return "编辑军令"
		&"garrison_update":
			return "应用驻防设置"
		&"garrison_reinforce":
			return "驻防增援"
	return "命令"

func _on_net_receipt(receipt: Dictionary) -> void:
	if not is_inside_tree() or _state == null:
		return
	var room: Variant = NetGateway.active_room()
	if room == null or bool(room.is_client()):
		return
	if StringName(receipt.get("operator", &"")) != _actor:
		return
	var kind := StringName(receipt.get("kind", &""))
	if not (kind in [&"military_order", &"military_order_edit", &"garrison_update", &"garrison_reinforce"]):
		return
	if bool(receipt.get("pending", false)):
		return
	_show_result(_net_action_label(kind, receipt), receipt)
	if bool(receipt.get("ok", false)):
		refresh()
		var detail: Dictionary = receipt.get("result", {}) if receipt.get("result", {}) is Dictionary else {}
		var oid := int(detail.get("order_id", 0))
		if oid > 0 and _tab == "queue":
			_select_order_in_queue(oid)

func _eta_text(eta_tick: int, state: String) -> String:
	if eta_tick < 0:
		return "持续执行"
	if eta_tick <= _defense.tick:
		return "已抵达/完成"
	return "%.1f 秒（tick %d）" % [float(eta_tick - _defense.tick) / 60.0, eta_tick]

func _on_submit() -> void:
	if not _can_command():
		_say("公开档案只读：无权下达任务")
		return
	_ensure_net_signals()
	var res: Dictionary = NetGateway.issue_order(_state, _defense, _actor, _org_id, _segments_for_form(), _form_options())
	_show_result("下达任务", res)
	if bool(res.get("ok", false)) and not bool(res.get("queued", false)):
		_selected_ships.clear()
		_tab = "queue"
		refresh()
		_select_order_in_queue(int(res.order_id))

func _on_append() -> void:
	var order_id := _selected_order_id()
	if order_id <= 0:
		_say("请先在任务队列中选择一条执行中的军令")
		return
	_ensure_net_signals()
	var res: Dictionary = {}
	var segments := _segments_for_form()
	if NetGateway.is_networked():
		res = NetGateway.edit_order(_state, _defense, _actor, &"append", order_id, {"segments": segments}, _form_options())
	else:
		for spec in segments:
			res = _defense.append_segment(_state, _actor, order_id, spec, _form_options())
			if not bool(res.get("ok", false)):
				break
	_show_result("追加任务段", res)
	if bool(res.get("ok", false)) and not bool(res.get("queued", false)):
		_selected_ships.clear()
		refresh()
		_select_order_in_queue(order_id)

func _on_replace() -> void:
	var order_id := _selected_order_id()
	var index := _selected_pending_index()
	if order_id <= 0 or index < 0:
		_say("请先选择军令与要替换的待执行段")
		return
	_ensure_net_signals()
	var res: Dictionary = NetGateway.edit_order(_state, _defense, _actor, &"replace", order_id, {"index": index, "segment": _main_spec_from_form()}, _form_options())
	_show_result("替换待执行段", res)
	if bool(res.get("ok", false)) and not bool(res.get("queued", false)):
		refresh()
		_select_order_in_queue(order_id)

# ---------------------------------------------------------------------------
# 任务队列

func _selected_order_id() -> int:
	if not is_node_ready():
		return 0
	var opt: OptionButton = %Queue
	if opt.item_count == 0 or opt.selected < 0:
		return 0
	return int(opt.get_item_metadata(opt.selected))

func _selected_pending_index() -> int:
	var opt: OptionButton = %PendingSegment
	if opt.item_count == 0 or opt.selected < 0:
		return -1
	var value: Variant = opt.get_item_metadata(opt.selected)
	return int(value) if value is int else -1

func _pending_indices(order: Dictionary) -> Array:
	var result: Array = []
	var segments: Array = order.get("segments", [])
	for i in range(int(order.get("current", -1)) + 1, segments.size()):
		if segments[i].state == &"pending":
			result.append(i)
	return result

func _rebuild_queue() -> void:
	if not is_node_ready() or _state == null or _defense == null or _org_id.is_empty():
		return
	var opt: OptionButton = %Queue
	var previous := _selected_order_id()
	_filling = true
	opt.clear()
	var rows: Array = _defense.orders_for(_org_id, true)
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a.id) < int(b.id))
	var selected := -1
	for row in rows:
		var view: Dictionary = _defense.order_view(_state, int(row.id))
		opt.add_item("#%d %s · %s · %s" % [int(row.id), String(view.type_label), String(view.state_label),
			_ship_names(view.ships)])
		opt.set_item_metadata(opt.item_count - 1, int(row.id))
		if int(row.id) == previous:
			selected = opt.item_count - 1
	if selected < 0 and opt.item_count > 0:
		selected = opt.item_count - 1
	if opt.item_count > 0:
		opt.select(selected)
	_filling = false
	_on_queue_selected()

func _select_order_in_queue(order_id: int) -> void:
	var opt: OptionButton = %Queue
	for i in opt.item_count:
		if int(opt.get_item_metadata(i)) == order_id:
			opt.select(i)
			_on_queue_selected()
			return

func _on_queue_selected() -> void:
	if _filling or not is_node_ready():
		return
	var order_id := _selected_order_id()
	var pending_opt: OptionButton = %PendingSegment
	var previous_pending := _selected_pending_index()
	_filling = true
	pending_opt.clear()
	var order: Dictionary = _defense.order(order_id) if order_id > 0 else {}
	var pending := _pending_indices(order) if not order.is_empty() else []
	var selected := 0
	for index in pending:
		var seg: Dictionary = order.segments[index]
		pending_opt.add_item("第 %d 段 · %s" % [int(index) + 1, String(KIND_LABELS.get(String(seg.kind), String(seg.kind)))])
		pending_opt.set_item_metadata(pending_opt.item_count - 1, int(index))
		if int(index) == previous_pending:
			selected = pending_opt.item_count - 1
	if pending_opt.item_count > 0:
		pending_opt.select(selected)
	_filling = false
	var detail: Label = %QueueDetail
	var history: Label = %QueueHistory
	if order_id <= 0:
		detail.text = "该组织暂无军令。可在「下达任务」中预览并下达。"
		history.text = ""
	else:
		var view: Dictionary = _defense.order_view(_state, order_id)
		var lines := PackedStringArray()
		lines.append("军令 #%d · %s · 状态：%s · 签发：%s%s" % [int(view.id), String(view.title), String(view.state_label),
			OrganizationAccess.title(_state, StringName(view.issuer)) if StringName(view.issuer) != &"system" else "系统",
			("  ·  风险：" + String(view.risk)) if not String(view.risk).is_empty() else ""])
		var current: Dictionary = view.current
		if not current.is_empty():
			lines.append("当前段 %d：%s · %s · %s · 兵力 %s · 进度 %d%% · %s" % [int(current.index) + 1, String(current.kind_label),
				String(current.state_label), String(current.station_name), _ship_names(view.ships), int(round(float(view.progress) * 100.0)),
				("ETA " + _eta_text(int(view.eta_tick), String(view.state))) if int(view.eta_tick) >= 0 else "持续执行"])
			if not String(current.fail_reason).is_empty():
				lines.append("失败原因：" + String(current.fail_reason))
			if int(current.paused_until) >= 0:
				lines.append("抢占暂停至 tick %d：%s" % [int(current.paused_until), String(current.preempt_reason)])
		else:
			lines.append("没有执行中的任务段" + (("；原因：" + String(view.fail_reason)) if not String(view.fail_reason).is_empty() else ""))
		var next_seg: Dictionary = view.next
		if not next_seg.is_empty():
			var next_ships: Array = []
			for item in next_seg.ships:
				next_ships.append(item.id)
			lines.append("下一段：%s · %s · %s" % [String(next_seg.kind_label), String(next_seg.station_name),
				_ship_names(next_ships) if not next_ships.is_empty() else "启用时自动选派"])
		else:
			lines.append("下一段：无")
		lines.append("占用兵力：%s · 预估补给 %d Cr · 版本 v%d" % [_ship_names(view.ships), int(view.supply_cost), int(view.version)])
		if not pending.is_empty():
			lines.append("待执行段：%s" % ", ".join(PackedStringArray(pending.map(func(i: int) -> String: return "第 %d 段 %s" % [i + 1, String(KIND_LABELS.get(String(order.segments[i].kind), ""))]))))
		detail.text = "\n".join(lines)
		var hist_rows := PackedStringArray()
		for row in (view.history as Array).slice(0, 6):
			hist_rows.append("tick %d · %s" % [int(row.tick), String(row.note)])
		history.text = "命令历史：\n" + "\n".join(hist_rows)
	_update_queue_actions()
	_update_order_actions()

func _update_queue_actions() -> void:
	if not is_node_ready() or _defense == null:
		return
	var can_command := _can_command()
	var order_id := _selected_order_id()
	var order: Dictionary = _defense.order(order_id) if order_id > 0 else {}
	var state: StringName = StringName(order.get("state", &""))
	var active := state == &"active"
	var pending := _pending_indices(order) if not order.is_empty() else []
	(%Withdraw as Button).disabled = not can_command or not (state in [&"active", &"withdrawing"])
	(%EmergencyWithdraw as CheckBox).disabled = not can_command or not (state in [&"active", &"withdrawing"])
	(%Up as Button).disabled = not can_command or not active or pending.size() < 2
	(%Down as Button).disabled = not can_command or not active or pending.size() < 2

func _on_reorder(direction: int) -> void:
	var order_id := _selected_order_id()
	var order: Dictionary = _defense.order(order_id) if order_id > 0 else {}
	if order.is_empty():
		return
	var pending := _pending_indices(order)
	var current := _selected_pending_index()
	if current < 0 or pending.size() < 2:
		_say("没有可重排的待执行段")
		return
	var pos := pending.find(current)
	var target_pos := pos + direction
	if pos < 0 or target_pos < 0 or target_pos >= pending.size():
		_say("待执行段已到边界")
		return
	var target_index := int(pending[target_pos])
	_ensure_net_signals()
	var res: Dictionary = NetGateway.edit_order(_state, _defense, _actor, &"reorder", order_id, {"from_index": current, "to_index": target_index})
	_show_result("重排待执行段", res)
	if bool(res.get("ok", false)) and not bool(res.get("queued", false)):
		refresh()
		_select_order_in_queue(order_id)
		_select_pending_index(target_index)

func _select_pending_index(index: int) -> void:
	var opt: OptionButton = %PendingSegment
	for i in opt.item_count:
		if int(opt.get_item_metadata(i)) == index:
			opt.select(i)
			_on_queue_selected()
			return

func _on_withdraw() -> void:
	var order_id := _selected_order_id()
	if order_id <= 0:
		return
	var options := {}
	if (%EmergencyWithdraw as CheckBox).button_pressed:
		options = {"emergency": true, "emergency_until": _defense.tick + 1800, "reason": "面板紧急撤回"}
	_ensure_net_signals()
	var res: Dictionary = NetGateway.edit_order(_state, _defense, _actor, &"withdraw", order_id, {}, options)
	_show_result("撤回军令", res)
	if bool(res.get("ok", false)) and not bool(res.get("queued", false)):
		refresh()
		_select_order_in_queue(order_id)

# ---------------------------------------------------------------------------
# 驻防

func _fill_governments() -> void:
	var opt: OptionButton = %Government
	var previous := _government
	_filling = true
	opt.clear()
	var ids: Array = _state.governance.governments.keys()
	ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	# 默认政府：当前选择 > 所选部队的上级政府 > 启明政府 > 排序首个。
	var desired: StringName = previous
	if desired.is_empty():
		var superior: StringName = StringName(_org_meta().get("superior", &""))
		if _state.governance.governments.has(superior):
			desired = superior
		elif _state.governance.governments.has(&"qiming_civil"):
			desired = &"qiming_civil"
	var selected := 0
	for id in ids:
		var gov: GovernmentState = _state.governance.governments[id]
		opt.add_item(gov.profile.display_name)
		opt.set_item_metadata(opt.item_count - 1, id)
		if id == desired:
			selected = opt.item_count - 1
	if opt.item_count > 0:
		opt.select(selected)
		_government = StringName(opt.get_item_metadata(selected))
	_filling = false

func _on_government_selected(index: int) -> void:
	if _filling:
		return
	_government = StringName((%Government as OptionButton).get_item_metadata(index))
	_garrison_station = &""
	_rebuild_garrison()

func _gov_can_edit() -> bool:
	return not _government.is_empty() and OrganizationAccess.new(_state, _actor).controls(_government)

func _gov_org_options() -> Array:
	var rows: Array = []
	for id in _defense.orgs:
		if _defense.orgs[id].get("kind", &"") == &"government" and _defense.orgs[id].get("superior", &"") == _government:
			rows.append(id)
	rows.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	return rows

func _rebuild_garrison() -> void:
	if not is_node_ready() or _state == null or _defense == null:
		return
	if _government.is_empty() and not _state.governance.governments.is_empty():
		_government = &"qiming_civil" if _state.governance.governments.has(&"qiming_civil") else _state.governance.governments.keys()[0]
	_fill_governments()
	var view: Dictionary = _defense.garrison_view(_state, _government)
	var protected_names := PackedStringArray()
	for w in view.protected_wells:
		protected_names.append(_well_name(StringName(w)))
	(%GarrisonSummary as Label).text = "%s 驻防：在岗 %d · 在途 %d · 缺编 %d · 驻防站 %d · 保护贸易井：%s" % [
		OrganizationAccess.title(_state, _government), int(view.on_count), int(view.transit_count), int(view.gap),
		int(view.requirements), "、".join(protected_names) if not protected_names.is_empty() else "无"]
	# 驻防站列表（选择一条需求再编辑）。
	var req_opt: OptionButton = %Requirement
	_filling = true
	req_opt.clear()
	var stations: Array = []
	for station_id in _defense.garrison.requirements:
		if _defense.garrison.requirements[station_id].get("government", &"") == _government:
			stations.append(StringName(station_id))
	stations.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	var selected := 0
	for station_id in stations:
		var req: Dictionary = _defense.garrison.requirement(station_id)
		var st: Dictionary = _defense.garrison_status(_state, station_id)
		var station := _state.get_station(station_id)
		req_opt.add_item("%s（%s）在岗 %d/%d · 在途 %d · 缺编 %d" % [station.display_name if station != null else String(station_id),
			_well_name(StringName(req.well)), int(st.on_count), int(st.min_ships), int(st.transit_count), int(st.gap)])
		req_opt.set_item_metadata(req_opt.item_count - 1, station_id)
		if station_id == _garrison_station:
			selected = req_opt.item_count - 1
	if req_opt.item_count > 0:
		req_opt.select(selected)
		_garrison_station = StringName(req_opt.get_item_metadata(selected))
	else:
		_garrison_station = &""
	_filling = false
	# 行列表：每站一行，可直接点选并跳到委托部队。
	var rows_host: VBoxContainer = %GarrisonRows
	_clear_children(rows_host)
	for st_row in view.stations:
		var line := HBoxContainer.new()
		line.name = "GarrisonLine_" + String(st_row.station)
		rows_host.add_child(line)
		var pick := Button.new()
		pick.name = "GarrisonRow_" + String(st_row.station)
		pick.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		pick.alignment = HORIZONTAL_ALIGNMENT_LEFT
		pick.text = "%s · 在岗 %d/%d · 在途 %d · 缺编 %d · 委托 %s · %s%s" % [OrganizationAccess.title(_state, StringName(st_row.station)),
			int(st_row.on_count), int(st_row.min_ships), int(st_row.transit_count), int(st_row.gap),
			OrganizationAccess.title(_state, StringName(st_row.delegate)) if not StringName(st_row.delegate).is_empty() else "未指定",
			("保护贸易已开启" if bool(st_row.protected) else "保护贸易未开启"),
			(" · 紧急风险至 tick %d" % int(st_row.risk_until)) if int(st_row.risk_until) > _defense.tick else ""]
		pick.pressed.connect(_pick_requirement.bind(StringName(st_row.station)))
		line.add_child(pick)
	if view.stations.is_empty():
		var empty := Label.new()
		empty.text = "该政府暂无驻防需求"
		rows_host.add_child(empty)
	_on_requirement_selected()

func _pick_requirement(station_id: StringName) -> void:
	var opt: OptionButton = %Requirement
	for i in opt.item_count:
		if StringName(opt.get_item_metadata(i)) == station_id:
			opt.select(i)
			_on_requirement_selected()
			return

func _on_requirement_selected() -> void:
	if _filling or not is_node_ready():
		return
	var opt: OptionButton = %Requirement
	if opt.item_count == 0 or opt.selected < 0:
		_garrison_station = &""
		(%GarrisonDetail as Label).text = "未选择驻防站"
		(%ApplyGarrison as Button).disabled = true
		(%Draft as Button).disabled = true
		(%RequestReinforce as Button).disabled = true
		(%ViewOrg as Button).disabled = true
		return
	_garrison_station = StringName(opt.get_item_metadata(opt.selected))
	var req: Dictionary = _defense.garrison_requirement(_garrison_station)
	var st: Dictionary = _defense.garrison_status(_state, _garrison_station)
	var editable := _gov_can_edit()
	(%ApplyGarrison as Button).disabled = not editable
	(%MinShips as SpinBox).editable = editable
	(%MinShips as SpinBox).value = int(req.get("min_ships", 0))
	(%Priority as OptionButton).select(clampi(int(req.get("priority", 1)), 0, 2))
	(%Priority as OptionButton).disabled = not editable
	var delegate_opt: OptionButton = %DelegateOrg
	_filling = true
	delegate_opt.clear()
	delegate_opt.add_item("（未指定委托部队）")
	delegate_opt.set_item_metadata(0, &"")
	var selected := 0
	var delegate: StringName = req.get("delegate", &"")
	for org_id in _gov_org_options():
		delegate_opt.add_item(OrganizationAccess.title(_state, org_id))
		delegate_opt.set_item_metadata(delegate_opt.item_count - 1, org_id)
		if org_id == delegate:
			selected = delegate_opt.item_count - 1
	delegate_opt.select(selected)
	delegate_opt.disabled = not editable
	_filling = false
	var policy: Dictionary = _defense.policy_snapshot(_state, StringName(req.well))
	var policy_text := "保护贸易（%s）：%s" % [_well_name(StringName(req.well)), "开启" if bool(policy.protected) else "关闭"]
	if bool(policy.connected):
		policy_text += " · 政策版本 %d" % int(policy.version)
	else:
		policy_text += " · 政策簿未接入（按关闭处理）"
	(%ProtectTrade as Label).text = policy_text
	var detail := "在岗 %d/%d：%s\n在途 %d：%s\n缺编 %d · 优先级 %s · 所有者 %s · 责任政府 %s" % [
		int(st.on_count), int(st.min_ships), _ship_names(st.on_station), int(st.transit_count), _ship_names(st.in_transit),
		int(st.gap), (%Priority as OptionButton).get_item_text(clampi(int(req.get("priority", 1)), 0, 2)),
		OrganizationAccess.title(_state, StringName(req.get("owner", &""))), OrganizationAccess.title(_state, _government)]
	if int(st.risk_until) > _defense.tick:
		detail += "\n紧急风险公示至 tick %d：%s" % [int(st.risk_until), String(st.get("risk_reason", ""))]
	if not bool(st.handover.is_empty()):
		detail += "\n交班中：新守军尚在集结/航行（%s）" % str(st.handover)
	detail += "\n仅委托部队当前守站段已抵达的在岗舰计入驻防；站炮不计入舰数。"
	(%GarrisonDetail as Label).text = detail
	_last_draft = {}
	(%RequestReinforce as Button).disabled = true
	(%Draft as Button).disabled = _garrison_station.is_empty()
	(%ViewOrg as Button).disabled = delegate.is_empty()

func _on_apply_garrison() -> void:
	if _garrison_station.is_empty():
		return
	_ensure_net_signals()
	var res: Dictionary = NetGateway.garrison_update(_state, _defense, _actor, _garrison_station, {
		"min_ships": int((%MinShips as SpinBox).value), "delegate": _selected_meta_id(%DelegateOrg), "priority": (%Priority as OptionButton).selected})
	_show_result("应用驻防设置", res)
	if not bool(res.get("queued", false)):
		refresh()

func _on_draft() -> void:
	if _garrison_station.is_empty():
		return
	_last_draft = _defense.reinforcement_draft(_state, _actor, _garrison_station)
	if not bool(_last_draft.get("ok", false)):
		_say("增援草案失败：" + String(_last_draft.get("reason", "")))
		return
	var names := PackedStringArray()
	for row in _last_draft.available:
		names.append("%s（%.1f 秒）" % [String(_defense.ships[row.ship].name), float(int(row.eta_ticks)) / 60.0])
	var text := "增援草案 · %s · 缺编 %d · 建议 %s · 预计抵达 %.1f 秒" % [OrganizationAccess.title(_state, StringName(_last_draft.station)),
		int(_last_draft.gap), _ship_names(_last_draft.suggested),
		float(int(_last_draft.eta_ticks)) / 60.0 if int(_last_draft.eta_ticks) >= 0 else -1.0]
	text += "\n可用舰：" + ("、".join(names) if not names.is_empty() else "无")
	if not bool(_last_draft.authorized):
		text += "\n当前操作者无权调度该委托部队，草案仅供查看"
	(%GarrisonDetail as Label).text = text
	(%RequestReinforce as Button).disabled = (_last_draft.suggested as Array).is_empty() or not bool(_last_draft.authorized)
	_say("已生成增援草案（不占船、不发令）")

func _on_request_reinforce() -> void:
	if _garrison_station.is_empty():
		return
	if _last_draft.is_empty():
		_on_draft()
	if (_last_draft.get("suggested", []) as Array).is_empty():
		_say("暂无可用增援舰")
		return
	_ensure_net_signals()
	var res: Dictionary = NetGateway.request_reinforcement(_state, _defense, _actor, _garrison_station,
		{"ships": _last_draft.suggested})
	_show_result("驻防增援", res)
	if not bool(res.get("queued", false)):
		refresh()

func _on_view_org() -> void:
	var req: Dictionary = _defense.garrison_requirement(_garrison_station)
	var delegate: StringName = req.get("delegate", &"")
	if delegate.is_empty():
		_say("该站尚未指定委托部队")
		return
	var key := OrganizationAccess.key(_state, delegate)
	if key.is_empty():
		key = KnowledgeRef.key("military", delegate)
	var request := TabletOpenRequest.new(&"organization", &"link", key)
	_say("跳转组织页：" + OrganizationAccess.title(_state, delegate))
	navigate.emit(request)
