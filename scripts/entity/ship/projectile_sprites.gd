extends RefCounted

## 弹体 MultiMesh。实例数和包围盒都来自原生绘制缓冲。

const _Probe := preload("res://scripts/debug/perf_probe.gd")
const BULLET_FRAME0: Texture2D = preload("res://resource/img/blue_bullet_frame0.png")
## 贴图已裁到可见胶囊 15×9。偏移把胶囊中心放到旧 64×32 图在 (23, 0.5) 时的同一世界位置。
const SPRITE_OFFSET := Vector2(7, -0.5)
const SPRITE_SIZE := Vector2(15, 9)
const MAX_SPRITES := 2048

var draw_last_error: String = ""
var draw_failure_count: int = 0
var _draw_quarantined: bool = false
var _mesh_inst: MultiMeshInstance2D
var _multimesh: MultiMesh
var _mm_buffer: PackedFloat32Array = PackedFloat32Array()


func attach(pool) -> void:
	_mesh_inst = MultiMeshInstance2D.new()
	_mesh_inst.name = "ProjectileSprites"
	_mesh_inst.texture = BULLET_FRAME0
	_multimesh = MultiMesh.new()
	_multimesh.transform_format = MultiMesh.TRANSFORM_2D
	_multimesh.use_colors = true
	var quad := QuadMesh.new()
	quad.size = SPRITE_SIZE
	_multimesh.mesh = quad
	_multimesh.instance_count = MAX_SPRITES
	_multimesh.visible_instance_count = 0
	_mesh_inst.multimesh = _multimesh
	pool.add_child(_mesh_inst)


func upload(pool, kinetic) -> void:
	if _multimesh == null:
		return
	if not kinetic.ensure(pool):
		return
	if _draw_quarantined or kinetic._simulation_quarantined or kinetic._simulation == null:
		_multimesh.visible_instance_count = 0
		return
	var xf: Transform2D = pool.global_transform.affine_inverse()
	var live_n := int(kinetic.count())
	if live_n > MAX_SPRITES:
		_Probe.note_peak(&"projectile.sprite_cap", float(live_n))
	var written := 0
	var min_pos := Vector2(INF, INF)
	var max_pos := Vector2(-INF, -INF)
	var build_started := _Probe.begin()
	_mm_buffer = PackedFloat32Array()
	var draw_data: Dictionary = kinetic._simulation.call("build_draw", xf, MAX_SPRITES, SPRITE_OFFSET)
	_Probe.end(&"ProjectilePool.draw_build", build_started)
	if not bool(draw_data.get("ok", false)):
		_draw_quarantined = true
		draw_last_error = "%s: %s" % [draw_data.get("status", "output_failure"), draw_data.get("error", "unknown")]
		draw_failure_count += 1
		_multimesh.visible_instance_count = 0
		push_error("ProjectilePool: draw build failed: " + draw_last_error)
		return
	_mm_buffer = draw_data["buffer"]
	written = int(draw_data["written"])
	if written > 0:
		min_pos = draw_data["min"]
		max_pos = draw_data["max"]
	_sync_sprite_aabb(written, min_pos, max_pos)
	_multimesh.visible_instance_count = written
	var submit_started := _Probe.begin()
	if written > 0:
		_multimesh.buffer = _mm_buffer
	_Probe.end(&"ProjectilePool.draw_submit", submit_started)


func reset() -> void:
	_draw_quarantined = false
	draw_last_error = ""
	draw_failure_count = 0
	_mm_buffer = PackedFloat32Array()


func _sync_sprite_aabb(written: int, min_pos: Vector2, max_pos: Vector2) -> void:
	if written <= 0:
		_multimesh.custom_aabb = AABB(Vector3.ZERO, Vector3.ZERO)
		return
	var pad := SPRITE_SIZE.length() + 4.0
	min_pos -= Vector2(pad, pad)
	max_pos += Vector2(pad, pad)
	var size := Vector2(maxf(max_pos.x - min_pos.x, 1.0), maxf(max_pos.y - min_pos.y, 1.0))
	_multimesh.custom_aabb = AABB(Vector3(min_pos.x, min_pos.y, -1.0), Vector3(size.x, size.y, 2.0))
