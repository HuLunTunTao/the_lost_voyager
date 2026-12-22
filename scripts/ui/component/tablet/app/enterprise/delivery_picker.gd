class_name EnterpriseDeliveryPicker
extends VBoxContainer

signal destination_selected(id: StringName)

const WellList := preload("res://scripts/ui/component/tablet/app/well_picker_list.gd")
const PAGE_SIZE := 8

var state: UniverseState
var selected_id: StringName
var search: LineEdit
var rows: VBoxContainer
var page := 0
var _summary: Label
var _previous: Button
var _next: Button
var _counter: Label
var _reachable: StarmapReach
var _reach_origin: StringName
var _matches: Array[GravityWellDef] = []


func setup(universe: UniverseState, initial: StringName) -> void:
	state = universe
	selected_id = initial
	if is_node_ready(): refresh()


func _ready() -> void:
	add_theme_constant_override("separation", 10)
	_summary = Label.new()
	_summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(_summary)
	search = LineEdit.new()
	search.name = "DestinationSearch"
	search.placeholder_text = "搜索重力井、空间站或 ID"
	search.clear_button_enabled = true
	add_child(search)
	search.text_changed.connect(_search_changed)
	rows = VBoxContainer.new()
	rows.name = "DestinationRows"
	add_child(rows)
	var pager := HBoxContainer.new()
	add_child(pager)
	_previous = Button.new()
	_previous.text = "上一页"
	_previous.pressed.connect(_turn.bind(-1))
	pager.add_child(_previous)
	_counter = Label.new()
	_counter.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_counter.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	pager.add_child(_counter)
	_next = Button.new()
	_next.text = "下一页"
	_next.pressed.connect(_turn.bind(1))
	pager.add_child(_next)
	if state:
		state.topology_changed.connect(_topology_changed)
		state.well_changed.connect(_well_changed)
	refresh()


func _topology_changed() -> void:
	_reachable = null
	refresh()


func _well_changed(_id: StringName, flags: int) -> void:
	if flags & (UniverseState.Change.OBJECTS | UniverseState.Change.INFO): refresh()


func _can_deliver(id: StringName) -> bool:
	if not state: return false
	# Some lightweight UI fixtures build without the optional provider method.
	if state.enterprise.has_method("can_deliver_to"):
		return bool(state.enterprise.call("can_deliver_to", state, id))
	var well := state.get_well(id)
	return well != null and well.primary() != null and well.primary().dockable and state.markets.has(well.station_id)


func _search_changed(_text: String) -> void:
	page = 0
	refresh()


func refresh() -> void:
	if not rows or not state: return
	var current := state.current_well()
	if not _reachable or _reach_origin != state.current_well_id:
		_reach_origin = state.current_well_id
		_reachable = StarmapReach.measure(state.wells,_reach_origin)
	var directory := WellList.new(state.wells,current,search.text,_can_deliver)
	var unavailable := directory.unavailable
	_matches = directory.matches
	var page_count := maxi(1, ceili(float(_matches.size()) / PAGE_SIZE))
	page = clampi(page,0,page_count-1)
	var focus_id := WellList.clear_rows(rows)
	var selected := state.get_well(selected_id)
	if selected and _can_deliver(selected_id):
		_summary.text = "已选：%s · %s" % [selected.display_name,selected.station_name]
	elif selected_id != &"":
		_summary.text = "原目的地已不可配送，请重新选择。"
	else:
		_summary.text = "选择可配送的空间站。当前井及相邻井优先显示。"
	if _matches.is_empty():
		var empty := Label.new()
		empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		empty.text = "找到 %d 个匹配重力井，但目前没有可配送的站点。" % unavailable if unavailable else "没有匹配的重力井或空间站。"
		rows.add_child(empty)
	for well: GravityWellDef in _matches.slice(page*PAGE_SIZE,(page+1)*PAGE_SIZE):
		var choice := Button.new()
		var group: String = ["当前井","相邻井","其他井"][WellList.rank(well,current)]
		var station_name := well.station_name
		var distance := _reachable.distance_to(well.well_id)
		var route := "无通航路线" if distance < 0 else "%d 跳" % distance
		choice.text = "%s  ·  %s    %s    /    %s" % [group,well.display_name,station_name,route]
		choice.tooltip_text = "%s (%s) → %s (%s) · 玩家航道：%s（不改变交付资格）" % [well.display_name,well.well_id,station_name,well.station_id,route]
		WellList.add_choice(rows,choice,well.well_id,selected_id,focus_id,_pick)
	_previous.disabled = page == 0
	_next.disabled = page + 1 >= page_count
	_counter.text = "第 %d / %d 页  ·  %d 可配送" % [page+1,page_count,_matches.size()]
	if unavailable: _counter.text += "  ·  %d 不可配送" % unavailable


func _turn(step: int) -> void:
	page += step
	refresh()
	WellList.focus_after_turn(rows,search,_previous,_next)


func _pick(id: StringName) -> void:
	if not _can_deliver(id):
		refresh()
		return
	selected_id = id
	refresh()
	destination_selected.emit(id)
