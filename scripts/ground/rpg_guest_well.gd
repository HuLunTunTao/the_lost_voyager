extends Node2D

## 来宾只读重力井呈现与输入（由正常「加入房间」按钮进入；仅客户端模式使用）：
## - 来宾不创建/不持有本地 UniverseState（RpgSession.state == null），不实例化 RpgBattleService/BattlefieldHost，
##   不运行 Ship 的物理/武器/命中结算：舰船节点只作美术呈现（process/physics 全部关闭），位置/朝向/HP/盾/存活来自权威按井快照；
## - 权威快照位置插值：每个舰船保存最近快照样本（tick/recv_ms/x/y/vx/vy/rotation），按渲染时钟
##   = 最新样本 tick + 接收后经过的 60Hz tick 数 − interpolation_delay_ms 在相邻样本间插值；
##   样本缓冲耗尽（快照迟到/抖动）时按末速度短时外推（max_extrapolation_ms）后保持，不跳变、不本地模拟；
## - 复用游戏现有美术与输入：SpaceBackground 星空着色、Ship/ SpaceStation/ JumpGate 场景、RpgTopBar 顶栏、
##   FlightCameraZoom 镜头缩放、PlayerInputService.write_command 采集玩家鼠标/手柄/触控 ShipCommand；
##   本机玩家舰输入只经 RpgNetRuntime.send_ship_command 上送权威端，本地不做预测/命中结算；
## - 相机跟随本机舰（平滑插值；停靠后镜头对准停靠站）；HUD 显示连接状态、操作者/井/tick、HP/盾、停靠/泊位、快照延迟、距上次快照时间；
## - 实际靠泊/离泊：房主配置 docked_station 不生效；来宾飞近空间站减速后点「靠泊」（request_dock → 同一网关 dock 命令），
##   由房主校验真实位置/速度/站点/空闲泊位并分配泊位；「离泊」（request_undock → undock）释放泊位并在站外重生舰船；
##   停靠中禁用本地输入、本机舰行入泊移除，离泊后重新接回本机舰呈现节点；
## - 断线后显示连接中断并自动（或手动）重连：reconnect 保留 last_event_seq，服务端先快照后补缺失事件；
## - 防务客户端指令（下达/撤回军令、驻防设置）经同一 RpgNetGateway（目标版本取只读快照/回执视图），不另开旁路。
const ShipInput := preload("res://scripts/net/rpg_ship_input.gd")
const Gateway := preload("res://scripts/net/rpg_net_gateway.gd")
const DefensePanelScript := preload("res://scripts/net/rpg_guest_defense_panel.gd")
const TradePolicyPanelScript := preload("res://scripts/net/rpg_guest_trade_policy_panel.gd")
const FlightCameraZoom := preload("res://scripts/camera/flight_camera_zoom.gd")
const TopBarScript := preload("res://scripts/ui/hud/rpg_top_bar.gd")
const TopBarScene: PackedScene = preload("res://scene/ui/hud/rpg_top_bar.tscn")
const ShipFallbackScene: PackedScene = preload("res://scene/entity/ship/ship.tscn")
const StationScene: PackedScene = preload("res://scene/entity/building/space_station.tscn")
const GateScene: PackedScene = preload("res://scene/entity/world/jump_gate.tscn")
const UI_FONT: Font = preload("res://resource/font/fusion-pixel-12px-monospaced-zh_hans.ttf")
const FALLBACK_SCENE_PATH := "res://scene/entity/ship/ship.tscn"

@export var interpolation_delay_ms: float = 140.0
@export var max_extrapolation_ms: float = 140.0
@export var input_send_interval_ms: int = 33
@export var auto_reconnect_delay_ms: int = 800
## 测试/无头可关闭 PlayerInputService 轮询，改用 send_command_now(cmd) 驱动同一条上送路径。
@export var poll_local_input: bool = true

@onready var _ships_root: Node2D = $Ships
@onready var _world_objects: Node2D = $WorldObjects
@onready var _camera: Camera2D = $Camera2D
@onready var _bg: SpaceBackground = $BackgroundLayer/SpaceBackground
@onready var _overlay: CanvasLayer = $OverlayLayer

var _room: Node = null
var _view: Variant = null
var _operator: StringName = &""
var _own_id: StringName = &""
var _own_node: Ship = null
## ship_id(StringName) -> {node: Ship, samples: Array[Dictionary], misses: int, row: Dictionary}
var _ship_entries: Dictionary = {}
## ship_id(StringName) -> 最新快照行
var _ships_state: Dictionary = {}
## station_id(StringName) -> 快照站点行（id/name/x/y/primary），用于最近站选择与停靠时镜头目标
var _stations_state: Dictionary = {}
## 权威快照中的实际停靠站与泊位（只由来宾飞行后经房主校验的 dock/undock 更新）
var _docked_station: StringName = &""
var _berth: int = -1
var _camera_zoom: FlightCameraZoom = FlightCameraZoom.new()
var _well_id: StringName = &""
var _well_name: String = ""
var _props_well: StringName = &""
var _bg_color: Color = Color(0.012, 0.024, 0.062, 1.0)
var _last_snapshot_ms: int = -1
var _last_snapshot_tick: int = -1
var _snapshot_count: int = 0
var _ever_ready: bool = false
var _status: StringName = &"connecting"
var _auto_reconnect: bool = true
var _last_reconnect_attempt_ms: int = -100000
var _last_disconnect_ms: int = -100000
var _reconnect_attempts: int = 0
var _reconnect_ok_count: int = 0
var _disconnect_count: int = 0
var _last_error: String = ""
var _notice_text: String = ""
var _event_text: String = ""
var _event_until_ms: int = 0

# 输入
var _input_command: ShipCommand = ShipCommand.new()
var _last_sent_input: Dictionary = {}
var _last_input_send_ms: int = -100000
var _inputs_sent: int = 0
var _last_sent_seq: int = 0
var _input_ack_count: int = 0
var _input_acks_ok: int = 0
var _last_ack: Dictionary = {}
var _poll_command_preview: Dictionary = {}

# 相机
var _camera_initialized: bool = false

# 平滑度/延迟统计
var _frames: int = 0
var _buffered_frames: int = 0
var _extrapolated_frames: int = 0
var _hold_frames: int = 0
var _own_steps: Array[float] = []
var _own_has_prev: bool = false
var _own_prev_pos: Vector2 = Vector2.ZERO
var _own_prev_rot: float = 0.0
var _own_rot_steps: Array[float] = []

# HUD
var _top_bar: Variant = null
var _status_label: Label = null
var _notice_label: Label = null
var _banner_label: Label = null
var _defense_panel: Variant = null
var _trade_policy_panel: Variant = null
var _dock_button: Button = null
var _undock_button: Button = null
var _hud_accum: float = 0.0

func _ready() -> void:
	PlayerInputService.set_base_mode(PlayerInputService.InputMode.SPACE_FLIGHT)
	_room = RpgSession.net_runtime_or_null()
	if _room != null and _room.is_client():
		_view = _room.client_view()
		_operator = StringName(_room.client_operator)
		if _view != null and _view.welcome is Dictionary and _view.welcome.has("ship"):
			_own_id = StringName(String(_view.welcome.ship))
		_room.snapshot_received.connect(_on_snapshot)
		_room.events_received.connect(_on_events)
		_room.receipt_received.connect(_on_receipt)
		_room.ship_ack_received.connect(_on_ship_ack)
		_room.room_changed.connect(_on_room_changed)
	else:
		_room = null
		_status = &"left"
	_camera_zoom.bind(_camera, 1.0)
	_camera.make_current()
	_build_hud()
	_refresh_hud()

func _exit_tree() -> void:
	if _room != null and is_instance_valid(_room) and _room.is_client():
		_room.leave_room("guest_scene_exit")

# ---------------------------------------------------------------------------
# HUD（复用 RpgTopBar 顶栏 + 轻量状态/按钮/军令面板）

func _build_hud() -> void:
	_top_bar = TopBarScene.instantiate()
	if _top_bar != null:
		_top_bar.name = "GuestTopBar"
		_overlay.add_child(_top_bar)
		var stat_titles: Array[String] = ["连接", "快照", "延迟", "操作者"]
		_top_bar.configure_slots("舰船", stat_titles, "状态")
		_top_bar.set_nav_visible(false)
	var panel := PanelContainer.new()
	panel.name = "GuestStatusPanel"
	panel.anchor_left = 0.0
	panel.anchor_right = 0.0
	panel.anchor_top = 1.0
	panel.anchor_bottom = 1.0
	panel.offset_left = 16.0
	panel.offset_right = 620.0
	panel.offset_top = -196.0
	panel.offset_bottom = -16.0
	panel.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_overlay.add_child(panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	panel.add_child(box)
	_status_label = Label.new()
	_status_label.name = "GuestStatusLabel"
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status_label.add_theme_font_size_override("font_size", 15)
	box.add_child(_status_label)
	_notice_label = Label.new()
	_notice_label.name = "GuestNoticeLabel"
	_notice_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_notice_label.add_theme_color_override("font_color", Color(1.0, 0.86, 0.55))
	box.add_child(_notice_label)
	var buttons := HBoxContainer.new()
	buttons.add_theme_constant_override("separation", 8)
	box.add_child(buttons)
	buttons.add_child(_make_button("DisconnectButton", "模拟断线", _on_disconnect_pressed))
	buttons.add_child(_make_button("ReconnectButton", "重连", _on_reconnect_pressed))
	_dock_button = _make_button("DockButton", "靠泊", _on_dock_pressed)
	buttons.add_child(_dock_button)
	_undock_button = _make_button("UndockButton", "离泊", _on_undock_pressed)
	buttons.add_child(_undock_button)
	buttons.add_child(_make_button("DefenseButton", "军令", _on_defense_pressed))
	buttons.add_child(_make_button("TradePolicyButton", "贸易/政策", _on_trade_policy_pressed))
	buttons.add_child(_make_button("LeaveButton", "离开房间", _on_leave_pressed))
	_banner_label = Label.new()
	_banner_label.name = "GuestBanner"
	_banner_label.anchor_left = 0.0
	_banner_label.anchor_right = 1.0
	_banner_label.anchor_top = 0.42
	_banner_label.anchor_bottom = 0.42
	_banner_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_banner_label.add_theme_font_override("font", UI_FONT)
	_banner_label.add_theme_font_size_override("font_size", 26)
	_banner_label.add_theme_color_override("font_color", Color(1.0, 0.86, 0.55))
	_banner_label.visible = false
	_overlay.add_child(_banner_label)
	_defense_panel = DefensePanelScript.new()
	_defense_panel.name = "GuestDefensePanel"
	_defense_panel.visible = false
	_defense_panel.anchor_left = 1.0
	_defense_panel.anchor_right = 1.0
	_defense_panel.anchor_top = 0.0
	_defense_panel.anchor_bottom = 0.0
	_defense_panel.offset_left = -478.0
	_defense_panel.offset_right = -16.0
	_defense_panel.offset_top = 92.0
	_defense_panel.offset_bottom = 470.0
	_overlay.add_child(_defense_panel)
	_defense_panel.bind(_room, _operator)
	_trade_policy_panel = TradePolicyPanelScript.new()
	_trade_policy_panel.name = "GuestTradePolicyPanel"
	_trade_policy_panel.visible = false
	_trade_policy_panel.anchor_left = 1.0
	_trade_policy_panel.anchor_right = 1.0
	_trade_policy_panel.anchor_top = 0.0
	_trade_policy_panel.anchor_bottom = 0.0
	_trade_policy_panel.offset_left = -518.0
	_trade_policy_panel.offset_right = -16.0
	_trade_policy_panel.offset_top = 92.0
	_trade_policy_panel.offset_bottom = 500.0
	_overlay.add_child(_trade_policy_panel)
	_trade_policy_panel.bind(_room, _operator)

func _make_button(node_name: String, text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.name = node_name
	b.text = text
	b.pressed.connect(cb)
	return b

func _on_disconnect_pressed() -> void:
	simulate_disconnect()

func _on_reconnect_pressed() -> void:
	manual_reconnect()

func _on_dock_pressed() -> void:
	request_dock()

func _on_undock_pressed() -> void:
	request_undock()

func _on_defense_pressed() -> void:
	if _defense_panel != null:
		_defense_panel.visible = not _defense_panel.visible
		if _defense_panel.visible and _trade_policy_panel != null:
			_trade_policy_panel.visible = false

func _on_trade_policy_pressed() -> void:
	if _trade_policy_panel != null:
		_trade_policy_panel.visible = not _trade_policy_panel.visible
		if _trade_policy_panel.visible and _defense_panel != null:
			_defense_panel.visible = false

func _on_leave_pressed() -> void:
	leave_to_title()

# ---------------------------------------------------------------------------
# 房间信号

func _on_room_changed(mode: StringName) -> void:
	if mode == &"off":
		_status = &"left"
		_event_text = "已离开房间"
		_event_until_ms = Time.get_ticks_msec() + 4000

func _on_snapshot(snap: Dictionary) -> void:
	if String(snap.get("t", "")) != "snapshot":
		return
	_ingest_snapshot(snap)

func _on_events(rows: Array, replay: bool) -> void:
	for ev in rows:
		if not (ev is Dictionary):
			continue
		var kind := StringName(ev.get("kind", &""))
		var payload: Dictionary = ev.get("payload", {}) if ev.get("payload", {}) is Dictionary else {}
		var text := ""
		match kind:
			&"order_issued":
				text = "军令 #%d 已签发（%s）" % [int(payload.get("order_id", 0)), String(payload.get("type", ""))]
			&"order_edited":
				text = "军令 #%d 已编辑（%s v%d）" % [int(payload.get("order_id", 0)), String(payload.get("op", "")), int(payload.get("order_version", 0))]
			&"garrison_updated":
				text = "驻防 %s 已更新（下限 %d）" % [String(payload.get("station", "")), int(payload.get("min_ships", 0))]
			&"operator_offline":
				text = "操作者 %s 断线托管（%s）" % [String(payload.get("operator", "")), String(payload.get("control", ""))]
			&"operator_online":
				text = "操作者 %s 已上线" % String(payload.get("operator", ""))
			&"ship_destroyed":
				text = "舰船 %s 被击毁" % String(payload.get("ship", ""))
			&"operator_docked":
				text = "已靠泊 %s 泊位 #%d" % [String(payload.get("station", "")), int(payload.get("berth", 0))]
			&"operator_undocked":
				text = "已离泊 %s（泊位 #%d 已释放）" % [String(payload.get("station", "")), int(payload.get("berth", 0))]
			_:
				text = String(kind)
		_event_text = ("[回放] " if replay else "") + text
		_event_until_ms = Time.get_ticks_msec() + 4500

func _on_receipt(receipt: Dictionary) -> void:
	if receipt.get("pending", false) or StringName(receipt.get("operator", &"")) != _operator:
		return
	var kind := String(receipt.get("kind", ""))
	var ok := bool(receipt.get("ok", false))
	var detail: Dictionary = receipt.get("result", {}) if receipt.get("result", {}) is Dictionary else {}
	if kind == "dock":
		if ok:
			_notice_text = "靠泊成功：%s 泊位 #%d（本机舰已入泊）" % [String(detail.get("station", "")), int(detail.get("berth", 0))]
		else:
			_notice_text = "靠泊被拒（%s）：%s" % [String(receipt.get("code", "")), String(receipt.get("reason", ""))]
	elif kind == "undock":
		if ok:
			_notice_text = "离泊成功：%s 泊位 #%d 已释放，舰船在站外" % [String(detail.get("station", "")), int(detail.get("previous_berth", 0))]
		else:
			_notice_text = "离泊被拒（%s）：%s" % [String(receipt.get("code", "")), String(receipt.get("reason", ""))]
	else:
		_notice_text = "回执 %s %s（%s）" % [kind, "成功" if ok else "被拒", String(receipt.get("code", ""))]
	_event_until_ms = Time.get_ticks_msec() + 3500

func _on_ship_ack(ack: Dictionary) -> void:
	_input_ack_count += 1
	if bool(ack.get("ok", false)):
		_input_acks_ok += 1
	_last_ack = ack.duplicate(true)
	if not bool(ack.get("ok", true)):
		_notice_text = "ShipCommand 被拒（%s）：%s" % [String(ack.get("code", "")), String(ack.get("reason", ""))]
		_event_until_ms = Time.get_ticks_msec() + 3500

# ---------------------------------------------------------------------------
# 快照 → 只读呈现

func _ingest_snapshot(snap: Dictionary) -> void:
	var now_ms := Time.get_ticks_msec()
	var tick := int(snap.get("tick", 0))
	if _last_snapshot_ms >= 0 and now_ms - _last_snapshot_ms > 320:
		# 断线/长时间停顿后的首份快照：重置平滑度窗口，避免把恢复跳变计为渲染抖动。
		_reset_smoothness_window()
	_last_snapshot_ms = now_ms
	_last_snapshot_tick = tick
	_snapshot_count += 1
	_well_id = StringName(snap.get("well", &""))
	_well_name = String(snap.get("well_name", String(_well_id)))
	_stations_state.clear()
	var stations_rows: Variant = snap.get("stations", null)
	if stations_rows is Array:
		for st in (stations_rows as Array):
			if st is Dictionary and st.has("id"):
				_stations_state[StringName(st.id)] = (st as Dictionary).duplicate(true)
	_docked_station = StringName(String(snap.get("docked_station", "")))
	_berth = int(snap.get("berth", -1))
	if _docked_station.is_empty():
		_berth = -1
	if _own_id.is_empty() and _view != null and _view.welcome is Dictionary and _view.welcome.has("ship"):
		var wid := StringName(String(_view.welcome.ship))
		if not wid.is_empty():
			_own_id = wid
	var theme: Variant = snap.get("theme", null)
	if theme is Dictionary and (theme as Dictionary).get("bg_color", null) is Array:
		var arr: Array = theme.bg_color
		if arr.size() >= 3:
			_bg_color = Color(float(arr[0]), float(arr[1]), float(arr[2]), float(arr[3]) if arr.size() > 3 else 1.0)
			if _bg != null:
				_bg.shader_material().set_shader_parameter("bg_color", _bg_color)
	_build_props(snap)
	var rows: Array = snap.get("ships", []) if snap.get("ships", []) is Array else []
	var seen: Dictionary = {}
	for row in rows:
		if row is Dictionary:
			_ingest_ship_row(row, seen, now_ms, tick)
	for sid in _ship_entries.keys():
		if seen.has(sid):
			continue
		var entry: Dictionary = _ship_entries[sid]
		entry.misses = int(entry.misses) + 1
		if int(entry.misses) >= 2:
			var node: Variant = entry.node
			if node != null and is_instance_valid(node):
				node.visible = false
			if sid == _own_id:
				if _own_node != null and is_instance_valid(_own_node):
					_own_node.visible = false

func _ingest_ship_row(row: Dictionary, seen: Dictionary, recv_ms: int, tick: int) -> void:
	var sid := StringName(row.get("id", &""))
	if sid.is_empty():
		return
	seen[sid] = true
	_ships_state[sid] = row
	var entry: Dictionary = _ship_entries.get(sid, {})
	var was_missing := false
	if entry.is_empty():
		entry = _create_ship_entry(sid, row)
		if entry.is_empty():
			return
		_ship_entries[sid] = entry
	else:
		was_missing = int(entry.get("misses", 0)) > 0
	entry.misses = 0
	entry.row = row
	var node: Ship = entry.node
	if was_missing:
		# 舰船离场（如靠泊）后重新出现（如离泊/重连）：清空旧样本，避免跨停靠间隔插值跳变。
		(entry.samples as Array).clear()
		if sid == _own_id:
			_reset_smoothness_window()
	var alive := bool(row.get("alive", true)) and not bool(row.get("destroyed", false))
	node.visible = alive
	node.is_dead = not alive
	node.hp = int(row.get("hp", node.hp))
	node.shield = float(row.get("shield", node.shield))
	if row.has("weapons_armed"):
		node.weapons_armed = bool(row.weapons_armed)
	var sample := {"tick": tick, "recv_ms": recv_ms, "x": float(row.get("x", 0.0)), "y": float(row.get("y", 0.0)),
		"vx": float(row.get("vx", 0.0)), "vy": float(row.get("vy", 0.0)), "rotation": float(row.get("rotation", 0.0))}
	var samples: Array = entry.samples
	if not samples.is_empty() and int(samples[samples.size() - 1].tick) >= tick:
		samples[samples.size() - 1] = sample
	else:
		samples.append(sample)
	if samples.size() > 16:
		samples.pop_front()
	if _own_id.is_empty():
		var is_own := bool(row.get("viewer_controls", false)) or (StringName(row.get("operator", &"")) == _operator and StringName(row.get("role", &"")) == &"player")
		if is_own:
			_set_own(sid)
	elif sid == _own_id and (_own_node == null or not is_instance_valid(_own_node) or _own_node != node):
		# 停靠中重连（welcome 已给出本机舰 ID，但停靠期间无舰船行）：离泊后首次出现行时接回本机舰节点。
		_own_node = node
		_reset_smoothness_window()
		if _camera != null and node != null and is_instance_valid(node):
			_camera.global_position = node.position
			_camera_initialized = true

func _create_ship_entry(sid: StringName, row: Dictionary) -> Dictionary:
	var scene_path := String(row.get("scene_path", ""))
	if scene_path.is_empty():
		scene_path = FALLBACK_SCENE_PATH
	var packed := load(scene_path) as PackedScene
	if packed == null:
		packed = ShipFallbackScene
	var node := packed.instantiate() as Ship
	if node == null:
		return {}
	node.name = "GuestShip_" + String(sid)
	# 只读呈现：关闭所有本地模拟/处理，不结算移动、武器或命中。
	node.use_player_pilot = false
	node.npc_profile = null
	node.assigned_pilot = null
	node.set_process(false)
	node.set_physics_process(false)
	node.set_process_input(false)
	node.set_process_unhandled_input(false)
	node.set_process_unhandled_key_input(false)
	node.weapons_armed = bool(row.get("weapons_armed", true))
	node.position = Vector2(float(row.get("x", 0.0)), float(row.get("y", 0.0)))
	_ships_root.add_child(node)
	node.set_process(false)
	node.set_physics_process(false)
	if node.rotation_node != null:
		node.rotation_node.rotation = float(row.get("rotation", 0.0))
	node.hp = int(row.get("hp", node.hp))
	node.shield = float(row.get("shield", node.shield))
	var alive := bool(row.get("alive", true)) and not bool(row.get("destroyed", false))
	node.is_dead = not alive
	node.visible = alive
	return {"node": node, "samples": [], "misses": 0, "row": row}

func _set_own(sid: StringName) -> void:
	var entry: Dictionary = _ship_entries.get(sid, {})
	if entry.is_empty():
		return
	_own_id = sid
	_own_node = entry.node as Ship
	_reset_smoothness_window()
	if _camera != null and _own_node != null and is_instance_valid(_own_node):
		_camera.global_position = _own_node.position
		_camera_initialized = true

func _reset_smoothness_window() -> void:
	# 只丢弃上一帧位置基准（避免把重连/首次出现的位置跳变计入帧步），累计平滑度样本保留供整段会话统计。
	_own_has_prev = false

## 静态美术道具（站/星门）：复用现有场景，只作显示（关闭处理）。
func _build_props(snap: Dictionary) -> void:
	if _props_well == _well_id:
		return
	_props_well = _well_id
	for child in _world_objects.get_children():
		child.queue_free()
	var gate: Variant = snap.get("gate", null)
	if gate is Dictionary and not (gate as Dictionary).is_empty():
		var g := GateScene.instantiate() as Node2D
		if g != null:
			g.set_process(false)
			g.set_physics_process(false)
			g.position = Vector2(float(gate.get("x", 0.0)), float(gate.get("y", 0.0)))
			_world_objects.add_child(g)
			g.set_process(false)
			g.set_physics_process(false)
	var stations: Variant = snap.get("stations", null)
	if stations is Array:
		for st in (stations as Array):
			if not (st is Dictionary):
				continue
			var station := StationScene.instantiate() as Node2D
			if station == null:
				continue
			station.name = "GuestStation_" + String(st.get("id", ""))
			station.position = Vector2(float(st.get("x", 0.0)), float(st.get("y", 0.0)))
			station.set_process(false)
			station.set_physics_process(false)
			_world_objects.add_child(station)
			station.set_process(false)
			station.set_physics_process(false)
			var label := Label.new()
			label.text = String(st.get("name", ""))
			label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			label.position = Vector2(-180.0, -320.0)
			label.size = Vector2(360.0, 32.0)
			label.add_theme_font_override("font", UI_FONT)
			label.add_theme_font_size_override("font_size", 22)
			label.add_theme_color_override("font_color", Color(0.38, 0.9, 1.0, 1.0))
			station.add_child(label)

# ---------------------------------------------------------------------------
# 插值

## 返回 {pos: Vector2, rot: float, vel: Vector2, mode: "buffered"|"extrapolated"|"hold"}
func _sample_at(samples: Array, now_ms: int) -> Dictionary:
	var last: Dictionary = samples[samples.size() - 1]
	if samples.size() == 1:
		return {"pos": Vector2(last.x, last.y), "rot": float(last.rotation), "vel": Vector2(last.vx, last.vy), "mode": "hold"}
	var render_tick := float(last.tick) + float(now_ms - int(last.recv_ms)) * 60.0 / 1000.0 - interpolation_delay_ms * 60.0 / 1000.0
	if render_tick <= float(samples[0].tick):
		var first: Dictionary = samples[0]
		return {"pos": Vector2(first.x, first.y), "rot": float(first.rotation), "vel": Vector2(first.vx, first.vy), "mode": "hold"}
	for i in range(samples.size() - 1, 0, -1):
		var b: Dictionary = samples[i]
		var a: Dictionary = samples[i - 1]
		if float(a.tick) <= render_tick and render_tick <= float(b.tick):
			var span := maxf(1.0, float(int(b.tick) - int(a.tick)))
			var alpha := clampf((render_tick - float(a.tick)) / span, 0.0, 1.0)
			return {"pos": Vector2(a.x, a.y).lerp(Vector2(b.x, b.y), alpha),
				"rot": lerp_angle(float(a.rotation), float(b.rotation), alpha),
				"vel": Vector2(a.vx, a.vy).lerp(Vector2(b.vx, b.vy), alpha), "mode": "buffered"}
	# 样本缓冲耗尽：按末样本速度短时外推，超过上限后保持（不跳变）。
	var over_ms := maxf(0.0, (render_tick - float(last.tick)) * 1000.0 / 60.0)
	var capped := minf(over_ms, max_extrapolation_ms)
	var pos := Vector2(last.x, last.y) + Vector2(last.vx, last.vy) * (capped / 1000.0)
	return {"pos": pos, "rot": float(last.rotation), "vel": Vector2(last.vx, last.vy),
		"mode": "extrapolated" if over_ms <= max_extrapolation_ms else "hold"}

func _update_interpolation(now_ms: int) -> void:
	_frames += 1
	for sid in _ship_entries.keys():
		var entry: Dictionary = _ship_entries[sid]
		var samples: Array = entry.samples
		if samples.is_empty():
			continue
		var node: Ship = entry.node
		if node == null or not is_instance_valid(node):
			continue
		var res := _sample_at(samples, now_ms)
		var pos: Vector2 = res.pos
		node.position = pos
		if node.rotation_node != null:
			node.rotation_node.rotation = float(res.rot)
		node.velocity = res.vel
		_apply_ship_visuals(node, res.vel)
		# 断线期间仍在画最后一帧，和快照间隔一样，只统计在线时的插值质量。
		if sid == _own_id and node.visible and _status == &"connected":
			var mode := String(res.mode)
			if mode == "buffered":
				_buffered_frames += 1
			elif mode == "extrapolated":
				_extrapolated_frames += 1
			else:
				_hold_frames += 1
			if _own_has_prev:
				var step := pos.distance_to(_own_prev_pos)
				_own_steps.append(step)
				if _own_steps.size() > 600:
					_own_steps.pop_front()
				var rstep := absf(wrapf(float(res.rot) - _own_prev_rot, -PI, PI))
				_own_rot_steps.append(rstep)
				if _own_rot_steps.size() > 600:
					_own_rot_steps.pop_front()
			_own_prev_pos = pos
			_own_prev_rot = float(res.rot)
			_own_has_prev = true

func _apply_ship_visuals(node: Ship, vel: Vector2) -> void:
	var speed := vel.length()
	var moving := speed > 5.0
	if node.has_method(&"_set_thrust_frame"):
		node.call(&"_set_thrust_frame", 1 if moving else 0)
	if node.has_method(&"get"):
		var exhaust: Variant = node.get("_exhaust")
		if exhaust != null and is_instance_valid(exhaust):
			var strength := clampf(speed / 112.0, 0.0, 1.0)
			exhaust.set("target", (Vector2.DOWN * strength).snappedf(1.0 / 32.0))

# ---------------------------------------------------------------------------
# 相机（复用 FlightCameraZoom）

func _update_camera(delta: float) -> void:
	if _camera == null:
		return
	_camera_zoom.tick(delta)
	var target := Vector2.ZERO
	var has_target := false
	if _own_node != null and is_instance_valid(_own_node) and _own_node.visible:
		target = _own_node.position
		has_target = true
	elif _is_docked() and _stations_state.has(_docked_station):
		# 靠泊后本机舰不在场：镜头对准实际停靠站。
		var st: Dictionary = _stations_state[_docked_station]
		target = Vector2(float(st.get("x", 0.0)), float(st.get("y", 0.0)))
		has_target = true
	if has_target:
		if not _camera_initialized:
			_camera.global_position = target
			_camera_initialized = true
		else:
			_camera.global_position = _camera.global_position.lerp(target, minf(1.0, delta * 8.0))
	if _bg != null:
		_bg.shader_material().set_shader_parameter("offset", _camera.global_position)

# ---------------------------------------------------------------------------
# 连接状态 / 自动重连

func _update_connection(now_ms: int) -> void:
	if _room == null or not is_instance_valid(_room) or not _room.is_client():
		_status = &"left"
		return
	var c: Variant = _room.client
	var view_ready: bool = _room.is_client_ready()
	var cstate: StringName = StringName(c.state) if c != null else &"disconnected"
	var kicked: bool = bool(c.kicked) if c != null else false
	var was := _status
	var first_ready := view_ready and not _ever_ready
	if view_ready:
		_status = &"connected"
		_ever_ready = true
		_reconnect_attempts = 0
		_last_error = ""
	elif kicked:
		_status = &"kicked"
		_last_error = String(c.last_error) if c != null else ""
	elif cstate == &"connecting" or cstate == &"connected":
		_status = &"connecting" if not _ever_ready and _reconnect_attempts == 0 else &"reconnecting"
	else:
		_status = &"disconnected"
		if c != null:
			_last_error = String(c.last_error)
	if was == &"connected" and _status != &"connected":
		_disconnect_count += 1
		_last_disconnect_ms = now_ms
		_reset_smoothness_window()
	if was != &"connected" and _status == &"connected" and _ever_ready and not first_ready:
		_reconnect_ok_count += 1
	if _status == &"disconnected" and _auto_reconnect and not kicked and now_ms - _last_reconnect_attempt_ms >= auto_reconnect_delay_ms and now_ms - _last_disconnect_ms >= 150:
		_last_reconnect_attempt_ms = now_ms
		_reconnect_attempts += 1
		_room.reconnect_room()

func simulate_disconnect() -> void:
	if _room == null or not is_instance_valid(_room) or not _room.is_client():
		return
	_room.hard_disconnect_client()
	_status = &"disconnected"
	_disconnect_count += 1
	_last_disconnect_ms = Time.get_ticks_msec()
	_last_reconnect_attempt_ms = _last_disconnect_ms
	_reset_smoothness_window()
	_event_text = "模拟断线：等待自动/手动重连（服务端将托管撤离并保留舰船）"
	_event_until_ms = Time.get_ticks_msec() + 4000

func manual_reconnect() -> void:
	if _room == null or not is_instance_valid(_room) or not _room.is_client():
		return
	if _room.is_client_ready():
		_room.hard_disconnect_client()
		_disconnect_count += 1
		_last_disconnect_ms = Time.get_ticks_msec()
		_reset_smoothness_window()
	_last_reconnect_attempt_ms = Time.get_ticks_msec()
	_reconnect_attempts += 1
	_room.reconnect_room()

func set_auto_reconnect(on: bool) -> void:
	_auto_reconnect = on

func leave_to_title() -> void:
	if _room != null and is_instance_valid(_room) and _room.is_client():
		_room.leave_room("guest_leave")
	_status = &"left"
	SceneManager.change_scene("start_page")

# ---------------------------------------------------------------------------
# 输入：复用 PlayerInputService.write_command，纯数据 ShipCommand 上送权威端

func _update_input(now_ms: int) -> void:
	if not poll_local_input:
		return
	if _is_docked():
		return
	if _own_id.is_empty() or _own_node == null or not is_instance_valid(_own_node):
		return
	if _room == null or not _room.is_client_ready():
		return
	var cmd: ShipCommand = PlayerInputService.write_command(_own_node, _input_command, true)
	_poll_command_preview = ShipInput.from_command(cmd)
	if now_ms - _last_input_send_ms < input_send_interval_ms:
		return
	if _same_input(_poll_command_preview, _last_sent_input) and now_ms - _last_input_send_ms < 250:
		return
	_send_input(_poll_command_preview, now_ms)

func _send_input(input: Dictionary, now_ms: int) -> Dictionary:
	if _room == null or _own_id.is_empty():
		return {"ok": false, "code": "no_own_ship"}
	var res: Dictionary = _room.send_ship_command(_own_id, input)
	if bool(res.get("ok", false)):
		_last_sent_input = input.duplicate(true)
		_last_input_send_ms = now_ms
		_last_sent_seq = int(res.get("seq", 0))
		_inputs_sent += 1
	else:
		_notice_text = "输入发送失败：" + String(res.get("code", "failed"))
		_event_until_ms = now_ms + 3000
	return res

## 测试/脚本驱动：把一条 ShipCommand 经与真实输入完全相同的上送路径发给权威端（不本地预测/结算）。
func send_command_now(cmd: ShipCommand) -> Dictionary:
	var input: Dictionary = ShipInput.from_command(cmd)
	return _send_input(input, Time.get_ticks_msec())

func _same_input(a: Dictionary, b: Dictionary) -> bool:
	if b.is_empty():
		return false
	var aa: Vector2 = a.get("aim", Vector2.ZERO)
	var bb: Vector2 = b.get("aim", Vector2.ZERO)
	if not aa.is_equal_approx(bb):
		return false
	for key in ["thrusting", "thrust_strength", "brake_strength", "brake_only"]:
		if a.get(key) != b.get(key):
			return false
	for key in ["fire_slots", "fire_held"]:
		var x: Array = a.get(key, [])
		var y: Array = b.get(key, [])
		for i in 4:
			if bool(x[i]) != bool(y[i]):
				return false
	return true

# ---------------------------------------------------------------------------
# 每帧

func _process(delta: float) -> void:
	var now_ms := Time.get_ticks_msec()
	_update_connection(now_ms)
	_update_interpolation(now_ms)
	_update_camera(delta)
	_update_input(now_ms)
	_hud_accum += delta
	if _hud_accum >= 0.08:
		_hud_accum = 0.0
		_refresh_hud()

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed(&"ui_cancel"):
		get_viewport().set_input_as_handled()
		leave_to_title()

func _status_text() -> String:
	match _status:
		&"connected":
			return "已连接"
		&"connecting":
			return "连接中…"
		&"reconnecting":
			return "重连中（第 %d 次）…" % _reconnect_attempts
		&"disconnected":
			return "连接中断（托管撤离中，等待重连）"
		&"kicked":
			return "已被房主断开/接管"
		_:
			return "未加入房间"

func _refresh_hud() -> void:
	if _status_label == null:
		return
	var now_ms := Time.get_ticks_msec()
	var own_row: Dictionary = _ships_state.get(_own_id, {}) if not _own_id.is_empty() else {}
	var hp_text := "—"
	if not own_row.is_empty():
		hp_text = "HP %d/%d · 盾 %.0f" % [int(own_row.get("hp", 0)), int(own_row.get("max_hp", 0)), float(own_row.get("shield", 0.0))]
	var online_ops: Array = []
	if _view != null:
		online_ops = _view.online_operators()
	var op_text := String(_operator)
	var age_ms := -1 if _last_snapshot_ms < 0 else maxi(0, now_ms - _last_snapshot_ms)
	var latency_avg := float(_view.latency_avg_ms()) if _view != null else -1.0
	var latency_now := float(_view.last_snapshot_latency_ms) if _view != null else -1.0
	var control := StringName(own_row.get("control", &""))
	var own_online := bool(own_row.get("online", false))
	var dock_text := "太空中（飞近空间站并减速后可点「靠泊」）"
	if _is_docked():
		dock_text = "已靠泊 %s · 泊位 #%d" % [String(_docked_station), _berth]
	var lines: PackedStringArray = []
	lines.append("状态：%s · 操作者 %s · 井 %s（%s）· tick %d" % [_status_text(), op_text, _well_name if not _well_name.is_empty() else String(_well_id), String(_well_id), _last_snapshot_tick])
	lines.append("本机舰 %s · %s · 控制 %s · 在线 %s · 本井 %d 艘 · 在线操作者 %s" % [String(_own_id) if not _own_id.is_empty() else "（等待快照）", hp_text, String(control) if not control.is_empty() else "—", str(own_online), _ship_entries.size(), ", ".join(_string_array(online_ops))])
	lines.append("停靠：%s" % dock_text)
	lines.append("快照 %d 份 · 延迟 当前 %.0f ms / 平均 %.0f ms · 距上次快照 %d ms · 输入 seq %d / 回执 %d" % [_snapshot_count, maxf(0.0, latency_now), maxf(0.0, latency_avg), age_ms, _last_sent_seq, _input_ack_count])
	if not _last_error.is_empty() and _status != &"connected":
		lines.append("最近错误：" + _last_error)
	_status_label.text = "\n".join(lines)
	if _dock_button != null:
		_dock_button.disabled = _is_docked() or _status != &"connected"
	if _undock_button != null:
		_undock_button.disabled = not _is_docked() or _status != &"connected"
	var event_active := now_ms <= _event_until_ms
	var notice := ""
	if event_active and not _event_text.is_empty():
		notice = _event_text
	elif not _notice_text.is_empty():
		notice = _notice_text
	_notice_label.text = notice
	if _top_bar != null:
		var stat_values: Array[String] = [_status_text(), "tick %d" % _last_snapshot_tick, "%.0f ms" % maxf(0.0, latency_now), op_text]
		_top_bar.set_slots(_well_name if not _well_name.is_empty() else String(_well_id),
			"HP %d/%d · 盾 %.0f" % [int(own_row.get("hp", 0)), int(own_row.get("max_hp", 0)), float(own_row.get("shield", 0.0))],
			stat_values,
			notice if not notice.is_empty() else ("来宾只读呈现 · 不建本地世界 · 不结算命中 · " + ("停靠 %s #%d" % [String(_docked_station), _berth] if _is_docked() else "太空中")))
	if _banner_label != null:
		var show_banner := _status in [&"connecting", &"reconnecting", &"disconnected", &"kicked", &"left"]
		_banner_label.visible = show_banner
		if show_banner:
			var extra := ""
			if _status == &"disconnected" or _status == &"reconnecting":
				extra = "\n本机舰由房主托管撤离并继续受击，保留舰船等待重连"
			elif _status == &"kicked":
				extra = "\n%s" % _last_error
			_banner_label.text = _status_text() + extra

func _string_array(value: Variant) -> Array:
	var out: Array = []
	if value is Array:
		for item in value:
			out.append(String(item))
	return out

# ---------------------------------------------------------------------------
# 测试/诊断接口

func room() -> Node:
	return _room

func defense_panel() -> Variant:
	return _defense_panel

func trade_policy_panel() -> Variant:
	return _trade_policy_panel

func is_docked() -> bool:
	return _is_docked()

func _is_docked() -> bool:
	return not _docked_station.is_empty()

func docked_station() -> StringName:
	return _docked_station

func berth() -> int:
	return _berth

func stations() -> Dictionary:
	return _stations_state.duplicate(true)

## 距本机舰最近的快照空间站（无舰船位置时取第一个站点）；供「靠泊」按钮默认目标。
func nearest_station() -> StringName:
	var pos := Vector2.ZERO
	if _own_node != null and is_instance_valid(_own_node):
		pos = _own_node.position
	elif not _own_id.is_empty() and _ships_state.has(_own_id):
		var r: Dictionary = _ships_state[_own_id]
		pos = Vector2(float(r.get("x", 0.0)), float(r.get("y", 0.0)))
	var best: StringName = &""
	var best_d := INF
	for sid in _stations_state:
		var st: Dictionary = _stations_state[sid]
		var d := pos.distance_squared_to(Vector2(float(st.get("x", 0.0)), float(st.get("y", 0.0))))
		if d < best_d:
			best_d = d
			best = StringName(String(st.get("id", sid)))
	return best

## 靠泊请求（经同一网关 → 房主权威端校验实际舰船位置/速度/站点/空闲泊位；房间配置不能指定停靠）。
func request_dock(station_id: StringName = &"") -> Dictionary:
	var target := station_id
	if target.is_empty():
		target = nearest_station()
	if target.is_empty():
		_notice_text = "靠泊失败：当前井无可用空间站"
		_event_until_ms = Time.get_ticks_msec() + 3500
		return {"ok": false, "code": "no_station", "reason": "当前井无可用空间站"}
	if _room == null or not is_instance_valid(_room) or not _room.is_client():
		return {"ok": false, "code": "not_client", "reason": "未加入房间"}
	var res: Dictionary = Gateway.dock_station(target)
	if bool(res.get("queued", false)):
		_notice_text = "已提交靠泊请求（%s，序号 %d），等待房主校验位置/速度/泊位…" % [String(target), int(res.get("seq", 0))]
	else:
		_notice_text = "靠泊请求未提交（%s）：%s" % [String(res.get("code", "failed")), String(res.get("reason", ""))]
	_event_until_ms = Time.get_ticks_msec() + 3500
	return res

## 离泊请求（经同一网关 → 房主释放泊位并在站外重新生成舰船）。
func request_undock() -> Dictionary:
	if _room == null or not is_instance_valid(_room) or not _room.is_client():
		return {"ok": false, "code": "not_client", "reason": "未加入房间"}
	var res: Dictionary = Gateway.undock_station()
	if bool(res.get("queued", false)):
		_notice_text = "已提交离泊请求（序号 %d），等待房主确认…" % int(res.get("seq", 0))
	else:
		_notice_text = "离泊请求未提交（%s）：%s" % [String(res.get("code", "failed")), String(res.get("reason", ""))]
	_event_until_ms = Time.get_ticks_msec() + 3500
	return res

func status() -> StringName:
	return _status

func status_text() -> String:
	return _status_text()

func own_ship_id() -> StringName:
	return _own_id

func own_node() -> Ship:
	return _own_node

func ship_node(ship_id: StringName) -> Ship:
	var entry: Dictionary = _ship_entries.get(ship_id, {})
	return entry.node as Ship if not entry.is_empty() else null

func ship_nodes() -> Dictionary:
	var out := {}
	for sid in _ship_entries:
		out[sid] = _ship_entries[sid].node
	return out

func snapshot_ship_ids() -> Array:
	var ids: Array = _ships_state.keys()
	ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	return ids

func well_id() -> StringName:
	return _well_id

func is_connected_ready() -> bool:
	return _status == &"connected"

func poll_command_preview() -> Dictionary:
	return _poll_command_preview.duplicate(true)

func last_ack() -> Dictionary:
	return _last_ack.duplicate(true)

func _percentile(sorted_values: Array[float], p: float) -> float:
	if sorted_values.is_empty():
		return 0.0
	var idx := clampi(int(ceil(float(sorted_values.size()) * p)) - 1, 0, sorted_values.size() - 1)
	return sorted_values[idx]

func metrics() -> Dictionary:
	var steps_sorted: Array[float] = _own_steps.duplicate()
	steps_sorted.sort()
	var total := 0.0
	for v in steps_sorted:
		total += v
	var avg := total / float(steps_sorted.size()) if not steps_sorted.is_empty() else 0.0
	var median := _percentile(steps_sorted, 0.5)
	var p95 := _percentile(steps_sorted, 0.95)
	var max_step := steps_sorted[steps_sorted.size() - 1] if not steps_sorted.is_empty() else 0.0
	var jump_threshold := maxf(6.0, median * 4.0)
	var jumps := 0
	var moving := 0
	var moving_total := 0.0
	var moving_max := 0.0
	var moving_steps: Array[float] = []
	for s in _own_steps:
		if s > 0.05:
			moving += 1
			moving_total += s
			moving_max = maxf(moving_max, s)
			moving_steps.append(s)
		if median > 0.05 and s > jump_threshold:
			jumps += 1
	moving_steps.sort()
	var moving_avg := moving_total / float(moving) if moving > 0 else 0.0
	var moving_median := _percentile(moving_steps, 0.5)
	var moving_p95 := _percentile(moving_steps, 0.95)
	var rot_sorted: Array[float] = _own_rot_steps.duplicate()
	rot_sorted.sort()
	var out := {
		"status": String(_status), "ready": _status == &"connected", "well": String(_well_id), "operator": String(_operator),
		"own_ship": String(_own_id), "ship_ids": snapshot_ship_ids(), "ship_node_count": _ship_entries.size(),
		"frames": _frames, "buffered_frames": _buffered_frames, "extrapolated_frames": _extrapolated_frames, "hold_frames": _hold_frames,
		"own_steps": _own_steps.size(), "moving_steps": moving, "step_avg_px": avg, "step_median_px": median, "step_p95_px": p95,
		"step_max_px": max_step, "jump_frames": jumps, "jump_threshold_px": jump_threshold,
		"moving_step_avg_px": moving_avg, "moving_step_median_px": moving_median, "moving_step_p95_px": moving_p95, "moving_step_max_px": moving_max,
		"rot_step_max_rad": rot_sorted[rot_sorted.size() - 1] if not rot_sorted.is_empty() else 0.0,
		"snapshot_count": _snapshot_count, "snapshot_tick": _last_snapshot_tick,
		"last_snapshot_age_ms": (-1 if _last_snapshot_ms < 0 else maxi(0, Time.get_ticks_msec() - _last_snapshot_ms)),
		"inputs_sent": _inputs_sent, "input_acks": _input_ack_count, "input_acks_ok": _input_acks_ok, "last_ack": _last_ack.duplicate(true),
		"disconnect_count": _disconnect_count, "reconnect_attempts": _reconnect_attempts, "reconnect_ok_count": _reconnect_ok_count,
		"last_error": _last_error, "poll_local_input": poll_local_input, "interpolation_delay_ms": interpolation_delay_ms,
		"camera": [_camera.global_position.x, _camera.global_position.y] if _camera != null else [],
		"own_pos": [_own_node.position.x, _own_node.position.y] if _own_node != null and is_instance_valid(_own_node) else [],
		"own_hp": int(_ships_state.get(_own_id, {}).get("hp", 0)) if not _own_id.is_empty() else 0,
		"own_shield": float(_ships_state.get(_own_id, {}).get("shield", 0.0)) if not _own_id.is_empty() else 0.0,
		"own_online": bool(_ships_state.get(_own_id, {}).get("online", false)) if not _own_id.is_empty() else false,
		"own_control": String(_ships_state.get(_own_id, {}).get("control", "")) if not _own_id.is_empty() else "",
		"well_name": _well_name, "props_well": String(_props_well),
		"docked_station": String(_docked_station), "berth": _berth, "docked": _is_docked(),
		"stations": _stations_state.keys(), "own_ship_present": _ships_state.has(_own_id) if not _own_id.is_empty() else false,
		"status_text": _status_text(), "hud_status_text": _status_label.text if _status_label != null else "",
		"hud_notice": _notice_label.text if _notice_label != null else "",
	}
	if _view != null:
		out["snapshot_latency_avg_ms"] = _view.latency_avg_ms()
		out["snapshot_latency_max_ms"] = _view.latency_max_ms()
		out["snapshot_interval_avg_ms"] = _view.interval_avg_ms()
		out["snapshot_interval_max_ms"] = _view.interval_max_ms()
		out["event_kinds"] = _view.event_kinds()
		out["replay_events"] = int(_view.replay_events)
		out["orders_next_id"] = int(_view.orders_next_id)
		out["garrison_versions"] = _view.garrison_versions.duplicate(true)
	return out
