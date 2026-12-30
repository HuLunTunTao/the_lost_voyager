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
		if current != null and is_instance_valid(current) and current != runtime:
			return
	_runtime = null
	active = false
	data = {}
	last_error = ""

func refresh() -> String:
	last_error = ""
	if _runtime == null:
		return ""
	var runtime: Variant = _runtime.get_ref()
	if runtime == null or not is_instance_valid(runtime):
		_runtime = null
		return ""
	if not runtime.has_method("is_host") or not runtime.has_method("export_host_session"):
		return ""
	if not bool(runtime.is_host()):
		return ""
	var snapshot: Variant = runtime.export_host_session()
	if not snapshot is Dictionary:
		last_error = "host_session_export_not_dict"
		return last_error
	var err := Codec.validate(snapshot)
	if not err.is_empty():
		last_error = err
		return err
	data = (snapshot as Dictionary).duplicate(true)
	active = true
	return ""

func snapshot() -> Dictionary:
	var err := refresh()
	if not err.is_empty():
		return {"version": VERSION, "active": active, "data": data.duplicate(true)}
	return {"version": VERSION, "active": active, "data": data.duplicate(true)}

func restore(_state: Variant, blob: Dictionary) -> bool:
	last_error = ""
	_runtime = null
	if not blob is Dictionary:
		last_error = "host_session_blob_not_dict"
		return false
	var dict: Dictionary = blob
	if dict.size() != 3 or not dict.has("version") or not dict.has("active") or not dict.has("data"):
		last_error = "host_session_blob_keys"
		return false
	if not (dict.version is int) or int(dict.version) != VERSION:
		last_error = "host_session_blob_version"
		return false
	if not (dict.active is bool) or not dict.data is Dictionary:
		last_error = "host_session_blob_fields"
		return false
	if bool(dict.active):
		var err := Codec.validate(dict.data)
		if not err.is_empty():
			last_error = err
			return false
		active = true
		data = (dict.data as Dictionary).duplicate(true)
	else:
		if not (dict.data as Dictionary).is_empty():
			last_error = "host_session_inactive_data"
			return false
		active = false
		data = {}
	return true

func validate_state(_state: Variant) -> String:
	var err := refresh()
	if not err.is_empty():
		return err
	if active:
		err = Codec.validate(data)
		if not err.is_empty():
			return err
	elif not data.is_empty():
		return "host_session_inactive_data"
	return ""

func is_active() -> bool:
	return active

func snapshot_data() -> Dictionary:
	return data.duplicate(true)
