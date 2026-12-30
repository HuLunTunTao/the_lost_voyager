class_name NpcPilot
extends Pilot

const _Probe := preload("res://scripts/debug/perf_probe.gd")
const _Platform := preload("res://scripts/combat/combat_platform.gd")
const _Rng := preload("res://scripts/debug/sim_rng.gd")
const _MODE_NAMES: PackedStringArray = ["IDLE", "ATTACK", "FLEE", "GUARD", "RETURN", "TRAVEL"]

## 战斗 NPC 驾驶员：把配置和受击交给原生 NpcController，再写出 ShipCommand。
## 没有脚本决策。原生类缺失或运行失败时只留下中性命令。

@export var profile: NpcProfile

var home_position: Vector2 = Vector2.ZERO
var guard_target: Node2D
var formation
var formation_slot: int = 0
var escort
var escort_slot: int = 0
var low_cooling: bool = false
var full_poll_count: int = 0
var _rng: RandomNumberGenerator
var _native_controller: NpcController
var _native_quarantined: bool = false
var native_last_error: String = ""
var native_failure_count: int = 0
static var native_created: int = 0
static var native_errors: int = 0
## 最近一次原生控制器选中的目标被宿主交战规则闸门拒绝（停战/互保等）时置真，供测试/诊断与射击抑制。
var target_gate_denied: bool = false
var target_gate_denied_ticks: int = 0


func _ready() -> void:
	if profile == null:
		profile = NpcProfile.new()
	_rng = _Rng.stream(_stream_name())
	if _Platform.missing_native(&"NpcController"):
		_native_failure("NpcController unavailable")
		return
	_native_controller = NpcController.new()
	var initial := "Idle"
	if profile.duty == NpcProfile.Duty.GUARD or escort != null:
		initial = "Guard"
	if formation != null:
		initial = "Travel"
	if not _native_controller.setup(profile, _rng, initial):
		_native_failure("NpcController setup failed: " + _native_controller.get_last_error())
		return
	native_created += 1
	_connect_host_hit()


## 多井宿主里的同名舰必须各自拥有独立随机流；随机流名带井 ID，避免两井共享 RNG 状态。
func _stream_name() -> String:
	var ship_name := str(get_parent().name if get_parent() else name)
	var host := BattleScope.host_of(self)
	if host != null:
		return "npc_phase:%s:%s" % [str(host.get("well_id")), ship_name]
	return "npc_phase:%s" % ship_name


func active_decision_backend() -> String:
	if _native_quarantined:
		return "disabled"
	return "native" if _native_controller != null else "unavailable"


func native_inspect() -> Dictionary:
	return _native_controller.inspect() if _native_controller != null else {}


## 原生 NpcController 检查点：控制器内部状态由原生 snapshot_state() 输出（对象引用为持久实体键），
## 再附 NpcPilot 上下文里的场景引用（guard_target/formation/escort，同样只写持久键）。
func native_checkpoint() -> Dictionary:
	if _native_controller == null:
		return {}
	var state: Variant = _native_controller.call(&"snapshot_state")
	if not (state is Dictionary) or (state as Dictionary).is_empty():
		return {}
	var out := (state as Dictionary).duplicate(true)
	out["npc_context"] = {
		"guard_target_key": _persistent_key(guard_target),
		"formation_key": _persistent_key(formation),
		"escort_key": _persistent_key(escort),
		"formation_slot": formation_slot,
		"escort_slot": escort_slot,
	}
	return out


## 读档/恢复：按持久实体键解析上下文引用并写回原生控制器；不存在/死亡目标由原生校验清理。
func native_restore_checkpoint(state: Dictionary, ship: Node2D, refs: Dictionary) -> bool:
	if _native_controller == null or state.is_empty() or ship == null or not is_instance_valid(ship):
		return false
	var context: Variant = state.get("npc_context", {})
	if context is Dictionary:
		var ctx := context as Dictionary
		formation_slot = int(ctx.get("formation_slot", formation_slot))
		escort_slot = int(ctx.get("escort_slot", escort_slot))
		guard_target = _resolve_context_ref(ctx.get("guard_target_key", ""), refs) as Node2D
		formation = _resolve_context_ref(ctx.get("formation_key", ""), refs)
		escort = _resolve_context_ref(ctx.get("escort_key", ""), refs)
	var ok: bool = bool(_native_controller.call(&"restore_state", state, ship, refs))
	if not ok:
		return false
	if state.get("home", null) is Vector2:
		home_position = state["home"]
	low_cooling = bool(state.get("low_cooling", low_cooling))
	full_poll_count = int(state.get("full_polls", full_poll_count))
	return true


func _persistent_key(node: Variant) -> String:
	if node == null or not is_instance_valid(node) or not (node is Node):
		return ""
	var key := String(BattleScope.entity_id_of(node as Node))
	if key.is_empty():
		key = String((node as Node).name)
	return key


func _resolve_context_ref(key: Variant, refs: Dictionary) -> Node:
	var ref_key := String(key)
	if ref_key.is_empty():
		return null
	var node: Variant = null
	if refs.has(ref_key):
		node = refs[ref_key]
	elif refs.has(StringName(ref_key)):
		node = refs[StringName(ref_key)]
	else:
		return null
	if node == null or not is_instance_valid(node) or not (node is Node):
		return null
	if node is Ship and (node as Ship).is_dead:
		return null
	if node is Combatant and (node as Combatant).is_combat_dead():
		return null
	return node as Node


func set_formation(new_formation, slot: int) -> void:
	formation = new_formation
	formation_slot = slot
	if _native_controller != null:
		_native_controller.transition("Travel")


func set_escort(new_escort, slot: int) -> void:
	escort = new_escort
	escort_slot = slot
	if is_instance_valid(new_escort):
		var protectee = new_escort.get("protectee")
		if protectee != null:
			set_guard_target(protectee)
	if _native_controller != null:
		_native_controller.transition("Guard")


func set_guard_target(node) -> void:
	if not is_instance_valid(node):
		guard_target = null
		return
	guard_target = node as Node2D


func current_mode_name() -> String:
	if _native_controller == null:
		return "IDLE"
	var mode: int = _native_controller.get_mode()
	if mode < 0 or mode >= _MODE_NAMES.size():
		return "IDLE"
	return _MODE_NAMES[mode]


## 保护对象死后 queue_free，必须清掉，否则下一帧会把已释放 Object 传给类型形参。
func live_guard_target() -> Node2D:
	if not is_instance_valid(guard_target):
		guard_target = null
		return null
	if guard_target is Ship and (guard_target as Ship).is_dead:
		guard_target = null
		return null
	# 太空站/建筑被毁后仍留在场景里；保留引用以便恢复后继续守卫，但暂停围绕残骸机动。
	if guard_target is Combatant and (guard_target as Combatant).is_combat_dead():
		return null
	return guard_target


func poll_command(ship: Node2D) -> ShipCommand:
	if _native_quarantined or _native_controller == null:
		return _neutral_command()
	var started := _Probe.begin() if _Probe.enabled else 0
	# 录制时驾驶员随物理帧运行；渲染 delta 会让高刷新率下的决策时钟变慢。
	# 多井宿主总是按绝对 60Hz 固定步推进，不使用节点自身的引擎 delta（节点可能不参与引擎进程）。
	var delta := 1.0 / 60.0
	var battle_host := BattleScope.host_of(self)
	if battle_host != null:
		delta = float(battle_host.call("step_delta"))
	elif CombatReplay.uses_fixed_tick:
		delta = get_physics_process_delta_time()
	else:
		delta = get_process_delta_time()
	if not _native_controller.poll(ship, self, command, delta, Weapon.block_laser_and_melee):
		_native_failure("NpcController poll failed: " + _native_controller.get_last_error())
	_enforce_target_gate(ship)
	# 返航时船头转向中心，持续倒车会把舰船推向场外。
	command.brake_only = command.brake_strength > 0 and profile != null and profile.arena_radii.z > 0 and current_mode_name() == "RETURN"
	if _Probe.enabled:
		_Probe.end(&"NpcPilot.poll_command", started)
	return command


## 已锁定目标闸门：原生控制器在感知冷却/2 秒锁定期内可能继续保留刚刚被停战或互保禁止的目标。
## 这里在发出 ShipCommand 前复核宿主 target_gate：拒绝时清除本步射击、停止光束并解除导弹锁定，
## 下一 tick 允许后由原生控制器重新开火。
func _enforce_target_gate(ship: Node2D) -> void:
	target_gate_denied = false
	var battle_host := BattleScope.host_of(self)
	if battle_host == null or _native_controller == null or not (ship is Combatant):
		return
	var gate: Variant = battle_host.get("target_gate")
	if not (gate is Callable) or not (gate as Callable).is_valid():
		return
	var info: Dictionary = _native_controller.inspect()
	if info.is_empty():
		return
	var target_id := int(info.get("primary_target_id", 0))
	if target_id == 0:
		target_id = int(info.get("target_id", 0))
	if target_id == 0:
		return
	var target: Variant = instance_from_id(target_id)
	if not (target is Combatant) or not bool(battle_host.call("allows_target", ship as Combatant, target as Combatant)):
		target_gate_denied = true
		target_gate_denied_ticks += 1
		for i in mini(4, command.fire_slots.size()):
			command.fire_slots[i] = false
			command.fire_held[i] = false
		var owner_ship := ship as Ship
		for slot in owner_ship.weapon_slots:
			if not is_instance_valid(slot) or not is_instance_valid(slot.weapon):
				continue
			if slot.weapon is LaserWeapon:
				(slot.weapon as LaserWeapon).stop_casting()
			elif slot.weapon is MissileWeapon:
				(slot.weapon as MissileWeapon).cancel_lock()


func _connect_host_hit() -> void:
	var host := get_parent()
	if not (host is Ship):
		return
	var ship := host as Ship
	if not ship.took_hit.is_connected(_on_host_hit):
		ship.took_hit.connect(_on_host_hit)


func _on_host_hit() -> void:
	if _native_controller != null:
		_native_controller.notify_hit()


func _neutral_command() -> ShipCommand:
	if command == null:
		command = ShipCommand.new()
	if not command.aim_direction.is_finite() or command.aim_direction.length_squared() < 0.0001:
		command.aim_direction = Vector2.RIGHT
	command.thrusting = false
	command.brake_strength = 0.0
	command.brake_only = false
	command.fire_slots.resize(4)
	command.fire_slots.fill(false)
	command.fire_held.resize(4)
	command.fire_held.fill(false)
	return command


func _native_failure(message: String) -> void:
	if _native_quarantined:
		return
	_native_quarantined = true
	native_last_error = message
	native_failure_count += 1
	native_errors += 1
	_native_controller = null
	_neutral_command()
	push_error("NpcPilot native: " + message)
	if _Platform.missing_native(&"NpcController") and is_inside_tree():
		get_tree().quit(2)


func _exit_tree() -> void:
	# 多井宿主在主视口与后台 SubViewport 之间迁移物理根时会短暂离树；此时保留原生控制器与目标锁定。
	var battle_host := BattleScope.host_of(self)
	if battle_host != null and is_instance_valid(battle_host):
		var root: Variant = battle_host.get("well_root")
		if root != null and is_instance_valid(root) and (root as Node).has_meta(&"battle_reparenting"):
			return
	_native_controller = null
