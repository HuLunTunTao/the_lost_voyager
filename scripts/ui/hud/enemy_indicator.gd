class_name EnemyIndicator
extends Node2D

## 玩家周围的敌人方位：环 + 箭头。
## 环强度由最近敌人距离在 [distance_a, distance_b] 之间插值；
## 受击时再叠一层更高的闪白，和“附近有敌人”的警戒区分开。

const RING_SHADER := preload("res://resource/shader/fx/hit_flash_ring.gdshader")
const RING_MATERIAL := preload("res://resource/shader/fx/hit_flash_ring_material.tres")
const ARROW_TEXTURE := preload("res://resource/icon/enemy_arrow.png")
const _SHIP_GROUP := &"plane"

@export var nearby_range: float = 2000.0
## 远端起报距离：敌人大于此距离时环完全透明。
@export var distance_a: float = 1200.0
## 近端满报距离：敌人小于此距离时环达到警戒最大强度。
@export var distance_b: float = 320.0
@export var max_arrows: int = 8
## 环直径 = 视口短边 × 这个比例。
@export var viewport_span_ratio: float = 0.8
@export var arrow_height_px: float = 38.5
## 箭头中心在环外再让出半个箭头高度后的缝。
@export var arrow_gap_px: float = 6.0
@export var arrow_modulate: Color = Color(0.92, 0.18, 0.16, 0.61)
@export var flash_duration: float = 0.14
## 受击时的环强度，应高于警戒最大值。
@export var hit_intensity: float = 1.0
@export var hidden_when_idle: bool = true

var _owner_unit: Node2D
var _ring: Sprite2D
var _arrows: Array[Sprite2D] = []
var _flash_tween: Tween
var _ring_material: ShaderMaterial
var _base_proximity_intensity: float = 0.7
var _proximity_intensity: float = 0.0
var _flashing: bool = false
var _last_view_size: Vector2 = Vector2.ZERO
var _last_safe_rect: Rect2 = Rect2()
var _ring_intensity: float = 0.0
var _draw_ring_radius: float = 0.0
var ring_radius: float = 275.75
var arrow_radius: float = 296.0


func _ready() -> void:
	var viewport := get_viewport()
	if viewport and not viewport.size_changed.is_connected(_on_viewport_size_changed):
		viewport.size_changed.connect(_on_viewport_size_changed)
	if not SafeArea.safe_rect_changed.is_connected(_on_safe_rect_changed):
		SafeArea.safe_rect_changed.connect(_on_safe_rect_changed)
	_sync_ring_to_viewport()
	_build_ring()
	_build_arrows()
	_apply_idle_look()
	set_process(false)


static func radius_from_view(view_size: Vector2, span_ratio: float) -> float:
	return minf(view_size.x, view_size.y) * span_ratio * 0.5


static func arrow_radius_outside(ring_r: float, arrow_h: float, gap: float) -> float:
	return ring_r + arrow_h * 0.5 + gap


static func enemy_needs_arrow(screen_distance: float, ring_r: float) -> bool:
	return screen_distance > ring_r


func bind_unit(unit: Node) -> void:
	if _owner_unit != null and is_instance_valid(_owner_unit) and _owner_unit.has_signal("took_hit"):
		if _owner_unit.took_hit.is_connected(_on_owner_took_hit):
			_owner_unit.took_hit.disconnect(_on_owner_took_hit)
	_owner_unit = unit as Node2D if unit is Node2D else null
	if _owner_unit != null and _owner_unit.has_signal("took_hit"):
		_owner_unit.took_hit.connect(_on_owner_took_hit)
	set_process(_owner_unit != null)
	if _owner_unit == null:
		_apply_idle_look()


func _process(_delta: float) -> void:
	if _owner_unit == null or not is_instance_valid(_owner_unit):
		_apply_idle_look()
		return
	_sync_ring_to_viewport()
	_sync_screen_position()
	_update_ring_geometry()
	_update_from_enemies()


func _on_viewport_size_changed() -> void:
	_sync_ring_to_viewport()
	_update_ring_geometry()
	for arrow in _arrows:
		_layout_arrow(arrow)


func _on_safe_rect_changed(_rect: Rect2) -> void:
	_sync_ring_to_viewport()
	_update_ring_geometry()


func _sync_ring_to_viewport() -> void:
	var viewport := get_viewport()
	var view_size := Vector2(2200, 1200)
	var safe_rect := Rect2(0, 0, view_size.x, view_size.y)
	if viewport:
		view_size = viewport.get_visible_rect().size
		safe_rect = SafeArea.rect_for(viewport)
	if view_size.is_equal_approx(_last_view_size) and safe_rect.is_equal_approx(_last_safe_rect):
		return
	_last_view_size = view_size
	_last_safe_rect = safe_rect
	ring_radius = radius_from_view(safe_rect.size if safe_rect.has_area() else view_size, viewport_span_ratio)
	arrow_radius = arrow_radius_outside(ring_radius, arrow_height_px, arrow_gap_px)
	_update_ring_geometry()
	for arrow in _arrows:
		_layout_arrow(arrow)


func _build_ring() -> void:
	_ring = Sprite2D.new()
	_ring.name = "Ring"
	_ring.centered = true
	_ring.texture = _make_white_square()
	_ring_material = RING_MATERIAL.duplicate() as ShaderMaterial
	if _ring_material == null:
		_ring_material = ShaderMaterial.new()
		_ring_material.shader = RING_SHADER
	_ring.material = _ring_material
	var raw_intensity: Variant = _ring_material.get_shader_parameter("intensity")
	if raw_intensity != null:
		_base_proximity_intensity = float(raw_intensity)
	add_child(_ring)
	_update_ring_geometry()


func _layout_ring() -> void:
	_update_ring_geometry()


func _update_ring_geometry() -> void:
	if _ring == null:
		return
	_draw_ring_radius = _effective_ring_radius()
	_ring.visible = _draw_ring_radius > 0.5 and _ring_intensity > 0.001
	if _ring.visible:
		var tex_size := _ring.texture.get_size()
		_ring.scale = Vector2.ONE * ((_draw_ring_radius * 2.0) / tex_size.x)


func _build_arrows() -> void:
	for i in max_arrows:
		var arrow := Sprite2D.new()
		arrow.name = "Arrow_%d" % i
		arrow.texture = ARROW_TEXTURE
		arrow.centered = true
		arrow.visible = false
		_layout_arrow(arrow)
		add_child(arrow)
		_arrows.append(arrow)


func _layout_arrow(arrow: Sprite2D) -> void:
	var tex_h := float(ARROW_TEXTURE.get_height())
	arrow.scale = Vector2.ONE * (arrow_height_px / tex_h)
	arrow.modulate = arrow_modulate


func _make_white_square() -> ImageTexture:
	var image := Image.create(64, 64, false, Image.FORMAT_RGBA8)
	image.fill(Color.WHITE)
	return ImageTexture.create_from_image(image)


func _update_from_enemies() -> void:
	_update_ring_geometry()
	var origin := _owner_unit.global_position
	var enemies := _collect_nearby_enemies(origin, nearby_range)
	if enemies.is_empty():
		_proximity_intensity = 0.0
		if not _flashing:
			_apply_idle_look()
		return

	var nearest_dist := float(enemies[0].distance)
	_proximity_intensity = _base_proximity_intensity * _alert_factor(nearest_dist)
	if not _flashing:
		_set_ring_intensity(_proximity_intensity)
	visible = true

	var arrow_i := 0
	for enemy in enemies:
		if arrow_i >= _arrows.size():
			break
		if not enemy_needs_arrow(float(enemy.screen_distance), _draw_ring_radius):
			continue
		var arrow := _arrows[arrow_i]
		_place_arrow(arrow, enemy.screen_offset)
		arrow_i += 1
	for i in range(arrow_i, _arrows.size()):
		_arrows[i].visible = false


func _sync_screen_position() -> void:
	var viewport := _owner_unit.get_viewport()
	if viewport == null:
		return
	global_position = viewport.get_canvas_transform() * _owner_unit.global_position


func _alert_factor(nearest_dist: float) -> float:
	var near_max := minf(distance_a, distance_b)
	var far_hide := maxf(distance_a, distance_b)
	if far_hide <= near_max:
		return 1.0 if nearest_dist <= near_max else 0.0
	if nearest_dist >= far_hide:
		return 0.0
	if nearest_dist <= near_max:
		return 1.0
	var t := clampf((far_hide - nearest_dist) / (far_hide - near_max), 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)


func _collect_nearby_enemies(origin: Vector2, scan_range: float) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var canvas := Transform2D.IDENTITY
	var viewport := get_viewport()
	if viewport:
		canvas = viewport.get_canvas_transform()
	var origin_screen := canvas * origin
	var owner_viewport := _owner_unit.get_viewport()
	for node in get_tree().get_nodes_in_group(_SHIP_GROUP):
		if node == _owner_unit or not is_instance_valid(node) or not (node is Ship):
			continue
		var other := node as Ship
		# 多井战场把其它井放在独立 SubViewport 里，而分组是整个 SceneTree 共享的；
		# 只统计与玩家同一视口（同一世界）的舰船，否则会把别井的敌对舰当成玩家附近的敌人。
		if owner_viewport != null and other.get_viewport() != owner_viewport:
			continue
		if other.is_dead or other.team_id == int(_owner_unit.get("team_id")):
			continue
		var offset := other.global_position - origin
		var distance := offset.length()
		if distance > scan_range or distance < 0.001:
			continue
		var screen_offset := canvas * other.global_position - origin_screen
		result.append({
			"screen_offset": screen_offset,
			"screen_distance": screen_offset.length(),
			"distance": distance,
		})
	result.sort_custom(func(left: Dictionary, right: Dictionary) -> bool:
		return left.distance < right.distance
	)
	return result


func _place_arrow(arrow: Sprite2D, offset: Vector2) -> void:
	var angle := offset.angle()
	arrow.rotation = angle + PI * 0.5
	var to_view := get_global_transform_with_canvas()
	var desired := to_view * (Vector2.from_angle(angle) * arrow_radius)
	var arrow_size := ARROW_TEXTURE.get_size() * arrow.scale * to_view.get_scale().abs()
	var safe := SafeArea.rect_for(get_viewport()).grow(-arrow_size.length() * 0.5)
	arrow.visible = safe.has_area()
	if arrow.visible:
		arrow.position = to_view.affine_inverse() * desired.clamp(safe.position, safe.end)


func _on_owner_took_hit() -> void:
	if _flash_tween != null:
		_flash_tween.kill()
	_flashing = true
	visible = true
	_set_ring_intensity(hit_intensity)
	_flash_tween = create_tween()
	_flash_tween.tween_method(_set_ring_intensity, hit_intensity, _proximity_intensity, flash_duration)
	_flash_tween.finished.connect(_on_flash_finished, CONNECT_ONE_SHOT)


func _on_flash_finished() -> void:
	_flashing = false
	_set_ring_intensity(_proximity_intensity)
	if hidden_when_idle and _proximity_intensity <= 0.001:
		_hide_arrows()
		visible = false


func _set_ring_intensity(value: float) -> void:
	_ring_intensity = value
	if value > 0.001:
		visible = true
	_update_ring_geometry()
	if _ring_material != null:
		_ring_material.set_shader_parameter("intensity", value)


func _effective_ring_radius() -> float:
	var to_view := get_global_transform_with_canvas()
	var canvas_scale := to_view.get_scale().abs()
	return ring_radius_for_center(to_view * Vector2.ZERO, SafeArea.rect_for(get_viewport()),
		ring_radius, maxf(canvas_scale.x, canvas_scale.y))


## 环在安全区内随玩家屏幕位置动态收缩，而不是整圈超出就整圈消失；玩家离开安全区才隐藏。
static func ring_radius_for_center(center: Vector2, safe: Rect2, base_radius: float, radius_scale: float = 1.0) -> float:
	if radius_scale <= 0.0001 or not safe.has_area() or not safe.has_point(center):
		return 0.0
	var margin := minf(minf(center.x - safe.position.x, safe.end.x - center.x),
		minf(center.y - safe.position.y, safe.end.y - center.y))
	return clampf(margin / radius_scale, 0.0, base_radius)


func _apply_idle_look() -> void:
	if _flashing:
		return
	_proximity_intensity = 0.0
	_set_ring_intensity(0.0)
	_hide_arrows()
	if hidden_when_idle:
		visible = false


func _hide_arrows() -> void:
	for arrow in _arrows:
		arrow.visible = false
