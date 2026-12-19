extends Control

const GOLD := Color("#f1cf86")
const INK := Color("#10262f")
var tint := Color("#73d5c8")
var stripes := 1
var _phase := 0.0
var _motion: Tween

func reveal(color: Color, rank: int) -> void:
	if tint == color and stripes == rank and _motion:
		return
	tint = color
	stripes = rank
	if _motion:
		_motion.kill()
	_motion = create_tween().set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_motion.tween_method(_advance,0.0,1.0,0.18)

func _advance(value: float) -> void:
	_phase = value
	queue_redraw()

func _draw() -> void:
	var radius := minf(size.x * 0.42,size.y * 0.44)
	if radius <= 0:
		return
	draw_set_transform(size * 0.5,0.0,Vector2.ONE * radius)
	draw_circle(Vector2.ZERO,0.94,INK)
	for i in 36:
		var point := Vector2.from_angle(TAU * i / 36.0)
		draw_line(point*0.92,point*(1.0 if i%3 == 0 else 0.96),tint.darkened(0.45),0.012)
	for signum in [-1,1]:
		var angle := PI if signum < 0 else 0.0
		draw_arc(Vector2.ZERO,0.84,angle-1.36*_phase,angle+1.36*_phase,48,tint,0.022,true)
		for i in stripes:
			var y := -0.20 + i * 0.17
			var x := float(signum) * _phase
			draw_colored_polygon(PackedVector2Array([Vector2(0.18*x,y),Vector2(0.73*x,y-0.13),
				Vector2(0.61*x,y+0.01),Vector2(0.18*x,y+0.13)]),tint.lightened(i*0.07))
	draw_colored_polygon(PackedVector2Array([Vector2(0,-0.68),Vector2(0.24,0.36),Vector2(0,0.2),Vector2(-0.24,0.36)]),GOLD)
	draw_line(Vector2(0,-0.38),Vector2(0,0.2),INK,0.026)
	draw_circle(Vector2(0,0.51),0.055,GOLD)
