extends "res://scripts/test/automated_check_tree.gd"

## Headless：动能弹只走原生模拟。live_count 即原生弹数，可越过旧的 256 节点上限。

const _Assert := preload("res://scripts/test/check_assert.gd")

const _Pool := preload("res://scripts/entity/ship/projectile_pool.gd")


func _initialize() -> void:
	var failures: PackedStringArray = []
	if _Pool == null:
		failures.append("missing projectile_pool.gd")
		_finish(failures)
		return
	var pool = _Pool.new()
	pool.name = "ProjectilePool"
	root.add_child(pool)
	_Assert.keep(not (pool.get("MAX_LIVE") != null), "ProjectilePool should not cap MAX_LIVE", failures)
	_Assert.keep(not pool.has_method("acquire"), "node acquire should be gone", failures)
	_Assert.keep(not pool.has_method("release"), "node release should be gone", failures)
	if not pool.has_method("spawn_kinetic"):
		failures.append("pool missing spawn_kinetic")
		_finish(failures)
		return
	var before := int(pool.live_count())
	for _j in 300:
		pool.spawn_kinetic(Vector2.ZERO, Vector2.RIGHT, 0, 30, Color.WHITE, 600, 1, null)
	_Assert.keep(int(pool.live_count()) == before + 300, "spawn_kinetic should grow live_count, got %s" % pool.live_count(), failures)
	_Assert.keep(int(pool.live_count()) == int(pool.kinetic_count()), "live_count %s != native kinetic_count %s" % [pool.live_count(), pool.kinetic_count()], failures)
	var start: Vector2 = pool.kinetic_position(0)
	pool.tick(0.1)
	var moved: Vector2 = pool.kinetic_position(0)
	_Assert.keep(not (start.distance_to(moved) < 40.0), "kinetic bullet should travel over time, start=%s now=%s" % [start, moved], failures)
	failures.append_array(_check_replica(pool))
	# MultiMesh 节点在 _ready 里创建；SceneTree._initialize 当帧还没 flush ready。
	_check_batch_mesh.call_deferred(pool, failures)


func _check_batch_mesh(pool, failures: PackedStringArray) -> void:
	var sprites = pool.get_node_or_null("ProjectileSprites")
	if sprites == null or not (sprites is MultiMeshInstance2D):
		failures.append("pool should expose ProjectileSprites MultiMeshInstance2D")
		_finish(failures)
		return
	var mm_inst := sprites as MultiMeshInstance2D
	_Assert.keep(not (mm_inst.texture is AtlasTexture), "MultiMesh texture must be the cropped frame PNG, not AtlasTexture", failures)
	var tex := mm_inst.texture
	if tex == null or tex.get_width() != 15 or tex.get_height() != 9:
		failures.append("MultiMesh texture must be 15x9 frame0, got %sx%s" % [
			tex.get_width() if tex else 0,
			tex.get_height() if tex else 0,
		])
	var mm: MultiMesh = mm_inst.multimesh
	if mm == null or mm.mesh == null:
		failures.append("ProjectileSprites missing mesh")
		_finish(failures)
		return
	if not (mm.mesh is QuadMesh):
		failures.append("ProjectileSprites mesh must be QuadMesh, got %s" % mm.mesh.get_class())
	elif (mm.mesh as QuadMesh).size != Vector2(15, 9):
		failures.append("QuadMesh size must be 15x9, got %s" % (mm.mesh as QuadMesh).size)
	_Assert.keep(mm.visible_instance_count == int(pool.live_count()), "visible instances %s != live_count %s" % [mm.visible_instance_count, pool.live_count()], failures)
	failures.append_array(_check_native_draw_buffer(pool, mm))
	_finish(failures)


## 绘制缓冲由原生模拟生成。整缓冲赋值后 get_instance_* 不会读回同一组数。
func _check_native_draw_buffer(pool, mm: MultiMesh) -> PackedStringArray:
	var failures: PackedStringArray = []
	var native: PackedFloat32Array = mm.buffer
	if native.is_empty():
		failures.append("native draw buffer empty")
		return failures
	if native.size() != mm.instance_count * 12:
		failures.append("native buffer size %s expected %s" % [native.size(), mm.instance_count * 12])
		return failures
	_Assert.keep(mm.visible_instance_count == pool.kinetic_count(),
		"visible instances %s != kinetic %s" % [mm.visible_instance_count, pool.kinetic_count()], failures)
	var info: Dictionary = pool._simulation.call("inspect", 0)
	var pos: Vector2 = info.get("position", Vector2.INF)
	var vel: Vector2 = info.get("velocity", Vector2.ZERO)
	var expected := _native_instance(pos, vel, Color.WHITE)
	for i in 12:
		var tol := 0.02 if i == 3 or i == 7 else 0.001
		if absf(native[i] - expected[i]) > tol:
			failures.append("native buffer[%s]=%s expected %s from %s vel %s" % [i, native[i], expected[i], pos, vel])
			break
	return failures


func _native_instance(position: Vector2, velocity: Vector2, color: Color) -> PackedFloat32Array:
	var offset := Vector2(7.0, -0.5)
	var angle := 0.0 if velocity.length_squared() <= 0.0001 else velocity.angle()
	var basis := Vector2.RIGHT.rotated(angle)
	var origin := position + offset.rotated(angle)
	return PackedFloat32Array([
		basis.x, -basis.y, 0.0, origin.x,
		basis.y, basis.x, 0.0, origin.y,
		color.r, color.g, color.b, color.a,
	])


func _check_replica(pool) -> PackedStringArray:
	var failures: PackedStringArray = []
	var replica = _Pool.new()
	replica.name = "ReplicaPool"
	root.add_child(replica)
	var payload: PackedFloat32Array = pool.capture_kinetics()
	replica.apply_replica(payload)
	_Assert.keep(int(replica.kinetic_count()) == int(pool.kinetic_count()), "replica count %s != authority %s" % [replica.kinetic_count(), pool.kinetic_count()], failures)
	var auth: Dictionary = pool._simulation.call("inspect", 0)
	var copy: Dictionary = replica._simulation.call("inspect", 0)
	var auth_pos: Vector2 = auth.get("position", Vector2.INF)
	var copy_pos: Vector2 = copy.get("position", Vector2.INF)
	_Assert.keep(auth_pos.distance_to(copy_pos) < 0.05, "replica position %s != %s" % [copy_pos, auth_pos], failures)
	var auth_vel: Vector2 = auth.get("velocity", Vector2.INF)
	var copy_vel: Vector2 = copy.get("velocity", Vector2.INF)
	_Assert.keep(auth_vel.distance_to(copy_vel) < 1.0, "replica velocity %s != %s" % [copy_vel, auth_vel], failures)
	_Assert.keep(absf(float(auth.get("life", -1.0)) - float(copy.get("life", -2.0))) < 0.001, "replica life drifted", failures)
	var auth_color: Color = auth.get("color", Color(0, 0, 0, 0))
	var copy_color: Color = copy.get("color", Color(0, 0, 0, 0))
	_Assert.keep(auth_color.is_equal_approx(copy_color), "replica color %s != %s" % [copy_color, auth_color], failures)
	# C01：独立协议断言——每弹固定 12 个 float，顺序：位置 xy、速度 xy、寿命、伤害、队伍、伤害类型、RGBA。
	# 这里用字面量 12 与发射参数（伤害 30 / 队伍 0 / 类型 1 / 白色）核对，不读生产侧 REPLICA_STRIDE。
	var stride := 12
	var count := int(pool.kinetic_count())
	_Assert.keep(payload.size() == count * stride, "replica payload %s floats != %s bullets * 12" % [payload.size(), count], failures)
	for index: int in [0, count - 1]:
		var probe: Dictionary = pool._simulation.call("inspect", index)
		var o := index * stride
		var probe_pos: Vector2 = probe.get("position", Vector2.INF)
		var probe_vel: Vector2 = probe.get("velocity", Vector2.INF)
		var probe_color: Color = probe.get("color", Color(0, 0, 0, 0))
		_Assert.keep(payload[o] == probe_pos.x and payload[o + 1] == probe_pos.y,
			"replica[%d] slots 0-1 are not position xy" % index, failures)
		_Assert.keep(payload[o + 2] == probe_vel.x and payload[o + 3] == probe_vel.y,
			"replica[%d] slots 2-3 are not velocity xy" % index, failures)
		_Assert.keep(payload[o + 4] == float(probe.get("life", -1.0)), "replica[%d] slot 4 is not life" % index, failures)
		_Assert.keep(payload[o + 5] == 30.0, "replica[%d] slot 5 is not damage 30" % index, failures)
		_Assert.keep(payload[o + 6] == 0.0, "replica[%d] slot 6 is not team 0" % index, failures)
		_Assert.keep(payload[o + 7] == 1.0, "replica[%d] slot 7 is not damage_type 1" % index, failures)
		_Assert.keep(payload[o + 8] == probe_color.r and payload[o + 9] == probe_color.g
			and payload[o + 10] == probe_color.b and payload[o + 11] == probe_color.a,
			"replica[%d] slots 8-11 are not RGBA" % index, failures)
	replica.apply_replica(PackedFloat32Array())
	_Assert.keep(int(replica.kinetic_count()) == 0, "empty replica should remove bullets, live=%s" % replica.kinetic_count(), failures)
	_Assert.keep(int(pool.kinetic_count()) == 300, "replica apply cleared the authority pool", failures)
	return failures


func _finish(failures: PackedStringArray) -> void:
	if failures.is_empty():
		print("projectile_pool_check: OK")
		finish_check(0)
	else:
		for line in failures:
			push_error("projectile_pool_check: " + line)
		finish_check(1)
