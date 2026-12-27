// swirl portal — quangtran · CC0
// 来源：https://godotshaders.com/shader/swirl-portal/
// 适配：星门能量面。着色器主体保持原样；rim_color_source 在材质里指定（原版无默认值），
// portal_noise_texture 使用 tools/generate_portal_noise.py 生成的无缝 FBM 噪声。
// 追加 uniform：open_amount（开合透明度）、activity（激活增亮），均由 GatePortal 驱动。
shader_type canvas_item;

uniform float open_amount : hint_range(0.0, 1.0) = 1.0;
uniform float activity : hint_range(0.0, 1.0) = 0.0;
// 像素风格化（项目追加）：pixel_grid 横向像素块数，<1 关闭；color_levels RGB 量化级数，<2 关闭。
uniform float pixel_grid : hint_range(0.0, 256.0) = 0.0;
uniform float color_levels : hint_range(0.0, 32.0) = 0.0;
uniform sampler2D portal_noise_texture: repeat_enable;
// 流动相位由 GatePortal 按动态速度累加（模 1），不再使用 TIME × speed，避免速度变化时相位跳变。
uniform float flow_phase = 0.0;
uniform float power_stregth : hint_range(0.0, 5.0, 0.1) = 0.3;
uniform vec3 portal_dark_color : source_color = vec3(0.15, 0.0, 0.3);
uniform vec3 portal_bright_color : source_color = vec3(0.3, 0.9, 1.0);
uniform float twist_strength: hint_range(-10.0, 10.0, 0.1) = 3.0;
uniform float rim_color_stregth = 2.0;
uniform vec3 rim_color_source: source_color;


vec2 pixel_snap(vec2 uv) {
	if (pixel_grid < 1.0) {
		return uv;
	}
	return (floor(uv * pixel_grid) + 0.5) / pixel_grid;
}

vec3 quantize_color(vec3 color) {
	if (color_levels < 2.0) {
		return color;
	}
	return floor(clamp(color, 0.0, 1.0) * color_levels + 0.5) / color_levels;
}

void fragment() {
	vec2 centered_uv = pixel_snap(UV) - 0.5;
	float distance_from_centered_uv = length(centered_uv);
	float angle_around_center = atan(centered_uv.y, centered_uv.x);
	float angle_remap = angle_around_center / PI * 0.5 + 0.5;
	vec2 polar_uv = vec2(angle_remap + distance_from_centered_uv * twist_strength, distance_from_centered_uv);
	float noise_value = texture(portal_noise_texture, vec2(polar_uv.x + flow_phase, polar_uv.y + flow_phase)).r;
	float combine_effect = smoothstep(0.4, 0.6, pow(noise_value, power_stregth));
	vec3 portal_color = mix(portal_dark_color, portal_bright_color, combine_effect);
	float mask_circle = smoothstep(0.5, 0.65, 1.0 - distance_from_centered_uv);
	float center_hole_mask = smoothstep(0.03, 0.1, distance_from_centered_uv);
	float rim_rising = smoothstep(0.25, 0.5, distance_from_centered_uv);
	float rim_falling = smoothstep(0.5, 0.25, distance_from_centered_uv);
	float rim_mask = rim_rising * rim_falling;
	COLOR = vec4(vec3(portal_color * center_hole_mask + rim_mask * rim_color_source * rim_color_stregth), mask_circle * noise_value);
	COLOR.a *= smoothstep(0.0, 0.45, open_amount);
	COLOR.rgb *= 1.0 + activity * 0.15;
	COLOR.rgb = quantize_color(COLOR.rgb);
}
