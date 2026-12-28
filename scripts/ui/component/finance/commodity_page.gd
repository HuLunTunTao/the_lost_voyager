class_name CommodityPage
extends VBoxContainer

## 平板大宗行情通：左侧按税后单件价差排行跑商机会，右侧展示选中商品在各行情站的挂牌详情。

const INK := Color("#ffe9bb")
const MINT := Color("#92cbb0")
const RED := Color("#ff806a")
const AMBER := Color("#efbb69")
const MUTED := Color("#a2b9b8")
const MAX_OPPORTUNITIES := 12
const NARROW_WIDTH := 1210.0
const NARROW_MIN_HEIGHT := 1040.0
const RISK_LABELS: Array[String] = ["安全", "中危", "高危"]
const RISK_COLORS: Array[Color] = [MINT, AMBER, RED]
const OPPORTUNITY_ROW := preload("res://scene/ui/component/finance/trade_opportunity.tscn")
const QUOTE_ROW := preload("res://scene/ui/component/finance/station_quote.tscn")
const OPPORTUNITY_COLUMNS: Array[Dictionary] = [
	{"label": "商品", "width": 148.0, "stretch": 1.2, "left": true},
	{"label": "买站 → 卖站", "width": 186.0, "stretch": 1.9, "left": true},
	{"label": "价差", "width": 72.0, "stretch": 0.8, "left": false},
	{"label": "航程/风险", "width": 92.0, "stretch": 1.0, "left": false},
]
const QUOTE_COLUMNS: Array[Dictionary] = [
	{"label": "站点", "width": 218.0, "stretch": 3.0, "left": true},
	{"label": "买价", "width": 66.0, "stretch": 0.8, "left": false},
	{"label": "税后卖价", "width": 82.0, "stretch": 0.9, "left": false},
	{"label": "库存/目标", "width": 92.0, "stretch": 1.0, "left": false},
]

var state: UniverseState
var _selected: StringName = &""
var _pinned: bool = false
var _station_entries: Array[Dictionary] = []
var _opportunities: Array[Dictionary] = []
var _shown: Array[Dictionary] = []
var _positive_commodities: int = 0
var _positive_ids: Dictionary = {}
var _opportunity_cards: Dictionary = {}
var _base_row_style: StyleBox
var _selected_row_style: StyleBox

@onready var columns: BoxContainer = %Columns


func _ready() -> void:
	_build_header(%OpportunityHeader, OPPORTUNITY_COLUMNS)
	_build_header(%QuoteHeader, QUOTE_COLUMNS)
	for scroll: ScrollContainer in [%OpportunityScroll, %QuoteScroll]:
		scroll.resized.connect(_sync_header_margins)
		(scroll.get_child(0) as Control).resized.connect(_sync_header_margins)
	resized.connect(_update_layout)
	_update_layout.call_deferred()
	_sync_header_margins.call_deferred()


func setup(source: UniverseState) -> void:
	state = source


func _update_layout() -> void:
	if not is_inside_tree() or not is_node_ready():
		return
	var narrow := size.x < NARROW_WIDTH
	columns.vertical = narrow
	custom_minimum_size.y = NARROW_MIN_HEIGHT if narrow else 0.0


func refresh() -> void:
	if state == null or not is_node_ready():
		return
	_station_entries = _collect_stations()
	_opportunities = _collect_opportunities()
	if not _pinned or _selected == &"" or not state.commodities.has(_selected):
		_selected = _default_selection()
	_shown.clear()
	_positive_commodities = 0
	_positive_ids.clear()
	for opportunity in _opportunities:
		var cid: StringName = opportunity["commodity"]
		if _positive_ids.has(cid):
			continue
		_positive_ids[cid] = true
		_positive_commodities += 1
		if _shown.size() < MAX_OPPORTUNITIES:
			_shown.append(opportunity)
	_refresh_summary()
	_refresh_opportunities()
	_refresh_quotes()
	_refresh_traffic()


func select_commodity(id: StringName) -> void:
	if state == null or not state.commodities.has(id):
		return
	_selected = id
	_pinned = true
	if not is_node_ready():
		return
	_apply_opportunity_styles()
	_refresh_quotes()


func _default_selection() -> StringName:
	if not _opportunities.is_empty():
		var best: StringName = _opportunities[0]["commodity"]
		return best
	for cid in state.commodities:
		return StringName(cid)
	return &""


func _collect_stations() -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	var well_order := {}
	for key in state.wells:
		well_order[key] = well_order.size()
	for key in state.markets:
		var sid := StringName(key)
		var market := state.market_for(sid) as StationMarketState
		if market == null:
			continue
		var wid := state.station_well(sid)
		var well := state.wells.get(wid) as GravityWellDef
		if well == null:
			continue
		var station := state.get_station(sid) as WellStationDef
		var station_name := market.station_name
		if station_name.is_empty() and station != null:
			station_name = station.display_name
		if station_name.is_empty():
			station_name = String(sid)
		entries.append({
			"station_id": sid,
			"market": market,
			"well_id": wid,
			"well": well,
			"station_name": station_name,
			"well_order": int(well_order.get(wid, 0)),
		})
	entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a["well_order"]) != int(b["well_order"]):
			return int(a["well_order"]) < int(b["well_order"])
		var a_name := String(a["station_name"])
		var b_name := String(b["station_name"])
		if a_name != b_name:
			return a_name < b_name
		return String(a["station_id"]) < String(b["station_id"])
	)
	return entries


func _collect_opportunities() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var reach_cache: Dictionary = {}
	for key in state.commodities:
		var cid := StringName(key)
		var def := state.commodities[cid] as CommodityDef
		if def == null:
			continue
		var listings: Array[Dictionary] = []
		for entry in _station_entries:
			var market := entry["market"] as StationMarketState
			if not market.has_commodity(cid):
				continue
			var wid: StringName = entry["well_id"]
			var well := entry["well"] as GravityWellDef
			var rate := state.governance.basis_points(wid)
			var gross := market.sell_price(cid)
			listings.append({
				"station_id": entry["station_id"],
				"station_name": entry["station_name"],
				"well_id": wid,
				"well_name": well.display_name,
				"buy": market.buy_price(cid),
				"net_sell": gross - GovernanceService.portion(gross, rate, true),
				"stock": market.stock_of(cid),
				"target": market.target_stock_of(cid),
			})
		for origin in listings:
			if int(origin["stock"]) <= 0:
				continue
			var origin_well: StringName = origin["well_id"]
			var reach := reach_cache.get(origin_well) as StarmapReach
			if reach == null:
				reach = StarmapReach.measure(state.wells, origin_well)
				reach_cache[origin_well] = reach
			for dest in listings:
				if dest["station_id"] == origin["station_id"]:
					continue
				var dest_well: StringName = dest["well_id"]
				var hops := reach.distance_to(dest_well)
				if hops < 0:
					continue
				var spread := int(dest["net_sell"]) - int(origin["buy"])
				if spread <= 0:
					continue
				var risk := 0
				for route_well in reach.route_to(dest_well):
					risk = maxi(risk, state.get_well_danger(route_well))
				result.append({
					"commodity": cid,
					"def": def,
					"origin": origin,
					"dest": dest,
					"spread": spread,
					"hops": hops,
					"risk": clampi(risk, 0, RISK_LABELS.size() - 1),
				})
	result.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a["spread"]) != int(b["spread"]):
			return int(a["spread"]) > int(b["spread"])
		if int(a["hops"]) != int(b["hops"]):
			return int(a["hops"]) < int(b["hops"])
		if int(a["risk"]) != int(b["risk"]):
			return int(a["risk"]) < int(b["risk"])
		var a_commodity := String(a["commodity"])
		var b_commodity := String(b["commodity"])
		if a_commodity != b_commodity:
			return a_commodity < b_commodity
		var a_origin := String(a["origin"]["station_id"])
		var b_origin := String(b["origin"]["station_id"])
		if a_origin != b_origin:
			return a_origin < b_origin
		return String(a["dest"]["station_id"]) < String(b["dest"]["station_id"])
	)
	return result


func _sync_header_margins() -> void:
	if not is_node_ready():
		return
	# 表头在滚动区外，需补上滚动区右侧滚动条占用的宽度，才能与行内文字对齐。
	for pair in [[%OpportunityHeader, %OpportunityScroll], [%QuoteHeader, %QuoteScroll]]:
		var margin := (pair[0] as HBoxContainer).get_parent() as MarginContainer
		var scroll := pair[1] as ScrollContainer
		if margin == null:
			continue
		var content := scroll.get_child(0) as Control
		var gutter := maxf(0.0, scroll.size.x - content.size.x)
		margin.add_theme_constant_override("margin_right", 10 + int(round(gutter)))


func _build_header(line: HBoxContainer, definitions: Array[Dictionary]) -> void:
	for column in definitions:
		var label := Label.new()
		label.text = String(column["label"])
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		label.size_flags_stretch_ratio = float(column["stretch"])
		label.custom_minimum_size.x = float(column["width"])
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT if bool(column["left"]) else HORIZONTAL_ALIGNMENT_RIGHT
		label.add_theme_font_size_override("font_size", 18)
		label.add_theme_color_override("font_color", MUTED)
		label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		line.add_child(label)


func _make_cell(column: Dictionary, text: String, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.size_flags_stretch_ratio = float(column["stretch"])
	label.custom_minimum_size.x = float(column["width"])
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT if bool(column["left"]) else HORIZONTAL_ALIGNMENT_RIGHT
	label.add_theme_font_size_override("font_size", 18)
	label.add_theme_color_override("font_color", color)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.autowrap_mode = TextServer.AUTOWRAP_OFF
	return label


func _clear_rows(box: Node) -> void:
	for child in box.get_children():
		box.remove_child(child)
		child.queue_free()


func _refresh_summary() -> void:
	if _opportunities.is_empty():
		%Summary.text = "已接入 %d 个行情站  ·  当前暂无正价差路线" % _station_entries.size()
		%OpportunityRest.text = ""
		return
	if _shown.size() < _positive_commodities:
		%Summary.text = "已接入 %d 个行情站  ·  %d 类商品有正价差（显示前 %d 类，共 %d 条路线）" % [
			_station_entries.size(), _positive_commodities, _shown.size(), _opportunities.size()
		]
	else:
		%Summary.text = "已接入 %d 个行情站  ·  %d 类商品有正价差（共 %d 条路线）" % [
			_station_entries.size(), _positive_commodities, _opportunities.size()
		]
	var rest := PackedStringArray()
	for key in state.commodities:
		var cid := StringName(key)
		if _positive_ids.has(cid):
			continue
		var def := state.commodities[cid] as CommodityDef
		if def != null:
			rest.append(def.display_name)
	%OpportunityRest.text = "" if rest.is_empty() else "其余 %d 类商品暂无正价差：%s" % [rest.size(), "、".join(rest)]


func _opportunity_key(opportunity: Dictionary) -> String:
	return "%s|%s|%s" % [
		String(opportunity["commodity"]),
		String(opportunity["origin"]["station_id"]),
		String(opportunity["dest"]["station_id"]),
	]


func _opportunity_tooltip(opportunity: Dictionary) -> String:
	var origin: Dictionary = opportunity["origin"]
	var dest: Dictionary = opportunity["dest"]
	var hops := int(opportunity["hops"])
	return "%s\n买入 %s（%s）：%d Cr · 库存 %d/%d\n卖出 %s（%s）：税后 %d Cr · 库存 %d/%d\n单件价差 +%d Cr · 航程 %s · 风险 %s" % [
		(opportunity["def"] as CommodityDef).display_name,
		origin["station_name"], origin["well_name"], int(origin["buy"]), int(origin["stock"]), int(origin["target"]),
		dest["station_name"], dest["well_name"], int(dest["net_sell"]), int(dest["stock"]), int(dest["target"]),
		int(opportunity["spread"]),
		"本井" if hops == 0 else "%d 跳" % hops,
		RISK_LABELS[int(opportunity["risk"])],
	]


func _refresh_opportunities() -> void:
	var focused_key := ""
	var focused := get_viewport().gui_get_focus_owner()
	if focused != null and focused.has_meta("opportunity_key"):
		focused_key = String(focused.get_meta("opportunity_key"))
	_clear_rows(%OpportunityRows)
	_opportunity_cards.clear()
	for index in _shown.size():
		var opportunity: Dictionary = _shown[index]
		var cid: StringName = opportunity["commodity"]
		var def := opportunity["def"] as CommodityDef
		var origin: Dictionary = opportunity["origin"]
		var dest: Dictionary = opportunity["dest"]
		var hops := int(opportunity["hops"])
		var risk := int(opportunity["risk"])
		var key := _opportunity_key(opportunity)
		var card := OPPORTUNITY_ROW.instantiate() as PanelContainer
		card.name = "Opportunity_%d" % index
		card.set_meta("opportunity_key", key)
		card.set_meta("commodity", cid)
		card.tooltip_text = _opportunity_tooltip(opportunity)
		%OpportunityRows.add_child(card)
		var values := card.get_node("Values") as HBoxContainer
		var route_text := "%s → %s" % [origin["well_name"], dest["well_name"]]
		if hops == 0:
			route_text = "%s（本井）" % origin["well_name"]
		var texts := [
			def.display_name,
			route_text,
			"+%d Cr" % int(opportunity["spread"]),
			("本井 · " if hops == 0 else "%d 跳 · " % hops) + RISK_LABELS[risk],
		]
		for column_index in OPPORTUNITY_COLUMNS.size():
			var column: Dictionary = OPPORTUNITY_COLUMNS[column_index]
			var color := INK
			if column_index == 0 and cid == _selected:
				color = AMBER
			elif column_index == 2:
				color = MINT
			elif column_index == 3:
				color = RISK_COLORS[risk]
			values.add_child(_make_cell(column, String(texts[column_index]), color))
		if _base_row_style == null:
			_base_row_style = card.get_theme_stylebox("panel")
		card.add_theme_stylebox_override("panel", _row_style(cid == _selected))
		_opportunity_cards[key] = card
		card.gui_input.connect(_on_opportunity_input.bind(cid, card))
		card.focus_entered.connect(_select_from_card.bind(cid))
	%OpportunityEmpty.visible = _shown.is_empty()
	if not focused_key.is_empty() and _opportunity_cards.has(focused_key):
		(_opportunity_cards[focused_key] as Control).grab_focus()


func _row_style(selected: bool) -> StyleBox:
	if _base_row_style == null:
		return null
	if _selected_row_style == null:
		var style := _base_row_style.duplicate() as StyleBoxFlat
		if style != null:
			style.bg_color = Color(0.078, 0.22, 0.26, 1.0)
			style.border_color = MINT
			style.set_border_width_all(2)
			_selected_row_style = style
		else:
			_selected_row_style = _base_row_style
	return _selected_row_style if selected else _base_row_style


func _apply_opportunity_styles() -> void:
	if _base_row_style == null:
		return
	for key in _opportunity_cards:
		var card := _opportunity_cards[key] as PanelContainer
		if card == null:
			continue
		var cid: StringName = card.get_meta("commodity")
		card.add_theme_stylebox_override("panel", _row_style(cid == _selected))
		var values := card.get_node_or_null("Values") as HBoxContainer
		if values != null and values.get_child_count() > 0:
			var name_cell := values.get_child(0) as Label
			if name_cell != null:
				name_cell.add_theme_color_override("font_color", AMBER if cid == _selected else INK)


func _on_opportunity_input(event: InputEvent, cid: StringName, card: PanelContainer) -> void:
	if event is InputEventMouseButton:
		var button := event as InputEventMouseButton
		if button.button_index == MOUSE_BUTTON_LEFT and button.pressed:
			card.grab_focus()
			_select_from_card(cid)
			card.accept_event()


## 键盘焦点移到机会行或点击时调用；与完整刷新分开，避免重建正在响应聚焦的行。
func _select_from_card(cid: StringName) -> void:
	if cid == _selected:
		_pinned = true
		return
	select_commodity(cid)


func _refresh_quotes() -> void:
	var def := state.commodities.get(_selected) as CommodityDef
	var quotes: Array[Dictionary] = []
	var min_buy := 0
	var max_sell := 0
	if def != null:
		for entry in _station_entries:
			var market := entry["market"] as StationMarketState
			if not market.has_commodity(_selected):
				continue
			var wid: StringName = entry["well_id"]
			var well := entry["well"] as GravityWellDef
			var rate := state.governance.basis_points(wid)
			var gross := market.sell_price(_selected)
			var net_sell := gross - GovernanceService.portion(gross, rate, true)
			var buy := market.buy_price(_selected)
			var stock := market.stock_of(_selected)
			var target := market.target_stock_of(_selected)
			if stock > 0 and (min_buy == 0 or buy < min_buy):
				min_buy = buy
			if max_sell == 0 or net_sell > max_sell:
				max_sell = net_sell
			quotes.append({
				"station_id": entry["station_id"],
				"well_name": well.display_name,
				"station_name": String(entry["station_name"]),
				"buy": buy,
				"net_sell": net_sell,
				"tax_rate": rate,
				"stock": stock,
				"target": target,
			})
	quotes.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a["buy"]) != int(b["buy"]):
			return int(a["buy"]) < int(b["buy"])
		if int(a["net_sell"]) != int(b["net_sell"]):
			return int(a["net_sell"]) > int(b["net_sell"])
		return String(a["well_name"]) + String(a["station_name"]) < String(b["well_name"]) + String(b["station_name"])
	)
	%QuoteSelected.text = def.display_name if def != null else "未选择商品"
	var held := state.cargo_qty(_selected) if def != null else 0
	%QuoteHoldings.text = "货舱持有 %d 件" % held
	%QuoteHoldings.visible = held > 0
	var best_route := _best_route_for(_selected)
	if best_route.is_empty():
		%QuoteBest.text = "当前挂牌站之间暂无正价差。"
		%QuoteBest.add_theme_color_override("font_color", MUTED)
	else:
		%QuoteBest.text = "最优路线  %s → %s  ·  +%d Cr  ·  %s  ·  %s" % [
			best_route["origin"]["station_name"],
			best_route["dest"]["station_name"],
			int(best_route["spread"]),
			"本井" if int(best_route["hops"]) == 0 else "%d 跳" % int(best_route["hops"]),
			RISK_LABELS[int(best_route["risk"])],
		]
		%QuoteBest.add_theme_color_override("font_color", MINT)
	_clear_rows(%QuoteRows)
	for quote in quotes:
		var card := QUOTE_ROW.instantiate() as PanelContainer
		card.name = "Quote_%s" % String(quote["station_id"])
		card.tooltip_text = "买入价 · 税后卖价 · 现存/目标\n税后卖价已扣地方商品税（%s），整批税按整单取整。" % _rate_label(int(quote["tax_rate"]))
		%QuoteRows.add_child(card)
		var values := card.get_node("Values") as HBoxContainer
		var buy := int(quote["buy"])
		var net_sell := int(quote["net_sell"])
		var stock := int(quote["stock"])
		var target := int(quote["target"])
		var texts := [
			"%s · %s" % [quote["well_name"], quote["station_name"]],
			str(buy),
			str(net_sell),
			"%d/%d" % [stock, target],
		]
		for column_index in QUOTE_COLUMNS.size():
			var color := INK
			if column_index == 1 and stock > 0 and min_buy > 0 and buy == min_buy:
				color = MINT
			elif column_index == 2 and max_sell > 0 and net_sell == max_sell:
				color = AMBER
			elif column_index == 3 and stock * 4 < target:
				color = RED
			values.add_child(_make_cell(QUOTE_COLUMNS[column_index], String(texts[column_index]), color))
	%QuoteEmpty.visible = quotes.is_empty()


func _best_route_for(cid: StringName) -> Dictionary:
	for opportunity in _opportunities:
		if opportunity["commodity"] == cid:
			return opportunity
	return {}


func _rate_label(basis_points: int) -> String:
	if basis_points % 100 == 0:
		return "%d%%" % int(basis_points / 100.0)
	return "%.2f%%" % (float(basis_points) / 100.0)


func _refresh_traffic() -> void:
	var rows := PackedStringArray()
	for convoy: ConvoyState in state.economy.fleet.ships.values():
		rows.append("%s     %s" % [convoy.title, convoy.route(state)])
	%Traffic.text = "\n".join(rows) if not rows.is_empty() else "暂无运营中的货船。"
