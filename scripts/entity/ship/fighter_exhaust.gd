extends Node2D

## 20 号的局部坐标，机头朝上。只接收视觉指令，不参与运动计算。
const FLAME := preload("res://resource/sprite/ship/small/exhaust.png")
const FRAME_TIME := 1.0 / 12.0
const TURN_RATE := 6.0
const MAIN := Vector2(0, 15)
const SIDES := [-1.0, 1.0]
const SIDE := Vector2(7, 13)
const FRONT := Vector2(11, -9)
const TIP := Vector2(29, -1)

# 权威端写入喷流方向和强度，联机只同步目标，不传动画帧。
@export_storage var target: Vector2 = Vector2.ZERO
var flow := Vector2.ZERO
var turn: float = 0.0
var _phase: int = 0
var _elapsed: float = 0.0
var _last_angle: float = 0.0
var _started: bool = false


func _ready() -> void:
	_phase = get_instance_id() % 4


func _process(delta: float) -> void:
	advance(delta, global_rotation)


func advance(delta: float, angle: float) -> void:
	var change := 0.0
	if _started and angle != _last_angle:
		change = angle_difference(_last_angle, angle)
	_started = true
	_last_angle = angle
	if target == Vector2.ZERO and flow == Vector2.ZERO and turn == 0.0 and change == 0.0:
		return
	var rate := clampf(change / maxf(delta * TURN_RATE, 0.001), -1.0, 1.0)
	# 短促转向也保留一小段可见脉冲，跨越 ±PI 时不反向。
	var old_turn := turn
	if absf(rate) >= absf(turn) or rate * turn < 0.0:
		turn = rate
	else:
		turn = move_toward(turn, rate, delta * 9.0)
	var before := flow
	flow = flow.move_toward(target, delta * (12.0 if target != Vector2.ZERO else 8.0))
	_elapsed += delta
	if _elapsed >= FRAME_TIME:
		_phase = (_phase + int(_elapsed / FRAME_TIME)) % 4
		_elapsed = fmod(_elapsed, FRAME_TIME)
	elif before == flow and old_turn == turn:
		return
	queue_redraw()


func _draw() -> void:
	var main := maxf(flow.y, 0.0)
	_jet(MAIN, 0.0, 12, 24.0 * main, 0)
	for sign_x: float in SIDES:
		var mirror := Vector2(sign_x, 1)
		# 顺时针转动时，左后喷口加力，右前喷口向前排气。
		var torque := sign_x * turn
		var rear := maxf(main * (1.0 - 0.42 * torque), -torque * 0.48)
		var front := maxf(-flow.y, torque * 0.75)
		var side := sign_x * flow.x
		var offset := 1 if sign_x < 0.0 else 3
		_jet(SIDE * mirror, 0.0, 8, 16.0 * rear, offset)
		_jet(FRONT * mirror, PI, 6, 13.0 * front, offset)
		_jet(TIP * mirror, -sign_x * PI * 0.5, 6, 12.0 * side, offset)


func _jet(anchor: Vector2, angle: float, width: int, length: float, offset: int) -> void:
	if length < 1.0:
		return
	draw_set_transform(anchor, angle)
	var src := Rect2(((_phase + offset) % 4) * 12, 0, 12, 24)
	draw_texture_rect_region(FLAME, Rect2(-width * 0.5, 0, width, roundf(length)), src)
