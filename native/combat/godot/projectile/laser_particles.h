#pragma once
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/transform2d.hpp>
#include <vector>

// 仅维护激光表现。射线、命中、随机发射方向和粒子上限仍由原场景控制。
class LaserParticles : public godot::RefCounted {
	GDCLASS(LaserParticles, godot::RefCounted)
	struct Particle {
		godot::Vector2 position;
		godot::Vector2 velocity;
		godot::Color color;
		float life;
		float scale;
		float age;
	};
	std::vector<Particle> _particles;
	godot::PackedFloat32Array _buffer;

protected:
	static void _bind_methods();

public:
	bool configure(int64_t capacity);
	bool emit_particle(godot::Vector2 position, godot::Vector2 velocity, double life, double scale, godot::Color color);
	int64_t count() const;
	godot::Dictionary advance(double delta, const godot::Transform2D &world_to_local);
};
