extends "res://scripts/net/rpg_guest_panel.gd"

## 来宾端市场交易与保护贸易政策面板（客户端只读视图 + 同一 RpgNetGateway）：
## - 市场买卖：Gateway.market_buy/market_sell（state/defense=null 客户端路径；目标版本=只读视图市场版本 "station/commodity"）；
## - 保护贸易政策：Gateway.policy_batch_submit/policy_batch_withdraw（目标版本=受影响井政策版本之和）；
## 房主权威会话校验操作者权限/目标版本/货物与余额/按井停靠访问/重复提交并提交真实 StationMarketState / RpgPolicyBook，回执刷新显示。
var _station_edit: LineEdit
var _commodity_edit: LineEdit
var _side_opt: OptionButton
var _qty_spin: SpinBox
var _gov_edit: LineEdit
var _well_edit: LineEdit
var _protect_opt: OptionButton
var _batch_spin: SpinBox
var _market_info: Label
var _policy_info: Label

func _ensure_built() -> void:
	if _built:
		return
	_built = true
	custom_minimum_size = Vector2(470, 0)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	add_child(box)
	var title := Label.new()
	title.text = "市场交易 / 保护贸易（来宾，经同一权威网关）"
	title.add_theme_font_size_override("font_size", 18)
	box.add_child(title)
	# ---- 市场交易 ----
	_station_edit = _line("TradeStationEdit", "qiming_station", 120)
	_commodity_edit = _line("TradeCommodityEdit", "red_iron_ore", 120)
	_side_opt = OptionButton.new()
	_side_opt.name = "TradeSideOption"
	_side_opt.add_item("买入")
	_side_opt.set_item_metadata(0, "buy")
	_side_opt.add_item("卖出")
	_side_opt.set_item_metadata(1, "sell")
	_qty_spin = _spin("TradeQtySpin", 1, 1, 999, 1)
	var row1: Array = [_label("站"), _station_edit, _label("商品"), _commodity_edit, _side_opt, _label("数量"), _qty_spin]
	box.add_child(_row(row1))
	var row2: Array = [_button("TradeBuyButton", "买入", _on_buy_pressed), _button("TradeSellButton", "卖出", _on_sell_pressed)]
	box.add_child(_row(row2))
	_market_info = Label.new()
	_market_info.name = "TradeMarketInfo"
	_market_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_market_info.text = "市场：等待快照…"
	box.add_child(_market_info)
	# ---- 保护贸易政策 ----
	_gov_edit = _line("PolicyGovEdit", "qiming_civil", 120)
	_well_edit = _line("PolicyWellEdit", "qiming_hub", 110)
	_protect_opt = OptionButton.new()
	_protect_opt.name = "PolicyActionOption"
	_protect_opt.add_item("发布保护贸易")
	_protect_opt.set_item_metadata(0, true)
	_protect_opt.add_item("撤回保护贸易")
	_protect_opt.set_item_metadata(1, false)
	_batch_spin = _spin("PolicyBatchSpin", 1, 1, 9999, 1)
	var row3: Array = [_label("政府"), _gov_edit, _label("井"), _well_edit, _protect_opt]
	box.add_child(_row(row3))
	var row4: Array = [_button("PolicySubmitButton", "提交政策批次", _on_policy_pressed), _label("批次号"), _batch_spin, _button("PolicyWithdrawButton", "撤回批次", _on_withdraw_pressed)]
	box.add_child(_row(row4))
	_policy_info = Label.new()
	_policy_info.name = "PolicyInfo"
	_policy_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_policy_info.text = "政策：等待快照…"
	box.add_child(_policy_info)
	_notice_label = Label.new()
	_notice_label.name = "TradePolicyNotice"
	_notice_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_notice_label.text = "未提交指令"
	box.add_child(_notice_label)

func _show_receipt(receipt: Dictionary) -> void:
	var ok := bool(receipt.get("ok", false))
	var kind := StringName(receipt.get("kind", &""))
	var detail: Dictionary = receipt.get("result", {}) if receipt.get("result", {}) is Dictionary else {}
	var extra := ""
	if ok:
		if kind == &"market_trade":
			extra = " %s %d 组 %s · 花费/入账 %d · 钱包 %d" % [String(detail.get("side", "")), int(detail.get("quantity", 0)), String(detail.get("commodity", "")), int(detail.get("spent", detail.get("gain", 0))), int(detail.get("wallet", 0))]
		elif kind == &"policy_batch_submit":
			extra = " batch=#%d 生效星历 %d 状态 %s" % [int(detail.get("batch_id", 0)), int(detail.get("effective_cycle", 0)), String(detail.get("status", ""))]
		elif kind == &"policy_batch_withdraw":
			extra = " batch=#%d 状态 %s" % [int(detail.get("batch_id", 0)), String(detail.get("status", ""))]
	else:
		extra = " %s: %s" % [String(receipt.get("code", "rejected")), String(receipt.get("reason", ""))]
		var st: Variant = receipt.get("state", null)
		if st is Dictionary:
			if (st as Dictionary).has("version"):
				extra += "（当前市场 v%d，库存 %d）" % [int((st as Dictionary).get("version", 0)), int((st as Dictionary).get("stock", 0))]
			if (st as Dictionary).get("policy_versions", null) is Dictionary:
				extra += "（当前政策版本 %s）" % str((st as Dictionary).policy_versions)
	_set_notice("权威回执：%s %s%s" % [String(kind), "成功" if ok else "被拒", extra])

func _refresh_panel() -> void:
	if _market_info == null or not is_instance_valid(_room) or _room.view == null:
		return
	var v: Variant = _room.view
	var station := StringName(_station_edit.text.strip_edges())
	var commodity := StringName(_commodity_edit.text.strip_edges())
	var row: Dictionary = v.market_row(station, commodity)
	var stock_text := "无数据"
	if not row.is_empty():
		stock_text = "库存 %d · 买价 %d · 卖价 %d · 版本 v%d" % [int(row.get("stock", 0)), int(row.get("buy_price", 0)), int(row.get("sell_price", 0)), int(row.get("version", 0))]
	var docked_text := "—"
	if not String(v.docked_station).is_empty():
		docked_text = "%s 泊位 #%d" % [String(v.docked_station), int(v.berth)]
	_market_info.text = "市场：钱包 %d Cr · 货舱 %d/%d · %s · 停靠 %s · %s" % [int(v.wallet), int(v.used_cargo), int(v.cargo_capacity), str(v.cargo), docked_text, stock_text]
	var well := StringName(_well_edit.text.strip_edges())
	var prow: Dictionary = v.policy_row(well)
	var pol_text := "无数据"
	if not prow.is_empty():
		pol_text = "保护贸易 %s · 版本 v%d · 待生效 %d · 持有者 %s" % [str(prow.get("protect_trade", false)), int(prow.get("version", 0)), int(prow.get("pending", 0)), String(prow.get("holder", ""))]
	var pend := ""
	for b in v.pending_batches:
		if b is Dictionary:
			pend += " #%d(%s→星历 %d)" % [int(b.get("id", 0)), String(b.get("government", "")), int(b.get("effective_cycle", 0))]
	_policy_info.text = "政策：星历周期 %d · %s · 待生效批次%s" % [int(v.clock_cycle), pol_text, pend if not pend.is_empty() else " 无"]

## 市场买入（经同一网关；默认目标版本=只读视图市场版本）。
func submit_buy(station: StringName, commodity: StringName, quantity: int, target_version: int = -1, opts: Dictionary = {}) -> Dictionary:
	return _submit(&"market_trade", Gateway.market_buy.bind(null, null, _operator, station, commodity, quantity, target_version, opts))

## 市场卖出（经同一网关；默认目标版本=只读视图市场版本）。
func submit_sell(station: StringName, commodity: StringName, quantity: int, target_version: int = -1, opts: Dictionary = {}) -> Dictionary:
	return _submit(&"market_trade", Gateway.market_sell.bind(null, null, _operator, station, commodity, quantity, target_version, opts))

## 保护贸易政策批次（单改动或由调用方传入 changes；默认目标版本=只读视图受影响井政策版本之和）。
func submit_protect_trade(government: StringName, well: StringName, enabled: bool, target_version: int = -1, opts: Dictionary = {}) -> Dictionary:
	var changes: Array = [{"well": well, "policy_id": &"protect_trade", "value": enabled}]
	return submit_policy_changes(government, changes, target_version, opts)

func submit_policy_changes(government: StringName, changes: Array, target_version: int = -1, opts: Dictionary = {}) -> Dictionary:
	# 快照和提交之间可能跨周期，由执行批次的权威端确定下一周期。
	return _submit(&"policy_batch_submit", Gateway.policy_batch_submit.bind(null, null, _operator, government, changes, {}, target_version, opts))

## 撤回政策批次（经同一网关；默认目标版本=只读视图待生效批次涉及井政策版本之和）。
func submit_withdraw(government: StringName, batch_id: int, target_version: int = -1, opts: Dictionary = {}) -> Dictionary:
	return _submit(&"policy_batch_withdraw", Gateway.policy_batch_withdraw.bind(null, null, _operator, government, batch_id, "来宾撤回", target_version, opts))

func _on_buy_pressed() -> void:
	submit_buy(StringName(_station_edit.text.strip_edges()), StringName(_commodity_edit.text.strip_edges()), int(_qty_spin.value))

func _on_sell_pressed() -> void:
	submit_sell(StringName(_station_edit.text.strip_edges()), StringName(_commodity_edit.text.strip_edges()), int(_qty_spin.value))

func _on_policy_pressed() -> void:
	submit_protect_trade(StringName(_gov_edit.text.strip_edges()), StringName(_well_edit.text.strip_edges()), bool(_protect_opt.get_item_metadata(_protect_opt.selected)))

func _on_withdraw_pressed() -> void:
	submit_withdraw(StringName(_gov_edit.text.strip_edges()), int(_batch_spin.value))
