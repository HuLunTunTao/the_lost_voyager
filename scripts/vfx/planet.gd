@tool
class_name SpacePlanet
extends Node2D

## 太空行星：改自 HyperlinkYourHeart 的 Animated Pixel Art Planet（CC0）。
## https://godotshaders.com/shader/animated-pixel-art-planet/
## 选中本节点即可调颜色、大小、精细程度、动画速度。

const BASE_SURFACE_ROTATION := 0.04
const BASE_CLOUD_ROTATION := 0.03
const BASE_CLOUD_FLUCTUATION := 0.03
const _DEFAULT_MAT: ShaderMaterial = preload("res://resource/shader/space/planet_material.tres")

@export_group("世界身份")
## 仅在可玩重力井中设定的实例 ID；模板留空。
@export var entity_id: StringName
## 玩家看到的正式名称。
@export var display_name: String
@export_group("知识库")
## 实例独享的可选文案。
@export var codex_notes: KnowledgeNotes

## 图鉴静帧路径，玩法中不加载。
@export_file("*.png", "*.webp") var still_path: String

@export_group("大小")
@export_range(64.0, 4000.0, 8.0, "or_greater", "suffix:px") var body_diameter: float = 720.0:
	set(value):
		body_diameter = maxf(value, 32.0)
		_apply_size()

@export_group("颜色")
@export var abyss_color: Color = Color(0.02, 0.05, 0.16, 1.0):
	set(value):
		abyss_color = value
		_apply_look()
@export var ocean_color: Color = Color(0.07, 0.22, 0.48, 1.0):
	set(value):
		ocean_color = value
		_apply_look()
@export var coast_color: Color = Color(0.14, 0.48, 0.42, 1.0):
	set(value):
		coast_color = value
		_apply_look()
@export var land_color: Color = Color(0.25, 0.52, 0.22, 1.0):
	set(value):
		land_color = value
		_apply_look()
@export var highland_color: Color = Color(0.55, 0.50, 0.32, 1.0):
	set(value):
		highland_color = value
		_apply_look()
@export var ice_color: Color = Color(0.86, 0.89, 0.92, 1.0):
	set(value):
		ice_color = value
		_apply_look()
@export var cloud_dark_color: Color = Color(0.72, 0.76, 0.84, 1.0):
	set(value):
		cloud_dark_color = value
		_apply_look()
@export var cloud_bright_color: Color = Color(0.93, 0.95, 0.98, 1.0):
	set(value):
		cloud_bright_color = value
		_apply_look()
@export var atmosphere_inner_color: Color = Color(0.35, 0.55, 0.95, 0.85):
	set(value):
		atmosphere_inner_color = value
		_apply_look()
@export var atmosphere_outer_color: Color = Color(0.75, 0.88, 1.0, 0.2):
	set(value):
		atmosphere_outer_color = value
		_apply_look()

@export_group("云层")
@export_range(0.0, 1.0, 0.01) var cloud_cover: float = 0.3:
	set(value):
		cloud_cover = clampf(value, 0.0, 1.0)
		_apply_look()
@export var cloud_shadows: bool = true:
	set(value):
		cloud_shadows = value
		_apply_look()

@export_group("精细程度")
## 越大格子越细。
@export_range(16.0, 1000.0, 1.0) var pixel_cells: float = 96.0:
	set(value):
		pixel_cells = clampf(value, 16.0, 1000.0)
		_apply_size()
		_apply_look()
## 越大地表噪声越碎。
@export_range(4, 48, 1) var surface_cells: int = 10:
	set(value):
		surface_cells = clampi(value, 4, 48)
		_apply_look()
## 关闭第二层噪声可明显降低 Compatibility 下的填充成本。
@export var surface_secondary: bool = true:
	set(value):
		surface_secondary = value
		_apply_look()

## 地表结构，普通模式保留原有地形。
@export_enum("普通", "海洋", "冰裂", "气态", "熔岩", "陨石坑") var surface_style: int = 0:
	set(value):
		surface_style = value
		_apply_look()
## 在星体前后绘制环带，直径包含外环。
@export var ring_enabled: bool = false:
	set(value):
		ring_enabled = value
		_apply_look()
## 环带长轴的屏幕倾角，单位为度。
@export_range(-90.0, 90.0, 1.0) var ring_angle: float = 0.0:
	set(value):
		ring_angle = value
		_apply_look()
## 环带颜色和最大不透明度。
@export var ring_color: Color = Color(1.0, 0.85, 0.63, 0.84):
	set(value):
		ring_color = value
		_apply_look()

@export_group("动画速度")
## 自转、云层移动、云形变化一起乘这个倍率。
@export_range(0.0, 4.0, 0.01) var animation_speed: float = 1.0:
	set(value):
		animation_speed = maxf(value, 0.0)
		_apply_look()

@export_group("光照")
@export var sun_direction: Vector3 = Vector3(1.0, 0.2, -0.3):
	set(value):
		sun_direction = value
		_apply_look()


@onready var core: Sprite2D = $Core

var _cell_vp: SubViewport
var _cell_rect: ColorRect
var _bake_acc: float = 0.0
const BAKE_PERIOD := 1.0 / 15.0


func _ready() -> void:
	_ensure_cell_viewport()
	_apply_size()
	_apply_look()
	set_process(true)


func _process(delta: float) -> void:
	if _cell_vp == null or Engine.is_editor_hint():
		return
	_bake_acc += delta
	if _bake_acc < BAKE_PERIOD:
		return
	_bake_acc = 0.0
	_request_bake()


func _cell_count() -> int:
	var cells := maxi(int(round(pixel_cells)), 16)
	# 奇数格让圆心落在一个像素正中，像素圆才不会左右不对称。
	if cells % 2 == 0:
		cells += 1
	return cells


func _ensure_cell_viewport() -> void:
	var sprite := _core()
	if sprite == null:
		return
	_recover_cell_viewport()
	if _cell_vp != null and is_instance_valid(_cell_vp):
		_bind_core_to_bake(sprite)
		return
	var source_mat := _source_material(sprite)
	_cell_vp = SubViewport.new()
	_cell_vp.name = "CellViewport"
	_cell_vp.disable_3d = true
	_cell_vp.transparent_bg = true
	_cell_vp.handle_input_locally = false
	_cell_vp.gui_disable_input = true
	_cell_vp.render_target_clear_mode = SubViewport.CLEAR_MODE_ALWAYS
	_cell_vp.render_target_update_mode = _bake_update_mode()
	_cell_vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	_cell_rect = ColorRect.new()
	_cell_rect.name = "Bake"
	_cell_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if source_mat:
		var copy := source_mat.duplicate() as ShaderMaterial
		copy.set_meta("space_planet_owned", true)
		_cell_rect.material = copy
	_cell_vp.add_child(_cell_rect)
	add_child(_cell_vp)
	_bind_core_to_bake(sprite)
	_request_bake()


func _recover_cell_viewport() -> void:
	if _cell_vp != null and is_instance_valid(_cell_vp):
		if _cell_rect == null or not is_instance_valid(_cell_rect):
			_cell_rect = _cell_vp.get_node_or_null("Bake") as ColorRect
		return
	var existing := get_node_or_null("CellViewport") as SubViewport
	if existing == null:
		return
	_cell_vp = existing
	_cell_rect = existing.get_node_or_null("Bake") as ColorRect
	_cell_vp.render_target_update_mode = _bake_update_mode()


func _source_material(sprite: Sprite2D) -> ShaderMaterial:
	var source_mat := sprite.material as ShaderMaterial
	# 屏幕覆盖采样不是行星表面，不能拷进烘焙。
	if source_mat != null and not _is_pixel_coverage(source_mat):
		return source_mat
	if _cell_rect and _cell_rect.material is ShaderMaterial:
		return _cell_rect.material as ShaderMaterial
	return _DEFAULT_MAT


func _bind_core_to_bake(sprite: Sprite2D) -> void:
	sprite.material = null
	sprite.texture = _cell_vp.get_texture()
	sprite.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_keep_pixel_coverage(sprite)


func _is_pixel_coverage(material: Material) -> bool:
	var shader_material := material as ShaderMaterial
	return shader_material != null and shader_material.shader != null and shader_material.shader.resource_path.ends_with("pixel_coverage.gdshader")


func _keep_pixel_coverage(sprite: CanvasItem) -> void:
	# 编辑器里不挂，避免运行时材质写进场景。
	if Engine.is_editor_hint() or sprite == null or not is_inside_tree():
		return
	var coverage := get_node_or_null(^"/root/PixelCoverage")
	if coverage != null and coverage.has_method(&"ensure"):
		coverage.call(&"ensure", sprite)


func _bake_update_mode() -> SubViewport.UpdateMode:
	return SubViewport.UPDATE_ALWAYS if Engine.is_editor_hint() else SubViewport.UPDATE_ONCE


func _request_bake() -> void:
	if _cell_vp == null or not is_instance_valid(_cell_vp):
		return
	if Engine.is_editor_hint():
		_cell_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	else:
		_cell_vp.render_target_update_mode = SubViewport.UPDATE_ONCE


func _apply_size() -> void:
	_ensure_cell_viewport()
	var sprite := _core()
	if sprite == null:
		return
	var cells := _cell_count()
	if _cell_vp:
		_cell_vp.size = Vector2i(cells, cells)
	if _cell_rect:
		_cell_rect.position = Vector2.ZERO
		_cell_rect.size = Vector2(cells, cells)
	var s := body_diameter / float(cells)
	sprite.scale = Vector2(s, s)
	_request_bake()


func _apply_look() -> void:
	var mat := _owned_material()
	if mat == null:
		return
	mat.set_shader_parameter("surface_palette", _row_palette([
		abyss_color, ocean_color, coast_color, land_color, highland_color, ice_color
	]))
	mat.set_shader_parameter("cloud_1_palette", _row_palette([
		cloud_dark_color, cloud_bright_color
	]))
	mat.set_shader_parameter("cloud_2_palette", _row_palette([
		cloud_dark_color, cloud_bright_color
	]))
	mat.set_shader_parameter("atmosphere_palette", _row_palette([
		atmosphere_inner_color, atmosphere_outer_color
	]))
	mat.set_shader_parameter("pixel_scale", float(_cell_count()))
	mat.set_shader_parameter("cloud_1_cover", cloud_cover)
	mat.set_shader_parameter("display_cloud_shadows", cloud_shadows)
	mat.set_shader_parameter("surface_secondary_enabled", surface_secondary)
	mat.set_shader_parameter("surface_style", surface_style)
	mat.set_shader_parameter("ring_enabled", ring_enabled)
	mat.set_shader_parameter("ring_angle", ring_angle)
	mat.set_shader_parameter("ring_color", ring_color)
	mat.set_shader_parameter("surface_primary_cell_amount", surface_cells)
	mat.set_shader_parameter("surface_secondary_cell_amount", surface_cells * 2)
	mat.set_shader_parameter("cloud_1_cell_amount", surface_cells)
	mat.set_shader_parameter("surface_rotation_speed", BASE_SURFACE_ROTATION * animation_speed)
	mat.set_shader_parameter("cloud_1_rotation_speed", BASE_CLOUD_ROTATION * animation_speed)
	mat.set_shader_parameter("cloud_1_fluctuation_speed", BASE_CLOUD_FLUCTUATION * animation_speed)
	mat.set_shader_parameter("sun_direction", sun_direction)
	_request_bake()


func _row_palette(colors: Array) -> ImageTexture:
	var n := maxi(colors.size(), 1)
	var img := Image.create(n, 1, false, Image.FORMAT_RGBA8)
	for i in n:
		var c: Color = colors[i] if i < colors.size() else Color.WHITE
		img.set_pixel(i, 0, c)
	return ImageTexture.create_from_image(img)


func _core() -> Sprite2D:
	if core:
		return core
	return get_node_or_null("Core") as Sprite2D


func _owned_material() -> ShaderMaterial:
	_ensure_cell_viewport()
	var host: CanvasItem = _cell_rect
	if host == null:
		host = _core()
	if host == null:
		return null
	var mat := host.material as ShaderMaterial
	if mat == null:
		return null
	if mat.get_meta("space_planet_owned", false):
		return mat
	var copy := mat.duplicate() as ShaderMaterial
	copy.set_meta("space_planet_owned", true)
	host.material = copy
	return copy
