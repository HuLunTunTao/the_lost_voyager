class_name Ground
extends Node2D

const PLAYER_HUD_SCENE: PackedScene = preload("res://scene/ui/hud/player_hud.tscn")
const PLAYER_HUD_SLOT_NAME := "PlayerHud"
const PLAYER_HUD_LAYER := 10
const _Roster := preload("res://scripts/ground/combat_roster.gd")
const _Pool := preload("res://scripts/entity/ship/projectile_pool.gd")
const _Replay := preload("res://scripts/debug/combat_replay.gd")

@export var player_path: NodePath
@export var player_hud_scene: PackedScene = PLAYER_HUD_SCENE
## 地图星云，留空沿用纯星空。重力井由区域定义提供。
@export var nebula: NebulaSettings

var player_hud: Node
var combat_roster = _Roster.new()
var projectile_pool
var laser_vfx_batch
## 战场 A* 栅格；原生 NPC 寻路读取。
var nav_grid: NpcNavGrid


func _ready() -> void:
	if nebula != null:
		_apply_nebula()
	add_to_group(_Roster.GROUND_GROUP)
	if PlayerInputService != null:
		PlayerInputService.set_base_mode(PlayerInputService.InputMode.SPACE_FLIGHT)
	if projectile_pool == null:
		projectile_pool = _Pool.new()
		projectile_pool.name = "ProjectilePool"
		add_child(projectile_pool)
	if laser_vfx_batch == null:
		var batch_script: GDScript = load("res://scripts/vfx/laser_vfx_batch.gd")
		laser_vfx_batch = batch_script.new()
		laser_vfx_batch.name = "LaserVfxBatch"
		add_child(laser_vfx_batch)
	bind_player_hud()


func _apply_nebula() -> void:
	var sky := get_node_or_null("BackgroundLayer/SpaceBackground") as ColorRect
	if sky == null:
		sky = get_node_or_null("SpaceBackground") as ColorRect
	if sky is SpaceBackground:
		nebula.apply_to(sky.shader_material())
		sky.request_bake()
	elif sky != null and sky.material is ShaderMaterial:
		# 部分战场直接使用 ColorRect，同样需要独立的材质参数。
		sky.material = sky.material.duplicate()
		nebula.apply_to(sky.material as ShaderMaterial)


func _process(delta: float) -> void:
	# 多井前景宿主接管本场景时，弹池/名册由 BattlefieldHost 固定步推进，场景不再额外 tick。
	if BattleScope.is_manual(self):
		return
	if not _Replay.uses_fixed_tick:
		_tick_projectiles(delta)


func _tick_projectiles(delta: float) -> void:
	if projectile_pool != null and projectile_pool.has_method("tick"):
		projectile_pool.tick(delta)


func _physics_process(delta: float) -> void:
	if BattleScope.is_manual(self):
		return
	_Replay.advance_physics()
	if combat_roster == null:
		combat_roster = _Roster.new()
	combat_roster.tick(get_tree())
	if _Replay.uses_fixed_tick:
		_tick_projectiles(delta)


func get_player_ship() -> Node:
	if not player_path.is_empty():
		var from_path := get_node_or_null(player_path)
		if from_path:
			return from_path
	var named := get_node_or_null("PlayerShip")
	if named:
		return named
	if "plane" in self:
		var exported_plane: Variant = get("plane")
		if exported_plane is Node:
			return exported_plane
	if multiplayer.multiplayer_peer != null and not (multiplayer.multiplayer_peer is OfflineMultiplayerPeer):
		var by_peer := get_node_or_null(str(multiplayer.get_unique_id()))
		if by_peer:
			return by_peer
	return null


func bind_player_hud_to(player: Node) -> void:
	if player:
		player_path = player.get_path()
	bind_player_hud()


func bind_player_hud() -> void:
	if player_hud != null and is_instance_valid(player_hud):
		_apply_hud_binding()
		return

	player_hud = get_node_or_null(PLAYER_HUD_SLOT_NAME)
	if player_hud == null:
		var scene := player_hud_scene
		if scene == null:
			scene = PLAYER_HUD_SCENE
		player_hud = scene.instantiate()
		player_hud.name = PLAYER_HUD_SLOT_NAME
		add_child(player_hud)

	_apply_hud_binding()


func _apply_hud_binding() -> void:
	if player_hud == null:
		return
	if player_hud is CanvasLayer:
		(player_hud as CanvasLayer).layer = PLAYER_HUD_LAYER
	if player_hud is ShipAmmoHud:
		var player := get_player_ship()
		if player is Ship:
			(player_hud as ShipAmmoHud).subject = player
