extends "res://scripts/net/rpg_guest_panel.gd"

## 来宾端防务指令面板（客户端只读视图 + 同一 RpgNetGateway）：
## 来宾没有本地 UniverseState/RpgDefense，所有防务写操作（下达军令 / 撤回军令 / 驻防设置）都经
## RpgNetGateway -> RpgNetRuntime.submit_ui_command 发送（序号单调 + command_id 幂等 + 目标版本取只读快照/回执视图），
## 由房主权威会话按绑定操作者复核权限并提交真实 RpgDefense，结果以权威回执返回显示。
var _org_edit: LineEdit
var _ships_edit: LineEdit
var _well_edit: LineEdit
var _kind_opt: OptionButton
var _duration_spin: SpinBox
var _order_id_spin: SpinBox
var _station_edit: LineEdit
var _min_ships_spin: SpinBox
var _priority_spin: SpinBox
var _version_label: Label

func _ensure_built() -> void:
	if _built:
		return
	_built = true
	custom_minimum_size = Vector2(430, 0)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	add_child(box)
	var title := Label.new()
	title.text = "防务指令（来宾，经同一权威网关）"
	title.add_theme_font_size_override("font_size", 18)
	box.add_child(title)
	_version_label = Label.new()
	_version_label.name = "VersionLabel"
	_version_label.text = "权威版本：等待快照…"
	_version_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(_version_label)
	# ---- 军令 ----
	_org_edit = _line("OrgEdit", "qiming_guard", 120)
	_ships_edit = _line("ShipsEdit", "qiming_guard_b", 130)
	_well_edit = _line("WellEdit", "qiming_hub", 110)
	_kind_opt = _kind_option()
	_duration_spin = _spin("DurationSpin", 300, 30, 3600, 30)
	_order_id_spin = _spin("OrderIdSpin", 1, 1, 9999, 1)
	_station_edit = _line("StationEdit", "qiming_station", 130)
	_min_ships_spin = _spin("MinShipsSpin", 1, 0, 12, 1)
	_priority_spin = _spin("PrioritySpin", 1, 0, 2, 1)
	var row_order1: Array = [_label("组织"), _org_edit, _label("舰船"), _ships_edit]
	box.add_child(_row(row_order1))
	var row_order2: Array = [_label("井"), _well_edit, _kind_opt, _label("时长"), _duration_spin]
	box.add_child(_row(row_order2))
	var row_order3: Array = [_button("SubmitOrderButton", "下达军令", _on_order_pressed), _label("军令号"), _order_id_spin, _button("WithdrawOrderButton", "撤回军令", _on_withdraw_pressed)]
	box.add_child(_row(row_order3))
	# ---- 驻防 ----
	var row_garrison: Array = [_label("站"), _station_edit, _label("下限"), _min_ships_spin, _label("优先"), _priority_spin, _button("GarrisonButton", "驻防设置", _on_garrison_pressed)]
	box.add_child(_row(row_garrison))
	_notice_label = Label.new()
	_notice_label.name = "DefenseNotice"
	_notice_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_notice_label.text = "未提交指令"
	box.add_child(_notice_label)

func _kind_option() -> OptionButton:
	var opt := OptionButton.new()
	opt.name = "KindOption"
	opt.add_item("巡逻")
	opt.set_item_metadata(0, &"patrol")
	opt.add_item("守站")
	opt.set_item_metadata(1, &"guard")
	opt.add_item("护航")
	opt.set_item_metadata(2, &"escort")
	return opt

func _show_receipt(receipt: Dictionary) -> void:
	var ok := bool(receipt.get("ok", false))
	var detail: Dictionary = receipt.get("result", {}) if receipt.get("result", {}) is Dictionary else {}
	var extra := ""
	if ok:
		if detail.has("order_id"):
			extra = " order_id=#%d" % int(detail.order_id)
		if detail.has("order_version"):
			extra += " v%d" % int(detail.order_version)
		if detail.has("op"):
			extra += " op=%s" % String(detail.op)
	else:
		extra = " %s: %s" % [String(receipt.get("code", "rejected")), String(receipt.get("reason", ""))]
		if receipt.get("state") is Dictionary:
			var st: Dictionary = receipt.state
			if st.has("next_order_id"):
				extra += "（当前军令簿 v%d）" % int(st.next_order_id)
			if st.has("order_version"):
				extra += "（当前军令 v%d）" % int(st.order_version)
			if st.has("updated_tick"):
				extra += "（当前驻防 v%d）" % int(st.updated_tick)
	_set_notice("权威回执：%s %s%s" % [String(receipt.get("kind", "")), "成功" if ok else "被拒", extra])

func _refresh_panel() -> void:
	if _version_label == null or not is_instance_valid(_room) or _room.view == null:
		return
	var v: Variant = _room.view
	_version_label.text = "权威版本：军令簿 v%d · 驻防 %s · 操作者 %s" % [int(v.orders_next_id), str(v.garrison_versions), String(_operator)]

## 下达军令：目标版本默认取只读视图里的军令簿版本（orders_next_id）。
func submit_order(org: StringName, ships: Array, well: StringName, kind: StringName = &"patrol", duration: int = 300) -> Dictionary:
	var ship_ids: Array = []
	for s in ships:
		var sid := StringName(String(s))
		if not sid.is_empty():
			ship_ids.append(sid)
	var segs: Array = [{"kind": kind, "well": well, "ships": ship_ids, "duration_ticks": maxi(30, duration)}]
	return _submit(&"military_order", Gateway.issue_order.bind(null, null, _operator, org, segs, {"title": "来宾军令"}, -1, {}))

## 撤回军令：目标版本默认取只读视图中该军令的版本（来自权威回执/快照）。
func submit_withdraw(order_id: int, version: int = -1) -> Dictionary:
	return _submit(&"military_order_edit", Gateway.edit_order.bind(null, null, _operator, &"withdraw", order_id, {}, {}, version))

## 驻防设置：目标版本默认取只读视图里的 requirement.updated_tick（garrison_versions）。
func submit_garrison(station: StringName, min_ships: int, priority: int = 1) -> Dictionary:
	return _submit(&"garrison_update", Gateway.garrison_update.bind(null, null, _operator, station, {"min_ships": min_ships, "priority": priority}))

func _on_order_pressed() -> void:
	var kind: StringName = StringName(String(_kind_opt.get_item_metadata(_kind_opt.selected)))
	var ships: Array = []
	for part in _ships_edit.text.split(",", false):
		ships.append(StringName(part.strip_edges()))
	submit_order(StringName(_org_edit.text.strip_edges()), ships, StringName(_well_edit.text.strip_edges()), kind, int(_duration_spin.value))

func _on_withdraw_pressed() -> void:
	submit_withdraw(int(_order_id_spin.value))

func _on_garrison_pressed() -> void:
	submit_garrison(StringName(_station_edit.text.strip_edges()), int(_min_ships_spin.value), int(_priority_spin.value))
