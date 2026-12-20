class_name InfluencePie
extends Control

signal sample_changed(entry: Dictionary)
signal selection_changed(id: StringName)

const EMPTY_COLOR := Color("#52636d")
const RADIUS_LIMIT := 110.0
const TITLE_HEIGHT := 34.0
const LEGEND_ROW_HEIGHT := 24.0
const LEGEND_GAP := 24.0

var entries: Array[Dictionary] = []
var selected := -1
var hovered := -1
var _selected_id: StringName = &""
var _active := -1
var equity_mode := false
var funds_mode := false
var _total := 0.0
var _center := Vector2.ZERO
var _radius := 0.0
var _explode := 0.0:
	set(value):
		_explode = value
		queue_redraw()
var _tween: Tween

func _ready() -> void:
	resized.connect(_layout_metrics)
	focus_entered.connect(queue_redraw)
	focus_exited.connect(queue_redraw)
	mouse_exited.connect(_mouse_exited)
	_layout_metrics()

func bind(source: Array[Dictionary], preferred_id: StringName = &"") -> void:
	entries.clear()
	entries.append_array(source)
	_total = 0
	for entry in entries:
		_total += float(entry.get("value",0))
	if _selected_id.is_empty() and not preferred_id.is_empty():
		_selected_id = preferred_id
	selected = -1
	if not _selected_id.is_empty():
		for i in entries.size():
			if StringName(entries[i].get("id",&"")) == _selected_id:
				selected = i
				break
	if selected < 0:
		_selected_id = &""
	hovered = -1
	_active = selected
	if _tween:
		_tween.kill()
		_tween = null
	_explode = 1.0 if _active >= 0 else 0.0
	custom_minimum_size.y = _preferred_height()
	_layout_metrics()
	queue_redraw()
	_emit_selection()

func _preferred_height() -> float:
	return TITLE_HEIGHT + RADIUS_LIMIT * 2.0 + LEGEND_GAP + maxi(1,entries.size()) * LEGEND_ROW_HEIGHT + 8.0

func _layout_metrics() -> void:
	var legend_height := entries.size() * LEGEND_ROW_HEIGHT
	var by_height := (size.y - TITLE_HEIGHT - LEGEND_GAP - legend_height) * 0.5
	_radius = maxf(0.0,minf(RADIUS_LIMIT,minf(size.x * 0.30,by_height)))
	_center = Vector2(size.x * 0.5,TITLE_HEIGHT + _radius)
	queue_redraw()

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		_set_hover(_hit_test(event.position))
	elif event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		grab_focus()
		var index := _hit_test(event.position)
		_select(index)
		accept_event()
	elif event.is_action_pressed("ui_left") or event.is_action_pressed("ui_right"):
		if entries.is_empty():
			return
		var step := -1 if event.is_action_pressed("ui_left") else 1
		var index := selected
		if index < 0:
			index = 0 if step > 0 else entries.size() - 1
		else:
			index = (index + step + entries.size()) % entries.size()
		hovered = -1
		_select(index)
		accept_event()

func _select(index: int) -> void:
	selected = clampi(index,-1,entries.size()-1) if not entries.is_empty() else -1
	_selected_id = StringName(entries[selected].get("id",&"")) if selected >= 0 else &""
	selection_changed.emit(_selected_id)
	_set_active(selected)

func _set_hover(index: int) -> void:
	if index == hovered:
		return
	hovered = index
	_set_active(hovered if hovered >= 0 else selected)

func _set_active(index: int) -> void:
	if index == _active:
		_emit_selection()
		return
	_active = index
	_emit_selection()
	if _tween:
		_tween.kill()
	if _active < 0:
		_explode = 0.0
		return
	_explode = 0.35
	_tween = create_tween()
	_tween.tween_property(self,"_explode",1.0,0.16).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)

func _mouse_exited() -> void:
	_set_hover(-1)

func _emit_selection() -> void:
	sample_changed.emit(entries[_active] if _active >= 0 and _active < entries.size() else {})

func _hit_test(point: Vector2) -> int:
	if _total <= 0 or entries.is_empty():
		return -1
	var delta := point - _center
	if delta.length() > _radius + 8.0 or delta.length() < 6.0:
		return -1
	var angle := fposmod(delta.angle() + PI * 0.5,TAU)
	var walked := 0.0
	for i in entries.size():
		var sweep := TAU * float(entries[i].get("value",0)) / float(_total)
		if angle >= walked and angle < walked + sweep:
			return i
		walked += sweep
	return -1

func _draw() -> void:
	var font := get_theme_default_font()
	var heading := "收入构成" if funds_mode else "股权构成" if equity_mode else "影响力构成"
	var empty_text := "暂无收入" if funds_mode else "暂无股权" if equity_mode else "暂无影响力"
	draw_string(font,Vector2(2,21),heading,HORIZONTAL_ALIGNMENT_LEFT,-1,20,Color("#e7d7ad"))
	if _total <= 0 or entries.is_empty():
		draw_arc(_center,_radius,0.0,TAU,48,EMPTY_COLOR,2.0)
		draw_string(font,Vector2(_center.x-52,_center.y+5),empty_text,HORIZONTAL_ALIGNMENT_CENTER,104,16,Color("#82aab4"))
		if has_focus(): draw_rect(Rect2(Vector2.ZERO,size),Color("#7ad7c6"),false,2.0)
		return
	var start := -PI * 0.5
	for i in entries.size():
		var entry: Dictionary = entries[i]
		var sweep := TAU * float(entry.get("value",0)) / float(_total)
		var end := start + sweep
		var active := i == _active
		var center := _center
		if active:
			center += Vector2.from_angle((start + end) * 0.5) * (6.0 * _explode)
		var points := PackedVector2Array([center])
		var steps := maxi(2,ceili(sweep / 0.08))
		for step in steps + 1:
			points.append(center + Vector2.from_angle(lerpf(start,end,float(step) / steps)) * _radius)
		points.append(center)
		var color: Color = entry.get("color",EMPTY_COLOR)
		draw_colored_polygon(points,color.lightened(0.12) if active else color)
		draw_polyline(points,Color("#172a32"),1.0)
		if active:
			draw_polyline(points,Color("#f4ead0"),2.0)
		start = end
	var line_y := _center.y + _radius + LEGEND_GAP
	for i in entries.size():
		var entry: Dictionary = entries[i]
		var active := i == _active
		if active:
			draw_rect(Rect2(0,line_y - 18.0,size.x,24.0),Color(1,1,1,0.07))
		draw_rect(Rect2(2,line_y - 11.0,10.0,10.0),entry.get("color",EMPTY_COLOR))
		if bool(entry.get("holder",false)):
			draw_rect(Rect2(1,line_y - 12.0,12.0,12.0),Color("#f4ead0"),false,1.0)
		var label := "%s  %d  ·  %.1f%%" % [
			String(entry.get("label",entry.get("id",""))),
			int(entry.get("value",0)),
			100.0 * float(entry.get("value",0)) / float(_total),
		]
		if equity_mode:
			label = "%.2f%%   %s" % [100.0 * float(entry.value) / _total,entry.label]
		elif funds_mode:
			label = "%s  %s  ·  %.1f%%" % [
				String(entry.get("label", entry.get("id", ""))),
				TabletReceipt.credits(int(entry.get("value", 0))),
				100.0 * float(entry.get("value", 0)) / float(_total),
			]
		draw_string(font,Vector2(20,line_y),_fit_text(font,label,maxf(0.0,size.x - 24.0),18),
			HORIZONTAL_ALIGNMENT_LEFT,-1,18,Color("#dfe8e6"))
		line_y += LEGEND_ROW_HEIGHT
	if has_focus():
		draw_rect(Rect2(Vector2.ZERO,size),Color("#7ad7c6"),false,2.0)

func _fit_text(font: Font, text: String, width: float, font_size: int) -> String:
	if font.get_string_size(text,HORIZONTAL_ALIGNMENT_LEFT,-1,font_size).x <= width:
		return text
	var clipped := text
	while clipped.length() > 3 and font.get_string_size(clipped + "...",HORIZONTAL_ALIGNMENT_LEFT,-1,font_size).x > width:
		clipped = clipped.left(clipped.length() - 1)
	return clipped + "..."
