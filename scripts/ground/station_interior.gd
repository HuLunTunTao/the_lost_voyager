class_name StationInterior
extends Node2D

## 启明港 2D 俯视角空间站：三分区连通布局（机库停机坪 / 商业中庭与咖啡孵化器 / 酒馆佣兵吧台）。

const DeveloperTools := preload("res://scripts/debug/rpg_developer_tools.gd")
const AVATAR_SCENE: PackedScene = preload("res://scene/entity/rpg/station_avatar.tscn")
const DIALOGUE_SCENE: PackedScene = preload("res://scene/ui/component/dialogue_panel.tscn")
const RpgTopBar := preload("res://scripts/ui/hud/rpg_top_bar.gd")
const UI_FONT: Font = preload("res://resource/font/fusion-pixel-12px-monospaced-zh_hans.ttf")

const MAP_WIDTH: float = 1920.0
const MAP_HEIGHT: float = 820.0
const WALL_THICKNESS: float = 28.0
const LINGYIN := &"npc_lingyin"
const XINGJIAN := &"npc_xingjian"
const AJIU := &"npc_ajiu"
const BAILU := &"npc_bailu"
const NAMED_DIALOGUES := {
	LINGYIN: {"person":"lingyin"},
	XINGJIAN: {"person":"xingjian","quest":&"quest_startup_cells"},
	AJIU: {"person":"ajiu","quest":&"quest_rim_pirates"},
	BAILU: {"person":"bailu"},
}
const ANONYMOUS_DIALOGUES: Array[StringName] = []

const HANGAR_SPAWN: Vector2 = Vector2(360.0, 490.0)
const ATRIUM_SPAWN: Vector2 = Vector2(960.0, 500.0)
const LOUNGE_SPAWN: Vector2 = Vector2(1540.0, 500.0)

@onready var _world_root: Node2D = $WorldRoot
@onready var _ui_layer: CanvasLayer = $UiLayer

var _state: UniverseState
var _avatar: StationAvatar
var _ship_pad: StationInteractable
var _interactables: Dictionary = {}

var _developer_tools: Node
var _active_modal: Control = null
var _active_modal_id: StringName = &""
var _modal_root: Control
var _top_bar: RpgTopBar
var _tablet_btn: Button
var _prompt_panel: PanelContainer
var _prompt_label: Label


func _ready() -> void:
	PlayerInputService.set_base_mode(PlayerInputService.InputMode.STATION_WALK)
	_state = RpgSession.ensure_state()
	_state.market_changed.connect(_refresh_hud)
	var station := _state.station_in(_state.current_well_id, _state.docked_station_id)
	if not station or not station.walkable or not station.dockable:
		RpgSession.undock_to_well.call_deferred()
		return
	_state.well_changed.connect(func(_id: StringName, _flags: int) -> void:
		if not _state.get_station(station.station_id):
			RpgSession.undock_to_well.call_deferred()
	)
	_build_station_geometry()
	_spawn_interactables()
	for issue in validate_cast():
		push_error("站内具名交互引用无效："+issue)
	_spawn_avatar()
	_build_hud()
	if OS.is_debug_build():
		_developer_tools = DeveloperTools.new()
		_developer_tools.setup_station(_state)
		_developer_tools.organization_requested.connect(func(subject: String) -> void:
			open_tablet(&"organization",subject))
		add_child(_developer_tools)
	if PlayerInputService != null and not PlayerInputService.input_device_changed.is_connected(_on_input_device_changed):
		PlayerInputService.input_device_changed.connect(_on_input_device_changed)
	_refresh_ship_pad_preview()
	_refresh_hud()
	var arrival_hint := "%s 走动 · %s 交互 · %s 打开平板" % [
		InputPrompt.action_label(&"move"),
		InputPrompt.bracket(&"interact"),
		InputPrompt.bracket(&"tablet"),
	]
	if not SceneManager.defer_arrival_toast(_show_toast.bind(arrival_hint)):
		_show_toast(arrival_hint)
	queue_redraw()


func _exit_tree() -> void:
	if PlayerInputService != null and PlayerInputService.input_device_changed.is_connected(_on_input_device_changed):
		PlayerInputService.input_device_changed.disconnect(_on_input_device_changed)


func _input(event: InputEvent) -> void:
	var mode := PlayerInputService.current_mode()
	if _active_modal is TabletShell:
		return
	if PlayerInputService.is_event_action(event, &"cancel"):
		if mode == PlayerInputService.InputMode.UI_MODAL and _active_modal != null:
			_mark_input_handled()
			close_active_modal()
		return
	if PlayerInputService.is_event_action(event, &"tablet"):
		if mode == PlayerInputService.InputMode.STATION_WALK:
			_mark_input_handled()
			open_tablet(&"")
		return
	if PlayerInputService.is_event_action(event, &"starmap"):
		if mode == PlayerInputService.InputMode.STATION_WALK:
			_mark_input_handled()
			open_tablet(&"starmap")
		return


func _unhandled_input(event: InputEvent) -> void:
	if PlayerInputService.current_mode() != PlayerInputService.InputMode.STATION_WALK:
		return
	if PlayerInputService.is_event_action(event, &"interact") and is_instance_valid(_avatar) and is_instance_valid(_avatar.nearest_interactable):
		_mark_input_handled()
		trigger_interactable(_avatar.nearest_interactable.interact_id)


func _mark_input_handled() -> void:
	var vp := get_viewport()
	if vp != null:
		vp.set_input_as_handled()


func get_avatar() -> StationAvatar:
	return _avatar


func get_interactable(interact_id: StringName) -> StationInteractable:
	return _interactables.get(interact_id) as StationInteractable


func validate_cast() -> PackedStringArray:
	var npc_ids: Array[StringName] = []
	for child in _world_root.get_children():
		var actor := child as StationInteractable
		if actor and actor.kind==StationInteractable.Kind.NPC:
			npc_ids.append(actor.interact_id)
	return PersonDirectory.validate_cast(_state,"启明港站内",npc_ids,NAMED_DIALOGUES,ANONYMOUS_DIALOGUES)


func trigger_interactable(interact_id: StringName) -> void:
	if not get_interactable(interact_id): return
	if NAMED_DIALOGUES.has(interact_id):
		var person := PersonDirectory.for_interactable(interact_id)
		if person!=NAMED_DIALOGUES[interact_id].person or not _state.people.has(person): return
		PersonDirectory.discover(_state,person)
	match interact_id:
		&"ship_pad":
			RpgSession.undock_to_well()
		LINGYIN:
			_open_lingyin_dialogue()
		&"trade_desk":
			_open_trade_panel()
		XINGJIAN:
			_open_xingjian_dialogue()
		&"news_board":
			_open_news_board()
		AJIU:
			_open_ajiu_dialogue()
		BAILU:
			_open_bailu_dialogue()


func close_active_modal() -> void:
	if _active_modal != null and is_instance_valid(_active_modal):
		if _active_modal is TabletShell:
			_active_modal.restore_time()
		_active_modal.queue_free()
	_active_modal = null
	var closing_id := _active_modal_id
	_active_modal_id = &""
	if closing_id != &"":
		PlayerInputService.pop_modal(closing_id)
	_refresh_ship_pad_preview()
	_refresh_hud()
	if is_instance_valid(_avatar):
		_on_nearest_interactable_changed(_avatar.nearest_interactable)


func _draw() -> void:
	# 深空底色与三个功能区地面
	draw_rect(Rect2(Vector2(-320.0, -240.0), Vector2(MAP_WIDTH + 640.0, MAP_HEIGHT + 480.0)), Color(0.02, 0.03, 0.06, 1.0), true)
	draw_rect(Rect2(Vector2(0.0, 0.0), Vector2(640.0, MAP_HEIGHT)), Color(0.07, 0.10, 0.16, 1.0), true)
	draw_rect(Rect2(Vector2(640.0, 0.0), Vector2(640.0, MAP_HEIGHT)), Color(0.08, 0.12, 0.18, 1.0), true)
	draw_rect(Rect2(Vector2(1280.0, 0.0), Vector2(640.0, MAP_HEIGHT)), Color(0.11, 0.08, 0.15, 1.0), true)

	# 地面网格线
	var grid_color := Color(0.28, 0.45, 0.65, 0.12)
	for x in range(0, int(MAP_WIDTH) + 1, 64):
		draw_line(Vector2(float(x), 0.0), Vector2(float(x), MAP_HEIGHT), grid_color, 1.0)
	for y in range(0, int(MAP_HEIGHT) + 1, 64):
		draw_line(Vector2(0.0, float(y)), Vector2(MAP_WIDTH, float(y)), grid_color, 1.0)

	# 走廊通道地毯高亮
	draw_rect(Rect2(Vector2(590.0, 410.0), Vector2(100.0, 170.0)), Color(0.22, 0.65, 0.85, 0.18), true)
	draw_rect(Rect2(Vector2(1230.0, 410.0), Vector2(100.0, 170.0)), Color(0.85, 0.52, 0.92, 0.18), true)

	# 外墙与隔断墙可视化
	var wall_fill := Color(0.16, 0.22, 0.32, 1.0)
	var wall_edge := Color(0.35, 0.72, 0.95, 0.65)
	for rect in _wall_rects():
		draw_rect(rect, wall_fill, true)
		draw_rect(rect, wall_edge, false, 2.0)


func _wall_rects() -> Array[Rect2]:
	return [
		Rect2(Vector2(0.0, 0.0), Vector2(MAP_WIDTH, WALL_THICKNESS)),
		Rect2(Vector2(0.0, MAP_HEIGHT - WALL_THICKNESS), Vector2(MAP_WIDTH, WALL_THICKNESS)),
		Rect2(Vector2(0.0, 0.0), Vector2(WALL_THICKNESS, MAP_HEIGHT)),
		Rect2(Vector2(MAP_WIDTH - WALL_THICKNESS, 0.0), Vector2(WALL_THICKNESS, MAP_HEIGHT)),
		# 机库 <-> 中庭隔墙（中间留 170px 宽通道）
		Rect2(Vector2(628.0, WALL_THICKNESS), Vector2(24.0, 382.0)),
		Rect2(Vector2(628.0, 580.0), Vector2(24.0, MAP_HEIGHT - 580.0 - WALL_THICKNESS)),
		# 中庭 <-> 酒馆隔墙
		Rect2(Vector2(1268.0, WALL_THICKNESS), Vector2(24.0, 382.0)),
		Rect2(Vector2(1268.0, 580.0), Vector2(24.0, MAP_HEIGHT - 580.0 - WALL_THICKNESS)),
	]


func _build_station_geometry() -> void:
	var walls := StaticBody2D.new()
	walls.name = "StationWalls"
	walls.collision_layer = 4
	walls.collision_mask = 0
	for rect in _wall_rects():
		var col := CollisionShape2D.new()
		var shape := RectangleShape2D.new()
		shape.size = rect.size
		col.shape = shape
		col.position = rect.position + rect.size * 0.5
		walls.add_child(col)
	_world_root.add_child(walls)

	_add_zone_sign("01 · 停机坪 / 机库区", Vector2(320.0, 62.0), Color(0.38, 0.88, 1.0, 1.0))
	_add_zone_sign("02 · 商业中庭 / 联合办公咖啡区", Vector2(960.0, 62.0), Color(0.52, 0.96, 0.72, 1.0))
	_add_zone_sign("03 · 霓虹酒馆 / 佣兵吧台", Vector2(1600.0, 62.0), Color(1.0, 0.65, 0.88, 1.0))


func _add_zone_sign(text: String, center_pos: Vector2, color: Color) -> void:
	var lbl := Label.new()
	lbl.text = text
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.position = center_pos - Vector2(240.0, 18.0)
	lbl.size = Vector2(480.0, 36.0)
	lbl.add_theme_font_override("font", UI_FONT)
	lbl.add_theme_font_size_override("font_size", 24)
	lbl.add_theme_color_override("font_color", color)
	_world_root.add_child(lbl)


func _spawn_interactables() -> void:
	_ship_pad = _create_interactable(
		&"ship_pad",
		"我的飞船（登舰出港）",
		"登舰出港",
		StationInteractable.Kind.SHIP_PAD,
		Vector2(240.0, 290.0),
		Color(0.35, 0.9, 1.0, 1.0),
		0,
		Color.WHITE,
		118.0
	)
	_create_interactable(
		LINGYIN,
		"改装娘 · " + PersonDirectory.title(_state,PersonDirectory.for_interactable(LINGYIN)),
		"对话 / 飞船改装",
		StationInteractable.Kind.NPC,
		Vector2(470.0, 290.0),
		Color(1.0, 0.76, 0.35, 1.0),
		0,
		Color(1.0, 0.92, 0.82, 1.0)
	)
	_create_interactable(
		&"trade_desk",
		"港区大宗交易所",
		"买卖大宗商品",
		StationInteractable.Kind.TRADE_DESK,
		Vector2(860.0, 260.0),
		Color(0.45, 0.96, 0.76, 1.0),
		0,
		Color.WHITE,
		92.0
	)
	_create_interactable(
		XINGJIAN,
		"创业少女 · " + PersonDirectory.title(_state,PersonDirectory.for_interactable(XINGJIAN)),
		"聊 BP / 接供货单",
		StationInteractable.Kind.NPC,
		Vector2(1090.0, 320.0),
		Color(0.68, 0.84, 1.0, 1.0),
		3,
		Color(0.88, 0.94, 1.0, 1.0)
	)
	_create_interactable(
		&"news_board",
		"星网资讯与行情大屏",
		"查看行情与快讯",
		StationInteractable.Kind.NEWS_BOARD,
		Vector2(960.0, 680.0),
		Color(0.82, 0.62, 1.0, 1.0),
		0,
		Color.WHITE,
		92.0
	)
	_create_interactable(
		AJIU,
		"酒馆情报贩 · " + PersonDirectory.title(_state,PersonDirectory.for_interactable(AJIU)),
		"接赏金清剿单",
		StationInteractable.Kind.NPC,
		Vector2(1470.0, 280.0),
		Color(1.0, 0.54, 0.62, 1.0),
		0,
		Color(1.0, 0.86, 0.88, 1.0)
	)
	_create_interactable(
		BAILU,
		"王牌僚机 · " + PersonDirectory.title(_state,PersonDirectory.for_interactable(BAILU)),
		"招募编队跟随",
		StationInteractable.Kind.NPC,
		Vector2(1700.0, 340.0),
		Color(0.55, 0.92, 1.0, 1.0),
		3,
		Color(0.82, 0.96, 1.0, 1.0)
	)


func _create_interactable(
		id: StringName,
		title: String,
		prompt: String,
		kind: StationInteractable.Kind,
		pos: Vector2,
		accent: Color,
		facing_row: int,
		tint: Color,
		radius: float = 82.0
	) -> StationInteractable:
	var item := StationInteractable.new()
	item.name = String(id)
	item.interact_id = id
	item.display_name = title
	item.action_prompt = prompt
	item.kind = kind
	item.position = pos
	item.accent_color = accent
	item.facing_row = facing_row
	item.sprite_tint = tint
	item.interact_radius = radius
	_world_root.add_child(item)
	_interactables[id] = item
	return item


func _spawn_avatar() -> void:
	_avatar = AVATAR_SCENE.instantiate() as StationAvatar
	_avatar.name = "StationAvatar"
	_avatar.position = HANGAR_SPAWN
	_avatar.nearest_interactable_changed.connect(_on_nearest_interactable_changed)
	_world_root.add_child(_avatar)
	var cam := _avatar.get_node_or_null("Camera2D") as Camera2D
	if cam != null:
		cam.limit_left = -80
		cam.limit_top = -80
		cam.limit_right = int(MAP_WIDTH) + 80
		cam.limit_bottom = int(MAP_HEIGHT) + 80
		cam.make_current()


func _build_hud() -> void:
	_ui_layer.layer = 20
	_ui_layer.process_mode = Node.PROCESS_MODE_ALWAYS

	_top_bar = RpgTopBar.new()
	_top_bar.name = "StationTopBar"
	_ui_layer.add_child(_top_bar)
	_top_bar.add_travel_heading()
	_top_bar.add_action("机库", func() -> void: _avatar.teleport_to(HANGAR_SPAWN))
	_top_bar.add_action("中庭", func() -> void: _avatar.teleport_to(ATRIUM_SPAWN))
	_top_bar.add_action("酒馆", func() -> void: _avatar.teleport_to(LOUNGE_SPAWN))
	_top_bar.add_divider()
	_tablet_btn = _top_bar.add_action("", func() -> void: open_tablet(&""))
	_tablet_btn.add_theme_color_override("font_color", Color("#efbb69"))
	_top_bar.add_action("登舰出港", func() -> void: RpgSession.undock_to_well())
	_top_bar.add_action("返回标题", func() -> void: SceneManager.change_scene("start_page"))

	_prompt_panel = PanelContainer.new()
	var pstyle := StyleBoxFlat.new()
	pstyle.bg_color = Color(0.03, 0.06, 0.12, 0.88)
	pstyle.set_border_width_all(2)
	pstyle.set_content_margin_all(12)
	pstyle.border_color = Color(1.0, 0.78, 0.3, 0.95)
	_prompt_panel.add_theme_stylebox_override("panel", pstyle)
	_prompt_panel.visible = false
	_ui_layer.add_child(_prompt_panel)
	_prompt_panel.anchor_left = 0.5
	_prompt_panel.anchor_right = 0.5
	_prompt_panel.anchor_top = 1.0
	_prompt_panel.anchor_bottom = 1.0
	_prompt_panel.offset_left = -280.0
	_prompt_panel.offset_right = 280.0
	_prompt_panel.offset_top = -124.0
	_prompt_panel.offset_bottom = -64.0

	_prompt_label = Label.new()
	_prompt_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_prompt_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_prompt_label.add_theme_font_override("font", UI_FONT)
	_prompt_label.add_theme_font_size_override("font_size", 24)
	_prompt_label.add_theme_color_override("font_color", Color(1.0, 0.94, 0.72, 1.0))
	_prompt_panel.add_child(_prompt_label)

	_modal_root = Control.new()
	_modal_root.name = "StationModalRoot"
	_modal_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ui_layer.add_child(_modal_root)
	_modal_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)


func _refresh_ship_pad_preview() -> void:
	if _ship_pad == null or _state == null:
		return
	var info := _state.active_ship_info()
	var frames_path := String(info.get("frames_path", RpgCatalog.FIGHTER_FRAMES_PATH))
	_ship_pad.set_ship_preview(frames_path, _state.active_ship_id == &"battlecruiser")


func _refresh_hud() -> void:
	if _top_bar == null or _state == null:
		return
	_top_bar.refresh(_state, _state.get_station(_state.docked_station_id).display_name)
	if _tablet_btn != null:
		_tablet_btn.text = "平板 %s" % InputPrompt.bracket(&"tablet")


func _on_nearest_interactable_changed(target: StationInteractable) -> void:
	if _prompt_panel == null or _prompt_label == null:
		return
	if target == null or PlayerInputService.has_open_modal():
		_prompt_panel.visible = false
		return
	_prompt_label.text = "按 %s %s · %s" % [InputPrompt.bracket(&"interact"), target.display_name, target.action_prompt]
	_prompt_panel.visible = true


func _on_input_device_changed(_device: InputPrompt.Device, _style: InputPrompt.JoyStyle) -> void:
	_refresh_hud()
	if is_instance_valid(_avatar):
		_on_nearest_interactable_changed(_avatar.nearest_interactable)


func _open_modal(panel: Control, modal_id: StringName) -> void:
	if is_instance_valid(_developer_tools):
		_developer_tools.close()
	var prev_id := _active_modal_id
	if _active_modal != null and is_instance_valid(_active_modal):
		if _active_modal is TabletShell:
			_active_modal.restore_time()
		_active_modal.queue_free()
	_active_modal = panel
	_active_modal_id = modal_id
	# 先压入新模态再弹出旧模态，避免切换弹窗时状态机瞬间闪回 STATION_WALK。
	PlayerInputService.push_modal(modal_id)
	if prev_id != &"" and prev_id != modal_id:
		PlayerInputService.pop_modal(prev_id)
	_modal_root.add_child(_active_modal)
	_active_modal.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	if _prompt_panel != null:
		_prompt_panel.visible = false


func _show_toast(message: String) -> void:
	var owner: WeakRef = weakref(self)
	NotificationService.show(message,"",2.8,NotificationHud.Style.NEUTRAL,false,null,func() -> bool:
		var source := owner.get_ref() as Node
		return is_instance_valid(source) and source.is_inside_tree())


func notification_tablet() -> TabletShell:
	return _active_modal as TabletShell if is_instance_valid(_active_modal) else null


func can_open_notification(target: TabletOpenRequest) -> bool:
	if _state != RpgSession.state or not RpgSession.valid_notification_target(target): return false
	if target.app in [&"trade",&"refit"] and not _state.station_in(_state.current_well_id,_state.docked_station_id): return false
	if _active_modal is TabletShell:
		return (_active_modal as TabletShell).can_open_notification(target)
	return not is_instance_valid(_active_modal) and not PlayerInputService.blocks_notification_hud()


func open_notification(target: TabletOpenRequest) -> bool:
	if not can_open_notification(target): return false
	var request := RpgSession.notice_request(target)
	if _active_modal is TabletShell:
		return (_active_modal as TabletShell).open_notification(request)
	open_tablet(request.app,request.subject,request)
	return true


func open_tablet(initial_app: StringName = &"", subject: String = "", request: TabletOpenRequest = null) -> void:
	var tablet := preload("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	tablet.setup(_state, {
		"initial_app": initial_app,
		"subject": subject,
		"request": request,
		"can_jump": false,
		"station_id": _state.docked_station_id,
		"jump_range": _state.active_jump_range(),
		"allow_trade": _state.market_for(_state.docked_station_id) != null,
		"allow_refit": true,
		"allow_repair": true,
	})
	tablet.closed.connect(close_active_modal)
	tablet.data_changed.connect(func(_msg: String) -> void:
		_refresh_ship_pad_preview()
		_refresh_hud()
	)
	_open_modal(tablet, &"tablet")


func _open_trade_panel() -> void:
	open_tablet(&"trade")


func _open_refit_panel() -> void:
	open_tablet(&"refit")


func _open_news_board() -> void:
	open_tablet(&"social")


func _open_lingyin_dialogue() -> void:
	var dlg := DIALOGUE_SCENE.instantiate() as DialoguePanel
	dlg.setup(
		PersonDirectory.title(_state,PersonDirectory.for_interactable(LINGYIN)),
		"港区机库 · 首席改装娘",
		"得意 · 满手油污",
		Color(1.0, 0.76, 0.35, 1.0),
		Color(1.0, 0.92, 0.82, 1.0),
		"拿大厂 N+1 赔偿金买二手苍隼？眼光还挺务实嘛。要给四槽赋能升级、还是全款提一艘星穹巡洋舰，我都包拆包装——前提是别拿重型轨道炮往战机轻型槽里硬塞。",
		[
			{"text": "打开机库改装与维修面板", "callback": Callable(self, "_open_refit_panel")},
			{"text": "请介绍小胡（免费）", "callback": Callable(self, "_introduce_hu")},
			{"text": "聊聊硬点规格规则", "callback": Callable(self, "_on_lingyin_tip")},
			{"text": "先逛逛再说", "callback": Callable(self, "close_active_modal")},
		]
	)
	dlg.speaker_person_id = PersonDirectory.for_interactable(LINGYIN)
	_open_modal(dlg, &"dialogue")


func _on_lingyin_tip() -> void:
	_show_toast("小红：战机吃轻/中型，巡洋舰吃中/重型，不匹配硬点会直接拒装！")
	close_active_modal()


func _open_xingjian_dialogue() -> void:
	var q := _state.quest_for(&"quest_startup_cells")
	var body := ""
	var choices: Array[Dictionary] = []
	if q.status == RpgQuestState.Status.AVAILABLE:
		body = "嘘——别看我黑眼圈重，我们的「星见动力」就差最后一步闭环了！风投嫌我没实物，能不能帮我从【赤铁矿带】拉 4 组「廉价聚变电池」回来？运费现结 950 信用点，再白送你一张天使轮原始股凭证！"
		choices.append({
			"text": "接下委托：去赤铁矿带采购 4 组聚变电池",
			"callback": Callable(self, "_on_accept_cells_quest"),
		})
	elif q.status == RpgQuestState.Status.ACTIVE:
		body = "赤铁矿带就在星图隔壁，那边的聚变电池便宜得像清仓甩卖。你货舱现在有 %d / %d 组，拉齐 4 组直接来中庭找我！" % [q.progress, q.target]
	elif q.status == RpgQuestState.Status.READY_TO_TURN_IN:
		body = "卧槽你真的拉回来了！太稳了！950 信用点马上打款，这张手写「星见动力原始股凭证」你一定收好——等下一阶段上市敲钟，咱俩直接财务自由！"
		choices.append({
			"text": "交付 4 组聚变电池（领 950 信用点 + 原始股凭证）",
			"callback": Callable(self, "_on_turn_in_cells_quest"),
		})
	else:
		body = "原型机已经在冒蓝烟……我是说进入热测试阶段了！等星网股交所开放，一定请你当第一位天使投资人！"
	choices.append({"text": "回头再聊", "callback": Callable(self, "close_active_modal")})
	var dlg := DIALOGUE_SCENE.instantiate() as DialoguePanel
	dlg.setup(
		PersonDirectory.title(_state,PersonDirectory.for_interactable(XINGJIAN)),
		"星见动力 · 种子轮创始人",
		"熬夜赶 PPT 中",
		Color(0.68, 0.84, 1.0, 1.0),
		Color(0.88, 0.94, 1.0, 1.0),
		body,
		choices
	)
	dlg.speaker_person_id = PersonDirectory.for_interactable(XINGJIAN)
	_open_modal(dlg, &"dialogue")


func _on_accept_cells_quest() -> void:
	_state.accept_quest(&"quest_startup_cells")
	close_active_modal()


func _on_turn_in_cells_quest() -> void:
	var res := _state.turn_in_quest(&"quest_startup_cells")
	if not bool(res.get("ok", false)):
		_show_toast(String(res.get("reason", "交付失败")))
	close_active_modal()


func _open_ajiu_dialogue() -> void:
	var q := _state.quest_for(&"quest_rim_pirates")
	var body := ""
	var choices: Array[Dictionary] = []
	if q.status == RpgQuestState.Status.AVAILABLE:
		body = "最近【碎星边缘】那帮海盗嚣张得很，连我进货的合成奶茶原浆都敢截。替港务局和酒馆去碎星边缘清掉 3 艘海盗舰，回来我给你结 1,400 信用点——顺便建议拉上旁边小蓝一起飞。"
		choices.append({
			"text": "接下赏金单：前往碎星边缘击毁 3 艘海盗",
			"callback": Callable(self, "_on_accept_pirate_quest"),
		})
	elif q.status == RpgQuestState.Status.ACTIVE:
		body = "进度我看后台雷达记着呢：当前已击毁 %d / %d 艘碎星海盗。打完 3 艘直接回酒馆找我领赏金。" % [q.progress, q.target]
	elif q.status == RpgQuestState.Status.READY_TO_TURN_IN:
		body = "干得漂亮！碎星边缘那几个抢奶茶的终于安静了。1,400 信用点已经到账，以后有大活还找你。"
		choices.append({
			"text": "领取 1,400 信用点赏金",
			"callback": Callable(self, "_on_turn_in_pirate_quest"),
		})
	else:
		body = "碎星边缘刚清完一轮，现在正好适合买一船合成奶茶原浆倒去黑市赚差价。"
	if not _state.equity.revealed:
		choices.append({"text":"购买离岸代持档案 · 150 Cr", "callback":_buy_intel})
	choices.append({"text": "先去喝一杯", "callback": Callable(self, "close_active_modal")})
	var dlg := DIALOGUE_SCENE.instantiate() as DialoguePanel
	dlg.setup(
		PersonDirectory.title(_state,PersonDirectory.for_interactable(AJIU)),
		"霓虹酒馆 · 悬赏与情报贩子",
		"微笑算账",
		Color(1.0, 0.54, 0.62, 1.0),
		Color(1.0, 0.86, 0.88, 1.0),
		body,
		choices
	)
	dlg.speaker_person_id = PersonDirectory.for_interactable(AJIU)
	_open_modal(dlg, &"dialogue")


func _buy_intel() -> void:
	var known := _state.equity.revealed
	var result := _state.reveal_intel(150)
	close_active_modal()
	if known or not _state.equity.revealed:
		_show_toast(result)


func _on_accept_pirate_quest() -> void:
	_state.accept_quest(&"quest_rim_pirates")
	close_active_modal()


func _on_turn_in_pirate_quest() -> void:
	var res := _state.turn_in_quest(&"quest_rim_pirates")
	if not bool(res.get("ok", false)):
		_show_toast(String(res.get("reason", "交付失败")))
	close_active_modal()


func _open_bailu_dialogue() -> void:
	var recruited := _state.is_wingmate_recruited(&"bailu")
	var body := ""
	var choices: Array[Dictionary] = []
	if not recruited:
		body = "前星际大厂首席试飞员，上个月被「结构性毕业」了。现在还背着 28 年船贷……只要 300 信用点签约金，我就开自己的战机给你当护航僚机，出港全程编队跟你进退，绝不划水。"
		choices.append({
			"text": "支付 300 信用点，招募小蓝加入编队",
			"callback": Callable(self, "_on_recruit_bailu"),
		})
	else:
		body = "合同生效中！放心登舰出港吧，我会在护航弧线上帮你盯着侧面冷枪——前提是别把船开进陨石堆里。"
	choices.append({"text": "待会儿出港见", "callback": Callable(self, "close_active_modal")})
	var dlg := DIALOGUE_SCENE.instantiate() as DialoguePanel
	dlg.setup(
		PersonDirectory.title(_state,PersonDirectory.for_interactable(BAILU)),
		"前大厂王牌试飞员 · 负债僚机",
		"职业假笑",
		Color(0.55, 0.92, 1.0, 1.0),
		Color(0.82, 0.96, 1.0, 1.0),
		body,
		choices
	)
	dlg.speaker_person_id = PersonDirectory.for_interactable(BAILU)
	_open_modal(dlg, &"dialogue")


func _on_recruit_bailu() -> void:
	var res := _state.recruit_wingmate(&"bailu")
	if bool(res.get("ok", false)):
		_show_toast("小蓝已加入编队！出港后将以 AI 护航跟随你作战")
	else:
		_show_toast(String(res.get("reason", "招募失败")))
	close_active_modal()

func _introduce_hu() -> void:
	_state.enterprise.introduce(_state)
	open_tablet(&"contacts", "xiaohu")
