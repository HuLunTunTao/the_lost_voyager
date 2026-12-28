@tool
extends Node2D

## 与同一容器内的菜单项对齐。随列表一起滚动和裁剪。
const ICE := Color("#91cfe7")
const HIGHLIGHT := Color("#fff0cb")
var _marker_y := -1.0


func _process(delta: float) -> void:
	if not is_visible_in_tree():
		return
	var focus := get_viewport().gui_get_focus_owner() as Button
	if focus and focus.get_parent() == get_parent():
		var target := focus.get_rect().get_center().y
		_marker_y = target if _marker_y < 0 else lerpf(_marker_y, target, 1.0 - exp(-25 * delta))
	else:
		_marker_y = -1.0
	queue_redraw()


func _draw() -> void:
	var previous := -1.0
	for node in get_parent().get_children():
		var button := node as Button
		if not button or not button.visible or button.theme_type_variation != &"MenuEntry":
			continue
		var y := button.get_rect().get_center().y
		var alpha := button.modulate.a
		if previous >= 0 and y - previous > 52:
			draw_line(Vector2(0, previous + 26), Vector2(0, y - 26), Color(ICE, 0.24 * alpha), 1.5, true)
		previous = y
		if button.has_focus() and _marker_y >= 0:
			draw_circle(Vector2(0, _marker_y), 10.0, Color(HIGHLIGHT, alpha), true, -1.0, true)
		else:
			draw_circle(Vector2(0, y), 4, Color(ICE, alpha * (0.28 if button.disabled else 0.86)))
