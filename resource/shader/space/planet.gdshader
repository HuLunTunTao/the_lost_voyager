// 修改自 https://godotshaders.com/shader/animated-pixel-art-planet/
// 原作者：HyperlinkYourHeart  原名称：Animated Pixel Art Planet（CC0）
// 本文件适配 GLES Compatibility：不用 isnan、循环有上限、fragment 不提前 return。

shader_type canvas_item;
render_mode unshaded;

const int SHADING_MODE_NONE = 0;
const int SHADING_MODE_SMOOTH = 1;
const int SHADING_MODE_QUANT = 2;
const int SHADING_MODE_DITHER = 3;
const int SHADING_MODE_MAX = 4;

const int MAX_PALETTE = 16;
const int MAX_DITHER_LEVELS = 8;
const float COLOUR_ESTIMATION_CUTOFF = 0.001;

uniform int surface_style = 0;
uniform bool ring_enabled = false;
uniform float ring_angle = 0.0;
uniform vec4 ring_color : source_color = vec4(1.0, 0.85, 0.63, 0.84);
uniform float pixel_scale = 96.0;

//// Surface
uniform float surface_radius : hint_range(0.01, 0.5, 0.001) = 0.42;
uniform sampler2D surface_palette : filter_nearest, hint_default_white;
uniform vec4 background_colour : source_color = vec4(0.0, 0.0, 0.0, 1.0);
uniform float surface_base_rotation : hint_range(0.0, 6.28, 0.1) = 0.0;
uniform float bake_phase = 0.0;
uniform float fixed_clock = -1.0;
uniform float surface_rotation_speed : hint_range(-1.0, 1.0, 0.001) = 0.04;

uniform int surface_primary_cell_amount = 10;
uniform float surface_primary_strength : hint_range(-5.0, 5.0, 0.01) = 1.0;
uniform vec3 surface_primary_period = vec3(9.5, 9.5, 9.5);

uniform bool surface_secondary_enabled = true;
uniform int surface_secondary_cell_amount = 20;
uniform float surface_secondary_strength : hint_range(-5.0, 5.0, 0.01) = 0.3;
uniform vec3 surface_secondary_period = vec3(9.5, 9.5, 9.5);
uniform float surface_secondary_rotation : hint_range(0.0, 6.28, 0.1) = 0.0;
uniform float surface_secondary_rotation_speed : hint_range(-1.0, 1.0, 0.001) = 0.0;

uniform bool surface_tertiary_enabled = false;
uniform int surface_tertiary_cell_amount = 30;
uniform float surface_tertiary_strength : hint_range(-5.0, 5.0, 0.01) = 0.3;
uniform vec3 surface_tertiary_period = vec3(9.5, 9.5, 9.5);
uniform float surface_tertiary_rotation : hint_range(0.0, 6.28, 0.1) = 0.0;
uniform float surface_tertiary_rotation_speed : hint_range(-1.0, 1.0, 0.001) = 0.0;

uniform sampler2D surface_bump_map : hint_default_transparent, repeat_enable;
uniform float surface_bump_strength : hint_range(-1.0, 1.0, 0.01) = 0.3;

//// Clouds
uniform bool display_cloud_shadows = true;
uniform float cloud_shadow_darkness : hint_range(0.0, 1.0, 0.05) = 0.25;

uniform float cloud_1_cover : hint_range(0.0, 1.0, 0.01) = 0.3;
uniform float cloud_1_radius : hint_range(0.01, 0.5, 0.001) = 0.445;
uniform sampler2D cloud_1_palette : filter_nearest, hint_default_transparent;
uniform int cloud_1_cell_amount = 10;
uniform float cloud_1_rotation_speed : hint_range(-1.0, 1.0, 0.001) = 0.03;
uniform float cloud_1_fluctuation_speed : hint_range(-1.0, 1.0, 0.001) = 0.03;
uniform vec3 cloud_1_period = vec3(9.5, 9.5, 9.5);
uniform vec3 cloud_1_secondary_period = vec3(9.5, 9.5, 9.5);
uniform int cloud_1_secondary_cell_amount = 10;
uniform float cloud_1_secondary_strength : hint_range(-1.0, 1.0, 0.01) = 0.3;

uniform float cloud_2_cover : hint_range(0.0, 1.0, 0.01) = 0.0;
uniform float cloud_2_radius : hint_range(0.01, 0.5, 0.001) = 0.45;
uniform sampler2D cloud_2_palette : filter_nearest, hint_default_transparent;
uniform int cloud_2_cell_amount = 10;
uniform float cloud_2_rotation_speed : hint_range(-1.0, 1.0, 0.001) = 0.03;
uniform float cloud_2_fluctuation_speed : hint_range(-1.0, 1.0, 0.001) = 0.03;
uniform vec3 cloud_2_period = vec3(9.5, 9.5, 9.5);
uniform vec3 cloud_2_secondary_period = vec3(9.5, 9.5, 9.5);
uniform int cloud_2_secondary_cell_amount = 10;
uniform float cloud_2_secondary_strength : hint_range(-1.0, 1.0, 0.01) = 0.3;

//// Atmosphere
uniform float atmosphere_radius : hint_range(0.01, 0.5, 0.001) = 0.48;
uniform sampler2D atmosphere_palette : filter_nearest, hint_default_transparent;

//// Posterisation
uniform bool posterise = false;
uniform sampler2D posterisation_palette : filter_nearest, hint_default_black;

//// Light/shading
uniform int shading_mode : hint_enum(
	"None",
	"Smooth",
	"Quantised",
	"Dithered",
	"Max Brightness"
) = 2;
uniform float maximum_brightness : hint_range(0.0, 10.0, 0.1) = 1.0;
uniform float sun_strength = 2.0;
uniform float shade_transition = 10.0;
uniform float shade_step = 8.0;
uniform vec3 sun_direction = vec3(1.0, 0.2, -0.3);
uniform sampler2D dither_texture : filter_nearest;
uniform int dither_levels = 0;

uniform int shading_noise_cell_amount = 40;
uniform float shading_noise_strength : hint_range(-1.0, 1.0, 0.01) = 0.3;
uniform vec3 shading_noise_period = vec3(9.5, 9.5, 9.5);

mat3 identity_mat() {
	return mat3(
		vec3(1.0, 0.0, 0.0),
		vec3(0.0, 1.0, 0.0),
		vec3(0.0, 0.0, 1.0)
	);
}

bool inside_disk(vec2 uv, float radius) {
	vec2 d = uv - vec2(0.5);
	return dot(d, d) <= radius * radius;
}

// 表体/云层：在整数像素格上判圆，放大后才是正圆的像素轮廓。
bool inside_pixel_disk(vec2 uv, float radius) {
	vec2 cell = floor(uv * pixel_scale);
	vec2 origin = (vec2(pixel_scale) - vec2(1.0)) * 0.5;
	vec2 d = cell - origin;
	float r = radius * pixel_scale;
	return dot(d, d) <= r * r;
}

vec3 modulo(vec3 divident, vec3 divisor) {
	vec3 positiveDivident = mod(divident, divisor) + divisor;
	return mod(positiveDivident, divisor);
}

vec3 random(vec3 value) {
	vec3 return_value = vec3(
		dot(value, vec3(127.1, 311.7, 201.9)),
		dot(value, vec3(269.5, 183.3, 367.7)),
		dot(value, vec3(245.1, 367.7, 105.6))
	);
	return -1.0 + 2.0 * fract(sin(return_value) * 43758.5453123);
}

float calculate_z(vec2 uv, float radius) {
	float inside = radius * radius - pow(uv.x - 0.5, 2.0) - pow(uv.y - 0.5, 2.0);
	return sqrt(max(inside, 0.0));
}

mat3 generate_rotation_matrix(float theta) {
	vec3 rot_1 = vec3(
		0.5 * (1.0 - cos(theta)) + cos(theta),
		0.5 * (1.0 - cos(theta)),
		-(1.0 / sqrt(2.0)) * sin(theta)
	);
	vec3 rot_2 = vec3(
		0.5 * (1.0 - cos(theta)),
		0.5 * (1.0 - cos(theta)) + cos(theta),
		(1.0 / sqrt(2.0)) * sin(theta)
	);
	vec3 rot_3 = vec3(
		(1.0 / sqrt(2.0)) * sin(theta),
		-(1.0 / sqrt(2.0)) * sin(theta),
		cos(theta)
	);
	return mat3(rot_1, rot_2, rot_3);
}

vec2 calculate_grid_uv(vec2 uv) {
	return (floor(uv * pixel_scale) + vec2(0.5)) / pixel_scale;
}

vec3 get_nearest_colour(in sampler2D palette, in vec3 target) {
	ivec2 palette_size = textureSize(palette, 0);
	vec3 closest_color = background_colour.rgb;
	float min_dist = 2.0;
	int rows = min(palette_size.y, MAX_PALETTE);
	int columns = min(palette_size.x, MAX_PALETTE);
	float n = float(max(columns, 1));

	for (int row = 0; row < MAX_PALETTE; row++) {
		if (row >= rows) {
			break;
		}
		float yuv = 1.0 / (2.0 * float(rows)) + float(row) / float(rows);
		for (int column = 0; column < MAX_PALETTE; column++) {
			if (column >= columns) {
				break;
			}
			float xuv = 1.0 / (2.0 * n) + float(column) / n;
			vec3 index_color = texture(palette, vec2(xuv, yuv)).rgb;
			float dist = length(index_color - target);
			if (dist < min_dist) {
				min_dist = dist;
				closest_color = index_color;
			}
		}
	}
	return closest_color;
}

float get_leveled_dither(int level, vec2 uv) {
	ivec2 texture_size = textureSize(dither_texture, 0);
	int levels = max(dither_levels, 1);
	int level_width = texture_size.x / levels;

	float pattern_x = mod(uv.x * pixel_scale, float(level_width));
	pattern_x = pattern_x + float(level_width * level);
	float duvx = pattern_x / float(texture_size.x);
	float duvy = round(
		mod(uv.y * pixel_scale, float(texture_size.y))
	) / float(texture_size.y);
	return 1.0 - texture(dither_texture, vec2(duvx, duvy)).a;
}

vec4 get_colour(sampler2D palette, ivec2 palette_size, int column, int row) {
	float uvx = (1.0 / float(palette_size.x + 1)) * (float(column + 1));
	float uvy = (1.0 / float(palette_size.y + 1)) * (float(row + 1));
	return texture(palette, vec2(uvx, uvy));
}

float seamless_noise(vec2 uv, float w, vec3 _period, mat3 rot_p, int cell_amount) {
	vec3 uvw = rot_p * vec3(uv, w);
	uvw = vec3(uvw * float(cell_amount));
	vec3 cells_minimum = floor(uvw);
	vec3 cells_maximum = ceil(uvw);
	vec3 uvw_fract = fract(uvw);

	cells_minimum = modulo(cells_minimum, _period);
	cells_maximum = modulo(cells_maximum, _period);

	vec3 blur = smoothstep(0.3, 1.0, uvw_fract);

	vec3 p_000 = random(vec3(cells_minimum.x, cells_minimum.y, cells_minimum.z));
	vec3 p_100 = random(vec3(cells_maximum.x, cells_minimum.y, cells_minimum.z));
	vec3 p_010 = random(vec3(cells_minimum.x, cells_maximum.y, cells_minimum.z));
	vec3 p_110 = random(vec3(cells_maximum.x, cells_maximum.y, cells_minimum.z));
	vec3 p_001 = random(vec3(cells_minimum.x, cells_minimum.y, cells_maximum.z));
	vec3 p_101 = random(vec3(cells_maximum.x, cells_minimum.y, cells_maximum.z));
	vec3 p_011 = random(vec3(cells_minimum.x, cells_maximum.y, cells_maximum.z));
	vec3 p_111 = random(vec3(cells_maximum.x, cells_maximum.y, cells_maximum.z));

	return mix(
		mix(
			mix(dot(p_000, uvw_fract - vec3(0, 0, 0)), dot(p_100, uvw_fract - vec3(1, 0, 0)), blur.x),
			mix(dot(p_010, uvw_fract - vec3(0, 1, 0)), dot(p_110, uvw_fract - vec3(1, 1, 0)), blur.x),
			blur.y
		),
		mix(
			mix(dot(p_001, uvw_fract - vec3(0, 0, 1)), dot(p_101, uvw_fract - vec3(1, 0, 1)), blur.x),
			mix(dot(p_011, uvw_fract - vec3(0, 1, 1)), dot(p_111, uvw_fract - vec3(1, 1, 1)), blur.x),
			blur.y
		),
		blur.z
	) * 0.8 + 0.5;
}

float calculate_light(vec2 grid_uv, float radius) {
	if (shading_mode == SHADING_MODE_NONE) {
		return 1.0;
	}
	if (shading_mode == SHADING_MODE_MAX) {
		return maximum_brightness;
	}

	vec2 normalized_uv = (grid_uv - vec2(0.5)) / radius;
	vec3 sphere_point = vec3(
		normalized_uv.x,
		sqrt(max(0.0, 1.0 - dot(normalized_uv, normalized_uv))),
		normalized_uv.y
	);

	float light = dot(normalize(sphere_point), normalize(sun_direction));
	float brightness_cap = maximum_brightness / sun_strength;

	if (shading_noise_strength != 0.0 && inside_disk(grid_uv, radius)) {
		float w = calculate_z(grid_uv, radius);
		float noise = seamless_noise(
			grid_uv,
			w,
			shading_noise_period,
			identity_mat(),
			shading_noise_cell_amount
		);
		light = clamp(light + ((noise - 0.5) * shading_noise_strength), 0.0, 1.0);
	}

	if (shading_mode == SHADING_MODE_SMOOTH) {
		light = sun_strength * min(brightness_cap, (light * shade_transition) / shade_step);
	} else if (shading_mode == SHADING_MODE_QUANT) {
		light = sun_strength * min(brightness_cap, floor(light * shade_transition) / shade_step);
	} else if (shading_mode == SHADING_MODE_DITHER) {
		light = sun_strength * min(brightness_cap, (light * shade_transition) / shade_step);
		int levels = clamp(dither_levels, 0, MAX_DITHER_LEVELS);
		for (int level = 0; level < MAX_DITHER_LEVELS; level++) {
			if (level >= levels) {
				break;
			}
			float cutoff = float(level + 1) * (1.0 / float(levels));
			if (light <= cutoff) {
				light = maximum_brightness * get_leveled_dither(level, grid_uv);
				break;
			}
		}
	}

	return light;
}

float apply_surface_noise(
	float perlin,
	vec3 period,
	vec2 uv,
	float w,
	mat3 rot_p,
	int cell_amount,
	float strength
) {
	float noise = seamless_noise(uv, w, period, rot_p, cell_amount);
	return clamp(perlin + ((noise - 0.5) * strength), 0.0, 1.0);
}

// 最近和次近的种子距离分别用于陨石坑半径和冰层、熔岩板块的交界线。
vec2 plate_distances(vec2 p) {
	vec2 cell = floor(p);
	vec2 nearest = vec2(8.0);
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			vec2 tile = cell + vec2(float(x), float(y));
			vec2 delta = tile + 0.5 + 0.39 * random(vec3(tile, 1.0)).xy - p;
			float d = dot(delta, delta);
			nearest.y = min(nearest.y, max(nearest.x, d));
			nearest.x = min(nearest.x, d);
		}
	}
	return sqrt(nearest);
}

vec2 equatorial(vec2 p) {
	float angle = radians(ring_angle);
	return vec2(dot(p, vec2(cos(angle), sin(angle))), dot(p, vec2(-sin(angle), cos(angle))));
}

vec4 surface(vec2 disk_uv, vec2 sample_uv, mat3 rot_p, mat3 rot_p2, mat3 rot_p3) {
	if (!inside_pixel_disk(disk_uv, surface_radius)) {
		return vec4(0.0);
	}

	float w = calculate_z(sample_uv, surface_radius);
	float perlin = seamless_noise(
		sample_uv,
		w,
		surface_primary_period,
		rot_p,
		surface_primary_cell_amount
	);
	perlin = clamp(((perlin - 0.5) * surface_primary_strength) + 0.5, 0.0, 1.0);

	vec3 uvw = rot_p * vec3(sample_uv, w);
	vec4 bump = texture(surface_bump_map, uvw.xy);
	if (bump.a > 0.0) {
		perlin = clamp(perlin + ((bump.r - 0.5) * surface_bump_strength), 0.0, 1.0);
	}

	if (surface_secondary_enabled) {
		perlin = apply_surface_noise(
			perlin,
			surface_secondary_period,
			sample_uv,
			w,
			rot_p * rot_p2,
			surface_secondary_cell_amount,
			surface_secondary_strength
		);
	}
	if (surface_tertiary_enabled) {
		perlin = apply_surface_noise(
			perlin,
			surface_tertiary_period,
			sample_uv,
			w,
			rot_p * rot_p3,
			surface_tertiary_cell_amount,
			surface_tertiary_strength
		);
	}

	float heat = 0.0;
	if (surface_style == 1) {
		perlin = clamp(perlin * 0.82 - 0.1, 0.0, 1.0);
	} else if (surface_style == 3) {
		vec2 local = equatorial(sample_uv - 0.5) / surface_radius;
		vec2 vortex = (local - vec2(0.32, 0.26)) * vec2(4.5, 10.0);
		float radius = length(vortex);
		float latitude = local.y + 0.09 * w + 0.065 * (perlin - 0.5);
		latitude += 0.13 * vortex.y * exp(-radius * radius);
		float bands = 0.21 * sin(latitude * 18.0) + 0.12 * sin(latitude * 51.0);
		perlin = clamp(0.56 + bands + 0.26 * (perlin - 0.5), 0.0, 1.0);
		perlin = mix(0.3 + 0.14 * cos(radius * 10.0), perlin, smoothstep(0.73, 1.2, radius));
	} else if (surface_style == 2 || surface_style == 4 || surface_style == 5) {
		vec3 point = rot_p * vec3(sample_uv - 0.5, w);
		vec2 plate = plate_distances(point.xy * float(surface_primary_cell_amount) + 0.16 * perlin);
		float edge = plate.y - plate.x;
		if (surface_style == 2) {
			perlin = clamp(0.42 + 0.55 * perlin - 0.38 * (1.0 - smoothstep(0.01, 0.07, edge)), 0.0, 1.0);
		} else if (surface_style == 4) {
			heat = (1.0 - smoothstep(0.012, 0.09, edge)) * smoothstep(0.15, 0.63, perlin);
			perlin *= 0.7;
		} else {
			float rim = smoothstep(0.18, 0.24, plate.x) - smoothstep(0.24, 0.3, plate.x);
			perlin = clamp(perlin + 0.19 * rim - 0.25 * (1.0 - step(0.19, plate.x)), 0.0, 1.0);
		}
	}

	vec4 color = background_colour;
	ivec2 palette_size = textureSize(surface_palette, 0);
	int columns = min(palette_size.x, MAX_PALETTE);
	float last_cutoff = -0.1;
	for (int column = 0; column < MAX_PALETTE + 1; column++) {
		if (column > columns) {
			break;
		}
		float cutoff;
		if (palette_size.y > 1) {
			vec4 spec = get_colour(surface_palette, palette_size, column, 1);
			cutoff = spec.r;
			if (column == columns) {
				cutoff = 1.0;
			}
			float animation_factor = spec.g;
			if (animation_factor > 0.0) {
				cutoff = cutoff + sin((fixed_clock < 0.0 ? TIME : fixed_clock)) / (512.0 * (1.0 - animation_factor));
			}
		} else {
			cutoff = (1.0 / float(max(columns, 1))) * float(column + 1);
		}
		if (perlin > last_cutoff && perlin <= cutoff) {
			color = get_colour(surface_palette, palette_size, column, 0);
		}
		last_cutoff = cutoff;
	}

	float light = calculate_light(sample_uv, surface_radius);
	color.rgb = color.rgb * light;
	// 岩浆自发光在日照之后叠加，夜半球仍保留裂隙。
	color.rgb += heat * vec3(1.0, 0.15 + 0.48 * heat, 0.055);
	return color;
}

vec4 clouds(
	float cover,
	vec2 disk_uv,
	vec2 sample_uv,
	vec3 period,
	int cell_amount,
	vec3 noise_period,
	int noise_cell_amount,
	float noise_strength,
	mat3 rot_p,
	float radius,
	sampler2D palette,
	float fluctuation_speed,
	bool shadow
) {
	if (cover == 0.0 || !inside_pixel_disk(disk_uv, radius)) {
		return vec4(0.0);
	}

	float w = calculate_z(sample_uv, radius);
	float theta = (fixed_clock < 0.0 ? TIME : fixed_clock) * fluctuation_speed;
	mat3 rot_0 = mat3(
		vec3(1.0, 0.0, 0.0),
		vec3(0.0, cos(theta), -sin(theta)),
		vec3(0.0, sin(theta), cos(theta))
	);

	float perlin = seamless_noise(sample_uv, w, period, rot_0 * rot_p, cell_amount);
	float noise = seamless_noise(sample_uv, w, noise_period, rot_0 * rot_p, noise_cell_amount);
	perlin = clamp(perlin + ((noise - 0.5) * noise_strength), 0.0, 1.0);

	float base_cutoff = 1.0 - cover;
	vec4 color = vec4(0.0);

	if (shadow) {
		if (perlin >= base_cutoff && perlin <= 1.0) {
			color = vec4(0.0, 0.0, 0.0, cloud_shadow_darkness);
		}
	} else {
		ivec2 palette_size = textureSize(palette, 0);
		int columns = min(palette_size.x, MAX_PALETTE);
		float last_cutoff = base_cutoff;
		for (int column = 0; column < MAX_PALETTE; column++) {
			if (column >= columns) {
				break;
			}
			float cutoff;
			if (palette_size.y > 1) {
				vec4 spec = get_colour(palette, palette_size, column, 1);
				cutoff = base_cutoff + ((1.0 - base_cutoff) * spec.r);
				if (column == columns - 1) {
					cutoff = 1.0;
				}
				float animation_factor = spec.g;
				if (animation_factor > 0.0) {
					cutoff = cutoff + sin((fixed_clock < 0.0 ? TIME : fixed_clock)) / (512.0 * (1.0 - animation_factor));
				}
			} else {
				cutoff = base_cutoff + ((1.0 - base_cutoff) / float(max(columns, 1))) * float(column + 1);
			}

			if (perlin < base_cutoff) {
				color = vec4(0.0);
			} else if (perlin > last_cutoff && perlin <= cutoff) {
				color = get_colour(palette, palette_size, column, 0);
			}
			last_cutoff = cutoff;
		}
	}

	float light = calculate_light(sample_uv, radius);
	color.rgb = color.rgb * light;
	return color;
}

vec4 atmosphere(vec2 uv) {
	vec4 result = vec4(0.0);
	if (atmosphere_radius <= surface_radius) {
		return result;
	}
	if (!inside_disk(uv, atmosphere_radius)) {
		return result;
	}

	ivec2 palette_size = textureSize(atmosphere_palette, 0);
	int columns = min(max(palette_size.x, 1), MAX_PALETTE);
	float atmosphere_thickness = atmosphere_radius - surface_radius;
	float atmos_layer_thickness = atmosphere_thickness / float(columns);

	for (int i = 0; i < MAX_PALETTE; i++) {
		if (i >= columns) {
			break;
		}
		int column = columns - 1 - i;
		float radius = surface_radius + (atmos_layer_thickness * float(column + 1));
		if (inside_disk(uv, radius)) {
			float light = calculate_light(uv, radius);
			result = get_colour(atmosphere_palette, palette_size, column, 0);
			result.rgb = result.rgb * light;
		}
	}
	return result;
}

void fragment() {
	vec2 disk_uv = ring_enabled ? (UV - 0.5) * 1.55 + 0.5 : UV;
	vec2 grid_uv = calculate_grid_uv(disk_uv);

	mat3 srot = generate_rotation_matrix(
		surface_base_rotation + bake_phase * 6.2831853 + ((fixed_clock < 0.0 ? TIME : fixed_clock) * surface_rotation_speed)
	);
	mat3 srot2 = generate_rotation_matrix(
		surface_secondary_rotation + ((fixed_clock < 0.0 ? TIME : fixed_clock) * surface_secondary_rotation_speed)
	);
	mat3 srot3 = generate_rotation_matrix(
		surface_tertiary_rotation + ((fixed_clock < 0.0 ? TIME : fixed_clock) * surface_tertiary_rotation_speed)
	);

	vec4 color = surface(disk_uv, grid_uv, srot, srot2, srot3);
	vec4 clouds_1_shadows = vec4(0.0);
	vec4 clouds_1 = vec4(0.0);
	if (cloud_1_cover > 0.0) {
		mat3 crot = generate_rotation_matrix((fixed_clock < 0.0 ? TIME : fixed_clock) * cloud_1_rotation_speed);
		if (display_cloud_shadows) {
			clouds_1_shadows = clouds(
				cloud_1_cover,
				disk_uv,
				grid_uv,
				cloud_1_period,
				cloud_1_cell_amount,
				cloud_1_secondary_period,
				cloud_1_secondary_cell_amount,
				cloud_1_secondary_strength,
				crot,
				surface_radius,
				cloud_1_palette,
				cloud_1_fluctuation_speed,
				true
			);
		}
		clouds_1 = clouds(
			cloud_1_cover,
			disk_uv,
			grid_uv,
			cloud_1_period,
			cloud_1_cell_amount,
			cloud_1_secondary_period,
			cloud_1_secondary_cell_amount,
			cloud_1_secondary_strength,
			crot,
			cloud_1_radius,
			cloud_1_palette,
			cloud_1_fluctuation_speed,
			false
		);
	}

	vec4 clouds_2_shadows = vec4(0.0);
	vec4 clouds_2 = vec4(0.0);
	if (cloud_2_cover > 0.0) {
		mat3 crot = generate_rotation_matrix((fixed_clock < 0.0 ? TIME : fixed_clock) * cloud_2_rotation_speed);
		if (display_cloud_shadows) {
			clouds_2_shadows = clouds(
				cloud_2_cover,
				disk_uv,
				grid_uv,
				cloud_2_period,
				cloud_2_cell_amount,
				cloud_2_secondary_period,
				cloud_2_secondary_cell_amount,
				cloud_2_secondary_strength,
				crot,
				surface_radius,
				cloud_2_palette,
				cloud_2_fluctuation_speed,
				true
			);
		}
		clouds_2 = clouds(
			cloud_2_cover,
			disk_uv,
			grid_uv,
			cloud_2_period,
			cloud_2_cell_amount,
			cloud_2_secondary_period,
			cloud_2_secondary_cell_amount,
			cloud_2_secondary_strength,
			crot,
			cloud_2_radius,
			cloud_2_palette,
			cloud_2_fluctuation_speed,
			false
		);
	}

	COLOR = atmosphere(grid_uv);
	if (color.a > 0.0) {
		COLOR = color;
		COLOR.rgb = COLOR.rgb * (1.0 - clouds_1_shadows.a);
		COLOR.rgb = COLOR.rgb * (1.0 - clouds_2_shadows.a);
	}
	if (clouds_1.a >= 1.0) {
		COLOR = clouds_1;
	}
	if (clouds_2.a >= 1.0) {
		COLOR = clouds_2;
	}
	// 环的背面受行星遮挡，近侧跨过球面。沿半径留出一道缝隙。
	if (ring_enabled) {
		vec2 local = equatorial(grid_uv - 0.5);
		float radius = length(local * vec2(1.0, 4.3));
		if ((local.y >= 0.0 || color.a == 0.0) && radius > 0.51 && radius < 0.745
				&& abs(radius - 0.66) > 0.014) {
			float alpha = ring_color.a * (0.68 + 0.22 * sin(radius * 154.0));
			float combined = alpha + COLOR.a * (1.0 - alpha);
			COLOR.rgb = mix(COLOR.rgb, ring_color.rgb, alpha / max(combined, 0.0001));
			COLOR.a = combined;
		}
	}
	if (posterise) {
		COLOR.rgb = get_nearest_colour(posterisation_palette, COLOR.rgb);
	}
}
