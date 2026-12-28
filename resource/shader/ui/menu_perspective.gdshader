shader_type canvas_item;

// 以控件中心为原点投影。字形上缘远离相机，左右两侧向消失点汇聚。
uniform vec2 center = vec2(400.0, 64.0);
uniform float slope = 0.0024;

void vertex() {
	vec2 p = VERTEX - center;
	float depth = 1.0 - slope * p.y;
	VERTEX = center + vec2(p.x, 0.78 * p.y) / max(depth, 0.5);
}
