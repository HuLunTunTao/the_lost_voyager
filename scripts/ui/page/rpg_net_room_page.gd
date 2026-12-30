extends Control

## 正常 RPG 多人房间入口页（本机 / LAN 验收范围；明文令牌仅用于本机或局域网，不得用于公网）。
## - 开房：以真实 RPG 会话为唯一权威世界（房主唯一权威时钟），开房后进入当前井（新局直接离港进井）。
##   默认只绑定回环 127.0.0.1；选择 LAN 才会显式绑定 0.0.0.0（界面与日志都会标明）。
## - 入房：客户端不持有/不推进本地权威世界，只接收房主下发的按井实际快照/事件/回执；可模拟断线与重连。
## - 退出：离开房间恢复单机；返回标题（系统菜单或本页按钮）也会退出房间。
const Protocol := preload("res://scripts/net/rpg_auth_protocol.gd")

var _host_port: LineEdit
var _bind_mode: OptionButton
var _guest_op: LineEdit
var _guest_token: LineEdit
var _host_button: Button
var _host_status: Label
var _join_addr: LineEdit
var _join_port: LineEdit
var _join_op: LineEdit
var _join_token: LineEdit
var _join_button: Button
var _disconnect_button: Button
var _reconnect_button: Button
var _leave_button: Button
var _back_button: Button
var _status_label: RichTextLabel
var _refresh_accum: float = 0.0
var _joined_once: bool = false


func _ready() -> void:
	set_process(true)
	PlayerInputService.set_base_mode(PlayerInputService.InputMode.UI_PAGE)
	_build_ui()
	_refresh_status()


func _build_ui() -> void:
	var bg := ColorRect.new()
	bg.color = Color(0.02, 0.035, 0.07, 1.0)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)
	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	margin.add_theme_constant_override("margin_left", 48)
	margin.add_theme_constant_override("margin_right", 48)
	margin.add_theme_constant_override("margin_top", 32)
	margin.add_theme_constant_override("margin_bottom", 32)
	add_child(margin)
	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	margin.add_child(scroll)
	var root_box := VBoxContainer.new()
	root_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_box.add_theme_constant_override("separation", 10)
	scroll.add_child(root_box)

	var title := Label.new()
	title.text = "RPG 多人房间（本机 / 局域网）"
	title.add_theme_font_size_override("font_size", 30)
	root_box.add_child(title)
	var warn := Label.new()
	warn.text = "明文令牌仅用于本机或局域网验收，请勿用于公网。开房默认只绑定回环 127.0.0.1；LAN 必须在本页显式选择。"
	warn.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	warn.add_theme_color_override("font_color", Color(1.0, 0.78, 0.45))
	root_box.add_child(warn)

	# ---- 开房（房主） ----
	var host_title := Label.new()
	host_title.text = "一、开房（房主推进唯一权威世界）"
	host_title.add_theme_font_size_override("font_size", 22)
	root_box.add_child(host_title)
	var host_row := HBoxContainer.new()
	host_row.add_theme_constant_override("separation", 12)
	root_box.add_child(host_row)
	host_row.add_child(_label("端口"))
	_host_port = LineEdit.new()
	_host_port.name = "HostPort"
	_host_port.text = "43100"
	_host_port.custom_minimum_size = Vector2(110, 0)
	host_row.add_child(_host_port)
	host_row.add_child(_label("绑定范围"))
	_bind_mode = OptionButton.new()
	_bind_mode.name = "BindMode"
	_bind_mode.add_item("仅本机回环 127.0.0.1")
	_bind_mode.add_item("LAN（显式绑定 0.0.0.0）")
	host_row.add_child(_bind_mode)
	host_row.add_child(_label("来宾操作者"))
	_guest_op = LineEdit.new()
	_guest_op.name = "GuestOperator"
	_guest_op.text = "guest"
	_guest_op.custom_minimum_size = Vector2(120, 0)
	host_row.add_child(_guest_op)
	host_row.add_child(_label("来宾令牌"))
	_guest_token = LineEdit.new()
	_guest_token.name = "GuestToken"
	_guest_token.text = _random_token()
	_guest_token.custom_minimum_size = Vector2(140, 0)
	host_row.add_child(_guest_token)
	_host_button = Button.new()
	_host_button.name = "HostRoomButton"
	_host_button.text = "开房并进入世界"
	_host_button.pressed.connect(_on_host_pressed)
	host_row.add_child(_host_button)
	_host_status = Label.new()
	_host_status.name = "HostStatus"
	_host_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	root_box.add_child(_host_status)

	# ---- 入房（客户端） ----
	var join_title := Label.new()
	join_title.text = "二、入房（客户端只接收权威快照，不推进本地世界）"
	join_title.add_theme_font_size_override("font_size", 22)
	root_box.add_child(join_title)
	var join_row := HBoxContainer.new()
	join_row.add_theme_constant_override("separation", 12)
	root_box.add_child(join_row)
	join_row.add_child(_label("房主地址"))
	_join_addr = LineEdit.new()
	_join_addr.name = "JoinAddress"
	_join_addr.text = "127.0.0.1"
	_join_addr.custom_minimum_size = Vector2(150, 0)
	join_row.add_child(_join_addr)
	join_row.add_child(_label("端口"))
	_join_port = LineEdit.new()
	_join_port.name = "JoinPort"
	_join_port.text = "43100"
	_join_port.custom_minimum_size = Vector2(110, 0)
	join_row.add_child(_join_port)
	join_row.add_child(_label("操作者"))
	_join_op = LineEdit.new()
	_join_op.name = "JoinOperator"
	_join_op.text = "guest"
	_join_op.custom_minimum_size = Vector2(120, 0)
	join_row.add_child(_join_op)
	join_row.add_child(_label("令牌"))
	_join_token = LineEdit.new()
	_join_token.name = "JoinToken"
	_join_token.custom_minimum_size = Vector2(140, 0)
	join_row.add_child(_join_token)
	_join_button = Button.new()
	_join_button.name = "JoinRoomButton"
	_join_button.text = "加入房间"
	_join_button.pressed.connect(_on_join_pressed)
	join_row.add_child(_join_button)
	var client_actions := HBoxContainer.new()
	client_actions.add_theme_constant_override("separation", 12)
	root_box.add_child(client_actions)
	_disconnect_button = Button.new()
	_disconnect_button.name = "DisconnectButton"
	_disconnect_button.text = "模拟断线（保留游标）"
	_disconnect_button.pressed.connect(_on_disconnect_pressed)
	client_actions.add_child(_disconnect_button)
	_reconnect_button = Button.new()
	_reconnect_button.name = "ReconnectButton"
	_reconnect_button.text = "重连"
	_reconnect_button.pressed.connect(_on_reconnect_pressed)
	client_actions.add_child(_reconnect_button)
	_leave_button = Button.new()
	_leave_button.name = "LeaveRoomButton"
	_leave_button.text = "离开房间"
	_leave_button.pressed.connect(_on_leave_pressed)
	client_actions.add_child(_leave_button)
	_back_button = Button.new()
	_back_button.name = "BackButton"
	_back_button.text = "返回标题"
	_back_button.pressed.connect(_on_back_pressed)
	client_actions.add_child(_back_button)

	# ---- 状态 ----
	var status_title := Label.new()
	status_title.text = "三、房间状态"
	status_title.add_theme_font_size_override("font_size", 22)
	root_box.add_child(status_title)
	_status_label = RichTextLabel.new()
	_status_label.name = "RoomStatus"
	_status_label.fit_content = true
	_status_label.scroll_active = false
	_status_label.custom_minimum_size = Vector2(0, 220)
	_status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_box.add_child(_status_label)


func _label(text: String) -> Label:
	var l := Label.new()
	l.text = text
	return l


func _random_token() -> String:
	return "rk%06x" % (randi() % 0xffffff)


func _process(delta: float) -> void:
	_refresh_accum += delta
	if _refresh_accum < 0.15:
		return
	_refresh_accum = 0.0
	_refresh_status()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed(&"ui_cancel"):
		get_viewport().set_input_as_handled()
		_on_back_pressed()


func _on_host_pressed() -> void:
	var tree := get_tree()
	var port := int(_host_port.text.strip_edges())
	if port <= 0 or port > 65535:
		_host_status.text = "开房失败：端口必须为 1~65535"
		return
	var bind_addr := "127.0.0.1" if _bind_mode.selected == 0 else "0.0.0.0"
	var guest_op := _guest_op.text.strip_edges().to_lower()
	var guest_token := _guest_token.text.strip_edges()
	var operators := {}
	if Protocol.valid_operator_id(guest_op) and guest_op != "player":
		if guest_token.is_empty():
			guest_token = _random_token()
			_guest_token.text = guest_token
		operators[guest_op] = {"token": guest_token}
	if RpgSession.state == null:
		RpgSession.start_new_session(false)
	var res: Dictionary = RpgSession.host_net_room({"port": port, "bind_address": bind_addr, "operators": operators, "room_name": "rpg_room"})
	if not bool(res.get("ok", false)):
		_host_status.text = "开房失败：" + String(res.get("reason", res.get("code", "")))
		return
	_host_status.text = "房间已开启：端口 %d · 绑定 %s%s" % [port, String(res.get("bind", bind_addr)), "（LAN 已显式暴露）" if bool(res.get("lan", false)) else "（仅本机）"]
	_joined_once = false
	if tree != null and tree.current_scene is GravityWellGround:
		return
	var s: UniverseState = RpgSession.state
	if s != null:
		RpgSession.enter_gravity_well(s.current_well_id, &"undock")


func _on_join_pressed() -> void:
	var addr := _join_addr.text.strip_edges()
	if addr.is_empty():
		addr = "127.0.0.1"
	var port := int(_join_port.text.strip_edges())
	var op := _join_op.text.strip_edges().to_lower()
	var token := _join_token.text
	var res: Dictionary = RpgSession.join_net_room(addr, port, op, token)
	if bool(res.get("ok", false)):
		_joined_once = true
		_host_status.text = ""
		# 正常入房入口：进入来宾只读重力井呈现（连接/重连/输入/军令面板都在该场景内；不创建本地 UniverseState）。
		SceneManager.change_scene("rpg_guest_well")
		return
	_host_status.text = "入房失败（%s）：%s" % [String(res.get("code", "connect_failed")), String(res.get("reason", ""))]
	_refresh_status()


func _on_disconnect_pressed() -> void:
	var room: Node = RpgSession.net_runtime_or_null()
	if room != null and room.is_client():
		room.hard_disconnect_client()
	_refresh_status()


func _on_reconnect_pressed() -> void:
	var room: Node = RpgSession.net_runtime_or_null()
	if room != null and room.is_client():
		room.reconnect_room()
	_refresh_status()


func _on_leave_pressed() -> void:
	RpgSession.leave_net_room("ui_leave")
	_refresh_status()


func _on_back_pressed() -> void:
	RpgSession.leave_net_room("ui_back")
	SceneManager.change_scene("start_page")


func _refresh_status() -> void:
	if _status_label == null:
		return
	var room: Node = RpgSession.net_runtime()
	if room == null or not room.is_room_active():
		if _joined_once:
			_status_label.text = "已离开房间，当前为单机状态。\n" + _offline_text()
		else:
			_status_label.text = _offline_text()
		return
	var summary: Dictionary = room.room_summary()
	var lines: PackedStringArray = []
	if String(summary.get("mode", "")) == "host":
		lines.append("模式：房主（唯一权威世界 = 当前真实 UniverseState；本机玩家操作者 player）")
		lines.append("房间：%s · 端口 %d · 绑定 %s%s" % [String(summary.get("room_name", "")), int(summary.get("port", 0)), String(summary.get("bind", "")), "（LAN 已显式暴露）" if bool(summary.get("lan", false)) else "（仅本机回环）"])
		var tokens: Dictionary = room.room_tokens
		for op_id in tokens:
			if StringName(op_id) != room.host_operator:
				lines.append("来宾凭据（仅本机/LAN 验收）：操作者 %s · 令牌 %s" % [String(op_id), String(tokens[op_id])])
		lines.append("权威 tick：会话 %d / UniverseState.absolute_tick %d · 连接数 %d · 在线操作者 %s" % [int(summary.get("tick", 0)), int(summary.get("state_tick", 0)), int(summary.get("connections", 0)), ", ".join(_string_array(summary.get("online_operators", [])))])
		lines.append("军令簿版本：%d · 事件 %d · 本地回执 %d · ShipCommand 回执 %d" % [int(summary.get("orders_next_id", 0)), int(summary.get("events", 0)), int(summary.get("receipts", 0)), int(summary.get("ship_acks", 0))])
		lines.append("按井快照（房主本地视图）：")
		for line in _ship_lines(summary.get("ships", []), ""):
			lines.append(String(line))
	elif String(summary.get("mode", "")) == "client":
		var ready := bool(summary.get("ready", false))
		lines.append("模式：客户端（不持有/不推进本地权威世界；RpgSession.state=%s）" % ("null" if RpgSession.state == null else "非空"))
		lines.append("连接：%s · 操作者 %s · 服务器 %s:%d%s · %s" % ["已就绪" if ready else String(summary.get("client_state", "connecting")), String(summary.get("operator", "")), String(room.client_address), int(summary.get("port", 0)), "（LAN）" if bool(summary.get("lan", false)) else "（本机）", "已连接" if bool(summary.get("connected", false)) else "未连接"])
		lines.append("权威快照：井 %s · tick %d · 订单簿版本 %d · 驻防版本 %s · 事件 %d · 回执 %d · ShipCommand 回执 %d · 重放事件 %d" % [String(summary.get("well", "")), int(summary.get("tick", 0)), int(summary.get("orders_next_id", 0)), str(summary.get("garrison_versions", {})), int(summary.get("events", 0)), int(summary.get("receipts", 0)), int(summary.get("ship_acks", 0)), int(summary.get("replay_events", 0))])
		var you: Dictionary = summary.get("snapshot", {}).get("you", {}) if summary.get("snapshot", {}) is Dictionary else {}
		lines.append("本人：operator=%s · 所驾舰 %s · 控制 %s · 在线 %s" % [String(you.get("operator", "")), String(you.get("ship", "")), String(you.get("control", "")), str(you.get("online", false))])
		lines.append("本井操作者：")
		var ops: Dictionary = summary.get("operators", {})
		var op_ids: Array = ops.keys()
		op_ids.sort()
		for oid in op_ids:
			var row: Dictionary = ops[oid]
			lines.append("  %s · 在线 %s · 控制 %s · 舰 %s" % [String(oid), str(row.get("online", false)), String(row.get("control", "")), String(row.get("ship", ""))])
		lines.append("按井实际快照舰船：")
		for line in _ship_lines(summary.get("ships", {}), String(summary.get("operator", ""))):
			lines.append(String(line))
		var last_receipt: Dictionary = summary.get("last_receipt", {}) if summary.get("last_receipt", {}) is Dictionary else {}
		if not last_receipt.is_empty():
			lines.append("最后业务回执：seq=%d kind=%s ok=%s code=%s" % [int(last_receipt.get("seq", 0)), String(last_receipt.get("kind", "")), str(last_receipt.get("ok", false)), String(last_receipt.get("code", ""))])
		var last_ack: Dictionary = summary.get("last_ship_ack", {}) if summary.get("last_ship_ack", {}) is Dictionary else {}
		if not last_ack.is_empty():
			lines.append("最后 ShipCommand 回执：seq=%d ship=%s ok=%s code=%s" % [int(last_ack.get("seq", 0)), String(last_ack.get("ship", "")), str(last_ack.get("ok", false)), String(last_ack.get("code", ""))])
	var err := String(summary.get("last_error", ""))
	if not err.is_empty():
		lines.append("最近错误：" + err)
	_status_label.text = "\n".join(lines)


func _offline_text() -> String:
	var lines: PackedStringArray = []
	lines.append("当前未加入任何房间（单机模式：军令平板走进程内命令接口，行为不变）。")
	lines.append("开房：房主开始新局（离港进井）并作为唯一权威世界；来宾用上方操作者与令牌加入。")
	lines.append("入房：仅连接房主、接收本井实际快照/事件/回执；不创建也不推进本地权威世界。")
	if RpgSession.state != null:
		lines.append("当前本地会话：井 %s · absolute_tick %d（返回游戏可继续单机）" % [String(RpgSession.state.current_well_id), int(RpgSession.state.absolute_tick())])
	return "\n".join(lines)


func _string_array(value: Variant) -> Array:
	var out: Array = []
	if value is Array:
		for item in value:
			out.append(String(item))
	return out


func _ship_lines(ships: Variant, viewer_operator: String) -> Array:
	var out: Array = []
	var rows: Array = []
	if ships is Dictionary:
		var ids: Array = (ships as Dictionary).keys()
		ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
		for sid in ids:
			var row: Variant = (ships as Dictionary)[sid]
			if row is Dictionary:
				rows.append(row)
	elif ships is Array:
		rows = ships
	if rows.is_empty():
		out.append("  （暂无）")
		return out
	for row in rows:
		if not (row is Dictionary):
			continue
		var r: Dictionary = row
		var coords := ""
		if r.has("x") and r.has("y"):
			coords = " · 位置 (%.0f, %.0f) 速度 (%.0f, %.0f)" % [float(r.x), float(r.y), float(r.get("vx", 0.0)), float(r.get("vy", 0.0))]
		var hp := "HP %d/%d" % [int(r.get("hp", 0)), int(r.get("max_hp", 0))]
		if r.has("shield"):
			hp += " 盾 %.0f" % float(r.shield)
		var who := String(r.get("operator", ""))
		if who.is_empty():
			who = String(r.get("owner", ""))
		var mark := "★" if not viewer_operator.is_empty() and who == viewer_operator else " "
		out.append("  %s %s · %s · %s%s · operator=%s · online=%s · control=%s%s" % [mark, String(r.get("id", "")), String(r.get("name", "")), hp, coords, who, str(r.get("online", false)), String(r.get("control", "")), " · 可操作" if bool(r.get("viewer_controls", false)) else ""])
	return out
