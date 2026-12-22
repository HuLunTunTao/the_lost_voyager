extends RefCounted

## 原生候选索引。名册仍是成员和格子的权威；这里只持有查询镜像、增量日志和拒绝状态。
## 不引用 CombatRoster 类型，避免和名册脚本互相预加载。

const _Platform := preload("res://scripts/combat/combat_platform.gd")

const HANDLED := 1
const REJECTED := 2
const NATIVE_CELL := 256.0
const MAX_CANDIDATE_UPDATES := 4096

var last_query_status: String = ""
var last_error: String = ""
var profile_capture_enabled: bool = false
var capture_stats: Dictionary = {
	"queries": 0,
	"snapshots": 0,
	"snapshot_pack_us": 0,
	"snapshot_native_us": 0,
	"query_native_us": 0,
	"resolve_us": 0,
	"linear_queries": 0,
	"updates": 0,
	"update_operations": 0,
	"update_native_us": 0,
}
var candidate_update_peak: int = 0
var _candidate_invalid_reported: bool = false
var _candidate_query: RefCounted
var _candidate_ids: Array[int] = []
var _candidate_ids_borrowed: bool = false
var _candidate_disabled: bool = false
var _update_ids := PackedInt64Array()
var _update_cells := PackedInt32Array()
var _update_operations := PackedInt32Array()


func active_backend() -> String:
	if _candidate_disabled:
		return "disabled"
	if _Platform.missing_native(&"CombatCandidateQuery"):
		return "unavailable"
	return "native"


func validate_query(cell_size: float, from: Vector2, radius: float) -> int:
	var backend := active_backend()
	if backend != "native":
		return _candidate_fail("CombatCandidateQuery unavailable")
	if not is_finite(from.x) or not is_finite(from.y) or not is_finite(radius) or radius < 0.0:
		return _candidate_reject("non-finite or negative candidate query")
	var cell_radius := ceilf(radius / cell_size)
	if cell_radius > 64 or absf(floor(from.x / cell_size)) > 2147483647 - cell_radius or absf(floor(from.y / cell_size)) > 2147483647 - cell_radius:
		last_query_status = "unsupported_range"
		last_error = "candidate query outside native range"
		return REJECTED
	last_query_status = "ok"
	return HANDLED


func collect(cells: Dictionary, entry_count: int, cell_size: float, from: Vector2, radius: float, out: Array) -> int:
	if validate_query(cell_size, from, radius) != HANDLED:
		return REJECTED
	if not _prepare_candidate_index(cells, entry_count, cell_size):
		return REJECTED
	var started := Time.get_ticks_usec() if profile_capture_enabled else 0
	var ids: Variant
	var query_ok := false
	var query_error := "candidate query failed"
	# 解析存活状态会调用脚本；重入查询走独立 Packed 输出，不能覆盖外层正在遍历的缓冲区。
	var buffered := not _candidate_ids_borrowed and _candidate_query.has_method("query_into")
	if buffered:
		var status: int = _candidate_query.call("query_into", from, radius, _candidate_ids)
		query_ok = status == 0
		match status:
			0: last_query_status = "ok"
			1: last_query_status = "not_ready"
			2: last_query_status = "invalid_input"
			3: last_query_status = "unsupported_range"
			4: last_query_status = "output_failure"
			_: last_query_status = "index_error"
		ids = _candidate_ids
	else:
		# 旧库与故障夹具仍可使用原接口；不改变错误分类或重入期间的候选快照。
		var result: Dictionary = _candidate_query.call("query", from, radius)
		query_ok = bool(result.get("ok", false))
		query_error = String(result.get("error", "candidate query failed"))
		last_query_status = String(result.get("status", "index_error"))
		ids = result.get("ids", PackedInt64Array())
	if profile_capture_enabled:
		capture_stats["queries"] += 1
		capture_stats["query_native_us"] += Time.get_ticks_usec() - started
	if not query_ok:
		if last_query_status == "unsupported_range":
			last_error = "candidate query outside native range"
			return REJECTED
		if last_query_status == "invalid_input":
			return _candidate_reject("invalid candidate query")
		return _candidate_fail(last_query_status + ": " + query_error)
	started = Time.get_ticks_usec() if profile_capture_enabled else 0
	if buffered:
		_candidate_ids_borrowed = true
	for id in ids:
		# 使用引擎 ObjectID 解析，不分配逐候选临时 Dictionary；仍逐次验证类型与生命状态。
		var live := Combatant.live(instance_from_id(id))
		if live != null:
			out.append(live)
	if buffered:
		_candidate_ids_borrowed = false
	if profile_capture_enabled:
		capture_stats["resolve_us"] += Time.get_ticks_usec() - started
	return HANDLED


func prepared_query(cells: Dictionary, entry_count: int, cell_size: float) -> Variant:
	return _candidate_query if _prepare_candidate_index(cells, entry_count, cell_size) else -1


func note(id: int, cell: Vector2i, operation: int, entry_count: int) -> void:
	if _candidate_query == null:
		return
	_queue_candidate_update(id, cell, operation, entry_count)


func drop_query() -> void:
	_candidate_query = null
	_clear_candidate_updates()


func reject(message: String) -> void:
	_candidate_reject(message)


func _capture_candidate_snapshot(cells: Dictionary, cell_size: float) -> bool:
	if cell_size != NATIVE_CELL or not ClassDB.class_exists(&"CombatCandidateQuery"):
		_candidate_fail("CombatCandidateQuery unavailable or incompatible CELL")
		return false
	var query := ClassDB.instantiate(&"CombatCandidateQuery") as RefCounted
	if query == null or not query.has_method("apply_updates") or not query.has_method("get_last_error"):
		_candidate_fail("CombatCandidateQuery requires rebuilding the native library")
		return false
	var started := Time.get_ticks_usec() if profile_capture_enabled else 0
	var ids := PackedInt64Array()
	var cells_packed := PackedInt32Array()
	for key in cells:
		for item in cells[key]:
			if is_instance_valid(item) and item is Combatant:
				ids.append(item.get_instance_id())
				cells_packed.append(key.x)
				cells_packed.append(key.y)
	if profile_capture_enabled:
		capture_stats["snapshot_pack_us"] += Time.get_ticks_usec() - started
	started = Time.get_ticks_usec() if profile_capture_enabled else 0
	if not bool(query.call("replace_snapshot", ids, cells_packed)):
		_candidate_fail("invalid candidate snapshot")
		return false
	_candidate_query = query
	_clear_candidate_updates()
	if profile_capture_enabled:
		capture_stats["snapshots"] += 1
		capture_stats["snapshot_native_us"] += Time.get_ticks_usec() - started
	return true


func _queue_candidate_update(id: int, cell: Vector2i, operation: int, entry_count: int) -> void:
	_update_ids.append(id)
	_update_cells.append(cell.x)
	_update_cells.append(cell.y)
	_update_operations.append(operation)
	candidate_update_peak = maxi(candidate_update_peak, _update_ids.size())
	# 长时间没有动能弹查询时仍可能持续移动；限制缓存日志，不限制实体或命中数量。
	if _update_ids.size() >= maxi(MAX_CANDIDATE_UPDATES, entry_count * 4):
		_candidate_query = null
		_clear_candidate_updates()


func _clear_candidate_updates() -> void:
	_update_ids.clear()
	_update_cells.clear()
	_update_operations.clear()


func _candidate_fail(message: String) -> int:
	last_error = message
	_candidate_disabled = true
	_candidate_query = null
	_clear_candidate_updates()
	push_error("CombatRoster native candidate: " + message)
	if _Platform.missing_native(&"CombatCandidateQuery"):
		var tree := Engine.get_main_loop() as SceneTree
		if tree != null:
			tree.quit(2)
	return REJECTED


func _candidate_reject(message: String) -> int:
	last_query_status = "invalid_input"
	last_error = message
	# 拒绝当前坏查询，不损坏索引，也不改走脚本扫描。
	if not _candidate_invalid_reported:
		_candidate_invalid_reported = true
		push_error("CombatRoster candidate rejected: " + message)
	return REJECTED


func _prepare_candidate_index(cells: Dictionary, entry_count: int, cell_size: float) -> bool:
	if _candidate_query == null and not _capture_candidate_snapshot(cells, cell_size):
		return false
	if not _update_ids.is_empty():
		var update_started := Time.get_ticks_usec() if profile_capture_enabled else 0
		var ok: bool = _candidate_query.call("apply_updates", _update_ids, _update_cells, _update_operations)
		if not ok:
			_candidate_fail(String(_candidate_query.call("get_last_error")) + ": invalid candidate updates")
			return false
		if profile_capture_enabled:
			capture_stats["updates"] += 1
			capture_stats["update_operations"] += _update_ids.size()
			capture_stats["update_native_us"] += Time.get_ticks_usec() - update_started
		_clear_candidate_updates()
	return true
