class_name FiscalChart
extends Control

signal sample_changed(row: Dictionary)
var samples: Array[Dictionary] = []
var selected := -1
var _cycle := 0
var _well: StringName

func bind(history: Array[Dictionary], cycle: int, well: StringName) -> void:
	# 按期填空，不把缺失周期当作实际零成交。
	if cycle == _cycle and _well == well and not samples.is_empty():
		return
	_cycle = cycle
	_well = well
	samples.clear()
	for i in range(cycle - 12, cycle):
		var row: Dictionary = {}
		for entry in history:
			if entry.cycle == i:
				row = entry
				break
		samples.append(row)
	selected = 11
	_update()

func _ready() -> void:
	resized.connect(queue_redraw)
	focus_entered.connect(queue_redraw)
	focus_exited.connect(queue_redraw)

func _update() -> void:
	if selected >= 0 and selected < samples.size():
		sample_changed.emit(samples[selected])
	queue_redraw()

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		grab_focus()
		selected = clampi(floori((event.position.x-36.0)/maxf(1.0,size.x-46.0)*12),0,11)
	elif event.is_action_pressed("ui_left"):
		selected = maxi(0,selected-1)
	elif event.is_action_pressed("ui_right"):
		selected = mini(11,selected+1)
	else:
		return
	_update()
	accept_event()

func _draw() -> void:
	var area := Rect2(Vector2(36,14),Vector2(maxf(12,size.x-46),maxf(32,size.y-44)))
	var font := get_theme_default_font()
	var mx := 1
	for row in samples:
		mx = maxi(mx,int(row.get("gross",0)))
	var line := Color("#2C4650")
	for i in 4:
		var y := area.end.y - area.size.y * i / 3.0
		draw_line(Vector2(area.position.x,y),Vector2(area.end.x,y),line)
	draw_string(font,Vector2(3,area.end.y+3),"0",HORIZONTAL_ALIGNMENT_LEFT,-1,14,Color("#82AAB4"))
	var step := area.size.x/12.0
	for i in 12:
		var row: Dictionary = samples[i] if i < samples.size() else {}
		var x := area.position.x + step * (i+0.14)
		var width := step*0.72
		if i == selected:
			draw_rect(Rect2(x-2,area.position.y,width+4,area.size.y),Color("#23454D"),true)
		if row.is_empty():
			draw_rect(Rect2(x,area.end.y-2,width,2),line)
		else:
			var height := maxf(2,area.size.y*float(row.gross)/mx)
			draw_rect(Rect2(x,area.end.y-height,width,height),Color("#9DE7C4") if i == selected else Color("#4FA091"))
			if i > 0 and not samples[i-1].is_empty() and samples[i-1].rate != row.rate:
				draw_circle(Vector2(x+width*.5,area.position.y+4),4,Color("#EFC47D"))
	if has_focus():
		draw_rect(Rect2(Vector2.ZERO,size),Color("#7AD7C6"),false,2)
	draw_string(font,Vector2(36,size.y-6),GameCalendar.short_label(maxi(0,_cycle-12)),HORIZONTAL_ALIGNMENT_LEFT,-1,14,Color("#82AAB4"))
	draw_string(font,Vector2(maxf(40,size.x-62),size.y-6),GameCalendar.short_label(maxi(0,_cycle-1)),HORIZONTAL_ALIGNMENT_LEFT,-1,14,Color("#82AAB4"))
