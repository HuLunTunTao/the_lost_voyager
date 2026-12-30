class_name StationTurret
extends Combatant

## 固定炮台：底座不动，炮塔 360° 转向，自动打附近非同队舰。
## 自己有碰撞和 HP，被打掉只废这一座，不拆整栋站。
## 场景缩放是 0.5：父节点太空站为 2，镜头为 1，炮塔每个纹素正好 1 个屏幕像素。

signal wrecked

const SLOT_SCRIPT: GDScript = preload("res://scripts/entity/ship/weapon_slot.gd")
const SHIP_GROUP := &"plane"
const _Roster := preload("res://scripts/ground/combat_roster.gd")
const _Probe := preload("res://scripts/debug/perf_probe.gd")
const _Hull := preload("res://scripts/entity/ship/npc/npc_hull.gd")
const TARGET_REFRESH_EVERY := 3

## 仅使用配装中的三类伤害抗性；留空时无减免。
@export var armor: ShipLoadout
@export var hp_max: int = 280
@export var engage_radius: float = 2000.0
@export var turn_speed: float = 5.0
@export var rest_angle: float = 0.0
@export var align_deg: float = 10.0
@export var debris_modulate: Color = Color(0.45, 0.45, 0.45, 0.85)
## 无限弹药：开火不扣弹，冷却仍生效。
@export var infinite_ammo: bool = false

@onready var rotation_node: Node2D = $RotationNode

## 不写成 Array[WeaponSlot]：headless / 循环依赖时 `is WeaponSlot` 会假阴性。
var weapon_slots: Array = []
var hp: int = 280
var is_destroyed: bool = false

var _flash_tween: Tween
var _cached_target: Ship
var _roster = null
var _scan_age: int = 0
var player_controlled: bool = false


func _ready() -> void:
	super._ready()
	collision_layer = 4
	collision_mask = 0
	hp = hp_max
	add_to_group("station_turret")
	if rotation_node == null:
		rotation_node = get_node_or_null("RotationNode") as Node2D
	var station := get_parent()
	if station is SpaceStation:
		team_id = (station as SpaceStation).team_id
	if rotation_node:
		rotation_node.rotation = rest_angle
	_setup_slots()


func is_combat_dead() -> bool:
	return is_destroyed


func hit(value, damage_type: CombatDamage.Type = CombatDamage.Type.UNTYPED) -> void:
	if is_destroyed or invincible:
		return
	var source: Variant = BattleScope.current_damage_source()
	var hp_before := hp
	var mitigated := CombatDamage.mitigated(float(value), damage_type, armor)
	hp = maxi(0, hp - mitigated)
	_flash()
	if hp <= 0:
		wreck()
	if hp_before > hp:
		BattleScope.record_damage(self, source, float(value), mitigated, 0.0, hp_before - hp,
			hp_before, hp, 0.0, 0.0, int(damage_type), hp <= 0)


func wreck() -> void:
	if is_destroyed:
		return
	is_destroyed = true
	player_controlled = false
	_notify_combat_state_changed()
	_cached_target = null
	_stop_laser_weapons()
	wrecked.emit()
	if _flash_tween != null and _flash_tween.is_valid():
		_flash_tween.kill()
	modulate = debris_modulate
	collision_layer = 0
	collision_mask = 0
	set_physics_process(false)
	var col := get_node_or_null("CollisionShape2D") as CollisionShape2D
	if col:
		col.set_deferred("disabled", true)
	_Hull.bump_epoch(self)


func restore() -> void:
	if _flash_tween != null and _flash_tween.is_valid():
		_flash_tween.kill()
	is_destroyed = false
	_notify_combat_state_changed()
	hp = hp_max
	modulate = Color.WHITE
	collision_layer = 4
	collision_mask = 0
	set_physics_process(true)
	var col := get_node_or_null("CollisionShape2D") as CollisionShape2D
	if col:
		col.disabled = false
		col.set_deferred("disabled", false)
	_Hull.bump_epoch(self)


func _stop_laser_weapons() -> void:
	for slot in weapon_slots:
		if slot == null or not is_instance_valid(slot):
			continue
		var weapon: Variant = slot.get("weapon")
		if weapon is LaserWeapon:
			(weapon as LaserWeapon).stop_casting()


func _flash() -> void:
	if is_destroyed:
		return
	took_hit.emit()
	if BattleScope.is_muted(self):
		return
	if _flash_tween != null and _flash_tween.is_valid():
		_flash_tween.kill()
	modulate = Color(1.0, 0.55, 0.55, 1.0)
	_flash_tween = create_tween()
	_flash_tween.tween_property(self, "modulate", Color.WHITE, 0.18)


func host_body() -> CollisionObject2D:
	var node: Node = get_parent()
	while node:
		if node is CollisionObject2D:
			return node as CollisionObject2D
		node = node.get_parent()
	return null


func facing_direction() -> Vector2:
	if rotation_node == null:
		return Vector2.RIGHT
	return Vector2.from_angle(rotation_node.rotation)


func _setup_slots() -> void:
	weapon_slots.clear()
	if rotation_node == null:
		rotation_node = get_node_or_null("RotationNode") as Node2D
	if rotation_node == null:
		rotation_node = Node2D.new()
		rotation_node.name = "RotationNode"
		add_child(rotation_node)
	## 用工厂而不是 .tres：避免和 laser_weapon 场景在 _ready 里互相 load。
	var loadout := ShipLoadout.make_default()
	var defs: Array = loadout.weapons if loadout else []
	for i in 2:
		var slot_name := "WeaponSlot%d" % i
		var slot: Node = rotation_node.get_node_or_null(slot_name)
		if slot == null:
			slot = SLOT_SCRIPT.new()
			slot.name = slot_name
			rotation_node.add_child(slot)
		elif slot.get_script() != SLOT_SCRIPT:
			slot.set_script(SLOT_SCRIPT)
		weapon_slots.append(slot)
		if i < defs.size() and slot.has_method("apply_definition"):
			slot.apply_definition(defs[i])


func _physics_process(delta: float) -> void:
	if BattleScope.is_manual(self):
		return
	_step_battle(delta)


## 多井宿主固定步：炮台转向/选敌/开火后，按树序推进本炮台武器（冷却、光束）。
func step_battle(delta: float) -> void:
	_step_battle(delta)
	for slot in weapon_slots:
		if is_instance_valid(slot) and is_instance_valid(slot.weapon):
			slot.weapon.step_battle(delta)


func _step_battle(delta: float) -> void:
	if is_destroyed or rotation_node == null:
		return
	if player_controlled:
		_player_control(delta)
		return
	var target := _current_target()
	var want := rest_angle
	if target:
		want = (target.global_position - global_position).angle()
	var delta_a := wrapf(want - rotation_node.rotation, -PI, PI)
	rotation_node.rotation += clampf(delta_a, -turn_speed * delta, turn_speed * delta)
	if target == null:
		return
	var off := absf(rad_to_deg(wrapf(want - rotation_node.rotation, -PI, PI)))
	if off > align_deg:
		return
	if bool(get_meta(&"bench_block_fire", false)):
		return
	var dir := facing_direction()
	var skip_beams := Weapon.block_laser_and_melee
	for slot in weapon_slots:
		if skip_beams and is_instance_valid(slot) and is_instance_valid(slot.weapon):
			var w: Weapon = slot.weapon
			if w is LaserWeapon or w is MeleeWeapon:
				continue
		slot.try_fire(dir, team_id)


func _player_control(delta: float) -> void:
	var want := rotation_node.rotation
	if get_window() and get_window().has_focus():
		want = PlayerInputService.current_aim_direction(self).angle()
	var delta_a := wrapf(want - rotation_node.rotation, -PI, PI)
	rotation_node.rotation += clampf(delta_a, -turn_speed * delta, turn_speed * delta)
	if bool(get_meta(&"bench_block_fire", false)):
		return
	if get_window() == null or not get_window().has_focus():
		return
	var dir := facing_direction()
	var skip_beams := Weapon.block_laser_and_melee
	for i in weapon_slots.size():
		var slot = weapon_slots[i]
		if slot == null or not is_instance_valid(slot) or not is_instance_valid(slot.weapon):
			continue
		var weapon: Weapon = slot.weapon
		if skip_beams and (weapon is LaserWeapon or weapon is MeleeWeapon):
			continue
		if not PlayerInputService.consume_fire_slot(self, i):
			continue
		slot.try_fire(dir, team_id)


func _current_target() -> Ship:
	_scan_age += 1
	var phase := int(get_instance_id() % TARGET_REFRESH_EVERY)
	var refresh := _cached_target == null or ((_scan_age + phase) % TARGET_REFRESH_EVERY) == 0
	if refresh:
		var started := _Probe.begin()
		_cached_target = _nearest_enemy()
		_Probe.end(&"StationTurret.nearest_enemy", started)
		return _cached_target
	var live := _live_cached_target()
	if live == null:
		var started := _Probe.begin()
		_cached_target = _nearest_enemy()
		_Probe.end(&"StationTurret.nearest_enemy", started)
		return _cached_target
	_cached_target = live
	return _cached_target


func _live_cached_target() -> Ship:
	if not is_instance_valid(_cached_target) or _cached_target.is_dead or _cached_target.team_id == team_id:
		_cached_target = null
		return null
	if global_position.distance_squared_to(_cached_target.global_position) > engage_radius * engage_radius:
		_cached_target = null
		return null
	return _cached_target


func _nearest_enemy() -> Ship:
	if not is_inside_tree():
		return null
	var parent := get_parent()
	if parent is SpaceStation:
		var station := parent as SpaceStation
		if station.cached_roster() != null:
			return station.nearest_hostile_for(self)
	var roster = _cached_roster()
	if roster:
		return roster.nearest_hostile_ship(global_position, team_id, engage_radius)
	var best: Ship = null
	var best_d := engage_radius
	for node in get_tree().get_nodes_in_group(SHIP_GROUP):
		if not (node is Ship):
			continue
		var ship := node as Ship
		if ship.is_dead or ship.team_id == team_id:
			continue
		var d := global_position.distance_to(ship.global_position)
		if d < best_d:
			best_d = d
			best = ship
	return best


func _cached_roster():
	if _roster != null:
		return _roster
	_roster = _Roster.from_node(self)
	return _roster
