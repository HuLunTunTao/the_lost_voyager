class_name JetAudio
extends RefCounted

## 实体只登记推力变化。由全局服务为可听范围内的实体分配声源。
static var service: Node
static var _owner_thrusting: Dictionary = {}
static var _retiring_playbacks: Array[WeakRef] = []


static func sync_thrust(owner: Node, on: bool) -> void:
	if on and is_instance_valid(service):
		_owner_thrusting[owner.get_instance_id()] = owner
	else:
		release_owner(owner)


static func release_owner(owner: Node) -> void:
	_owner_thrusting.erase(owner.get_instance_id())


## 清理已离树或不再处理（如 process_mode 被禁用）的登记，避免冻结的飞船被反复重新分配声源。
static func prune_inactive() -> void:
	var stale: Array[int] = []
	for id in _owner_thrusting:
		var ship := _owner_thrusting[id] as Node
		if not is_instance_valid(ship) or not ship.is_inside_tree() or not ship.can_process():
			stale.append(id)
	for id in stale:
		_owner_thrusting.erase(id)


static func event(key: StringName, at: Vector2, local := false, source: Node2D = null) -> void:
	if is_instance_valid(service):
		service.play_world(key, at, local, source)


static func shutdown() -> void:
	_owner_thrusting.clear()
	if is_instance_valid(service):
		service.shutdown()
	service = null


static func retire(player: Node) -> void:
	pending_retirements()
	if player.has_stream_playback():
		_retiring_playbacks.append(weakref(player.get_stream_playback()))
	player.stop()
	player.stream = null


static func pending_retirements() -> int:
	for i in range(_retiring_playbacks.size() - 1, -1, -1):
		if _retiring_playbacks[i].get_ref() == null:
			_retiring_playbacks.remove_at(i)
	return _retiring_playbacks.size()
