class_name TabletShell
extends Control

signal jump_requested(target_well_id: StringName)
signal data_changed(message: String)
signal repaired
signal closed

const ICON := preload("res://scene/ui/component/tablet/tablet_app_icon.tscn")
const CARD := preload("res://scene/ui/component/tablet/task_card.tscn")
const Look := preload("res://scripts/ui/component/tablet/notification/notification_look.gd")
const ENVELOPE := preload("res://resource/ui/tablet/icons/inbox.svg")
const MESSAGE := preload("res://scene/ui/component/tablet/notification/message.tscn")
const ExternalUi := preload("res://scripts/ui/external/external_ui.gd")
const WALLS := [
	preload("res://resource/ui/tablet/art/06-orbit.png"),
	preload("res://resource/ui/tablet/art/03-binary.png"),
	preload("res://resource/ui/tablet/art/07-horizon.png")
]

@onready var manager: TabletAppManager = $TabletAppManager
@onready var screen := $TabletBezel/Screen
@onready var layout := $TabletBezel/Screen/ScreenLayout
@onready var status := $TabletBezel/Screen/ScreenLayout/Status/Bar
@onready var inbox_button: Button = status.get_node("Inbox/Messages")
@onready var dock := $TabletBezel/Screen/Dock/Rail
@onready var content := $TabletBezel/Screen/ScreenLayout/Workspace/ContentHost
@onready var home := $TabletBezel/Screen/ScreenLayout/Workspace/ContentHost/Home
@onready var desktop := $TabletBezel/Screen/ScreenLayout/Workspace/ContentHost/Home/Desktop/Top/Launcher
@onready var widgets := $TabletBezel/Screen/ScreenLayout/Workspace/ContentHost/Home/Desktop/Top/Widgets
@onready var overlay_layer := $OverlayLayer
@onready var overlay_clip := $OverlayLayer/Clip
@onready var overlay := $OverlayLayer/Clip/Overlay
@onready var menu := $OverlayLayer/Clip/Overlay/Menu/Body
@onready var inbox := $OverlayLayer/Clip/Overlay/Messages/Body
@onready var tasks := $OverlayLayer/Clip/Overlay/Tasks/Body

var _state: UniverseState
var _session: TabletSessionState
var _options: Dictionary
var _previous_scale := -1.0
var _panel := ""
var _page_motion: Tween
var _overlay_motion: Tween
var _context: StringName
var _moving: StringName
var _page := 0
var _category := 0
var _notice_id := 0
var _icon_motion: Tween
var _next_icon: Texture2D = ENVELOPE
var _icon_tint := Color(0.53, 0.77, 0.73)
var _icon_alpha := 1.0
var _direct := false
var _presented := false
var _last_content_focus: WeakRef
var _return_focus: WeakRef
var _dock_focus: WeakRef
var _shoulder := -1
var _trigger := 0
var _scroll_axis := 0.0
var _last_repeat := 0
var _repeat := 0
var _last_scroll := 0
var _scroll_fraction := 0.0
var _stick := Vector2.ZERO
var _stick_next := 0
var _ready_for_input := false


func setup(state: UniverseState, options: Dictionary = {}) -> void:
	_state = state
	_session = state.tablet
	_options = options


func _ready() -> void:
	# 暂停开发者倍速，再保存平板自己的恢复倍率。
	RpgSession.reset_debug_time_scale()
	_previous_scale = Engine.time_scale
	Engine.time_scale = 0.2
	_sync_overlay_layer()
	screen.resized.connect(_sync_overlay_clip)
	screen.item_rect_changed.connect(_sync_overlay_clip)
	resized.connect(_layout_shell)
	screen.resized.connect(_layout_shell)
	SafeArea.safe_rect_changed.connect(_layout_safe_area)
	_layout_safe_area()
	_layout_shell.call_deferred()
	visibility_changed.connect(_sync_overlay_layer)
	_sync_overlay_clip.call_deferred()
	manager.setup(_state, content.get_node("AppHost"), _options)
	manager.navigate.connect(_navigate)
	manager.notice.connect(_notice)
	_session.messages.changed.connect(_messages_changed, CONNECT_DEFERRED | CONNECT_ONE_SHOT)
	manager.jump_requested.connect(jump_requested.emit)
	_state.market_changed.connect(_refresh, CONNECT_DEFERRED)
	PlayerInputService.input_device_changed.connect(_prompts)
	status.get_node("Close").pressed.connect(closed.emit)
	var save := status.get_node("SaveGame") as Button
	save.visible = _state==RpgSession.state
	save.pressed.connect(_save_game)
	var system := status.get_node("System") as Button
	system.visible = _state==RpgSession.state
	system.pressed.connect(_open_external_ui)
	status.get_node("Nav/Back").pressed.connect(go_back)
	status.get_node("Nav/Forward").pressed.connect(go_forward)
	inbox_button.pressed.connect(_open_inbox)
	dock.get_node("home").pressed.connect(select_app.bind(&"home"))
	dock.get_node("tasks").pressed.connect(_toggle.bind("Tasks"))
	tasks.get_node("Actions/Clear").pressed.connect(_close_all)
	tasks.get_node("Actions/Return").pressed.connect(_dismiss)
	desktop.get_node("Page/Edit").pressed.connect(_menu.bind(&""))
	desktop.get_node("Page/Prev").pressed.connect(_turn.bind(-1))
	desktop.get_node("Page/Next").pressed.connect(_turn.bind(1))
	for key in ["Ship", "Company", "Services/Trade", "Services/Refit"]:
		var app: StringName = {
			"Ship": "profile", "Company": "enterprise", "Services/Trade": "trade", "Services/Refit": "refit"
		}[key]
		widgets.get_node(key).pressed.connect(select_app.bind(app))
	widgets.get_node("Messages").pressed.connect(_toggle.bind("Messages"))
	widgets.get_node("Services/Repair").pressed.connect(_repair)
	for child in menu.get_children():
		if child is Button:
			child.pressed.connect(_action.bind(child.name))
	for tab in inbox.get_node("Tabs").get_children():
		tab.pressed.connect(_filter.bind(tab.get_index()))
	inbox.get_node("Bar/Read").pressed.connect(_read_all)
	inbox.get_node("Bar/Close").pressed.connect(_dismiss)
	var initial: StringName = _options.get("initial_app", &"")
	var request: TabletOpenRequest = _options.get("request")
	# 星图、交易所等快捷入口按一次返回就关闭。消息深链要先退出应用内部页面。
	_direct = request == null and not initial.is_empty()
	if initial.is_empty():
		initial = _state.last_tablet_app
	if not manager.available(initial):
		initial = &"home"
	_show(
		(
			request
			if request
			else TabletOpenRequest.new(initial, &"world" if _direct else &"resume", _options.get("subject", ""))
		)
	)
	_prompts(InputPrompt.last_device, InputPrompt.last_joy_style)
	_enable_input.call_deferred()


func _layout_safe_area(_rect: Rect2 = Rect2()) -> void:
	SafeArea.apply_offsets($TabletBezel, Vector4(0, -16, 0, 0))
	_layout_shell.call_deferred()
	_sync_overlay_clip.call_deferred()


func _layout_shell() -> void:
	# 2200x1200 是完整布局；较窄窗口保留导航、保存和收起，隐藏次要状态并缩放 Dock。
	var safe_width := SafeArea.rect_for(get_viewport()).size.x
	var compact := safe_width < 1500.0
	(status.get_node("Calendar") as Control).visible = not compact
	(status.get_node("Location") as Control).visible = safe_width >= 1400.0
	var status_panel := get_node("TabletBezel/Screen/ScreenLayout/Status") as Control
	var dock_panel := get_node("TabletBezel/Screen/Dock") as Control
	var area_top: float = status_panel.size.y + 12.0
	var area_bottom: float = maxf(area_top + 200.0, screen.size.y - 18.0)
	var dock_scale := clampf((area_bottom - area_top) / maxf(1.0, dock_panel.size.y), 0.5, 1.0)
	dock_panel.pivot_offset = dock_panel.size * 0.5
	dock_panel.scale = Vector2.ONE * dock_scale
	dock_panel.position.y = (area_top + area_bottom) * 0.5 - dock_panel.size.y * 0.5
	(get_node("TabletBezel/Screen/ScreenLayout/Workspace/DockGutter") as Control).custom_minimum_size.x = 136.0 * dock_scale


func _sync_overlay_layer() -> void:
	# z_index 只在同一个 CanvasLayer 内排序；弹层放进更高一层，内容怎么设都不会盖过它。
	var host := get_canvas_layer_node()
	overlay_layer.layer = (host.layer if host else 0) + 1
	overlay_layer.visible = is_visible_in_tree()
	_sync_overlay_clip()


func _sync_overlay_clip() -> void:
	# CanvasLayer 不继承 Screen 的裁切，用跟随 Screen 矩形的 Control 补齐。
	if not is_instance_valid(screen) or not is_instance_valid(overlay_clip):
		return
	overlay_clip.global_position = screen.global_position
	overlay_clip.size = screen.size


func _enable_input() -> void:
	_ready_for_input = true


func _save_game() -> void:
	manager.snapshot()
	ExternalUi.open(self, "save")


func _open_external_ui() -> void:
	ExternalUi.open(self)


func restore_time() -> void:
	if _previous_scale >= 0:
		if is_inside_tree() and manager.is_inside_tree() and get_active_app_node().is_inside_tree():
			manager.snapshot()
		Engine.time_scale = _previous_scale
		_previous_scale = -1
		_ready_for_input = false


func _exit_tree() -> void:
	restore_time()


func active_app_id() -> StringName:
	return manager.active


func get_active_app_node() -> Control:
	return manager.views.get(manager.active, home)


func get_tablet_frame_rect() -> Rect2:
	return $TabletBezel.get_global_rect()


func notification_region() -> Rect2:
	return (status.get_node("Inbox/NotificationSlot") as Control).get_global_rect()


func show_notification_plate(width: float, tint: Color, icon: Texture2D, row_id: int) -> void:
	var plate := inbox_button.get_node("Plate") as Panel
	plate.offset_right = width
	inbox_button.get_node("Divider").visible = width > 12.0
	_notice_id = row_id if width > 0.0 else 0
	var next := icon if width > 0.0 else ENVELOPE
	_icon_tint = tint if width > 0.0 else Color(0.53, 0.77, 0.73)
	if next != _next_icon:
		_next_icon = next
		if _icon_motion: _icon_motion.kill()
		_icon_motion = create_tween().set_ignore_time_scale(true)
		_icon_motion.tween_method(_fade_icon, _icon_alpha, 0.0, 0.06)
		_icon_motion.tween_callback(func() -> void: inbox_button.icon = _next_icon)
		_icon_motion.tween_method(_fade_icon, 0.0, 1.0, 0.12)
	_fade_icon(_icon_alpha)


func _fade_icon(alpha: float) -> void:
	_icon_alpha = alpha
	var color := Color(_icon_tint, alpha)
	if inbox_button.get_theme_color("icon_normal_color") != color:
		for key in [&"icon_normal_color", &"icon_hover_color", &"icon_focus_color", &"icon_pressed_color"]:
			inbox_button.add_theme_color_override(key, color)


func _open_inbox() -> void:
	var id := _notice_id
	if id > 0: _category = 0
	_toggle("Messages")
	if id > 0: _focus_message(id)


func _focus_message(id: int) -> void:
	var list := inbox.get_node("Scroll/List")
	var item := list.get_node_or_null("Message%d" % id) as Button
	if item:
		item.grab_focus()
		_scroll_to_message.call_deferred(id)


func _scroll_to_message(id: int) -> void:
	# 筛选和新消息都可能在同一帧重建列表，布局完成后按编号重新查找。
	if not is_inside_tree() or _panel != "Messages": return
	var item := inbox.get_node_or_null("Scroll/List/Message%d" % id) as Button
	if item and item.has_focus():
		(inbox.get_node("Scroll") as ScrollContainer).ensure_control_visible(item)


func select_app(id: StringName) -> void:
	if not manager.available(id) or (id == manager.active and not overlay.visible and id != &"home"):
		return
	_direct = false
	manager.history.clear()
	manager.forward_history.clear()
	_show(TabletOpenRequest.new(id))


func _accepts(request: TabletOpenRequest) -> bool:
	if request.app == &"codex" and not request.subject.is_empty() and request.page not in [&"search",&"group",&"saved"] and not _state.knowledge().can_open(request.subject):
		return false
	if request.app == &"codex" and request.previous.get("mode","") == "entry" and not _state.knowledge().can_open(request.previous.get("subject","")):
		return false
	if not manager.available(request.app):
		return false
	return request.station_id.is_empty() or request.station_id == _state.docked_station_id


## 已有平板交由 shell 判定；否则要求没有活跃模态且输入未阻塞（两 Ground 共用；参数只有 modal 与 target）。
static func notification_access(modal: Node, target: TabletOpenRequest) -> bool:
	if modal is TabletShell:
		return (modal as TabletShell).can_open_notification(target)
	return not is_instance_valid(modal) and not PlayerInputService.blocks_notification_hud()


func notification_surface_clear() -> bool:
	if not manager or overlay.visible: return false
	var app := get_active_app_node()
	if app and app.get("pending") == true: return false
	var focus := get_viewport().gui_get_focus_owner()
	if focus is OptionButton and focus.get_popup().visible: return false
	return true


func can_open_notification(target: TabletOpenRequest) -> bool:
	if not target or not notification_surface_clear() or not _accepts(target): return false
	if _state == RpgSession.state and not RpgSession.valid_notification_target(target): return false
	return true

func open_notification(target: TabletOpenRequest) -> bool:
	if not can_open_notification(target): return false
	var app := get_active_app_node()
	if target.app == &"trade" and app is TradePanel and String(app._selected) == target.subject: return true
	_navigate(target)
	return true


func _navigate(request: TabletOpenRequest) -> void:
	if not _accepts(request):
		_notice("原站点已断开")
		return
	if manager.active == &"codex" and request.app == &"codex" and request.page == &"entry":
		var current := manager.views.codex as CodexPage
		if current.subject == request.subject and current.filter_id == String(request.filter_id): return
	manager.forward_history.clear()
	var origin := _history_entry(request.source,manager.active == request.app or manager.active in [&"codex",&"organization"])
	_remember(manager.history,origin)
	_show(request)


func _history_entry(source: StringName = &"link", with_snapshot := true) -> TabletOpenRequest:
	var current := TabletOpenRequest.new(manager.active,source)
	if with_snapshot and manager.active != &"home":
		manager.snapshot()
		current.previous = _session.pages[manager.active].duplicate(true)
	if manager.definitions.has(manager.active) and manager.definitions[manager.active].service:
		current.station_id = _options.get("station_id",&"")
	return current


func _remember(stack: Array[TabletOpenRequest], entry: TabletOpenRequest) -> void:
	stack.append(entry)
	if stack.size() > 50: stack.pop_front()


func _travel(from: Array[TabletOpenRequest], to: Array[TabletOpenRequest], backward: bool) -> bool:
	while not from.is_empty():
		var next: TabletOpenRequest = from.pop_back()
		if not _accepts(next): continue
		var previous := _history_entry()
		if _accepts(previous): _remember(to,previous)
		_show(next)
		if backward and next.source == &"message": _toggle("Messages")
		return true
	_sync_navigation_buttons()
	return false


func _sync_navigation_buttons() -> void:
	var forward := status.get_node_or_null("Nav/Forward") as Button
	if forward:
		forward.disabled = overlay.visible or not manager.forward_history.any(_accepts)


func _forward() -> void:
	if not overlay.visible:
		_travel(manager.forward_history,manager.history,false)
	_sync_navigation_buttons()

func go_back() -> void:
	_back()

func go_forward() -> void:
	_forward()

func _show(request: TabletOpenRequest) -> void:
	if not _accepts(request):
		_notice("原站点已断开")
		if _presented and _accepts(TabletOpenRequest.new(manager.active)):
			return
		request = TabletOpenRequest.new(&"home")
	_presented = true
	_repeat = 0
	_shoulder = -1
	_dismiss()
	_cancel_move()
	home.visible = request.app == &"home"
	for layer in ["Stars", "Wallpaper", "Fade"]:
		screen.get_node(layer).visible = home.visible
	var changed := manager.active != request.app
	manager.open(request)
	if request.source == &"notice" and request.app == &"starmap" and not request.subject.is_empty():
		var chart := get_active_app_node() as StarmapPanel
		if chart: chart._select_well(request.subject)
	_sync_navigation_buttons()
	if changed and _ready_for_input:
		_animate_page()
	_rebuild()
	_focus_app()


# 页面动画只移动普通 Control 下的内容，避免参与容器最小尺寸计算。
func _animate_page() -> void:
	if _page_motion:
		_page_motion.kill()
	var page: Control = home if home.visible else manager.host
	page.position = Vector2.ZERO
	page.scale = Vector2.ONE
	page.modulate = Color.WHITE
	page.pivot_offset = content.size * 0.5
	_page_motion = create_tween().set_ignore_time_scale(true).set_parallel()
	_page_motion.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_page_motion.tween_property(page, "modulate:a", 1.0, 0.08).from(0.55)
	if home.visible:
		_page_motion.tween_property(page, "scale", Vector2.ONE, 0.12).from(Vector2.ONE * 0.986)
	else:
		_page_motion.tween_property(page, "position:x", 0.0, 0.09).from(14.0)


func _animate_overlay(panel: String) -> void:
	if _overlay_motion:
		_overlay_motion.kill()
	var target := overlay.get_node(panel) as Control
	_overlay_motion = create_tween().set_ignore_time_scale(true).set_parallel()
	_overlay_motion.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_overlay_motion.tween_property(target, "modulate:a", 1.0, 0.08).from(0.4)
	target.pivot_offset = target.size * 0.5
	var initial := Vector2(0.94, 1.0) if panel == "Messages" else Vector2.ONE * 0.97
	if panel == "Messages":
		target.pivot_offset.x = target.size.x
	_overlay_motion.tween_property(target, "scale", Vector2.ONE, 0.10).from(initial)


func _focus_app() -> void:
	if not is_inside_tree() or overlay.visible:
		return
	var view := get_active_app_node()
	var path: NodePath = _session.pages.get(manager.active, {}).get("focus", NodePath())
	if not path.is_empty() and view.has_node(path) and view.get_node(path).is_visible_in_tree():
		view.get_node(path).grab_focus()
	elif view is StarmapPanel and view._well_buttons.has(view._selected_well_id):
		view._well_buttons[view._selected_well_id].grab_focus()
	elif view is TradePanel and view._row_cards.has(view._selected):
		view._row_cards[view._selected].grab_focus()
	else:
		_first(view)


func _first(root: Node) -> void:
	for item in root.find_children("*", "Button", true, false):
		if item.is_visible_in_tree() and not item.disabled and item.focus_mode != FOCUS_NONE:
			item.grab_focus()
			return
	for item in root.find_children("*", "ScrollContainer", true, false):
		if item.is_visible_in_tree() and item.focus_mode == FOCUS_ALL:
			item.grab_focus()
			return


func _clear(box: Node) -> void:
	for child in box.get_children():
		box.remove_child(child)
		child.queue_free()


func _turn(step: int) -> void:
	_page += step
	_rebuild()


func _rebuild() -> void:
	screen.get_node("Caption").hide()
	var grid := desktop.get_node("Grid")
	var pinned := dock.get_node("Pinned")
	var running := dock.get_node("Running")
	var pages := maxi(1, ceili(_session.desktop.size() / 8.0))
	_page = posmod(_page, pages)
	for key in ["Prev", "Next"]:
		desktop.get_node("Page/" + key).visible = pages > 1
	_sync_icons(grid, _session.desktop.slice(_page * 8, _page * 8 + 8), true)
	_sync_icons(dock.get_node("Anchored"), _anchored_ids(), false)
	_sync_icons(pinned, _state.pins, false)
	# 最近使用决定显示哪三个应用。已经显示的图标不因激活而交换位置。固定在顶部的应用不占这三格。
	var recent: Array[StringName] = []
	for id in _session.recent:
		if not _state.pins.has(id) and not _anchored(id) and recent.size() < 3:
			recent.append(id)
	var slots: Array[StringName] = []
	for child in running.get_children():
		if recent.has(child.name):
			slots.append(child.name)
			recent.erase(child.name)
		else:
			slots.append(&"")
	for i in slots.size():
		if slots[i] == &"" and not recent.is_empty():
			slots[i] = recent.pop_front()
	while slots.has(&""):
		slots.erase(&"")
	slots.append_array(recent)
	_sync_icons(running, slots, false)
	dock.get_node("AnchoredLine").visible = dock.get_node("Anchored").get_child_count() > 0
	dock.get_node("PinnedLine").visible = pinned.get_child_count() > 0
	_refresh()


func _sync_icons(box: Node, ids: Array, large: bool) -> void:
	for button in box.get_children():
		if not ids.has(button.name):
			box.remove_child(button)
			button.queue_free()
	for i in ids.size():
		var id: StringName = ids[i]
		var item := box.get_node_or_null(NodePath(String(id))) as Button
		if not item:
			_icon(box, id, large)
			item = box.get_node(NodePath(String(id))) as Button
		if item.get_index() != i:
			box.move_child(item, i)
		item.get_node("Light").visible = _session.running.has(id)
		item.get_node("Active").visible = manager.active == id


func _anchored_ids() -> Array[StringName]:
	var ids: Array[StringName] = []
	for definition in manager.installed:
		if definition.anchored and manager.available(definition.id):
			ids.append(definition.id)
	return ids


func _anchored(id: StringName) -> bool:
	return manager.definitions.has(id) and manager.definitions[id].anchored


func _icon(parent: Node, id: StringName, large: bool) -> void:
	var def: TabletAppDefinition = manager.definitions[id]
	var button := ICON.instantiate() as Button
	button.name = id
	button.icon = def.icon
	button.tooltip_text = def.title
	if not large:
		button.focus_entered.connect(_dock_caption.bind(button, def.title))
		button.focus_exited.connect(_hide_caption.bind(button))
		button.mouse_entered.connect(_dock_caption.bind(button, def.title))
		button.mouse_exited.connect(_hide_caption.bind(button))
	button.set_meta("app", id)
	if large:
		button.custom_minimum_size = Vector2(158, 172)
		button.text = def.title
		button.vertical_icon_alignment = VERTICAL_ALIGNMENT_TOP
		button.alignment = HORIZONTAL_ALIGNMENT_CENTER
	button.pressed.connect(_launch.bind(id))
	button.gui_input.connect(_icon_event.bind(id))
	parent.add_child(button)


func _dock_caption(button: Button, title: String) -> void:
	var caption := screen.get_node("Caption") as Label
	caption.text = title
	caption.global_position = button.global_position + Vector2(button.size.x + 12, 18)
	caption.set_meta("owner_id", button.get_instance_id())
	caption.show()


func _hide_caption(button: Button) -> void:
	var caption := screen.get_node("Caption") as Label
	if caption.get_meta("owner_id", 0) == button.get_instance_id():
		caption.hide()


func _launch(id: StringName) -> void:
	if not _moving.is_empty():
		_swap(id)
	else:
		select_app(&"home" if manager.active == id else id)


func _icon_event(event: InputEvent, id: StringName) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_RIGHT:
		_menu(id)


func _refresh() -> void:
	if not is_inside_tree() or is_queued_for_deletion():
		return
	var messages := _session.messages
	messages.sync(_state)
	var wallpaper := screen.get_node("Wallpaper") as TextureRect
	var poster: Texture2D = WALLS[_session.wallpaper]
	if wallpaper.texture != poster:
		wallpaper.texture = poster
		var key := poster.resource_path.get_file().get_basename()
		wallpaper.get_node("Motion").select_artwork("res://resource/ui/tablet/motion/%s.tres" % key)
	var well := _state.current_well()
	var station := _state.get_station(_state.docked_station_id)
	var connected := station != null
	var location_text := (
		station.display_name + " · 已连接"
		if connected
		else well.display_name + (" · 星门已连接" if _options.get("can_jump", false) else " · 自由航行")
	)
	status.get_node("Location").text = station.display_name if connected else well.display_name
	status.get_node("Location").tooltip_text = location_text
	_refresh_calendar_label()
	status.get_node("Credits").text = (
		"%d Cr  ·  货舱 %d/%d" % [_state.credits, _state.used_cargo(), _state.cargo_capacity()]
	)
	_refresh_messages()
	for key in _session.widgets:
		widgets.get_node(key).visible = _session.widgets[key]
	widgets.get_node("Ship/Title").text = "当前座驾    /    " + str(_state.active_ship_info().get("name", ""))
	widgets.get_node("Ship/Detail").text = "舰体耐久    %d / %d" % [_state.active_ship_hp, _state.active_loadout().hp_max]
	widgets.get_node("Company/Title").text = "企业管理"
	widgets.get_node("Company/Detail").text = (
		"%d 项经营提醒" % _state.enterprise.alerts(_state, EnterpriseService.ALERT_SCAN_LIMIT).size()
	)
	widgets.get_node("Services/Trade").visible = manager.available(&"trade")
	widgets.get_node("Services/Refit").visible = manager.available(&"refit")
	var repair := widgets.get_node("Services/Repair") as Button
	repair.visible = connected and _options.get("allow_repair", false)
	repair.text = "维修 %d Cr" % _state.repair_cost()
	repair.disabled = _state.repair_cost() <= 0


func _refresh_calendar_label() -> void:
	if _state == null:
		return
	var label := status.get_node_or_null("Calendar") as Label
	if label == null:
		return
	var percent: int = _state.clock.cycle_progress_percent()
	var text := "◢ 星历 %s · %d%%" % [GameCalendar.short_label(_state.clock.cycle),percent]
	if label.text != text:
		label.text = text
	var tooltip := "%s\n当前周期已过 %d%%" % [
		GameCalendar.full_label(_state.clock.cycle),percent]
	if label.tooltip_text != tooltip:
		label.tooltip_text = tooltip


func _messages_changed() -> void:
	if not is_inside_tree() or is_queued_for_deletion(): return
	_session.messages.changed.connect(_messages_changed, CONNECT_DEFERRED | CONNECT_ONE_SHOT)
	_refresh_messages()
	if _panel == "Messages":
		_filter(_category)


func _refresh_messages() -> void:
	var messages := _session.messages
	inbox_button.text = "%02d" % messages.unread()
	inbox_button.accessibility_name = "消息中心，%d 条未读" % messages.unread()
	widgets.get_node("Messages/Title").text = "消息中心    /    %02d 未读" % messages.unread()
	widgets.get_node("Messages/Detail").text = "暂无消息" if messages.entries.is_empty() else messages.entries[0].text
	for box in [dock.get_node("Anchored"), dock.get_node("Pinned"), dock.get_node("Running"), desktop.get_node("Grid")]:
		for item in box.get_children():
			var count := messages.unread(item.name)
			item.get_node("Count").text = str(count) if count else ""


func _repair() -> void:
	if _state.docked_station_id != _options.get("station_id") or not _options.get("allow_repair", false):
		return
	var result := _state.repair_active_ship()
	if result.ok:
		repaired.emit()
	_notice(result.get("reason", "船体已修复并补满弹药"))


func _notice(text: String) -> void:
	_refresh()
	# 成交回执已由消息仓库发出，应用反馈只刷新数据，避免重复弹出。
	var entries := _session.messages.entries
	if entries.is_empty() or entries[0].text != text or entries[0].kind not in [&"trade", &"finance"]:
		NotificationService.show(text)
	data_changed.emit(text)


func _toggle(panel: String) -> void:
	_shoulder = -1
	_repeat = 0
	if _panel == panel:
		_dismiss()
		return
	if _panel.is_empty():
		var focus := get_viewport().gui_get_focus_owner()
		_return_focus = weakref(focus) if focus else null
	_panel = panel
	overlay.show()
	_animate_overlay(panel)
	dock.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_DISABLED
	layout.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_DISABLED
	for child in overlay.get_children():
		child.visible = child.name == panel
	if panel == "Tasks":
		# 只在打开任务视图时回读一次画面，避免每次切换应用都截整屏。
		manager.snapshot(true)
		_show_tasks()
	elif panel == "Messages":
		_filter(_category)
	if panel == "Messages" and inbox.get_node("Scroll/List").get_child_count() > 0:
		_first(inbox.get_node("Scroll/List"))
	else:
		_first(overlay)


func _dismiss() -> void:
	if _panel.is_empty():
		return
	_panel = ""
	overlay.hide()
	dock.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_INHERITED
	layout.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_INHERITED
	_restore_focus(_return_focus)
	_return_focus = null


func _restore_focus(saved: WeakRef) -> void:
	var target: Control = saved.get_ref() if saved else null
	if target and target.is_visible_in_tree() and not target.is_queued_for_deletion():
		target.grab_focus()
	else:
		_focus_app()


func _show_tasks() -> void:
	(tasks.get_node("Actions/Return") as Button).text = "返回桌面" if manager.active == &"home" else "返回当前应用"
	var cards := tasks.get_node("Cards")
	_clear(cards)
	for id in _session.recent:
		var card := CARD.instantiate() as Button
		card.text = manager.definitions[id].title
		var cover: Texture2D = manager.definitions[id].icon
		if id == &"finance":
			cover = preload("res://resource/ui/tablet/art/02-transit.png")
		elif id == &"social":
			cover = preload("res://resource/ui/tablet/art/09-pulsar.png")
		card.icon = manager.previews.get(id, cover)
		card.set_meta("task", id)
		card.pressed.connect(select_app.bind(id))
		card.get_node("Close").pressed.connect(_close.bind(id))
		cards.add_child(card)


func _close(id: StringName) -> void:
	var was_active := manager.active == id
	manager.close(id)
	manager.history.clear()
	manager.forward_history.clear()
	if manager.active == &"home":
		home.show()
		if was_active:
			_animate_page()
		for layer in ["Stars", "Wallpaper", "Fade"]:
			screen.get_node(layer).show()
	_rebuild()
	if _panel == "Tasks":
		_show_tasks()
		_first(tasks)
	else:
		_dismiss()


func _close_all() -> void:
	for id in _session.running.duplicate():
		manager.close(id)
	select_app(&"home")


func _menu(id: StringName) -> void:
	_context = id
	var editable: bool = (
		not id.is_empty()
		and not manager.definitions[id].service
		and not manager.definitions[id].anchored
	)
	menu.get_node("Title").text = "桌面" if id.is_empty() else manager.definitions[id].title
	menu.get_node("Pin").visible = editable
	menu.get_node("Move").visible = editable
	menu.get_node("Pin").text = (
		"移出 Dock" if _state.pins.has(id) else ("交换 Dock 位置" if _state.pins.size() >= 4 else "固定到 Dock")
	)
	menu.get_node("Close").visible = _session.running.has(id)
	for key in _session.widgets:
		menu.get_node(key).text = (
			("隐藏" if _session.widgets[key] else "显示") + {"Ship": "飞船组件", "Company": "企业组件", "Messages": "消息组件"}[key]
		)
	_toggle("Menu")


func _action(key: StringName) -> void:
	_dismiss()
	match key:
		&"Pin":
			if _state.pins.has(_context):
				_state.pins.erase(_context)
				_session.desktop.append(_context)
			elif _state.pins.size() < 4:
				_state.pins.append(_context)
				_session.desktop.erase(_context)
			else:
				_action(&"Move")
				return
		&"Move":
			select_app(&"home")
			_moving = _context
			desktop.get_node("Page/Edit").text = "选择交换目标 · 返回取消"
			return
		&"Close":
			_close(_context)
		&"Wallpaper":
			_session.wallpaper = (_session.wallpaper + 1) % WALLS.size()
		&"Ship", &"Company", &"Messages":
			_session.widgets[key] = not _session.widgets[key]
	_rebuild()
	_focus_app()


func _swap(id: StringName) -> void:
	var a := _state.pins if _state.pins.has(_moving) else _session.desktop
	var b := _state.pins if _state.pins.has(id) else _session.desktop
	if a.has(_moving) and b.has(id):
		var i := a.find(_moving)
		var j := b.find(id)
		a[i] = id
		b[j] = _moving
	_cancel_move()
	_rebuild()
	_focus_app()


func _cancel_move() -> void:
	_moving = &""
	desktop.get_node("Page/Edit").text = "整理桌面"


func _read_all() -> void:
	for row in _session.messages.entries:
		row.read = true
	_filter(_category)
	_refresh()


func _filter(index: int) -> void:
	_category = index
	var list := inbox.get_node("Scroll/List")
	var focus := get_viewport().gui_get_focus_owner()
	var focused_id := int(focus.get_meta("message_id", 0)) if focus else 0
	_clear(list)
	var entries := _session.messages.entries
	var counts := [entries.size(), 0, 0, 0]
	for row in entries:
		if row.pending: counts[1] += 1
		counts[3 if row.direct else 2] += 1
		if (index == 1 and not row.pending) or (index == 2 and row.direct) or (index == 3 and not row.direct):
			continue
		list.add_child(_message_item(row))
	var names := ["全部", "待处理", "通知", "私信"]
	for tab in inbox.get_node("Tabs").get_children():
		var i := tab.get_index()
		tab.text = "%s  %02d" % [names[i], counts[i]]
		tab.theme_type_variation = &"Active" if i == index else &""
	var empty := list.get_child_count() == 0
	inbox.get_node("Empty").text = ["暂无消息", "没有待处理事项", "暂无通知", "暂无私信"][index]
	inbox.get_node("Empty").visible = empty
	inbox.get_node("Scroll").visible = not empty
	inbox.get_node("Bar/Read").disabled = _session.messages.unread() == 0
	if focused_id > 0 and _panel == "Messages":
		if list.has_node("Message%d" % focused_id):
			_focus_message(focused_id)
		else:
			inbox.get_node("Tabs").get_child(index).grab_focus()


func _message_item(row: Dictionary) -> Button:
	var item := MESSAGE.instantiate() as Button
	item.name = "Message%d" % row.id
	item.set_meta("message_id", row.id)
	item.pressed.connect(_read.bind(row))
	var tint := Look.color(row.kind)
	var source := Look.source(row.kind) if row.source.is_empty() else str(row.source)
	var content := item.get_node("Row/Content")
	var meta := content.get_node("Meta")
	var icon := item.get_node("Row/Icon") as TextureRect
	icon.texture = Look.icon(row.kind)
	icon.modulate = tint
	item.get_node("Row/Unread").modulate = Color.TRANSPARENT if row.read else tint
	meta.get_node("Source").text = source
	meta.get_node("Source").modulate = tint
	meta.get_node("Time").text = GameCalendar.short_label(int(row.cycle))
	meta.get_node("Pending").visible = row.pending
	content.get_node("Title").text = row.title
	content.get_node("Summary").text = row.summary
	content.get_node("Summary").visible = not row.summary.is_empty()
	if row.read:
		item.get_node("Row").modulate.a = 0.72
	item.tooltip_text = row.text
	item.accessibility_name = "%s %s %s %s %s" % [
		"已读" if row.read else "未读", source, row.title, row.summary, "待处理" if row.pending else ""]
	var person: PersonState = _state.people.get(row.get("person", ""))
	if person and person.known and person.id != "player":
		var link := meta.get_node("Contact") as Button
		link.show()
		link.text = "联系 " + person.title
		link.pressed.connect(_navigate.bind(TabletOpenRequest.new(&"contacts", &"message", person.id)))
	return item


func _read(row: Dictionary) -> void:
	row.read = true
	_refresh()
	_filter(_category)
	var target := row.target as TabletOpenRequest
	if target and not target.app.is_empty():
		_navigate(target)


func _prompts(device: InputPrompt.Device, _style: InputPrompt.JoyStyle) -> void:
	var hints := layout.get_node("Hints") as Label
	hints.visible = device == InputPrompt.Device.JOY
	hints.text = (
		"%s 确认    %s 返回    %s 更多    %s 消息    %s / %s 切换"
		% [
			InputPrompt.action_label(&"interact"),
			InputPrompt.action_label(&"cancel"),
			InputPrompt.slot_label(0),
			InputPrompt.slot_label(1),
			InputPrompt.action_label(&"tab_prev"),
			InputPrompt.action_label(&"tab_next")
		]
	)
	var view := get_active_app_node()
	if view is RefitPanel:
		view.refresh_prompt_labels()
	elif manager.active == &"profile":
		view.refresh()


func _back() -> void:
	var focus := get_viewport().gui_get_focus_owner()
	if overlay.visible:
		_dismiss()
	elif not _moving.is_empty():
		_cancel_move()
	elif focus and dock.is_ancestor_of(focus):
		_restore_focus(_dock_focus)
	elif manager.active == &"governance" and get_active_app_node().panel_back():
		return
	elif manager.active == &"enterprise" and get_active_app_node().close_local_overlay():
		return
	elif not manager.history.is_empty():
		if not _travel(manager.history,manager.forward_history,true):
			_show(TabletOpenRequest.new(&"home"))
	elif get_active_app_node().get("pending") == true:
		get_active_app_node().cancel_pending()
	elif _direct or manager.active == &"home":
		closed.emit()
	elif not TabletApp.back(get_active_app_node()):
		select_app(&"home")


func _focus_dock() -> void:
	var focus := get_viewport().gui_get_focus_owner()
	if focus and not dock.is_ancestor_of(focus):
		_dock_focus = weakref(focus)
	var button := dock.find_child(str(manager.active), true, false) as Button
	if button:
		button.grab_focus()
	else:
		_first(dock)


func _process(_delta: float) -> void:
	if _state == null:
		return
	_refresh_calendar_label()
	if not _ready_for_input:
		return
	_sync_navigation_buttons()
	var current := get_viewport().gui_get_focus_owner()
	if (
		current
		and content.is_ancestor_of(current)
		and (not _last_content_focus or _last_content_focus.get_ref() != current)
	):
		_last_content_focus = weakref(current)
		_dock_focus = _last_content_focus
	var now := Time.get_ticks_msec()
	if _shoulder >= 0 and now - _shoulder >= 350:
		_shoulder = -1
		if not overlay.visible:
			_focus_dock()
	if _repeat and now >= _last_repeat:
		_quantity(_repeat)
		_last_repeat = now + 90
	if _stick.length() > 0.58 and now >= _stick_next and get_active_app_node().get("pending") != true:
		_stick_next = now + 165
		var focus := get_viewport().gui_get_focus_owner()
		if focus:
			var direction: Side = SIDE_LEFT if _stick.x < 0 else SIDE_RIGHT
			if absf(_stick.y) > absf(_stick.x):
				direction = SIDE_TOP if _stick.y < 0 else SIDE_BOTTOM
			var next: Control = focus.find_valid_focus_neighbor(direction)
			if next:
				next.grab_focus()
	var elapsed := clampi(now - _last_scroll, 0, 50)
	_last_scroll = now
	if absf(_scroll_axis) > 0.24:
		var node: Node = get_viewport().gui_get_focus_owner()
		while node and not node is ScrollContainer:
			node = node.get_parent()
		if node:
			_scroll_fraction += _scroll_axis * elapsed * 0.96
			node.scroll_vertical += int(_scroll_fraction)
			_scroll_fraction -= int(_scroll_fraction)
	if manager.active == &"starmap" and manager.views.has(&"starmap"):
		var view := manager.views[&"starmap"] as StarmapPanel
		var loadout := _state.active_loadout()
		var hops := loadout.jump_range_hops if loadout and StarmapReach.is_valid_range(loadout.jump_range_hops) else 1
		if view.jump_range != hops: view.set_jump_range(_state.active_jump_range())
	if _options.has("gate_check"):
		var available := bool(_options.gate_check.call())
		if available != _options.can_jump:
			_options.can_jump = available
			if manager.views.has(&"starmap"):
				manager.views.starmap.set_jump_available(available)
			_refresh()


func _quantity(step: int) -> void:
	if not overlay.visible and manager.active == &"trade":
		get_active_app_node()._ticket._change_quantity(step)


func _paginate(step: int) -> void:
	var view := get_active_app_node()
	if _panel == "Messages":
		_filter(posmod(_category + step, 4))
	elif overlay.visible:
		return
	elif view is SpaceNetPanel:
		view.select_tab(posmod(_state.net_tab + step, 3))
	elif view is SocialPanel:
		view._turn(step)
	elif view is TradePanel:
		view._ticket._set_mode(step < 0)
	elif manager.active == &"enterprise" and not view.pending:
		if view.selected.is_empty():
			view._page(step)
		else:
			view._choose(view.selected, posmod(view.section + step, view.section_count()))
	elif manager.active == &"home":
		_turn(step)
		_first(home)


func _input(event: InputEvent) -> void:
	if not _ready_for_input or is_queued_for_deletion():
		return
	if event is InputEventMouseButton and event.button_index in [MOUSE_BUTTON_XBUTTON1,MOUSE_BUTTON_XBUTTON2]:
		get_viewport().set_input_as_handled()
		if event.pressed:
			PlayerInputService.note_input(event)
			if event.button_index == MOUSE_BUTTON_XBUTTON1:
				go_back()
			else:
				go_forward()
		return
	PlayerInputService.note_input(event)
	if event is InputEventJoypadMotion:
		if event.axis in [JOY_AXIS_LEFT_X, JOY_AXIS_LEFT_Y]:
			_stick[event.axis] = event.axis_value
			if _stick.length() < 0.4:
				_stick_next = 0
			get_viewport().set_input_as_handled()
		elif event.axis == JOY_AXIS_RIGHT_Y:
			_scroll_axis = event.axis_value
		elif event.axis in [JOY_AXIS_TRIGGER_LEFT, JOY_AXIS_TRIGGER_RIGHT]:
			if event.axis_value > 0.65 and _trigger == 0:
				_trigger = -1 if event.axis == JOY_AXIS_TRIGGER_LEFT else 1
				_paginate(_trigger)
			elif event.axis_value < 0.3:
				_trigger = 0
		return
	var focus := get_viewport().gui_get_focus_owner()
	var key := 0
	var joy := -1
	if event is InputEventKey:
		if not event.pressed or event.echo:
			return
		key = event.keycode
		if focus is LineEdit and key not in [KEY_ESCAPE, KEY_TAB]:
			return
	elif event is InputEventJoypadButton:
		joy = event.button_index
		if not event.pressed:
			if joy == JOY_BUTTON_LEFT_SHOULDER and _shoulder >= 0:
				_shoulder = -1
				select_app(manager.cycle(-1))
			if joy in [JOY_BUTTON_DPAD_LEFT, JOY_BUTTON_DPAD_RIGHT]:
				_repeat = 0
			return
	else:
		return
	if (
		not overlay.visible
		and get_active_app_node().get("pending") == true
		and get_active_app_node().get_node("Confirm").visible
	):
		if PlayerInputService.is_event_action(event, &"cancel"):
			get_active_app_node().cancel_pending()
			_focus_app()
		elif PlayerInputService.is_event_action(event, &"tablet"):
			closed.emit()
		elif key in [KEY_LEFT, KEY_RIGHT] or joy in [JOY_BUTTON_DPAD_LEFT, JOY_BUTTON_DPAD_RIGHT]:
			(
				get_active_app_node()
				. get_node(
					"Confirm/Actions/Yes" if key == KEY_LEFT or joy == JOY_BUTTON_DPAD_LEFT else "Confirm/Actions/No"
				)
				. grab_focus()
			)
		elif key in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE] or joy == JOY_BUTTON_A:
			return
		get_viewport().set_input_as_handled()
		return
	if (
		not overlay.visible
		and manager.active == &"starmap"
		and joy == JOY_BUTTON_A
		and focus
		and focus.name.begins_with("WellBtn_")
	):
		var map := get_active_app_node() as StarmapPanel
		for wid in map._well_buttons:
			if map._well_buttons[wid] == focus:
				map._select_well(wid)
				if not map._jump_btn.disabled:
					map._jump_btn.grab_focus()
				break
	elif (
		manager.active == &"trade"
		and not overlay.visible
		and joy == JOY_BUTTON_A
		and focus
		and focus.has_meta("trade_row")
	):
		get_active_app_node()._ticket._buy_mode_btn.grab_focus()
	elif PlayerInputService.is_event_action(event, &"cancel"):
		_back()
	elif key == KEY_TAB and event.ctrl_pressed or joy == JOY_BUTTON_BACK:
		_toggle("Tasks")
	elif PlayerInputService.is_event_action(event, &"tablet"):
		if key == KEY_TAB and manager.active == &"enterprise" and get_active_app_node().uses_form_focus():
			# In a form, Tab is ordinary focus navigation; Esc backs out.
			return
		closed.emit()
	elif key == KEY_N or joy == JOY_BUTTON_Y:
		_toggle("Messages")
	elif key == KEY_HOME:
		select_app(&"home")
	elif key == KEY_PAGEUP or key == KEY_PAGEDOWN:
		_paginate(-1 if key == KEY_PAGEUP else 1)
	elif joy == JOY_BUTTON_X or (key == KEY_F10 and event.shift_pressed):
		if _panel == "Tasks" and focus and focus.has_meta("task"):
			_close(focus.get_meta("task"))
		elif _panel.is_empty():
			if focus and focus.has_meta("app"):
				_menu(focus.get_meta("app"))
			elif manager.active == &"trade":
				get_active_app_node()._ticket._use_max_quantity()
			else:
				_menu(&"" if manager.active == &"home" else manager.active)
	elif overlay.visible:
		return
	elif joy == JOY_BUTTON_LEFT_SHOULDER:
		_shoulder = Time.get_ticks_msec()
	elif (
		focus
		and focus.has_meta("app")
		and home.is_ancestor_of(focus)
		and focus.get_index() % 4 == 0
		and (joy == JOY_BUTTON_DPAD_LEFT or key == KEY_LEFT)
	):
		_focus_dock()
	elif key == KEY_D and event.alt_pressed:
		_focus_dock()
	elif PlayerInputService.is_event_action(event, &"tab_prev"):
		select_app(manager.cycle(-1))
	elif PlayerInputService.is_event_action(event, &"tab_next"):
		select_app(manager.cycle(1))
	elif focus and dock.is_ancestor_of(focus) and (joy == JOY_BUTTON_DPAD_RIGHT or key == KEY_RIGHT):
		_restore_focus(_dock_focus)
	elif (
		manager.active == &"trade"
		and focus
		and (focus.has_meta("trade_row") or focus.get_parent().name == &"Quantity")
		and joy in [JOY_BUTTON_DPAD_LEFT, JOY_BUTTON_DPAD_RIGHT]
	):
		_repeat = -1 if joy == JOY_BUTTON_DPAD_LEFT else 1
		_quantity(_repeat)
		_last_repeat = Time.get_ticks_msec() + 380
	else:
		return
	get_viewport().set_input_as_handled()
