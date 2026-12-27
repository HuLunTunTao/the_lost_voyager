shader_type canvas_item;
render_mode unshaded;

uniform float twinkle : hint_range(0.0, 1.0) = 1.0;

const float CELL_SIZE = 2.0;
const float DENSITY = 0.0009;
const vec3 STAR_COLOR = vec3(0.81, 0.89, 0.95);

// 对固定格子做整数混合，避免浮点正弦哈希在大坐标下退化成斜向条带。
vec3 star_random(vec2 cell, uint seed) {
	uvec3 v = uvec3(uvec2(ivec2(cell)), seed);
	v = v * 1664525u + 1013904223u;
	v.x += v.y * v.z;
	v.y += v.z * v.x;
	v.z += v.x * v.y;
	v ^= v >> 16u;
	v.x += v.y * v.z;
	v.y += v.z * v.x;
	v.z += v.x * v.y;
	return vec3(v >> 8u) / 16777216.0;
}

void fragment() {
	vec3 r = star_random(floor(FRAGCOORD.xy / CELL_SIZE), 1u);
	float a = 0.0;
	if (r.z < DENSITY) {
		float phase = r.y * 6.2831853;
		float speed = 0.9 + r.x * 1.4;
		a = (0.2 + 0.16 * r.x) + twinkle * 0.09 * sin(TIME * speed + phase);
	}
	COLOR = vec4(STAR_COLOR + vec3(r.x - 0.5) * 0.06, clamp(a, 0.0, 1.0));
}
