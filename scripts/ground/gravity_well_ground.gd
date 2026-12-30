class_name GravityWellGround
extends Ground

## 通用重力井太空战场：按 RpgSession.state 实例化空间站、跃迁门、玩家舰、跟随僚机与海盗/巡逻舰。

const SPACE_STATION_SCENE: PackedScene = preload("res://scene/entity/building/space_station.tscn")
const JUMP_GATE_SCENE: PackedScene = preload("res://scene/entity/world/jump_gate.tscn")
const ENEMY_SHIP_SCENE: PackedScene = preload("res://scene/entity/ship/ship.tscn")
const GUARD_PROFILE: NpcProfile = preload("res://resource/ship/npc/guard.tres")
const AGGRESSIVE_PROFILE: NpcProfile = preload("res://resource/ship/npc/aggressive.tres")
const RpgTopBar := preload("res://scripts/ui/hud/rpg_top_bar.gd")
const RpgTopBarScene: PackedScene = preload("res://scene/ui/hud/rpg_top_bar.tscn")
const PROMPT_BANNER_SCENE: PackedScene = preload("res://scene/ui/hud/well_prompt_banner.tscn")
const UI_FONT: Font = preload("res://resource/font/fusion-pixel-12px-monospaced-zh_hans.ttf")
const DeveloperTools := preload("res://scripts/debug/rpg_developer_tools.gd")
const ExternalUi := preload("res://scripts/ui/external/external_ui.gd")
const FlightCameraZoom := preload("res://scripts/camera/flight_camera_zoom.gd")
const _BattleService := preload("res://scripts/ground/rpg_battle_service.gd")
const _DefenseBridge := preload("res://scripts/ground/rpg_battle_defense_bridge.gd")
const _Scope := preload("res://scripts/entity/battle_scope.gd")
const PLAYER_ENTITY_ID := &"player"
const PLAYER_OBSERVER_ID := &"space:player"

const STATION_POSITION: Vector2 = Vector2(-360.0, 0.0)
const JUMP_GATE_POSITION: Vector2 = Vector2(1760.0, 0.0)
const DOCK_ASSIST_RADIUS: float = 360.0
const WELL_BOUNDARY_RADIUS: float = 2500.0
const PIRATE_SALVAGE_CREDITS: int = 65

@export_group("世界身份")
## 此真实可玩场景的井身份、初始配置和知识库文案；通用程序化场景留空。
@export var initial_config: WellInitialConfig

@onready var _background: SpaceBackground = $BackgroundLayer/SpaceBackground
@onready var _world_objects: Node2D = $WorldObjects
@onready var _ships_root: Node2D = $Ships
@onready var _camera: Camera2D = $Camera2D
@onready var _overlay_layer: CanvasLayer = $OverlayLayer

var _state: UniverseState
var _well: GravityWellDef
var _player: Ship
var _previous_player_position: Vector2
var _station: SpaceStation
var _jump_gate: JumpGate
var _escort: NpcEscort
var _wingmates: Array[Ship] = []
var _pirates: Array[Ship] = []

var _station_nodes := {}
var _portal_ids := {}
var _terminal_id: StringName
var _departing := false
var _in_gate_zone: bool = false
var _ground_ui := preload("res://scripts/ground/rpg_ground_ui.gd").new()
var _active_modal: Control:
	get:
		return _ground_ui.active
## SceneManager 在 change_scene_to_node 之前注入的会话引用与目标井 ID（仅未入树实例一次）。
var _configured_state: UniverseState
var _configured_well_id: StringName

var _top_bar: RpgTopBar
var _weapon_btn: Button
var _tablet_btn: Button
var _zoom_btn: Button
var _prompt_panel: WellPromptBanner
var _guide_layer: Control
var _rescue_panel: PanelContainer
var _rng := RandomNumberGenerator.new()
var _developer_tools: Node
var _traffic: ConvoyTraffic
var _raid_btn: Button
var _raid_target: StringName
var _enclave_marker: EnclaveRosterMarker
var _enclave_button: Button
var _camera_zoom := FlightCameraZoom.new()
var _camera_zoom_initialized: bool = false
## 多井真实物理战场：前景观察宿主、防务桥梁与读档检查点（由 saved_flight["battle"] 携带）。
var _battle_service
var _battle_host
var _battle_bridge
var _host_fresh: bool = true
var _pending_battle_snapshot: Dictionary = {}
var _observer_id: StringName = &""


## 入树前由 SceneManager 注入本次切换的会话与目标井；不改会话、不连信号、不生成实体。
func configure_world(universe: UniverseState, requested_well_id: StringName) -> void:
	_configured_state = universe
	_configured_well_id = requested_well_id


func _enter_tree() -> void:
	var injected := _configured_state
	var requested := _configured_well_id
	_configured_state = null
	_configured_well_id = &""
	if injected != null:
		_state = injected
		if not is_same(RpgSession.state, _state) or _state.current_well_id != requested:
			push_error("重力井场景与会话不匹配: %s (%s)" % [scene_file_path, _state.current_well_id])
			_well = null
			process_mode = Node.PROCESS_MODE_DISABLED
			return
	else:
		var direct := RpgSession.state == null
		_state = RpgSession.ensure_state()
		if direct and initial_config:
			_state.current_well_id = initial_config.well_id
			_state.docked_station_id = &""
			_state.last_well_entry_mode = &"jump_gate"
	_well = _state.current_well()
	if not _well or (initial_config and initial_config.well_id != _state.current_well_id):
		push_error("重力井场景与会话不匹配: %s (%s)" % [scene_file_path, _state.current_well_id])
		_well = null
		process_mode = Node.PROCESS_MODE_DISABLED
		return
	_prepare_battle_host()
	for node: Node in $WorldObjects.get_children():
		if node is SpaceStation:
			var station := _state.station_in(_well.well_id,node.entity_id)
			if not station:
				$WorldObjects.remove_child(node)
				node.free()
			else:
				_prepare_station(node,station)


## 入树即接入会话唯一的 RpgBattleService：取/建本井前景宿主，把本场景的名册/弹池/激光批次与站体/防务桥接对齐。
## 同一井在 L1 保留期内折返时复用同一宿主与玩家舰；切入别的井时旧宿主自动收回自己的后台 SubViewport。
func _prepare_battle_host() -> void:
	_battle_service = _BattleService.of(_state)
	if _battle_service == null:
		return
	_battle_host = _battle_service.ensure_foreground_host(_well.well_id)
	if _battle_host == null:
		return
	# 世界桥在原生 L2/L3 交接后重建的物理海盗舰也要接回场景的任务击毁归因入口。
	_battle_host.set_meta(&"ground_scene", weakref(self))
	_battle_host.adopt_scene_root(self)
	combat_roster = _battle_host.roster
	projectile_pool = _battle_host.projectile_pool
	laser_vfx_batch = _battle_host.laser_vfx_batch
	_Scope.bind_tree(self, _battle_host)
	# 同一宿主重复进井时 attach 复用既有胶水与防务适配器；不会重复订阅或重复上报事件。
	_battle_bridge = _DefenseBridge.attach(_state, _battle_host, {"player_key": PLAYER_ENTITY_ID})
	# 每个场景实例用独立观察者 ID：新旧场景短暂并存时，旧场景离场不会把新场景的订阅一并移除。
	_observer_id = StringName("space:%s:%d" % [String(_well.well_id), get_instance_id()])


func battle_host() -> BattlefieldHost:
	return _battle_host


func battle_service():
	return _battle_service


func _ready() -> void:
	if not _well: return
	if _battle_host != null:
		# 场景的 Ships 节点只作占位；本井舰船统一由前景宿主的 entities_root 持有（一船一宿主）。
		_ships_root = _battle_host.entities_root
	# 读档/新局检查点先暂存：等玩家舰与常驻巡逻舰按持久键重建后再恢复到宿主。
	# 若世界存档已在 from_snapshot 恢复全部活动井检查点（battle_service），本井由宿主 pending 行按持久键补写，不再二次恢复。
	var saved := _state.saved_flight
	var service_restored: bool = _battle_service != null and _battle_service.has_method(&"was_restored") \
		and bool(_battle_service.was_restored(_well.well_id))
	if not service_restored and not saved.is_empty() and saved.get("well", &"") == _well.well_id and saved.get("battle") is Dictionary:
		_pending_battle_snapshot = (saved["battle"] as Dictionary).duplicate(true)
	_rng.randomize()
	# 调试面板只修改本次进入的副本，避免将临时配色写回区域目录。
	nebula = _well.nebula.duplicate() as NebulaSettings if _well.nebula != null else NebulaSettings.new()
	super._ready()
	PlayerInputService.touch_action.connect(_touch_action)
	if not PlayerInputService.mode_changed.is_connected(_on_input_mode_changed):
		PlayerInputService.mode_changed.connect(_on_input_mode_changed)
	_background.shader_material().set_shader_parameter("bg_color", _well.ambient_tint)
	_spawn_celestials()
	_spawn_station_and_gate()
	_spawn_player_ship()
	_camera_zoom.bind(_camera, _state.camera_zoom)
	_camera_zoom.changed.connect(_on_camera_zoom_changed)
	_state.camera_zoom = _camera_zoom.target()
	_camera_zoom_initialized = true
	if _well.well_id==CivilianOperations.FIELD:
		var beacon := preload("res://scene/world/civilian_field_marker.tscn").instantiate() as CivilianFieldMarker
		beacon.position = Vector2(220,-160)
		beacon.setup(_state)
		_world_objects.add_child(beacon)
	if not _state.docked_station_id.is_empty():
		_resume_saved_terminal.call_deferred(_state.docked_station_id)
	if OS.is_debug_build():
		_developer_tools = DeveloperTools.new()
		_developer_tools.setup(self, _player, _camera, _state)
		_developer_tools.organization_requested.connect(func(subject: String) -> void:
			open_tablet(&"organization",_can_jump_now(),{"subject":subject}))
		add_child(_developer_tools)
	_spawn_wingmates()
	_spawn_ambient_fleets()
	_apply_pending_battle_snapshot()
	if _battle_host != null:
		_battle_host.enter_observer(_observer_id)
		if _battle_bridge != null and _battle_bridge.has_method(&"sync_adapter_observers"):
			_battle_bridge.sync_adapter_observers()
	_traffic = ConvoyTraffic.new()
	_traffic.state = _state
	_traffic.well = _well.well_id
	_traffic.root = _ships_root
	_traffic.host = _battle_host
	_traffic.station = _station
	_traffic.station_nodes = _station_nodes
	_traffic.gate = _well.jump_gate_position
	_traffic.notice.connect(_show_toast)
	add_child(_traffic)
	_traffic.set_process(not _station_nodes.is_empty())
	_state.well_changed.connect(_on_well_changed)
	_state.market_changed.connect(_refresh_overlay_text)
	_build_overlay_ui()
	if _well.well_id==EnclaveWatch.SITE:
		_enclave_marker = _world_objects.get_node_or_null("PublicGreyRoster") as EnclaveRosterMarker
		if _enclave_marker:
			_enclave_marker.bind(_state)
			_enclave_button = _top_bar.add_action(EnclaveWatch.RADIO_TITLE, _open_enclave)
			_enclave_button.name = "EnclaveContact"
			_enclave_button.visible = _can_contact_enclave()
	if PlayerInputService != null and not PlayerInputService.input_device_changed.is_connected(_on_input_device_changed):
		PlayerInputService.input_device_changed.connect(_on_input_device_changed)
	if _camera != null:
		_camera.make_current()
		if is_instance_valid(_player):
			_camera.global_position = _player.global_position
			_previous_player_position = _player.global_position
	_refresh_overlay_text()
	var arrival_hint := "%s 开关武器 · %s 打开平板" % [
		InputPrompt.bracket(&"toggle_weapons"),
		InputPrompt.bracket(&"tablet"),
	]
	if not SceneManager.defer_arrival_toast(_show_toast.bind(arrival_hint)):
		_show_toast(arrival_hint)
	queue_redraw()


func _exit_tree() -> void:
	if _battle_host != null and is_instance_valid(_battle_host):
		# 玩家靠泊/跃迁/切场景：玩家舰与僚机随玩家撤离本井，旧井 L1 只保留 NPC/巡逻/飞行物继续推进，
		# 避免同一艘玩家舰在两个井同时存在；再次进井按 UniverseState 的舰况在入口重建玩家舰。
		if _player != null and is_instance_valid(_player):
			_sync_ship_state_to_universe()
			_battle_host.remove_ship(_player, true)
			_player = null
		for wing in _wingmates:
			if wing != null and is_instance_valid(wing):
				_battle_host.remove_ship(wing, true)
		_wingmates.clear()
		if not _observer_id.is_empty():
			# 玩家离开本井太空：移出观察者；最后一人离场即转 L1（保留 1800 步 + 静音），宿主由服务时钟继续推进。
			_battle_host.leave_observer(_observer_id)
	if _state:
		if _camera_zoom_initialized:
			_state.camera_zoom = _camera_zoom.target()
		if _state.well_changed.is_connected(_on_well_changed): _state.well_changed.disconnect(_on_well_changed)
		if _state.market_changed.is_connected(_refresh_overlay_text): _state.market_changed.disconnect(_refresh_overlay_text)
	if PlayerInputService != null and PlayerInputService.input_device_changed.is_connected(_on_input_device_changed):
		PlayerInputService.input_device_changed.disconnect(_on_input_device_changed)
	if PlayerInputService != null and PlayerInputService.mode_changed.is_connected(_on_input_mode_changed):
		PlayerInputService.mode_changed.disconnect(_on_input_mode_changed)


func _process(delta: float) -> void:
	super._process(delta)
	if AudioManager.world.scene_root == self and is_instance_valid(_jump_gate):
		AudioManager.world.update_gate(_jump_gate.global_position, _jump_gate.portal_progress(), _can_jump_now(), delta)
	# 相机位置在物理帧之间插值；缩放由 _advance_camera_zoom 按目标平滑推进。
	# 连续非整数缩放可能让 2 倍像素的站/星门内部线条错相，这是连续缩放的已知取舍。
	if is_instance_valid(_player) and _camera != null and (not is_instance_valid(_developer_tools) or not _developer_tools.free_camera):
		var target := _previous_player_position.lerp(_player.global_position, Engine.get_physics_interpolation_fraction())
		_camera.global_position = _camera.global_position.lerp(target, minf(1.0, delta * 8.0))
	if _camera != null and (not is_instance_valid(_developer_tools) or not _developer_tools.free_camera):
		_camera_zoom.tick(delta)
	if _background != null and _camera != null:
		_background.shader_material().set_shader_parameter("offset", _camera.global_position)
	if is_instance_valid(_player):
		_raid_target = _traffic.nearest(_player)
		_raid_btn.visible = _raid_target != &"" and not PlayerInputService.has_open_modal()
		if _raid_btn.visible:
			_raid_btn.text = "劫掠 %s %s" % [_state.economy.fleet.ships[_raid_target].title, InputPrompt.bracket(&"raid")]
		if _active_modal is TabletShell and _terminal_id != &"" and not _station_available(_terminal_id):
			close_active_modal()
			_show_toast("已离开接驳范围")
	if is_instance_valid(_enclave_button): _enclave_button.visible = _can_contact_enclave()
	_update_prompt_banner()
	if _guide_layer != null:
		_guide_layer.queue_redraw()


func _physics_process(delta: float) -> void:
	super._physics_process(delta)
	if _battle_host != null and _state != null and _battle_service != null:
		# 正常游戏跟随会话唯一权威时钟（UniverseState.absolute_tick）。只有测试/外部明确停用 RpgSession 时钟
		# 冻结经济时，才用物理 delta 的固定步兜底推进战场，否则航线/镜头等纯场景测试会冻住。
		if _state.has_method(&"absolute_tick") and RpgSession.state == _state and RpgSession.is_processing():
			_battle_service.advance_clock(_state, int(_state.absolute_tick()))
		else:
			# 当前 RpgSession 时钟停用（隔离场景测试/暂停）：原生层可能停在旧状态，不经过世界桥覆盖井层/姿态，
			# 仅把前景观察宿主按固定物理步兜底推进。
			if _battle_host.layer == BattlefieldHost.Layer.L3:
				_battle_host.set_bridge_layer(BattlefieldHost.Layer.L0)
			var next_tick: int = maxi(int(_battle_service.now_tick), _battle_host.world_tick) + 1
			_battle_service.advance_hosts_to(next_tick)
	_contain_in_well(_player)
	# 父节点先于子船执行，记录本次移动前的位置，供相机在两个物理帧之间插值。
	if is_instance_valid(_player):
		_previous_player_position = _player.global_position
	for wing in _wingmates:
		_contain_in_well(wing)
	for pirate in _pirates:
		_contain_in_well(pirate)


func _draw() -> void:
	for station: SpaceStation in _station_nodes.values():
		draw_arc(station.position, DOCK_ASSIST_RADIUS, 0.0, TAU, 96, Color(0.28, 0.85, 1.0, 0.28), 3.0, true)
	draw_arc(Vector2.ZERO, WELL_BOUNDARY_RADIUS, 0.0, TAU, 128, Color(0.35, 0.55, 0.9, 0.16), 2.0, true)


func _input(event: InputEvent) -> void:
	_ground_ui.handle_input(event, PlayerInputService.InputMode.SPACE_FLIGHT, close_active_modal, _open_shortcut)


func _open_shortcut(page: StringName) -> void:
	if page == &"starmap":
		open_starmap(_can_jump_now())
	else:
		open_tablet(page, _can_jump_now())


func _unhandled_input(event: InputEvent) -> void:
	if PlayerInputService.current_mode() != PlayerInputService.InputMode.SPACE_FLIGHT:
		return
	if _camera_zoom.handle_input(event):
		_mark_input_handled()
		return
	if PlayerInputService.is_event_action(event, &"raid") and _raid_btn.visible:
		_mark_input_handled()
		_raid()
		return
	if PlayerInputService.is_event_action(event, &"toggle_weapons"):
		_mark_input_handled()
		toggle_player_weapons()
		return
	if PlayerInputService.is_event_action(event, &"space_interact"):
		if _can_dock_now():
			_mark_input_handled()
			request_dock()
		elif _can_jump_now():
			_mark_input_handled()
			open_starmap(true)


func _touch_action(action: StringName) -> void:
	if action == &"toggle_weapons":
		toggle_player_weapons()
	elif action == &"interact":
		if _can_dock_now():
			request_dock()
		elif _can_jump_now():
			open_starmap(true)


func _raid() -> void:
	if _raid_btn.visible and not PlayerInputService.has_open_modal():
		_traffic.raid(_raid_target, _player)


func _mark_input_handled() -> void:
	var vp := get_viewport()
	if vp != null:
		vp.set_input_as_handled()


func set_camera_zoom(value: float, smooth: bool = true) -> void:
	_camera_zoom.set_target(value, smooth)


func toggle_camera_zoom() -> void:
	_camera_zoom.toggle()


func camera_zoom_target() -> float:
	return _camera_zoom.target()


func _refresh_zoom_label() -> void:
	if _zoom_btn != null:
		var label := _camera_zoom.label()
		if _zoom_btn.text != label:
			_zoom_btn.text = label


func _on_camera_zoom_changed(value: float) -> void:
	if _state != null:
		_state.camera_zoom = value
	_refresh_zoom_label()


func _apply_camera_zoom_axis(axis: float, delta: float) -> void:
	_camera_zoom.apply_axis(axis, delta)


func _advance_camera_zoom(delta: float) -> void:
	_camera_zoom.advance(delta)


func _reset_pinch() -> void:
	_camera_zoom.reset_pinch()


func _on_input_mode_changed(_old_mode: PlayerInputService.InputMode, _new_mode: PlayerInputService.InputMode) -> void:
	_reset_pinch()


func _notification(what: int) -> void:
	if what in [NOTIFICATION_APPLICATION_FOCUS_OUT, NOTIFICATION_APPLICATION_PAUSED, NOTIFICATION_WM_WINDOW_FOCUS_OUT]:
		_reset_pinch()


func toggle_player_weapons() -> bool:
	if not is_instance_valid(_player) or _player.is_dead:
		return false
	var armed := _player.toggle_weapons_armed()
	_state.weapons_armed = armed
	if player_hud is ShipAmmoHud:
		(player_hud as ShipAmmoHud).refresh()
	_refresh_overlay_text()
	_show_toast("武器系统已展开 · 自由开火" if armed else "武器系统已收起 · 安全航行模式",2)
	return armed


func request_dock() -> void:
	var target := _nearest_station()
	var station := _state.station_in(_state.current_well_id, target)
	if not station or not _station_available(target):
		return
	_sync_ship_state_to_universe()
	if not RpgSession.dock_station(target):
		return
	if station.walkable:
		return
	_terminal_id = target
	var trade := _state.market_for(target) != null
	open_tablet(&"trade" if trade else &"home", false, {
		"station_id": target, "allow_trade": trade, "allow_refit": false, "allow_repair": true,
	})


func open_starmap(can_jump: bool) -> void:
	open_tablet(&"starmap", can_jump)


func notification_tablet() -> TabletShell:
	return _active_modal as TabletShell if is_instance_valid(_active_modal) else null


func can_open_notification(target: TabletOpenRequest) -> bool:
	if _state != RpgSession.state or not RpgSession.valid_notification_target(target): return false
	if not is_instance_valid(_player) or _player.is_dead: return false
	if target.app in [&"trade",&"refit"] and not (_active_modal is TabletShell): return false
	return TabletShell.notification_access(_active_modal, target)


func open_notification(target: TabletOpenRequest) -> bool:
	if not can_open_notification(target): return false
	var request := RpgSession.notice_request(target)
	if _active_modal is TabletShell:
		return (_active_modal as TabletShell).open_notification(request)
	open_tablet(request.app,_can_jump_now(),{"request":request})
	return true


func _can_contact_enclave() -> bool:
	return is_instance_valid(_enclave_marker) and is_instance_valid(_player) and not _player.is_dead \
		and _state.current_well_id==EnclaveWatch.SITE and not PlayerInputService.has_open_modal() \
		and _player.global_position.distance_squared_to(_enclave_marker.global_position)<=360.0*360.0

func _open_enclave() -> void:
	if not _can_contact_enclave() or not _state.enclave_watch.contact(_state,&"player").ok: return
	var view := preload("res://scene/ui/component/enclave_exchange.tscn").instantiate() as EnclaveExchange
	view.setup(_state)
	view.closed.connect(close_active_modal)
	view.relief_requested.connect(_open_facility_relief)
	_open_modal(view,&"enclave_contact")

func _open_facility_relief() -> void:
	close_active_modal()
	var target := FacilityRelief.WELL
	var request := TabletOpenRequest.new(&"governance",&"link",String(target))
	request.well_id = target
	request.page = &"facility_relief"
	open_tablet(&"governance",false,{"request":request})

func open_tablet(initial_app: StringName = &"", can_jump: bool = false, extra_options: Dictionary = {}) -> void:
	_sync_ship_state_to_universe()
	var opts := {
		"initial_app": initial_app,
		"can_jump": can_jump,
		"jump_range": _state.active_jump_range(),
		"gate_check": _can_jump_now,
	}
	for k in extra_options:
		opts[k] = extra_options[k]
	var tablet := preload("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	tablet.setup(_state, opts)
	tablet.jump_requested.connect(_on_starmap_jump_requested)
	tablet.repaired.connect(_on_tablet_repaired)
	tablet.data_changed.connect(func(_msg: String) -> void:
		_refresh_overlay_text()
	)
	tablet.closed.connect(close_active_modal)
	_open_modal(tablet, &"tablet")


func close_active_modal() -> void:
	_terminal_id = &""
	_ground_ui.close()
	if _state != null:
		_state.docked_station_id = &""
	if not PlayerInputService.has_open_modal():
		get_tree().paused = false
	_refresh_overlay_text()


func get_wingmates() -> Array[Ship]:
	return _wingmates


func get_pirates() -> Array[Ship]:
	# 以宿主当前实际海盗实体为准（世界桥可能在原生 L2/L3 交接时重建/回收实体），避免返回已释放引用。
	if _battle_host != null and is_instance_valid(_battle_host):
		var live: Array[Ship] = []
		for item in _battle_host.ships():
			if is_instance_valid(item):
				var ship := item as Ship
				if ship != null and not ship.is_dead and StringName(ship.get_meta(&"battle_role", &"")) == &"pirate":
					live.append(ship)
		return live
	return _pirates


func _spawn_celestials() -> void:
	var existing := {}
	for layer: Node in $CelestialLayer.get_children():
		if not layer is Parallax2D: continue
		for body: Node in layer.get_children():
			if body is SpacePlanet or body is SpaceStar:
				var id: StringName = body.get_meta("body_id",body.get("entity_id"))
				var key := KnowledgeRef.key("planet" if body is SpacePlanet else "star",id,_well.well_id)
				existing[key] = body
	for is_planet: bool in [true,false]:
		var defs: Array = _well.planets if is_planet else _well.stars
		var template := ($CelestialLayer/PlanetParallax if is_planet else $CelestialLayer/StarParallax) as Parallax2D
		for definition: Resource in defs:
			var key := KnowledgeRef.key("planet" if is_planet else "star",definition.id,_well.well_id)
			var body := existing.get(key) as Node2D
			var layer: Parallax2D
			if body:
				existing.erase(key)
				layer = body.get_parent() as Parallax2D
				if layer.scroll_offset != definition.offset and layer.get_child_count() > 1:
					var separate := Parallax2D.new()
					separate.scroll_scale = layer.scroll_scale
					separate.set_meta("runtime_layer",true)
					$CelestialLayer.add_child(separate)
					body.reparent(separate,false)
					layer = separate
			else:
				layer = template if template.get_child_count() == 0 else Parallax2D.new()
				if layer != template:
					layer.scroll_scale = template.scroll_scale
					layer.set_meta("runtime_layer",true)
					$CelestialLayer.add_child(layer)
				body = WellBodies.instantiate_body(definition,false)
				layer.add_child(body)
			body.set_meta("body_id",definition.id)
			body.position = definition.position
			layer.scroll_offset = definition.offset
			if is_planet:
				definition.appearance.apply_to(body)
			else:
				definition.apply_to(body)
			body.body_diameter = definition.diameter
	for leftover: Node in existing.values():
		leftover.get_parent().remove_child(leftover)
		leftover.queue_free()
	for layer: Node in $CelestialLayer.get_children():
		if layer.has_meta("runtime_layer") and layer.get_child_count() == 0:
			$CelestialLayer.remove_child(layer)
			layer.queue_free()


func _spawn_station_and_gate() -> void:
	for node: Node in _world_objects.get_children():
		if node is SpaceStation:
			var station_def := _state.station_in(_well.well_id, node.entity_id)
			if _battle_host != null:
				if station_def != null and _Scope.entity_id_of(node).is_empty():
					_Scope.set_entity_id(node, station_def.station_id)
				_Scope.bind_tree(node, _battle_host)
				_battle_host.adopt_scene_station(node as SpaceStation, self)
			_bind_station(node, station_def)
		elif node is JumpGate:
			_jump_gate = node
	for station: WellStationDef in _well.stations:
		if not _station_nodes.has(station.station_id): _spawn_station(station)
	if not _jump_gate:
		_jump_gate = JUMP_GATE_SCENE.instantiate() as JumpGate
		_jump_gate.name = "JumpGate"
	var gate := _well.main_gate()
	_jump_gate.position = _well.jump_gate_position
	if gate:
		_jump_gate.entity_id = gate.id
		_jump_gate.display_name = gate.display_name
	_jump_gate.ship_entered_gate.connect(_on_gate_entered)
	_jump_gate.ship_exited_gate.connect(_on_gate_exited)
	if not _jump_gate.get_parent(): _world_objects.add_child(_jump_gate)


func _prepare_station(entity: SpaceStation, station: WellStationDef) -> void:
	entity.entity_id = station.station_id
	entity.display_name = station.display_name
	entity.position = station.position
	entity.team_id = 0
	entity.invincible = true
	entity.turret_invincible = true
	entity.turret_infinite_ammo = true
	entity.portal_print = false


func _spawn_station(station: WellStationDef) -> void:
	var scene := station.scene if station.scene else SPACE_STATION_SCENE
	var instance := scene.instantiate()
	var entity := instance as SpaceStation
	if not entity:
		instance.free()
		push_error("无效站点场景: %s" % station.station_id)
		return
	entity.name = "MainSpaceStation" if station.station_id == _well.primary_station_id else "Station_%s" % station.station_id
	_prepare_station(entity,station)
	if _battle_host != null:
		# 站体与炮台保留在场景主视口世界（标签/传送门/接驳区照旧），但注册进前景宿主名册并由宿主固定步推进炮台。
		_Scope.set_entity_id(entity, station.station_id)
		entity.set_meta(_Scope.META_HOST, _battle_host)
	_world_objects.add_child(entity)
	if _battle_host != null:
		_battle_host.adopt_scene_station(entity, self)
	_bind_station(entity,station)


func _bind_station(entity: SpaceStation, station: WellStationDef) -> void:
	if not station or _station_nodes.has(station.station_id): return
	entity.ship_entered_portal.connect(_on_station_portal_entered.bind(station.station_id))
	entity.ship_exited_portal.connect(_on_station_portal_exited.bind(station.station_id))

	var station_tag := Label.new()
	station_tag.name = "StationNameLabel"
	station_tag.text = station.display_name
	station_tag.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	station_tag.position = Vector2(-180.0, -320.0)
	station_tag.size = Vector2(360.0, 32.0)
	station_tag.add_theme_font_override("font", UI_FONT)
	station_tag.add_theme_font_size_override("font_size", 22)
	station_tag.add_theme_color_override("font_color", Color(0.38, 0.9, 1.0, 1.0))
	entity.add_child(station_tag)
	_station_nodes[station.station_id] = entity
	if station.station_id == _well.primary_station_id:
		_station = entity


func _on_well_changed(wid: StringName, flags: int) -> void:
	if wid != _well.well_id: return
	if flags & (UniverseState.Change.ICON | UniverseState.Change.PREVIEW | UniverseState.Change.OBJECTS):
		_spawn_celestials()
		if _jump_gate:
			_jump_gate.position = _well.jump_gate_position
			_traffic.gate = _jump_gate.position
	if not (flags & UniverseState.Change.OBJECTS): return
	for id in _station_nodes.keys():
		if _state.station_in(wid, id) == null:
			var entity: SpaceStation = _station_nodes[id]
			if entity == _station:
				_station = null
			for vessel: Ship in _traffic.live.values():
				vessel.queue_free()
			_traffic.release_ships()
			_station_nodes.erase(id)
			_portal_ids.erase(id)
			if _terminal_id == id:
				close_active_modal()
			entity.queue_free()
	for station in _well.stations:
		if not _station_nodes.has(station.station_id):
			_spawn_station(station)
		else:
			var node := _station_nodes[station.station_id] as SpaceStation
			node.position = station.position
			node.display_name = station.display_name
			var label := node.get_node_or_null("StationNameLabel") as Label
			if label: label.text = station.display_name
	_station = _station_nodes.get(_well.primary_station_id)
	_traffic.station = _station
	_traffic.set_process(not _station_nodes.is_empty())
	queue_redraw()


func _find_host_ship(entity_id: StringName, role: StringName = &"") -> Ship:
	if _battle_host == null:
		return null
	for ship in _battle_host.ships():
		if not is_instance_valid(ship) or ship.is_dead:
			continue
		if not entity_id.is_empty() and _Scope.entity_id_of(ship) == entity_id:
			return ship
		if entity_id.is_empty() and not role.is_empty() and StringName(ship.get_meta(&"battle_role", &"")) == role:
			return ship
	return null


func _spawn_player_ship() -> void:
	var pose := _state.saved_flight
	# battle_only 占位（停靠站存档携带后台井战斗检查点）不包含玩家航行姿态，不能当作进井出生坐标。
	var saved_pose: Dictionary = pose if not pose.is_empty() and pose.get("well", &"") == _well.well_id \
		and not bool(pose.get("battle_only", false)) else {}
	# 快速折返：L1 保留期内同一井复用前景宿主里的原玩家舰（位置/速度/护盾/弹药/冷却连续，不重建 AI 或武器）。
	_player = _find_host_ship(PLAYER_ENTITY_ID)
	_host_fresh = _player == null
	if not _host_fresh:
		_state.saved_flight = {}
		if _player.get_node_or_null("Pilot") is NpcPilot or not _player.use_player_pilot:
			_player.set_player_controlled(true)
	else:
		var info := _state.active_ship_info()
		var scene_path := String(info.get("scene_path", RpgCatalog.SHIP_FIGHTER_SCENE_PATH))
		var packed := load(scene_path) as PackedScene
		var ship := packed.instantiate() as Ship
		ship.name = "PlayerShip"
		ship.team_id = 0
		ship.use_player_pilot = true
		ship.weapons_armed = _state.weapons_armed
		var loadout := _state.active_loadout()
		if loadout != null:
			ship.loadout = loadout.duplicate(true) as ShipLoadout
		var spawn_pos: Vector2
		if _state.last_well_entry_mode == &"jump_gate":
			spawn_pos = _well.jump_gate_position + Vector2(-280.0, 0.0)
		else:
			var origin: SpaceStation = _station_nodes.get(_state.last_station_id, _station)
			var marker := origin.get_node_or_null("Portal/PlayerSpawn") as Marker2D if origin else null
			if marker:
				spawn_pos = _ships_root.to_local(marker.global_position) if _ships_root != null else marker.global_position
			else:
				spawn_pos = origin.position + Vector2(430, 0) if origin else _well.jump_gate_position + Vector2(-280, 0)
		ship.position = spawn_pos
		if _battle_host != null:
			_player = _battle_host.spawn_ship(ship, {
				"name": "PlayerShip", "team": 0, "position": spawn_pos, "player": true,
				"entity_id": PLAYER_ENTITY_ID, "role": &"player", "weapons_armed": _state.weapons_armed,
			})
		else:
			_player = ship
			_ships_root.add_child(_player)
		if _state.active_ship_hp > 0:
			_player.hp = clampi(_state.active_ship_hp, 1, _player.hp_max)
		_player.apply_weapon_ammo(_state.active_ship_weapon_ammo)
		if not saved_pose.is_empty():
			_player.position = saved_pose.position
			_player.velocity = saved_pose.velocity
			_player.rotation = saved_pose.rotation
		_state.saved_flight = {}
	if _player == null:
		return
	if not _player.died.is_connected(_on_player_died):
		_player.died.connect(_on_player_died)
	if not _player.took_hit.is_connected(_on_player_hit):
		_player.took_hit.connect(_on_player_hit)
	bind_player_hud_to(_player)


func _spawn_wingmates() -> void:
	_wingmates.clear()
	if _state.recruited_wingmates.is_empty() or not is_instance_valid(_player):
		return
	var guard_prof := GUARD_PROFILE.duplicate(true) as NpcProfile
	guard_prof.duty = NpcProfile.Duty.GUARD
	guard_prof.personality = NpcProfile.Personality.NORMAL
	guard_prof.engage_radius = 950.0
	guard_prof.leash_radius = 520.0
	guard_prof.guard_offset = 120.0

	var escort_members: Array[NodePath] = []
	_escort = NpcEscort.new()
	_escort.name = "PlayerWingEscort"
	_escort.station = _station
	_escort.engage_radius = 980.0
	_world_objects.add_child(_escort)

	for i in _state.recruited_wingmates.size():
		var wid: StringName = _state.recruited_wingmates[i]
		var winfo: Dictionary = _state.wingmate_catalog.get(wid, {})
		var wing_key := StringName("wingmate_%s" % String(wid))
		var ship := _find_host_ship(wing_key)
		if ship == null:
			ship = ENEMY_SHIP_SCENE.instantiate() as Ship
			ship.name = "Wingmate_%s" % String(wid)
			ship.team_id = 0
			ship.use_player_pilot = false
			ship.npc_profile = guard_prof
			ship.overheat_disabled = true
			ship.infinite_ammo = true
			ship.hull_tint = winfo.get("tint", Color(0.65, 0.9, 1.0, 1.0))
			var w_loadout := ShipLoadout.make_default()
			w_loadout.hp_max = 650
			w_loadout.shield_max = 160.0
			ship.loadout = w_loadout
			var offset := Vector2(-110.0, 95.0 * (1.0 if i % 2 == 0 else -1.0))
			var spawn := _player.global_position + offset
			if _station:
				var outward := spawn - _station.global_position
				var safe := _station.guard_spawn_point(outward, ship.hull_radius() + 90.0)
				if outward.length_squared() < safe.distance_squared_to(_station.global_position):
					spawn = safe
			if _battle_host != null:
				ship = _battle_host.spawn_ship(ship, {
					"name": ship.name, "team": 0, "position": spawn, "profile": guard_prof,
					"entity_id": wing_key, "role": &"wingmate", "overheat_disabled": true, "infinite_ammo": true,
					"hull_tint": winfo.get("tint", Color(0.65, 0.9, 1.0, 1.0)), "loadout": ship.loadout,
				})
			else:
				ship.position = _ships_root.to_local(spawn)
				_ships_root.add_child(ship)
		_wingmates.append(ship)
		escort_members.append(_escort.get_path_to(ship))

	_escort.protectee_path = _escort.get_path_to(_player)
	_escort.members = escort_members


func _spawn_ambient_fleets() -> void:
	_pirates.clear()
	if _station and _well.patrol_count > 0:
		var patrol_prof := GUARD_PROFILE.duplicate(true) as NpcProfile
		patrol_prof.duty = NpcProfile.Duty.GUARD
		patrol_prof.engage_radius = 850.0
		patrol_prof.leash_radius = 650.0
		for i in _well.patrol_count:
			var patrol_key := StringName("patrol_%d" % i)
			var patrol := _find_host_ship(patrol_key) if _battle_host != null else null
			if patrol == null:
				patrol = ENEMY_SHIP_SCENE.instantiate() as Ship
				patrol.name = "PatrolShip%d" % i
				patrol.team_id = 0
				patrol.use_player_pilot = false
				patrol.npc_profile = patrol_prof
				patrol.overheat_disabled = true
				patrol.infinite_ammo = true
				patrol.hull_tint = Color(0.62, 0.86, 1.0, 1.0)
				var p_loadout := ShipLoadout.make_default()
				p_loadout.hp_max = 420
				patrol.loadout = p_loadout
				var ang := TAU * float(i) / float(maxi(1, _well.patrol_count)) + 0.6
				var clearance := patrol.hull_radius() + patrol_prof.guard_offset
				var patrol_pos := _station.guard_spawn_point(Vector2.from_angle(ang), clearance)
				if _battle_host != null:
					patrol = _battle_host.spawn_ship(patrol, {
						"name": "PatrolShip%d" % i, "team": 0, "position": patrol_pos, "profile": patrol_prof,
						"entity_id": patrol_key, "role": &"patrol", "overheat_disabled": true, "infinite_ammo": true,
						"hull_tint": Color(0.62, 0.86, 1.0, 1.0), "loadout": p_loadout,
					})
				else:
					patrol.position = _ships_root.to_local(patrol_pos)
					_ships_root.add_child(patrol)
			var patrol_pilot := patrol.get_node_or_null("Pilot")
			if patrol_pilot != null and patrol_pilot.has_method("set_guard_target"):
				patrol_pilot.set_guard_target(_station)
	# 不再按 get_well_pirate_count 在玩家进井时刷海盗；只把防务系统已建档的活跃海盗团实体化到本井。
	_materialize_defense_pirates()
	if _battle_host != null:
		for ship in _battle_host.ships():
			if is_instance_valid(ship) and not ship.is_dead and StringName(ship.get_meta(&"battle_role", &"")) == &"pirate":
				if not _pirates.has(ship):
					_pirates.append(ship)


## 将 RpgDefense 已建档且位于本井的活跃海盗团舰船放入战场（持久 ID = 防务舰船 ID），而不是进井现刷。
func _materialize_defense_pirates() -> void:
	var defense: Variant = _state.defense if _state != null else null
	if defense == null or _battle_host == null:
		return
	var pirate_prof := AGGRESSIVE_PROFILE.duplicate(true) as NpcProfile
	pirate_prof.personality = NpcProfile.Personality.AGGRESSIVE
	pirate_prof.attack_style = NpcProfile.AttackStyle.NORMAL
	pirate_prof.duty = NpcProfile.Duty.FREE
	pirate_prof.flee_hp_ratio = 0.0
	pirate_prof.engage_radius = 1250.0
	var org_ids: Array = defense.orgs.keys()
	for org_id in org_ids:
		var org: Dictionary = defense.orgs[org_id]
		if StringName(org.get("kind", &"")) != &"pirate" or StringName(org.get("status", &"active")) in [&"defeated", &"collapsed", &"disbanded"]:
			continue
		if StringName(org.get("stronghold", &"")) != _well.well_id and StringName(org.get("home_well", &"")) != _well.well_id:
			continue
		var index := 0
		for sid in defense.org_ships(org_id):
			var vessel: Dictionary = defense.ship(sid)
			var state_name := StringName(vessel.get("state", &"station"))
			if StringName(vessel.get("well", &"")) != _well.well_id or state_name in [&"lost", &"destroyed", &"surrender", &"disabled"]:
				index += 1
				continue
			var key := StringName(String(sid))
			if _find_host_ship(key) != null:
				index += 1
				continue
			var pirate := ENEMY_SHIP_SCENE.instantiate() as Ship
			pirate.name = "PirateShip%d" % index
			pirate.team_id = 1
			pirate.use_player_pilot = false
			pirate.npc_profile = pirate_prof
			pirate.overheat_disabled = true
			pirate.infinite_ammo = true
			pirate.hull_tint = Color(1.0, 0.45, 0.5, 1.0)
			var e_loadout := ShipLoadout.make_default()
			e_loadout.hp_max = int(vessel.get("max_hp", 175))
			e_loadout.shield_max = 35.0
			for w in e_loadout.weapons:
				if w == null:
					continue
				w.damage = maxi(6, int(round(float(w.damage) * 0.25)))
				w.cooldown *= 1.65
			pirate.loadout = e_loadout
			var ang := -0.85 + 0.55 * float(index)
			var dist := 980.0 + float(index) * 160.0
			var spawn_pos := Vector2(650.0, 0.0) + Vector2.from_angle(ang) * dist * 0.55
			pirate = _battle_host.spawn_ship(pirate, {
				"name": "PirateShip%d" % index, "team": 1, "position": spawn_pos, "profile": pirate_prof,
				"entity_id": key, "role": &"pirate", "meta": {"pirate_org": org_id},
				"overheat_disabled": true, "infinite_ammo": true, "loadout": e_loadout,
				"hull_tint": Color(1.0, 0.45, 0.5, 1.0),
			})
			if pirate != null:
				if int(vessel.get("hp", 0)) > 0:
					pirate.hp = clampi(int(vessel.get("hp", pirate.hp)), 1, pirate.hp_max)
				if not pirate.died.is_connected(_on_pirate_died):
					pirate.died.connect(_on_pirate_died.bind(pirate))
				if StringName(vessel.get("state", &"")) != &"space":
					defense.set_ship_state(_state, key, &"space", {"well": _well.well_id, "hp": pirate.hp})
				_pirates.append(pirate)
			index += 1


func _build_overlay_ui() -> void:
	_overlay_layer.layer = 25
	_overlay_layer.process_mode = Node.PROCESS_MODE_ALWAYS

	_guide_layer = _SpaceGuideControl.new(self)
	_guide_layer.name = "SpaceGuides"
	_guide_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_overlay_layer.add_child(_guide_layer)
	_guide_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_top_bar = RpgTopBarScene.instantiate() as RpgTopBar
	_top_bar.name = "TopBar"
	_overlay_layer.add_child(_top_bar)
	_weapon_btn = _top_bar.add_action("", func() -> void: toggle_player_weapons())
	_tablet_btn = _top_bar.add_action("", func() -> void: open_tablet(&"", _can_jump_now()))
	_tablet_btn.add_theme_color_override("font_color", Color("#efbb69"))
	_zoom_btn = _top_bar.add_action("", func() -> void: toggle_camera_zoom())
	_raid_btn = _top_bar.add_action("", _raid)
	_raid_btn.visible = false
	_raid_btn.add_theme_color_override("font_color", Color.SALMON)
	_top_bar.add_action("系统", _open_external_ui)

	_prompt_panel = PROMPT_BANNER_SCENE.instantiate() as WellPromptBanner
	_overlay_layer.add_child(_prompt_panel)

	_ground_ui.attach(_overlay_layer, "ModalRoot")


func _open_external_ui() -> void:
	ExternalUi.open(self)


func _refresh_overlay_text() -> void:
	if _top_bar == null or _state == null or _well == null:
		return
	_top_bar.refresh(_state, _well.display_name)
	if _weapon_btn != null:
		var armed := _player.weapons_armed if is_instance_valid(_player) else _state.weapons_armed
		_weapon_btn.text = "武器%s %s" % ["已展开" if armed else "已收起", InputPrompt.bracket(&"toggle_weapons")]
		_weapon_btn.add_theme_color_override("font_color", Color("#ff9772") if armed else Color("#92cbb0"))
	if _tablet_btn != null:
		_tablet_btn.text = "平板 %s" % InputPrompt.bracket(&"tablet")
	_refresh_zoom_label()


func _update_prompt_banner() -> void:
	if _prompt_panel == null:
		return
	if PlayerInputService.has_open_modal() or not is_instance_valid(_player) or _player.is_dead:
		_prompt_panel.hide_prompt()
		return
	var key_hint := InputPrompt.bracket(&"space_interact")
	if _can_dock_now():
		var station := _state.get_station(_nearest_station())
		var action := ("停靠进入「%s」" if station.walkable else "平板接入「%s」") % station.display_name
		_prompt_panel.show_prompt("按 %s %s" % [key_hint, action])
	elif _can_jump_now():
		_prompt_panel.show_prompt("按 %s 打开平板 · 星门跃迁" % key_hint)
	else:
		_prompt_panel.hide_prompt()


func _station_available(id: StringName) -> bool:
	if not is_instance_valid(_player) or _player.is_dead or _state.current_well_id != _well.well_id:
		return false
	var station := _state.station_in(_well.well_id, id)
	var entity: SpaceStation = _station_nodes.get(id)
	if not station or not station.dockable or not is_instance_valid(entity):
		return false
	var near := _player.global_position.distance_squared_to(entity.global_position) <= DOCK_ASSIST_RADIUS * DOCK_ASSIST_RADIUS
	return near or (_portal_ids.has(id) and entity.get_node("Portal").overlaps_body(_player) and _player.global_position.distance_to(entity.global_position) <= DOCK_ASSIST_RADIUS + _player.hull_radius())


func _nearest_station() -> StringName:
	var best: StringName
	var distance := INF
	for id: StringName in _station_nodes:
		if not _station_available(id):
			continue
		var entity: SpaceStation = _station_nodes[id]
		var d := _player.global_position.distance_squared_to(entity.global_position)
		if d < distance or (d == distance and String(id) < String(best)):
			best = id
			distance = d
	return best


func _can_dock_now() -> bool:
	return not _nearest_station().is_empty()


func _can_jump_now() -> bool:
	if not is_instance_valid(_player) or _player.is_dead or not is_instance_valid(_jump_gate):
		return false
	if _state.current_well_id != _well.well_id or not _state.docked_station_id.is_empty():
		return false
	return _player.global_position.distance_to(_jump_gate.global_position) <= _jump_gate.gate_radius + 35.0


func _on_tablet_repaired() -> void:
	if is_instance_valid(_player):
		_player.hp = _player.hp_max
		for slot in _player.weapon_slots:
			if is_instance_valid(slot) and is_instance_valid(slot.weapon):
				slot.weapon.restore_ammo(slot.weapon.max_ammo)
	_refresh_overlay_text()


func _on_input_device_changed(_device: InputPrompt.Device, _style: InputPrompt.JoyStyle) -> void:
	_reset_pinch()
	_refresh_overlay_text()
	_update_prompt_banner()


func _open_modal(panel: Control, modal_id: StringName) -> void:
	if is_instance_valid(_developer_tools):
		_developer_tools.close()
	panel.process_mode = Node.PROCESS_MODE_ALWAYS
	_ground_ui.open(panel, modal_id)
	get_tree().paused = not (panel is TabletShell)


func capture_save_position() -> Dictionary:
	if not is_instance_valid(_player) or _player.is_dead:
		return {}
	_sync_ship_state_to_universe()
	var pose := {"well":_well.well_id,"position":_player.position,
		"velocity":_player.velocity,"rotation":_player.rotation}
	if _battle_host != null:
		# 活动战场检查点（含在途动能弹、在途导弹、激光剩余、NPC 弹药/冷却）随本井存档位置一起写入存档。
		pose["battle"] = _battle_host.snapshot_state()
	return pose


## 新局/读档：玩家舰与常驻舰船按持久键重建后，把 saved_flight["battle"] 检查点写回前景宿主。
func _apply_pending_battle_snapshot() -> void:
	if _pending_battle_snapshot.is_empty():
		return
	var snapshot := _pending_battle_snapshot
	_pending_battle_snapshot = {}
	if _battle_host == null or not _host_fresh:
		return
	if String(snapshot.get("well_id", "")) != String(_well.well_id):
		return
	if _battle_host.restore_state(snapshot):
		# 旧存档检查点中的观察者 ID 在当前进程无效；清空后由 _ready 末尾 enter_observer 重新登记当前场景。
		_battle_host.subscribers.clear()
		if _battle_service != null:
			_battle_service.sync_clock_to_hosts()
		if _player != null and is_instance_valid(_player):
			if player_hud is ShipAmmoHud:
				(player_hud as ShipAmmoHud).refresh()
		_refresh_overlay_text()


func _resume_saved_terminal(id: StringName) -> void:
	if not is_inside_tree() or _state.docked_station_id != id or not _state.station_in(_well.well_id,id):
		return
	_terminal_id = id
	var trade := _state.market_for(id) != null
	open_tablet(&"trade" if trade else &"home",false,
		{"station_id":id,"allow_trade":trade,"allow_refit":false,"allow_repair":true})


func _sync_ship_state_to_universe() -> void:
	if _state != null and is_instance_valid(_player) and not _player.is_dead:
		_state.active_ship_hp = clampi(_player.hp, 1, _player.hp_max)
		_state.weapons_armed = _player.weapons_armed
		_state.active_ship_weapon_ammo = _player.export_weapon_ammo()


func _contain_in_well(candidate: Variant) -> void:
	if not is_instance_valid(candidate) or not (candidate is Ship):
		return
	var ship := candidate as Ship
	if ship.is_dead or ship.is_queued_for_deletion():
		return
	var dist := ship.global_position.length()
	if dist <= WELL_BOUNDARY_RADIUS:
		return
	var outward := ship.global_position / dist
	ship.global_position = outward * WELL_BOUNDARY_RADIUS
	var outward_speed := ship.velocity.dot(outward)
	if outward_speed > 0.0:
		ship.velocity -= outward * outward_speed


func _show_toast(message: String, style: int = 0) -> void:
	_ground_ui.toast(self, message, 3.2, style)


func _on_station_portal_entered(ship: Ship, id: StringName) -> void:
	if ship == _player:
		_portal_ids[id] = true


func _on_station_portal_exited(ship: Ship, id: StringName) -> void:
	if ship == _player:
		_portal_ids.erase(id)


func _on_gate_entered(ship: Ship) -> void:
	if ship == _player:
		_in_gate_zone = true


func _on_gate_exited(ship: Ship) -> void:
	if ship == _player:
		_in_gate_zone = false


func _on_starmap_jump_requested(target_well_id: StringName) -> void:
	if _departing or _state != RpgSession.state or _state.current_well_id != _well.well_id:
		return
	var reach := StarmapReach.measure(_state.wells, _state.current_well_id)
	var hops := _state.active_jump_range()
	var decision := JumpRules.evaluate(_state.wells, reach, target_well_id, hops, _can_jump_now())
	if decision != JumpRules.Status.AVAILABLE:
		AudioManager.play_ui(&"error")
		_show_toast(JumpRules.caption(decision, reach.distance_to(target_well_id), hops))
		return
	_departing = true
	var hp := _state.active_ship_hp
	var armed := _state.weapons_armed
	var ammo := _state.active_ship_weapon_ammo.duplicate()
	_sync_ship_state_to_universe()
	_departing = RpgSession.enter_gravity_well(target_well_id, &"jump_gate")
	if not _departing:
		_state.active_ship_hp = hp
		_state.active_ship_weapon_ammo = ammo
		_state.weapons_armed = armed
		AudioManager.play_ui(&"error")
		_show_toast("目标重力井无法载入")
	# 成功时旧平板随旧场景自动脱树并还原时间；失败时保留原平板。


## 海盗击毁只按真实受击归因结算：不再由场景直接发信用点或靠进井刷怪；防务案件/清剿由桥接处理。
func _on_pirate_died(pirate: Ship) -> void:
	if not is_instance_valid(pirate):
		return
	var credited_player := false
	if _battle_host != null:
		var events: Array = _battle_host.get_damage_events()
		for i in range(events.size() - 1, -1, -1):
			var event: Dictionary = events[i]
			if int(event["target_id"]) != pirate.get_instance_id():
				continue
			if bool(event.get("lethal", false)) and StringName(event.get("attacker_key", &"")) == PLAYER_ENTITY_ID:
				credited_player = true
			break
	if credited_player:
		_state.record_pirate_kill(_well.well_id)
		_refresh_overlay_text()
		if _well.well_id == &"shattered_rim" and not _state.equity.revealed:
			_state.reveal_intel(0)
			return
		_show_toast("击毁海盗 · 战果已按受击归因记录", 4)


func _on_player_hit() -> void:
	if _active_modal is TabletShell:
		close_active_modal()
		_show_toast("警告 · 舰体遭到攻击，平板已收起",3)


func _on_player_died() -> void:
	if _rescue_panel != null and is_instance_valid(_rescue_panel):
		return
	PlayerInputService.push_modal(&"rescue")
	var center := CenterContainer.new()
	_ground_ui.root.add_child(center)
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	SafeArea.apply_offsets(center, Vector4.ZERO)
	SafeArea.safe_rect_changed.connect(_inset_center.bind(center))

	_rescue_panel = PanelContainer.new()
	_rescue_panel.custom_minimum_size = Vector2(560.0, 240.0)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.03, 0.05, 0.94)
	style.border_color = Color(1.0, 0.35, 0.42, 0.9)
	style.set_border_width_all(2)
	style.set_corner_radius_all(10)
	style.set_content_margin_all(22)
	_rescue_panel.add_theme_stylebox_override("panel", style)
	center.add_child(_rescue_panel)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 16)
	_rescue_panel.add_child(vbox)

	var title := Label.new()
	title.text = "舰体失能 · 紧急逃生舱已弹出"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_override("font", UI_FONT)
	title.add_theme_font_size_override("font_size", 26)
	title.add_theme_color_override("font_color", Color(1.0, 0.55, 0.58, 1.0))
	vbox.add_child(title)

	var desc := Label.new()
	desc.text = "启明港救援拖船可免费送你回机库（需扣 10% 信用点拖车费）。"
	desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	desc.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	desc.add_theme_font_override("font", UI_FONT)
	desc.add_theme_font_size_override("font_size", 18)
	vbox.add_child(desc)

	var btn := Button.new()
	btn.text = "拖回启明港机库重整"
	btn.custom_minimum_size = Vector2(0.0, 52.0)
	btn.add_theme_font_override("font", UI_FONT)
	btn.add_theme_font_size_override("font_size", 22)
	btn.pressed.connect(func() -> void: RpgSession.emergency_rescue_to_hub())
	vbox.add_child(btn)


func _inset_center(_rect: Rect2, center: Control) -> void:
	if is_instance_valid(center):
		SafeArea.apply_offsets(center, Vector4.ZERO)


class _SpaceGuideControl:
	extends Control

	var _owner_ground: GravityWellGround

	func _init(owner_ground: GravityWellGround) -> void:
		_owner_ground = owner_ground

	func _draw() -> void:
		if _owner_ground == null or not is_instance_valid(_owner_ground._player):
			return
		var view_size := get_viewport_rect().size
		var safe := get_global_transform_with_canvas().affine_inverse() * SafeArea.rect_for(get_viewport())
		if not safe.has_area():
			return
		var cam_pos := _owner_ground._camera.global_position if _owner_ground._camera != null else _owner_ground._player.global_position
		var zoom := _owner_ground._camera.zoom if _owner_ground._camera != null else Vector2.ONE
		for id in _owner_ground._station_nodes:
			_draw_target_indicator(_owner_ground._station_nodes[id], _owner_ground._state.get_station(id).display_name, Color(0.32, 0.9, 1.0, 0.92), cam_pos, zoom, view_size, safe)
		_draw_target_indicator(_owner_ground._jump_gate, _owner_ground._jump_gate.display_name if _owner_ground._jump_gate and not _owner_ground._jump_gate.display_name.is_empty() else "跃迁门", Color(1.0, 0.78, 0.26, 0.92), cam_pos, zoom, view_size, safe)

	func _draw_target_indicator(
			target: Node2D,
			label_text: String,
			color: Color,
			cam_pos: Vector2,
			zoom: Vector2,
			view_size: Vector2,
			safe: Rect2
		) -> void:
		if target == null or not is_instance_valid(target):
			return
		var screen_pos := (target.global_position - cam_pos) * zoom + view_size * 0.5
		var margin := minf(68.0, minf(safe.size.x, safe.size.y) * 0.2)
		var inner := safe.grow(-margin)
		if not inner.has_area() or inner.has_point(screen_pos):
			return
		var dir := (target.global_position - cam_pos).normalized()
		if dir.length_squared() < 0.0001:
			return
		# 指示器从安全区内的中心向边缘投射，箭头和文字都留在系统安全区内。
		var origin := (view_size * 0.5).clamp(inner.position, inner.end)
		var sx := INF
		if dir.x > 0.0001:
			sx = (inner.end.x - origin.x) / dir.x
		elif dir.x < -0.0001:
			sx = (inner.position.x - origin.x) / dir.x
		var sy := INF
		if dir.y > 0.0001:
			sy = (inner.end.y - origin.y) / dir.y
		elif dir.y < -0.0001:
			sy = (inner.position.y - origin.y) / dir.y
		var edge_distance := minf(sx, sy)
		if not is_finite(edge_distance) or edge_distance < 0.0:
			return
		var edge := origin + dir * edge_distance
		var tip := edge + dir * 16.0
		var perp := Vector2(-dir.y, dir.x)
		var pts := PackedVector2Array([tip, edge - dir * 8.0 + perp * 10.0, edge - dir * 8.0 - perp * 10.0])
		draw_colored_polygon(pts, color)
		var dist_m := int(round(_owner_ground._player.global_position.distance_to(target.global_position) * 0.1))
		var label_full := "%s %dm" % [label_text, dist_m]
		var text_w := UI_FONT.get_string_size(label_full, HORIZONTAL_ALIGNMENT_LEFT, -1, 16).x
		var label_max := Vector2(maxf(safe.position.x, safe.end.x - text_w), maxf(safe.position.y, safe.end.y - 20.0))
		var label_pos := Vector2(edge.x + 8.0 - text_w * 0.5, edge.y + 28.0).clamp(safe.position, label_max)
		draw_string(UI_FONT, label_pos, label_full, HORIZONTAL_ALIGNMENT_LEFT, text_w, 16, color)
