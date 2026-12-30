class_name TabletAppManager
extends Node

signal navigate(request: TabletOpenRequest)
signal notice(text: String)
signal jump_requested(target: StringName)

const _Defense := preload("res://scripts/rpg/rpg_defense.gd")

## 设备安装的应用，顺序决定新会话的桌面初始排列。
@export var installed: Array[TabletAppDefinition] = []
var definitions: Dictionary = {}
var views: Dictionary = {}
var previews: Dictionary = {}
var active: StringName = &"home"
var state: UniverseState
var _shared_visuals: WellVisualService
var session: TabletSessionState
var host: PanelContainer
var options: Dictionary
var history: Array[TabletOpenRequest] = []
var forward_history: Array[TabletOpenRequest] = []


func setup(s: UniverseState, parent: PanelContainer, opts: Dictionary) -> void:
	state = s
	session = s.tablet
	definitions[&"organization"] = preload("res://resource/ui/tablet/apps/organization.tres")
	definitions[&"defense"] = preload("res://resource/ui/tablet/apps/defense.tres")
	host = parent
	options = opts
	for definition in installed:
		var id: StringName = definition.id
		definitions[id] = definition
		if (
			not definition.anchored
			and not definition.service
			and not state.pins.has(id)
			and not session.desktop.has(id)
		):
			session.desktop.append(id)
	for id in state.pins.duplicate():
		if not definitions.has(id) or definitions[id].service or definitions[id].anchored:
			state.pins.erase(id)
		session.desktop.erase(id)
	for id in session.desktop.duplicate():
		var fixed: TabletAppDefinition = definitions.get(id)
		if fixed and fixed.anchored:
			session.desktop.erase(id)
	for id in session.running.duplicate():
		if not available(id) or (definitions[id].service and session.service_station != state.docked_station_id):
			session.close(id)
	session.service_station = state.docked_station_id


func available(id: StringName) -> bool:
	if id == &"home":
		return true
	if not definitions.has(id):
		return false
	if not definitions[id].service:
		return true
	return (
		options.get("allow_" + String(id), false)
		and state.docked_station_id != &""
		and state.docked_station_id == options.get("station_id")
	)


func snapshot(capture: bool = false) -> void:
	if not views.has(active):
		return
	var view: Control = views[active]
	session.pages[active] = TabletApp.snapshot(active, view)
	if capture and active != &"codex" and DisplayServer.get_name() != "headless" and view.is_visible_in_tree():
		var frame := get_viewport().get_texture().get_image()
		if frame != null and not frame.is_empty():
			var region := Rect2i(host.get_global_rect()).intersection(Rect2i(Vector2i.ZERO, frame.get_size()))
			if region.has_area():
				var thumbnail := frame.get_region(region)
				thumbnail.resize(384, 196)
				previews[active] = ImageTexture.create_from_image(thumbnail)


func open(req: TabletOpenRequest) -> void:
	var id := req.app
	if not available(id):
		return
	if active != id and views.has(active):
		snapshot()
		TabletApp.suspend(views[active])
	active = id
	host.visible = id != &"home"
	if id == &"home":
		state.last_tablet_app = id
		return
	session.activate(id)
	if not definitions[id].service:
		state.last_tablet_app = id
	if not req.previous.is_empty():
		session.pages[id] = req.previous
		if views.has(id) and id != &"codex" and not (req.source == &"link" and id in [&"starmap",&"trade",&"refit"]):
			var replaced: Control = views[id]
			host.remove_child(replaced)
			replaced.queue_free()
			views.erase(id)
	var fresh := not views.has(id)
	var data: Dictionary = session.pages.get(id, {})
	if fresh:
		var new_view := _create(id)
		for key in TabletApp.FIELDS.get(id, []):
			if data.has(key) and not (id == &"starmap" and options.get("can_jump", false) and req.source != &"link"):
				new_view.set(key, data[key])
		views[id] = new_view
		host.add_child(new_view)
	var view: Control = views[id]
	if id == &"starmap":
		view.set_jump_range(state.active_jump_range())
	if id == &"codex" and not req.previous.is_empty():
		for field in TabletApp.FIELDS.codex:
			if data.has(field): view.set(field,data[field])
	TabletApp.resume(id, view, data, fresh)
	if id == &"governance" and (not req.well_id.is_empty() or not req.subject.is_empty() or req.page != &""):
		view.open_request(req)
	if id == &"codex" and (not req.subject.is_empty() or req.page != &""):
		view.apply_request(req)
	if id == &"defense" and (not req.subject.is_empty() or not req.page.is_empty() or not req.well_id.is_empty()):
		view.open_request(req)
	if not req.subject.is_empty():
		match id:
			&"organization":
				view.open_subject(req.subject)
			&"quest":
				view.open_quest(req.subject)
			&"enterprise":
				view.open_request(req)
			&"contacts":
				view.open_request(req)
			&"finance":
				view.open_request(req)
			&"trade":
				view._select_commodity(req.subject)
			&"social":
				view.open_person(req.subject)
			&"funds":
				view.open_organization(req.subject)


func _visual_service() -> WellVisualService:
	if RpgSession.state == state: return RpgSession.visual_service()
	if not _shared_visuals:
		_shared_visuals = WellVisualService.new()
		add_child(_shared_visuals)
		_shared_visuals.bind(state)
	return _shared_visuals


func _create(id: StringName) -> Control:
	var view: Control = definitions[id].scene.instantiate()
	if view.has_signal("knowledge_requested"):
		view.knowledge_requested.connect(_codex_link)
	match id:
		&"governance":
			view.setup(state,_visual_service())
			view.navigate.connect(navigate.emit)
		&"codex":
			view.setup(state,_visual_service())
			view.navigate.connect(navigate.emit)
		&"starmap":
			view.setup(state, options.get("can_jump", false), true, state.active_jump_range(), _visual_service())
			view.jump_requested.connect(jump_requested.emit)
			view.governance_requested.connect(_region)
		&"trade":
			view.setup(state, options.station_id, true)
			view.transaction_completed.connect(_trade)
			view.governance_requested.connect(_region)
			view.navigate.connect(navigate.emit)
		&"refit":
			view.setup(state, true)
			view.refit_changed.connect(notice.emit)
		&"enterprise", &"contacts":
			view.state = state
			view.navigate.connect(_link)
			view.notice.connect(notice.emit)
		&"organization":
			view.visuals = _visual_service()
			view.state = state
			view.navigate.connect(navigate.emit)
		&"defense":
			# 绑定世界运行时注入的权威 defense；未注入时才回退 RpgDefense.of 的 meta/临时实例。
			view.bind(state, _Defense.of(state))
			view.navigate.connect(navigate.emit)
			view.notice.connect(notice.emit)
		&"profile", &"quest":
			view._state = state
			view.navigate.connect(navigate.emit)
		&"finance":
			view.state = state
			view.changed.connect(notice.emit)
			view.manage_requested.connect(_manage)
		&"social":
			view.state = state
			view.finance_requested.connect(_finance)
		&"funds":
			view.state = state
			view.navigate.connect(navigate.emit)
	return view


func _region(id: StringName) -> void:
	navigate.emit(GovernanceMoney.request(id))

func _codex_link(key: String,filter: String) -> void:
	if not state.knowledge().can_open(key): return
	var canonical := state.knowledge().resolve(key)
	if active != &"codex" and OrganizationAccess.supports(state,canonical):
		navigate.emit(TabletOpenRequest.new(&"organization",&"link",canonical))
		return
	var req := TabletOpenRequest.new(&"codex",&"link",key)
	req.page = &"entry"
	req.filter_id = StringName(filter)
	navigate.emit(req)


func _trade(text: String) -> void:
	var target := TabletOpenRequest.new(&"trade", &"message", views.trade._selected)
	target.station_id = options.station_id
	session.messages.receipt(state, text, target)
	notice.emit(text)


func _manage(company: StringName) -> void:
	navigate.emit(TabletOpenRequest.new(&"enterprise", &"link", company))


func _link(id: StringName, subject: String, ship: String, trip: int) -> void:
	if id == &"eye":
		_finance(subject, true)
	else:
		navigate.emit(TabletOpenRequest.new(id, &"link", subject, ship, trip))


func _finance(id: StringName, graph: bool) -> void:
	var req := TabletOpenRequest.new(&"finance", &"link", id)
	req.page = &"eye" if graph else &"stock"
	navigate.emit(req)


func close(id: StringName) -> void:
	if views.has(id):
		var node: Control = views[id]
		host.remove_child(node)
		node.queue_free()
		views.erase(id)
	session.close(id)
	previews.erase(id)
	if state.last_tablet_app == id:
		state.last_tablet_app = &"home"
	if active == id:
		active = &"home"
		host.hide()


func cycle(step: int) -> StringName:
	var order := session.running
	if order.is_empty():
		return active
	if active == &"home":
		return session.recent[0]
	return order[posmod(order.find(active) + step, order.size())]
