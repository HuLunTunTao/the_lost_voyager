// 2D Swirling Vortex Portal — Stinkysunstep · MIT
// 来源：https://godotshaders.com/shader/2d-swirling-vortex-portal/
// 适配：星门能量面。着色器主体保持原样；portal_texture 使用
// tools/generate_portal_noise.py 生成的无缝星云贴图 portal_cloud.png。
// 追加 uniform：open_amount（开合透明度）、activity（激活增亮），均由 GatePortal 驱动。
shader_type canvas_item;

uniform float open_amount : hint_range(0.0, 1.0) = 1.0;
uniform float activity : hint_range(0.0, 1.0) = 0.0;
// 像素风格化（项目追加）：pixel_grid 横向像素块数，<1 关闭；color_levels RGB 量化级数，<2 关闭。
uniform float pixel_grid : hint_range(0.0, 256.0) = 0.0;
uniform float color_levels : hint_range(0.0, 32.0) = 0.0;

// The texture that will be distorted and scrolled for the portal effect
uniform sampler2D portal_texture : source_color, filter_linear_mipmap_anisotropic;

// --- Effect Configuration ---

// General color tint for the portal
uniform vec4 portal_tint : source_color = vec4(1.0, 1.0, 1.0, 1.0);

// Vortex Shape and Twist
// Defines the radius from the center where the vortex effects (like twist) are prominent.
uniform float vortex_effect_radius : hint_range(0.01, 1.0, 0.01) = 0.5;
// Strength of the twisting effect. Higher values mean more spiraling.
uniform float twist_strength : hint_range(0.0, 30.0, 0.1) = 8.0;

// Pulsation (Timing and Magnitude)
// 以下三项相位由 GatePortal 按动态速度累加（不再使用 TIME × 速度），
// 保证 activity 改变速度时相位连续；周期回卷避免长时间运行后浮点精度下降。
// 脉动相位（弧度）；pulsation_speed 对应的角速度由 GatePortal 累加。
uniform float pulsation_phase = 0.0;
// Magnitude of the shrink/expand "breathing" effect.
uniform float breath_magnitude : hint_range(-0.3, 0.3, 0.005) = 0.05;

// Overall Rotation
// 整体旋转相位（弧度），取代 TIME × overall_rotation_speed。
uniform float rotation_phase = 0.0;

// Texture Scrolling
// 贴图滚动相位（x、y 周期），取代 TIME × texture_scroll_speed。
uniform vec2 scroll_phase = vec2(0.0, 0.0);

// Appearance
// How soft the edge of the portal fades to transparency.
uniform float edge_softness : hint_range(0.01, 0.5, 0.005) = 0.1;


// --- Utility Functions ---

// Rotation matrix function
mat2 rotate(float angle) {
    float s = sin(angle);
    float c = cos(angle);
    return mat2(vec2(c, -s), vec2(s, c));
}

// --- Fragment Shader Logic ---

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
    // --- 1. UV Preparation and Aspect Correction ---
    vec2 node_pixel_size = 1.0 / TEXTURE_PIXEL_SIZE;
    vec2 uv = pixel_snap(UV) - 0.5;

    if (node_pixel_size.x > node_pixel_size.y) {
        uv.x *= node_pixel_size.x / node_pixel_size.y;
    } else if (node_pixel_size.y > node_pixel_size.x) {
        uv.y *= node_pixel_size.y / node_pixel_size.x;
    }

    // --- 2. Time-based Progress for Pulsation ---
    float time_progress = sin(pulsation_phase);

    // --- 3. Overall Rotation ---
    if (rotation_phase != 0.0) {
        uv = rotate(rotation_phase) * uv;
    }

    // --- 4. Calculate Distance and Angle (Polar Coordinates) ---
    float distance_from_center = length(uv);

    // --- 5. Vortex/Twist Effect ---
    float twist_spatial_factor = smoothstep(0.0, vortex_effect_radius, vortex_effect_radius - distance_from_center);
    float current_animated_twist = twist_strength * time_progress;
    float twist_angle = twist_spatial_factor * current_animated_twist;

    if (distance_from_center < vortex_effect_radius) {
        uv = rotate(twist_angle) * uv;
    }

    // --- 6. Pulsating Shrink/Expand ("Breathing") Effect ---
    float breath_value = breath_magnitude * time_progress;
    if (distance_from_center > 0.0001) {
        float new_radial_distance = max(0.0, distance_from_center + breath_value);
        uv *= (new_radial_distance / distance_from_center);
    }

    // --- 7. Texture Scrolling ---
    // 滚动相位由 GatePortal 累加，x/y 分别按 1.0 周期回卷。
    vec2 scroll_offset = scroll_phase;
    vec2 final_scrolling_uv = uv + scroll_offset;

    // --- 8. Revert Aspect Correction and De-center for Texture Sampling ---
    if (node_pixel_size.x > node_pixel_size.y) {
        final_scrolling_uv.x /= (node_pixel_size.x / node_pixel_size.y);
    } else if (node_pixel_size.y > node_pixel_size.x) {
        final_scrolling_uv.y /= (node_pixel_size.y / node_pixel_size.x);
    }
    final_scrolling_uv += 0.5;

    // --- 9. Alpha Calculation for Portal Edge ---
    float alpha = smoothstep(vortex_effect_radius, vortex_effect_radius - edge_softness, distance_from_center);

    // --- 10. Texture Sampling and Final Color ---
    vec4 texture_color = texture(portal_texture, fract(final_scrolling_uv));
    
    COLOR = texture_color * portal_tint;
    COLOR.a *= alpha;
    COLOR.a *= smoothstep(0.0, 0.45, open_amount);
    COLOR.rgb *= 1.0 + activity * 0.15;
    COLOR.rgb = quantize_color(COLOR.rgb);

    if (UV.x < 0.0 || UV.x > 1.0 || UV.y < 0.0 || UV.y > 1.0) {
        COLOR.a = 0.0;
    }
}
