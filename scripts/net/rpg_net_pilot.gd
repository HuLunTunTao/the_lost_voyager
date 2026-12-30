extends "res://scripts/entity/ship/pilot.gd"

## 多人权威端的远程玩家舰驾驶员：
## - 在线：poll_command 返回最近一次通过 RpgAuthoritySession 校验并按序应用的权威 ShipCommand；
## - 断线托管（autopilot_evacuate）：不删除舰船，改由本驾驶员生成向井外撤离的 ShipCommand（满推力、不开火），
##   舰船仍留在 BattlefieldHost 中随权威时钟推进并继续受击；重连后 set_evacuating(false) 恢复权威输入。
## 由 RpgSessionAuthorityPort 生成并挂到远程操作者舰上（spawn_ship 的 assigned_pilot 路径，不改 Ship/BattlefieldHost 文件）。
const ShipInput := preload("res://scripts/net/rpg_ship_input.gd")

var ship_id: StringName = &""
var operator_id: StringName = &""
var evacuating: bool = false
var input_count: int = 0
var last_input: Dictionary = {}
## 托管撤离状态：从井中心向外（带确定性小幅摆动），若记录了威胁点则远离威胁点。
var evacuate_origin: Vector2 = Vector2.ZERO
var threat_position: Vector2 = Vector2.ZERO
var has_threat: bool = false
var _evac_steps: int = 0


func _init() -> void:
	command = ShipCommand.new()


## 应用一条权威校验过的 ShipCommand 纯数据输入（只允许白名单字段，见 RpgShipInput.sanitize）。
func set_authoritative_input(raw: Dictionary) -> Dictionary:
	var normalized := ShipInput.sanitize(raw)
	ShipInput.apply_to_command(command, normalized)
	last_input = normalized
	input_count += 1
	return normalized


## 断线：切到托管撤离指令；清空开火与旧推进意图，避免离线后仍按最后输入开火。
func set_evacuating(on: bool) -> void:
	if evacuating == on:
		return
	evacuating = on
	_evac_steps = 0
	command.fire_slots.fill(false)
	command.fire_held.fill(false)
	command.thrusting = false
	command.thrust_strength = 0.0
	command.brake_strength = 0.0
	command.brake_only = false
	if on:
		threat_position = Vector2.ZERO
		has_threat = false


## 记录撤离时远离的威胁点（可选；不设置则远离井中心）。
func set_threat(position: Vector2) -> void:
	threat_position = position
	has_threat = position.is_finite()


func poll_command(ship: Node2D) -> ShipCommand:
	if not evacuating:
		return command
	return _evacuate_command(ship)


func _evacuate_command(ship: Node2D) -> ShipCommand:
	var pos := Vector2.ZERO
	if ship != null and is_instance_valid(ship):
		pos = ship.position
	var dir := Vector2.RIGHT
	if has_threat:
		var away := pos - threat_position
		if away.length_squared() > 1.0:
			dir = away.normalized()
	elif pos.length_squared() > 1.0:
		dir = pos.normalized()
	# 确定性小幅摆动，避免与残骸/边界完全共线；每步只依赖本驾驶员已轮询步数。
	_evac_steps += 1
	var phase := 0.22 * sin(float(_evac_steps) * 0.055)
	dir = dir.rotated(phase)
	command.aim_direction = dir
	command.thrusting = true
	command.thrust_strength = 1.0
	command.brake_strength = 0.0
	command.brake_only = false
	command.fire_slots.fill(false)
	command.fire_held.fill(false)
	return command
