class_name FieldDiagram
extends Control

## 已发布的行星静帧优先，缺少静帧时复用井和恒星的离屏预览。
const INK := Color("#badad9")
const JADE := Color("#75d9c6")
const GOLD := Color("#ffd184")
const BLUE := Color("#7caee6")
## 井/星 Shader 预览落在内框，不压住外圈描边。
const SHADER_PREVIEW_INSET := 3.0
## 星图右侧与 Codex 侧栏共用同一示意图框比例。
const DETAIL_PANEL_MIN := Vector2(350, 240)
var subject := ""
var kind := ""
var still: Texture2D
var _item := ""
var _visuals: WellVisualService
var _preview_id: StringName
var _preview_kind: StringName
var _version := -1
var _render_dims := Vector2i.ZERO

func _ready() -> void:
	custom_minimum_size = DETAIL_PANEL_MIN
	visibility_changed.connect(_visibility)
	resized.connect(_sync_panel_preview)

func _visibility() -> void:
	if not is_visible_in_tree(): release_preview()

func release_preview() -> void:
	if is_instance_valid(_visuals):
		if _visuals.ready_texture.is_connected(_on_texture): _visuals.ready_texture.disconnect(_on_texture)
		_visuals.detach_consumer(self)
	_visuals = null
	_preview_id = &""
	_preview_kind = &""
	_version = -1
	_render_dims = Vector2i.ZERO
	still = null
	queue_redraw()

func _exit_tree() -> void:
	release_preview()

func _on_texture(generation: int, id: StringName, image_kind: StringName, version: int) -> void:
	if not is_visible_in_tree() or not is_instance_valid(_visuals) or generation != _visuals.generation or id != _preview_id or image_kind != _preview_kind or version < _version:
		return
	_version = version
	still = _visuals.detail_texture_for(self, id, image_kind)
	queue_redraw()

func configure(state: UniverseState, key: String, visuals: WellVisualService = null) -> void:
	var parts := KnowledgeRef.parse(key)
	var new_kind := parts[0] if not parts.is_empty() else ""
	var image_kind: StringName = &"preview" if new_kind == "well" else (&"star" if new_kind == "star" else &"")
	var planet_still: Texture2D
	if new_kind == "planet":
		var well := state.get_well(parts[1])
		if well:
			for planet in well.planets:
				if planet.id == parts[-1]:
					planet_still = planet.still
					break
		if not planet_still and is_instance_valid(visuals):
			image_kind = &"planet"
	var image_id := StringName(parts[-1]) if new_kind == "well" else StringName(key)
	if subject != key or _visuals != visuals or _preview_kind != image_kind:
		release_preview()
	subject = key
	kind = new_kind
	_item = parts[-1] if not parts.is_empty() else ""
	if not image_kind.is_empty():
		if is_instance_valid(visuals) and is_visible_in_tree():
			if not is_instance_valid(_visuals):
				_visuals = visuals
				_visuals.attach_consumer(self)
				_visuals.ready_texture.connect(_on_texture)
			_preview_id = image_id
			_preview_kind = image_kind
			call_deferred("_sync_panel_preview")
	elif kind == "planet":
		still = planet_still
	elif kind == "station":
		var station := state.get_station(parts[-1])
		if station: still = station.artwork
	elif kind == "ship":
		var info: Dictionary = state.ship_catalog.get(StringName(_item), {})
		still = _sprite_frame(String(info.get("frames_path", "")))
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST if kind == "ship" and still else CanvasItem.TEXTURE_FILTER_PARENT_NODE
	queue_redraw()

func _sprite_frame(path: String) -> Texture2D:
	if path.is_empty() or not ResourceLoader.exists(path):
		return null
	var frames := load(path) as SpriteFrames
	if frames == null or frames.get_animation_names().is_empty():
		return null
	# 与舰体场景一致：战机默认播 jet0，idle 是另一张旧贴图。
	var anim: StringName = &"jet0" if frames.has_animation(&"jet0") else (&"idle" if frames.has_animation(&"idle") else frames.get_animation_names()[0])
	if frames.get_frame_count(anim) <= 0:
		return null
	return frames.get_frame_texture(anim, 0)

func _sync_panel_preview() -> void:
	if not is_instance_valid(_visuals) or _preview_id.is_empty() or _preview_kind.is_empty() or not is_visible_in_tree():
		return
	var panel := _shader_preview_rect()
	if panel.size.x < 16.0 or panel.size.y < 16.0:
		return
	_visuals.pin_preview(self, _preview_id, panel.size)
	var dims := _visuals.panel_render_dims(panel.size, _preview_kind)
	if dims == _render_dims:
		still = _visuals.detail_texture_for(self, _preview_id, _preview_kind)
		if still:
			queue_redraw()
		return
	_render_dims = dims
	still = null
	if not _visuals.detail_texture_for(self, _preview_id, _preview_kind):
		_visuals.request_for(self, _preview_id, _preview_kind, 0)
	else:
		still = _visuals.detail_texture_for(self, _preview_id, _preview_kind)
	queue_redraw()

func _shader_preview_rect() -> Rect2:
	return Rect2(Vector2.ZERO, size).grow(-SHADER_PREVIEW_INSET)

func _poly(points: Array, c: Vector2, scale: float, tint: Color) -> void:
	var vertices := PackedVector2Array()
	for p: Vector2 in points:
		vertices.append(c + p * scale)
	draw_colored_polygon(vertices,tint)

func _label(pos: Vector2, value: String, tint := INK) -> void:
	draw_string(get_theme_default_font(),pos,value,HORIZONTAL_ALIGNMENT_LEFT,-1,12,tint)

func _draw() -> void:
	var bounds := Rect2(Vector2.ZERO,size)
	if size.x < 20 or size.y < 60: return
	draw_rect(bounds, Color("#0a202b"))
	for x in range(14,int(size.x),20):
		for y in range(14,int(size.y),20):
			draw_circle(Vector2(x,y),1.0,Color("#254450"))
	draw_rect(bounds.grow(-1.0),Color("#35606e"),false,1.0)
	if kind in ["well","star"] or _preview_kind == &"planet":
		var preview_area := _shader_preview_rect()
		if still:
			draw_texture_rect(still, preview_area, false)
		else:
			_label(preview_area.position + Vector2(8, 22),"星域预览" if kind == "well" else ("行星预览" if kind == "planet" else "恒星预览"),JADE)
			_label(preview_area.position + Vector2(8, 46),"暂无预览")
		return
	_label(Vector2(12,24),"图鉴 / 参考图",JADE)
	var frame := Rect2(14,38,size.x-28,size.y-70)
	var c := frame.get_center()
	var scale := minf(frame.size.x,frame.size.y)/118.0
	if still:
		var ratio := minf(frame.size.x/still.get_width(),frame.size.y/still.get_height())
		var extent := still.get_size()*ratio
		draw_texture_rect(still,Rect2(c-extent*0.5,extent),false)
	elif kind == "gate":
		_label(Vector2(14,54),"星门 · 航道设施",GOLD)
	elif kind == "planet":
		draw_circle(c,35.0*scale,BLUE.darkened(0.38),true,-1,true)
		draw_arc(c,36.0*scale,2.8,5.7,32,BLUE,3.0*scale,true)
		draw_set_transform(c,-0.23,Vector2(1.0,0.25))
		draw_arc(Vector2.ZERO,55.0*scale,0.0,TAU,48,JADE,3.0*scale,true)
		draw_set_transform(Vector2.ZERO)
	elif kind == "ship":
		_poly([Vector2(0,-53),Vector2(15,-16),Vector2(42,31),Vector2(13,20),Vector2(10,43),Vector2(-10,43),Vector2(-13,20),Vector2(-42,31),Vector2(-15,-16)],c,scale,BLUE)
		draw_line(c-Vector2(0,24)*scale,c+Vector2(0,35)*scale,GOLD,4.0*scale,true)
	elif kind == "weapon":
		_poly([Vector2(-46,9),Vector2(-25,-20),Vector2(35,-20),Vector2(48,-11),Vector2(48,2),Vector2(2,2),Vector2(-2,22),Vector2(-30,22)],c,scale,GOLD)
		draw_rect(Rect2(c+Vector2(-13,-13)*scale,Vector2(21,8)*scale),Color("#0a202b"))
	else:
		_item_mark(c,scale)

func _item_mark(c: Vector2, s: float) -> void:
	match _item:
		"fusion_cell":
			draw_rect(Rect2(c+Vector2(-9,-44)*s,Vector2(18,10)*s),GOLD)
			draw_rect(Rect2(c+Vector2(-26,-34)*s,Vector2(52,72)*s),JADE,false,4.0*s)
			_poly([Vector2(4,-26),Vector2(-12,2),Vector2(1,2),Vector2(-4,27),Vector2(16,-5),Vector2(4,-5)],c,s,GOLD)
		"red_iron_ore":
			_poly([Vector2(-50,23),Vector2(-32,-14),Vector2(-15,-34),Vector2(26,-29),Vector2(48,4),Vector2(37,33),Vector2(-21,38)],c,s,Color("#a14d4d"))
			_poly([Vector2(-32,-14),Vector2(-15,-34),Vector2(26,-29),Vector2(14,-5),Vector2(-14,5)],c,s,Color("#eb8e6a"))
			_poly([Vector2(14,-5),Vector2(26,-29),Vector2(48,4),Vector2(37,33)],c,s,Color("#74354e"))
		"compute_chip":
			for i in range(-2,3):
				for side in [-1,1]:
					draw_rect(Rect2(c+Vector2(i*10-2,side*34-7)*s,Vector2(4,14)*s),GOLD)
					draw_rect(Rect2(c+Vector2(side*34-7,i*10-2)*s,Vector2(14,4)*s),GOLD)
			draw_rect(Rect2(c-Vector2(27,27)*s,Vector2(54,54)*s),Color("#234b69"))
			draw_rect(Rect2(c-Vector2(27,27)*s,Vector2(54,54)*s),BLUE,false,2.0*s)
			draw_rect(Rect2(c-Vector2(14,14)*s,Vector2(28,28)*s),JADE,false,2.0*s)
		"synth_milk_tea":
			_poly([Vector2(-29,-23),Vector2(29,-23),Vector2(20,40),Vector2(-20,40)],c,s,Color("#dd9f81"))
			draw_line(c+Vector2(5,-23)*s,c+Vector2(17,-55)*s,BLUE,5.0*s,true)
			draw_rect(Rect2(c+Vector2(-34,-27)*s,Vector2(68,8)*s),GOLD)
			for p in [Vector2(-12,19),Vector2(0,28),Vector2(10,14),Vector2(11,31)]:
				draw_circle(c+p*s,5.0*s,Color("#543951"),true,-1,true)
		_:
			_poly([Vector2(-35,-25),Vector2(35,-25),Vector2(45,25),Vector2(24,36),Vector2(-24,36),Vector2(-45,25)],c,s,Color("#2e5368"))
			draw_rect(Rect2(c-Vector2(28,18)*s,Vector2(56,40)*s),JADE,false,2.0*s)
			draw_line(c-Vector2(15,-6)*s,c+Vector2(15,6)*s,GOLD,2.0*s,true)