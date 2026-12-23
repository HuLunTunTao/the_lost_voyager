class_name WellPreviewRenderer
extends SubViewport

## 太空港相对自动构图的长宽倍数，港与港的间距用同一个倍数。
## 改这个数之后，画面仍会把焦点放大后的宽度对齐到整幅的 1/4。
const STATION_BOOST := 1.0
## 与 gravity_well_ground.tscn 的视差层一致。站点在世界层，倍率为 1。
const PLANET_PARALLAX := 0.14
const STAR_PARALLAX := 0.03
## 与 project.godot 的视口、gravity_well_ground.tscn 的相机缩放一致。
const VIEW_SIZE := Vector2(2200, 1200)
const CAMERA_ZOOM := 0.85
var ids: Array[StringName] = []


func _init() -> void:
	world_2d = World2D.new()


func clear() -> void:
	render_target_update_mode = SubViewport.UPDATE_DISABLED
	for child in $Layers.get_children():
		$Layers.remove_child(child)
		child.free()
	ids.clear()


static func _layout_z(d: Dictionary) -> int:
	match String(d.get("kind", "")):
		"star": return 0
		"planet": return 10
		"station": return 20
		_: return 5


static func _parallax_scale(kind: String) -> float:
	match kind:
		"planet": return PLANET_PARALLAX
		"star": return STAR_PARALLAX
		_: return 1.0


## 相机放在能让焦点落在画面中心的世界坐标。站点就是它自己的位置。
static func _camera_at(focus: Dictionary) -> Vector2:
	var pos: Vector2 = focus.get("position", Vector2.ZERO)
	var scale := _parallax_scale(String(focus.get("kind", "")))
	if is_equal_approx(scale, 1.0):
		return pos
	var half := VIEW_SIZE * 0.5
	var layer_offset: Vector2 = focus.get("offset", Vector2.ZERO)
	return half + (pos + layer_offset - half) / scale


## 与 Camera2D + Parallax2D 一致：视差参考点是相机位置减去半个视口，再乘相机缩放。
static func _screen_delta(body: Dictionary, camera: Vector2) -> Vector2:
	var pos: Vector2 = body.get("position", Vector2.ZERO)
	var scale := _parallax_scale(String(body.get("kind", "")))
	if is_equal_approx(scale, 1.0):
		return CAMERA_ZOOM * (pos - camera)
	var half := VIEW_SIZE * 0.5
	var layer_offset: Vector2 = body.get("offset", Vector2.ZERO)
	return CAMERA_ZOOM * (pos + layer_offset - half - (camera - half) * scale)


static func _screen_span(body: Dictionary) -> float:
	if String(body.get("kind", "")) == "station":
		var long_side := 1040.0
		var tex := load(String(body.get("texture", ""))) as Texture2D
		if tex:
			# 素材元数据记录站体与 Hull 的缩放乘积；无标注时使用标准站比例。
			var world_scale: Vector2 = tex.get_meta("artwork_world_scale", Vector2(0.7202216, 0.721763))
			var world_size := tex.get_size() * world_scale.abs()
			long_side = maxf(world_size.x, world_size.y)
		return long_side * CAMERA_ZOOM
	return maxf(float(body.get("diameter", 64.0)), 1.0) * CAMERA_ZOOM


static func _auto_layout(snapshot: Dictionary, view: Vector2) -> Dictionary:
	var layers: Array = snapshot.get("layers", [])
	if layers.is_empty() or view.x <= 0.0 or view.y <= 0.0:
		return {}
	var focus_id = snapshot.get("focus", &"")
	var anchor: Dictionary = layers[0]
	for d: Dictionary in layers:
		if d.get("id") == focus_id:
			anchor = d
			break
	# 先得到驾驶时的屏幕位置和大小，后面再把焦点宽度对齐到预览的 1/4。
	var camera := _camera_at(anchor)
	var short_side := minf(view.x, view.y)
	var out := {}
	for d: Dictionary in layers:
		var delta := _screen_delta(d, camera)
		var norm := Vector2(0.5, 0.5) + Vector2(delta.x / view.x, delta.y / view.y)
		out[d.id] = {
			"center": norm,
			"scale_ratio": _screen_span(d) / short_side,
			"focus": d.get("id") == anchor.get("id"),
		}
	return out


## 只放大太空港本身和港间距。焦点占画面四分之一是后面的对齐，不叠在这个倍数上。
func _enlarge_stations(placed: Array[Dictionary], snapshot: Dictionary) -> void:
	var indexes: Array[int] = []
	for index in placed.size():
		var body: Dictionary = placed[index].body
		if String(body.get("kind", "")) == "station":
			indexes.append(index)
	if indexes.is_empty():
		return
	var boost := STATION_BOOST
	var origin := Vector2.ZERO
	var focus_id = snapshot.get("focus", &"")
	var anchored := false
	for index in indexes:
		if placed[index].body.get("id") == focus_id:
			origin = placed[index].center
			anchored = true
			break
	if not anchored:
		for index in indexes:
			origin += placed[index].center
		origin /= float(indexes.size())
	for index in indexes:
		var spot: Dictionary = placed[index]
		spot.center = origin + (spot.center - origin) * boost
		spot.scale_ratio = float(spot.scale_ratio) * boost


## 焦点放大后的宽度占画面宽度的 1/4。手绘构图不改。
func _fit_focus(placed: Array[Dictionary], snapshot: Dictionary) -> void:
	var focus_id = snapshot.get("focus", &"")
	if snapshot.composition.has(focus_id):
		return
	var focus_ratio := 0.0
	for spot: Dictionary in placed:
		if spot.body.get("id") == focus_id:
			focus_ratio = float(spot.scale_ratio)
			break
	if focus_ratio <= 0.0:
		return
	var short_side := float(maxi(mini(size.x, size.y), 1))
	var needed := float(size.x) * 0.25 / short_side
	var zoom := needed / focus_ratio
	for spot: Dictionary in placed:
		if snapshot.composition.has(spot.body.get("id")):
			continue
		spot.center = Vector2(0.5, 0.5) + (spot.center - Vector2(0.5, 0.5)) * zoom
		spot.scale_ratio = float(spot.scale_ratio) * zoom


func configure(snapshot: Dictionary, dimensions: Vector2i, live := false, phase := 0) -> void:
	clear()
	size = dimensions
	var preview: bool = snapshot.kind == &"preview"
	$Sky.visible = preview
	if preview:
		var sky := $Sky as ColorRect
		sky.size = Vector2(size)
		var mat := sky.material as ShaderMaterial
		mat.set_shader_parameter("ambient", snapshot.ambient)
		mat.set_shader_parameter("sector", float(String(snapshot.id).sha256_text().left(6).hex_to_int() % 997))
		mat.set_shader_parameter("visible_sun", 0.0) # 恒星由实际图层绘制。
		var nebula: Dictionary = snapshot.nebula
		var tint: Color = nebula.get("tint", Color.BLACK)
		mat.set_shader_parameter("haze", tint * float(nebula.get("strength", 0.0)) if nebula.get("enabled", false) else Color.BLACK)
	var auto := _auto_layout(snapshot, Vector2(size)) if preview else {}
	var mapped: Dictionary = {}
	var placed: Array[Dictionary] = []
	var badge_id: StringName = snapshot.get("station_badge", &"")
	var i := 0
	for d: Dictionary in snapshot.layers:
		var center := Vector2(0.68, 0.52) if preview else Vector2(0.5, 0.5)
		var scale_ratio := 0.82 if not preview else 0.96
		if preview and snapshot.composition.has(d.id):
			var custom: Vector3 = snapshot.composition[d.id]
			center = Vector2(custom.x, custom.y)
			scale_ratio = clampf(custom.z, 0.02, 3.0)
		elif preview and auto.has(d.id):
			mapped = auto[d.id]
			center = mapped.center
			scale_ratio = mapped.scale_ratio
		elif not preview and badge_id != &"" and d.id == badge_id:
			# 角标稍后按实际贴图贴到左下角；这里只定长边为图标一半。
			scale_ratio = 0.5
		elif i > 0:
			center = [Vector2(0.18,0.27),Vector2(0.36,0.32),Vector2(0.24,0.71),Vector2(0.82,0.77)][(i-1)%4]
			scale_ratio = 0.27 if d.kind != "station" else 0.21
		placed.append({"body": d, "center": center, "scale_ratio": scale_ratio})
		i += 1
	if preview:
		_enlarge_stations(placed, snapshot)
		_fit_focus(placed, snapshot)
	i = 0
	for spot: Dictionary in placed:
		var d: Dictionary = spot.body
		var center: Vector2 = spot.center
		var scale_ratio := float(spot.scale_ratio)
		var diameter := float(mini(size.x, size.y)) * scale_ratio
		var obj: Node2D
		if d.kind == "station":
			var sprite := Sprite2D.new()
			sprite.texture = load(d.texture) if not String(d.texture).is_empty() else null
			if sprite.texture: sprite.scale = Vector2.ONE * diameter / maxf(sprite.texture.get_size().x, sprite.texture.get_size().y)
			obj = sprite
		else:
			var def: Resource = WellStarDef.new() if d.kind == "star" else WellPlanetDef.new()
			var look: Resource = def if d.kind == "star" else def.appearance
			for key in d.look: look.set(key, d.look[key])
			def.id = d.id
			def.diameter = maxf(64.0, diameter)
			obj = WellBodies.instantiate_body(def, not live)
			obj.scale = Vector2.ONE * diameter / def.diameter
			if not live and d.kind == "planet":
				var pmat: ShaderMaterial = obj._owned_material()
				if pmat:
					pmat.set_shader_parameter("fixed_clock", 0.0)
					pmat.set_shader_parameter("bake_phase", float(phase) / 16.0)
		obj.position = center * Vector2(size)
		if not preview and badge_id != &"" and d.id == badge_id and obj is Sprite2D:
			var badge := obj as Sprite2D
			if badge.texture:
				var drawn := badge.texture.get_size() * badge.scale.abs()
				obj.position = Vector2(drawn.x * 0.5, float(size.y) - drawn.y * 0.5)
		obj.z_index = _layout_z(d) + i
		$Layers.add_child(obj)
		if not live: obj.set_process(false)
		ids.append(d.id)
		i += 1
	render_target_update_mode = SubViewport.UPDATE_ALWAYS if live else SubViewport.UPDATE_ONCE
