class_name LaserWeapon
extends Weapon

## 光束武器。伤害类型是 ENERGY；发射方式仍是 LASER（持续射线，要对准）。
## Original LaserGun is hold-to-fire and deals damage_per_second every physics
## frame (laser_gun.tscn = 300). One press sustains that beam for 1.0s
## (original has no shot length; 1s matches the requested 0.8–1.0s floor).
## VFX: scene/vfx/laser_beam (MIT script/scene, project ion_spark.svg).

const BEAM_SCENE: PackedScene = preload("res://scene/vfx/laser_beam/laser_beam.tscn")
## 与动能弹相同的命中层：船体 + 岩石。
const HIT_MASK: int = 6
const SUSTAIN_SECONDS: float = 1.0
const DEFAULT_DAMAGE_PER_SECOND: float = 300.0
## 世界像素。炮台挂在缩放父节点下，必须除以 global_scale，否则看起来只有一半长。
const WORLD_BEAM_LENGTH: float = 2400.0

var display_name: String = "聚焦激光"
var damage_per_second: float = DEFAULT_DAMAGE_PER_SECOND
var color: Color = Color(0.3, 0.65, 1.0, 1.0)
var _world_beam_length: float = WORLD_BEAM_LENGTH

var _beam: LaserBeam2D
var _firing_team_id: int = 0
var _damage_accum: float = 0.0
var _sustain_left: float = 0.0
var _beam_pulse_serial: int = 0


func configure_from_loadout(def: WeaponLoadout) -> void:
	super.configure_from_loadout(def)
	if def == null:
		return
	if def.damage > 0:
		damage_per_second = float(def.damage)
	color = def.color
	if def.max_range > 0.0:
		_world_beam_length = maxf(WORLD_BEAM_LENGTH, def.max_range)


func _ready() -> void:
	_ensure_beam()
	_refresh_idle_process()


func _needs_physics_effect() -> bool:
	return _sustain_left > 0.0


func _do_fire(owner_ship: Node, _direction: Vector2, team_id: int) -> void:
	_firing_team_id = team_id
	_damage_accum = 0.0
	_sustain_left = SUSTAIN_SECONDS
	_prepare_beam(owner_ship, team_id)
	set_physics_process(true)
	_broadcast_casting(true)


func _physics_process(delta: float) -> void:
	if BattleScope.is_manual(self):
		return
	if CombatReplay.uses_fixed_tick or _sustain_left <= 0.0:
		super._physics_process(delta)
	if _sustain_left <= 0.0:
		return
	var started := _Probe.begin()
	_sustain_left -= delta
	if _is_damage_authority() and _beam != null and _beam.is_casting:
		_tick_damage(delta)
	if _sustain_left <= 0.0:
		_broadcast_casting(false)
		_refresh_idle_process()
	_Probe.end(&"LaserWeapon.physics", started)


## 多井宿主固定步：先冷却/弹药回复，再按引擎树序（武器先于子节点光束）推进光束与逐帧伤害。
## 无人观察只关闭绘制批次，LaserBeam2D 仍在自己的 World2D 里做射线命中。
func step_battle(delta: float) -> void:
	_tick_supply(delta)
	if _sustain_left > 0.0:
		_sustain_left -= delta
		if _is_damage_authority() and _beam != null and _beam.is_casting:
			_tick_damage(delta)
		if _sustain_left <= 0.0:
			_broadcast_casting(false)
			_refresh_idle_process()
	if BattleScope.is_manual(self) and _beam != null and _beam.is_casting:
		_beam.call("_physics_process", delta)


## 观察状态切换时把光束线/粒子输出改挂到本井的表现批次（无人井为 no-op 接收器）。
func rebind_presentation_batch(batch) -> void:
	_ensure_beam()
	if _beam == null:
		return
	_beam.set("_batch", batch)
	if batch != null and _beam.has_method("_hide_local_vfx"):
		_beam.call("_hide_local_vfx")
	_beam.set_physics_process(false if BattleScope.is_manual(self) else _beam.is_casting)


func stop_casting() -> void:
	_sustain_left = 0.0
	_refresh_idle_process()
	_broadcast_casting(false)


## 读档恢复未完成光束的剩余持续时间、整数伤害余数、发射方与光束延伸进度；
## 光束命中缓存由宿主在所有舰船行写回后调用 refresh_battle_beam() 按当前炮口射线重建。
func restore_battle_state(sustain_left: float, damage_accum: float, firing_team: int = -1,
		beam_target: Vector2 = Vector2.ZERO, pulse_serial: int = -1) -> void:
	_ensure_beam()
	_damage_accum = damage_accum
	_sustain_left = maxf(0.0, sustain_left)
	if firing_team >= 0:
		_firing_team_id = firing_team
	if pulse_serial >= 0:
		_beam_pulse_serial = pulse_serial
	_broadcast_casting(_sustain_left > 0.0)
	if _beam != null and _sustain_left > 0.0 and beam_target != Vector2.ZERO:
		_beam.set("target_position", beam_target)
	_refresh_idle_process()


func export_battle_beam() -> Dictionary:
	if _beam == null:
		return {"target_position": Vector2.ZERO, "pulse_serial": _beam_pulse_serial}
	return {"target_position": _beam.get("target_position"), "pulse_serial": _beam_pulse_serial}


## 宿主所有舰船行恢复完成后刷新当前光束命中缓存，避免读档后第一帧使用空命中状态。
func refresh_battle_beam() -> void:
	if _beam != null and _beam.is_casting:
		_beam.call("cast_beam")


func _broadcast_casting(casting: bool) -> void:
	# 复制端也执行舰毁清理，只能关闭本地光束，不能向权威端发 RPC。
	if is_inside_tree() and is_multiplayer_authority() and multiplayer.multiplayer_peer != null:
		_set_casting.rpc(casting, _firing_team_id)
	else:
		_set_casting(casting, _firing_team_id)


@rpc("authority", "call_local", "reliable")
func _set_casting(casting: bool, team_id: int = 0) -> void:
	_ensure_beam()
	if _beam == null:
		return
	_beam.skip_team_id = team_id
	var owner := _find_owner_ship()
	if casting:
		_sync_beam_length()
		_beam.clear_exceptions()
		_add_owner_exception(owner)
	if casting:
		if not BattleScope.is_muted(self):
			JetAudio.event(&"laser", global_position, owner is Ship and owner.use_player_pilot, self)
	elif is_instance_valid(JetAudio.service):
		JetAudio.service.world.stop_beam(self)
	_beam.is_casting = casting
	# 多井宿主手动推进光束；LaserBeam2D 的 set_is_casting 会重新打开引擎物理，必须立即关掉。
	if BattleScope.is_manual(self):
		_beam.set_physics_process(false)


func _prepare_beam(owner_ship: Node, team_id: int) -> void:
	_ensure_beam()
	if _beam == null:
		return
	_beam.collision_mask = HIT_MASK
	_beam.skip_team_id = team_id
	_sync_beam_length()
	_beam.clear_exceptions()
	_add_owner_exception(owner_ship)


func _tick_damage(delta: float) -> void:
	if _beam == null or not _beam.is_hitting():
		return
	var collider: Object = _beam.hit_collider()
	if collider == null:
		return
	if collider.get("team_id") == _firing_team_id:
		return
	if not collider.has_method("hit"):
		return
	_damage_accum += damage_per_second * delta
	var whole := int(_damage_accum)
	if whole <= 0:
		return
	_damage_accum -= float(whole)
	_beam_pulse_serial += 1
	var source := build_damage_source(_find_owner_ship(), &"laser", _firing_team_id, {"pulse_serial": _beam_pulse_serial})
	CombatDamage.apply_to(collider, float(whole), damage_type, source)


func _add_owner_exception(owner: Node) -> void:
	if _beam == null or owner == null:
		return
	if owner is CollisionObject2D:
		_beam.add_exception(owner)
	if owner.has_method("host_body"):
		var body: Variant = owner.call("host_body")
		if body is CollisionObject2D and body != owner:
			_beam.add_exception(body)
			for child in body.get_children():
				if child != owner and child.is_in_group("station_turret") and child is CollisionObject2D:
					_beam.add_exception(child as CollisionObject2D)


func _ensure_beam() -> void:
	if _beam != null:
		return
	_beam = get_node_or_null("LaserBeam2D") as LaserBeam2D
	if _beam == null:
		_beam = BEAM_SCENE.instantiate() as LaserBeam2D
		_beam.name = "LaserBeam2D"
		add_child(_beam)
	_beam.collision_mask = HIT_MASK
	_beam.enabled = false
	if BattleScope.is_manual(self):
		_beam.set_physics_process(false)
	_sync_beam_length()


func _sync_beam_length() -> void:
	if _beam == null:
		return
	var scl := 1.0
	if _beam.is_inside_tree():
		scl = maxf(absf(_beam.global_scale.x), 0.05)
	_beam.max_length = _world_beam_length / scl
