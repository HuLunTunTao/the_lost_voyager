extends MissileSimulation

## 批量导弹：弹体状态与绘制由原生管理，规则与特效在即时引爆事件中接回现有系统。
const BLAST_RADIUS := 52.0
const _Probe := preload("res://scripts/debug/perf_probe.gd")
const TEXTURE: Texture2D = preload("res://resource/sprite/weapon/klaed_torpedo.png")

## 每枚导弹保留发射批次，爆炸顺序不影响归属。
var _volley_sources: Dictionary = {}

## 多井宿主的可检查点导弹镜像：原生 MissileSimulation 不暴露单弹状态，
## 宿主手动步内用同一套追踪/扫线/近炸/超时规则推进，保证活动战场可完整存读。
var _battle_missiles: Array[Dictionary] = []
var _battle_sources: Dictionary = {}
var _battle_volley_seq: int = 0
var _battle_detonating_volley: int = 0
const BATTLE_MISSILE_COUNT := 6
const BATTLE_TURN_SPEED := 5.5
const BATTLE_MAX_AGE := 3.5


func _ready() -> void:
	add_to_group(&"missile_batch")
	var meshes: Array = []
	for frame in 3:
		# MultiMesh不使用AtlasTexture的子区域；直接写图集UV，保持11x22三帧的裁切。
		var arrays: Array = []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([
			Vector3(-12.1, -24.2, 0), Vector3(12.1, -24.2, 0),
			Vector3(12.1, 24.2, 0), Vector3(-12.1, 24.2, 0)])
		var u0 := float(frame * 11) / TEXTURE.get_width()
		var u1 := float((frame + 1) * 11) / TEXTURE.get_width()
		var v1 := 22.0 / TEXTURE.get_height()
		arrays[Mesh.ARRAY_TEX_UV] = PackedVector2Array([
			Vector2(u0, 0), Vector2(u1, 0), Vector2(u1, v1), Vector2(u0, v1)])
		arrays[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 0, 2, 3])
		var quad := ArrayMesh.new()
		quad.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var mesh := MultiMesh.new()
		mesh.transform_format = MultiMesh.TRANSFORM_2D
		mesh.mesh = quad
		var instance := MultiMeshInstance2D.new()
		instance.multimesh = mesh
		instance.texture = TEXTURE
		add_child(instance)
		meshes.append(mesh)
	if not configure_draw(meshes):
		push_error("Invalid missile meshes")
	detonated.connect(_on_detonated)
	set_physics_process(false)


func step_battle(delta: float) -> void:
	if BattleScope.is_manual(self):
		_battle_step(delta)
		return
	step_missiles(delta)


func live_count_total() -> int:
	if BattleScope.is_manual(self):
		return _battle_missiles.size()
	return get_live_count()


## 宿主手动步里的齐射发射；参数与原生 launch_volley 对齐，返回本批齐射号（0 表示拒绝）。
func battle_launch_volley(origin: Vector2, velocity: Vector2, source: Object, target: Object,
		proximity: float, team: int, damage: int, type: int) -> int:
	var body := source as CollisionObject2D
	if body == null or not is_inside_tree() or not body.is_inside_tree() or target == null \
			or not origin.is_finite() or not velocity.is_finite() or velocity.is_zero_approx() \
			or not is_finite(proximity) or proximity < 0.0 or damage <= 0 or type < 0 or type > 3:
		return 0
	_battle_volley_seq += 1
	var source_rid := body.get_rid()
	for i in BATTLE_MISSILE_COUNT:
		var angle := (float(i) - 2.5) * PI / 6.0
		_battle_missiles.append({
			"position": origin,
			"velocity": velocity.rotated(angle),
			"target_id": target.get_instance_id(),
			"team": team,
			"damage": damage,
			"type": type,
			"proximity": proximity,
			"age": 0.0,
			"volley_id": _battle_volley_seq,
			"source_id": body.get_instance_id(),
		})
	return _battle_volley_seq


func battle_note_volley_source(volley_id: int, source: Dictionary, team: int, damage: int, type: int) -> void:
	var info := source.duplicate()
	info["volley_id"] = volley_id
	_battle_sources[volley_id] = {"source": info, "remaining": BATTLE_MISSILE_COUNT, "team": team, "damage": damage, "type": type}
	if _battle_sources.size() > 256:
		_battle_sources.erase(_battle_sources.keys()[0])


func _take_battle_source(volley_id: int, team: int) -> Dictionary:
	if not _battle_sources.has(volley_id):
		return BattleScope.make_source(&"missile", null, team, {"confidence": "unknown", "volley_id": volley_id})
	var entry: Dictionary = _battle_sources[volley_id]
	entry.remaining = int(entry.remaining) - 1
	var info: Dictionary = (entry.source as Dictionary).duplicate()
	if int(entry.remaining) <= 0:
		_battle_sources.erase(volley_id)
	return info


func _battle_step(delta: float) -> void:
	if _battle_missiles.is_empty() or not is_finite(delta) or delta <= 0.0 or delta > 10.0:
		return
	var space: PhysicsDirectSpaceState2D = null
	var world := get_world_2d()
	if world != null:
		space = world.direct_space_state
	var seen := {}
	var kept: Array[Dictionary] = []
	var count := _battle_missiles.size()
	for i in count:
		var m: Dictionary = _battle_missiles[i].duplicate()
		var target_id := int(m["target_id"])
		var tracking := false
		var aim := Vector2.ZERO
		if not seen.has(target_id):
			var target := instance_from_id(target_id) as Node2D
			tracking = target != null and is_instance_valid(target) and target.is_inside_tree()
			seen[target_id] = tracking
			if tracking:
				aim = target.global_position
		else:
			tracking = bool(seen[target_id])
			if tracking:
				var target2 := instance_from_id(target_id) as Node2D
				if target2 != null and is_instance_valid(target2):
					aim = target2.global_position
		var pos: Vector2 = m["position"]
		var vel: Vector2 = m["velocity"]
		if tracking:
			var to := aim - pos
			if not to.is_zero_approx():
				var limit := BATTLE_TURN_SPEED * delta
				var turn := clampf(vel.angle_to(to), -limit, limit)
				vel = vel.rotated(turn)
		var age := float(m["age"]) + delta
		var next_pos := pos + vel * delta
		var explode := age >= BATTLE_MAX_AGE or (tracking and next_pos.distance_squared_to(aim) <= float(m["proximity"]) * float(m["proximity"]))
		if space != null and not explode:
			var exclude: Array[RID] = []
			var source_node := instance_from_id(int(m.get("source_id", 0))) as CollisionObject2D
			if source_node != null and is_instance_valid(source_node):
				exclude.append(source_node.get_rid())
			var ray := PhysicsRayQueryParameters2D.create(pos, next_pos, 6, exclude)
			var hit := space.intersect_ray(ray)
			if not hit.is_empty():
				var collider: Variant = hit.get("collider")
				if not (collider is Combatant) or int((collider as Combatant).team_id) != int(m["team"]):
					next_pos = hit.get("position", next_pos)
					explode = true
		m["position"] = next_pos
		m["velocity"] = vel
		m["age"] = age
		if not explode:
			kept.append(m)
			continue
		_battle_detonating_volley = int(m["volley_id"])
		emit_signal("detonated", next_pos, int(m["team"]), int(m["damage"]), int(m["type"]))
		if not is_inside_tree() or is_queued_for_deletion():
			return
	# 爆炸回调可能通过齐射追加新弹，只保留本轮存活的旧弹，再拼上本轮新增。
	var added: Array[Dictionary] = []
	for i in range(count, _battle_missiles.size()):
		added.append(_battle_missiles[i])
	_battle_missiles = kept
	_battle_missiles.append_array(added)


func battle_snapshot() -> Dictionary:
	return {
		"missiles": _battle_missiles.duplicate(true),
		"sources": _battle_sources.duplicate(true),
		"volley_seq": _battle_volley_seq,
		"detonating_volley": _battle_detonating_volley,
	}


func battle_restore(data: Dictionary) -> void:
	_battle_missiles.clear()
	_battle_sources.clear()
	_battle_volley_seq = int(data.get("volley_seq", 0))
	_battle_detonating_volley = int(data.get("detonating_volley", 0))
	var rows: Variant = data.get("missiles", [])
	if rows is Array:
		for row in rows:
			if not (row is Dictionary):
				continue
			var r := row as Dictionary
			var pos: Variant = r.get("position")
			var vel: Variant = r.get("velocity")
			if not (pos is Vector2) or not (vel is Vector2) or not (pos as Vector2).is_finite() or not (vel as Vector2).is_finite():
				continue
			_battle_missiles.append({
				"position": pos, "velocity": vel, "target_id": int(r.get("target_id", 0)),
				"team": int(r.get("team", 0)), "damage": int(r.get("damage", 0)), "type": int(r.get("type", 0)),
				"proximity": float(r.get("proximity", 0.0)), "age": float(r.get("age", 0.0)),
				"volley_id": int(r.get("volley_id", 0)), "source_id": int(r.get("source_id", 0)),
			})
	var sources: Variant = data.get("sources", {})
	if sources is Dictionary:
		for key in (sources as Dictionary):
			var entry: Variant = (sources as Dictionary)[key]
			if entry is Dictionary and int((entry as Dictionary).get("remaining", 0)) > 0:
				_battle_sources[int(key)] = (entry as Dictionary).duplicate(true)


func note_volley_source(source: Dictionary) -> void:
	if BattleScope.is_manual(self):
		set_physics_process(false)
	_volley_sources[last_volley()] = {"source": source.duplicate(), "remaining": 6}


func _take_volley_source(team: int) -> Dictionary:
	var serial := detonating_volley()
	if not _volley_sources.has(serial):
		return BattleScope.make_source(&"missile", null, team, {"confidence": "unknown"})
	var entry: Dictionary = _volley_sources[serial]
	entry.remaining -= 1
	if entry.remaining == 0:
		_volley_sources.erase(serial)
	return entry.source.duplicate()


func _on_detonated(point: Vector2, team: int, damage: int, type: CombatDamage.Type) -> void:
	_Probe.bump(&"missile.detonate.batch")
	if multiplayer.multiplayer_peer == null or is_multiplayer_authority():
		var source := _take_battle_source(_battle_detonating_volley, team) if BattleScope.is_manual(self) else _take_volley_source(team)
		var roster: CombatRoster = CombatRoster.from_node(self)
		var nearby: Array = []
		if roster:
			# 与近战共用舰体半径上界，精确距离再按各舰外接圆过滤。
			roster.collect_near(point, BLAST_RADIUS + 128.0, nearby)
		else:
			nearby = get_tree().get_nodes_in_group(Combatant.GROUP)
		for other in nearby:
			if Combatant.live(other) == null or other.team_id == team:
				continue
			var radius: float = other.hull_radius() if other is Ship else 0.0
			if point.distance_to(other.global_position) <= BLAST_RADIUS + radius:
				CombatDamage.apply_to(other, damage, type, source)
	if BattleScope.is_muted(self):
		return
	JetAudio.event(&"burst", point)
	ExplosionFx.play_at(get_parent(), point, 0.15, 1.0, true, 3.5)
