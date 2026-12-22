extends "res://scripts/test/automated_check_tree.gd"

## Headless：合批 MultiMesh 的 custom_aabb 必须覆盖当前所有实例。
## 相机远离原点后 AABB 过期会让弹体/激光粒子被视锥剔除，看起来"不显示"。

const _Assert := preload("res://scripts/test/check_assert.gd")

const _PoolScript: GDScript = preload("res://scripts/entity/ship/projectile_pool.gd")
const _BatchScript: GDScript = preload("res://scripts/vfx/laser_vfx_batch.gd")

const FAR_A := Vector2(1500, -900)
const FAR_B := Vector2(2400, -1400)

var _failures: PackedStringArray = []
var _pool
var _batch


func _initialize() -> void:
	var host := Node2D.new()
	host.name = "AabbGround"
	root.add_child(host)

	_pool = _PoolScript.new()
	_pool.name = "ProjectilePool"
	host.add_child(_pool)

	_batch = _BatchScript.new()
	_batch.name = "LaserVfxBatch"
	host.add_child(_batch)

	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _run() -> void:
	_check_pool_aabb()
	_check_laser_aabb()
	_check_particle_compaction()
	if _failures.is_empty():
		print("batched_multimesh_aabb_check: OK")
		finish_check(0)
	else:
		for line in _failures:
			push_error("batched_multimesh_aabb_check: " + line)
		finish_check(1)


func _check_pool_aabb() -> void:
	_pool.spawn_kinetic(FAR_A, Vector2.RIGHT, 0, 30, Color.WHITE, 0, 0, null)
	_pool.spawn_kinetic(FAR_B, Vector2.DOWN, 1, 30, Color.WHITE, 0, 0, null)
	_pool._upload_sprites()
	var aabb: AABB = _pool._multimesh.custom_aabb
	_require_covered("projectile pool", aabb, FAR_A, "far bullet A")
	_require_covered("projectile pool", aabb, FAR_B, "far bullet B")
	# 绘制读的是原生模拟里的弹，只改计数清不掉包围盒。
	if _pool._simulation != null:
		_pool._simulation.call("clear")
	_pool._upload_sprites()
	var empty: AABB = _pool._multimesh.custom_aabb
	_Assert.keep(not (empty.size.x > 0.0 or empty.size.y > 0.0), "projectile pool: empty pool keeps non-zero custom_aabb %s" % empty, _failures)


func _check_laser_aabb() -> void:
	# 每束只会在创建时爆枪口粒子，用两个不同 beam_id 得到两组远离的粒子
	_batch.sync_beam(1, FAR_A, FAR_A + Vector2(200, 0), 8.0, Color.WHITE, false, Vector2.ZERO, true)
	_batch.sync_beam(2, FAR_B, FAR_B + Vector2(200, 0), 8.0, Color.WHITE, false, Vector2.ZERO, true)
	_batch._upload()
	var aabb: AABB = _batch._multimesh.custom_aabb
	_require_covered("laser batch", aabb, FAR_A, "far muzzle burst A")
	_require_covered("laser batch", aabb, FAR_B, "far muzzle burst B")

	_Assert.keep(_batch._particles.count() == 16, "两束光应各有八个粒子", _failures)
	var data: PackedFloat32Array = _batch._particles.advance(0.15, Transform2D.IDENTITY).buffer
	_Assert.keep(is_equal_approx(data[11], 0.5), "激光粒子半寿命透明度", _failures)
	_batch._beams.clear()
	_batch._upload(0.2)
	_Assert.keep(_batch._particles.count() == 0, "超时粒子未释放", _failures)
	var empty: AABB = _batch._multimesh.custom_aabb
	_Assert.keep(not (empty.size.x > 0.0 or empty.size.y > 0.0), "laser batch: empty batch keeps non-zero custom_aabb %s" % empty, _failures)


func _check_particle_compaction() -> void:
	var particles := LaserParticles.new()
	_Assert.keep(particles.configure(2), "粒子容量初始化失败", _failures)
	particles.emit_particle(Vector2.ZERO, Vector2.ZERO, 0.25, 1.0, Color.RED)
	particles.emit_particle(Vector2(10, 4), Vector2(8, 0), 1.0, 0.5, Color.GREEN)
	_Assert.keep(not particles.emit_particle(Vector2.ZERO, Vector2.ZERO, 1.0, 1.0, Color.WHITE), "超出粒子容量", _failures)
	var before: PackedFloat32Array = particles.advance(0.0, Transform2D.IDENTITY).buffer
	var draw := particles.advance(0.25, Transform2D(0.0, Vector2(-2, 3)))
	var data: PackedFloat32Array = draw.buffer
	_Assert.keep(draw.count == 1 and data.size() == 24, "压缩后错误的可见数或缓冲容量", _failures)
	_Assert.keep(data[3] == 10.0 and data[7] == 7.0 and data[9] == 1.0 and data[11] == 0.75,
		"粒子过期后存活粒子的坐标、颜色或透明度错误", _failures)
	_Assert.keep(before[8] == 1.0 and before[9] == 0.0, "新一帧改写了之前的粒子缓冲", _failures)


func _require_covered(tag: String, aabb: AABB, point: Vector2, label: String) -> void:
	if aabb.size.x <= 0.0 or aabb.size.y <= 0.0:
		_failures.append("%s: custom_aabb empty, %s would be culled" % [tag, label])
		return
	var min_v := Vector2(aabb.position.x, aabb.position.y)
	var max_v := min_v + Vector2(aabb.size.x, aabb.size.y)
	_Assert.keep(not (point.x < min_v.x or point.y < min_v.y or point.x > max_v.x or point.y > max_v.y), "%s: custom_aabb %s..%s misses %s %s" % [tag, min_v, max_v, label, point], _failures)
