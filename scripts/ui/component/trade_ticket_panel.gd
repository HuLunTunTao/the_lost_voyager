class_name TradeTicketPanel
extends PanelContainer

## 交易单：列表选中商品后，在这里设定买卖方向与数量并查看逐件定价明细。
## 行情只通过 UniverseState 的只读预览获取，本组件不自行推算价格或改动市场。

signal knowledge_requested(key: String, filter: String)
signal governance_requested(id: StringName)

signal trade_completed(message: String)

const NetGateway := preload("res://scripts/net/rpg_net_gateway.gd")
const INK := Color("#ffe9bb")
const MUTED := Color("#a2b9b8")
const MINT := Color("#92cbb0")
const AMBER := Color("#efbb69")
const DANGER := Color("#ff8867")

var _state: UniverseState
var _station_id: StringName = &""
var _selected: StringName = &""
var _buy_mode: bool = true
var _tender_only := false
var _quantity: int = 1
var _formula_open: bool = false

var _empty_label: Label
var _body_scroll: ScrollContainer
var _name_label: KnowledgeLink
var _market_label: Label
var _buy_mode_btn: Button
var _sell_mode_btn: Button
var _qty_edit: LineEdit
var _minus_btn: Button
var _plus_btn: Button
var _max_btn: Button
var _limit_label: Label
var _detail_box: VBoxContainer
var _breakdown_box: VBoxContainer
var _total_label: Label
var _after_label: Label
var _next_label: Label
var _formula_toggle: Button
var _formula_label: Label
var _last_quote: Array = []
var _requote := false
var _confirm_btn: Button
var _feedback_label: Label
var _net_connected := false


func setup(state: UniverseState, station_id: StringName) -> void:
	_state = state
	_station_id = station_id


func _ready() -> void:
	(%RegionalReceipt as RegionalReceiptPanel).region_requested.connect(governance_requested.emit)
	(%LastSale as RegionalReceiptPanel).region_requested.connect(governance_requested.emit)
	_empty_label = $Layout/Empty
	_body_scroll = $Layout/Scroll
	_name_label = $Layout/Scroll/Body/Name
	_market_label = $Layout/Scroll/Body/Market
	_buy_mode_btn = $Layout/Scroll/Body/Direction/Buy
	_sell_mode_btn = $Layout/Scroll/Body/Direction/Sell
	_minus_btn = $Layout/Scroll/Body/Quantity/Minus
	_plus_btn = $Layout/Scroll/Body/Quantity/Plus
	_qty_edit = $Layout/Scroll/Body/Quantity/Edit
	_max_btn = $Layout/Scroll/Body/Quantity/Max
	_limit_label = $Layout/Scroll/Body/Limit
	_detail_box = $Layout/Scroll/Body/Details
	_breakdown_box = $Layout/Scroll/Body/Details/Breakdown
	_total_label = $Layout/Scroll/Body/Details/Total
	_after_label = $Layout/Scroll/Body/Details/After
	_next_label = $Layout/Scroll/Body/Details/Next
	_formula_toggle = $Layout/Scroll/Body/Toggle
	_formula_label = $Layout/Scroll/Body/Formula
	_confirm_btn = $Layout/Confirm
	_feedback_label = $Layout/Feedback
	_buy_mode_btn.pressed.connect(_set_mode.bind(true))
	_sell_mode_btn.pressed.connect(_set_mode.bind(false))
	_minus_btn.pressed.connect(_change_quantity.bind(-1))
	_qty_edit.text_changed.connect(_on_qty_text_changed)
	_qty_edit.text_submitted.connect(func(_text: String) -> void: _commit_quantity_text())
	_qty_edit.focus_exited.connect(_commit_quantity_text)
	_plus_btn.pressed.connect(_change_quantity.bind(1))
	_max_btn.pressed.connect(_use_max_quantity)
	_formula_toggle.pressed.connect(_on_formula_toggled)
	_confirm_btn.pressed.connect(_do_trade)
	%BackToMarket.pressed.connect(_back_to_market)
	refresh()


func selected_commodity() -> StringName:
	return _selected


func select_commodity(commodity_id: StringName) -> void:
	if _selected == commodity_id:
		return
	_requote = false
	_tender_only = false
	_selected = commodity_id
	%LastSale.visible = false
	%LastSaleHeading.visible = false
	_quantity = 1
	_clear_feedback()
	refresh()


func refresh() -> void:
	if _empty_label == null:
		return
	%TenderIntent.visible = _tender_only
	if _state == null or _selected == &"":
		_show_empty()
		return
	if _tender_only and _state.supply.procurement == CivilianSupply.Procurement.FULFILLED and _state.supply.procurement_seller == &"player":
		var paid := _state.supply.procurement_receipt
		_show_empty("公共采购已验收\n实收 %s（税 %s，货款 %s）" % [
			GovernanceMoney.amount(paid.get("net",0)), GovernanceMoney.amount(paid.get("tax",0)),
			GovernanceMoney.amount(paid.get("gross",0))])
		return
	var market := _state.market_for(_station_id)
	var def := _state.commodities.get(_selected) as CommodityDef
	if market == null or def == null or not market.has_commodity(_selected):
		_show_empty()
		return
	var quote := _preview()
	if not bool(quote.get("ok", false)):
		_show_empty(String(quote.get("reason","在左侧选择商品")))
		return
	$Layout/Scroll/Body/Direction.visible = not _tender_only
	$Layout/Scroll/Body/Quantity.visible = not _tender_only

	_last_quote = _signature(quote)
	%RegionalReceipt.visible = not _buy_mode
	_total_label.visible = _buy_mode
	if not _buy_mode:
		var district := _state.get_controlling_faction(_state.station_well(_station_id))
		(%RegionalReceipt as RegionalReceiptPanel).bind(quote.receipt,district.display_name if district else "")
	var max_qty := int(quote.get("max", 0))
	var actual_qty := int(quote.get("quantity", 0))
	if max_qty > 0:
		_quantity = clampi(actual_qty, 1, max_qty)
	else:
		# 上限为 0 时仍保留一个可编辑的 1，但确认按钮保持禁用。
		_quantity = 1
	_sync_quantity_edit()

	_empty_label.visible = false
	_body_scroll.visible = true
	_confirm_btn.visible = true

	_name_label.configure(KnowledgeRef.key("commodity",_selected),knowledge_requested.emit,not knowledge_requested.get_connections().is_empty())
	_name_label.text = def.display_name
	_market_label.text = "站内库存 %d  ·  目标库存 %d  ·  你持有 %d" % [
		market.stock_of(_selected),
		market.target_stock_of(_selected),
		_state.cargo_qty(_selected),
	]
	_buy_mode_btn.theme_type_variation = &"Active" if _buy_mode else &""
	_sell_mode_btn.theme_type_variation = &"Active" if not _buy_mode else &""

	_minus_btn.disabled = max_qty <= 0 or _quantity <= 1
	_plus_btn.disabled = max_qty <= 0 or _quantity >= max_qty
	_max_btn.disabled = max_qty <= 0 or _quantity >= max_qty

	if _buy_mode:
		var limits: Dictionary = quote.get("limits", {})
		_limit_label.text = "最多可买 %d 件（库存 %d · 货舱可装 %d · 信用点可买 %d）" % [
			max_qty,
			int(limits.get("stock", 0)),
			int(limits.get("space", 0)),
			int(limits.get("credit", 0)),
		]
	else:
		var contract := String(quote.get("contract",""))
		_limit_label.text = "公共采购 · 港务补给验收，不进入现货库存" if not contract.is_empty() else (
			"最多可卖 %d 件（持有 %d 件）" % [max_qty,_state.cargo_qty(_selected)])
		if FreightRoutes.bounded_material(_selected) and max_qty<_state.cargo_qty(_selected):
			_limit_label.text += " · 原料仓容含在途预留"

	_detail_box.visible = actual_qty > 0
	if actual_qty > 0:
		_fill_breakdown(quote)
		_total_label.text = "合计 %d 信用点  ·  均价 %.1f" % [int(quote["total"]), float(quote["average"])]
		_after_label.text = "成交后：库存 %d → %d，持有 %d → %d\n货舱 %d → %d，信用点 %d → %d" % [
			int(quote["stock_before"]),
			int(quote["stock_after"]),
			_state.cargo_qty(_selected),
			int(quote["held_after"]),
			_state.used_cargo(),
			int(quote["used_cargo_after"]),
			_state.credits,
			int(quote["credits_after"]),
		]
		if _buy_mode:
			if int(quote["stock_after"]) <= 0:
				_next_label.text = "站点库存已清空"
			else:
				_next_label.text = "下一件买入价 %d，卖出价 %d" % [
					int(quote["next_buy_price"]),
					int(quote["next_sell_price"]),
				]
		else:
			_next_label.text = "整批验收后用于港务，不进入双潮现货" if _tender_only else "下一件卖出价 %d" % int(quote["next_sell_price"])

	var action := "买入" if _buy_mode else ("完成公共采购" if not String(quote.get("contract","")).is_empty() else "卖出")
	if actual_qty <= 0:
		_confirm_btn.disabled = true
		_confirm_btn.text = "暂无可%s数量" % action
	else:
		_confirm_btn.disabled = false
		if _buy_mode:
			_confirm_btn.text = "确认买入 %d 件  -%d" % [actual_qty, int(quote["total"])]
		else:
			_confirm_btn.text = "确认%s %d 件  +%s" % [action,actual_qty,GovernanceMoney.amount(quote.receipt.net)]

	_formula_label.text = "价格来自已托管的公共订单：每组 %d Cr，按双潮税率结算。" % CivilianSupply.CONTRACT_UNIT if _tender_only else _build_formula_text(quote, market)
	_formula_label.visible = _formula_open
	_formula_toggle.text = "收起价格说明" if _formula_open else "价格如何计算？"


func _preview() -> Dictionary:
	if _tender_only:
		return _state.preview_sell(_station_id,_selected,CivilianSupply.CONTRACT_QTY,UniverseState.SaleIntent.TENDER)
	if _buy_mode:
		return _state.preview_buy(_station_id, _selected, _quantity)
	return _state.preview_sell(_station_id, _selected, _quantity, UniverseState.SaleIntent.MARKET)


func preview_contract() -> void:
	if _selected != CivilianSupply.COMPONENT or _station_id != CivilianSupply.YARD: return
	_tender_only = true
	_buy_mode = false
	_quantity = CivilianSupply.CONTRACT_QTY
	_requote = false
	_clear_feedback()
	refresh()
	if _confirm_btn.visible and not _confirm_btn.disabled: _confirm_btn.grab_focus()
	else: %BackToMarket.grab_focus()


func _back_to_market() -> void:
	_tender_only = false
	_buy_mode = false
	_quantity = 1
	_requote = false
	_clear_feedback()
	refresh()
	if _sell_mode_btn.is_visible_in_tree(): _sell_mode_btn.grab_focus()


func _current_max() -> int:
	if _state == null or _selected == &"":
		return 0
	if _buy_mode:
		return int(_state.buy_limits(_station_id, _selected).get("max", 0))
	return _state.sell_limit(_station_id,_selected)


func _set_mode(is_buy: bool) -> void:
	if _tender_only:
		return
	if _buy_mode == is_buy:
		return
	_buy_mode = is_buy
	_quantity = 1
	_clear_feedback()
	refresh()


func _change_quantity(delta: int) -> void:
	if _state == null or _selected == &"":
		return
	var max_qty := _current_max()
	if max_qty <= 0:
		return
	_quantity = clampi(_quantity + delta, 1, max_qty)
	refresh()


func _use_max_quantity() -> void:
	if _state == null or _selected == &"":
		return
	var max_qty := _current_max()
	if max_qty <= 0:
		return
	_quantity = max_qty
	refresh()


func _on_qty_text_changed(new_text: String) -> void:
	var filtered := _digits_only(new_text)
	if filtered != new_text:
		_qty_edit.text = filtered
		_qty_edit.caret_column = filtered.length()


func _commit_quantity_text() -> void:
	if _qty_edit == null:
		return
	var raw := _qty_edit.text.strip_edges()
	var parsed := 1
	var valid := raw.is_valid_int()
	if valid:
		parsed = int(raw)
	var max_qty := _current_max()
	var action := "买" if _buy_mode else "卖"
	if max_qty <= 0:
		_quantity = 1
		_set_feedback("当前没有可%s的数量" % action, AMBER)
	elif not valid or parsed < 1:
		_quantity = 1
		_set_feedback("数量需为大于 0 的整数，已重置为 1", AMBER)
	elif parsed > max_qty:
		_quantity = max_qty
		_set_feedback("最多可%s %d 件，数量已调整" % [action, max_qty], AMBER)
	else:
		_quantity = parsed
	_sync_quantity_edit()
	refresh()


func _sync_quantity_edit() -> void:
	if _qty_edit != null and _qty_edit.text != str(_quantity):
		_qty_edit.text = str(_quantity)


func _digits_only(text: String) -> String:
	var filtered := ""
	for index in text.length():
		var code := text.unicode_at(index)
		if code >= 48 and code <= 57:
			filtered += str(code - 48)
	return filtered.substr(0, 5)


func _signature(quote: Dictionary) -> Array:
	return quote.get("signature",[quote.get("total"), quote.get("quantity"), quote.get("max"), quote.get("stock_before")])


func check_requote() -> void:
	if _selected != &"" and _last_quote != _signature(_preview()):
		_requote = true


func _do_trade() -> void:
	if _state == null or _state.docked_station_id != _station_id or _state.current_well_id != _state.station_well(_station_id):
		_set_feedback("站点连接已断开", DANGER)
		return
	if _tender_only:
		var tender := _preview()
		if not tender.ok:
			refresh()
			%BackToMarket.grab_focus()
			return
	check_requote()
	if _requote:
		_requote = false
		refresh()
		_set_feedback("行情已更新，请核对新报价并再次确认", AMBER)
		return
	if _state == null or _selected == &"":
		return
	var def := _state.commodities.get(_selected) as CommodityDef
	if def == null:
		return
	if _buy_mode:
		_execute_buy(_quantity, def)
	else:
		_execute_sell(_quantity, def)


## 多人房间：房主交易单与市场交易网络命令共用 RpgNetGateway（target_version=市场版本；回执到达后刷新并提示）。
func _ensure_net_signals() -> void:
	if _net_connected:
		return
	var room: Variant = NetGateway.active_room()
	if room == null:
		return
	_net_connected = true
	if room.has_signal("receipt_received") and not room.receipt_received.is_connected(_on_net_receipt):
		room.receipt_received.connect(_on_net_receipt)

func _on_net_receipt(receipt: Dictionary) -> void:
	if not is_inside_tree() or _state == null:
		return
	var room: Variant = NetGateway.active_room()
	if room == null or bool(room.is_client()):
		return
	if StringName(receipt.get("operator", &"")) != &"player" or bool(receipt.get("pending", false)):
		return
	if StringName(receipt.get("kind", &"")) != &"market_trade":
		return
	var detail: Dictionary = receipt.get("result", {}) if receipt.get("result", {}) is Dictionary else {}
	var def: CommodityDef = _state.commodities.get(StringName(String(detail.get("commodity", String(_selected))))) as CommodityDef
	var cname := def.display_name if def != null else String(detail.get("commodity", String(_selected)))
	if not bool(receipt.get("ok", false)):
		_set_feedback("交易被拒（%s）：%s" % [String(receipt.get("code", "rejected")), String(receipt.get("reason", ""))], DANGER)
		refresh()
		return
	var qty := int(detail.get("quantity", 0))
	var msg := ""
	if String(detail.get("side", "")) == "buy":
		msg = "购入 %d 组「%s」，花费 %d 信用点" % [qty, cname, int(detail.get("spent", 0))]
	else:
		msg = "售出 %d 组「%s」，入账 %d 信用点" % [qty, cname, int(detail.get("gain", 0))]
	_quantity = 1
	refresh()
	_set_feedback(msg, MINT)
	trade_completed.emit(msg)

func _execute_buy(qty: int, def: CommodityDef) -> void:
	_ensure_net_signals()
	var res: Dictionary
	if NetGateway.is_networked():
		res = NetGateway.market_buy(_state, null, &"player", _station_id, _selected, qty)
		if bool(res.get("queued", false)):
			_set_feedback("买入已提交至权威端（序号 %d，目标版本 %d），等待权威回执…" % [int(res.get("seq", 0)), int(res.get("target_version", -1))], AMBER)
			return
	else:
		res = _state.buy_commodity(_station_id, _selected, qty)
	if not bool(res.get("ok", false)):
		_set_feedback(String(res.get("reason", "购买失败")), DANGER)
		return
	var msg := "购入 %d 组「%s」，花费 %d 信用点" % [qty, def.display_name, int(res.get("spent", 0))]
	_set_feedback(msg, MINT)
	_quantity = 1
	refresh()
	trade_completed.emit(msg)


func _execute_sell(qty: int, def: CommodityDef) -> void:
	var intent := UniverseState.SaleIntent.TENDER if _tender_only else UniverseState.SaleIntent.MARKET
	_ensure_net_signals()
	var res: Dictionary
	if NetGateway.is_networked():
		if _tender_only:
			_set_feedback("公共采购交付须在单机会话内完成（多人房间暂未开放招标签约）", DANGER)
			return
		res = NetGateway.market_sell(_state, null, &"player", _station_id, _selected, qty)
		if bool(res.get("queued", false)):
			_set_feedback("卖出已提交至权威端（序号 %d，目标版本 %d），等待权威回执…" % [int(res.get("seq", 0)), int(res.get("target_version", -1))], AMBER)
			return
	else:
		res = _state.sell_commodity(_station_id, _selected, qty,_last_quote,intent)
	if not bool(res.get("ok", false)):
		_set_feedback(String(res.get("reason", "出售失败")), DANGER)
		return
	var receipt: Dictionary = res.receipt
	(%LastSale as RegionalReceiptPanel).bind(receipt,_collector(receipt))
	%LastSaleHeading.visible = true
	%LastSale.visible = true
	var msg := "%s %d 组「%s」，入账 %d 信用点" % [
		"公共采购交付" if not String(res.get("contract","")).is_empty() else "售出",qty,def.display_name,int(res.get("gain",0))]
	# An accepted tender remains a read-only tender ticket, not a live spot-sale button.
	if not _tender_only: _quantity = 1
	refresh()
	_set_feedback(msg, MINT)
	if _tender_only: %BackToMarket.grab_focus()
	trade_completed.emit(msg)


func _show_empty(hint := "在左侧选择商品") -> void:
	if _empty_label == null:
		return
	_empty_label.text = hint
	_empty_label.visible = true
	_last_quote.clear()
	_body_scroll.visible = false
	_confirm_btn.visible = false
	_confirm_btn.disabled = true
	_feedback_label.text = ""


func _set_feedback(text: String, color: Color) -> void:
	if _feedback_label == null:
		return
	_feedback_label.text = text
	_feedback_label.add_theme_color_override("font_color", color)


func _clear_feedback() -> void:
	if _feedback_label != null:
		_feedback_label.text = ""


func _fill_breakdown(quote: Dictionary) -> void:
	for child in _breakdown_box.get_children():
		_breakdown_box.remove_child(child)
		child.queue_free()
	var unit_index := 1
	var rows: Array = quote.get("rows", [])
	for row in rows:
		var qty := int(row.get("quantity", 0))
		if qty <= 0:
			continue
		var line := preload("res://scene/ui/component/tablet/app/trade/breakdown.tscn").instantiate()
		_breakdown_box.add_child(line)
		line.get_node("Range").text = "第 %d 件" % unit_index if qty == 1 else "第 %d–%d 件" % [unit_index, unit_index + qty - 1]
		line.get_node("Unit").text = "单价 %d" % int(row.get("unit_price", 0))
		line.get_node("Subtotal").text = "小计 %d" % int(row.get("subtotal", 0))
		unit_index += qty


func _build_formula_text(quote: Dictionary, market: StationMarketState) -> String:
	var target := int(quote.get("target_stock", 1))
	var stock_before := int(quote.get("stock_before", 0))
	var base_price := int(quote.get("base_price", 0))
	var bias := float(quote.get("bias", 1.0))
	var multiplier := float(quote.get("multiplier", 1.0))
	var current_buy := market.buy_price(_selected)
	var current_sell := market.sell_price(_selected)
	var lines := PackedStringArray()
	lines.append("价格系数 = clamp((目标库存 + 4) / (库存 + 4) * 企业偏差, 0.45, 1.90)")
	lines.append("当前 = clamp((%d + 4) / (%d + 4) * %.2f, 0.45, 1.90) = %.3f" % [
		target,
		stock_before,
		bias,
		multiplier,
	])
	lines.append("买入价 = round(基准价 %d * %.3f) = %d" % [base_price, multiplier, current_buy])
	lines.append("卖出价 = floor(买入价 * 0.92) = %d" % current_sell)
	if _buy_mode:
		lines.append("每买入 1 件库存减 1，下一件按新库存重新定价，所以件数越多单价越高；上表明细就是逐件计算的结果。")
	else:
		lines.append("每卖出 1 件库存加 1，下一件按新库存重新定价，所以件数越多卖价越低；上表明细就是逐件计算的结果。")
	lines.append("目标库存是站方为定价设定的理想库存，只影响价格，不限制买卖，也不随交易变化。")
	return "\n".join(lines)


func _on_formula_toggled() -> void:
	_formula_open = not _formula_open
	_formula_label.visible = _formula_open
	_formula_toggle.text = "收起价格说明" if _formula_open else "价格如何计算？"


func _collector(receipt: Dictionary) -> String:
	var id := StringName(receipt.get("holder",""))
	if id.is_empty():
		return ""
	var government: WellFactionDef = _state.factions.get(id)
	return government.display_name if government else _state.equity.title(id)
