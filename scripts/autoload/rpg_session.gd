extends Node

## RPG 跨场景轻量会话协调器：仅持有唯一权威 UniverseState 与空间切换入口。
## 作为独立 Autoload 节点挂载，退出时由 RuntimeCleanup 随场景树确定性释放，避免 static var 泄漏。

var state: UniverseState = null:
	set(value):
		if state == value: return
		if state: reset_debug_time_scale()
		if state and state.tablet.messages.posted.is_connected(_on_message_posted):
			state.tablet.messages.posted.disconnect(_on_message_posted)
		state = value
		if state:
			state.tablet.messages.posted.connect(_on_message_posted)
		if is_instance_valid(_visuals): _visuals.bind(value)
var _visuals: WellVisualService
const DebugClockStepper = preload("res://scripts/debug/rpg_clock_stepper.gd")
var _debug_time_scale := 1.0
var _debug_previous_scale := 1.0
var _debug_step_frame := -1
var _debug_step_active := false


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
	if not state or not target: return false
	if not target.station_id.is_empty() and target.station_id != state.docked_station_id: return false
	match target.app:
		&"starmap":
			return target.subject.is_empty() or state.get_well(target.subject) != null
		&"trade":
			var market := state.market_for(state.docked_station_id)
			return market != null and (target.subject.is_empty() or market.has_commodity(target.subject))
		&"refit":
			return not state.docked_station_id.is_empty()
		&"codex":
			return target.subject.is_empty() or state.knowledge().can_open(target.subject)
		&"enterprise":
			if not target.subject.is_empty() and not state.equity.visible(target.subject): return false
			if target.vessel.is_empty(): return true
			return state.tablet.messages.entries.any(func(row: Dictionary) -> bool:
				var current := row.target as TabletOpenRequest
				return row.pending and current.app == target.app and current.subject == target.subject and current.vessel == target.vessel and current.trip == target.trip)
		&"contacts":
			if target.subject.is_empty(): return target.page.is_empty()
			var person := state.people.get(target.subject) as PersonState
			if not person or not person.known: return false
			if target.page.is_empty(): return true
			return state.enterprise.inbox.any(func(offer: Dictionary) -> bool:
				return String(target.page) == str(offer.id) and offer.status in ["待答复","等待靠港"])
		&"finance":
			return target.subject.is_empty() or state.equity.visible(target.subject)
		&"governance":
			var well := target.well_id if not target.well_id.is_empty() else StringName(target.subject)
			return state.get_well(well) != null
		&"quest":
			if target.subject.is_empty(): return true
			var quest := state.quest_for(StringName(target.subject))
			return quest != null and quest.status != RpgQuestState.Status.AVAILABLE
		&"profile",&"social",&"home":
			return target.subject.is_empty()
	return false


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


func _exit_tree() -> void:
	reset()


func ensure_state() -> UniverseState:
	if state == null:
		state = UniverseState.create_new()
	return state


func reset() -> void:
	reset_debug_time_scale()
	state = null


func save_game(path := RpgSaveStore.SLOT) -> Dictionary:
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
	var result := RpgSaveStore.write(state,path)
	state.saved_flight = previous
	return result


func continue_saved_game(path := RpgSaveStore.SLOT) -> Dictionary:
	var result := RpgSaveStore.read(path)
	if not result.ok: return result
	var next: UniverseState = result.state
	var dock := next.get_station(next.docked_station_id)
	SceneManager.begin_presented_change()
	var changed := SceneManager.change_scene("station_interior") if dock and dock.walkable else 		SceneManager.change_world_scene(next.current_well_id,next)
	if changed != OK:
		SceneManager.cancel_presented_change()
		return {"ok":false,"reason":"无法载入保存地点；当前游戏未更改"}
	state = next
	if dock:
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
		get_tree().paused = false
	return true


func undock_to_well() -> void:
	var s := ensure_state()
	var station := s.docked_station_id
	if enter_gravity_well(s.current_well_id, &"undock"):
		s.last_station_id = station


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
	var scene := get_tree().current_scene
	if scene is GravityWellGround or scene is StationInterior:
		state.advance_time(delta)
