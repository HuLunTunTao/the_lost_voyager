extends Node

## Discovers packed scenes that contain `VfxPrewarmEntry`, then instantiates
## them into an off-screen SubViewport so GPUParticles shaders compile before
## the first on-screen use.
@export var scan_roots: PackedStringArray = PackedStringArray(["res://scene"])
@export var extra_scenes: Array[PackedScene] = []

## 可取消的绘制等待：取消时也发出信号，不能把协程永久挂在渲染服务器上。
signal prewarm_frame_finished

const ENTRY_SCRIPT_PATH := "res://scripts/vfx/vfx_prewarm_entry.gd"
const EXPLOSION_SPRITE_SCENE := preload("res://scene/vfx/explosion/explosion_sprite.tscn")

var _done: bool = false
var _running: bool = false
var _shutting_down: bool = false


func _ready() -> void:
	ExplosionFx.begin_session()
	JetAudio.begin_session()
	RenderingServer.frame_post_draw.connect(_on_frame_post_draw)
	get_tree().node_added.connect(_on_node_added)
	await _prewarm_registered()
	if _shutting_down:
		return


func is_prewarm_complete() -> bool:
	# 无窗口测试没有绘制帧，不能等待 GPU 预热。
	return _done or DisplayServer.get_name() == "headless"


func cancel_prewarm() -> void:
	_shutting_down = true
	if RenderingServer.frame_post_draw.is_connected(_on_frame_post_draw):
		RenderingServer.frame_post_draw.disconnect(_on_frame_post_draw)
	# headless可能永远没有post_draw；取消时主动唤醒，释放协程持有的帧/材质资源。
	prewarm_frame_finished.emit()
	var tree := get_tree()
	if tree != null and tree.node_added.is_connected(_on_node_added):
		tree.node_added.disconnect(_on_node_added)
	for child in get_children():
		if child is SubViewport:
			child.queue_free()


func _on_frame_post_draw() -> void:
	prewarm_frame_finished.emit()


func _exit_tree() -> void:
	cancel_prewarm()
	ExplosionFx.shutdown()
	JetAudio.shutdown()


func _on_node_added(node: Node) -> void:
	if _shutting_down or _done or _running:
		return
	if node is Ground:
		_prewarm_registered()


func _prewarm_registered() -> void:
	if _shutting_down or _done or _running:
		return
	_running = true
	if get_tree().node_added.is_connected(_on_node_added):
		get_tree().node_added.disconnect(_on_node_added)
	# 爆炸精灵优先：避免首枚导弹/舰毁在战斗帧里 load 大纹理。
	await _prewarm_explosion_sprites()
	if _shutting_down:
		return
	var packed_scenes := _discover_scenes()
	for extra in extra_scenes:
		if extra != null and extra not in packed_scenes:
			packed_scenes.append(extra)
	if not packed_scenes.is_empty():
		await _prewarm_scenes(packed_scenes)
		if _shutting_down:
			return
	_running = false
	_done = true
	if RenderingServer.frame_post_draw.is_connected(_on_frame_post_draw):
		RenderingServer.frame_post_draw.disconnect(_on_frame_post_draw)


func _discover_scenes() -> Array[PackedScene]:
	var found: Array[PackedScene] = []
	for root_path in scan_roots:
		_scan_dir(root_path, found)
	return found


func _scan_dir(path: String, found: Array[PackedScene]) -> void:
	# The effects' own templates are discovered independently. Never
	# load inherited playable wells while discovering warm-up targets.
	if path == "res://scene/world/wells" or path.begins_with("res://scene/world/wells/"): return
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.list_dir_begin()
	var file_name := dir.get_next()
	while file_name != "":
		if dir.current_is_dir() and not file_name.begins_with("."):
			# 测试场景不在生产预热里。否则启动会 load 整个 scene/test。
			if file_name != "test":
				_scan_dir(path.path_join(file_name), found)
		elif file_name.ends_with(".tscn"):
			var packed := load(path.path_join(file_name)) as PackedScene
			if packed != null and _packed_wants_prewarm(packed):
				found.append(packed)
		file_name = dir.get_next()


func _packed_wants_prewarm(packed: PackedScene) -> bool:
	var state := packed.get_state()
	for node_idx in state.get_node_count():
		var is_entry := false
		var enabled := true
		for prop_idx in state.get_node_property_count(node_idx):
			var prop_name := state.get_node_property_name(node_idx, prop_idx)
			var prop_value: Variant = state.get_node_property_value(node_idx, prop_idx)
			if prop_name == "script" and prop_value is Script:
				var script := prop_value as Script
				if script.resource_path == ENTRY_SCRIPT_PATH:
					is_entry = true
			elif prop_name == "prewarm_on_scene_load":
				enabled = bool(prop_value)
		if is_entry and enabled:
			return true
	return false


func _prewarm_scenes(packed_scenes: Array[PackedScene]) -> void:
	var vp := SubViewport.new()
	vp.name = "VfxPrewarmViewport"
	vp.size = Vector2i(64, 64)
	vp.transparent_bg = true
	vp.disable_3d = true
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(vp)

	for packed in packed_scenes:
		var instance := packed.instantiate()
		vp.add_child(instance)
		_warm_instance(instance)

	await get_tree().process_frame
	if _shutting_down:
		return
	await get_tree().process_frame
	if _shutting_down:
		return
	await get_tree().process_frame
	if _shutting_down:
		return
	if is_instance_valid(vp):
		vp.queue_free()


func _prewarm_explosion_sprites() -> void:
	if not ExplosionFx.use_baked_sprites:
		return
	ExplosionFx.ensure_assets_loaded()
	ExplosionFx.warm_sprite_pool()
	var vp := SubViewport.new()
	vp.name = "ExplosionSpritePrewarmViewport"
	vp.size = Vector2i(512, 512)
	vp.transparent_bg = true
	vp.disable_3d = true
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(vp)
	for sf in ExplosionFx.collect_prewarm_frames():
		await _warm_sprite_frames(vp, sf)
		if _shutting_down:
			return
	ExplosionFx.warm_sprite_pool()
	await get_tree().process_frame
	if _shutting_down:
		return
	await get_tree().process_frame
	if _shutting_down:
		return
	if is_instance_valid(vp):
		vp.queue_free()


func _warm_sprite_frames(vp: SubViewport, sf: SpriteFrames) -> void:
	if sf == null or not sf.has_animation(&"default") or not is_instance_valid(vp):
		return
	var fx := EXPLOSION_SPRITE_SCENE.instantiate() as Node2D
	vp.add_child(fx)
	fx.position = Vector2(256, 256)
	var sprite := fx.get_node_or_null("AnimatedSprite2D") as AnimatedSprite2D
	if sprite == null:
		fx.queue_free()
		return
	var frame_count := sf.get_frame_count(&"default")
	if frame_count <= 0:
		fx.queue_free()
		return
	var step := maxi(1, frame_count / 8)
	for blue in [false, true]:
		if not is_instance_valid(fx) or not is_instance_valid(sprite):
			return
		if fx.has_method(&"setup"):
			fx.call(&"setup", sf, 1.0, false, blue, false)
		for frame_idx in range(0, frame_count, step):
			if not is_instance_valid(sprite):
				return
			sprite.frame = frame_idx
			await get_tree().process_frame
			if _shutting_down:
				return
			await prewarm_frame_finished
			if _shutting_down:
				return
	if is_instance_valid(sprite):
		sprite.stop()
	if is_instance_valid(fx):
		if fx.get_parent():
			fx.get_parent().remove_child(fx)
		fx.queue_free()


func _warm_instance(instance: Node) -> void:
	_kick_particles(instance)
	var anim := instance.get_node_or_null("AnimationPlayer") as AnimationPlayer
	if anim == null:
		anim = instance.find_child("AnimationPlayer", true, false) as AnimationPlayer
	if anim and anim.has_animation(&"Explode"):
		anim.play(&"Explode")
		anim.seek(0.05, true)


func _kick_particles(root: Node) -> void:
	for node in root.find_children("*", "GPUParticles2D", true, false):
		var particles := node as GPUParticles2D
		particles.emitting = true
		particles.restart()
	for node in root.find_children("*", "CPUParticles2D", true, false):
		var particles := node as CPUParticles2D
		particles.emitting = true
		particles.restart()
