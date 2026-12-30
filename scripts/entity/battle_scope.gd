class_name BattleScope
extends RefCounted

## 多井战斗宿主的节点归属查询。宿主装配时把 META_HOST 写到子树每个节点；
## 之后热路径只做一次 meta 读取，动态子节点沿父链回退。街机 Ground 不带 meta，行为不变。

const META_HOST := &"battle_host"
const META_ENTITY_ID := &"battle_entity_id"

static var _damage_source_stack: Array = []


static func bind_tree(root: Node, host: Node) -> void:
	if root == null or host == null:
		return
	root.set_meta(META_HOST, host)
	for child in root.get_children():
		bind_tree(child, host)


static func host_of(node: Node) -> Node:
	if node == null or not is_instance_valid(node):
		return null
	var direct: Variant = node.get_meta(META_HOST) if node.has_meta(META_HOST) else null
	if direct != null and is_instance_valid(direct):
		return direct as Node
	var walk := node.get_parent()
	while walk != null:
		var found: Variant = walk.get_meta(META_HOST) if walk.has_meta(META_HOST) else null
		if found != null and is_instance_valid(found):
			return found as Node
		walk = walk.get_parent()
	return null


## 宿主托管物理步：节点自己的 _process/_physics_process 不再推进，由宿主显式 step_battle。
static func is_manual(node: Node) -> bool:
	var host := host_of(node)
	return host != null and bool(host.get("manual_stepping"))


## 无人观察的井（L1/L2）关闭声音、爆炸与光束粒子，只保留碰撞与命中检测；街机无宿主节点不静音。
static func is_muted(node: Node) -> bool:
	var host := host_of(node)
	return host != null and bool(host.get("presentation_muted"))


## CombatDamage.apply_to 把受击来源压栈后再调用 hit；同步调用保证命中回调读到同一次攻击的来源，
## 同时保持 Combatant.hit(value, type) 的旧签名，街机子类和测试覆写无需改动。
static func push_damage_source(source: Variant) -> void:
	_damage_source_stack.append(source)


static func pop_damage_source() -> void:
	if not _damage_source_stack.is_empty():
		_damage_source_stack.remove_at(_damage_source_stack.size() - 1)


static func current_damage_source() -> Variant:
	return _damage_source_stack.back() if not _damage_source_stack.is_empty() else null


## 宿主可挂受击闸门（例如防务停战/互保规则）：命中结算前按当前关系复核，在途弹与激光同样即时失效。
static func damage_allowed(target: Object, source: Variant) -> bool:
	if source == null or not (target is Node):
		return true
	var host := host_of(target as Node)
	if host != null and host.has_method("allows_damage"):
		return bool(host.call("allows_damage", target, source))
	return true


static func entity_id_of(node: Object) -> StringName:
	if node == null or not is_instance_valid(node) or not (node is Node):
		return &""
	return StringName(String((node as Node).get_meta(META_ENTITY_ID, "")))


static func set_entity_id(node: Node, id: StringName) -> void:
	if node != null:
		if id.is_empty():
			node.remove_meta(META_ENTITY_ID)
		else:
			node.set_meta(META_ENTITY_ID, id)


## 新的伤害来源字典；宿主会在写入事件时补齐井、tick、序号与目标信息。
static func make_source(kind: StringName, attacker: Node, team: int, extra: Dictionary = {}) -> Dictionary:
	var source := {
		"source_kind": kind,
		"confidence": "exact",
		"attacker_id": attacker.get_instance_id() if is_instance_valid(attacker) else 0,
		"attacker_name": String(attacker.name) if is_instance_valid(attacker) else "",
		"attacker_key": entity_id_of(attacker) if is_instance_valid(attacker) else &"",
		"team": team,
	}
	for key in extra:
		source[key] = extra[key]
	return source


## 把一次真实扣盾/扣血交给宿主记入归因事件流。没有宿主的街机场景直接忽略。
static func record_damage(
	target: Object,
	source: Variant,
	requested: float,
	mitigated: int,
	shield_damage: float,
	hull_damage: int,
	hp_before: int,
	hp_after: int,
	shield_before: float,
	shield_after: float,
	damage_type: int,
	lethal: bool
) -> Dictionary:
	if target == null or not is_instance_valid(target) or not (target is Node):
		return {}
	var host := host_of(target as Node)
	if host == null or not host.has_method("record_damage_event"):
		return {}
	var details := {
		"requested": requested,
		"mitigated": mitigated,
		"shield_damage": shield_damage,
		"hull_damage": hull_damage,
		"hp_before": hp_before,
		"hp_after": hp_after,
		"shield_before": shield_before,
		"shield_after": shield_after,
		"damage_type": damage_type,
		"lethal": lethal,
	}
	if source is Dictionary:
		return host.call("record_damage_event", target, source, details)
	if source is StringName or source is String:
		return host.call("record_damage_event", target, {"source_kind": StringName(String(source))}, details)
	return host.call("record_damage_event", target, {}, details)
