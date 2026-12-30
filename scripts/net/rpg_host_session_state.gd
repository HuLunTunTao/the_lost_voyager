class_name RpgHostSessionState
extends RefCounted

## UniverseState 上的房主会话快照槽位（普通世界存档的一部分）。
## - 仅房主房间运行时绑定；保存时由 RpgSaveStore.snapshot 调 snapshot() 从当前房主运行时刷新快照。
## - 快照不含任何凭据；重开房间时由 RpgNetRuntime.host_room 用新的房间配置（令牌表）恢复认证，
##   再导入端口/会话权威状态。未激活时保存空数据。

const Codec := preload("res://scripts/net/rpg_host_session_snapshot.gd")
const VERSION := Codec.VERSION

var active: bool = false
var data: Dictionary = {}
var last_error: String = ""
var _runtime: WeakRef = null

func bind_runtime(runtime: Variant) -> void:
	_runtime = weakref(runtime) if runtime != null else null
	last_error = ""

func deactivate(runtime: Variant = null) -> void:
	if runtime != null and _runtime != null:
		var current: Variant = _runtime.get_ref()
		if current != null and current != runtime:
			return
	_runtime = null
	active = false
	data = {}
	last_error = ""

func refresh() -> String:
	var runtime: Variant = _runtime.get_ref() if _runtime else null
	if runtime and runtime.is_host():
		var captured: Variant = runtime.export_host_session()
		last_error = Codec.validate(captured)
		if last_error.is_empty():
			data = captured.duplicate(true)
			active = true
	else:
		last_error = _validate(active, data)
	return last_error

func snapshot() -> Dictionary:
	# 校验并写出同一次导出的结果；失败不能把上次缓存伪装成当前房间。
	if not refresh().is_empty(): return {}
	return {"version": VERSION, "active": active, "data": data.duplicate(true)}

func restore(_state: Variant, blob: Dictionary) -> bool:
	if blob.size() != 3 or not blob.has_all(["version", "active", "data"]):
		last_error = "host_session_blob_keys"
		return false
	if not blob.version is int or blob.version != VERSION:
		last_error = "host_session_blob_version"
		return false
	if not blob.active is bool or not blob.data is Dictionary:
		last_error = "host_session_blob_fields"
		return false
	last_error = _validate(blob.active, blob.data)
	if not last_error.is_empty(): return false
	_runtime = null
	active = blob.active
	data = blob.data.duplicate(true)
	return true

static func _validate(enabled: bool, payload: Dictionary) -> String:
	if enabled: return Codec.validate(payload)
	return "" if payload.is_empty() else "host_session_inactive_data"

func validate_state(_state: Variant) -> String:
	return refresh()

func is_active() -> bool:
	return active

func snapshot_data() -> Dictionary:
	return data.duplicate(true)
