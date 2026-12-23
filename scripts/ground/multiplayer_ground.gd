extends Ground

@onready var multiplayer_spawner: MultiplayerSpawner = $MultiplayerSpawner

# 地图参数
var min_x = 0
var max_x = 1500
var min_y = 0
var max_y = 1500

# 黑洞与区域配置
const BLACK_HOLE_COUNT := 2  # 黑洞数量
const BLACK_HOLE_MASS:float=0.3
const REGION_MIN_SIZE := Vector2(200, 200)
const REGION_MAX_SIZE := Vector2(300, 300)

# 区域列表（前几个用于黑洞，后两个用于玩家）
var regions: Array[Rect2] = []
var region_1: Rect2
var region_2: Rect2
var player_regions = {}

# 节点引用
@onready var danger_area: ColorRect = $DangerArea
@onready var target_safe_area: ColorRect = $TargetSafeArea
@onready var safe_area: Area2D = $SafeArea
@onready var safe_area_collision_shape = $SafeArea/CollisionShape2D

@onready var down_collision_shape_2d: CollisionShape2D = $GroundBoundary/DownCollisionShape2D
@onready var right_collision_shape_2d: CollisionShape2D = $GroundBoundary/RightCollisionShape2D

# 场景资源
var player_scene: PackedScene = preload("res://scene/entity/ship/multiplayer_ship.tscn")
var rock_scene: PackedScene = preload("res://scene/entity/obstacle/rock_with_gravity.tscn")
var coolant_scene: PackedScene = preload("res://scene/entity/item/coolant.tscn")
var black_hole: PackedScene = preload("res://scene/entity/obstacle/black_hole.tscn")
var ship_loadout: ShipLoadout = preload("res://resource/ship/default_ship_loadout.tres")

const _REPLICA_TIMEOUT_MSEC := 300
var _kinetic_net_live := 0
var _replica_stamp_msec := 0


func _init() -> void:
	player_hud_scene = PLAYER_HUD_SCENE


func _tick_projectiles(delta: float) -> void:
	if not _projectile_sync_online():
		super._tick_projectiles(delta)
		return
	if is_multiplayer_authority():
		super._tick_projectiles(delta)
		_publish_kinetics()
		return
	# Join 不调用模拟 tick：那会用本地世界再结算伤害。绘制只反映权威快照。
	_drop_stale_replica()
	if projectile_pool != null and projectile_pool.has_method("present"):
		projectile_pool.present()


func _projectile_sync_online() -> bool:
	var peer := multiplayer.multiplayer_peer
	return peer != null and not (peer is OfflineMultiplayerPeer)


func _publish_kinetics() -> void:
	if projectile_pool == null or not projectile_pool.has_method("capture_kinetics"):
		return
	if multiplayer.get_peers().is_empty():
		return
	var payload: PackedFloat32Array = projectile_pool.capture_kinetics()
	var count := int(payload.size() / ProjectilePool.REPLICA_STRIDE)
	if count == 0 and _kinetic_net_live == 0:
		return
	_kinetic_net_live = count
	_replicate_kinetics.rpc(payload)


@rpc("authority", "call_remote", "unreliable")
func _replicate_kinetics(payload: PackedFloat32Array) -> void:
	if projectile_pool == null or not projectile_pool.has_method("apply_replica"):
		return
	projectile_pool.apply_replica(payload)
	_replica_stamp_msec = Time.get_ticks_msec()


func _drop_stale_replica() -> void:
	if _replica_stamp_msec == 0:
		return
	if Time.get_ticks_msec() - _replica_stamp_msec < _REPLICA_TIMEOUT_MSEC:
		return
	if projectile_pool != null and projectile_pool.has_method("apply_replica"):
		projectile_pool.apply_replica(PackedFloat32Array())
	_replica_stamp_msec = 0
	_kinetic_net_live = 0


# 初始化
func _ready():
	super._ready()
	adjust_safe_area_instant(Vector2(min_x, min_y), Vector2(max_x, max_y))
	
	# 随机生成多个不重叠区域（黑洞 + 玩家）
	generate_random_regions()

	multiplayer_spawner.spawned.connect(_on_ship_spawned)
	multiplayer_spawner.spawn_function = func(data):
		var player := player_scene.instantiate() as MultiplayerShip
		player.name = str(data.peer_id)
		player.input_multiplayer_authority = data.peer_id
		player.owner_peer_id = data.peer_id
		player.team_id = data.team_id
		player.loadout = ship_loadout
		player.use_player_pilot = false
		player.position = data.position
		var input_sync := player.get_node_or_null("PlayerInputMultiplayerSynchronizer")
		if input_sync:
			input_sync.set_multiplayer_authority(data.peer_id)

		if !team_player_id_dict.has(data.team_id):
			team_player_id_dict[data.team_id]={}
		team_player_id_dict[data.team_id][data.peer_id]=true

		return player

	peer_ready.rpc_id(1, Global.team_id)

	# 仅服务器生成物体
	if multiplayer.get_unique_id() == 1:
		generate(30, rock_scene)
		generate(10, coolant_scene)


# 随机区域生成逻辑
func generate_random_regions():
	var all_map = Rect2(Vector2(min_x, min_y), Vector2(max_x - min_x, max_y - min_y))
	regions.clear()

	# 生成 BLACK_HOLE_COUNT + 2 个区域
	while regions.size() < BLACK_HOLE_COUNT + 2:
		var candidate = random_region_in(all_map)
		var overlaps = false

		# 检查是否与已有区域重叠
		for r in regions:
			if r.intersects(candidate):
				overlaps = true
				break
		if !overlaps:
			regions.append(candidate)

	# 区域输出调试
	for i in range(regions.size()):
		print("区域%d: %s" % [i + 1, regions[i]])

	# 生成黑洞
	for i in range(BLACK_HOLE_COUNT):
		var r = regions[i]
		var center = r.position + r.size / 2
		generate_black_hole(center)

	# 设置玩家出生区域
	region_1 = regions[BLACK_HOLE_COUNT]
	region_2 = regions[BLACK_HOLE_COUNT + 1]


# 在地图范围内随机生成一个矩形
func random_region_in(area: Rect2) -> Rect2:
	var size = Vector2(
		randf_range(REGION_MIN_SIZE.x, REGION_MAX_SIZE.x),
		randf_range(REGION_MIN_SIZE.y, REGION_MAX_SIZE.y)
	)
	var pos = Vector2(
		randf_range(area.position.x, area.position.x + area.size.x - size.x),
		randf_range(area.position.y, area.position.y + area.size.y - size.y)
	)
	return Rect2(pos, size)


# 生成物体（避开所有区域）
func generate(num: int, what: PackedScene) -> void:
	for i in range(num):
		var pos: Vector2
		while true:
			var random_x = randf_range(min_x, max_x)
			var random_y = randf_range(min_y, max_y)
			pos = Vector2(random_x, random_y)

			var in_region = false
			for r in regions:
				if r.has_point(pos):
					in_region = true
					break

			if !in_region:
				break

		var node = what.instantiate()
		node.position = pos
		add_child(node, true)

		# 随机初速度逻辑
		var random_dir = Vector2(randf_range(-1, 1), randf_range(-1, 1)).normalized()
		var random_speed = randf_range(50.0, 200.0)  # 可调节速度范围
		var velocity = random_dir * random_speed

		# 根据节点类型设置速度
		if node is RigidBody2D:
			node.linear_velocity = velocity
		elif node.has_method("set_velocity"):
			node.set_velocity(velocity)
		elif node.has_variable("velocity"):
			node.velocity = velocity



# 玩家出生
func assign_spawn_position(peer_id: int) -> Vector2:
	var region = region_1 if peer_id == 1 else region_2
	player_regions[peer_id] = region
	var rand_pos = Vector2(
		randf_range(region.position.x, region.position.x + region.size.x),
		randf_range(region.position.y, region.position.y + region.size.y)
	)
	return rand_pos


# 黑洞生成
func get_black_holes():
	return $BlackHoles.get_children()

func generate_black_hole(pos: Vector2):
	var black_hole_node = black_hole.instantiate()
	black_hole_node.global_position = pos
	black_hole_node.black_hole_mass=BLACK_HOLE_MASS
	$BlackHoles.add_child(black_hole_node)


# 区域调整
func adjust_safe_area_instant(new_pos: Vector2, new_size: Vector2) -> void:
	if target_safe_area and target_safe_area.material:
		target_safe_area.material.set_shader_parameter("rect_global_pos", new_pos)
		target_safe_area.material.set_shader_parameter("rect_global_size", new_size)

	safe_area_pos = new_pos
	safe_area_size = new_size

	down_collision_shape_2d.position=new_pos+new_size
	right_collision_shape_2d.position=new_pos+new_size

func _on_ship_spawned(node: Node) -> void:
	if node is MultiplayerShip and node.input_multiplayer_authority == multiplayer.get_unique_id():
		bind_player_hud_to(node)


@rpc("any_peer","call_local","reliable") #call_local表示可在本地或远程调用
func peer_ready(peer_team_id: int):
	var sender_id=multiplayer.get_remote_sender_id()
	if sender_id == 0:
		sender_id = multiplayer.get_unique_id()
	var spawn_pos := assign_spawn_position(sender_id)
	var spawned: Node = multiplayer_spawner.spawn({
		"peer_id": sender_id,
		"team_id": peer_team_id,
		"position": spawn_pos,
	})
	# authority 上 spawn() 不会触发 spawned 信号，自己的船需要在这里绑定 HUD。
	if spawned is MultiplayerShip and spawned.input_multiplayer_authority == multiplayer.get_unique_id():
		bind_player_hud_to(spawned)


@rpc("authority","call_local")
func adjust_target_safe_area(new_pos:Vector2,new_size:Vector2,total_time:float):
	var tween=get_tree().create_tween()
	tween.parallel().tween_property(target_safe_area.material,"shader_parameter/rect_global_pos",new_pos,total_time)
	tween.parallel().tween_property(target_safe_area.material,"shader_parameter/rect_global_size",new_size,total_time)


@rpc("authority","call_local")
func adjust_safe_area_rect(new_pos: Vector2, new_size: Vector2, total_time: float):
	var tween = get_tree().create_tween()
	tween.parallel().tween_property(self, "safe_area_pos", new_pos, total_time)
	tween.parallel().tween_property(self, "safe_area_size", new_size, total_time)



var safe_area_pos: Vector2:
	set(pos):
		if safe_area_collision_shape.shape is RectangleShape2D:
			var shape := safe_area_collision_shape.shape as RectangleShape2D
			var size = shape.extents * 2.0
			safe_area_collision_shape.position = pos + size * 0.5

		if danger_area and danger_area.material:
			danger_area.material.set("shader_parameter/rect_global_pos", pos)
	get:
		if safe_area_collision_shape.shape is RectangleShape2D:
			var shape := safe_area_collision_shape.shape as RectangleShape2D
			var size = shape.extents * 2.0
			return safe_area_collision_shape.position - size * 0.5
		return Vector2.ZERO

var safe_area_size: Vector2:
	set(size):
		if safe_area_collision_shape.shape is RectangleShape2D:
			var shape := safe_area_collision_shape.shape as RectangleShape2D
			shape.extents = size * 0.5
			safe_area_collision_shape.position = safe_area_pos + size * 0.5

		if danger_area and danger_area.material:
			danger_area.material.set("shader_parameter/rect_global_size", size)
	get:
		if safe_area_collision_shape.shape is RectangleShape2D:
			var shape := safe_area_collision_shape.shape as RectangleShape2D
			return shape.extents * 2.0
		return Vector2.ZERO



func _on_safe_area_body_exited(body: Node2D) -> void:
	if !is_multiplayer_authority():return
	if body is Ship:
		body.on_safe_area=false
		body.danger_area_hit(5)

func _on_safe_area_body_entered(body: Node2D) -> void:
	if !is_multiplayer_authority():return
	if body is Ship:
		body.on_safe_area=true
		

var team_player_id_dict:Dictionary={}

# {
# 	team_id:{
# 		player_id:is_alive:bool
# 	}
# }
