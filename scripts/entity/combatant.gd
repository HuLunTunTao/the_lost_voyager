class_name Combatant
extends CharacterBody2D

## 可被瞄准、开火、受击的单位。舰和建筑都挂在这一层。
## 建筑不写 velocity、不 move_and_slide，当作冻住的 CharacterBody2D。

const GROUP := &"combatant"

signal took_hit

var _team_id: int = 0
var _combat_roster
var _notified_cell: Vector2i

@export var team_id: int:
	get:
		return _team_id
	set(value):
		if _team_id == value:
			return
		_team_id = value
		if _combat_roster != null:
			_combat_roster.mark_team_dirty(self)
## 无敌：不受 hit 伤害（默认关）。
@export var invincible: bool = false


func _ready() -> void:
	motion_mode = MOTION_MODE_FLOATING
	add_to_group(GROUP)
	set_notify_transform(true)
	call_deferred("_register_with_ground_roster")


func _exit_tree() -> void:
	if _combat_roster != null:
		_combat_roster.unregister(self)
		_combat_roster = null


func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSFORM_CHANGED:
		notify_transform_changed()


func notify_transform_changed() -> void:
	if _combat_roster == null:
		return
	# 显式移动与引擎通知都可能先到；格内精确距离由查询实时读取。
	var cell := CombatRoster.cell_for(global_position)
	if cell != _notified_cell:
		_notified_cell = cell
		_combat_roster.mark_transform_dirty(self)


## 优先沿父链找所属战场的名册（多井宿主），找不到才退回组内首个 Ground（街机旧场景）。
func _first_ground_roster():
	if not is_inside_tree():
		return null
	var walk: Node = self
	while walk != null:
		if walk.is_in_group("ground") and walk.get("combat_roster") != null:
			return walk.get("combat_roster")
		walk = walk.get_parent()
	var ground := get_tree().get_first_node_in_group("ground")
	return ground.get("combat_roster") if ground != null else null


func _register_with_ground_roster() -> void:
	if not is_inside_tree() or _combat_roster != null:
		return
	var roster = _first_ground_roster()
	if roster != null:
		roster.register(self)


func _set_combat_roster(roster) -> void:
	_combat_roster = roster
	if roster != null:
		_notified_cell = CombatRoster.cell_for(global_position)


func _notify_combat_state_changed() -> void:
	if _combat_roster != null:
		_combat_roster.mark_combat_state_dirty(self)
		return
	var roster = _first_ground_roster()
	if roster != null:
		roster.mark_combat_state_dirty(self)


func is_combat_dead() -> bool:
	return false


func combat_velocity() -> Vector2:
	return velocity


func hit(_value, _damage_type: CombatDamage.Type = CombatDamage.Type.UNTYPED) -> void:
	pass


static func live(from) -> Combatant:
	if not is_instance_valid(from) or not (from is Combatant):
		return null
	var combatant := from as Combatant
	if combatant.is_combat_dead():
		return null
	return combatant
