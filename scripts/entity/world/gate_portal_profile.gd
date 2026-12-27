class_name GatePortalProfile
extends Resource

## 星门能量面统一配置：样式、四色调色板、效果倍率与像素风格化参数。
## 四种样式由 apply_to() 映射到各自着色器 uniform；不同星门只需换一份 .tres（见 resource/portal_profiles/）。

enum Style { SWIRLING, SWIRL, TEXTURE_VORTEX, WORMHOLE }

const SWIRLING_MATERIAL: ShaderMaterial = preload("res://resource/shader/fx/gate/gate_portal_swirling_material.tres")
const SWIRL_MATERIAL: ShaderMaterial = preload("res://resource/shader/fx/gate/gate_portal_swirl_material.tres")
const TEXTURE_VORTEX_MATERIAL: ShaderMaterial = preload("res://resource/shader/fx/gate/gate_portal_texture_vortex_material.tres")
const WORMHOLE_MATERIAL: ShaderMaterial = preload("res://resource/shader/fx/gate/gate_portal_wormhole_material.tres")

# 能量面方形画布边长 = 门洞半径 × 2 × 该系数。UV 跨满整个画布，画布边长 = 有效圆面半径 / 圆面占比；
# 取值让各着色器的圆面刚好盖住门洞、外沿淡出部分藏进门框下方。
const RECT_PER_HOLE := {
	Style.SWIRLING: 1.06 / (2.0 * 0.38),
	Style.SWIRL: 1.24,
	Style.TEXTURE_VORTEX: 1.09,
	Style.WORMHOLE: 1.46,
}

# 各样式基准常量（与材质模板默认值一致）；flow_scale / energy_scale / twist_scale 以此为 1.0 倍率。
const SWIRLING_FLOW := 0.6667
const SWIRLING_ENERGY := 1.3
const SWIRLING_TWIST := 0.5
const SWIRL_FLOW := 0.3
const SWIRL_TWIST := 3.0
const SWIRL_RIM := 2.0
const SWIRL_POWER := 0.3
const VORTEX_TWIST := 8.0
const VORTEX_PULSATION := 0.7
const VORTEX_ROTATION := 0.25
const VORTEX_SCROLL_X := 0.08
const VORTEX_SCROLL_Y := 0.03
const VORTEX_BREATH := 0.05
const WORMHOLE_ROTATION := 0.22
const WORMHOLE_TURBULENCE := 0.32
const WORMHOLE_SWIRL := 4.2
const WORMHOLE_GLOW := 1.65
const WORMHOLE_CLOUD := 1.15

@export_group("样式")
## 能量面着色器样式。
@export var style: Style = Style.WORMHOLE
@export_group("调色板")
## 主色：SWIRLING 外圈 / SWIRL 暗部 / TEXTURE_VORTEX 星云染色 / WORMHOLE 深蓝云与蓝环。
@export var primary_color: Color = Color(0.0, 0.28, 0.58, 1.0)
## 次色：SWIRLING 内圈 / SWIRL 亮部 / WORMHOLE 亮蓝环（TEXTURE_VORTEX 不读取）。
@export var secondary_color: Color = Color(0.05, 0.72, 1.0, 1.0)
## 点缀色：SWIRL 边缘光 / WORMHOLE 青色高光与星点（SWIRLING / TEXTURE_VORTEX 不读取）。
@export var accent_color: Color = Color(0.25, 0.94, 1.0, 1.0)
## 核心色：SWIRLING 暗核 / WORMHOLE 中心与深空底色（SWIRL / TEXTURE_VORTEX 不读取）。
@export var core_color: Color = Color(0.001, 0.005, 0.012, 1.0)
@export_group("效果")
## 流动 / 旋转速度倍率（1 = 样式基准）。
@export_range(0.1, 3.0, 0.05) var flow_scale: float = 1.0
## 能量 / 辉光 / 亮度倍率（1 = 样式基准）。
@export_range(0.2, 3.0, 0.05) var energy_scale: float = 1.0
## 扭转 / 涡旋强度倍率（1 = 样式基准）。
@export_range(0.2, 3.0, 0.05) var twist_scale: float = 1.0
## 激活增强倍率（0 = 激活时不变，1 = 样式默认增强）。
@export_range(0.0, 2.0, 0.05) var activity_boost: float = 1.0
@export_group("像素风格化")
## 是否启用像素风格化（按像素块中心采样并可选量化颜色；关闭则平滑渲染）。
@export var pixelated: bool = true
## 门洞直径方向的像素块数（64 = 默认）。
@export_range(16, 160, 1) var pixel_blocks: int = 64
## 颜色量化级数（0 或 1 表示不量化）。
@export_range(0, 32, 1) var color_levels: int = 0


## 复制模板材质，保证每座门的参数互不影响。
func make_material() -> ShaderMaterial:
	var template: ShaderMaterial = null
	match style:
		Style.SWIRLING:
			template = SWIRLING_MATERIAL
		Style.SWIRL:
			template = SWIRL_MATERIAL
		Style.TEXTURE_VORTEX:
			template = TEXTURE_VORTEX_MATERIAL
		Style.WORMHOLE:
			template = WORMHOLE_MATERIAL
	return template.duplicate() as ShaderMaterial if template != null else null


## 能量面方形画布边长（像素）。
func canvas_side(hole_radius: float) -> float:
	return hole_radius * float(RECT_PER_HOLE.get(style, 2.6)) * 2.0


## 着色器 pixel_grid：画布横向像素块数；未开启像素风格化时为 0。
func pixel_grid() -> float:
	if not pixelated or pixel_blocks <= 0:
		return 0.0
	return maxf(1.0, roundf(float(pixel_blocks) * float(RECT_PER_HOLE.get(style, 2.6))))


## SWIRLING 由原生 appear 参数控制半径开合；其余样式用节点缩放 + 透明度做出展开效果。
func opens_by_scale() -> bool:
	return style != Style.SWIRLING


## 各通道相位推进速度：x = 流动/整体旋转，y = 脉动，z = 横向滚动，w = 纵向滚动。
## 着色器消费累加相位而不是 TIME × 速度，因此 activity 改变速度时只改变相位增速，不会跳变。
func phase_rates(activity: float) -> Vector4:
	var boost := clampf(activity * activity_boost, 0.0, 1.0)
	match style:
		Style.SWIRLING:
			return Vector4(SWIRLING_FLOW * flow_scale * (1.0 + 1.35 * boost), 0.0, 0.0, 0.0)
		Style.SWIRL:
			return Vector4(SWIRL_FLOW * flow_scale * (1.0 + 2.0 * boost), 0.0, 0.0, 0.0)
		Style.TEXTURE_VORTEX:
			return Vector4(
				VORTEX_ROTATION * flow_scale * (1.0 + 3.2 * boost),
				VORTEX_PULSATION * flow_scale * (1.0 + 1.5714 * boost),
				VORTEX_SCROLL_X * flow_scale * (1.0 + 2.0 * boost),
				VORTEX_SCROLL_Y * flow_scale)
	return Vector4.ZERO


## 按当前 activity 对应的速度推进各通道相位；按各自周期回卷，避免长时间运行后浮点精度下降。
func advance_phases(phases: Vector4, activity: float, delta: float) -> Vector4:
	var next := phases + phase_rates(activity) * maxf(delta, 0.0)
	match style:
		Style.SWIRLING:
			next.x = fposmod(next.x, 2.0)
		Style.SWIRL:
			next.x = fposmod(next.x, 1.0)
		Style.TEXTURE_VORTEX:
			next.x = fposmod(next.x, TAU)
			next.y = fposmod(next.y, TAU)
			next.z = fposmod(next.z, 1.0)
			next.w = fposmod(next.w, 1.0)
	return next


## 统一下发：开合、激活增强、调色板、效果倍率与像素风格化；phases 为 GatePortal 累加的动画相位。
func apply_to(material: ShaderMaterial, open_amount: float, activity: float, phases: Vector4 = Vector4.ZERO) -> void:
	if material == null:
		return
	var boost := activity * activity_boost
	var activity_amount := clampf(boost, 0.0, 1.0)
	material.set_shader_parameter("open_amount", open_amount)
	material.set_shader_parameter("pixel_grid", pixel_grid())
	material.set_shader_parameter("color_levels", float(color_levels) if pixelated and pixel_blocks > 0 else 0.0)
	match style:
		Style.SWIRLING:
			material.set_shader_parameter("appear", open_amount)
			material.set_shader_parameter("color_outer", primary_color)
			material.set_shader_parameter("color_inner", secondary_color)
			material.set_shader_parameter("core_color", core_color)
			material.set_shader_parameter("twist", SWIRLING_TWIST * twist_scale)
			material.set_shader_parameter("energy", SWIRLING_ENERGY * energy_scale * (1.0 + 0.3077 * boost))
			material.set_shader_parameter("flow_phase", phases.x)
		Style.SWIRL:
			material.set_shader_parameter("portal_dark_color", primary_color)
			material.set_shader_parameter("portal_bright_color", secondary_color)
			material.set_shader_parameter("rim_color_source", accent_color)
			material.set_shader_parameter("twist_strength", SWIRL_TWIST * twist_scale)
			material.set_shader_parameter("flow_phase", phases.x)
			material.set_shader_parameter("rim_color_stregth", SWIRL_RIM * energy_scale * (1.0 + 0.4 * boost))
			material.set_shader_parameter("power_stregth", SWIRL_POWER + 0.2 * boost)
			material.set_shader_parameter("activity", activity_amount)
		Style.TEXTURE_VORTEX:
			material.set_shader_parameter("portal_tint", primary_color)
			material.set_shader_parameter("twist_strength", VORTEX_TWIST * twist_scale * (1.0 + 0.375 * boost))
			material.set_shader_parameter("pulsation_phase", phases.y)
			material.set_shader_parameter("rotation_phase", phases.x)
			material.set_shader_parameter("scroll_phase", Vector2(phases.z, phases.w))
			material.set_shader_parameter("breath_magnitude", VORTEX_BREATH * twist_scale)
			material.set_shader_parameter("activity", activity_amount)
		Style.WORMHOLE:
			material.set_shader_parameter("center_color", core_color)
			material.set_shader_parameter("deep_blue", primary_color.darkened(0.72))
			material.set_shader_parameter("blue", primary_color)
			material.set_shader_parameter("bright_blue", secondary_color)
			material.set_shader_parameter("cyan", accent_color)
			material.set_shader_parameter("rotation_speed", WORMHOLE_ROTATION * flow_scale)
			material.set_shader_parameter("turbulence_speed", WORMHOLE_TURBULENCE * flow_scale)
			material.set_shader_parameter("swirl_strength", WORMHOLE_SWIRL * twist_scale)
			material.set_shader_parameter("glow_strength", WORMHOLE_GLOW * energy_scale)
			material.set_shader_parameter("cloud_brightness", WORMHOLE_CLOUD * energy_scale)
			material.set_shader_parameter("activity", activity_amount)
