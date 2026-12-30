class_name CombatRoster
extends RefCounted

const _Probe := preload("res://scripts/debug/perf_probe.gd")
const _CandidateIndex := preload("res://scripts/ground/combat_candidate_index.gd")

## 由 Ground 持有的活体战斗索引。成员增量维护；查询仍基于当前变换做精确距离判断。

const GROUND_GROUP := &"ground"
const SHIP_GROUP := &"plane"
const CELL := 256.0
const MAX_CANDIDATE_UPDATES := 4096

var ships: Array[Ship] = []
var combatants: Array[Combatant] = []
var ships_by_team: Dictionary = {}
var refresh_every: int = 3
var detailed_stats_enabled: bool = false
## 成员变更（注册/注销/换队/死亡），不含格子移动。弹池用它决定何时重建静态建筑列表。
var index_version: int = 0

var query_stats: Dictionary = {
	"queries": 0,
	"transform_notifications": 0,
	"duplicate_notifications": 0,
	"notification_us": 0,
	"maintenance_us": 0,
	"ordering_us": 0,
	"search_us": 0,
	"bucket_visits": 0,
	"candidate_comparisons": 0,
	"cache_hits": 0,
	"cache_misses": 0,
	"cache_invalidations": 0,
	"index_updates": 0,
}

## 所属多井宿主（街机名册为空）。宿主挂目标闸门时，选敌查询按当前交战规则过滤。
var owning_host: Node = null

var _initialized := false
var _entries: Dictionary = {}
var _combat_cells: Dictionary = {}
var _pending_transforms: Dictionary = {}
var _pending_states: Dictionary = {}
var _order_counter := 0
var _spatial_revision: int = 0


## 候选查询只有原生索引。类缺失或协议外范围直接失败，不扫描脚本网格。
enum CandidateResult { FALLBACK, HANDLED, REJECTED }
const NATIVE_MAX_RADIUS := 16383.0
var _candidates = _CandidateIndex.new()

var last_query_status: String:
	get:
		return _candidates.last_query_status
	set(value):
		_candidates.last_query_status = value

var profile_capture_enabled: bool:
	get:
		return _candidates.profile_capture_enabled
	set(value):
		_candidates.profile_capture_enabled = value

var last_error: String:
	get:
		return _candidates.last_error
	set(value):
		_candidates.last_error = value

var capture_stats: Dictionary:
	get:
		return _candidates.capture_stats

var _candidate_ids_borrowed: bool:
	get:
		return _candidates._candidate_ids_borrowed

var _candidate_disabled: bool:
	get:
		return _candidates._candidate_disabled

var _update_ids: PackedInt64Array:
	get:
		return _candidates._update_ids
	set(value):
		_candidates._update_ids = value

var _update_cells: PackedInt32Array:
	get:
		return _candidates._update_cells
	set(value):
		_candidates._update_cells = value

var _update_operations: PackedInt32Array:
	get:
		return _candidates._update_operations
	set(value):
		_candidates._update_operations = value

var candidate_update_peak: int:
	get:
		return _candidates.candidate_update_peak


func rebuild(tree: SceneTree) -> void:
	var started := _Probe.begin()
	_clear_index()
	if tree != null:
		for node in tree.get_nodes_in_group(Combatant.GROUP):
			var live := Combatant.live(node)
			if live != null:
				_register(live)
	_initialized = true
	_Probe.end(&"CombatRoster.rebuild", started)


## 只扫描指定战场子树注册名册。多井宿主各持一份名册，不能调用全树 rebuild，
## 否则同 SceneTree 里其他井或街机 Ground 的单位会混入同一索引。
func rebuild_under(root: Node) -> void:
	var started := _Probe.begin()
	_clear_index()
	if root != null:
		_register_subtree(root)
	_initialized = true
	_Probe.end(&"CombatRoster.rebuild_under", started)


func _register_subtree(node: Node) -> void:
	for child in node.get_children():
		if child is Combatant:
			var live := Combatant.live(child)
			if live != null:
				_register(live)
		_register_subtree(child)


## 宿主固定步末尾统一清理已死亡/离树条目；不同于 tick(tree)，不会触发全树扫描。
func flush() -> void:
	_flush_pending()


func register(combatant: Combatant) -> void:
	var started := Time.get_ticks_usec() if detailed_stats_enabled else 0
	_register(combatant)
	if detailed_stats_enabled:
		query_stats["maintenance_us"] += Time.get_ticks_usec() - started


func unregister(combatant: Combatant) -> void:
	var started := Time.get_ticks_usec() if detailed_stats_enabled else 0
	_unregister(combatant)
	if detailed_stats_enabled:
		query_stats["maintenance_us"] += Time.get_ticks_usec() - started


func mark_transform_dirty(combatant: Combatant) -> void:
	if combatant == null:
		return
	var started := Time.get_ticks_usec() if detailed_stats_enabled else 0
	var id := combatant.get_instance_id()
	if _entries.has(id):
		if detailed_stats_enabled:
			query_stats["transform_notifications"] += 1
			if _pending_transforms.has(id):
				query_stats["duplicate_notifications"] += 1
		_pending_transforms[id] = combatant
	if detailed_stats_enabled:
		query_stats["notification_us"] += Time.get_ticks_usec() - started


func mark_team_dirty(combatant: Combatant) -> void:
	if combatant != null and _entries.has(combatant.get_instance_id()):
		_pending_states[combatant.get_instance_id()] = combatant


func mark_combat_state_dirty(combatant: Combatant) -> void:
	if combatant != null:
		_pending_states[combatant.get_instance_id()] = combatant


## 宿主是否启用了选敌闸门（防务规则）。未启用时保持原行为，零额外开销。
func target_gate_active() -> bool:
	if owning_host == null or not is_instance_valid(owning_host):
		return false
	var gate: Variant = owning_host.get("target_gate")
	return gate is Callable and (gate as Callable).is_valid()


func _target_allowed(attacker: Combatant, candidate: Combatant) -> bool:
	if not target_gate_active():
		return true
	return bool(owning_host.call("allows_target", attacker, candidate))


func nearest_hostile_ship(from: Vector2, team_id: int, max_range: float) -> Ship:
	var started := _Probe.begin()
	_flush_pending()
	if detailed_stats_enabled:
		query_stats["queries"] += 1
	var found: Ship
	if target_gate_active():
		var radius := NATIVE_MAX_RADIUS if max_range == INF or max_range > NATIVE_MAX_RADIUS else max_range
		var found_list: Array = []
		if _collect_native_candidates(from, radius, found_list) == CandidateResult.HANDLED:
			var best_d := radius * radius
			var best_order := 9223372036854775807
			for item in found_list:
				var live := item as Ship
				if live == null or live.team_id == team_id or live.is_dead or not _target_allowed(null, live):
					continue
				var d := from.distance_squared_to(live.global_position)
				if max_range < INF and d > max_range * max_range:
					continue
				var order := int(_entries[live.get_instance_id()]["order"]) if _entries.has(live.get_instance_id()) else 0
				if found == null or d < best_d or (d == best_d and order < best_order):
					found = live
					best_d = d
					best_order = order
	else:
		found = _nearest_ship_from_native(from, team_id, max_range)
	_Probe.end(&"CombatRoster.nearest_hostile_ship", started)
	return found


func nearest_hostile_combatant(from: Vector2, team_id: int, except: Combatant) -> Combatant:
	var started := _Probe.begin()
	_flush_pending()
	if detailed_stats_enabled:
		query_stats["queries"] += 1
	var found: Combatant
	if target_gate_active():
		var found_list: Array = []
		if _collect_native_candidates(from, NATIVE_MAX_RADIUS, found_list) == CandidateResult.HANDLED:
			var best_d := INF
			var best_order := 9223372036854775807
			for item in found_list:
				var live := Combatant.live(item)
				if live == null or live == except or live.team_id == team_id:
					continue
				if not _target_allowed(except, live):
					continue
				var d := from.distance_squared_to(live.global_position)
				var order := int(_entries[live.get_instance_id()]["order"]) if _entries.has(live.get_instance_id()) else 0
				if found == null or d < best_d or (d == best_d and order < best_order):
					found = live
					best_d = d
					best_order = order
	elif _candidates.validate_query(CELL, from, NATIVE_MAX_RADIUS) == CandidateResult.HANDLED:
		found = CombatCandidateQuery.nearest_combatant(combatants, _entries, from, team_id, except, NATIVE_MAX_RADIUS) as Combatant
	_Probe.end(&"CombatRoster.nearest_hostile_combatant", started)
	return found


func tick(tree: SceneTree) -> void:
	if tree == null:
		return
	if not _initialized:
		rebuild(tree)
		return
	var started := _Probe.begin()
	_flush_pending()
	_Probe.end(&"CombatRoster.flush_pending", started)


## 弹体广相：把附近活体写入 out，不按阵营过滤。radius 要盖住空间站半长，不能只按舰圆。
func collect_near(from: Vector2, radius: float, out: Array) -> void:
	if out == null:
		return
	if not from.is_finite() or not is_finite(radius) or radius < 0.0:
		_candidates.reject("non-finite or negative candidate query")
		return
	_flush_pending()
	_collect_native_candidates(from, radius, out)


func active_candidate_backend() -> String:
	return _candidates.active_backend()


func _collect_native_candidates(from: Vector2, radius: float, out: Array) -> CandidateResult:
	var status := int(_candidates.collect(_combat_cells, _entries.size(), CELL, from, radius, out))
	if status == CandidateResult.HANDLED:
		return CandidateResult.HANDLED
	return CandidateResult.REJECTED


func reset_capture_stats() -> void:
	for key in capture_stats:
		capture_stats[key] = 0


## 弹体广相：回调附近活体，不按阵营过滤。radius 要盖住空间站半长，不能只按舰圆。
func for_each_near(from: Vector2, radius: float, callback: Callable) -> void:
	if callback == null or not callback.is_valid():
		return
	var found: Array = []
	collect_near(from, radius, found)
	for live in found:
		callback.call(live)


## 保留线性查询，因为部分调用方可能依赖回调顺序；最近目标消费者使用上面的精确空间查询。
func for_each_hostile_ship(from: Vector2, team_id: int, max_range: float, callback: Callable) -> void:
	if callback == null or not callback.is_valid():
		return
	_flush_pending()
	var max_range_sq := max_range * max_range
	for ship in ships:
		if not is_instance_valid(ship) or ship.is_dead or ship.team_id == team_id:
			continue
		if from.distance_squared_to(ship.global_position) > max_range_sq:
			continue
		callback.call(ship)


func reset_query_stats() -> void:
	for key in query_stats.keys():
		query_stats[key] = 0


func get_query_stats() -> Dictionary:
	return query_stats.duplicate()


static func from_node(node: Node):
	if node == null or not node.is_inside_tree():
		return null
	var walk: Node = node
	while walk:
		if walk.is_in_group(GROUND_GROUP) and walk.get("combat_roster") != null:
			return walk.get("combat_roster")
		walk = walk.get_parent()
	var ground := node.get_tree().get_first_node_in_group(GROUND_GROUP)
	if ground != null and ground.get("combat_roster") != null:
		return ground.get("combat_roster")
	return null


func _register(combatant: Combatant) -> void:
	if not is_instance_valid(combatant) or not combatant.is_inside_tree():
		return
	var id := combatant.get_instance_id()
	if _entries.has(id):
		_pending_transforms[id] = combatant
		_pending_states[id] = combatant
		return
	if combatant.is_combat_dead():
		return
	var entry := {
		"node": combatant,
		"cell": cell_for(combatant.global_position),
		"team": combatant.team_id,
		"order": _order_counter,
		"combat_index": combatants.size(),
		"ship_index": -1,
	}
	_order_counter += 1
	_entries[id] = entry
	combatants.append(combatant)
	_grid_append(_combat_cells, entry["cell"], combatant)
	if combatant is Ship:
		var ship := combatant as Ship
		entry["ship_index"] = ships.size()
		ships.append(ship)
		if not ships_by_team.has(ship.team_id):
			ships_by_team[ship.team_id] = []
		(ships_by_team[ship.team_id] as Array).append(ship)
	index_version += 1
	_mark_index_changed()
	if combatant.has_method("_set_combat_roster"):
		combatant.call("_set_combat_roster", self)


func _unregister(combatant: Combatant) -> void:
	if combatant == null:
		return
	var id := combatant.get_instance_id()
	if not _entries.has(id):
		return
	var entry: Dictionary = _entries[id]
	var cell: Vector2i = entry["cell"]
	_grid_remove(_combat_cells, cell, combatant)
	if combatant is Ship:
		_remove_ship_from_team(combatant, int(entry["team"]))
		_swap_remove(ships, int(entry["ship_index"]), &"ship_index")
	_swap_remove(combatants, int(entry["combat_index"]), &"combat_index")
	_entries.erase(id)
	_pending_transforms.erase(id)
	_pending_states.erase(id)
	index_version += 1
	_mark_index_changed()
	if combatant.has_method("_set_combat_roster"):
		combatant.call("_set_combat_roster", null)


func _swap_remove(items: Array, index: int, index_key: StringName) -> void:
	if index < 0 or index >= items.size():
		return
	var last_index := items.size() - 1
	if index != last_index:
		var moved = items[last_index]
		items[index] = moved
		var moved_entry: Dictionary = _entries[moved.get_instance_id()]
		moved_entry[index_key] = index
	items.resize(last_index)


func _remove_ship_from_team(ship: Ship, old_team: int) -> void:
	if not ships_by_team.has(old_team):
		return
	var bucket: Array = ships_by_team[old_team]
	bucket.erase(ship)
	if bucket.is_empty():
		ships_by_team.erase(old_team)


func _flush_pending() -> void:
	var started := Time.get_ticks_usec() if detailed_stats_enabled else 0
	if _pending_states.is_empty() and _pending_transforms.is_empty():
		return
	var states := _pending_states.values()
	_pending_states.clear()
	for item in states:
		# 待处理列表可能保留注销后又复活、随后释放的对象；先验证，再转换类型。
		if not is_instance_valid(item):
			continue
		var combatant: Combatant = item
		if not combatant.is_inside_tree():
			_unregister(combatant)
			continue
		var id := combatant.get_instance_id()
		if combatant.is_combat_dead():
			_unregister(combatant)
			continue
		if not _entries.has(id):
			_register(combatant)
			continue
		var entry: Dictionary = _entries[id]
		if int(entry["team"]) != combatant.team_id:
			var old_cell: Vector2i = entry["cell"]
			_grid_remove(_combat_cells, old_cell, combatant)
			if combatant is Ship:
				_remove_ship_from_team(combatant, int(entry["team"]))
				if not ships_by_team.has(combatant.team_id):
					ships_by_team[combatant.team_id] = []
				(ships_by_team[combatant.team_id] as Array).append(combatant)
			entry["team"] = combatant.team_id
			_grid_append(_combat_cells, old_cell, combatant)
			index_version += 1
			_mark_index_changed()
	var transforms := _pending_transforms.values()
	_pending_transforms.clear()
	for item in transforms:
		if not is_instance_valid(item):
			continue
		var combatant: Combatant = item
		var id := combatant.get_instance_id()
		if not _entries.has(id):
			continue
		var entry: Dictionary = _entries[id]
		var new_cell := cell_for(combatant.global_position)
		# 通知排队后也可能被外部传送；以实际入桶位置重置去重依据。
		combatant._notified_cell = new_cell
		if new_cell == entry["cell"]:
			continue
		var old_cell: Vector2i = entry["cell"]
		_grid_remove(_combat_cells, old_cell, combatant)
		_grid_append(_combat_cells, new_cell, combatant)
		entry["cell"] = new_cell
		_mark_index_changed()

	if detailed_stats_enabled:
		query_stats["maintenance_us"] += Time.get_ticks_usec() - started


func _clear_index() -> void:
	_candidates.drop_query()
	for entry in _entries.values():
		var node: Combatant = entry["node"]
		if is_instance_valid(node) and node.has_method("_set_combat_roster"):
			node.call("_set_combat_roster", null)
	_entries.clear()
	_combat_cells.clear()
	ships.clear()
	combatants.clear()
	ships_by_team.clear()
	_pending_transforms.clear()
	_pending_states.clear()
	_order_counter = 0
	index_version += 1


func _mark_index_changed() -> void:
	_spatial_revision += 1
	if detailed_stats_enabled:
		query_stats["index_updates"] += 1


func _grid_append(grid: Dictionary, cell: Vector2i, node: Combatant) -> void:
	if not grid.has(cell):
		grid[cell] = []
	(grid[cell] as Array).append(node)
	if is_same(grid, _combat_cells):
		_candidates.note(node.get_instance_id(), cell, 1, _entries.size())


func _grid_remove(grid: Dictionary, cell: Vector2i, node: Combatant) -> void:
	if not grid.has(cell):
		return
	var bucket: Array = grid[cell]
	bucket.erase(node)
	if is_same(grid, _combat_cells):
		_candidates.note(node.get_instance_id(), cell, 0, _entries.size())
	if bucket.is_empty():
		grid.erase(cell)


static func cell_for(pos: Vector2) -> Vector2i:
	return Vector2i(floori(pos.x / CELL), floori(pos.y / CELL))


func _nearest_ship_from_native(from: Vector2, team_id: int, max_range: float) -> Ship:
	var radius := NATIVE_MAX_RADIUS if max_range == INF or max_range > NATIVE_MAX_RADIUS else max_range
	var found: Array = []
	if _collect_native_candidates(from, radius, found) != CandidateResult.HANDLED:
		return null
	var best = null
	var best_d := radius * radius
	var best_order := 9223372036854775807
	for item in found:
		var live := item as Ship
		if live == null or live.team_id == team_id or live.is_dead:
			continue
		var d := from.distance_squared_to(live.global_position)
		if max_range < INF and d > max_range * max_range:
			continue
		var order := int(_entries[live.get_instance_id()]["order"]) if _entries.has(live.get_instance_id()) else 0
		if d < best_d or (best != null and d == best_d and order < best_order):
			best = live
			best_d = d
			best_order = order
	return best


## 原生弹模拟借用现有索引；名册维护仍只有这一处权威。
func prepare_candidate_batch() -> Variant:
	if active_candidate_backend() != "native":
		return -1
	_flush_pending()
	return _candidates.prepared_query(_combat_cells, _entries.size(), CELL)


## 桶序与 ships 的交换删除顺序不同。只对覆盖圈内的舰船恢复原顺序，以保留同距选择。
func collect_station_ships(origin: Vector2, team: int, radius: float, out: Array[Ship]) -> void:
	out.clear()
	var query: Variant = prepare_candidate_batch()
	if not query is Object:
		return
	var result: Dictionary = query.query(origin, radius)
	if not result.ok:
		push_error(result.error)
		return
	var indices := PackedInt32Array()
	var radius_sq := radius * radius
	for id in result.ids:
		var entry: Dictionary = _entries[id]
		var index: int = entry.ship_index
		if index < 0 or entry.team == team:
			continue
		var ship: Ship = ships[index]
		if is_instance_valid(ship) and not ship.is_dead and origin.distance_squared_to(ship.global_position) <= radius_sq \
				and _target_allowed(null, ship):
			indices.append(index)
	indices.sort()
	for index in indices:
		out.append(ships[index])
