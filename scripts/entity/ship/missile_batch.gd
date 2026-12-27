extends MissileSimulation

## 批量导弹：弹体状态与绘制由原生管理，规则与特效在即时引爆事件中接回现有系统。
const BLAST_RADIUS := 52.0
const _Probe := preload("res://scripts/debug/perf_probe.gd")
const TEXTURE: Texture2D = preload("res://resource/sprite/weapon/klaed_torpedo.png")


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


func _on_detonated(point: Vector2, team: int, damage: int, type: CombatDamage.Type) -> void:
	_Probe.bump(&"missile.detonate.batch")
	if multiplayer.multiplayer_peer == null or is_multiplayer_authority():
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
				CombatDamage.apply_to(other, damage, type)
	JetAudio.event(&"burst", point)
	ExplosionFx.play_at(get_parent(), point, 0.15, 1.0, true, 3.5)
