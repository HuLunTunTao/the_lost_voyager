class_name NotificationHud
extends CanvasLayer

## 最多三张同时可见；只有最上面一张走倒计时，下面的等到轮到自己才开始。
signal item_opened
signal item_presented(style: int)

enum Style { NEUTRAL, TRACK, CONTROL, URGENT, FINANCE, SOCIAL }
const OPEN_ACTION: StringName = &"open_notification"
const DISMISS_ACTION: StringName = &"dismiss_notification"
const MAX_VISIBLE := 3
const MAX_QUEUED := 8
const REVEAL_SECONDS := 0.22
const EXIT_SECONDS := 0.16
const TITLE_SIZE := 24
const HINT_SIZE := 20
const TAG_SIZE := 24
const ACCENTS := [
	Color("#bed2ce"), Color("#77cbf0"), Color("#ffd180"),
	Color("#ff9075"), Color("#89d9a1"), Color("#d2a5e9"),
]
const CATEGORY := ["频道", "航行", "系统", "警报", "交易", "联络"]
const Look := preload("res://scripts/ui/component/tablet/notification/notification_look.gd")
const STYLE_TYPES := [&"system", &"starmap", &"system", &"alert", &"trade", &"contacts"]
const DEFAULT_ICON := preload("res://resource/ui/tablet/aviation_icons/mail.svg")


## 克隆卡片只查找一次节点。外部主题变化使缓存失效，卡片自身覆写样式不反复失效。
class CardParts:
	var title: Label
	var hint: Label
	var key: Label
	var close: Label
	var tag: Label
	var icon: TextureRect
	var progress: ProgressBar
	var row: HBoxContainer
	var body: VBoxContainer
	var headline: HBoxContainer
	var text_box: VBoxContainer
	var paint_key: Array
	var painted_serial := -1
	var theme_dirty := true
	var painting := false

	func _init(card: PanelContainer) -> void:
		title = card.find_child("Title", true, false) as Label
		hint = card.find_child("Hint", true, false) as Label
		key = card.find_child("Action", true, false) as Label
		close = card.find_child("Close", true, false) as Label
		tag = card.find_child("Category", true, false) as Label
		icon = card.find_child("Icon", true, false) as TextureRect
		progress = card.find_child("Countdown", true, false) as ProgressBar
		row = icon.get_parent() as HBoxContainer
		body = row.get_parent() as VBoxContainer
		headline = tag.get_parent() as HBoxContainer
		text_box = headline.get_parent() as VBoxContainer
		for control: Control in [card, title, hint, key, close, tag, icon, progress, row, body, headline, text_box]:
			control.theme_changed.connect(invalidate_theme)

	func invalidate_theme() -> void:
		if not painting:
			theme_dirty = true

@onready var _reveal: Control = $Root/Reveal
@onready var _panel: PanelContainer = $Root/Panel
@onready var _title: Label = %Title
@onready var _hint: Label = %Hint
@onready var _key: Label = %Action
@onready var _tag: Label = %Category
@onready var _icon: TextureRect = %Icon
@onready var _progress: ProgressBar = %Countdown

var _template: PanelContainer
var _stack: VBoxContainer
var _openness := 0.0
var _plate: Callable
var _show_prompts := false
var _cards: Array[PanelContainer] = []
var _parts: Dictionary[PanelContainer, CardParts] = {}
var _visible: Array[Dictionary] = []
var _queue: Array[Dictionary] = []
var _layout_provider: Callable
var _can_route: Callable
var _route: Callable
var _serial := 0
var _last_usec: int = 0
var _mouse_claimed := false
var _held_bindings := {}


func configure(layout_provider: Callable, can_route: Callable, route: Callable) -> void:
	_layout_provider = layout_provider
	_can_route = can_route
	_route = route


func _ready() -> void:
	_template = _panel
	_parts[_template] = CardParts.new(_template)
	_template.hide()
	_stack = VBoxContainer.new()
	_stack.name = "Stack"
	_stack.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_stack.add_theme_constant_override("separation", 8)
	_reveal.add_child(_stack)
	_last_usec = Time.get_ticks_usec()
	get_window().focus_exited.connect(_reset_inputs)
	SafeArea.safe_rect_changed.connect(_on_safe_rect_changed)


func _on_safe_rect_changed(_rect: Rect2) -> void:
	if not _visible.is_empty():
		# 平板的通知槽由容器排版，等新尺寸生效再读取。
		_layout_cards.call_deferred()


func _reset_inputs() -> void:
	_mouse_claimed = false
	_held_bindings.clear()


func push(
	title: String,
	hint: String = "",
	duration: float = 2.8,
	style: int = Style.NEUTRAL,
	replace: bool = true,
	target: TabletOpenRequest = null,
	icon: Texture2D = null,
	still_applies: Callable = Callable(),
	message_row: Dictionary = {},
) -> void:
	var item := _item(title, hint, duration, style, target, icon, still_applies)
	_serial += 1
	item.serial = _serial
	item.message_row = message_row
	var kind: StringName = message_row.get("kind", target.app if target else STYLE_TYPES[item.style])
	item.kind = kind
	item.tint = Look.color(kind)
	if replace:
		if _visible.is_empty():
			_visible.append(item)
		else:
			_visible[0] = item
		_refresh()
		return
	if _visible.size() < MAX_VISIBLE:
		if not _visible.is_empty():
			item.elapsed = 0.11
		_visible.append(item)
		_refresh()
		return
	if _queue.size() >= MAX_QUEUED:
		_queue.pop_front()
	_queue.append(item)
	_layout_cards()


func current_title() -> String:
	return _title.text if _title else ""


func is_showing() -> bool:
	return is_instance_valid(_panel) and _panel != _template and _panel.visible and _panel.modulate.a > 0.01


func _reset_reveal() -> void:
	if _plate.is_valid():
		_plate.call(0.0, Color.WHITE, null, 0)
	_plate = Callable()
	_openness = 0.0
	_reveal.size.x = 0.0


func clear() -> void:
	_reset_reveal()
	_queue.clear()
	_visible.clear()
	_drop_cards()
	_bind(_template)
	_template.hide()


func _item(
	title: String,
	hint: String,
	duration: float,
	style: int,
	target: TabletOpenRequest,
	icon: Texture2D,
	still_applies: Callable,
) -> Dictionary:
	var seconds := maxf(0.0, duration)
	return {
		"title": title,
		"hint": hint,
		"duration": seconds,
		"remaining": seconds,
		"elapsed": 0.0,
		"seen": false,
		"dismissing": false,
		"style": clampi(style, 0, ACCENTS.size() - 1),
		"target": target,
		"icon": icon,
		"still_applies": still_applies,
	}


func _refresh() -> void:
	_ensure_cards()
	_layout_cards()


func _ensure_cards() -> void:
	while _cards.size() < _visible.size():
		var card: PanelContainer = _template.duplicate() as PanelContainer
		card.mouse_filter = Control.MOUSE_FILTER_STOP
		var parts := CardParts.new(card)
		parts.body.alignment = BoxContainer.ALIGNMENT_CENTER
		_stack.add_child(card)
		_parts[card] = parts
		_cards.append(card)
	while _cards.size() > _visible.size():
		var extra: PanelContainer = _cards.pop_back()
		_parts.erase(extra)
		extra.hide()
		extra.queue_free()
	if _cards.is_empty():
		_bind(_template)
	else:
		_bind(_cards[0])


func _drop_cards() -> void:
	for card in _cards:
		_parts.erase(card)
		card.hide()
		card.queue_free()
	_cards.clear()


func _bind(card: PanelContainer) -> void:
	_panel = card
	var parts := _parts[card]
	_title = parts.title
	_hint = parts.hint
	_key = parts.key
	_tag = parts.tag
	_icon = parts.icon
	_progress = parts.progress


## 替换会写入队首，排队会追加到末尾，按到达顺序挑选。只收起旧浮层，不动消息中心。
func _keep_latest() -> void:
	if _visible.size() <= 1 and _queue.is_empty(): return
	var latest: Dictionary = _visible[0]
	for item in _visible + _queue:
		if item.serial > latest.serial and _valid(item):
			latest = item
	_queue.clear()
	_visible.clear()
	if not latest.seen:
		latest.elapsed = 0.0
	_visible.append(latest)
	_ensure_cards()


func _layout_cards() -> bool:
	var safe := SafeArea.rect_for(get_viewport())
	var region := safe.grow_individual(-16.0, -108.0, -16.0, -16.0)
	var compact := false
	var placement: Dictionary = {}
	if _layout_provider.is_valid():
		placement = _layout_provider.call()
		region = placement.get("region", Rect2())
		compact = bool(placement.get("compact", false))
	region = region.intersection(safe) if region.has_area() else Rect2()
	_reveal.clip_contents = compact
	if compact:
		_keep_latest()
		_plate = placement.plate
		var button: Button = placement.button
		var hovered := get_viewport().gui_get_hovered_control() == _panel
		_show_prompts = button.has_focus() if InputPrompt.last_device == InputPrompt.Device.JOY else hovered or button.is_hovered()
	elif _plate.is_valid():
		_reset_reveal()
	var max_width := 640.0
	if placement.has("max_width"):
		max_width = float(placement.max_width)
	max_width = minf(region.size.x, max_width)
	var align_left: bool = str(placement.get("align", "right")) == "left"
	var shown := 0
	var used := 0.0
	var stack_width := 0.0
	for i in _cards.size():
		var card := _cards[i]
		var item: Dictionary = _visible[i]
		var width := max_width
		_update_paint(card, item, i == 0, compact, width)
		# 使用内容本身的最小尺寸，不读上一帧分配的 custom_minimum_size。
		var minimum := card.get_minimum_size()
		var height := region.size.y if compact else minimum.y
		var fits := (
			width >= 160.0 and width + 0.5 >= minimum.x and height + 0.5 >= minimum.y
			and used + height <= region.size.y + 0.5
		)
		if not fits and shown == 0:
			_reset_reveal()
			card.hide()
			_stack.hide()
			return false
		if not fits:
			card.hide()
			continue
		var assigned := Vector2(width, height)
		card.custom_minimum_size = assigned
		card.size = assigned
		card.show()
		if not compact:
			card.modulate.a = 1.0 if i > 0 else minf(1.0, float(item.elapsed) / 0.11)
		card.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN if align_left else Control.SIZE_SHRINK_END
		stack_width = maxf(stack_width, width)
		used += height + 8.0
		shown += 1
	if shown == 0:
		_reset_reveal()
		_stack.hide()
		return false
	var x := region.position.x if align_left else region.end.x - stack_width
	_reveal.position = Vector2(x, region.position.y)
	_reveal.size = Vector2(_reveal.size.x if compact else stack_width, region.size.y)
	_stack.size = Vector2(stack_width, maxf(0.0, used))
	_stack.show()
	return true


## 只裁剪显示区域，文字和进度条始终按完整宽度排版。换消息时沿用当前展开度。
func _update_reveal(item: Dictionary, delta: float) -> void:
	var closing := bool(item.dismissing) or (float(item.duration) > 0.0 and float(item.remaining) <= 0.0)
	if closing:
		_openness = move_toward(_openness, 0.0, delta / EXIT_SECONDS)
	else:
		_openness = move_toward(_openness, 1.0, delta / REVEAL_SECONDS)
	_reveal.size.x = roundf(_stack.size.x * smoothstep(0.0, 1.0, _openness))
	_panel.modulate.a = smoothstep(0.48, 0.96, _openness)
	_title.modulate.a = smoothstep(0.0, 0.12, float(item.elapsed))
	if _plate.is_valid():
		var tint: Color = item.tint
		var pulse := 1.0 - smoothstep(0.0, 0.35, float(item.elapsed))
		_plate.call(_reveal.size.x, tint.lightened(0.42 * pulse), Look.icon(item.kind), item.message_row.get("id", 0))


func _update_paint(card: PanelContainer, item: Dictionary, active: bool, compact: bool, width: float) -> void:
	var parts := _parts[card]
	var actionable := active and _actionable(item) and (not compact or _show_prompts)
	var closing := compact and (bool(item.dismissing) or (float(item.duration) > 0.0 and float(item.remaining) <= 0.0))
	var open_text := ""
	var dismiss_text := ""
	# 收回时锁定这一条卡片的原提示，焦点/输入变化不能使正在消失的排版跳动。
	if closing and parts.painted_serial == item.serial:
		actionable = parts.key.visible
		open_text = parts.key.text if actionable else ""
		dismiss_text = parts.close.text if active else ""
	else:
		if actionable:
			var prompt := InputPrompt.action_label(OPEN_ACTION)
			open_text = "点击打开" if prompt.is_empty() else "[%s] 打开" % prompt
		if active:
			var prompt := InputPrompt.action_label(DISMISS_ACTION)
			dismiss_text = "关闭" if prompt.is_empty() else "[%s] 关闭" % prompt
			if compact:
				dismiss_text = "[%s] ×" % prompt if _show_prompts and not prompt.is_empty() else "×"
	var paint_key := [item.serial, item.title, item.hint, item.style, item.tint, item.icon,
		item.duration, active, compact, width, InputPrompt.last_device, actionable, open_text, dismiss_text]
	if not parts.theme_dirty and parts.paint_key == paint_key:
		return
	parts.paint_key = paint_key
	parts.painted_serial = int(item.serial)
	parts.theme_dirty = false
	parts.painting = true
	_paint(card, parts, item, active, compact, width, actionable, open_text, dismiss_text)
	parts.painting = false


func _paint(card: PanelContainer, parts: CardParts, item: Dictionary, active: bool, compact: bool,
		width: float, actionable: bool, open_text: String, dismiss_text: String) -> void:
	var title := parts.title
	var hint := parts.hint
	var key := parts.key
	var close := parts.close
	var tag := parts.tag
	var icon := parts.icon
	var progress := parts.progress
	key.visible = actionable
	if actionable:
		key.text = open_text
	close.visible = active
	if active:
		close.text = dismiss_text
	close.custom_minimum_size.x = 40.0 if compact else 0.0
	close.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	tag.text = CATEGORY[int(item.style)]
	var tag_size := HINT_SIZE if compact else TAG_SIZE
	var title_size := HINT_SIZE if compact else TITLE_SIZE
	key.add_theme_font_size_override("font_size", HINT_SIZE)
	icon.visible = not compact
	icon.texture = item.icon if item.icon else DEFAULT_ICON
	progress.visible = active and float(item.duration) > 0.0
	progress.custom_minimum_size.y = 2.0 if compact else 3.0
	parts.row.size_flags_vertical = Control.SIZE_EXPAND_FILL if compact else Control.SIZE_FILL
	parts.body.add_theme_constant_override("separation", 0 if compact else 4)
	if progress.visible:
		# 重排同步条带的外观；只有实际计时推进才发 value_changed。
		progress.set_value_no_signal(clampf(float(item.remaining) / float(item.duration), 0.0, 1.0))
	_style(card, item.tint if compact else ACCENTS[int(item.style)], title, tag, key, progress, compact)
	close.add_theme_color_override("font_color", Color("#a0bdbb") if compact else ACCENTS[int(item.style)])
	# 从当下主题和容器拿实际边距。固定近似值会让窄区域里卡片宽过所分配的空间。
	var occupied := card.get_theme_stylebox("panel").get_minimum_size().x
	var gap := parts.row.get_theme_constant("separation")
	for sibling: Control in [icon, key, close]:
		if sibling.visible:
			occupied += sibling.get_combined_minimum_size().x + gap
	var column := maxf(120.0, width - occupied)
	parts.headline.alignment = BoxContainer.ALIGNMENT_CENTER
	var tag_width := tag.get_theme_font("font").get_string_size(tag.text, HORIZONTAL_ALIGNMENT_LEFT, -1, tag_size).x
	var title_width := maxf(80.0, column - tag_width - parts.headline.get_theme_constant("separation"))
	var line_h := tag.get_theme_font("font").get_height(title_size) + (2.0 if compact else 6.0)
	var title_text := str(item.title)
	var hint_text := str(item.hint)
	if compact and not hint_text.is_empty():
		title_text = "%s    %s" % [title_text, hint_text]
		hint_text = ""
	_fit_label(tag, tag.text, tag_width, tag_size, 1)
	_fit_label(title, title_text, title_width, title_size, 1)
	tag.visible = not compact
	tag.custom_minimum_size.y = line_h
	title.custom_minimum_size.y = line_h
	title.modulate.a = 1.0
	parts.text_box.alignment = BoxContainer.ALIGNMENT_CENTER
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL if compact else Control.SIZE_FILL
	if compact:
		title.custom_minimum_size.x = 0
		title.autowrap_mode = TextServer.AUTOWRAP_OFF
		title.clip_text = true
		title.text = title_text.replace("\n", " ")
	tag.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	tag.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	title.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_fit_label(hint, hint_text, column, HINT_SIZE, 1)
	card.accessibility_name = title.text
	card.accessibility_description = hint.text + (" · " + key.text if key.visible else "")


func _fit_label(label: Label, text: String, width: float, font_size: int, max_lines: int) -> void:
	label.clip_text = false
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.add_theme_font_size_override("font_size", font_size)
	label.max_lines_visible = max_lines
	label.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	label.visible = not text.is_empty()
	if text.is_empty():
		label.text = ""
		label.custom_minimum_size = Vector2.ZERO
		return
	label.text = text
	var font := label.get_theme_font("font")
	var measured := font.get_multiline_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, width, font_size)
	var line := font.get_height(font_size)
	var lines := clampi(int(ceil(measured.y / maxf(line, 1.0))), 1, max_lines)
	label.custom_minimum_size = Vector2(width, line * lines + 6.0)


func _valid(item: Dictionary) -> bool:
	if item.message_row.get("read", false): return false
	var condition: Callable = item.still_applies
	return not condition.is_valid() or condition.call() == true


func _actionable(item: Dictionary) -> bool:
	return (
		not item.dismissing and _valid(item) and item.target != null
		and (float(item.duration) == 0.0 or float(item.remaining) > 0.0)
		and _can_route.is_valid() and _can_route.call(item.target) == true
	)


func _process(_delta: float) -> void:
	var tick := Time.get_ticks_usec()
	var real_delta := maxf(0.0, (tick - _last_usec) * 0.000001)
	_last_usec = tick
	if _visible.is_empty():
		return
	var removed := false
	var index := 0
	while index < _visible.size():
		if not _valid(_visible[index]):
			_visible.remove_at(index)
			removed = true
			continue
		index += 1
	if removed:
		_pull_queue()
		_refresh()
	if _visible.is_empty():
		clear()
		return
	if not _layout_cards():
		return
	for i in _visible.size():
		if i >= _cards.size() or not _cards[i].visible:
			continue
		var shown: Dictionary = _visible[i]
		if bool(shown.seen):
			continue
		shown.seen = true
		_visible[i] = shown
		item_presented.emit(int(shown.style))
	var top: Dictionary = _visible[0]
	top.elapsed = float(top.elapsed) + real_delta
	if float(top.duration) > 0.0:
		top.remaining = float(top.remaining) - real_delta
		_progress.value = clampf(float(top.remaining) / float(top.duration), 0.0, 1.0)
	if _reveal.clip_contents:
		_update_reveal(top, real_delta)
		if _openness > 0.0 or (not top.dismissing and float(top.duration) == 0.0): return
	else:
		_panel.modulate.a = minf(1.0, float(top.elapsed) / 0.11)
		if not top.dismissing and (float(top.duration) == 0.0 or float(top.remaining) >= 0.0):
			return
		if not top.dismissing and float(top.remaining) > -EXIT_SECONDS:
			_panel.modulate.a = 1.0 + float(top.remaining) / EXIT_SECONDS
			return
	_visible.remove_at(0)
	_pull_queue()
	_refresh()


func _pull_queue() -> void:
	while _visible.size() < MAX_VISIBLE and not _queue.is_empty():
		var next: Dictionary = _queue.pop_front()
		if _valid(next):
			if not _visible.is_empty():
				next.elapsed = 0.11
			_visible.append(next)


func _dismiss() -> void:
	if _visible.is_empty() or not is_showing() or _typing():
		return
	if _reveal.clip_contents:
		_visible[0].dismissing = true
		return
	_visible.remove_at(0)
	_pull_queue()
	_refresh()


func _typing() -> bool:
	var focus := get_viewport().gui_get_focus_owner()
	return focus is LineEdit or focus is TextEdit


func _close_hit(point: Vector2) -> bool:
	if not is_showing():
		return false
	var close := _parts[_panel].close
	return close != null and close.visible and close.get_global_rect().has_point(point)


func _activate() -> bool:
	if _visible.is_empty() or not is_showing() or not _route.is_valid():
		return false
	var top: Dictionary = _visible[0]
	if not _actionable(top):
		return false
	if _route.call(top.target, top.message_row) != true:
		return false
	_visible.remove_at(0)
	_pull_queue()
	_refresh()
	item_opened.emit()
	return true


func _input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_mouse_claimed = false
			if not SafeArea.rect_for(get_viewport()).has_point(event.position):
				return
			if not _reveal.get_global_rect().has_point(event.position):
				return
			if _close_hit(event.position):
				_mouse_claimed = true
				get_viewport().set_input_as_handled()
				PlayerInputService.note_input(event)
				_dismiss()
			elif is_showing() and _panel.get_global_rect().has_point(event.position) and not _visible.is_empty() and _actionable(_visible[0]):
				_mouse_claimed = true
				get_viewport().set_input_as_handled()
				PlayerInputService.note_input(event)
				_activate()
		elif _mouse_claimed:
			_mouse_claimed = false
			get_viewport().set_input_as_handled()
	elif event is InputEventKey or event is InputEventJoypadButton:
		var signature := ""
		if event is InputEventKey:
			signature = "k/%d" % (event.physical_keycode if event.physical_keycode != KEY_NONE else event.keycode)
		else:
			signature = "j/%d/%d" % [event.device, event.button_index]
		if _held_bindings.has(signature):
			if not event.is_pressed():
				_held_bindings.erase(signature)
			get_viewport().set_input_as_handled()
			return
		if event.is_action_pressed(DISMISS_ACTION, false, true) and is_showing() and not _typing():
			_held_bindings[signature] = true
			get_viewport().set_input_as_handled()
			PlayerInputService.note_input(event)
			_dismiss()
		elif event.is_action_pressed(OPEN_ACTION, false, true) and is_showing() and not _visible.is_empty() and _actionable(_visible[0]):
			_held_bindings[signature] = true
			get_viewport().set_input_as_handled()
			PlayerInputService.note_input(event)
			_activate()


func _style(card: PanelContainer, tint: Color, title: Label, tag: Label, key: Label, progress: ProgressBar, compact: bool) -> void:
	var body := _template.get_theme_stylebox("panel").duplicate() as StyleBoxFlat
	if compact:
		body.bg_color = Color.TRANSPARENT
		body.set_border_width_all(0)
		body.content_margin_left = 18.0
		body.content_margin_right = 10.0
		body.content_margin_top = 6.0
		body.content_margin_bottom = 4.0
	body.border_color = tint.darkened(0.42)
	card.add_theme_stylebox_override("panel", body)
	var fill := StyleBoxFlat.new()
	fill.bg_color = tint
	progress.add_theme_stylebox_override("fill", fill)
	tag.add_theme_color_override("font_color", tint)
	key.add_theme_color_override("font_color", tint)
	title.add_theme_color_override("font_color", Color("#e0eeeb") if compact else tint.lightened(0.22))
