class_name RpgShipInput
extends RefCounted

## ShipCommand 的线上纯数据表示与规范化（客户端提交 -> RpgAuthoritySession 校验 -> 权威端驾驶员消费）。
## 字段与 ShipCommand 一一对应：aim(Vector2) / thrusting / thrust_strength / brake_strength / brake_only /
## fire_slots(4 bool) / fire_held(4 bool)。协议允许 Vector2 等纯数据类型；所有数值必须有限。

const SLOT_COUNT := 4


static func from_command(cmd: ShipCommand) -> Dictionary:
	if cmd == null:
		return default_input()
	var slots: Array = []
	var held: Array = []
	for i in SLOT_COUNT:
		slots.append(bool(cmd.fire_slots[i]) if i < cmd.fire_slots.size() else false)
		held.append(bool(cmd.fire_held[i]) if i < cmd.fire_held.size() else false)
	return {
		"aim": cmd.aim_direction,
		"thrusting": bool(cmd.thrusting),
		"thrust_strength": float(cmd.thrust_strength),
		"brake_strength": float(cmd.brake_strength),
		"brake_only": bool(cmd.brake_only),
		"fire_slots": slots,
		"fire_held": held,
	}


static func default_input() -> Dictionary:
	return {
		"aim": Vector2.RIGHT,
		"thrusting": false,
		"thrust_strength": 0.0,
		"brake_strength": 0.0,
		"brake_only": false,
		"fire_slots": [false, false, false, false],
		"fire_held": [false, false, false, false],
	}


## 只接受白名单字段并规范化：未知字段丢弃、非有限数值归零、强度夹到 0..1、开火数组固定 4 格。
## 幂等；返回新字典（纯数据）。
static func sanitize(raw: Variant) -> Dictionary:
	var out := default_input()
	if not (raw is Dictionary):
		return out
	var src: Dictionary = raw
	var aim_raw: Variant = src.get("aim", null)
	if aim_raw is Vector2:
		var v: Vector2 = aim_raw
		if v.is_finite() and v.length_squared() > 0.000001:
			out["aim"] = v.normalized()
	elif aim_raw is int or aim_raw is float:
		var angle := float(aim_raw)
		if is_finite(angle):
			out["aim"] = Vector2.from_angle(angle)
	out["thrusting"] = bool(src.get("thrusting", false)) if (src.get("thrusting", false) is bool) else false
	out["thrust_strength"] = _unit_float(src.get("thrust_strength", 0.0))
	out["brake_strength"] = _unit_float(src.get("brake_strength", 0.0))
	out["brake_only"] = bool(src.get("brake_only", false)) if (src.get("brake_only", false) is bool) else false
	out["fire_slots"] = _slot_array(src.get("fire_slots", []))
	out["fire_held"] = _slot_array(src.get("fire_held", []))
	# 制动与推进互斥（与 Ship._apply_drive_command 一致：有制动时不再推进）。
	if float(out["brake_strength"]) > 0.0:
		out["thrusting"] = false
	return out


static func apply_to_command(cmd: ShipCommand, raw: Variant) -> ShipCommand:
	if cmd == null:
		return null
	var data := sanitize(raw)
	cmd.aim_direction = data["aim"]
	cmd.thrusting = bool(data["thrusting"])
	cmd.thrust_strength = float(data["thrust_strength"])
	cmd.brake_strength = float(data["brake_strength"])
	cmd.brake_only = bool(data["brake_only"])
	_assign_slots(cmd.fire_slots, data["fire_slots"])
	_assign_slots(cmd.fire_held, data["fire_held"])
	return cmd


static func _unit_float(value: Variant) -> float:
	if not (value is float or value is int):
		return 0.0
	var f := float(value)
	if not is_finite(f):
		return 0.0
	return clampf(f, 0.0, 1.0)


static func _slot_array(value: Variant) -> Array:
	var out: Array = [false, false, false, false]
	if value is Array:
		var arr: Array = value
		for i in mini(SLOT_COUNT, arr.size()):
			if arr[i] is bool:
				out[i] = arr[i]
	return out


static func _assign_slots(target: Array, values: Array) -> void:
	target.resize(SLOT_COUNT)
	for i in SLOT_COUNT:
		target[i] = bool(values[i]) if i < values.size() else false
