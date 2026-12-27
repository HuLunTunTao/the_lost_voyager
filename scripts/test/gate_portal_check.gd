extends "res://scripts/test/enterprise_checks.gd"

## 星门能量面检查：门洞扫描、统一 Profile 接口（4 种样式 × 3 种门框的尺寸/调色板/效果/像素风格化映射）、
## 10 座正式星门的 Profile 绑定与差异化，以及真实 Ship 靠近 / 进入 / 远离时自动展开、激活与收起。

const GATE_SCENES := {
	&"tripod": "res://scene/entity/world/jump_gate.tscn",
	&"hexagon": "res://scene/entity/world/gate_hexagon.tscn",
	&"crescent": "res://scene/entity/world/gate_crescent.tscn",
}
const SHIP_SCENE := preload("res://scene/entity/ship/ship.tscn")
const PROFILE_DIR := "res://resource/portal_profiles/"
const WELL_IDS: Array[StringName] = [
	&"qiming_hub", &"red_iron_belt", &"shattered_rim", &"twin_tide", &"amber_forge",
	&"mirror_sea", &"ever_summer", &"ember_gate", &"glass_shoal", &"silt_haven",
]
const PORTAL_STYLES: Array[GatePortalProfile.Style] = [
	GatePortalProfile.Style.SWIRLING,
	GatePortalProfile.Style.SWIRL,
	GatePortalProfile.Style.TEXTURE_VORTEX,
	GatePortalProfile.Style.WORMHOLE,
]


func _run() -> void:
	_check_hole_scan()
	_check_profiles_and_wells()
	await _check_style_matrix()
	_check_phase_continuity()
	await _check_auto_behavior()
	done("gate_portal")


func _check_hole_scan() -> void:
	var tripod_texture := load("res://resource/sprite/jump_gate/gate_tripod.png") as Texture2D
	var hole := GatePortal.measure_hole_radius(tripod_texture)
	check(hole > 300.0 and hole < 360.0, "三节点门洞半径中位数合理: %.1f" % hole)
	check(is_equal_approx(hole, GatePortal.measure_hole_radius(tripod_texture)), "门洞扫描缓存一致")
	check(GatePortal.measure_hole_radius(null) == 0.0, "空贴图门洞半径为 0")


func _check_profiles_and_wells() -> void:
	var default_profile := load(PROFILE_DIR + "default.tres") as GatePortalProfile
	check(default_profile != null and default_profile.style == GatePortalProfile.Style.WORMHOLE
		and default_profile.pixelated and default_profile.pixel_blocks == 64 and default_profile.color_levels == 0,
		"默认 Profile：Wormhole + 像素 64 块")
	var styles_seen := {}
	var palettes_seen := {}
	for well_id: StringName in WELL_IDS:
		var profile_path := PROFILE_DIR + String(well_id) + ".tres"
		var profile := load(profile_path) as GatePortalProfile
		check(profile != null, "井能量面配置存在 %s" % well_id)
		if profile == null:
			continue
		check(profile.pixelated and profile.pixel_blocks == 64 and profile.color_levels == 0,
			"井配置使用像素 64 块 %s" % well_id)
		styles_seen[profile.style] = true
		palettes_seen["%s|%s|%s|%s" % [profile.primary_color, profile.secondary_color, profile.accent_color, profile.core_color]] = true
		var packed := load("res://scene/world/wells/%s.tscn" % well_id) as PackedScene
		var bound_profile: GatePortalProfile = null
		if packed != null:
			var state := packed.get_state()
			for node_index in state.get_node_count():
				if state.get_node_name(node_index) != &"MainGate":
					continue
				for property_index in state.get_node_property_count(node_index):
					if state.get_node_property_name(node_index, property_index) == &"portal_profile":
						bound_profile = state.get_node_property_value(node_index, property_index) as GatePortalProfile
		check(bound_profile != null and bound_profile.resource_path == profile_path,
			"井场景 MainGate 绑定对应 Profile %s" % well_id)
	check(styles_seen.size() == PORTAL_STYLES.size(), "10 座星门覆盖全部 4 种样式")
	check(palettes_seen.size() >= 8, "不同星门使用不同调色板（%d 套）" % palettes_seen.size())


func _check_style_matrix() -> void:
	for frame_id: StringName in GATE_SCENES:
		var scene := load(String(GATE_SCENES[frame_id])) as PackedScene
		for style: GatePortalProfile.Style in PORTAL_STYLES:
			var profile := GatePortalProfile.new()
			profile.style = style
			profile.primary_color = Color(0.2, 0.4, 0.6, 1.0)
			profile.secondary_color = Color(0.8, 0.5, 0.2, 1.0)
			profile.accent_color = Color(0.9, 0.9, 0.3, 1.0)
			profile.core_color = Color(0.01, 0.02, 0.03, 1.0)
			profile.flow_scale = 1.2
			profile.energy_scale = 1.1
			profile.twist_scale = 0.9
			profile.activity_boost = 1.0
			profile.pixelated = true
			profile.pixel_blocks = 64
			profile.color_levels = 0
			var gate := scene.instantiate() as JumpGate
			gate.portal_profile = profile
			gate.set_process(false)
			root.add_child(gate)
			var portal := gate.get_node("Portal") as GatePortal
			var frame := gate.get_node("Frame") as Sprite2D
			var measured := GatePortal.measure_hole_radius(frame.texture) * absf(frame.scale.x)
			var ratio := float(GatePortalProfile.RECT_PER_HOLE[style])
			check(portal.visible and portal.material is ShaderMaterial and portal.profile == profile,
				"样式 %d 门框 %s 挂载 Profile 材质" % [style, frame_id])
			check(absf(portal.size.x - measured * ratio * 2.0) < 0.05 and portal.size.x > measured * 2.0,
				"样式 %d 门框 %s 能量面尺寸盖住门洞" % [style, frame_id])
			gate.set_portal_preview(0.0, 0.0, true)
			check(is_equal_approx(portal.open_amount, 0.0) and is_equal_approx(portal.activity, 0.0),
				"样式 %d 门框 %s 可落到关闭态" % [style, frame_id])
			check(portal.scale.is_equal_approx(Vector2.ONE if not profile.opens_by_scale() else Vector2.ONE * 0.22),
				"样式 %d 门框 %s 关闭态缩放符合开合方式" % [style, frame_id])
			gate.set_portal_preview(1.0, 1.0, true)
			check(is_equal_approx(portal.open_amount, 1.0) and is_equal_approx(portal.activity, 1.0),
				"样式 %d 门框 %s 可落到激活态" % [style, frame_id])
			check(portal.scale.is_equal_approx(Vector2.ONE), "样式 %d 门框 %s 激活态缩放为 1" % [style, frame_id])
			var material := portal.material as ShaderMaterial
			_check_material(profile, material, ratio, frame_id)
			profile.pixelated = false
			gate.set_portal_profile(profile)
			material = portal.material as ShaderMaterial
			check(portal.profile == profile and is_equal_approx(float(material.get_shader_parameter("pixel_grid")), 0.0),
				"样式 %d 门框 %s 关闭像素风格化恢复平滑" % [style, frame_id])
			profile.pixelated = true
			profile.pixel_blocks = 48
			profile.color_levels = 8
			gate.set_portal_profile(profile)
			material = portal.material as ShaderMaterial
			check(is_equal_approx(float(material.get_shader_parameter("pixel_grid")), roundf(48.0 * ratio))
				and is_equal_approx(float(material.get_shader_parameter("color_levels")), 8.0),
				"样式 %d 门框 %s 像素块数与量化级数生效" % [style, frame_id])
			gate.queue_free()
			await process_frame


func _check_material(profile: GatePortalProfile, material: ShaderMaterial, ratio: float, frame_id: StringName) -> void:
	var style := profile.style
	check(is_equal_approx(float(material.get_shader_parameter("open_amount")), 1.0), "样式 %d 门框 %s open_amount" % [style, frame_id])
	check(is_equal_approx(float(material.get_shader_parameter("pixel_grid")), roundf(64.0 * ratio)),
		"样式 %d 门框 %s 像素 64 块网格" % [style, frame_id])
	check(is_equal_approx(float(material.get_shader_parameter("color_levels")), 0.0), "样式 %d 门框 %s 默认不量化颜色" % [style, frame_id])
	match style:
		GatePortalProfile.Style.SWIRLING:
			check(_color_eq(material.get_shader_parameter("color_outer"), profile.primary_color)
				and _color_eq(material.get_shader_parameter("color_inner"), profile.secondary_color)
				and _color_eq(material.get_shader_parameter("core_color"), profile.core_color),
				"Swirling 调色板映射 %s" % frame_id)
			check(is_equal_approx(float(material.get_shader_parameter("appear")), 1.0), "Swirling 使用原生 appear")
			check(is_equal_approx(float(material.get_shader_parameter("twist")), GatePortalProfile.SWIRLING_TWIST * profile.twist_scale), "Swirling twist 倍率")
			check(is_equal_approx(float(material.get_shader_parameter("energy")), GatePortalProfile.SWIRLING_ENERGY * profile.energy_scale * 1.3077), "Swirling energy 倍率")
			check(is_equal_approx(profile.phase_rates(1.0).x, GatePortalProfile.SWIRLING_FLOW * profile.flow_scale * 2.35), "Swirling flow 倍率")
			check(is_equal_approx(float(material.get_shader_parameter("flow_phase")), 0.0), "Swirling 使用累加相位")
		GatePortalProfile.Style.SWIRL:
			check(_color_eq(material.get_shader_parameter("portal_dark_color"), profile.primary_color)
				and _color_eq(material.get_shader_parameter("portal_bright_color"), profile.secondary_color)
				and _color_eq(material.get_shader_parameter("rim_color_source"), profile.accent_color),
				"Swirl 调色板映射 %s" % frame_id)
			check(is_equal_approx(profile.phase_rates(1.0).x, GatePortalProfile.SWIRL_FLOW * profile.flow_scale * 3.0), "Swirl speed 倍率")
			check(is_equal_approx(float(material.get_shader_parameter("twist_strength")), GatePortalProfile.SWIRL_TWIST * profile.twist_scale), "Swirl twist 倍率")
			check(is_equal_approx(float(material.get_shader_parameter("rim_color_stregth")), GatePortalProfile.SWIRL_RIM * profile.energy_scale * 1.4), "Swirl rim 倍率")
			check(is_equal_approx(float(material.get_shader_parameter("flow_phase")), 0.0), "Swirl 使用累加相位")
			check(is_equal_approx(float(material.get_shader_parameter("activity")), 1.0), "Swirl activity 参数")
		GatePortalProfile.Style.TEXTURE_VORTEX:
			check(_color_eq(material.get_shader_parameter("portal_tint"), profile.primary_color), "Texture Vortex 主色染色 %s" % frame_id)
			check(is_equal_approx(float(material.get_shader_parameter("twist_strength")), GatePortalProfile.VORTEX_TWIST * profile.twist_scale * 1.375), "Texture Vortex twist 倍率")
			var vortex_rates := profile.phase_rates(1.0)
			check(is_equal_approx(vortex_rates.y, GatePortalProfile.VORTEX_PULSATION * profile.flow_scale * 2.5714), "Texture Vortex 呼吸倍率")
			check(is_equal_approx(vortex_rates.x, GatePortalProfile.VORTEX_ROTATION * profile.flow_scale * 4.2), "Texture Vortex 旋转倍率")
			check(is_equal_approx(vortex_rates.z, GatePortalProfile.VORTEX_SCROLL_X * profile.flow_scale * 3.0), "Texture Vortex 滚动倍率")
			check(is_equal_approx(float(material.get_shader_parameter("pulsation_phase")), 0.0)
				and is_equal_approx(float(material.get_shader_parameter("rotation_phase")), 0.0)
				and (material.get_shader_parameter("scroll_phase") as Vector2).is_zero_approx(), "Texture Vortex 使用累加相位")
			check(is_equal_approx(float(material.get_shader_parameter("breath_magnitude")), GatePortalProfile.VORTEX_BREATH * profile.twist_scale), "Texture Vortex 呼吸幅度")
			check(is_equal_approx(float(material.get_shader_parameter("activity")), 1.0), "Texture Vortex activity 参数")
		GatePortalProfile.Style.WORMHOLE:
			check(_color_eq(material.get_shader_parameter("center_color"), profile.core_color)
				and _color_eq(material.get_shader_parameter("blue"), profile.primary_color)
				and _color_eq(material.get_shader_parameter("bright_blue"), profile.secondary_color)
				and _color_eq(material.get_shader_parameter("cyan"), profile.accent_color),
				"Wormhole 调色板映射 %s" % frame_id)
			check(_color_eq(material.get_shader_parameter("deep_blue"), profile.primary_color.darkened(0.72)), "Wormhole 深蓝云由主色推导")
			check(is_equal_approx(float(material.get_shader_parameter("rotation_speed")), GatePortalProfile.WORMHOLE_ROTATION * profile.flow_scale), "Wormhole 旋转倍率")
			check(is_equal_approx(float(material.get_shader_parameter("turbulence_speed")), GatePortalProfile.WORMHOLE_TURBULENCE * profile.flow_scale), "Wormhole 湍流倍率")
			check(is_equal_approx(float(material.get_shader_parameter("swirl_strength")), GatePortalProfile.WORMHOLE_SWIRL * profile.twist_scale), "Wormhole 涡旋倍率")
			check(is_equal_approx(float(material.get_shader_parameter("glow_strength")), GatePortalProfile.WORMHOLE_GLOW * profile.energy_scale), "Wormhole 辉光倍率")
			check(is_equal_approx(float(material.get_shader_parameter("cloud_brightness")), GatePortalProfile.WORMHOLE_CLOUD * profile.energy_scale), "Wormhole 云亮度倍率")
			check(is_equal_approx(float(material.get_shader_parameter("activity")), 1.0), "Wormhole 使用原生 activity")


func _check_phase_continuity() -> void:
	var profile := load(PROFILE_DIR + "mirror_sea.tres") as GatePortalProfile
	var delta := 0.25
	var idle := profile.advance_phases(Vector4.ZERO, 0.0, delta)
	check(idle.is_equal_approx(profile.phase_rates(0.0) * delta), "待机相位按基速推进")
	# 激活切换的那一帧只按当前速度推进一个 delta，不叠加已运行时间（旧 TIME × 速度 会按 TIME 跳相位）。
	var active := profile.advance_phases(idle, 1.0, delta)
	check(active.is_equal_approx(idle + profile.phase_rates(1.0) * delta), "激活切换时相位连续推进")
	var fine := Vector4.ZERO
	for i in 240:
		fine = profile.advance_phases(fine, 1.0, 1.0 / 240.0)
	var coarse := Vector4.ZERO
	for i in 4:
		coarse = profile.advance_phases(coarse, 1.0, 0.25)
	check(fine.distance_to(coarse) < 0.0001, "相位累加与步长无关: %s / %s" % [str(fine), str(coarse)])
	var wrapped := profile.advance_phases(Vector4(TAU - 0.01, TAU - 0.01, 0.99, 0.99), 0.0, 0.25)
	check(wrapped.x >= 0.0 and wrapped.x < TAU and wrapped.y >= 0.0 and wrapped.y < TAU
		and wrapped.z >= 0.0 and wrapped.z < 1.0 and wrapped.w >= 0.0 and wrapped.w < 1.0, "相位按周期回卷: %s" % str(wrapped))


func _check_auto_behavior() -> void:
	var gate := (load(String(GATE_SCENES[&"crescent"])) as PackedScene).instantiate() as JumpGate
	gate.position = Vector2(2000.0, 600.0)
	root.add_child(gate)
	var ship := SHIP_SCENE.instantiate() as Ship
	ship.use_player_pilot = false
	ship.npc_profile = null
	ship.global_position = gate.global_position + Vector2(-300.0, 0.0)
	root.add_child(ship)
	ship.set_physics_process(false)
	for frame in 4:
		await physics_frame
	for frame in 90:
		await process_frame
		if gate.portal_progress().x > 0.99:
			break
	check(gate.portal_progress().x > 0.99 and gate.portal_progress().y < 0.05,
		"舰船靠近自动展开且未激活: %s" % str(gate.portal_progress()))

	ship.global_position = gate.global_position + Vector2(-60.0, 0.0)
	for frame in 4:
		await physics_frame
	for frame in 90:
		await process_frame
		if gate.portal_progress().y > 0.99:
			break
	check(gate.portal_progress().y > 0.99, "舰船进入触发半径自动激活: %s" % str(gate.portal_progress()))

	ship.global_position = gate.global_position + Vector2(-1200.0, 0.0)
	for frame in 4:
		await physics_frame
	for frame in 160:
		await process_frame
		if gate.portal_progress().x < 0.01 and gate.portal_progress().y < 0.01:
			break
	check(gate.portal_progress().x < 0.01 and gate.portal_progress().y < 0.01,
		"舰船远离后自动收起: %s" % str(gate.portal_progress()))

	var twin_tide := load(PROFILE_DIR + "twin_tide.tres") as GatePortalProfile
	gate.set_portal_profile(twin_tide)
	var material := (gate.get_node("Portal") as GatePortal).material as ShaderMaterial
	check(gate.portal_profile == twin_tide and _color_eq(material.get_shader_parameter("portal_bright_color"), twin_tide.secondary_color),
		"运行时切换 Profile 即时生效")
	ship.queue_free()
	gate.queue_free()
	await process_frame


func _color_eq(a: Variant, b: Color) -> bool:
	return a is Color and (a as Color).is_equal_approx(b)
