#include "laser_particles.h"
#include "godot/shared/combat_support.h"
#include <cmath>
#include <godot_cpp/core/class_db.hpp>
#include <limits>

using namespace godot;
namespace {
constexpr int64_t STRIDE = 12; // MultiMesh 2D 两行变换及 RGBA。
}

void LaserParticles::_bind_methods() {
	ClassDB::bind_method(D_METHOD("configure", "capacity"), &LaserParticles::configure);
	ClassDB::bind_method(D_METHOD("count"), &LaserParticles::count);
	ClassDB::bind_method(D_METHOD("emit_particle", "position", "velocity", "life", "scale", "color"),
						 &LaserParticles::emit_particle);
	ClassDB::bind_method(D_METHOD("advance", "delta", "world_to_local"), &LaserParticles::advance);
}

bool LaserParticles::configure(int64_t capacity) {
	if (capacity < 1 || capacity > 1048576 || _buffer.resize(capacity * STRIDE) != OK)
		return false;
	_particles.clear();
	_particles.reserve(static_cast<size_t>(capacity));
	return true;
}

int64_t LaserParticles::count() const {
	return static_cast<int64_t>(_particles.size());
}

bool LaserParticles::emit_particle(Vector2 position, Vector2 velocity, double life, double scale, Color color) {
	if (count() >= _buffer.size() / STRIDE || !position.is_finite() || !velocity.is_finite() ||
		!(life >= std::numeric_limits<float>::min() && life <= std::numeric_limits<float>::max()) ||
		!(scale >= 0 && scale <= std::numeric_limits<float>::max()) || !std::isfinite(color.r) ||
		!std::isfinite(color.g) || !std::isfinite(color.b) || !std::isfinite(color.a))
		return false;
	_particles.push_back({position, velocity, color, npc::to_real(life), npc::to_real(scale), 0});
	return true;
}

Dictionary LaserParticles::advance(double delta, const Transform2D &world_to_local) {
	Dictionary result;
	if (_buffer.is_empty() || !std::isfinite(delta) || delta < 0 || !world_to_local.is_finite())
		return result;
	Vector2 low, high;
	size_t write = 0;
	float *out = _buffer.ptrw();
	// 保持原 PackedFloat32Array 写回精度、存活粒子顺序以及未舍入年龄算出的透明度。
	for (auto particle : _particles) {
		const double age = particle.age + delta;
		if (age >= particle.life)
			continue;
		particle.age = npc::to_real(age);
		particle.position += particle.velocity * npc::to_real(delta);
		particle.color.a = npc::to_real(1.0 - age / particle.life);
		const auto p = world_to_local.xform(particle.position);
		low = write ? low.min(p) : p;
		high = write ? high.max(p) : p;
		_particles[write++] = particle;
		out[0] = out[5] = particle.scale;
		out[1] = out[2] = out[4] = out[6] = 0;
		out[3] = p.x;
		out[7] = p.y;
		out[8] = particle.color.r;
		out[9] = particle.color.g;
		out[10] = particle.color.b;
		out[11] = particle.color.a;
		out += STRIDE;
	}
	_particles.resize(write);
	result["count"] = count();
	result["min"] = low;
	result["max"] = high;
	if (write)
		result["buffer"] = _buffer;
	return result;
}
