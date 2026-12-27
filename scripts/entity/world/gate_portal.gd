class_name GatePortal
extends ColorRect

## 星门能量面视图：读取 GatePortalProfile 统一配置，按门框内径自动定尺寸，并驱动开合与激活。
## 门框（Frame 精灵）画在 Portal 之后，能量面可以略微伸到门框下方，由机械结构自然遮住外沿。

const HOLE_SCAN_RAYS := 32
const HOLE_SCAN_PERCENTILE := 0.5
const OPEN_RATE := 1.9
const CLOSE_RATE := 1.4
const ACTIVITY_ATTACK := 1.8
const ACTIVITY_RELEASE := 1.0
# 纹理 RID -> 门洞半径（纹理像素）。同一张门框贴图只扫描一次。
static var _hole_radius_cache: Dictionary = {}

var profile: GatePortalProfile
var open_amount: float = 1.0
var activity: float = 0.0

var _target_open: float = 1.0
var _target_activity: float = 0.0
var _material: ShaderMaterial
var _canvas_size: Vector2 = Vector2(360.0, 360.0)
var _phases: Vector4 = Vector4.ZERO


func _ready() -> void:
	set_process(true)


## 按配置与门洞半径重建能量面。
func configure(next_profile: GatePortalProfile, hole_radius: float) -> void:
	profile = next_profile
	if profile == null:
		profile = GatePortalProfile.new()
	_material = profile.make_material()
	material = _material
	_phases = Vector4.ZERO
	var side: float = profile.canvas_side(hole_radius)
	_canvas_size = Vector2(side, side)
	size = _canvas_size
	position = -_canvas_size * 0.5
	pivot_offset = _canvas_size * 0.5
	_apply_visuals()


## 设置开合与活动增强的目标值，由 _process 平滑逼近。
func set_targets(next_open: float, next_activity: float) -> void:
	_target_open = clampf(next_open, 0.0, 1.0)
	_target_activity = clampf(next_activity, 0.0, 1.0)


## 跳过平滑直接落到指定状态；预览录屏逐帧对齐时间轴时使用。
func snap_to(next_open: float, next_activity: float) -> void:
	_target_open = clampf(next_open, 0.0, 1.0)
	_target_activity = clampf(next_activity, 0.0, 1.0)
	open_amount = _target_open
	activity = _target_activity
	_apply_visuals()


func _process(delta: float) -> void:
	if _material == null or profile == null:
		return
	var open_rate := OPEN_RATE if _target_open > open_amount else CLOSE_RATE
	var activity_rate := ACTIVITY_ATTACK if _target_activity > activity else ACTIVITY_RELEASE
	open_amount = move_toward(open_amount, _target_open, delta * open_rate)
	activity = move_toward(activity, _target_activity, delta * activity_rate)
	_phases = profile.advance_phases(_phases, activity, delta)
	_apply_visuals()


func _apply_visuals() -> void:
	if _material == null or profile == null:
		return
	var eased := smoothstep(0.0, 1.0, open_amount)
	scale = Vector2.ONE * lerpf(0.22, 1.0, eased) if profile.opens_by_scale() else Vector2.ONE
	profile.apply_to(_material, open_amount, activity, _phases)


## 沿多条射线扫描门框贴图的透明门洞，取中位半径（纹理像素），兼容不同门框贴图与缩放。
static func measure_hole_radius(texture: Texture2D) -> float:
	if texture == null:
		return 0.0
	var key: RID = texture.get_rid()
	if _hole_radius_cache.has(key):
		return float(_hole_radius_cache[key])
	var image: Image = texture.get_image()
	if image == null:
		return 0.0
	if image.is_compressed():
		image.decompress()
	var width: int = image.get_width()
	var height: int = image.get_height()
	var center := Vector2(width * 0.5, height * 0.5)
	var limit: int = mini(width, height) / 2
	var radii: Array[float] = []
	for ray in HOLE_SCAN_RAYS:
		var direction := Vector2.from_angle(TAU * float(ray) / float(HOLE_SCAN_RAYS))
		var radius: int = 0
		while radius < limit:
			var px: int = int(round(center.x + direction.x * float(radius)))
			var py: int = int(round(center.y + direction.y * float(radius)))
			if px < 0 or py < 0 or px >= width or py >= height:
				break
			if image.get_pixel(px, py).a > 0.5:
				break
			radius += 1
		radii.append(float(radius))
	radii.sort()
	var measured: float = radii[clampi(int(float(radii.size()) * HOLE_SCAN_PERCENTILE), 0, radii.size() - 1)]
	_hole_radius_cache[key] = measured
	return measured
