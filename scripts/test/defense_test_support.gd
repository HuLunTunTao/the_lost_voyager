class_name DefenseTestSupport
extends RefCounted

## 防务回归测试夹具：政策桩（保护贸易开关与版本）与新局注入。
## 协调方接入 UniverseState.trade_policy / defense 前，测试用 meta 显式注入；若 UniverseState 已声明对应字段，
## 同时写入可写的空字段，使被测代码始终读到同一权威实例。

class PolicyBookStub:
	extends RefCounted
	var wells: Dictionary = {}
	var versions: Dictionary = {}

	func set_policy(well_id: StringName, enabled: bool, version: int = 1) -> void:
		wells[well_id] = enabled
		versions[well_id] = version

	func protects(well_id: StringName) -> bool:
		return bool(wells.get(well_id, false))

	func version(well_id: StringName) -> int:
		return int(versions.get(well_id, 0))

	func effective_source(well_id: StringName, _policy_id: StringName = &"") -> Dictionary:
		return {"well": well_id, "version": version(well_id), "value": protects(well_id)}

static func property_of(obj: Object, field: String) -> Dictionary:
	if obj == null:
		return {}
	for row in obj.get_property_list():
		if String(row.get("name", "")) == field and int(row.get("usage", 0)) & PROPERTY_USAGE_SCRIPT_VARIABLE:
			return row
	return {}

static func new_world(protected_wells: Array = [], policy_versions: Dictionary = {}) -> Dictionary:
	var s := UniverseState.create_new()
	var stub := PolicyBookStub.new()
	for well_id in protected_wells:
		stub.set_policy(StringName(well_id), true, int(policy_versions.get(well_id, 1)))
	s.set_meta("trade_policy", stub)
	# UniverseState 已注入 trade_policy 字段时直接写入桩对象，使被测代码读取同一权威实例（字段优先于 meta）。
	if not property_of(s, "trade_policy").is_empty():
		s.set("trade_policy", stub)
	var d: Variant = load("res://scripts/rpg/rpg_defense.gd").new()
	d.setup(s)
	# 若 UniverseState 已接入 defense 字段则写入权威字段（覆盖未 setup 的占位对象），否则回退 meta 注入。
	if not property_of(s, "defense").is_empty():
		s.set("defense", d)
	s.set_meta("defense", d)
	return {"s": s, "d": d, "policy": stub}

static func make_player_leader(s: UniverseState, government: StringName = &"qiming_civil") -> void:
	if s.governance.governments.has(government):
		s.governance.governments[government].leader = &"player"
