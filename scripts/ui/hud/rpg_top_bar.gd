extends VBoxContainer

## 空间站与飞行共用顶栏场景。脚本只刷新文本和按需挂入操作按钮，结构、主题与样式都在
## rpg_top_bar.tscn 与 hud_theme.tres 中维护。
@onready var _location_label: Label = $Strip/Row/Info/LocationRow/LocationLabel
@onready var _ship_title: Label = $Strip/Row/Info/LocationRow/ShipPair/ShipTitle
@onready var _ship_label: Label = $Strip/Row/Info/LocationRow/ShipPair/ShipValue
@onready var _calendar_title: Label = $Strip/Row/Info/StatsRow/CalendarPair/CalendarTitle
@onready var _calendar_label: Label = $Strip/Row/Info/StatsRow/CalendarPair/CalendarValue
@onready var _credits_title: Label = $Strip/Row/Info/StatsRow/CreditsPair/CreditsTitle
@onready var _credits_label: Label = $Strip/Row/Info/StatsRow/CreditsPair/CreditsValue
@onready var _cargo_title: Label = $Strip/Row/Info/StatsRow/CargoPair/CargoTitle
@onready var _cargo_label: Label = $Strip/Row/Info/StatsRow/CargoPair/CargoValue
@onready var _fleet_title: Label = $Strip/Row/Info/StatsRow/FleetPair/FleetTitle
@onready var _fleet_label: Label = $Strip/Row/Info/StatsRow/FleetPair/FleetValue
@onready var _quest_title: Label = $Strip/Row/Quest/QuestTitle
@onready var _quest_label: Label = $Strip/Row/Quest/QuestText
@onready var _nav: HBoxContainer = $Strip/Row/Nav
@onready var _nav_divider: ColorRect = $Strip/Row/Divider2
@onready var _action_template: Button = $Strip/Row/Nav/ActionTemplate
@onready var _heading_template: Label = $Strip/Row/Nav/HeadingTemplate
@onready var _divider_template: ColorRect = $Strip/Row/Nav/DividerTemplate
@onready var toast: Label = $Toast

var _state: UniverseState
var _calendar_stamp := ""
var _action_serial := 0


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
	if _location_label.text != location:
		_location_label.text = location
	var ship_name := String(state.active_ship_info().get("name", "战机"))
	if _ship_label.text != ship_name:
		_ship_label.text = ship_name
	_refresh_calendar()
	var credits_text := str(state.credits)
	if _credits_label.text != credits_text:
		_credits_label.text = credits_text
	var cargo_text := "%d / %d" % [state.used_cargo(), state.cargo_capacity()]
	if _cargo_label.text != cargo_text:
		_cargo_label.text = cargo_text
	var fleet_text := str(state.recruited_wingmates.size())
	if _fleet_label.text != fleet_text:
		_fleet_label.text = fleet_text
	var quest_text := state.active_quest_summary()
	if _quest_label.text != quest_text:
		_quest_label.text = quest_text
		_quest_label.tooltip_text = quest_text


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
	var heading := _heading_template.duplicate() as Label
	heading.name = "TravelHeading"
	heading.visible = true
	heading.text = "瞬移"
	_nav.add_child(heading)


func add_divider() -> void:
	var line := _divider_template.duplicate() as ColorRect
	line.name = "NavDivider"
	line.visible = true
	_nav.add_child(line)


## 结算等场景隐藏右侧操作区时，连它前面的分隔线一起收起，避免留下孤线。
func set_nav_visible(show_nav: bool) -> void:
	_nav.visible = show_nav
	_nav_divider.visible = show_nav


func add_action(label: String, cb: Callable) -> Button:
	var btn := _action_template.duplicate() as Button
	_action_serial += 1
	btn.name = "Action%d" % _action_serial
	btn.visible = true
	btn.text = label
	btn.pressed.connect(cb)
	_nav.add_child(btn)
	return btn
