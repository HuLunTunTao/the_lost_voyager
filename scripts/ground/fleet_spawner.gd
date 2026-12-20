class_name FleetSpawner
extends Node2D

## 按阵营刷初始舰和增援。挂到 Ground 下，把船丢进 spawn_parent（默认兄弟 Arena）。
## WAVES：定时波次增援；REPLACE：舰毁后延迟在舰队 home 同槽补员，维持场上数量。

enum ReinforcementMode {
	WAVES, ## 定时波次增援
	REPLACE, ## 摧毁后延迟在舰队 home 同槽补员（Showcase 默认）
}

const _Rng := preload("res://scripts/debug/sim_rng.gd")
const FLEET_SPAWN_RECIPE := &"fleet_spawn_recipe"
const FLEET_UID := &"fleet_uid"

signal ship_spawned(ship: Ship, is_cruiser: bool, is_wave: bool)
signal ship_replaced(ship: Ship, is_cruiser: bool)
signal wave_spawned(team: int, wave_index: int, count: int)
signal unit_died(uid: String, team: int, kind: String, pos: Vector2, recipe: Dictionary)

@export var fighter_scene: PackedScene = preload("res://scene/entity/ship/ship.tscn")
@export var cruiser_scene: PackedScene = preload("res://scene/entity/ship/battlecruiser_ship.tscn")
@export var fighter_profile: NpcProfile
@export var guard_profile: NpcProfile
@export var spawn_parent_path: NodePath = NodePath("../Arena")
@export var team_count: int = 3
@export var home_radius: float = 1680.0
@export var initial_fighters: int = 48
@export var initial_cruisers: int = 2
@export var guards_per_team: int = 0
@export var fighter_hp: int = 12000
@export var cruiser_hp: int = 18000
@export var team_tints: Array[Color] = [
	Color(0.55, 0.78, 1.0, 1.0),
	Color(1.0, 0.42, 0.42, 1.0),
	Color(0.32, 1.0, 0.48, 1.0),
]
@export var blue_frames: SpriteFrames
@export var red_frames: SpriteFrames
## 增援模式：波次增援，或摧毁后原地同型补员。
@export var reinforcement_mode: ReinforcementMode = ReinforcementMode.REPLACE:
	set(value):
		reinforcement_mode = value
		_sync_process()
@export var reinforcing: bool = true:
	set(value):
		reinforcing = value
		_sync_process()
@export var wave_min: int = 5
@export var wave_max: int = 10
@export var wave_interval: float = 20.0
@export var wave_first_delay: float = 12.0
@export var wave_team_stagger: float = 5.0
## REPLACE 模式：舰毁爆炸后延迟多少秒在舰队 home 补员。
@export var replace_delay_sec: float = 0.5
## 生成舰禁用推进器升温（综合测试用）。
@export var spawn_overheat_disabled: bool = false
## 生成舰启用无限弹药（综合测试用，开火不扣弹，冷却仍生效）。
@export var spawn_infinite_ammo: bool = false
@export var spawn_initial_on_ready: bool = false

var spawned_ships: int = 0
var wave_ships: int = 0
var wave_index: Array[int] = []

var _wave_acc: Array[float] = []
var _serial: int = 0


func _ready() -> void:
	_ensure_team_slots()
	_sync_process()
	if spawn_initial_on_ready:
		spawn_initial()


func _process(delta: float) -> void:
	if reinforcing and reinforcement_mode == ReinforcementMode.WAVES:
		tick_waves(delta)


func spawn_host() -> Node:
	if not spawn_parent_path.is_empty():
		var found := get_node_or_null(spawn_parent_path)
		if found:
			return found
	return get_parent()


func team_home(team: int) -> Vector2:
	var n := maxi(team_count, 1)
	return Vector2.from_angle(-PI * 0.5 + TAU * float(team) / float(n)) * home_radius


func spawn_initial() -> void:
	_ensure_team_slots()
	for team in team_count:
		_spawn_team_fleet(team)


func tick_waves(delta: float) -> void:
	if not reinforcing or reinforcement_mode != ReinforcementMode.WAVES:
		return
	_ensure_team_slots()
	for team in team_count:
		_wave_acc[team] += delta
		var due := wave_first_delay + float(team) * wave_team_stagger
		if wave_index[team] > 0:
			due = wave_interval
		if _wave_acc[team] < due:
			continue
		_wave_acc[team] = 0.0
		wave_index[team] += 1
		spawn_wave(team)


func spawn_wave(team: int) -> int:
	var rng := _Rng.stream("wave")
	var count := rng.randi_range(wave_min, wave_max)
	var home := team_home(team)
	var inward := -home.normalized() if home.length_squared() > 0.0001 else Vector2.DOWN
	var side := inward.rotated(PI * 0.5)
	var cruisers := 1 if count >= 8 and (rng.randi() % 3) == 0 else 0
	for i in count:
		_serial += 1
		var is_cruiser := i < cruisers
		var ring := 640.0 + float(i % 5) * 55.0
		var pos := home + inward.rotated(float(i) * 0.41) * ring + side * float((i % 3) - 1) * 40.0
		var ship_name := "T%d-W%d-%s-%d" % [
			team, wave_index[team], "Cruiser" if is_cruiser else "Fighter", _serial
		]
		spawn_ship(ship_name, team, fighter_profile, pos, NodePath(), is_cruiser, true)
		wave_ships += 1
	wave_spawned.emit(team, wave_index[team], count)
	return count


func spawn_ship(
		ship_name: String,
		team: int,
		profile: NpcProfile,
		pos: Vector2,
		guard_path: NodePath,
		is_cruiser: bool,
		is_wave: bool = false,
		uid: String = ""
	) -> Ship:
	var packed := cruiser_scene if is_cruiser else fighter_scene
	if packed == null:
		return null
	var ship := packed.instantiate() as Ship
	if ship == null:
		return null
	var host := spawn_host()
	if host == null:
		ship.free()
		return null
	ship.name = ship_name
	if uid.is_empty():
		uid = ship_name
	ship.set_meta(FLEET_UID, uid)
	ship.team_id = team
	ship.position = pos
	ship.npc_profile = profile
	ship.guard_target_path = guard_path
	ship.use_player_pilot = false
	if team >= 0 and team < team_tints.size():
		ship.hull_tint = team_tints[team]
	if not is_cruiser:
		if team == 1 and red_frames:
			ship.player_frames = red_frames
			ship.npc_frames = red_frames
		elif blue_frames:
			ship.player_frames = blue_frames
			ship.npc_frames = blue_frames
	_apply_hp(ship, is_cruiser)
	ship.overheat_disabled = spawn_overheat_disabled
	ship.infinite_ammo = spawn_infinite_ammo
	host.add_child(ship)
	var rot := ship.get_node_or_null("RotationNode") as Node2D
	var home := team_home(team)
	if rot and home.length_squared() > 0.0001:
		rot.rotation = (-home).angle()
	_register_managed_ship(ship, team, profile, guard_path, is_cruiser, uid)
	spawned_ships += 1
	ship_spawned.emit(ship, is_cruiser, is_wave)
	return ship


func stations_of(team: int) -> Array[SpaceStation]:
	var list: Array[SpaceStation] = []
	var host := spawn_host()
	if host == null:
		return list
	for child in host.get_children():
		if child is SpaceStation and (child as SpaceStation).team_id == team:
			list.append(child as SpaceStation)
	return list


func _spawn_team_fleet(team: int) -> void:
	var stations := stations_of(team)
	var home := team_home(team)
	var inward := -home.normalized() if home.length_squared() > 0.0001 else Vector2.DOWN
	var side := inward.rotated(PI * 0.5)
	for i in initial_cruisers:
		var pos := home + inward * 280.0 + side * (float(i) - 0.5) * 220.0
		var uid := "T%d-C-%d" % [team, i]
		spawn_ship(
			"T%d-Cruiser-%d" % [team, i], team, fighter_profile, pos, NodePath(), true, false, uid
		)
	for i in initial_fighters:
		var station: SpaceStation = stations[i % stations.size()] if not stations.is_empty() else null
		var guard := i < guards_per_team and station != null
		var profile := guard_profile if guard else fighter_profile
		var pos: Vector2
		var guard_path := NodePath()
		if guard:
			var count := ceili(float(mini(guards_per_team, initial_fighters) - i % stations.size()) / stations.size())
			var along := Vector2.UP.rotated(TAU * floorf(float(i) / stations.size()) / maxi(count, 1))
			var clearance := profile.guard_offset if profile else 90.0
			var world := station.guard_spawn_point(along, clearance + 32.0)
			var parent := station.get_parent() as Node2D
			pos = parent.to_local(world) if parent else world
			guard_path = station.get_path()
		else:
			var lane := (float(i) - float(initial_fighters - 1) * 0.5)
			pos = home + inward * 520.0 + side * lane * 70.0
		var uid := "T%d-F-%d" % [team, i]
		spawn_ship(
			"T%d-Fighter-%d" % [team, i], team, profile, pos, guard_path, false, false, uid
		)


func _register_managed_ship(
		ship: Ship,
		team: int,
		profile: NpcProfile,
		guard_path: NodePath,
		is_cruiser: bool,
		uid: String
	) -> void:
	ship.set_meta(FLEET_SPAWN_RECIPE, {
		"team": team,
		"profile": profile,
		"guard_path": guard_path,
		"is_cruiser": is_cruiser,
		"uid": uid,
	})
	ship.died.connect(_on_managed_ship_died.bind(ship), CONNECT_ONE_SHOT)


func _on_managed_ship_died(ship: Ship) -> void:
	if reinforcement_mode != ReinforcementMode.REPLACE or not reinforcing:
		return
	if ship == null or not is_instance_valid(ship):
		return
	if not ship.has_meta(FLEET_SPAWN_RECIPE):
		return
	var recipe: Dictionary = ship.get_meta(FLEET_SPAWN_RECIPE)
	var pos := ship.global_position
	var uid := String(ship.get_meta(FLEET_UID, ship.name))
	var kind := "cruiser" if bool(recipe.get("is_cruiser", false)) else "fighter"
	unit_died.emit(uid, int(recipe.get("team", 0)), kind, pos, recipe)
	_schedule_replace(recipe)


func _schedule_replace(recipe: Dictionary) -> void:
	if not is_inside_tree():
		return
	var delay := maxf(replace_delay_sec, 0.0)
	var timer := get_tree().create_timer(delay)
	timer.timeout.connect(_spawn_replace.bind(recipe), CONNECT_ONE_SHOT)


func _spawn_replace(recipe: Dictionary) -> void:
	if not is_inside_tree() or not reinforcing or reinforcement_mode != ReinforcementMode.REPLACE:
		return
	var team := int(recipe.get("team", 0))
	var is_cruiser := bool(recipe.get("is_cruiser", false))
	var profile := recipe.get("profile") as NpcProfile
	var guard_path: NodePath = recipe.get("guard_path", NodePath())
	if profile == null:
		profile = fighter_profile
	_serial += 1
	var kind := "Cruiser" if is_cruiser else "Fighter"
	var uid := String(recipe.get("uid", ""))
	var pos := _replace_spawn_pos(team, is_cruiser, uid)
	var ship_name := "T%d-R-%s-%d" % [team, kind, _serial]
	var ship := spawn_ship(ship_name, team, profile, pos, guard_path, is_cruiser, false, uid)
	if ship:
		ship_replaced.emit(ship, is_cruiser)


## REPLACE 补员位置：与初始舰队同 uid 槽位，在 team home 前方展开。
func _replace_spawn_pos(team: int, is_cruiser: bool, uid: String) -> Vector2:
	var home := team_home(team)
	var inward := -home.normalized() if home.length_squared() > 0.0001 else Vector2.DOWN
	var side := inward.rotated(PI * 0.5)
	var lane := _uid_spawn_lane(uid, is_cruiser)
	if is_cruiser:
		return home + inward * 280.0 + side * (lane - 0.5) * 220.0
	return home + inward * 520.0 + side * lane * 70.0


func _uid_spawn_lane(uid: String, is_cruiser: bool) -> float:
	var parts := uid.split("-")
	if parts.size() >= 3 and String(parts[2]).is_valid_int():
		var idx := int(parts[2])
		if is_cruiser:
			return float(idx)
		var n := maxi(initial_fighters, 1)
		return float(idx) - float(n - 1) * 0.5
	return float(hash(uid) % 1000) / 100.0 - 5.0


func _apply_hp(ship: Ship, is_cruiser: bool) -> void:
	var hp := cruiser_hp if is_cruiser else fighter_hp
	if hp <= 0:
		return
	if ship.loadout:
		ship.loadout = ship.loadout.duplicate()
	else:
		ship.loadout = ShipLoadout.make_default()
	ship.loadout.hp_max = hp


func _ensure_team_slots() -> void:
	var n := maxi(team_count, 0)
	while wave_index.size() < n:
		wave_index.append(0)
		_wave_acc.append(0.0)
	if wave_index.size() > n:
		wave_index.resize(n)
		_wave_acc.resize(n)


func _sync_process() -> void:
	set_process(reinforcing and reinforcement_mode == ReinforcementMode.WAVES and is_inside_tree())
