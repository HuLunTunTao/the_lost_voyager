#include "godot/npc/npc_runtime.h"
#include "godot/shared/interface_names.h"
#include <algorithm>
#include <cmath>
#include <godot_cpp/classes/collision_object2d.hpp>
#include <godot_cpp/classes/physics_direct_space_state2d.hpp>
#include <godot_cpp/classes/world2d.hpp>

using namespace godot;
using namespace npc;
using Impl = NpcController::Impl;
// 二次方程使用 GDScript 标量精度；Vector2 中间结果保留引擎精度。
static Vector2 intercept(Vector2 muzzle, double speed, Vector2 pos, Vector2 vel) {
	Vector2 p = pos - muzzle;
	if (speed <= .001)
		return pos;
	double a = vel.dot(vel) - speed * speed, b = 2 * p.dot(vel), c = p.dot(p), t = -1;
	if (std::abs(a) < .0001) {
		if (std::abs(b) > .0001)
			t = -c / b;
	} else {
		double disc = b * b - 4 * a * c;
		if (disc >= 0) {
			double d = std::sqrt(disc), t1 = (-b - d) / (2 * a), t2 = (-b + d) / (2 * a);
			if (t1 > 0 && t2 > 0)
				t = std::min(t1, t2);
			else if (t1 > 0)
				t = t1;
			else if (t2 > 0)
				t = t2;
		}
	}
	return t <= 0 ? pos : pos + vel * to_real(t);
}
ObjectValue Impl::weapon_at(Object *ship, int i) {
	Array list = ship->get(symbols().weapon_slots);
	if (i < 0 || i >= list.size())
		return nullptr;
	ObjectValue slot(list[i]);
	return object(slot, symbols().weapon);
}
ObjectValue Impl::definition(Object *ship, int i) {
	ObjectValue loadout = object(ship, symbols().loadout);
	if (!loadout)
		return nullptr;
	Array list = loadout->get(symbols().weapons);
	return i >= 0 && i < list.size() ? ObjectValue(list[i]) : nullptr;
}
void Impl::sync_slots(Object *ship) {
	bool dirty = _cached_ship != id(ship);
	for (int i = 0; i < 4 && !dirty; ++i)
		dirty = id(weapon_at(ship, i)) != _slots[i]._weapon;
	if (!dirty) {
		for (auto &s : _slots)
			if (s._kind == 2) {
				double pulse = double(ship->call(symbols().hull_max_length)) * 0.5 * 2.51;
				s._preferred = pulse;
				s._maximum = pulse + double(ship->call(symbols().hull_radius));
			}
		return;
	}
	_cached_ship = id(ship);
	for (int i = 0; i < 4; ++i) {
		auto &s = _slots[i];
		ObjectValue w = weapon_at(ship, i), def = definition(ship, i);
		s._weapon = id(w);
		if (!w) {
			s._kind = -1;
			s._preferred = 0;
			s._maximum = 0;
			s._speed = 0;
			continue;
		}
		s._kind = 0;
		if (kind(w, symbols().type_laser_weapon) || (def && integer(def, symbols().kind) == 1))
			s._kind = 1;
		else if (kind(w, symbols().type_melee_weapon) || (def && integer(def, symbols().kind) == 2))
			s._kind = 2;
		else if (def && integer(def, symbols().kind) == 3)
			s._kind = 3;
		if (s._kind == 2) {
			double radius = double(ship->call(symbols().hull_radius));
			s._preferred = double(ship->call(symbols().hull_max_length)) * 0.5 * 2.51;
			s._maximum = s._preferred + radius;
		} else {
			s._preferred = number(def, symbols().preferred_range, 450);
			s._maximum = number(def, symbols().max_range, 900);
		}
		// 与脚本 float(bullet_speed) 一致：int64 全范围可转为有限 double，超出 2^53 时
		// 可能舍入整数低位；不为静态告警增加仅原生生效的弹速上限或夹紧规则。
		const int64_t raw_speed = kind(w, symbols().type_projectile_weapon) ? integer(w, symbols().bullet_speed, 600)
																			: integer(def, symbols().bullet_speed, 600);
		s._speed = static_cast<double>(raw_speed);
	}
}
Vector2 Impl::ranges(Object *ship, int i) {
	if (i < 0 || i >= 4)
		return Vector2(450, 900);
	if (_slots[i]._kind == 2) {
		double radius = double(ship->call(symbols().hull_radius));
		double pulse = double(ship->call(symbols().hull_max_length)) * 0.5 * 2.51;
		return Vector2(to_real(pulse), to_real(pulse + radius));
	}
	return Vector2(to_real(_slots[i]._preferred), to_real(_slots[i]._maximum));
}
bool Impl::ready(Object *ship, int i) {
	ObjectValue w = weapon_at(ship, i);
	return w && boolean(w, symbols().can_fire) && w && bool(w->call(symbols().has_ammo_for_shot));
}
bool Impl::close(Object *ship, int i) {
	return _slots[i]._kind == 1 || _slots[i]._kind == 2 || ranges(ship, i).x <= 300;
}
bool Impl::slot_ok(Object *ship, double distance, bool bold) {
	return _sticky >= 0 && _sticky < 4 &&
		   !(_blocked_beams && (_slots[_sticky]._kind == 1 || _slots[_sticky]._kind == 2)) && ready(ship, _sticky) &&
		   distance <= ranges(ship, _sticky).y && (!bold || close(ship, _sticky));
}
// NOLINTNEXTLINE(bugprone-easily-swappable-parameters) int 槽位与 double 距离相邻，重排后 bool 仍会相邻
double Impl::score(Object *ship, int i, double distance, bool bold) {
	Vector2 r = ranges(ship, i);
	if (bold)
		return -double(r.x) + (_slots[i]._kind == 1 ? 80.0 : 0.0);
	double value = -std::abs(double(r.x) - distance);
	ObjectValue w = weapon_at(ship, i);
	double max_ammo = number(w, symbols().max_ammo);
	if (max_ammo > 0)
		value += 40 * number(w, symbols().ammo) / max_ammo;
	return value;
}
void Impl::evaluate_slots(Object *ship, Object *t, bool bold) {
	_desired_range = 450;
	_max_range = 900;
	_primary_slot = 0;
	_laser = false;
	_melee = false;
	_aim_point = position(ship) + facing(ship) * 200;
	const uint64_t target_id = id(t);
	sync_slots(ship);
	t = live(resolve(target_id));
	Array list = ship->get(symbols().weapon_slots);
	// 槽位上限恒为 4 且 Array::size() 非负，min 结果落在 [0,4]，收窄到 int 不丢值。
	const int count = static_cast<int>(std::min<int64_t>(4, list.size()));
	if (count <= 0) {
		_slot_target = 0;
		return;
	}
	double dist = t ? position(ship).distance_to(position(t)) : 0;
	bool reusable = _sticky >= 0 && _sticky < count && id(t) == _slot_target && bold == _slot_bold &&
					_slot_distance >= 0 && std::abs(dist - _slot_distance) <= 48 && slot_ok(ship, dist, bold);
	if (reusable || (_sticky >= 0 && _sticky < count && slot_ok(ship, dist, bold)))
		_primary_slot = _sticky;
	else {
		std::vector<int> ready_slots, pool, in_range, candidates, near;
		for (int i = 0; i < count; ++i)
			if (_slots[i]._kind >= 0 && !(_blocked_beams && (_slots[i]._kind == 1 || _slots[i]._kind == 2)) &&
				ready(ship, i))
				ready_slots.push_back(i);
		if (ready_slots.empty()) {
			for (int i = 0; i < count; ++i)
				if (_slots[i]._kind >= 0 && !(_blocked_beams && (_slots[i]._kind == 1 || _slots[i]._kind == 2)))
					pool.push_back(i);
		} else
			pool = ready_slots;
		for (int i : pool)
			if (dist <= ranges(ship, i).y)
				in_range.push_back(i);
		candidates = in_range.empty() ? pool : in_range;
		if (bold) {
			for (int i : candidates)
				if (std::find(ready_slots.begin(), ready_slots.end(), i) != ready_slots.end() && close(ship, i))
					near.push_back(i);
			if (!near.empty())
				candidates = near;
		}
		int best = candidates.empty() ? 0 : candidates[0];
		constexpr double no_score = -std::numeric_limits<double>::infinity();
		double best_score = no_score, sticky_score = no_score;
		bool sticky_okay = false;
		for (int i : candidates) {
			double s = score(ship, i, dist, bold);
			if (i == _sticky) {
				sticky_score = s;
				sticky_okay = true;
			}
			if (s > best_score) {
				best_score = s;
				best = i;
			}
		}
		if (sticky_okay && best != _sticky && best_score < sticky_score + 35)
			best = _sticky;
		_sticky = best;
		_primary_slot = best;
	}
	Vector2 r = ranges(ship, _primary_slot);
	_desired_range = r.x;
	_max_range = r.y;
	_laser = _slots[_primary_slot]._kind == 1;
	_melee = _slots[_primary_slot]._kind == 2;
	if (bold)
		_desired_range *= _profile._bold;
	if (!_melee)
		_desired_range = std::max(_profile._minimum, _desired_range);
	if (!reusable) {
		_slot_target = target_id;
		_slot_distance = dist;
		_slot_bold = bold;
	}
}
bool Impl::friendly_blocking(Object *ship, Object *t) {
	auto *node = Object::cast_to<Node2D>(ship);
	if (!node || !node->is_inside_tree())
		return false;
	Ref<World2D> world = node->get_world_2d();
	if (world.is_null())
		return false;
	if (_ray.is_null())
		_ray.instantiate();
	_ray->set_from(position(ship));
	_ray->set_to(position(t));
	_ray->set_collision_mask(2);
	Array exclude;
	auto *body = Object::cast_to<CollisionObject2D>(ship);
	if (body)
		exclude.append(body->get_rid());
	_ray->set_exclude(exclude);
	Dictionary hit = world->get_direct_space_state()->intersect_ray(_ray);
	ObjectValue collider(hit.get("collider", Variant()));
	return kind(collider, symbols().type_ship) &&
		   number(collider, symbols().team_id) == number(ship, symbols().team_id) && collider != t;
}
void Impl::evaluate_fire(Object *ship, Object *t, bool bold) {
	const uint64_t target_id = id(t);
	_fire.fill(false);
	_held.fill(false);
	_can_fire = false;
	if (_aim_point == Vector2())
		_aim_point = position(ship) + facing(ship) * 200;
	if (!t)
		return;
	Array list = ship->get(symbols().weapon_slots);
	// 同 evaluate_slots：min 结果落在 [0,4]，收窄到 int 不丢值。
	const int count = static_cast<int>(std::min<int64_t>(4, list.size()));
	if (!count)
		return;
	_primary_slot = std::clamp(_primary_slot, 0, count - 1);
	_laser = _slots[_primary_slot]._kind == 1;
	_melee = _slots[_primary_slot]._kind == 2;
	Vector2 r = ranges(ship, _primary_slot);
	const Vector2 origin = position(ship);
	const Vector2 target = position(t);
	double distance = origin.distance_to(target);
	if (_laser || _melee || _slots[_primary_slot]._kind == 3) {
		_aim_point = target;
	} else {
		ObjectValue slot(list[_primary_slot]);
		const Vector2 muzzle = slot ? position(slot) : origin + facing(ship) * 31;
		_aim_point = intercept(muzzle, _slots[_primary_slot]._speed, target, velocity(t));
	}
	Vector2 to = _aim_point - origin;
	if (to.length_squared() < .0001)
		return;
	double deg =
		_laser ? 3.0 : 6.0 + (2.0 - 6.0) * std::clamp((distance - r.x) / std::max(double(r.y - r.x), 1.0), 0.0, 1.0);
	bool aligned = _melee || std::abs(double(facing(ship).angle_to(to.normalized()))) * 180 / NPC_PI < deg;
	bool in_max = distance <= _max_range;
	if (_melee)
		in_max =
			kind(t, symbols().type_ship) && position(ship).distance_squared_to(position(t)) <=
												std::pow(double(ship->call(symbols().hull_max_length)) * 0.5 * 2.51 +
															 double(t->call(symbols().hull_radius)),
														 2);
	_can_fire = in_max && aligned && ready(ship, _primary_slot);
	if (!_can_fire)
		return;
	t = live(resolve(target_id));
	if (!t) {
		_can_fire = false;
		return;
	}
	if (_laser) {
		if (distance >= r.x && !bold)
			_can_fire = false;
		if (_can_fire && !bold) {
			const double maximum = number(ship, symbols().hp_max);
			const double ratio = maximum > 0 ? number(ship, symbols().hp) / maximum : 1;
			if (ratio < _profile._flee + .15)
				_can_fire = false;
		}
		if (_can_fire && friendly_blocking(ship, t))
			_can_fire = false;
	}
	if (_can_fire)
		_fire[_primary_slot] = true;
}
