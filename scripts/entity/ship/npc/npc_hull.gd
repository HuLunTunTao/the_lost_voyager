class_name NpcHull
extends RefCounted

## 保护对象碰撞形外扩后的 SDF：圆 / 矩形 / 胶囊。sdf>0 在外。

const _Probe := preload("res://scripts/debug/perf_probe.gd")

static var cache_enabled: bool = true
static var _shape_cache: Dictionary = {}
static var _list_cache: Dictionary = {}
static var _extent_cache: Dictionary = {}


static func clear_cache() -> void:
	_shape_cache.clear()
	_list_cache.clear()
	_extent_cache.clear()


static func invalidate(body: Node) -> void:
	if body == null:
		return
	var id := body.get_instance_id()
	_shape_cache.erase(id)
	_list_cache.erase(id)
	_extent_cache.erase(id)


static func bump_epoch(body: Node) -> void:
	if body == null or not is_instance_valid(body):
		return
	body.set_meta(&"hull_geom_epoch", int(body.get_meta(&"hull_geom_epoch", 0)) + 1)
	invalidate(body)


## 计算物体相对自身原点的最远碰撞包围半径。
static func hull_extent_radius(body: Node) -> float:
	if body == null or not is_instance_valid(body):
		return 16.0
	var id := body.get_instance_id()
	if cache_enabled and _extent_cache.has(id):
		var item: Dictionary = _extent_cache[id]
		if int(body.get_meta(&"hull_geom_epoch", 0)) == int(item.get("epoch", 0)):
			return float(item.get("radius", 16.0))
	var origin := Vector2.ZERO
	if body is Node2D:
		origin = (body as Node2D).global_position
	var shapes := shape_list(body)
	var max_ext := 16.0
	if shapes.is_empty():
		if body.has_method("hull_radius"):
			max_ext = float(body.call("hull_radius"))
	else:
		for s in shapes:
			max_ext = maxf(max_ext, CombatHull.extent(s.shape, s.xf, origin))
	if cache_enabled:
		_extent_cache[id] = {
			"radius": max_ext,
			"epoch": int(body.get_meta(&"hull_geom_epoch", 0)),
		}
	return max_ext


static func query_body(body: Node, from: Vector2, inflate: float) -> Dictionary:
	var shapes := shape_list(body)
	if shapes.is_empty():
		var origin := Vector2.ZERO
		if body is Node2D:
			origin = (body as Node2D).global_position
		return _query_disk(origin, 16.0, from, inflate)
	if shapes.size() == 1:
		var item: Dictionary = shapes[0]
		return query_shape(item.shape, item.xf, from, inflate)
	var best_q: Dictionary = {}
	var min_sdf := INF
	for item in shapes:
		var q: Dictionary = query_shape(item.shape, item.xf, from, inflate)
		var s: float = float(q.get("sdf", INF))
		if s < min_sdf:
			min_sdf = s
			best_q = q
	return best_q


static func query_shape(shape: Shape2D, xf: Transform2D, from: Vector2, inflate: float) -> Dictionary:
	_Probe.bump(&"hull.query_shape")
	return CombatHull.surface(shape, xf, from, inflate)


static func sdf_shape(shape: Shape2D, xf: Transform2D, from: Vector2, inflate: float) -> float:
	return CombatHull.sdf(shape, xf, from, inflate)


static func ray_surface(shape: Shape2D, xf: Transform2D, origin: Vector2, dir: Vector2, inflate: float) -> Vector2:
	return CombatHull.ray(shape, xf, origin, dir, inflate)


static func ray_surface_body(body: Node, origin: Vector2, dir: Vector2, inflate: float) -> Vector2:
	var prim := primary_shape(body)
	if prim.is_empty():
		if dir.length_squared() < 0.0001:
			dir = Vector2.RIGHT
		return origin + dir.normalized() * maxf(inflate, 16.0)
	return ray_surface(prim.shape, prim.xf, origin, dir, inflate)


static func min_half_extent(shape: Shape2D, xf: Transform2D) -> float:
	return CombatHull.half_extent(shape, xf)


static func min_half_extent_body(body: Node) -> float:
	var prim := primary_shape(body)
	if prim.is_empty():
		return 16.0
	return min_half_extent(prim.shape, prim.xf)


## 船体物理碰撞（跳过 Area2D 拾取圈）。
static func primary_shape(body: Node) -> Dictionary:
	var started := _Probe.begin()
	_Probe.bump(&"hull.primary_shape")
	var best: Dictionary = {}
	if body == null or not is_instance_valid(body):
		_Probe.end(&"NpcHull.primary_shape", started)
		return best
	if cache_enabled:
		best = _cached_primary(body)
		if not best.is_empty():
			_Probe.bump(&"hull.primary_shape.cache_hit")
			_Probe.end(&"NpcHull.primary_shape", started)
			return best
	_Probe.bump(&"hull.primary_shape.scan")
	var found: Array[Dictionary] = []
	_collect_shapes(body, found)
	var best_r := -1.0
	for item in found:
		var r: float = min_half_extent(item.shape, item.xf)
		if r > best_r:
			best_r = r
			best = item
	if cache_enabled and not best.is_empty() and best.get("node") is CollisionShape2D:
		var col := best["node"] as CollisionShape2D
		_shape_cache[body.get_instance_id()] = {
			"col": col,
			"shape": col.shape,
			"scale": col.global_scale,
			"disabled": col.disabled,
			"epoch": int(body.get_meta(&"hull_geom_epoch", 0)),
		}
	_Probe.end(&"NpcHull.primary_shape", started)
	return best


## 建筑/站体全部物理碰撞形。缓存 CollisionShape2D 节点，每次读当前 global_transform。
static func shape_list(body: Node) -> Array:
	var started := _Probe.begin()
	if body == null or not is_instance_valid(body):
		_Probe.end(&"NpcHull.shape_list", started)
		return []
	if cache_enabled:
		var cached: Variant = _cached_list(body)
		if cached != null:
			_Probe.bump(&"hull.shape_list.cache_hit")
			_Probe.end(&"NpcHull.shape_list", started)
			return cached as Array
	_Probe.bump(&"hull.shape_list.scan")
	var found: Array[Dictionary] = []
	_collect_shapes(body, found)
	if cache_enabled:
		var cols: Array = []
		for item in found:
			cols.append(item.get("node"))
		_list_cache[body.get_instance_id()] = {
			"cols": cols,
			"epoch": int(body.get_meta(&"hull_geom_epoch", 0)),
		}
	_Probe.end(&"NpcHull.shape_list", started)
	return found


static func _cached_list(body: Node) -> Variant:
	var id := body.get_instance_id()
	if not _list_cache.has(id):
		return null
	var cached: Dictionary = _list_cache[id]
	if int(body.get_meta(&"hull_geom_epoch", 0)) != int(cached.get("epoch", 0)):
		_list_cache.erase(id)
		return null
	var cols: Array = cached.get("cols", [])
	var items: Array = []
	for col_v in cols:
		if not (col_v is CollisionShape2D) or not is_instance_valid(col_v):
			_list_cache.erase(id)
			return null
		var col := col_v as CollisionShape2D
		if col.disabled or col.shape == null:
			_list_cache.erase(id)
			return null
		items.append({"shape": col.shape, "xf": col.global_transform, "node": col})
	return items


static func _cached_primary(body: Node) -> Dictionary:
	var id := body.get_instance_id()
	if not _shape_cache.has(id):
		return {}
	var cached: Dictionary = _shape_cache[id]
	var col: CollisionShape2D = cached.get("col") as CollisionShape2D
	if col == null or not is_instance_valid(col):
		_shape_cache.erase(id)
		return {}
	if col.disabled != bool(cached.get("disabled", false)):
		_shape_cache.erase(id)
		return {}
	if col.shape != cached.get("shape"):
		_shape_cache.erase(id)
		return {}
	if int(body.get_meta(&"hull_geom_epoch", 0)) != int(cached.get("epoch", 0)):
		_shape_cache.erase(id)
		return {}
	if not col.disabled and col.shape != null:
		return {"shape": col.shape, "xf": col.global_transform, "node": col}
	_shape_cache.erase(id)
	return {}


static func _collect_shapes(n: Node, found: Array[Dictionary], root: Node = null) -> void:
	if n is Area2D:
		return
	if root == null:
		root = n
	elif n is Combatant:
		return
	if n is CollisionShape2D:
		var col := n as CollisionShape2D
		if not col.disabled and col.shape != null:
			found.append({"shape": col.shape, "xf": col.global_transform, "node": col})
	for child in n.get_children():
		if child is Area2D:
			continue
		if child is Combatant:
			continue
		_collect_shapes(child, found, root)


static func _query_disk(center: Vector2, radius: float, from: Vector2, inflate: float) -> Dictionary:
	var r := maxf(radius + inflate, 1.0)
	var offset := from - center
	var dist := offset.length()
	var n := Vector2.RIGHT
	if dist > 0.0001:
		n = offset / dist
	return {
		"closest": center + n * r,
		"normal": n,
		"sdf": dist - r,
	}
