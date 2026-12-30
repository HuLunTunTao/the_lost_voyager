extends Node

## RPG 跨场景轻量会话协调器：仅持有唯一权威 UniverseState 与空间切换入口。
## 作为独立 Autoload 节点挂载，退出时由 RuntimeCleanup 随场景树确定性释放，避免 static var 泄漏。

var state: UniverseState = null:
	set(value):
		if state == value: return
		if _net_runtime != null and is_instance_valid(_net_runtime) and _net_runtime.is_room_active():
			_net_runtime.leave_room("state_replaced")
		if state: reset_debug_time_scale()
		if state and state.tablet.messages.posted.is_connected(_on_message_posted):
			state.tablet.messages.posted.disconnect(_on_message_posted)
		if state and state.autosave_requested.is_connected(autosave):
			state.autosave_requested.disconnect(autosave)
		state = value
		if state:
			state.tablet.messages.posted.connect(_on_message_posted)
			state.autosave_requested.connect(autosave)
		if is_instance_valid(_visuals): _visuals.bind(value)
var _visuals: WellVisualService
const DebugClockStepper = preload("res://scripts/debug/rpg_clock_stepper.gd")
const NotificationTarget := preload("res://scripts/rpg/tablet/notification/notification_target.gd")
var _debug_time_scale := 1.0
var _debug_previous_scale := 1.0
var _debug_step_frame := -1
var _debug_step_active := false
var _thumbnail_requests: Dictionary = {}
## 正常 RPG 多人房间运行时（按需创建为子节点；不加入 project.godot 自动加载表）。
const NetRuntimeScript := preload("res://scripts/net/rpg_net_runtime.gd")
var _net_runtime: Node = null
## 入房客户端标记：RpgSession._process 不再推进本地世界（客户端不持有/不推进权威世界）。
var net_client_active: bool = false


func visual_service() -> WellVisualService:
	if not _visuals:
		_visuals = WellVisualService.new()
		add_child(_visuals)
	_visuals.bind(state)
	return _visuals


## Copy the typed destination; temporary notification activation must not
## mutate the source used by the durable inbox.
func notice_request(original: TabletOpenRequest) -> TabletOpenRequest:
	var request := TabletOpenRequest.new(original.app,&"notice",original.subject,original.vessel,original.trip)
	request.page = original.page
	request.filter_id = original.filter_id
	request.station_id = original.station_id
	request.well_id = original.well_id
	request.company_id = original.company_id
	request.term_id = original.term_id
	return request


func valid_notification_target(target: TabletOpenRequest) -> bool:
	return NotificationTarget.valid(state, target)


func _on_message_posted(row: Dictionary) -> void:
	var request := notice_request(row.target)
	var owner: WeakRef = weakref(state)
	var was_pending := bool(row.pending)
	var still_applies := func() -> bool:
		if not state or state != owner.get_ref() or (was_pending and not row.pending): return false
		var current := row.target as TabletOpenRequest
		return current.app == request.app and current.subject == request.subject and current.page == request.page \
			and current.vessel == request.vessel and current.trip == request.trip and state.tablet.messages.entries.has(row)
	var style: int = {
		&"contacts": NotificationHud.Style.SOCIAL, &"enterprise": NotificationHud.Style.URGENT,
		&"finance": NotificationHud.Style.FINANCE, &"trade": NotificationHud.Style.FINANCE,
		&"quest": NotificationHud.Style.TRACK, &"intel": NotificationHud.Style.TRACK,
	}.get(row.kind, NotificationHud.Style.NEUTRAL)
	NotificationService.show(row.text, "", 4.5 if was_pending else 3.2, style, false, request, still_applies, row)


func net_runtime() -> Node:
	if _net_runtime == null or not is_instance_valid(_net_runtime):
		_net_runtime = NetRuntimeScript.new()
		_net_runtime.name = "NetRuntime"
		add_child(_net_runtime)
	return _net_runtime

## 仅在房间处于开启/已加入状态时返回运行时，否则返回 null（单机调用方据此走进程内命令接口）。
func net_runtime_or_null() -> Node:
	if _net_runtime != null and is_instance_valid(_net_runtime) and _net_runtime.is_room_active():
		return _net_runtime
	return null

func net_mode() -> StringName:
	if _net_runtime != null and is_instance_valid(_net_runtime):
		return _net_runtime.mode
	return &"off"

func host_net_room(opts: Dictionary = {}) -> Dictionary:
	return net_runtime().host_room(opts)

func join_net_room(address: String, port_number: int, operator: String, token: String = "", opts: Dictionary = {}) -> Dictionary:
	return net_runtime().join_room(address, port_number, operator, token, opts)

func leave_net_room(reason: String = "user") -> void:
	if _net_runtime != null and is_instance_valid(_net_runtime):
		_net_runtime.leave_room(reason)

func _exit_tree() -> void:
	reset()


func ensure_state() -> UniverseState:
	if state == null:
		state = UniverseState.create_new()
	return state


func reset() -> void:
	leave_net_room("reset")
	reset_debug_time_scale()
	state = null


func save_game(path := RpgSaveStore.SLOT) -> Dictionary:
	return _save_to_path(path, {})


func save_manual_slot(index: int) -> Dictionary:
	if not state: return {"ok":false,"reason":"没有正在游玩的会话"}
	var scene := get_tree().current_scene
	if not (scene is GravityWellGround or scene is StationInterior):
		return {"ok":false,"reason":"请在 RPG 航行或停靠时保存"}
	var previous := state.saved_flight
	if scene is GravityWellGround:
		var flight := (scene as GravityWellGround).capture_save_position()
		if flight.is_empty(): return {"ok":false,"reason":"等待本次航行或救援完成后保存"}
		state.saved_flight = flight
	else:
		state.saved_flight = {}
	var result := RpgSaveSlotCatalog.save_manual(state, index)
	state.saved_flight = previous
	return result


func autosave(reason: String, defer_thumbnail := true) -> Dictionary:
	if not state: return {"ok":false,"reason":"没有正在游玩的会话"}
	var scene := get_tree().current_scene
	if not (scene is GravityWellGround or scene is StationInterior):
		return {"ok":false,"reason":"当前场景不能自动存档"}
	var previous := state.saved_flight
	if scene is GravityWellGround:
		var flight := (scene as GravityWellGround).capture_save_position()
		if flight.is_empty(): return {"ok":false,"reason":"当前航行状态尚不能保存"}
		state.saved_flight = flight
	else:
		state.saved_flight = {}
	var result := RpgSaveSlotCatalog.save_auto(state, reason)
	state.saved_flight = previous
	if result.ok and defer_thumbnail:
		capture_autosave_thumbnail(String(result.slot_id))
	return result


func _autosave_after_scene(reason: String) -> void:
	# 场景切换在帧末才发布 current_scene；等新场景就绪后再捕获位置与缩略图。
	await get_tree().process_frame
	if not is_inside_tree(): return
	var result := autosave(reason)
	if not result.ok:
		push_warning("自动存档失败（%s）：%s" % [reason, result.reason])


func capture_autosave_thumbnail(slot_id: String) -> void:
	if slot_id.is_empty() or DisplayServer.get_name() == "headless": return
	var request := int(_thumbnail_requests.get(slot_id, 0)) + 1
	_thumbnail_requests[slot_id] = request
	var expected_scene := get_tree().current_scene
	# 地名卡完全退出后再截图；场景又发生切换时，旧请求不能把新场景写进旧槽位。
	for attempt in range(600):
		if SceneManager.presented_is_clear(): break
		await get_tree().process_frame
		if not is_inside_tree() or get_tree().current_scene != expected_scene: return
		if attempt == 599: return
	if request != int(_thumbnail_requests.get(slot_id, 0)): return
	# 不为了截图把平板或对话隐藏一帧：整屏闪一下比预览里带着界面更糟。
	await RenderingServer.frame_post_draw
	if is_inside_tree() and request == int(_thumbnail_requests.get(slot_id, 0)) \
			and get_tree().current_scene == expected_scene:
		_save_thumbnail(slot_id)


func _save_thumbnail(slot_id: String) -> void:
	if slot_id.is_empty() or DisplayServer.get_name() == "headless": return
	var image := get_viewport().get_texture().get_image()
	if image.is_empty(): return
	var target := Vector2i(480, 270)
	var factor := minf(float(target.x) / image.get_width(), float(target.y) / image.get_height())
	var fitted_size := Vector2i(maxi(1, roundi(image.get_width() * factor)), maxi(1, roundi(image.get_height() * factor)))
	image.resize(fitted_size.x, fitted_size.y, Image.INTERPOLATE_LANCZOS)
	var framed := Image.create_empty(target.x, target.y, false, image.get_format())
	framed.fill(Color(0.005, 0.012, 0.028, 1.0))
	framed.blit_rect(image, Rect2i(Vector2i.ZERO, fitted_size), (target - fitted_size) / 2)
	framed.save_png(RpgSaveSlotCatalog.path(slot_id, ".png"))


func capture_slot_thumbnail(slot_id: String) -> void:
	_save_thumbnail(slot_id)


func _save_to_path(path: String, metadata: Dictionary) -> Dictionary:
	if not state: return {"ok":false,"reason":"没有正在游玩的会话"}
	var scene := get_tree().current_scene
	if not (scene is GravityWellGround or scene is StationInterior):
		return {"ok":false,"reason":"请在 RPG 航行或停靠时保存"}
	var previous := state.saved_flight
	if scene is GravityWellGround:
		var flight := (scene as GravityWellGround).capture_save_position()
		if flight.is_empty(): return {"ok":false,"reason":"等待本次航行或救援完成后保存"}
		state.saved_flight = flight
	else:
		state.saved_flight = {}
	var result := RpgSaveStore.write(state,path,metadata)
	state.saved_flight = previous
	return result


func continue_saved_game(path := RpgSaveStore.SLOT) -> Dictionary:
	return _enter_loaded_state(RpgSaveStore.read(path))


func load_slot(slot_id: String) -> Dictionary:
	return _enter_loaded_state(RpgSaveSlotCatalog.read_slot(slot_id))


## 先换会话再换场景：站内和井下场景都在 _ready 里读 RpgSession.state。
func _enter_loaded_state(result: Dictionary) -> Dictionary:
	if not result.ok: return result
	var next: UniverseState = result.state
	if next.world != null and next.world.has_method("enable_convoy_authority"):
		next.world.enable_convoy_authority(true)
	var dock := next.get_station(next.docked_station_id)
	var previous_state := state
	state = next
	SceneManager.begin_presented_change()
	var changed := SceneManager.change_scene("station_interior") if dock and dock.walkable else SceneManager.change_world_scene(next.current_well_id,next)
	if changed != OK:
		state = previous_state
		SceneManager.cancel_presented_change()
		return {"ok":false,"reason":"无法载入保存地点；当前游戏未更改"}
	if dock and dock.walkable:
		var kicker := "恢复备份" if result.get("recovered",false) else (
			"升级并读取存档" if result.get("migrated_from",0)>0 else "读取存档")
		_finish_station_card(next,dock,kicker)
	else:
		_finish_well_card(next,&"continue")
	get_tree().paused = false
	return {"ok":true,"recovered":result.get("recovered",false),"migrated_from":result.get("migrated_from",0)}


func start_new_session(start_docked: bool = true) -> void:
	# 先把黑幕交到屏幕上，新局的商品、市场和配装构建才不会卡在开始页。
	SceneManager.begin_presented_change()
	var next := UniverseState.create_new()
	if next.world != null and next.world.has_method("enable_convoy_authority"):
		next.world.enable_convoy_authority(true)
	var result := SceneManager.change_scene("station_interior") if start_docked else SceneManager.change_world_scene(next.current_well_id,next)
	if result != OK:
		SceneManager.cancel_presented_change()
		push_error("无法打开新游戏场景: %s" % error_string(result))
		return
	if start_docked:
		next.docked_station_id = &"qiming_station"
	else:
		next.docked_station_id = &""
		next.last_well_entry_mode = &"undock"
	state = next
	if start_docked:
		_finish_station_card(next, next.get_station(&"qiming_station"), "停靠")
	else:
		_finish_well_card(next, &"undock")
	get_tree().paused = false


func enter_gravity_well(well_id: StringName, entry_mode: StringName = &"jump_gate") -> bool:
	var s := ensure_state()
	if not s.wells.has(well_id): return false
	SceneManager.begin_presented_change()
	var result := SceneManager.change_world_scene(well_id,s)
	if result != OK:
		SceneManager.cancel_presented_change()
		return false
	s.current_well_id = well_id
	s.docked_station_id = &""
	s.last_well_entry_mode = entry_mode
	_finish_well_card(s, entry_mode)
	if entry_mode == &"jump_gate":
		AudioManager.begin_jump()
		_autosave_after_scene("抵达重力井：" + String(well_id))
	get_tree().paused = false
	return true


func dock_station(station_id: StringName) -> bool:
	var s := ensure_state()
	var station := s.station_in(s.current_well_id, station_id)
	if station == null or not station.dockable: return false
	if station.walkable:
		SceneManager.begin_presented_change()
		if SceneManager.change_scene("station_interior") != OK:
			SceneManager.cancel_presented_change()
			return false
	s.docked_station_id = station_id
	if station.walkable:
		_finish_station_card(s, station, "停靠")
		_autosave_after_scene("抵达空间站：" + station.display_name)
		get_tree().paused = false
	return true


func undock_to_well() -> void:
	var s := ensure_state()
	var station := s.docked_station_id
	if enter_gravity_well(s.current_well_id, &"undock"):
		s.last_station_id = station
		_autosave_after_scene("离港")


func emergency_rescue_to_hub() -> int:
	var s := ensure_state()
	SceneManager.begin_presented_change()
	if SceneManager.change_scene("station_interior") != OK:
		SceneManager.cancel_presented_change()
		return 0
	var fee := mini(s.credits, int(floor(float(s.credits) * 0.1)))
	s.ledger.external("player", -fee, "紧急救援", "", s.actor_context("", "系统自动结算"))
	var active := s.active_loadout()
	if active != null:
		s.active_ship_hp = active.hp_max
	s.current_well_id = &"qiming_hub"
	s.docked_station_id = &"qiming_station"
	s.push_news("紧急救援", "启明港救援拖船在深空捞回一艘逃生舱", "已自动扣除 10%% 救援拖船费（%d 信用点）。" % fee)
	_finish_station_card(s, s.get_station(&"qiming_station"), "紧急救援")
	_autosave_after_scene("紧急救援完成")
	get_tree().paused = false
	return fee


func _finish_well_card(universe: UniverseState, entry_mode: StringName) -> void:
	var well := universe.current_well()
	var title := well.display_name if well != null and not well.display_name.is_empty() else String(universe.current_well_id)
	var subtitle := well.subtitle if well != null else ""
	SceneManager.finish_presented_change(_entry_kicker(entry_mode), title, subtitle)


func _finish_station_card(universe: UniverseState, station: WellStationDef, kicker: String) -> void:
	var title := station.display_name if station != null and not station.display_name.is_empty() else "空间站"
	var well := universe.current_well()
	var place := well.display_name if well != null else ""
	var subtitle := "%s · 站内" % place if not place.is_empty() else "站内"
	SceneManager.finish_presented_change(kicker, title, subtitle)


func _entry_kicker(entry_mode: StringName) -> String:
	match entry_mode:
		&"jump_gate":
			return "星门跃迁"
		&"undock":
			return "离港"
		&"continue":
			return "读取存档"
		_:
			return "进入"


## F10 only: neither mode can run in flight, in another modal, or during a change of scene.
func can_debug_time() -> bool:
	return OS.is_debug_build() and state != null and not state.docked_station_id.is_empty() \
		and get_tree().current_scene is StationInterior and not get_tree().paused \
		and PlayerInputService.top_modal() == &"developer_tools"

func set_debug_time_scale(scale: int) -> bool:
	if scale == 1:
		reset_debug_time_scale()
		return OS.is_debug_build()
	if not can_debug_time() or _debug_step_active or scale not in [2, 4]:
		return false
	if is_equal_approx(_debug_time_scale,1.0):
		if not is_equal_approx(Engine.time_scale,1.0): return false
		_debug_previous_scale = Engine.time_scale
	elif not is_equal_approx(Engine.time_scale,_debug_time_scale):
		return false
	_debug_time_scale = float(scale)
	Engine.time_scale = _debug_time_scale
	return true

func reset_debug_time_scale() -> void:
	if not is_equal_approx(_debug_time_scale,1.0) and is_equal_approx(Engine.time_scale,_debug_time_scale):
		Engine.time_scale = _debug_previous_scale
	_debug_time_scale = 1.0

func debug_time_scale() -> int:
	return int(_debug_time_scale)

func debug_advance_clock(cycles: int, until_parts: bool = false) -> Dictionary:
	if not can_debug_time() or cycles not in [1,5,10] or _debug_step_active \
		or not is_equal_approx(Engine.time_scale,1.0) or not is_equal_approx(_debug_time_scale,1.0):
		return {"ok":false,"reason":&"unavailable","elapsed":0}
	var previous := is_processing()
	_debug_step_active = true
	set_process(false)
	var seconds := cycles*GameClock.PERIOD
	var last_cycle := state.clock.cycle + cycles
	var last_batch := state.supply.plant.batches
	var goal := func(world: UniverseState) -> bool:
		return world.supply.plant.batches>last_batch if until_parts else world.clock.cycle>=last_cycle
	var result := DebugClockStepper.until(state,goal,seconds,self)
	_debug_step_frame = Engine.get_process_frames()
	_debug_step_active = false
	set_process(previous)
	return result

func _process(delta: float) -> void:
	if not is_equal_approx(_debug_time_scale,1.0) and not can_debug_time():
		reset_debug_time_scale()
		return # Discard this frame's already scaled delta.
	if state == null or get_tree().paused or _debug_step_active or _debug_step_frame==Engine.get_process_frames():
		return
	# 入房客户端只接收权威端下发的快照；本地不推进任何世界时钟/服务/经济。
	if net_client_active:
		return
	var scene := get_tree().current_scene
	if scene is GravityWellGround or scene is StationInterior:
		state.advance_time(delta)
