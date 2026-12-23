#include "godot/projectile/projectile_simulation.h"
#include "core/projectile_draw.h"
#include "core/projectile_travel.h"
#include "godot/candidate/combat_candidate_query.h"
#include "godot/shared/combat_support.h"
#include "godot/shared/interface_names.h"
#include <algorithm>
#include <cmath>
#include <godot_cpp/classes/capsule_shape2d.hpp>
#include <godot_cpp/classes/circle_shape2d.hpp>
#include <godot_cpp/classes/physics_direct_space_state2d.hpp>
#include <godot_cpp/classes/physics_ray_query_parameters2d.hpp>
#include <godot_cpp/classes/rectangle_shape2d.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <limits>
#include <optional>
#include <unordered_map>

namespace {
using namespace godot;
using combat::ProjectileState;
Vector2 vec(combat::Vec2 p) {
	return {p.x, p.y};
}
combat::Vec2 value(Vector2 p) {
	return {p.x, p.y};
}
double segment_distance(Vector2 p, Vector2 a, Vector2 b) {
	const Vector2 ab = b - a;
	const double length = ab.length_squared();
	const double t = length > 0.0001 ? std::clamp(double((p - a).dot(ab)) / length, 0.0, 1.0) : 0.0;
	return p.distance_squared_to(a + ab * npc::to_real(t));
}
double collision_radius_squared(Node2D *node, bool ship) {
	double radius;
	if (ship) {
		radius = std::max(double(node->call(npc::symbols().hull_radius)), 16.0);
	} else {
		const auto scale = node->get_global_scale();
		radius = 30.0 * std::max(std::abs(double(scale.x)), std::abs(double(scale.y)));
	}
	radius += 7.0;
	return radius * radius;
}

// 仅在本 tick 两次伤害回调之间借用数值。自定义脚本仍逐次执行原来的存活、几何查询。
struct CircleTarget {
	Vector2 origin;
	double radius_squared;
	int64_t team;
	uint64_t parent;
};
struct HullGeometry {
	std::optional<std::vector<npc::Shape>> shapes;
};
class CollisionBatch {
	std::unordered_map<uint64_t, CircleTarget> _circles;
	struct BuildingPosition {
		uint64_t id;
		Vector2 origin;
		std::optional<int64_t> station_team;
		HullGeometry geometry;
	};
	std::vector<BuildingPosition> _buildings;
	bool _ready = false;

public:
	void invalidate() {
		_circles.clear();
		_buildings.clear();
		_ready = false;
	}
	auto &buildings(const Array &list) {
		if (!_ready) {
			for (int64_t i = 0; i < list.size(); ++i) {
				auto *node = Object::cast_to<Node2D>(npc::validated_object(list[i]));
				if (!node)
					continue;
				BuildingPosition entry{npc::id(node), node->get_global_position(), {}, {}};
				const Ref<Script> script = node->get_script();
				if (script.is_valid() && script->get_global_name() == npc::symbols().type_space_station)
					entry.station_team = npc::integer(node, npc::symbols().team_id);
				_buildings.push_back(std::move(entry));
			}
			_ready = true;
		}
		return _buildings;
	}
	const CircleTarget *find(uint64_t handle) const {
		auto it = _circles.find(handle);
		return it == _circles.end() ? nullptr : &it->second;
	}
	bool collect(uint64_t handle) {
		if (find(handle))
			return true;
		auto *node = Object::cast_to<Node2D>(npc::resolve(handle));
		if (!node)
			return false;
		const auto body = npc::standard_body(node);
		const bool ship = body == npc::StandardBody::SHIP;
		if (!ship && (body != npc::StandardBody::TURRET || !node->is_in_group("station_turret")))
			return npc::live(node) != nullptr;
		if (npc::boolean(node, ship ? npc::symbols().is_dead : npc::symbols().is_destroyed))
			return false;
		const auto origin = node->get_global_position();
		const auto team = npc::integer(node, npc::symbols().team_id);
		const auto parent = ship ? 0 : npc::id(node->get_parent());
		const double radius_squared = collision_radius_squared(node, ship);
		if (!npc::resolve(handle))
			return false;
		_circles.emplace(handle, CircleTarget{origin, radius_squared, team, parent});
		return true;
	}
};

bool body_hit(uint64_t handle, Vector2 a, Vector2 b, HullGeometry *cached) {
	Object *body = npc::resolve(handle);
	auto *node = Object::cast_to<Node2D>(body);
	if (!node) {
		return false;
	}
	const bool ship = npc::kind(body, "Ship");
	if (ship || node->is_in_group("station_turret")) {
		const Vector2 origin = node->get_global_position();
		const double radius_squared = collision_radius_squared(node, ship);
		return npc::resolve(handle) && segment_distance(origin, a, b) <= radius_squared;
	}
	HullGeometry local;
	auto &shapes = cached ? cached->shapes : local.shapes;
	if (!shapes)
		shapes = npc::shapes(body);
	for (const auto &shape : *shapes) {
		if (npc::query(shape, a, 7.0).sdf <= 0 || npc::query(shape, b, 7.0).sdf <= 0) {
			return true;
		}
		if (auto *circle = Object::cast_to<CircleShape2D>(shape.shape.ptr())) {
			// 原 _shape_hits 对此处使用有符号 max scale，保持现有边界行为。
			const auto scale = shape.xf.get_scale();
			const double radius = circle->get_radius() * std::max(double(scale.x), double(scale.y)) + 7.0;
			if (segment_distance(shape.xf.get_origin(), a, b) <= radius * radius) {
				return true;
			}
		} else if (npc::query(shape, (a + b) * npc::to_real(0.5), 7.0).sdf <= 0) {
			return true;
		}
	}
	return false;
}
// cancelled 借用模拟器成员，必须观察回调内取消；调用均传 _cancel_requested，合同验证取消后零结算。
// NOLINTNEXTLINE(bugprone-easily-swappable-parameters)
bool try_target(const ProjectileState &bullet, uint64_t handle, Vector2 a, Vector2 b, uint64_t bridge_id,
				const bool &cancelled, HullGeometry *geometry = nullptr) {
	Object *target = npc::resolve(handle);
	auto *node = Object::cast_to<Node>(target);
	if (!node || !npc::kind(target, "Combatant") || handle == bullet.owner || (bullet.host && handle == bullet.host)) {
		return false;
	}
	if (bullet.host && node->is_in_group("station_turret") && npc::id(node->get_parent()) == bullet.host) {
		return false;
	}
	const auto team = npc::integer(target, "team_id");
	if (!npc::resolve(handle) || team == bullet.team || !body_hit(handle, a, b, geometry)) {
		return false;
	}
	Object *bridge = npc::resolve(bridge_id);
	target = npc::resolve(handle);
	if (!bridge || !target || cancelled) {
		return false;
	}
	bridge->call("_native_apply_damage", target, double(bullet.damage), bullet.damage_type);
	return true;
}
} // namespace

void ProjectileSimulation::_bind_methods() {
	using godot::ClassDB;
	ClassDB::bind_method(godot::D_METHOD("spawn", "parameters"), &ProjectileSimulation::spawn);
	ClassDB::bind_method(godot::D_METHOD("tick", "delta", "roster", "buildings", "space", "bridge"),
						 &ProjectileSimulation::tick);
	ClassDB::bind_method(godot::D_METHOD("clear"), &ProjectileSimulation::clear);
	ClassDB::bind_method(godot::D_METHOD("count"), &ProjectileSimulation::count);
	ClassDB::bind_method(godot::D_METHOD("idle_count"), &ProjectileSimulation::idle_count);
	ClassDB::bind_method(godot::D_METHOD("retired_count"), &ProjectileSimulation::retired_count);
	ClassDB::bind_method(godot::D_METHOD("position", "index"), &ProjectileSimulation::position);
	ClassDB::bind_method(godot::D_METHOD("inspect", "index"), &ProjectileSimulation::inspect);
	ClassDB::bind_method(godot::D_METHOD("set_lifetime", "index", "life"), &ProjectileSimulation::set_lifetime);
	ClassDB::bind_method(godot::D_METHOD("get_last_error"), &ProjectileSimulation::get_last_error);
	ClassDB::bind_method(godot::D_METHOD("build_draw", "world_to_local", "capacity", "offset"),
						 &ProjectileSimulation::build_draw);
}
bool ProjectileSimulation::spawn(const godot::Dictionary &p) {
	using namespace godot;
	_error = "invalid spawn input";
	for (const char *key : {"origin", "direction"}) {
		if (p.get(key, Variant()).get_type() != Variant::VECTOR2) {
			return false;
		}
	}
	for (const char *key : {"team", "damage", "damage_type", "owner", "host"}) {
		if (p.get(key, Variant()).get_type() != Variant::INT) {
			return false;
		}
	}
	const Vector2 origin = p["origin"];
	Vector2 direction = p["direction"];
	if (p.get("color", Variant()).get_type() != Variant::COLOR ||
		(p.get("speed", Variant()).get_type() != Variant::INT &&
		 p.get("speed", Variant()).get_type() != Variant::FLOAT)) {
		return false;
	}
	const Color color = p["color"];
	const double speed = p["speed"];
	const Variant life_value = p.get("life", 5.0);
	if (life_value.get_type() != Variant::FLOAT && life_value.get_type() != Variant::INT) {
		return false;
	}
	const double life = life_value;
	const int64_t team = p["team"], damage = p["damage"], type = p["damage_type"];
	if (!std::isfinite(life) || life < 0 || life > std::numeric_limits<float>::max() || !origin.is_finite() ||
		!direction.is_finite() || !std::isfinite(speed) || std::abs(speed) > 1e6 || !std::isfinite(color.r) ||
		!std::isfinite(color.g) || !std::isfinite(color.b) || !std::isfinite(color.a) || team < INT32_MIN ||
		team > INT32_MAX || damage < INT32_MIN || damage > INT32_MAX || type < 0 || type > 3) {
		return false;
	}
	// 低频发射经引擎内建 normalized，避免宿主与 godot-cpp 编译方式的末位差异。
	direction = double(Variant(direction).call("length_squared")) < 0.0001
					? Vector2(1, 0)
					: Vector2(Variant(direction).call("normalized"));
	ProjectileState state;
	state.life = static_cast<float>(life);
	state.position = value(origin);
	state.velocity = value(direction * npc::to_real(speed));
	state.color[0] = color.r;
	state.color[1] = color.g;
	state.color[2] = color.b;
	state.color[3] = color.a;
	// 范围已按原 PackedInt32Array 协议验证。
	state.team = static_cast<int32_t>(team);
	state.damage = static_cast<int32_t>(damage);
	state.damage_type = static_cast<int32_t>(type);
	state.owner = static_cast<uint64_t>(int64_t(p["owner"]));
	state.host = static_cast<uint64_t>(int64_t(p["host"]));
	if (!_storage.append(state)) {
		_error = "projectile capacity overflow";
		return false;
	}
	_error = "";
	return true;
}

// Godot ABI 的 Variant 与数值/Array 可互转；绑定参数具名，内部调用不依赖位置重排。
// NOLINTNEXTLINE(bugprone-easily-swappable-parameters)
bool ProjectileSimulation::tick(double delta, const godot::Variant &roster_value, const godot::Array &buildings,
								const godot::Variant &space_value, const godot::Variant &bridge_value) {
	using namespace godot;
	if (_ticking) {
		_tick_rejected = true;
		_cancel_requested = true;
		_error = "reentrant projectile tick";
		return false;
	}
	if (!std::isfinite(delta) || delta < 0) {
		_error = "invalid or reentrant projectile tick";
		return false;
	}
	Object *bridge = npc::validated_object(bridge_value);
	if (!bridge || !bridge->has_method("_native_apply_damage")) {
		_error = "missing damage bridge";
		return false;
	}
	const uint64_t bridge_id = npc::id(bridge);
	const uint64_t roster_id = npc::id(npc::validated_object(roster_value));
	const uint64_t space_id = npc::id(npc::validated_object(space_value));
	_ticking = true;
	_tick_rejected = false;
	_cancel_requested = false;
	_retired = 0;
	_error = "";
	bool ok = true;
	// 同批未命中时复用索引；伤害回调可能注销、移动或新增实体。
	Ref<CombatCandidateQuery> query;
	CollisionBatch batch;
	std::size_t index = 0;
	while (index < _storage.size() && !_cancel_requested && npc::resolve(bridge_id)) {
		_storage.at(index).life = static_cast<float>(double(_storage.at(index).life) - delta);
		if (_storage.at(index).life <= 0) {
			_storage.retire(index);
			++_retired;
			continue;
		}
		// 命中回调可 spawn 扩容；只借用数值副本，结束后按索引重新获取状态。
		const ProjectileState bullet = _storage.at(index);
		const Vector2 travel = vec(bullet.velocity) * npc::to_real(delta);
		const double distance = travel.length();
		const auto steps = combat::travel_steps(distance);
		if (!travel.is_finite() || steps == 0) {
			_error = "projectile travel overflow";
			ok = false;
			break;
		}
		const Vector2 step = travel / npc::to_real(steps);
		_candidates.clear();
		if (roster_id && query.is_null()) {
			if (auto *roster = npc::resolve(roster_id)) {
				const Variant prepared = roster->call("prepare_candidate_batch");
				query =
					Ref<CombatCandidateQuery>(Object::cast_to<CombatCandidateQuery>(npc::validated_object(prepared)));
				if (query.is_null()) {
					_error = "candidate index preparation failed";
					ok = false;
					break;
				}
			}
		}
		if (query.is_valid()) {
			_candidate_ids.clear();
			if (!query->query_ids(vec(bullet.position), 88.0 + distance, _candidate_ids)) {
				_error = "native candidate query failed";
				ok = false;
				break;
			}
			for (const auto id : _candidate_ids) {
				if (_cancel_requested) {
					break;
				}
				if (batch.collect(static_cast<uint64_t>(id))) {
					_candidates.push_back(static_cast<uint64_t>(id));
				}
			}
		}
		if (_cancel_requested || !npc::resolve(bridge_id)) {
			break;
		}
		Vector2 a = vec(bullet.position);
		bool hit = false;
		for (int32_t s = 0; s < steps && !hit && !_cancel_requested; ++s) {
			const Vector2 b = a + step;
			for (const auto id : _candidates) {
				if (const auto *circle = batch.find(id)) {
					if (circle->team == bullet.team || id == bullet.owner ||
						(bullet.host && (bullet.host == id || bullet.host == circle->parent)) ||
						!(segment_distance(circle->origin, a, b) <= circle->radius_squared))
						continue;
				}
				Object *target = npc::resolve(id);
				if (target && !npc::kind(target, "Building") &&
					try_target(bullet, id, a, b, bridge_id, _cancel_requested)) {
					hit = true;
					break;
				}
			}
			for (auto &building : batch.buildings(buildings)) {
				if (hit || _cancel_requested)
					break;
				// 只为真正靠近敌站的弹段展开碰撞树，命中回调后随批次失效。
				if (building.station_team != bullet.team && a.distance_squared_to(building.origin) <= 250000.0)
					hit = try_target(bullet, building.id, a, b, bridge_id, _cancel_requested,
									 building.station_team ? &building.geometry : nullptr);
			}
			if (!hit && !_cancel_requested) {
				auto *space = Object::cast_to<PhysicsDirectSpaceState2D>(npc::resolve(space_id));
				if (space) {
					Ref<PhysicsRayQueryParameters2D> ray = PhysicsRayQueryParameters2D::create(a, b);
					ray->set_collision_mask(4);
					ray->set_collide_with_areas(false);
					ray->set_collide_with_bodies(true);
					ray->set_hit_from_inside(true);
					Dictionary result = space->intersect_ray(ray);
					Object *target = npc::validated_object(result.get("collider", Variant()));
					if (target && !npc::kind(target, "Combatant")) {
						hit = true;
						bridge = npc::resolve(bridge_id);
						if (bridge && target->has_method("hit")) {
							bridge->call("_native_apply_damage", target, double(bullet.damage), bullet.damage_type);
						}
					}
				}
			}
			a = b;
		}
		if (_cancel_requested || !npc::resolve(bridge_id)) {
			break;
		}
		_storage.at(index).position = value(a);
		if (hit) {
			batch.invalidate();
			query.unref();
			_storage.retire(index);
			++_retired;
		} else {
			++index;
		}
	}
	if (!npc::resolve(bridge_id)) {
		_error = "damage bridge released during callback";
		ok = false;
	}
	if (_tick_rejected) {
		_error = "reentrant projectile tick rejected";
		ok = false;
	}
	_ticking = false;
	if (_clear_requested) {
		_storage.clear();
		_clear_requested = false;
		_error = "simulation cleared during callback";
		ok = false;
	}
	return ok;
}
void ProjectileSimulation::clear() {
	if (_ticking) {
		_clear_requested = true;
		_cancel_requested = true;
		return;
	}
	_storage.clear();
	_draw_buffer = godot::PackedFloat32Array();
}
int64_t ProjectileSimulation::count() const {
	return static_cast<int64_t>(_storage.size());
}
int64_t ProjectileSimulation::idle_count() const {
	return static_cast<int64_t>(_storage.capacity() - _storage.size());
}
int64_t ProjectileSimulation::retired_count() const {
	return _retired;
}
godot::Vector2 ProjectileSimulation::position(int64_t index) const {
	return index < 0 || static_cast<uint64_t>(index) >= _storage.size()
			   ? godot::Vector2(std::numeric_limits<godot::real_t>::infinity(),
								std::numeric_limits<godot::real_t>::infinity())
			   : vec(_storage.at(static_cast<std::size_t>(index)).position);
}
godot::Dictionary ProjectileSimulation::inspect(int64_t index) const {
	godot::Dictionary result;
	if (index >= 0 && static_cast<uint64_t>(index) < _storage.size()) {
		const auto &p = _storage.at(static_cast<std::size_t>(index));
		result["position"] = vec(p.position);
		result["velocity"] = vec(p.velocity);
		result["life"] = double(p.life);
		result["damage"] = p.damage;
		result["team"] = p.team;
		result["damage_type"] = p.damage_type;
		result["color"] = godot::Color(p.color[0], p.color[1], p.color[2], p.color[3]);
	}
	return result;
}
bool ProjectileSimulation::set_lifetime(int64_t index, double life) {
	if (index < 0 || static_cast<uint64_t>(index) >= _storage.size() || !std::isfinite(life) ||
		std::abs(life) > std::numeric_limits<float>::max()) {
		return false;
	}
	_storage.at(static_cast<std::size_t>(index)).life = static_cast<float>(life);
	return true;
}
godot::String ProjectileSimulation::get_last_error() const {
	return _error;
}
godot::Dictionary ProjectileSimulation::build_draw(const godot::Transform2D &xf, int64_t capacity,
												   godot::Vector2 offset) {
	godot::Dictionary result;
	result["ok"] = false;
	if (capacity < 0 || capacity > INT64_MAX / 48 || !xf.is_finite() || !offset.is_finite()) {
		result["error"] = "invalid draw input";
		return result;
	}
	if (_draw_buffer.size() != capacity * 12 && _draw_buffer.resize(capacity * 12) != godot::OK) {
		result["error"] = "draw allocation failed";
		return result;
	}
	float *output = _draw_buffer.ptrw();
	const auto written = std::min(_storage.size(), static_cast<std::size_t>(capacity));
	const combat::DrawTransform transform{{xf[0].x, xf[0].y}, {xf[1].x, xf[1].y}, {xf[2].x, xf[2].y}};
	godot::Vector2 minimum(std::numeric_limits<godot::real_t>::infinity(),
						   std::numeric_limits<godot::real_t>::infinity());
	godot::Vector2 maximum = -minimum;
	for (std::size_t i = 0; i < written; ++i) {
		const auto &p = _storage.at(i);
		const auto instance = combat::build_instance(p.position, p.velocity, p.color, transform, value(offset));
		for (const auto v : instance.values) {
			if (!std::isfinite(v)) {
				result["error"] = "draw transform overflow";
				return result;
			}
		}
		std::copy_n(instance.values, 12, output + i * 12);
		minimum = minimum.min(vec(instance.origin));
		maximum = maximum.max(vec(instance.origin));
	}
	result["ok"] = true;
	result["buffer"] = _draw_buffer;
	result["written"] = static_cast<int64_t>(written);
	result["min"] = written ? minimum : godot::Vector2();
	result["max"] = written ? maximum : godot::Vector2();
	return result;
}
