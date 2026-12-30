class_name MissileWeapon
extends Weapon

const Batch := preload("res://scripts/entity/ship/missile_batch.gd")
const TAP_SECONDS := 0.16

var display_name := "制导导弹"
var damage: int
var speed: float
var max_range: float
var color: Color
var lock_target: Combatant
var is_painting := false
var paint_from := Vector2.ZERO
var paint_to := Vector2.ZERO
var _pressed := false
var _duration := 0.0


func configure_from_loadout(def: WeaponLoadout) -> void:
	super.configure_from_loadout(def)
	damage = def.damage
	speed = def.bullet_speed
	max_range = def.max_range
	color = def.color
	cancel_lock()


func cancel_lock() -> void:
	lock_target = null
	is_painting = false
	_pressed = false
	_duration = 0.0


func has_lock() -> bool:
	return Combatant.live(lock_target) != null and lock_target.is_inside_tree() and not lock_target.is_queued_for_deletion()


func lock_status_text() -> String:
	if is_painting:
		return "瞄准中"
	return "已锁定" if has_lock() else ""


func _aim(ship: Ship, direction: Vector2, team: int) -> Combatant:
	paint_from = ship.global_position + direction * (ship.hull_radius() + 4.0)
	paint_to = ship.global_position + direction * max_range
	var ray := PhysicsRayQueryParameters2D.create(paint_from, paint_to, 6, [ship.get_rid()])
	var hit := ship.get_world_2d().direct_space_state.intersect_ray(ray)
	paint_to = hit.get("position", paint_to)
	var target := Combatant.live(hit.get("collider"))
	if target == null or target.team_id == team or ship.global_position.distance_to(target.global_position) > max_range:
		return null
	return target


func tick_trigger(ship: Ship, direction: Vector2, team: int, held: bool, just: bool,
		delta: float, npc: bool) -> void:
	if not held and not _pressed and not just and lock_target == null:
		return
	if not _valid_lock(ship, team):
		lock_target = null
	if held:
		_pressed = true
		_duration += delta
		is_painting = not has_lock() or _duration >= TAP_SECONDS
		if is_painting:
			_aim(ship, direction, team)
		return
	if _pressed:
		if is_painting:
			lock_target = _aim(ship, direction, team)
		else:
			try_fire(ship, direction, team)
		_pressed = false
		is_painting = false
		_duration = 0.0
	elif just:
		# 原生 NPC 发出单帧射击指令，仍需通过机头视线检查。
		if not has_lock():
			lock_target = _aim(ship, direction, team)
			if not npc:
				return
		try_fire(ship, direction, team)


func _valid_lock(ship: Node2D, team: int) -> bool:
	return has_lock() and lock_target.team_id != team and ship.global_position.distance_to(lock_target.global_position) <= max_range


func try_fire(ship: Node, direction: Vector2, team: int) -> bool:
	if not _valid_lock(ship, team):
		return false
	return super.try_fire(ship, direction, team)


func _do_fire(ship: Node, direction: Vector2, team: int) -> void:
	var battle_host := BattleScope.host_of(self)
	var batch: Variant = null
	if battle_host != null:
		# 多井宿主：每井一个导弹批次，落在本井 SubViewport 的 World2D 内。
		batch = battle_host.get("missile_batch")
	else:
		var host := get_tree().current_scene
		if host == null:
			host = get_tree().root
		batch = host.get_node_or_null("MissileBatch") as MissileSimulation
		if batch == null:
			batch = Batch.new()
			batch.name = "MissileBatch"
			host.add_child(batch)
	if batch == null:
		push_error("MissileWeapon: missing MissileBatch")
		cancel_lock()
		return
	var proximity := 28.0
	if lock_target is Ship:
		proximity += lock_target.hull_radius()
	var source := build_damage_source(ship, &"missile", team, {"volley": 6})
	if BattleScope.is_manual(self) and batch.has_method("battle_launch_volley"):
		# 多井宿主：齐射交给可快照的宿主导弹层（同一追踪/扫线/近炸规则），在途弹随检查点存取。
		var battle_volley := int(batch.call("battle_launch_volley", ship.global_position, direction * speed,
			ship, lock_target, proximity, team, damage, int(damage_type)))
		if battle_volley <= 0:
			push_error("BattleMissile rejected volley")
		else:
			source["volley_id"] = battle_volley
			batch.call("battle_note_volley_source", battle_volley, source, team, damage, int(damage_type))
			if not BattleScope.is_muted(self):
				JetAudio.event(&"missile", global_position, ship is Ship and ship.use_player_pilot)
	else:
		if not batch.launch_volley(ship.global_position, direction * speed, ship, lock_target, proximity, team, damage, damage_type):
			push_error("MissileSimulation rejected volley")
		else:
			if batch.has_method("note_volley_source"):
				batch.call("note_volley_source", source)
			if not BattleScope.is_muted(self):
				JetAudio.event(&"missile", global_position, ship is Ship and ship.use_player_pilot)
	cancel_lock()
