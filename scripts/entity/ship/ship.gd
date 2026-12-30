class_name Ship
extends Combatant

const FighterExhaust := preload("res://scripts/entity/ship/fighter_exhaust.gd")
const _Probe := preload("res://scripts/debug/perf_probe.gd")
const _Replay := preload("res://scripts/debug/combat_replay.gd")
const _JetAudio := preload("res://scripts/audio/jet_audio.gd")

## 舰体：读 Pilot 的 ShipCommand，负责转向、推进、开火、受击。
## 原生 NPC 和联机读取 cooling_remaining（剩余散热余量）与 heat_ratio。

@export var loadout: ShipLoadout
@export var explosion: PackedScene
@export var use_player_pilot: bool = false
@export var npc_profile: NpcProfile
@export var guard_target_path: NodePath
@export var player_frames: SpriteFrames
@export var npc_frames: SpriteFrames
@export var hull_tint: Color = Color.WHITE
## 禁用推进器升温，供无限续航场景使用。
@export var overheat_disabled: bool = false
## 无限弹药：开火不扣弹，冷却仍生效。
@export var infinite_ammo: bool = false
## 武器系统总开关：关闭时禁止开火、立即中断光束并隐藏 HUD 武器槽，不重置弹药与冷却。
@export var weapons_armed: bool = true

@onready var sprite: AnimatedSprite2D = $RotationNode/AnimatedSprite2D
@onready var _exhaust: FighterExhaust = sprite.get_node_or_null("Exhaust") as FighterExhaust
@onready var rotation_node: Node2D = $RotationNode

var rotation_speed: float:
	get:
		return loadout.rotation_speed if loadout != null else 10.0
var propulsion_acceleration: float:
	get:
		return loadout.propulsion_acceleration if loadout != null else 100.0
var heat_capacity: float:
	get:
		return loadout.heat_capacity if loadout != null else 100.0
var cooling_remaining: float = 100.0
var overheated: bool = false
var heat_ratio: float:
	get:
		return clampf(1.0 - cooling_remaining / heat_capacity, 0.0, 1.0) if heat_capacity > 0.0 else 0.0
var zeta: float:
	get:
		return loadout.zeta if loadout != null else 25.0
var hp_max: int:
	get:
		return loadout.hp_max if loadout != null else 150
## 运行时 HP。改血量上限请改 loadout.hp_max（或换一份 ShipLoadout），不要改节点上的 hp。
var hp: int = 150
var shield_max: float:
	get:
		return loadout.shield_max if loadout != null else 0.0
var shield: float = 0.0
var shield_regen_delay: float:
	get:
		return loadout.shield_regen_delay if loadout != null else 3.0
var shield_regen_per_sec: float:
	get:
		return loadout.shield_regen_per_sec if loadout != null else 80.0
var _since_last_hit: float = 999.0
var is_dead: bool = false

var toward_direction: Vector2 = Vector2.RIGHT
var is_thrusting: bool = false
var thrust_strength: float = 1.0
var brake_strength: float = 0.0
var _reversing: bool = false
var _brake_only: bool = false
var _jet_direction: Vector2 = Vector2.ZERO
var audio_power := 0.0
var _thrust_audio_active: bool = false

var _missile_mask := 0
var weapon_slots: Array[WeaponSlot] = []
## 由生成方在入树前配置，驾驶员随后由船体节点持有。
var assigned_pilot: Pilot
var _pilot: Pilot

var is_in_black_hole: bool = false
var on_safe_area: bool = true

var _flash_left: float = 0.0
var _cached_hull_max_length: float = -1.0
var _sprite_thrust_frame: int = -1
## 上一物理帧贴墙接触法线（由 move_and_slide 汇总），用于阻断向墙喷气。
var _wall_contact_normal: Vector2 = Vector2.ZERO

signal died
signal weapons_armed_changed(armed: bool)


func _ready() -> void:
	super._ready()
	add_to_group("plane")
	_apply_loadout()
	_apply_visuals()
	_setup_weapon_slots()
	_setup_pilot()
	if not use_player_pilot:
		var pickup := get_node_or_null("Area2D") as Area2D
		if pickup:
			pickup.monitoring = false
			pickup.monitorable = false


func facing_direction() -> Vector2:
	return Vector2.from_angle(rotation_node.rotation)


## 圆形用直径；非圆用碰撞体最长边。无碰撞时退回精灵包围盒。
func hull_max_length() -> float:
	if _cached_hull_max_length > 0.0:
		return _cached_hull_max_length
	var cs := get_node_or_null("CollisionShape2D") as CollisionShape2D
	if cs != null and cs.shape != null and not cs.disabled:
		var length := _shape_max_length(cs.shape)
		var scl := cs.global_scale
		_cached_hull_max_length = length * maxf(absf(scl.x), absf(scl.y))
		return _cached_hull_max_length
	if sprite and sprite.sprite_frames:
		var tex := sprite.sprite_frames.get_frame_texture(sprite.animation, sprite.frame)
		if tex:
			var sz := tex.get_size() * sprite.global_scale.abs()
			_cached_hull_max_length = maxf(sz.x, sz.y)
			return _cached_hull_max_length
	_cached_hull_max_length = 46.0
	return _cached_hull_max_length


func hull_radius() -> float:
	return hull_max_length() * 0.5


func _shape_max_length(shape: Shape2D) -> float:
	if shape is CircleShape2D:
		return (shape as CircleShape2D).radius * 2.0
	if shape is CapsuleShape2D:
		var cap := shape as CapsuleShape2D
		return cap.height + cap.radius * 2.0
	if shape is RectangleShape2D:
		var rect := (shape as RectangleShape2D).size
		return maxf(rect.x, rect.y)
	if shape is ConvexPolygonShape2D:
		return _polygon_max_length((shape as ConvexPolygonShape2D).points)
	if shape is ConcavePolygonShape2D:
		return _polygon_max_length((shape as ConcavePolygonShape2D).segments)
	return 46.0


func _polygon_max_length(points: PackedVector2Array) -> float:
	if points.is_empty():
		return 46.0
	var min_p := points[0]
	var max_p := points[0]
	for p in points:
		min_p = min_p.min(p)
		max_p = max_p.max(p)
	var size := max_p - min_p
	return maxf(size.x, size.y)


func speed() -> float:
	return velocity.length()


func _apply_loadout() -> void:
	if loadout == null:
		loadout = ShipLoadout.make_default()
	hp = loadout.hp_max
	shield = loadout.shield_max
	_since_last_hit = 999.0
	cooling_remaining = loadout.heat_capacity
	overheated = false


func _apply_visuals() -> void:
	if team_id == 0 and player_frames:
		sprite.sprite_frames = player_frames
	elif team_id != 0 and npc_frames:
		sprite.sprite_frames = npc_frames
	if sprite.sprite_frames and sprite.sprite_frames.has_animation(&"jet0"):
		sprite.animation = &"jet0"
	sprite.frame = 0
	_sprite_thrust_frame = 0
	var paint := sprite.get_node_or_null("FactionPaint") as Sprite2D
	if paint == null:
		# 巡洋舰沿用独立的舰体和引擎资源。
		rotation_node.modulate = hull_tint
		return
	paint.visible = hull_tint != Color.WHITE or team_id != 0
	paint.self_modulate = hull_tint if hull_tint != Color.WHITE else Color("#ff3845")


func _setup_weapon_slots() -> void:
	weapon_slots.clear()
	var found: Array[WeaponSlot] = []
	for child in rotation_node.get_children():
		if child is WeaponSlot:
			found.append(child)
	found.sort_custom(func(a, b): return String(a.name) < String(b.name))
	var weapon_defs: Array[WeaponLoadout] = loadout.weapons if loadout else []
	if weapon_defs.size() < 4:
		weapon_defs = ShipLoadout.make_default().weapons
	for i in found.size():
		if i < weapon_defs.size() and weapon_defs[i] != null:
			found[i].apply_definition(weapon_defs[i])
		weapon_slots.append(found[i])
		if not found[i].weapon_changed.is_connected(_refresh_missile_mask):
			found[i].weapon_changed.connect(_refresh_missile_mask)
	_refresh_missile_mask()


# 只有导弹要处理松开事件。换装时刷新，普通舰船无需逐帧读取武器对象。
func _refresh_missile_mask() -> void:
	_missile_mask = 0
	for i in mini(4, weapon_slots.size()):
		if weapon_slots[i].weapon is MissileWeapon:
			_missile_mask |= 1 << i


func _exit_tree() -> void:
	_thrust_audio_active = false
	_JetAudio.release_owner(self)
	super._exit_tree()


func _setup_pilot() -> void:
	if use_player_pilot:
		_pilot = PlayerMousePilot.new()
	elif assigned_pilot != null:
		_pilot = assigned_pilot
		assigned_pilot = null
	elif npc_profile != null:
		var npc := NpcPilot.new()
		npc.profile = npc_profile
		if not guard_target_path.is_empty():
			npc.set_guard_target(get_node_or_null(guard_target_path))
		_pilot = npc
	else:
		_pilot = IdlePilot.new()
	_pilot.name = "Pilot"
	add_child(_pilot)


func set_player_controlled(on: bool) -> void:
	if on == use_player_pilot and _pilot != null:
		if on and _pilot is PlayerMousePilot:
			return
		if not on and not (_pilot is PlayerMousePilot):
			return
	use_player_pilot = on
	if _pilot != null and is_instance_valid(_pilot):
		remove_child(_pilot)
		_pilot.queue_free()
		_pilot = null
	_setup_pilot()


## 替换指令来源（联网权威端接管的远程玩家舰、掉线托管撤离等）：只换驾驶员，不移除舰船、不重置状态。
## 传入 null 时退回空闲驾驶员；外部 Pilot 每次 poll_command 返回的 ShipCommand 与本地玩家/NPC 走同一物理与武器路径。
func set_command_source(source: Pilot) -> void:
	if source != null and source == _pilot:
		return
	if _pilot != null and is_instance_valid(_pilot):
		remove_child(_pilot)
		_pilot.queue_free()
		_pilot = null
	use_player_pilot = source is PlayerMousePilot
	if source == null:
		source = IdlePilot.new()
	if source.get_parent() != null:
		source.get_parent().remove_child(source)
	_pilot = source
	_pilot.name = "Pilot"
	add_child(_pilot)


func _process(delta: float) -> void:
	if _Replay.uses_fixed_tick or BattleScope.is_manual(self):
		return
	_tick_combat(delta)


func _physics_process(delta: float) -> void:
	if BattleScope.is_manual(self) or not _Replay.uses_fixed_tick:
		return
	_tick_combat(delta)


## 多井宿主显式推进一步：船体指令/移动/开火之后，按树序推进本舰各武器（含光束与冷却回复）。
func step_battle(delta: float) -> void:
	if is_dead:
		return
	_tick_combat(delta)
	if is_dead:
		return
	for slot in weapon_slots:
		if is_instance_valid(slot) and is_instance_valid(slot.weapon):
			slot.weapon.step_battle(delta)


func _tick_combat(delta: float) -> void:
	if is_dead:
		return
	var profiling := _Probe.enabled
	var started := _Probe.begin() if profiling else 0
	var cmd: ShipCommand
	if _Replay.mode == _Replay.Mode.PLAYBACK:
		cmd = _Replay.command_for(name)
	else:
		cmd = _combat_command()
	if _Replay.mode == _Replay.Mode.RECORD:
		_Replay.record(name, cmd)
	_apply_drive_command(cmd)
	_toward_aim(delta)
	_try_fire(cmd, delta)
	var move_started := _Probe.begin() if profiling else 0
	_move(delta)
	if profiling:
		_Probe.end(&"Ship.move_collision", move_started)
	_damp(delta)
	_tick_shield(delta)
	if _flash_left > 0.0:
		_tick_flash(delta)
	if profiling:
		_Probe.end(&"Ship.process", started)


func _combat_command() -> ShipCommand:
	return _pilot.poll_command(self) if _pilot else ShipCommand.new()


func _apply_drive_command(cmd: ShipCommand) -> void:
	_brake_only = cmd.brake_only
	toward_direction = cmd.aim_direction
	brake_strength = clampf(cmd.brake_strength, 0.0, 1.0) if is_finite(cmd.brake_strength) else 0.0
	is_thrusting = cmd.thrusting and brake_strength == 0.0
	thrust_strength = cmd.thrust_strength


func _toward_aim(delta: float) -> void:
	if toward_direction.length_squared() < 0.0001:
		return
	var angle := toward_direction.angle()
	var max_step := rotation_speed * delta
	var current := rotation_node.rotation
	var delta_angle := wrapf(angle - current, -PI, PI)
	rotation_node.rotation = current + clampf(delta_angle, -max_step, max_step)


func set_weapons_armed(armed: bool) -> void:
	if weapons_armed == armed:
		return
	weapons_armed = armed
	if not weapons_armed:
		for slot in weapon_slots:
			if is_instance_valid(slot) and is_instance_valid(slot.weapon) and slot.weapon is LaserWeapon:
				(slot.weapon as LaserWeapon).stop_casting()
			elif is_instance_valid(slot) and slot.weapon is MissileWeapon:
				slot.weapon.cancel_lock()
	elif use_player_pilot and PlayerInputService != null:
		# 收起武器期间按下的开火键不得在展开瞬间积压补发。
		PlayerInputService.discard_pending_presses(self)
	weapons_armed_changed.emit(weapons_armed)


func toggle_weapons_armed() -> bool:
	set_weapons_armed(not weapons_armed)
	return weapons_armed


func export_weapon_ammo() -> Array[int]:
	var saved: Array[int] = [-1, -1, -1, -1]
	for i in mini(4, weapon_slots.size()):
		var slot := weapon_slots[i]
		if is_instance_valid(slot) and is_instance_valid(slot.weapon):
			saved[i] = slot.weapon.ammo
	return saved


func apply_weapon_ammo(saved: Array[int]) -> void:
	for i in mini(mini(4, weapon_slots.size()), saved.size()):
		if saved[i] < 0:
			continue
		var slot := weapon_slots[i]
		if is_instance_valid(slot) and is_instance_valid(slot.weapon):
			slot.weapon.restore_ammo(saved[i])


func _try_fire(cmd: ShipCommand, delta: float = 0.0) -> void:
	if not weapons_armed:
		return
	# 命令没有开火时不查元数据；同一条指令的齐射共享开火前朝向。
	var direction := Vector2.ZERO
	var triggers := cmd.fire_slots
	for i in mini(4, mini(weapon_slots.size(), triggers.size())):
		if _missile_mask & (1 << i):
			if not bool(get_meta(&"bench_block_fire", false)):
				var missile := weapon_slots[i].weapon as MissileWeapon
				var held := i < cmd.fire_held.size() and cmd.fire_held[i]
				missile.tick_trigger(self, facing_direction(), team_id, held, triggers[i], delta, _pilot is NpcPilot)
		elif triggers[i]:
			if direction == Vector2.ZERO:
				if bool(get_meta(&"bench_block_fire", false)):
					return
				direction = facing_direction()
			weapon_slots[i].try_fire(direction, team_id)


func _tick_heat(delta: float, thrust_amount: float) -> void:
	var capacity := heat_capacity
	if overheat_disabled or capacity <= 0.0:
		cooling_remaining = capacity
		overheated = false
		return
	# 满热后必须先散热到一半，避免持续按住时在临界值反复切换。
	if thrust_amount > 0.0:
		cooling_remaining = maxf(0.0, cooling_remaining - loadout.heat_per_second * thrust_amount * delta)
	else:
		cooling_remaining = minf(capacity, cooling_remaining + loadout.cooling_per_second * delta)
	if cooling_remaining <= 0.0:
		overheated = true
	elif cooling_remaining >= capacity * 0.5:
		overheated = false


func _move(delta: float) -> void:
	var thrust_amount := clampf(thrust_strength, 0.0, 1.0) if is_thrusting else 0.0
	_jet_direction = toward_direction
	var acceleration := propulsion_acceleration
	if brake_strength > 0.0:
		thrust_amount = brake_strength
		# 一次按住只切换一次阶段，避免倒车产生的速度被下一帧当成待消除的惯性。
		_reversing = not _brake_only and (_reversing or velocity.is_zero_approx())
		if _reversing:
			_jet_direction = -facing_direction()
			acceleration *= loadout.reverse_multiplier
		else:
			var ratio := minf(velocity.length() / maxf(loadout.full_brake_speed, 1.0), 1.0)
			acceleration *= loadout.brake_multiplier * lerpf(0.5, 1.0, ratio)
			_jet_direction = -velocity.normalized()
	else:
		_reversing = false
	if thrust_amount > 0.0 and _wall_contact_normal.length_squared() > 0.0001:
		# 贴墙时禁止朝墙体内喷气，避免顶墙卡死。
		if _jet_direction.dot(_wall_contact_normal) < -0.1:
			is_thrusting = false
			thrust_amount = 0.0
	_tick_heat(delta, thrust_amount)
	if thrust_amount > 0.0:
		# 紧急制动始终保留全部制动力，停稳后的倒车才受限。
		var output := thrust_amount
		if overheated and (brake_strength <= 0.0 or _reversing):
			acceleration *= loadout.overheated_thrust_ratio
			output *= loadout.overheated_thrust_ratio
		if _exhaust:
			# 制动沿惯性方向排气，倒车沿机头排气。必须在速度被消减前取方向。
			if _reversing:
				output *= loadout.reverse_multiplier
			var plume := Vector2.DOWN
			if brake_strength > 0.0:
				plume = (-_jet_direction).rotated(-rotation_node.rotation - sprite.rotation)
			_exhaust.target = (plume * output).snappedf(1.0 / 32.0)
		_set_thrust_frame(0 if brake_strength > 0.0 else 1)
		var impulse := acceleration * thrust_amount * delta
		if brake_strength > 0.0 and not _reversing:
			velocity = velocity.move_toward(Vector2.ZERO, impulse)
		else:
			velocity += _jet_direction * impulse
		audio_power = output
		if not _thrust_audio_active:
			_set_thrust_audio(true)
	else:
		if _exhaust:
			_exhaust.target = Vector2.ZERO
		_set_thrust_frame(0)
		if _thrust_audio_active:
			_set_thrust_audio(false)
		audio_power = 0.0
	_slide_step(delta)
	_apply_wall_slide_relief(delta)
	notify_transform_changed()


## 多井宿主可在一帧内补多个固定步。move_and_slide 内部使用引擎帧长，
## 只在碰撞求解期间换算速度，随后把滑动后的速度还原为模拟秒单位。
func _slide_step(delta: float) -> void:
	var frame := get_physics_process_delta_time() if Engine.is_in_physics_frame() else get_process_delta_time()
	if not BattleScope.is_manual(self) or frame <= 0.0 or is_equal_approx(frame, delta):
		move_and_slide()
		return
	if delta <= 0.0:
		return
	var scale_by := delta / frame
	var before := velocity
	velocity *= scale_by
	var collided := move_and_slide()
	velocity = velocity / scale_by if collided else before


func _apply_wall_slide_relief(delta: float) -> void:
	_wall_contact_normal = Vector2.ZERO
	var slide_count := get_slide_collision_count()
	if slide_count <= 0:
		return
	for i in slide_count:
		_wall_contact_normal += get_slide_collision(i).get_normal()
	if _wall_contact_normal.length_squared() < 0.0001:
		return
	_wall_contact_normal = _wall_contact_normal.normalized()
	if velocity.length_squared() >= 1225.0:
		return
	if (is_thrusting or brake_strength > 0.0) and _jet_direction.dot(_wall_contact_normal) < -0.1:
		is_thrusting = false
		_set_thrust_audio(false)
		if _exhaust:
			_exhaust.target = Vector2.ZERO
		_set_thrust_frame(0)
	velocity += _wall_contact_normal * minf(40.0, 120.0 * delta)


func _set_thrust_audio(active: bool) -> void:
	_thrust_audio_active = active
	if active and BattleScope.is_muted(self):
		_JetAudio.release_owner(self)
		return
	_JetAudio.sync_thrust(self, active)


## 结算冻结飞船前调用：禁用 process_mode 后不会再执行 _move 或 _exit_tree 的清理，
## 这里先关掉光束、取消导弹锁定并释放推进声源登记。
func release_combat_audio() -> void:
	_stop_laser_weapons()
	for slot in weapon_slots:
		if is_instance_valid(slot) and is_instance_valid(slot.weapon) and slot.weapon is MissileWeapon:
			(slot.weapon as MissileWeapon).cancel_lock()
	_set_thrust_audio(false)
	audio_power = 0.0
	if _exhaust != null:
		_exhaust.target = Vector2.ZERO


func _set_thrust_frame(frame: int) -> void:
	if sprite == null or _sprite_thrust_frame == frame:
		return
	_sprite_thrust_frame = frame
	sprite.frame = frame


func _damp(delta: float) -> void:
	# 低速阻尼不能越过零点，否则无法稳定进入倒车。
	velocity = velocity.move_toward(Vector2.ZERO, zeta * delta)


func is_combat_dead() -> bool:
	return is_dead


func _tick_shield(delta: float) -> void:
	var maximum := shield_max
	if is_dead or maximum <= 0.0:
		return
	_since_last_hit += delta
	if shield == maximum or _since_last_hit < shield_regen_delay:
		return
	if shield >= maximum:
		shield = maximum
		return
	shield = minf(maximum, shield + shield_regen_per_sec * delta)


func hit(value, damage_type: CombatDamage.Type = CombatDamage.Type.UNTYPED) -> void:
	if is_dead or invincible:
		return
	var source: Variant = BattleScope.current_damage_source()
	## UNTYPED（黑洞/危险区）不吃甲；武器命中带 KINETIC/ENERGY/EXPLOSIVE。
	var dmg := CombatDamage.mitigated(float(value), damage_type, loadout)
	var hp_before := hp
	var shield_before := shield
	_since_last_hit = 0.0
	var protected := shield > 0.0
	var remain := float(dmg)
	if shield > 0.0 and remain > 0.0:
		var taken := minf(shield, remain)
		shield -= taken
		remain -= taken
	if remain > 0.0:
		hp = max(0, hp - int(round(remain)))
	if dmg > 0 and is_inside_tree() and not BattleScope.is_muted(self):
		var cue := &"hurt" if use_player_pilot else &"metal"
		if protected:
			cue = &"break" if shield <= 0.0 else &"shield"
		_JetAudio.event(cue, global_position, use_player_pilot)
	_hit_feedback()
	var lethal := hp <= 0
	# 归因只在真实扣盾或扣血时登记；零伤害命中不产生受击事件。
	var shield_lost := shield_before - shield
	var hull_lost := hp_before - hp
	if shield_lost > 0.0 or hull_lost > 0:
		BattleScope.record_damage(self, source, float(value), dmg, shield_lost, hull_lost,
			hp_before, hp, shield_before, shield, int(damage_type), lethal)
	if lethal:
		_die()


func add_hp(value) -> void:
	if is_dead:
		return
	hp = mini(hp_max, hp + int(value))


func add_cooling(size) -> void:
	cooling_remaining = minf(heat_capacity, cooling_remaining + float(size))


func enter_black_hole() -> void:
	while is_in_black_hole and not is_dead:
		hit(5)
		await get_tree().create_timer(0.5).timeout


func danger_area_hit(value) -> void:
	while not on_safe_area and not is_dead:
		hit(value)
		await get_tree().create_timer(0.3).timeout


func _on_area_2d_body_entered(body: Node2D) -> void:
	if not is_multiplayer_authority():
		return
	if body is Item:
		body.player_touch(self)


func _hit_feedback() -> void:
	_flash()


func _flash() -> void:
	took_hit.emit()
	if sprite == null:
		return
	sprite.modulate = Color(1.0, 0.45, 0.45, 1.0)
	_flash_left = 0.18


func _stop_laser_weapons() -> void:
	for slot in weapon_slots:
		if not is_instance_valid(slot) or slot.weapon == null:
			continue
		if slot.weapon is LaserWeapon:
			(slot.weapon as LaserWeapon).stop_casting()


func _tick_flash(delta: float) -> void:
	if _flash_left <= 0.0 or sprite == null:
		return
	_flash_left -= delta
	if _flash_left > 0.0:
		return
	_flash_left = 0.0
	sprite.modulate = Color.WHITE


func _die() -> void:
	_apply_death()
	queue_free()


func _apply_death() -> void:
	is_dead = true
	_notify_combat_state_changed()
	set_process(false)
	_stop_laser_weapons()
	collision_layer = 0
	collision_mask = 0
	_flash_left = 0.0
	sprite.visible = false
	_thrust_audio_active = false
	_JetAudio.release_owner(self)
	if BattleScope.is_muted(self):
		died.emit()
		return
	_JetAudio.event(&"ship", global_position, use_player_pilot)
	if explosion:
		# 多井宿主内的舰毁特效必须落在本井，不能借用全局 current_scene。
		var battle_host := BattleScope.host_of(self)
		var host := battle_host if battle_host != null else get_tree().current_scene
		if host == null:
			host = get_tree().root
		# 舰毁优先占爆炸名额，齐射粒子让路。
		ExplosionFx.play_at(host, global_position, 1.0, 3.0, false, 1.0, true)
	died.emit()
