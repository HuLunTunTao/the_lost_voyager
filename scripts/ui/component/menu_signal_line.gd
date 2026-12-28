@tool
extends Control

## 光迹覆盖整个控件；可在场景中直接拖动左右边缘调整跨度。
const BLUE := Color("#70badf")
const LIGHT := Color("#c8f2ff")
var _time := 0.0


func _process(delta: float) -> void:
	if not is_visible_in_tree() or get_parent().modulate.a <= 0.0:
		_time = 0.0
		return
	_time += delta
	queue_redraw()


func _draw() -> void:
	var reveal := 1.0 - pow(1.0 - minf(1.0, _time / 0.66), 3.0)
	var phase := fmod(_time, 5.0) / 5.0
	var left := Vector2(0, size.y * 0.5)
	var right := left + Vector2(size.x * reveal, 0)
	draw_line(left, right, Color(BLUE, 0.62 + 0.10 * cos(TAU * phase)), 2.5, true)
	var t := smoothstep(0.0, 0.9, phase)
	var head := left.lerp(right, t)
	var strength := smoothstep(0, 0.07, phase) * (1.0 - smoothstep(0.83, 0.93, phase))
	var tail := Vector2(maxf(0.0, head.x - size.x * 0.25), left.y)
	if strength > 0.01:
		draw_polyline_colors([tail, head], [Color(BLUE, 0.0), Color(LIGHT, strength)], 3.0, true)
		draw_circle(head, 6.0, Color(BLUE, 0.23 * strength), true, -1.0, true)
		draw_circle(head, 3.5, Color(LIGHT, strength), true, -1.0, true)
