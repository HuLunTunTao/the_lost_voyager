class_name Building
extends Combatant

## 静态建筑：由若干 BuildingBlock（重叠白色矩形）拼外形，整栋共享 HP。
## 关卡里直接实例化本场景，复制/移动子块即可。blocks 非空时改为按数据生成（给测试用）。

signal destroyed

## 仅使用配装中的三类伤害抗性；留空时无减免。
@export var armor: ShipLoadout
@export var hp_max: int = 400
@export var debris_modulate: Color = Color(0.45, 0.45, 0.45, 0.85)
## 若填写，_ready 时用这些矩形重建子块（覆盖场景里摆好的块）。手摆关卡请留空。
@export var blocks: Array[Rect2] = []

var hp: int = 400
var is_destroyed: bool = false

var _flash_tween: Tween


func _ready() -> void:
	super._ready()
	collision_layer = 4
	collision_mask = 0
	hp = hp_max
	add_to_group("obstacle")
	if not blocks.is_empty():
		_clear_block_children()
		_build_blocks_from_rects(blocks)
	elif not _has_collision_shapes():
		_build_blocks_from_rects([
			Rect2(-48, -36, 96, 72),
			Rect2(18, -64, 56, 80),
			Rect2(-70, 8, 100, 44),
		])


func is_combat_dead() -> bool:
	return is_destroyed


func hit(value, damage_type: CombatDamage.Type = CombatDamage.Type.UNTYPED) -> void:
	if is_destroyed or invincible:
		return
	var source: Variant = BattleScope.current_damage_source()
	var hp_before := hp
	var mitigated := CombatDamage.mitigated(float(value), damage_type, armor)
	hp = maxi(0, hp - mitigated)
	_flash()
	if hp <= 0:
		_destroy()
	if hp_before > hp:
		BattleScope.record_damage(self, source, float(value), mitigated, 0.0, hp_before - hp,
			hp_before, hp, 0.0, 0.0, int(damage_type), hp <= 0)


func _has_collision_shapes() -> bool:
	return _find_collision_shape(self) != null


func _find_collision_shape(n: Node) -> CollisionShape2D:
	if n is CollisionShape2D:
		return n
	for child in n.get_children():
		var found := _find_collision_shape(child)
		if found:
			return found
	return null


func _clear_block_children() -> void:
	for child in get_children():
		remove_child(child)
		child.free()


func _build_blocks_from_rects(rects: Array[Rect2]) -> void:
	var packed: PackedScene = load("res://scene/entity/building/building_block.tscn") as PackedScene
	for r in rects:
		var block: CollisionShape2D
		if packed:
			block = packed.instantiate() as CollisionShape2D
		else:
			block = CollisionShape2D.new()
		block.position = r.position + r.size * 0.5
		block.set("size", r.size)
		add_child(block)


func _flash() -> void:
	if _flash_tween != null and _flash_tween.is_valid():
		_flash_tween.kill()
	if BattleScope.is_muted(self):
		return
	modulate = Color(1.0, 0.55, 0.55, 1.0)
	_flash_tween = create_tween()
	_flash_tween.tween_property(self, "modulate", Color.WHITE, 0.18)


func restore() -> void:
	if _flash_tween != null and _flash_tween.is_valid():
		_flash_tween.kill()
	is_destroyed = false
	_notify_combat_state_changed()
	hp = hp_max
	modulate = Color.WHITE
	collision_layer = 4
	collision_mask = 0
	_enable_shapes(self)
	if not is_in_group("obstacle"):
		add_to_group("obstacle")
	_eject_overlapping_ships()


func _eject_overlapping_ships() -> void:
	var tree := get_tree()
	if tree == null:
		return
	const margin := 32.0
	var shapes: Array[Dictionary] = []
	_collect_live_collision_shapes(self, shapes)
	if shapes.is_empty():
		return
	for node in tree.get_nodes_in_group("plane"):
		if not (node is Ship):
			continue
		var ship := node as Ship
		if ship.is_dead:
			continue
		var inflate := ship.hull_radius()
		# 站体由多块重叠凸包拼成：单次推出可能落进另一块；逐次取最深穿透块推出直到舰船完全在外。
		for _attempt in 8:
			var worst_sdf := 0.0
			var best_q: Dictionary = {}
			for item in shapes:
				var q: Dictionary = NpcHull.query_shape(item.shape, item.xf, ship.global_position, inflate)
				var sdf := float(q.get("sdf", 0.0))
				if sdf < worst_sdf:
					worst_sdf = sdf
					best_q = q
			if worst_sdf >= 0.0 or best_q.is_empty():
				break
			var closest: Vector2 = best_q.get("closest", ship.global_position)
			var normal: Vector2 = best_q.get("normal", Vector2.ZERO)
			if normal.length_squared() < 0.0001:
				normal = ship.global_position - global_position
			if normal.length_squared() < 0.0001:
				normal = Vector2.RIGHT
			else:
				normal = normal.normalized()
			ship.global_position = closest + normal * margin
			if ship.velocity.dot(normal) < 0.0:
				ship.velocity = ship.velocity.slide(normal)


func _collect_live_collision_shapes(n: Node, out: Array[Dictionary]) -> void:
	if n is CollisionShape2D:
		var col := n as CollisionShape2D
		if not col.disabled and col.shape != null:
			out.append({"shape": col.shape, "xf": col.global_transform})
	for child in n.get_children():
		_collect_live_collision_shapes(child, out)


func _destroy() -> void:
	if is_destroyed:
		return
	is_destroyed = true
	_notify_combat_state_changed()
	if _flash_tween != null and _flash_tween.is_valid():
		_flash_tween.kill()
	modulate = debris_modulate
	collision_layer = 0
	collision_mask = 0
	_disable_shapes(self)
	remove_from_group("obstacle")
	destroyed.emit()


func _disable_shapes(n: Node) -> void:
	if n is CollisionShape2D:
		var col := n as CollisionShape2D
		col.disabled = true
		col.set_deferred("disabled", true)
	for child in n.get_children():
		_disable_shapes(child)


func _enable_shapes(n: Node) -> void:
	if n is CollisionShape2D:
		var col := n as CollisionShape2D
		col.disabled = false
		col.set_deferred("disabled", false)
	for child in n.get_children():
		_enable_shapes(child)
