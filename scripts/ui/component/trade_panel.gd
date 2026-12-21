class_name TradePanel
extends Control

signal knowledge_requested(key: String, filter: String)
signal governance_requested(id: StringName)
signal navigate(request: TabletOpenRequest)

## 大宗商品动态交易面板：左侧列表只负责选择商品，右侧交易单负责数量、明细与成交。

const GAP := 10
const INK := Color("#ffe9bb")
const MUTED := Color("#a2b9b8")
const MINT := Color("#92cbb0")
const AMBER := Color("#efbb69")
const DANGER := Color("#ff8867")
const TRADE_COMMODITIES := [&"red_iron_ore", &"fusion_cell", &"compute_chip", &"synth_milk_tea", CivilianSupply.COMPONENT, CivilianRefinery.FEED, CivilianFabrication.FEED, CivilianProvisioning.FOOD]
const COLUMNS := [
	{"key": &"name", "label": "商品", "width": 176.0, "stretch": 3.4, "left": true},
	{"key": &"buy", "label": "买入价", "width": 90.0, "stretch": 0.9, "left": false},
	{"key": &"sell", "label": "卖出价", "width": 90.0, "stretch": 0.9, "left": false},
	{"key": &"stock", "label": "库存", "width": 68.0, "stretch": 0.9, "left": false},
	{"key": &"target", "label": "目标库存", "width": 112.0, "stretch": 0.9, "left": false},
	{"key": &"hold", "label": "持有", "width": 68.0, "stretch": 0.9, "left": false},
]

signal closed
signal transaction_completed(message: String)

var _state: UniverseState
var _station_id: StringName = &""

var _summary_label: Label
var _rows_box: VBoxContainer
var _ticket: TradeTicketPanel
var _supply: SupplyStrip
var _title_desk: FacilityTitleDesk
var _forge_desk: ForgeCommerceDesk
var _parts_route: PartsRouteBrief
var _production_desk: ProvisioningDesk
var _header_buttons: Dictionary = {}
var _row_cards: Dictionary = {}
var _selected: StringName = &""
var _sort_key: StringName = &""
var _sort_ascending: bool = true
var _selected_style: StyleBox


func setup(state: UniverseState, station_id: StringName, _embedded: bool = false) -> void:
	_state = state
	_station_id = station_id


func _ready() -> void:
	_state.market_changed.connect(_on_market_changed)
	var station := _state.get_station(_station_id)
	$Layout/Title.text = "大宗交易所   /   " + (station.display_name if station else "未接入")
	_summary_label = $Layout/Summary
	_rows_box = $Layout/Content/Market/Scroll/Rows
	_build_header($Layout/Content/Market/Header)
	_ticket = preload("res://scene/ui/component/tablet/app/trade/ticket.tscn").instantiate()
	_ticket.setup(_state, _station_id)
	if not knowledge_requested.get_connections().is_empty(): _ticket.knowledge_requested.connect(knowledge_requested.emit)
	_ticket.trade_completed.connect(_on_trade_completed)
	_ticket.governance_requested.connect(governance_requested.emit)
	$Layout/Content.add_child(_ticket)
	_supply = preload("res://scene/ui/component/tablet/app/trade/supply_strip.tscn").instantiate()
	if not navigate.get_connections().is_empty(): _supply.navigate.connect(navigate.emit)
	$Layout/Content/Market.add_child(_supply)
	$Layout/Content/Market.move_child(_supply,0)
	if _state.facilities.titles.has(_station_id):
		_title_desk = preload("res://scene/ui/component/tablet/app/trade/facility_title_desk.tscn").instantiate() as FacilityTitleDesk
		$Layout/Content/Market.add_child(_title_desk)
		$Layout/Content/Market.move_child(_title_desk,1)
	if _station_id==ForgeCommerce.STATION:
		_forge_desk = preload("res://scene/ui/component/tablet/app/trade/forge_commerce_desk.tscn").instantiate() as ForgeCommerceDesk
		$Layout/Content/Market.add_child(_forge_desk)
		$Layout/Content/Market.move_child(_forge_desk,1)
		_parts_route = preload("res://scene/ui/component/tablet/app/trade/parts_route_brief.tscn").instantiate() as PartsRouteBrief
		$Layout/Content/Market.add_child(_parts_route)
		$Layout/Content/Market.move_child(_parts_route,1)
	if _state.provisioning.active_at(_station_id) or _station_id==&"red_iron_station":
		_production_desk = preload("res://scene/ui/component/tablet/app/trade/provisioning.tscn").instantiate() as ProvisioningDesk
		$Layout/Content/Market.add_child(_production_desk)
		$Layout/Content/Market.move_child(_production_desk,1)
	_supply.contract_selected.connect(func() -> void:
		_selected = CivilianSupply.COMPONENT
		refresh()
		_ticket.preview_contract()
	)
	refresh()


func refresh() -> void:
	if _state == null or _rows_box == null:
		return
	_supply.bind(_state,_station_id)
	if _title_desk: _title_desk.bind(_state,_station_id)
	if _forge_desk: _forge_desk.bind(_state)
	if _parts_route: _parts_route.bind(_state)
	if _production_desk: _production_desk.bind(_state,_station_id)
	var market := _state.market_for(_station_id)
	if market == null:
		_summary_label.text = ""
		_clear_rows()
		_selected = &""
		if _ticket != null:
			_ticket.select_commodity(&"")
		return
	_summary_label.text = "信用点: %d   |   货舱容量: %d / %d   |   所属企业: %s" % [
		_state.credits,
		_state.used_cargo(),
		_state.cargo_capacity(),
		EquityGraph.NAMES.get(market.company_id, String(market.company_id)),
	]
	var sorted_ids := _sorted_commodity_ids(market)
	if sorted_ids.is_empty():
		_selected = &""
	elif _selected == &"" or not market.has_commodity(_selected):
		_selected = sorted_ids[0]
	var focused := get_viewport().gui_get_focus_owner()
	var restore: bool = focused != null and _rows_box.is_ancestor_of(focused)
	_build_rows(sorted_ids, market)
	if restore and _row_cards.has(_selected):
		_row_cards[_selected].grab_focus()
	_refresh_header_state()
	if _ticket != null:
		_ticket.select_commodity(_selected)
		_ticket.refresh()


func _on_market_changed() -> void:
	if is_visible_in_tree() and _ticket != null and not is_queued_for_deletion():
		_ticket.check_requote()
		refresh()


func _on_trade_completed(message: String) -> void:
	refresh()
	transaction_completed.emit(message)


func _build_header(parent: Container) -> void:
	var line := parent.get_node("Columns")
	for column in COLUMNS:
		var btn := preload("res://scene/ui/component/tablet/app/action.tscn").instantiate() as Button
		btn.flat = true
		btn.focus_mode = Control.FOCUS_ALL
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.size_flags_stretch_ratio = float(column["stretch"])
		btn.custom_minimum_size = Vector2(float(column["width"]), 0.0)
		btn.alignment = HORIZONTAL_ALIGNMENT_LEFT if bool(column["left"]) else HORIZONTAL_ALIGNMENT_CENTER
		btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		btn.add_theme_font_size_override("font_size", 22)
		for style_name in ["normal", "hover", "pressed", "disabled"]:
			btn.add_theme_stylebox_override(style_name, StyleBoxEmpty.new())
		var focus_style := StyleBoxFlat.new()
		focus_style.bg_color = Color(0.0, 0.0, 0.0, 0.0)
		focus_style.border_color = MINT
		focus_style.border_width_bottom = 2
		btn.add_theme_stylebox_override("focus", focus_style)
		btn.add_theme_color_override("font_color", MUTED)
		btn.add_theme_color_override("font_hover_color", INK)
		btn.pressed.connect(_sort_by.bind(column["key"]))
		line.add_child(btn)
		_header_buttons[column["key"]] = btn


func _refresh_header_state() -> void:
	for column in COLUMNS:
		var key: StringName = column["key"]
		var btn := _header_buttons.get(key) as Button
		if btn == null:
			continue
		var text := String(column["label"])
		var active := key == _sort_key
		if active:
			text += ("▲" if _sort_ascending else "▼")
		btn.text = text
		var ink := AMBER if active else MUTED
		btn.add_theme_color_override("font_color", ink)
		btn.add_theme_color_override("font_pressed_color", INK)
		btn.add_theme_color_override("font_focus_color", ink)


func _sort_by(key: StringName) -> void:
	if _sort_key == key:
		_sort_ascending = not _sort_ascending
	else:
		_sort_key = key
		_sort_ascending = true
	refresh()


func _sorted_commodity_ids(market: StationMarketState) -> Array[StringName]:
	var ids: Array[StringName] = []
	for cid in TRADE_COMMODITIES:
		if market.has_commodity(cid):
			ids.append(cid)
	if _sort_key == &"" or ids.size() <= 1:
		return ids
	var indices := {}
	for i in ids.size():
		indices[ids[i]] = i
	var ascending := _sort_ascending
	ids.sort_custom(func(a: StringName, b: StringName) -> bool:
		var cmp := _compare_commodities(a, b, market)
		if cmp == 0:
			return int(indices.get(a, 0)) < int(indices.get(b, 0))
		return cmp < 0 if ascending else cmp > 0
	)
	return ids


func _compare_commodities(a: StringName, b: StringName, market: StationMarketState) -> int:
	if _sort_key == &"name":
		var def_a := _state.commodities.get(a) as CommodityDef
		var def_b := _state.commodities.get(b) as CommodityDef
		if def_a == null or def_b == null:
			return 0
		return def_a.display_name.naturalnocasecmp_to(def_b.display_name)
	match _sort_key:
		&"buy":
			return _compare_int(market.buy_price(a), market.buy_price(b))
		&"sell":
			return _compare_int(market.sell_price(a), market.sell_price(b))
		&"stock":
			return _compare_int(market.stock_of(a), market.stock_of(b))
		&"target":
			return _compare_int(market.target_stock_of(a), market.target_stock_of(b))
		&"hold":
			return _compare_int(_state.cargo_qty(a), _state.cargo_qty(b))
	return 0


func _compare_int(a: int, b: int) -> int:
	if a < b:
		return -1
	if a > b:
		return 1
	return 0


func _clear_rows() -> void:
	for child in _rows_box.get_children():
		_rows_box.remove_child(child)
		child.queue_free()
	_row_cards.clear()


func _build_rows(sorted_ids: Array[StringName], market: StationMarketState) -> void:
	_clear_rows()
	for cid in sorted_ids:
		var def := _state.commodities.get(cid) as CommodityDef
		if def == null:
			continue
		var mult := market.price_multiplier(cid)
		var ink := MINT if mult <= 0.92 else (DANGER if mult >= 1.15 else INK)
		var card := preload("res://scene/ui/component/tablet/app/trade/commodity.tscn").instantiate() as PanelContainer
		card.set_meta("trade_row",true)
		card.name = "Commodity_" + String(cid)
		_rows_box.add_child(card)
		var line := card.get_node("Values")
		var values := [
			def.display_name,
			str(market.buy_price(cid)),
			str(market.sell_price(cid)),
			str(market.stock_of(cid)),
			str(market.target_stock_of(cid)),
			str(_state.cargo_qty(cid)),
		]
		for i in COLUMNS.size():
			var column: Dictionary = COLUMNS[i]
			var cell := preload("res://scene/ui/component/tablet/app/info.tscn").instantiate() as Label
			cell.autowrap_mode = TextServer.AUTOWRAP_OFF
			cell.text = values[i]
			cell.mouse_filter = Control.MOUSE_FILTER_IGNORE
			cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			cell.size_flags_stretch_ratio = float(column["stretch"])
			cell.custom_minimum_size.x = float(column["width"])
			cell.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT if bool(column["left"]) else HORIZONTAL_ALIGNMENT_CENTER
			cell.add_theme_color_override("font_color", ink)
			line.add_child(cell)

		card.gui_input.connect(_on_row_gui_input.bind(cid, card))
		card.focus_entered.connect(_select_commodity.bind(cid))
		_row_cards[cid] = card
	_update_selection_styles()


func _on_row_gui_input(event: InputEvent, cid: StringName, card: PanelContainer) -> void:
	if event is InputEventMouseButton:
		var button := event as InputEventMouseButton
		if button.button_index == MOUSE_BUTTON_LEFT and button.pressed:
			card.grab_focus()
			_select_commodity(cid)
			card.accept_event()


func _select_commodity(cid: StringName) -> void:
	if cid == _selected:
		return
	_selected = cid
	_update_selection_styles()
	if _ticket != null:
		_ticket.select_commodity(cid)


func _update_selection_styles() -> void:
	if _selected_style == null:
		var base := _rows_box.get_theme_stylebox("panel", "PanelContainer")
		if base is StyleBoxFlat:
			var style := base.duplicate() as StyleBoxFlat
			style.bg_color = Color(0.078, 0.2, 0.24, 1.0)
			style.border_color = MINT
			style.set_border_width_all(2)
			_selected_style = style
		else:
			_selected_style = base
	for cid in _row_cards:
		var card := _row_cards[cid] as PanelContainer
		if card == null:
			continue
		if cid == _selected and _selected_style != null:
			card.add_theme_stylebox_override("panel", _selected_style)
		else:
			card.remove_theme_stylebox_override("panel")
