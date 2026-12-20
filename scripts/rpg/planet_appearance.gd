class_name PlanetAppearance
extends Resource

## 行星外观参数 abyss_color。
@export var abyss_color := Color(0.02, 0.05, 0.16, 1.0)
## 行星外观参数 ocean_color。
@export var ocean_color := Color(0.07, 0.22, 0.48, 1.0)
## 行星外观参数 coast_color。
@export var coast_color := Color(0.14, 0.48, 0.42, 1.0)
## 行星外观参数 land_color。
@export var land_color := Color(0.25, 0.52, 0.22, 1.0)
## 行星外观参数 highland_color。
@export var highland_color := Color(0.55, 0.50, 0.32, 1.0)
## 行星外观参数 ice_color。
@export var ice_color := Color(0.86, 0.89, 0.92, 1.0)
## 行星外观参数 cloud_dark_color。
@export var cloud_dark_color := Color(0.72, 0.76, 0.84, 1.0)
## 行星外观参数 cloud_bright_color。
@export var cloud_bright_color := Color(0.93, 0.95, 0.98, 1.0)
## 行星外观参数 atmosphere_inner_color。
@export var atmosphere_inner_color := Color(0.35, 0.55, 0.95, 0.85)
## 行星外观参数 atmosphere_outer_color。
@export var atmosphere_outer_color := Color(0.35, 0.55, 0.95, 0.2)
## 行星外观参数 cloud_cover。
@export var cloud_cover := 0.22
## 行星外观参数 cloud_shadows。
@export var cloud_shadows := false
## 行星外观参数 pixel_cells。
@export var pixel_cells := 150.0
## 行星外观参数 surface_cells。
@export var surface_cells := 8
## 行星外观参数 surface_secondary。
@export var surface_secondary := false
## 地表结构，普通模式保留原有地形。
@export_enum("普通", "海洋", "冰裂", "气态", "熔岩", "陨石坑") var surface_style: int = 0
## 在星体前后绘制环带，直径包含外环。
@export var ring_enabled: bool = false
## 环带长轴的屏幕倾角，单位为度。
@export_range(-90.0, 90.0, 1.0) var ring_angle: float = 0.0
## 环带颜色和最大不透明度。
@export var ring_color: Color = Color(1.0, 0.85, 0.63, 0.84)

## 行星外观参数 animation_speed。
@export var animation_speed := 0.2
## 行星外观参数 sun_direction。
@export var sun_direction := Vector3(1.0, 0.2, -0.3)


func apply_to(node: SpacePlanet, frozen := false) -> void:
	node.abyss_color = abyss_color
	node.ocean_color = ocean_color
	node.coast_color = coast_color
	node.land_color = land_color
	node.highland_color = highland_color
	node.ice_color = ice_color
	node.cloud_dark_color = cloud_dark_color
	node.cloud_bright_color = cloud_bright_color
	node.atmosphere_inner_color = atmosphere_inner_color
	node.atmosphere_outer_color = atmosphere_outer_color
	node.cloud_cover = cloud_cover
	node.cloud_shadows = cloud_shadows
	node.pixel_cells = pixel_cells
	node.surface_cells = surface_cells
	node.surface_secondary = surface_secondary
	node.surface_style = surface_style
	node.ring_enabled = ring_enabled
	node.ring_angle = ring_angle
	node.ring_color = ring_color
	node.animation_speed = animation_speed if not frozen else 0.0
	node.sun_direction = sun_direction
