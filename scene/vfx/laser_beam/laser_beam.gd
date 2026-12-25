# Transplants GDQuest Harvester LaserBeam2D (MIT).
# Source: https://github.com/gdquest-demos/godot-2d-space-game
#   project/vfx/laser_beam/laser_beam.gd
# Godot 4.x adaptations: Line2D point writes, GPUParticles box emission enum,
# and skip_team_id so the ray ignores allied ships.
class_name LaserBeam2D
extends RayCast2D

const _Probe := preload("res://scripts/debug/perf_probe.gd")
const _Batch := preload("res://scripts/vfx/laser_vfx_batch.gd")

@export var cast_speed := 7000.0
@export var max_length := 2400
@export var growth_time := 0.1

## Same-team ships are excluded from the ray (Harvester is PvE and had no teams).
var skip_team_id: int = -1

@onready var casting_particles := $CastingParticles2D
@onready var collision_particles := $CollisionParticles2D
@onready var beam_particles := $BeamParticles2D
@onready var fill := $FillLine2D
@onready var tween : Tween
@onready var line_width: float = fill.width

var is_casting := false: set = set_is_casting
var _beam_mat: ParticleProcessMaterial
var _collision_mat: ParticleProcessMaterial
var _last_beam_half: float = -1.0
var _last_col_dir: Vector3 = Vector3.ZERO
var _collision_emitting: bool = false
var _batch = null
var _hold_until_hidden: bool = false
var _last_cast_point: Vector2 = Vector2.ZERO
var _last_hit: bool = false
var _last_hit_n: Vector2 = Vector2.ZERO
var _hit_collider: Object = null


func _ready() -> void:
	set_physics_process(false)
	enabled = false
	collide_with_areas = false
	hit_from_inside = false
	_batch = _Batch.from_node(self)
	if _batch == null:
		_localize_particle_materials()
	else:
		_hide_local_vfx()
	_set_fill_end(Vector2.ZERO)
	_set_particles_active(false)


func _exit_tree() -> void:
	_release_batch()


## 进入合批后本地粒子不再需要绘制，尽早删掉以免和 LaserVfxBatch 重复出粒子。
## fill 只隐藏不释放：合批画线仍要读它的 width / default_color。
func _hide_local_vfx() -> void:
	if fill:
		fill.visible = false
		fill.antialiased = false
	_drop_local_particles()


func _drop_local_particles() -> void:
	for node in [casting_particles, collision_particles, beam_particles]:
		if node == null:
			continue
		node.visible = false
		node.emitting = false
		node.process_mode = Node.PROCESS_MODE_DISABLED
		# queue_free 要等这一帧结束。预加载 ASan 运行时时，粒子材质的 shader RID
		# 会拖过 RenderingServer 析构，退出报 DummyShader 泄漏。这里子节点已经就绪，直接释放。
		node.free()
	casting_particles = null
	collision_particles = null
	beam_particles = null


func _localize_particle_materials() -> void:
	if beam_particles and beam_particles.process_material:
		_beam_mat = (beam_particles.process_material as ParticleProcessMaterial).duplicate()
		beam_particles.process_material = _beam_mat
	if collision_particles and collision_particles.process_material:
		_collision_mat = (collision_particles.process_material as ParticleProcessMaterial).duplicate()
		collision_particles.process_material = _collision_mat
	if casting_particles and casting_particles.process_material:
		casting_particles.process_material = (casting_particles.process_material as ParticleProcessMaterial).duplicate()


func _physics_process(delta: float) -> void:
	if _hold_until_hidden and not is_casting:
		if fill == null or fill.width <= 0.4:
			_hold_until_hidden = false
			_sync_batch(false, Vector2.ZERO, false, Vector2.ZERO)
			set_physics_process(false)
			return
		_sync_batch(true, _last_cast_point, false, Vector2.ZERO)
		return
	target_position = (target_position + Vector2.RIGHT * cast_speed * delta).limit_length(max_length)
	cast_beam()


func set_is_casting(cast: bool) -> void:
	is_casting = cast

	if is_casting:
		_hold_until_hidden = false
		target_position = Vector2.ZERO
		_set_fill_end(target_position)
		appear()
	else:
		if _batch == null and collision_particles:
			collision_particles.emitting = false
		if _batch != null:
			if tween and tween.is_running():
				tween.kill()
			if fill:
				fill.width = 0.0
			_sync_batch(false, Vector2.ZERO, false, Vector2.ZERO)
			set_physics_process(false)
			return
		disappear()

	set_physics_process(is_casting or _hold_until_hidden)
	if _batch != null:
		return
	_set_particles_active(is_casting)


func note_exceptions_changed() -> void:
	pass


func is_hitting() -> bool:
	return _last_hit


func hit_collider() -> Object:
	return _hit_collider


func cast_beam() -> void:
	var cast_point := target_position
	var started := _Probe.begin()
	force_raycast_update()
	_Probe.end(&"LaserBeam.raycast", started)
	_Probe.bump(&"laser.raycast")
	_skip_allied_colliders()
	if is_colliding():
		cast_point = to_local(get_collision_point())
		var n := get_collision_normal()
		_last_col_dir = Vector3(n.x, n.y, 0.0)
		_hit_collider = get_collider()
	else:
		_hit_collider = null
	var hit := is_colliding()
	if _batch == null:
		_set_fill_end(cast_point)
	_last_cast_point = cast_point
	_last_hit = hit
	_last_hit_n = Vector2(_last_col_dir.x, _last_col_dir.y)
	_sync_batch(true, cast_point, hit, _last_hit_n)
	if _batch != null:
		return
	if _collision_mat and hit:
		_collision_mat.direction = _last_col_dir
	if hit != _collision_emitting:
		_collision_emitting = hit
		collision_particles.emitting = hit
		collision_particles.visible = hit
	collision_particles.position = cast_point
	beam_particles.position = cast_point * 0.5
	var beam_len := cast_point.length()
	var beam_half := beam_len * 0.5
	if _beam_mat != null and absf(beam_half - _last_beam_half) > 2.0:
		_beam_mat.emission_box_extents.x = beam_half
		_last_beam_half = beam_half
	var vis := Rect2(-32.0, -48.0, beam_len + 64.0, 96.0)
	beam_particles.visibility_rect = vis
	collision_particles.visibility_rect = vis.grow(48.0)


func _set_particles_active(active: bool) -> void:
	var mode := Node.PROCESS_MODE_INHERIT if active else Node.PROCESS_MODE_DISABLED
	for node in [casting_particles, collision_particles, beam_particles]:
		if node == null:
			continue
		node.visible = active
		node.process_mode = mode
	if casting_particles:
		casting_particles.emitting = active
	if beam_particles:
		beam_particles.emitting = active
	if not active and collision_particles:
		collision_particles.emitting = false
		_collision_emitting = false


func appear() -> void:
	if tween and tween.is_running():
		tween.kill()
	tween = create_tween()
	tween.tween_property(fill, "width", line_width, growth_time * 2).from(0.0)
	tween.play()


func disappear() -> void:
	if tween and tween.is_running():
		tween.kill()
	tween = create_tween()
	tween.tween_property(fill, "width", 0, growth_time).from(fill.width)
	tween.play()


func _set_fill_end(cast_point: Vector2) -> void:
	if fill.get_point_count() < 2:
		fill.points = PackedVector2Array([Vector2.ZERO, cast_point])
		return
	if fill.get_point_position(1).distance_squared_to(cast_point) < 0.25:
		return
	fill.set_point_position(1, cast_point)


func _release_batch() -> void:
	_sync_batch(false, Vector2.ZERO, false, Vector2.ZERO)


func _sync_batch(active: bool, cast_point: Vector2, hit: bool, hit_normal: Vector2) -> void:
	var just_joined := false
	if _batch == null:
		# Ground 的 _ready 晚于船体子节点，_ready 时可能还没有 LaserVfxBatch；
		# 首次开火时再找一次，否则本地 GPUParticles 会一直发射并与合批粒子重叠。
		_batch = _Batch.from_node(self)
		just_joined = _batch != null
	if _batch == null:
		return
	if just_joined:
		if fill:
			fill.visible = false
			fill.antialiased = false
		_drop_local_particles()
		_set_fill_end(_last_cast_point)
	if not active:
		_batch.sync_beam(get_instance_id(), Vector2.ZERO, Vector2.ZERO, 0.0, Color.WHITE, false, Vector2.ZERO, false)
		return
	var origin := global_position
	var tip := to_global(cast_point)
	var width: float = line_width
	var color := Color(0.3, 0.65, 1.0, 1.0)
	if fill:
		width = fill.width
		color = fill.default_color
	_batch.sync_beam(get_instance_id(), origin, tip, width, color, hit, hit_normal, true)


func _skip_allied_colliders() -> void:
	var guard := 0
	while is_colliding() and guard < 12:
		var col := get_collider()
		if col is CollisionObject2D and col.get("team_id") == skip_team_id:
			add_exception(col)
			var started := _Probe.begin()
			force_raycast_update()
			_Probe.end(&"LaserBeam.raycast", started)
			_Probe.bump(&"laser.raycast")
			guard += 1
			continue
		break
