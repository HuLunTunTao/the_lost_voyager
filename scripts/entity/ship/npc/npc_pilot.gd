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


func _ready() -> void:
	if profile == null:
		profile = NpcProfile.new()
	_rng = _Rng.stream("npc_phase:%s" % str(get_parent().name if get_parent() else name))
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


func active_decision_backend() -> String:
	if _native_quarantined:
		return "disabled"
	return "native" if _native_controller != null else "unavailable"


func native_inspect() -> Dictionary:
	return _native_controller.inspect() if _native_controller != null else {}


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
	var delta := get_physics_process_delta_time() if CombatReplay.uses_fixed_tick else get_process_delta_time()
	if not _native_controller.poll(ship, self, command, delta, Weapon.block_laser_and_melee):
		_native_failure("NpcController poll failed: " + _native_controller.get_last_error())
	# 返航时船头转向中心，持续倒车会把舰船推向场外。
	command.brake_only = command.brake_strength > 0 and profile != null and profile.arena_radii.z > 0 and current_mode_name() == "RETURN"
	if _Probe.enabled:
		_Probe.end(&"NpcPilot.poll_command", started)
	return command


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
	_native_controller = null
