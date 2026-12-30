#include "godot/projectile/missile_simulation.h"
#include "godot/shared/combat_support.h"
#include <algorithm>
#include <cmath>
#include <godot_cpp/classes/collision_object2d.hpp>
#include <godot_cpp/classes/physics_direct_space_state2d.hpp>
#include <godot_cpp/classes/world2d.hpp>
#include <limits>

using namespace godot;

void MissileSimulation::_bind_methods() {
	ClassDB::bind_method(D_METHOD("step_missiles", "delta"), &MissileSimulation::step_missiles);
	ClassDB::bind_method(D_METHOD("last_volley"), &MissileSimulation::last_volley);
	ClassDB::bind_method(D_METHOD("detonating_volley"), &MissileSimulation::detonating_volley);
	ClassDB::bind_method(D_METHOD("configure_draw", "meshes"), &MissileSimulation::configure_draw);
	ClassDB::bind_method(
		D_METHOD("launch_volley", "origin", "velocity", "source", "target", "proximity", "team", "damage", "type"),
		&MissileSimulation::launch_volley);
	ClassDB::bind_method(D_METHOD("get_live_count"), &MissileSimulation::get_live_count);
	ClassDB::bind_method(D_METHOD("get_motion_stats", "reset"), &MissileSimulation::get_motion_stats);
	ADD_SIGNAL(MethodInfo("detonated", PropertyInfo(Variant::VECTOR2, "point"), PropertyInfo(Variant::INT, "team"),
						  PropertyInfo(Variant::INT, "damage"), PropertyInfo(Variant::INT, "type")));
}

bool MissileSimulation::configure_draw(const Array &meshes) {
	if (meshes.size() != 3)
		return false;
	decltype(_meshes) checked{};
	for (int i = 0; i < 3; ++i) {
		checked[i] = Ref<MultiMesh>(Object::cast_to<MultiMesh>(npc::validated_object(meshes[i])));
		if (checked[i].is_null() || checked[i]->get_transform_format() != MultiMesh::TRANSFORM_2D)
			return false;
	}
	_meshes = checked;
	return true;
}

bool MissileSimulation::launch_volley(Vector2 origin, Vector2 velocity, Object *source, Object *target,
									  double proximity, int64_t team, int64_t damage, int64_t type) {
	auto *body = Object::cast_to<CollisionObject2D>(source);
	constexpr int count = 6;
	if (!body || !is_inside_tree() || !body->is_inside_tree() || !target || !origin.is_finite() ||
		!velocity.is_finite() || !std::isfinite(velocity.length_squared()) || velocity.is_zero_approx() ||
		!std::isfinite(proximity) || proximity < 0 || damage <= 0 || type < 0 || type > 3 || _meshes[0].is_null() ||
		_live.size() > std::numeric_limits<int32_t>::max() / 2 - count)
		return false;
	// 同一轮共用一次排除列表和查询对象。主线程按发射顺序做扫线，排除发射者。
	Ref<PhysicsRayQueryParameters2D> ray;
	ray.instantiate();
	TypedArray<RID> exclude;
	exclude.push_back(body->get_rid());
	ray->set_exclude(exclude);
	ray->set_collision_mask(6);
	++_last_volley;
	for (int i = 0; i < count; ++i) {
		const double angle = (i - 2.5) * Math::PI / 6.0;
		_live.push_back({origin, velocity.rotated(npc::to_real(angle)), npc::id(target), _last_volley, 0, proximity,
						 team, damage, type, ray});
	}
	_launched += count;
	_peak = std::max(_peak, get_live_count());
	set_physics_process(true);
	return true;
}

void MissileSimulation::_physics_process(double delta) {
	if (_live.empty() || !std::isfinite(delta) || delta <= 0 || delta > 10)
		return;
	Ref<World2D> world = get_world_2d();
	auto *space = world->get_direct_space_state();
	const auto self = get_instance_id();
	const size_t count = _live.size();
	size_t kept = 0;
	uint64_t cached = 0;
	Vector2 aim;
	bool tracking = false;
	for (size_t i = 0; i < count; ++i) {
		// 爆炸回调可追加齐射，禁止跨回调持有 vector 引用。
		Missile m = _live[i];
		if (cached != m.target) {
			cached = m.target;
			auto *target = Object::cast_to<Node2D>(npc::live(npc::resolve(cached)));
			tracking = target && target->is_inside_tree();
			if (tracking)
				aim = target->get_global_position();
		}
		if (tracking) {
			const Vector2 to = aim - m.position;
			const double limit = 5.5 * delta;
			if (!to.is_zero_approx())
				m.velocity =
					m.velocity.rotated(npc::to_real(std::clamp(double(m.velocity.angle_to(to)), -limit, limit)));
		}
		m.age += delta;
		m.ray->set_from(m.position);
		m.position += m.velocity * npc::to_real(delta);
		m.ray->set_to(m.position);
		const Dictionary hit = space->intersect_ray(m.ray);
		bool explode = m.age >= 3.5 || (tracking && m.position.distance_squared_to(aim) <= m.proximity * m.proximity);
		if (!hit.is_empty()) {
			Object *other = npc::validated_object(hit["collider"]);
			if (!npc::kind(other, "Combatant") || npc::integer(other, "team_id") != m.team) {
				m.position = hit["position"];
				explode = true;
			}
		}
		if (!explode) {
			_live[kept++] = m;
			continue;
		}
		++_detonated;
		_detonating_volley = m.volley;
		emit_signal("detonated", m.position, m.team, m.damage, m.type);
		if (npc::resolve(self) != this || !is_inside_tree() || is_queued_for_deletion() || _live.size() < count)
			return;
		cached = 0;
	}
	for (size_t i = count; i < _live.size(); ++i)
		_live[kept++] = _live[i];
	_live.resize(kept);
	draw_batch();
	if (!kept)
		set_physics_process(false);
}

void MissileSimulation::draw_batch() {
	// 三帧图集各一个实例缓冲。只在峰值增加时扩容。
	int32_t counts[3] = {};
	for (const auto &m : _live)
		++counts[static_cast<int>(m.age * 12) % 3];
	for (int i = 0; i < 3; ++i) {
		// launch_volley 将总量限制在 INT32_MAX/2 以内，翻倍不会溢出。
		if (counts[i] > _meshes[i]->get_instance_count())
			_meshes[i]->set_instance_count(std::max(16, counts[i] * 2));
		_meshes[i]->set_visible_instance_count(counts[i]);
	}
	int32_t written[3] = {};
	const Transform2D inverse = get_global_transform().affine_inverse();
	for (const auto &m : _live) {
		const int frame = static_cast<int>(m.age * 12) % 3;
		auto &mesh = _meshes[frame];
		const int32_t index = written[frame]++;
		mesh->set_instance_transform_2d(
			index, inverse * Transform2D(m.velocity.angle() + npc::to_real(Math::PI / 2), m.position));
	}
}

int64_t MissileSimulation::get_live_count() const {
	return static_cast<int64_t>(_live.size());
}
Dictionary MissileSimulation::get_motion_stats(bool reset) {
	Dictionary stats;
	stats["launched"] = _launched;
	stats["detonated"] = _detonated;
	stats["peak"] = _peak;
	stats["capacity"] = static_cast<int64_t>(_live.capacity());
	if (reset) {
		_launched = _detonated = 0;
		_peak = get_live_count();
	}
	return stats;
}
void MissileSimulation::_exit_tree() {
	_live.clear();
	for (auto &mesh : _meshes)
		if (mesh.is_valid())
			mesh->set_visible_instance_count(0);
}
