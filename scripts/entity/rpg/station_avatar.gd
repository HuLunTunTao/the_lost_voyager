class_name StationAvatar
extends CharacterBody2D

## 2D 俯视角空间站内玩家角色：使用 4x4 像素少女行走图，负责移动与就近交互点高亮。

const GIRL_SHEET: Texture2D = preload("res://resource/sprite/rpg/station_girl_glasses_sheet.png")

## 行走移动速度（像素/秒）。
@export var move_speed: float = 285.0
## 交互感应半径（像素）。
@export var interact_reach: float = 96.0

signal nearest_interactable_changed(target: StationInteractable)

var nearest_interactable: StationInteractable = null

var _sprite: Sprite2D
var _interact_area: Area2D
var _facing_row: int = 0
var _anim_acc: float = 0.0
var _anim_col: int = 0
var _nearby: Array[StationInteractable] = []


func _ready() -> void:
	motion_mode = MOTION_MODE_FLOATING
	collision_layer = 2
	collision_mask = 4

	var body_shape := get_node_or_null("CollisionShape2D") as CollisionShape2D
	if body_shape == null:
		body_shape = CollisionShape2D.new()
		body_shape.name = "CollisionShape2D"
		var cap := CircleShape2D.new()
		cap.radius = 16.0
		body_shape.shape = cap
		body_shape.position = Vector2(0.0, 14.0)
		add_child(body_shape)

	_sprite = get_node_or_null("AvatarSprite") as Sprite2D
	if _sprite == null:
		_sprite = Sprite2D.new()
		_sprite.name = "AvatarSprite"
		_sprite.texture = GIRL_SHEET
		_sprite.hframes = 4
		_sprite.vframes = 4
		_sprite.scale = Vector2(1.55, 1.55)
		add_child(_sprite)
	_sprite.frame_coords = Vector2i(0, 0)

	_interact_area = get_node_or_null("InteractionArea") as Area2D
	if _interact_area == null:
		_interact_area = Area2D.new()
		_interact_area.name = "InteractionArea"
		_interact_area.collision_layer = 0
		_interact_area.collision_mask = 8
		var area_shape := CollisionShape2D.new()
		var circle := CircleShape2D.new()
		circle.radius = interact_reach
		area_shape.shape = circle
		_interact_area.add_child(area_shape)
		add_child(_interact_area)
	if not _interact_area.area_entered.is_connected(_on_area_entered):
		_interact_area.area_entered.connect(_on_area_entered)
	if not _interact_area.area_exited.is_connected(_on_area_exited):
		_interact_area.area_exited.connect(_on_area_exited)


func _physics_process(delta: float) -> void:
	var move_dir := PlayerInputService.station_move_vector()
	velocity = move_dir * move_speed
	move_and_slide()
	_update_walk_animation(move_dir, delta)
	_refresh_nearest_interactable()


func _draw() -> void:
	draw_circle(Vector2(0.0, 28.0), 17.0, Color(0.0, 0.0, 0.0, 0.35))


func teleport_to(pos: Vector2) -> void:
	global_position = pos
	velocity = Vector2.ZERO
	_refresh_nearest_interactable()


func _update_walk_animation(move_dir: Vector2, delta: float) -> void:
	if _sprite == null:
		return
	if move_dir.length_squared() < 0.01:
		_anim_acc = 0.0
		_anim_col = 0
		_sprite.frame_coords = Vector2i(0, _facing_row)
		return
	# 行顺序：0=下、1=右、2=上、3=左
	if absf(move_dir.x) > absf(move_dir.y):
		_facing_row = 1 if move_dir.x > 0.0 else 3
	else:
		_facing_row = 0 if move_dir.y > 0.0 else 2
	_anim_acc += delta * 8.0
	if _anim_acc >= 1.0:
		_anim_col = (_anim_col + int(_anim_acc)) % 4
		_anim_acc = fmod(_anim_acc, 1.0)
	_sprite.frame_coords = Vector2i(_anim_col, _facing_row)


func _refresh_nearest_interactable() -> void:
	var best: StationInteractable = null
	var best_d := INF
	var kept: Array[StationInteractable] = []
	for item in _nearby:
		if not is_instance_valid(item):
			continue
		kept.append(item)
		var d := global_position.distance_squared_to(item.global_position)
		if d < best_d:
			best_d = d
			best = item
	_nearby = kept
	if best == nearest_interactable:
		return
	if is_instance_valid(nearest_interactable):
		nearest_interactable.is_highlighted = false
	nearest_interactable = best
	if is_instance_valid(nearest_interactable):
		nearest_interactable.is_highlighted = true
	nearest_interactable_changed.emit(nearest_interactable)


func _on_area_entered(area: Area2D) -> void:
	if area is StationInteractable and not _nearby.has(area):
		_nearby.append(area as StationInteractable)
		_refresh_nearest_interactable()


func _on_area_exited(area: Area2D) -> void:
	if area is StationInteractable:
		_nearby.erase(area)
		_refresh_nearest_interactable()
