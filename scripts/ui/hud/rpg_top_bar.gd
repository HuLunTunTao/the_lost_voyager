extends VBoxContainer

## 空间站与飞行共用顶栏。外层只负责左对齐，空白区域不拦截游戏输入。
var _nav := HBoxContainer.new()
var _nav_divider: ColorRect
var _location_label: Label
var _ship_title: Label
var _ship_label: Label
var _calendar_title: Label
var _credits_title: Label
var _cargo_title: Label
var _fleet_title: Label
var _quest_title: Label
var _calendar_label: Label
var _credits_label: Label
var _cargo_label: Label
var _fleet_label: Label
var _quest_label: Label
var _state: UniverseState
var _calendar_stamp := ""
var toast := Label.new()


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_theme_constant_override("separation", 14)
	var top_bar := PanelContainer.new()
	top_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top_bar.theme = preload("res://resource/ui/tablet/orbit.tres")
	var strip := StyleBoxFlat.new()
	strip.bg_color = Color("#0a171e")
	strip.border_color = Color("#ef4027")
	strip.border_width_left = 5
	strip.content_margin_left = 20
	strip.content_margin_right = 12
	strip.content_margin_top = 12
	strip.content_margin_bottom = 12
	top_bar.add_theme_stylebox_override("panel", strip)
	add_child(top_bar)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 18)
	top_bar.add_child(row)

	var info := VBoxContainer.new()
	info.add_theme_constant_override("separation", 12)
	row.add_child(info)
	var location := HBoxContainer.new()
	location.add_theme_constant_override("separation", 20)
	info.add_child(location)
	_location_label = _bar_label(location, "", Color("#ffe9bb"))
	var ship_pair := _stat_pair(location, "座驾")
	_ship_title = ship_pair[0]
	_ship_label = ship_pair[1]

	var stats := HBoxContainer.new()
	stats.add_theme_constant_override("separation", 20)
	info.add_child(stats)
	var calendar_pair := _stat_pair(stats, "星历")
	_calendar_title = calendar_pair[0]
	_calendar_label = calendar_pair[1]
	var credits_pair := _stat_pair(stats, "信用点")
	_credits_title = credits_pair[0]
	_credits_label = credits_pair[1]
	var cargo_pair := _stat_pair(stats, "货舱")
	_cargo_title = cargo_pair[0]
	_cargo_label = cargo_pair[1]
	var fleet_pair := _stat_pair(stats, "编队")
	_fleet_title = fleet_pair[0]
	_fleet_label = fleet_pair[1]

	_divider(row)
	var quest := VBoxContainer.new()
	quest.custom_minimum_size.x = 300
	quest.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	quest.add_theme_constant_override("separation", 12)
	row.add_child(quest)
	_quest_title = _bar_label(quest, "当前任务", Color("#efbb69"))
	_quest_label = _bar_label(quest, "", Color("#d0dfda"))
	_quest_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS

	_nav_divider = _divider(row)
	_nav.add_theme_constant_override("separation", 2)
	row.add_child(_nav)

	toast.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	toast.theme = top_bar.theme
	toast.add_theme_font_size_override("font_size", 22)
	toast.add_theme_color_override("font_color", Color(0.55, 0.98, 0.84, 1.0))
	toast.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	var toast_style := StyleBoxFlat.new()
	toast_style.bg_color = Color("#070d10f5")
	toast_style.content_margin_left = 18
	toast_style.content_margin_right = 18
	toast.add_theme_stylebox_override("normal", toast_style)
	toast.visible = false
	toast.custom_minimum_size.y = 46
	toast.mouse_filter = Control.MOUSE_FILTER_IGNORE
	toast.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	add_child(toast)


func _ready() -> void:
	clip_contents = true
	set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	SafeArea.safe_rect_changed.connect(_apply_safe_area)
	minimum_size_changed.connect(_layout_width)
	_apply_safe_area()
	set_process(true)


func _apply_safe_area(_rect: Rect2 = Rect2()) -> void:
	SafeArea.apply_offsets(self, Vector4(16, 16, -16, 0))
	_layout_width.call_deferred()


func _layout_width() -> void:
	var width := maxf(1.0, SafeArea.rect_for(get_viewport()).size.x - 32.0)
	var minimum := get_combined_minimum_size().x
	scale = Vector2.ONE * minf(1.0, width / maxf(1.0, minimum))


func refresh(state: UniverseState, location: String) -> void:
	_state = state
	_location_label.text = location
	_ship_label.text = String(state.active_ship_info().get("name", "战机"))
	_refresh_calendar()
	_credits_label.text = str(state.credits)
	_cargo_label.text = "%d / %d" % [state.used_cargo(), state.cargo_capacity()]
	_fleet_label.text = str(state.recruited_wingmates.size())
	_quest_label.text = state.active_quest_summary()
	_quest_label.tooltip_text = _quest_label.text


## 复用顶栏外观给非 RPG 玩法：替换各栏目标题，不改默认布局与主题。
func configure_slots(primary_title: String, stat_titles: Array[String], quest_title: String) -> void:
	_state = null
	_ship_title.text = primary_title
	var titles: Array[Label] = [_calendar_title, _credits_title, _cargo_title, _fleet_title]
	for i in mini(stat_titles.size(), titles.size()):
		titles[i].text = stat_titles[i]
	_quest_title.text = quest_title
	_quest_label.text = ""
	_quest_label.tooltip_text = ""
	_layout_width.call_deferred()

## 直接写入各栏数值（街机等实时状态用），不再由 UniverseState 驱动。
func set_slots(location: String, primary_value: String, stat_values: Array[String], quest_value: String) -> void:
	_state = null
	if _location_label.text != location:
		_location_label.text = location
	if _ship_label.text != primary_value:
		_ship_label.text = primary_value
	var values: Array[Label] = [_calendar_label, _credits_label, _cargo_label, _fleet_label]
	for i in mini(stat_values.size(), values.size()):
		if values[i].text != stat_values[i]:
			values[i].text = stat_values[i]
		values[i].tooltip_text = ""
	if _quest_label.text != quest_value:
		_quest_label.text = quest_value
	_quest_label.tooltip_text = quest_value


func _refresh_calendar() -> void:
	if _state == null:
		return
	var percent: int = _state.clock.cycle_progress_percent()
	var text := "%s · %d%%" % [GameCalendar.short_label(_state.clock.cycle),percent]
	if text == _calendar_stamp:
		return
	_calendar_stamp = text
	_calendar_label.text = text
	_calendar_label.tooltip_text = "%s\n当前周期已过 %d%%" % [
		GameCalendar.full_label(_state.clock.cycle),percent]


func _process(_delta: float) -> void:
	_refresh_calendar()


func add_travel_heading() -> void:
	_bar_label(_nav, "瞬移", Color("#92cbb0"))


func add_divider() -> void:
	_divider(_nav)


## 结算等场景隐藏右侧操作区时，连它前面的分隔线一起收起，避免留下孤线。
func set_nav_visible(show_nav: bool) -> void:
	_nav.visible = show_nav
	if _nav_divider != null:
		_nav_divider.visible = show_nav


func _divider(parent: HBoxContainer) -> ColorRect:
	var line := ColorRect.new()
	line.color = Color("#34535a")
	line.custom_minimum_size = Vector2(1, 44)
	line.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	parent.add_child(line)
	return line


func _bar_label(parent: BoxContainer, value: String, ink: Color) -> Label:
	var label := Label.new()
	label.text = value
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", 24)
	label.add_theme_color_override("font_color", ink)
	parent.add_child(label)
	return label


func _stat_pair(parent: HBoxContainer, title: String) -> Array[Label]:
	var pair := HBoxContainer.new()
	pair.add_theme_constant_override("separation", 10)
	parent.add_child(pair)
	var title_label := _bar_label(pair, title, Color("#92cbb0"))
	var value_label := _bar_label(pair, "", Color("#ffe9bb"))
	return [title_label, value_label]


func add_action(label: String, cb: Callable) -> Button:
	var btn := Button.new()
	btn.focus_mode = Control.FOCUS_NONE
	btn.text = label
	btn.custom_minimum_size = Vector2(72, 54)
	var normal := StyleBoxFlat.new()
	normal.bg_color = Color.TRANSPARENT
	normal.content_margin_left = 14
	normal.content_margin_right = 14
	var hover := normal.duplicate() as StyleBoxFlat
	hover.bg_color = Color("#173540")
	hover.content_margin_bottom = 0
	hover.border_width_bottom = 2
	hover.border_color = Color("#78b897")
	var pressed := normal.duplicate() as StyleBoxFlat
	pressed.bg_color = Color("#efbb69")
	btn.add_theme_stylebox_override("normal", normal)
	btn.add_theme_stylebox_override("hover", hover)
	btn.add_theme_stylebox_override("pressed", pressed)
	btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn.add_theme_font_size_override("font_size", 24)
	btn.pressed.connect(cb)
	_nav.add_child(btn)
	return btn
