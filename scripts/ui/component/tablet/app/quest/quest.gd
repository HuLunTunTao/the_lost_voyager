extends HBoxContainer

signal navigate(request: TabletOpenRequest)

const ROW := preload("res://scene/ui/component/tablet/app/quest/row.tscn")
const _GROUPS: Array[int] = [
	RpgQuestState.Status.READY_TO_TURN_IN,
	RpgQuestState.Status.ACTIVE,
	RpgQuestState.Status.COMPLETED,
]
const _READY := Color(0.94, 0.73, 0.41, 1)
const _ACTIVE := Color(0.57, 0.8, 0.69, 1)
const _DONE := Color(0.53, 0.68, 0.69, 1)

var _state: UniverseState
var selected := ""
var _ratio := 0.0
var _booted := false
var _detail_motion: Tween
var _bar_motion: Tween
var _selected_style: StyleBoxFlat


func _ready() -> void:
	%Giver.pressed.connect(_open_giver)
	if _state == null:
		return
	refresh()


func refresh() -> void:
	if _state == null:
		return
	_rebuild_rows()
	_reveal(false)


func open_quest(id: String) -> void:
	if _state == null or id.is_empty():
		return
	var quest := _state.quest_for(StringName(id))
	if quest == null or quest.status == RpgQuestState.Status.AVAILABLE:
		return
	var changed := selected != id
	selected = id
	_rebuild_rows()
	_reveal(changed)
	_show_selected()


func _rebuild_rows() -> void:
	var rows := $List/Scroll/Rows
	var focus := get_viewport().gui_get_focus_owner() if is_inside_tree() else null
	var focused := String(focus.get_meta("quest_id")) if focus != null and focus.has_meta("quest_id") else ""
	for child in rows.get_children():
		rows.remove_child(child)
		child.queue_free()
	var quests := _collect()
	_ensure_selection(quests)
	var open_count := 0
	var ready := 0
	for status in _GROUPS:
		var group: Array[RpgQuestState] = []
		for quest in quests:
			if quest.status == status:
				group.append(quest)
		if group.is_empty():
			continue
		rows.add_child(_heading(_status_name(status), _tint(status)))
		for quest in group:
			rows.add_child(_row(quest))
			if quest.status != RpgQuestState.Status.COMPLETED:
				open_count += 1
			if quest.status == RpgQuestState.Status.READY_TO_TURN_IN:
				ready += 1
	$List/Empty.visible = quests.is_empty()
	$List/Scroll.visible = not quests.is_empty()
	var count := $List/Header/Count as Label
	if open_count == 0:
		count.text = "没有未结的委托"
		count.modulate = _DONE
	else:
		count.text = "%d 项未结" % open_count
		count.modulate = _READY if ready > 0 else _ACTIVE
	_mark_rows()
	if focused != "" and focused == selected:
		var button := rows.get_node_or_null("Quest_" + focused) as Control
		if button:
			button.grab_focus()


func _reveal(switch: bool) -> void:
	var quest := _current()
	var sheet := $DetailHost/Sheet
	var has := quest != null
	sheet.get_node("Placeholder").visible = not has
	sheet.get_node("Content").visible = has
	if has:
		_fill(quest)
	_motion(switch)
	_animate_bar(0.0 if switch else _ratio, _portion(quest) if has else 0.0)
	if has and switch:
		_show_selected()


func _collect() -> Array[RpgQuestState]:
	var found: Array[RpgQuestState] = []
	for quest_id in _state.quests:
		var quest := _state.quest_for(quest_id)
		if quest != null and quest.status != RpgQuestState.Status.AVAILABLE:
			found.append(quest)
	return found


func _ensure_selection(quests: Array[RpgQuestState]) -> void:
	for quest in quests:
		if String(quest.quest_id) == selected:
			return
	selected = ""
	for status in _GROUPS:
		for quest in quests:
			if quest.status == status:
				selected = String(quest.quest_id)
				return


func _current() -> RpgQuestState:
	if selected.is_empty() or _state == null:
		return null
	var quest := _state.quest_for(StringName(selected))
	if quest == null or quest.status == RpgQuestState.Status.AVAILABLE:
		return null
	return quest


func _choose(id: String) -> void:
	if selected == id:
		return
	selected = id
	_mark_rows()
	_reveal(true)


func _row(quest: RpgQuestState) -> Button:
	var button := ROW.instantiate() as Button
	var id := String(quest.quest_id)
	button.name = "Quest_" + id
	button.set_meta("quest_id", id)
	var status := button.get_node("Body/Status") as Label
	status.text = _status_name(quest.status)
	status.add_theme_color_override("font_color", _tint(quest.status))
	button.get_node("Body/Title").text = quest.title
	button.get_node("Body/Progress").text = "%d / %d" % [quest.progress, quest.target]
	button.accessibility_name = "%s，%s，%d / %d" % [
		_status_name(quest.status), quest.title, quest.progress, quest.target
	]
	button.pressed.connect(_choose.bind(id))
	return button


func _heading(text: String, tint: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.add_theme_font_size_override("font_size", 24)
	label.add_theme_color_override("font_color", tint)
	return label


func _fill(quest: RpgQuestState) -> void:
	var content := $DetailHost/Sheet/Content
	var tint := _tint(quest.status)
	var status := content.get_node("Status") as Label
	status.text = _status_name(quest.status)
	status.add_theme_color_override("font_color", tint)
	content.get_node("Title").text = quest.title
	var giver := %Giver as LinkButton
	var person := PersonDirectory.visible_person(_state,String(quest.giver_person_id))
	giver.text = "委托人    " + _giver(quest.giver_person_id)
	giver.disabled = person==null
	giver.tooltip_text = "查看同一人物档案" if person else "尚无可查看的人物档案"
	content.get_node("Body").text = quest.description
	content.get_node("ProgressText").text = "%d / %d" % [quest.progress, quest.target]
	var fill := content.get_node("Track/Fill") as Panel
	var style := fill.get_theme_stylebox("panel") as StyleBoxFlat
	if style:
		style = style.duplicate() as StyleBoxFlat
		style.bg_color = tint
		fill.add_theme_stylebox_override("panel", style)
	content.get_node("Reward").text = "%d 信用点" % quest.reward_credits
	var note := content.get_node("Note") as Label
	note.text = quest.reward_note
	note.visible = not quest.reward_note.is_empty()
	content.get_node("Next").text = _next(quest)


func _mark_rows() -> void:
	for child in $List/Scroll/Rows.get_children():
		if not child is Button:
			continue
		var on := String(child.get_meta("quest_id")) == selected
		if on:
			child.add_theme_stylebox_override("normal", _selected_box())
			child.add_theme_stylebox_override("hover", _selected_box())
		else:
			child.remove_theme_stylebox_override("normal")
			child.remove_theme_stylebox_override("hover")


func _selected_box() -> StyleBoxFlat:
	if _selected_style == null:
		_selected_style = StyleBoxFlat.new()
		_selected_style.bg_color = Color(0.102, 0.255, 0.298, 1)
		_selected_style.set_corner_radius_all(6)
		_selected_style.border_width_left = 4
		_selected_style.border_color = _READY
	return _selected_style


func _motion(slide: bool) -> void:
	var sheet := $DetailHost/Sheet as Control
	if _detail_motion:
		_detail_motion.kill()
	# 平板把 time_scale 压到 0.2，界面动画跟真实时间。
	if not slide and _booted:
		sheet.modulate.a = 1.0
		sheet.offset_left = 0.0
		sheet.offset_right = 0.0
		return
	var inset := 24.0 if slide else 0.0
	sheet.modulate.a = 0.0 if slide else 0.35
	sheet.offset_left = inset
	sheet.offset_right = inset
	_detail_motion = create_tween().set_ignore_time_scale(true).set_parallel(true)
	_detail_motion.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_detail_motion.tween_property(sheet, "modulate:a", 1.0, 0.2)
	if inset > 0.0:
		_detail_motion.tween_property(sheet, "offset_left", 0.0, 0.22)
		_detail_motion.tween_property(sheet, "offset_right", 0.0, 0.22)
	_booted = true


func _animate_bar(from: float, to: float) -> void:
	if _bar_motion:
		_bar_motion.kill()
	if is_equal_approx(from, to):
		_set_fill(to)
		return
	_set_fill(from)
	_bar_motion = create_tween().set_ignore_time_scale(true)
	_bar_motion.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_bar_motion.tween_method(_set_fill, from, to, 0.36)


func _set_fill(value: float) -> void:
	_ratio = value
	var fill := $DetailHost/Sheet/Content/Track/Fill as Control
	fill.anchor_right = value


func _show_selected() -> void:
	var button := $List/Scroll/Rows.get_node_or_null("Quest_" + selected) as Control
	if button and is_visible_in_tree():
		($List/Scroll as ScrollContainer).ensure_control_visible.call_deferred(button)


func _portion(quest: RpgQuestState) -> float:
	if quest.target <= 0:
		return 0.0
	return clampf(float(quest.progress) / float(quest.target), 0.0, 1.0)


func _status_name(status: RpgQuestState.Status) -> String:
	match status:
		RpgQuestState.Status.READY_TO_TURN_IN:
			return "可交付"
		RpgQuestState.Status.COMPLETED:
			return "已完成"
		_:
			return "进行中"


func _tint(status: RpgQuestState.Status) -> Color:
	match status:
		RpgQuestState.Status.READY_TO_TURN_IN:
			return _READY
		RpgQuestState.Status.COMPLETED:
			return _DONE
		_:
			return _ACTIVE


func _next(quest: RpgQuestState) -> String:
	match quest.status:
		RpgQuestState.Status.READY_TO_TURN_IN:
			return "条件已经凑齐，按委托说明回去交付。"
		RpgQuestState.Status.COMPLETED:
			return "这笔委托已经结清。"
		_:
			return "尚未完成，当前 %d / %d。" % [quest.progress, quest.target]


func _open_giver() -> void:
	var quest := _state.quest_for(StringName(selected))
	if not quest or quest.status==RpgQuestState.Status.AVAILABLE: return
	var person := PersonDirectory.visible_person(_state,String(quest.giver_person_id))
	if person: navigate.emit(TabletOpenRequest.new(&"social",&"link",person.id))


func _giver(id: StringName) -> String:
	return PersonDirectory.title(_state,String(id))
