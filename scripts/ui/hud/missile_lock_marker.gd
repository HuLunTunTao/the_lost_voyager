class_name MissileLockMarker
extends Node2D

## 锁定敌舰时画在目标位置的红圈 + 圆心，跟着目标走并闪烁。

const WORLD_PAD := 22.0
const MIN_SCREEN_RADIUS := 44.0
const RING_WIDTH := 5.0

var _target: Combatant
var _radius: float = 44.0


func follow(target: Combatant) -> void:
	_target = Combatant.live(target)
	visible = _target != null
	set_process(visible)
	if visible:
		_sync()
		queue_redraw()


func _process(_delta: float) -> void:
	if Combatant.live(_target) == null:
		follow(null)
		return
	_sync()
	queue_redraw()


func _sync() -> void:
	var viewport := get_viewport()
	if viewport == null or _target == null:
		return
	var canvas := viewport.get_canvas_transform()
	global_position = canvas * _target.global_position
	_radius = screen_radius(_world_radius(), canvas)


static func screen_radius(world_radius: float, canvas: Transform2D) -> float:
	var zoom := canvas.get_scale()
	var screen_scale := maxf(absf(zoom.x), absf(zoom.y))
	return maxf(MIN_SCREEN_RADIUS, world_radius * screen_scale)


func _world_radius() -> float:
	if _target is Ship:
		return (_target as Ship).hull_radius() + WORLD_PAD
	return 36.0 + WORLD_PAD


func _draw() -> void:
	if not visible:
		return
	var pulse := 0.72 + 0.28 * (0.5 + 0.5 * sin(Time.get_ticks_msec() * 0.016))
	var red := Color(1.0, 0.08, 0.04, pulse)
	var glow := Color(1.0, 0.22, 0.1, pulse * 0.35)
	draw_arc(Vector2.ZERO, _radius + 6.0, 0.0, TAU, 64, glow, 10.0, true)
	draw_arc(Vector2.ZERO, _radius, 0.0, TAU, 64, red, RING_WIDTH, true)
	draw_arc(Vector2.ZERO, _radius * 0.62, 0.0, TAU, 48, red, 2.4, true)
	var tick := _radius + 10.0
	var inner := _radius - 3.0
	for i in 4:
		var dir := Vector2.from_angle(TAU * 0.25 * float(i))
		draw_line(dir * inner, dir * tick, red, 4.0, true)
	draw_circle(Vector2.ZERO, 6.5, red)
	draw_circle(Vector2.ZERO, 2.4, Color(1.0, 0.92, 0.85, pulse))
