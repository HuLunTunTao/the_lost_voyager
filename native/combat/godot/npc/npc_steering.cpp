#include "godot/npc/npc_runtime.h"
#include "godot/shared/interface_names.h"
#include <algorithm>
#include <cmath>
#include <godot_cpp/classes/character_body2d.hpp>
#include <godot_cpp/core/math.hpp>
using namespace godot;
using namespace npc;
using Impl = NpcController::Impl;
static double clamp(double v, double lo, double hi) {
	return std::clamp(v, lo, hi);
}
static double wrap(double v) {
	return Math::wrapf(v, -NPC_PI, NPC_PI);
}
static Vector2 arrive(Vector2 from, Vector2 to, double speed, double slow = 140) {
	Vector2 d = to - from;
	double len = d.length();
	return len < 1 ? Vector2() : d * to_real(speed * std::min(len / std::max(slow, 1.0), 1.0) / len);
}
static Vector2 limit_ff(Vector2 v, Vector2 ff, double speed) {
	if (v.length() <= speed)
		return v;
	if (ff.length() >= speed)
		return ff.limit_length(to_real(speed));
	return ff + (v - ff).limit_length(to_real(speed - ff.length()));
}
// 五个同型向量不用位置参数，调用点按字段赋值，避免相邻 Vector2 对调仍能通过编译。
struct ContourVelocity {
	Vector2 from;
	Vector2 slot;
	Vector2 closest;
	Vector2 normal;
	double sdf = 0;
	Vector2 formation_velocity;
	double speed = 0;
};
static Vector2 contour_velocity(const ContourVelocity &request) {
	Vector2 from = request.from;
	Vector2 slot = request.slot;
	Vector2 closest = request.closest;
	Vector2 normal = request.normal;
	double sdf = request.sdf;
	Vector2 ff = request.formation_velocity;
	double speed = request.speed;
	normal = normal.length_squared() < .0001 ? Vector2(1, 0) : normal.normalized();
	Vector2 tan(-normal.y, normal.x), along = slot - closest;
	if (tan.dot(along) < 0)
		tan = -tan;
	if (sdf < 0) {
		double push = std::max(-sdf, 24.0) * 2.4;
		Vector2 rel = normal * to_real(std::max(push, speed * .55));
		double inward = rel.dot(-normal);
		if (inward > 0)
			rel += normal * to_real(inward);
		return limit_ff(ff + rel, ff, speed);
	}
	if (sdf > 4) {
		Vector2 to = closest + tan * to_real(std::max(sdf * .45, 48.0)) - from;
		if (to.length_squared() < 1)
			to = tan;
		Vector2 heading = to.normalized();
		double close = heading.dot(-normal);
		if (close > .35) {
			heading += normal * to_real(close - .35);
			heading = heading.length_squared() < .0001 ? tan : heading.normalized();
		}
		return limit_ff(ff + heading * to_real(speed), ff, speed);
	}
	Vector2 v = ff + tan * along.dot(tan) * 2.8 + normal * to_real(-sdf) * 2.4;
	if (sdf <= 0) {
		Vector2 rel = v - ff;
		double inward = rel.dot(-normal);
		if (inward > 0)
			rel += normal * to_real(inward);
		v = ff + rel;
	}
	return limit_ff(v, ff, speed);
}
static Vector2 orbit_velocity(Vector2 from, Vector2 center, Vector2 slot, double radius, Vector2 ff, double speed) {
	double r = std::max(radius, 1.0);
	Vector2 offset = from - center, so = slot - center;
	double dist = offset.length();
	Vector2 sd = so.length_squared() > .0001 ? so.normalized() : Vector2(1, 0);
	if (dist < 16)
		return limit_ff(sd * to_real(speed) + ff, ff, speed);
	Vector2 radial = offset / to_real(dist), tan(-radial.y, radial.x);
	double da = wrap(double(so.angle()) - double(offset.angle()));
	if (dist > r + 4) {
		double gamma = std::asin(clamp(r / dist, 0, .999));
		double sign = da > 0 ? 1 : -1;
		if (std::abs(da) < .02)
			sign = tan.dot(ff) >= 0 ? 1 : -1;
		Vector2 graze = (-radial).rotated(to_real(sign * gamma));
		if (graze.length_squared() < .0001)
			graze = tan * to_real(sign);
		return limit_ff(ff + graze.normalized() * to_real(speed), ff, speed);
	}
	Vector2 vt = tan * to_real(da) * to_real(r) * 2.8;
	double error = r - dist;
	Vector2 vr = radial * to_real(error) * 2.4;
	if (dist < r * .72) {
		vt *= to_real(clamp(dist / std::max(r * .72, 1.0), .12, 1));
		vr = radial * to_real(std::max(error, r * .25)) * 2.4;
	}
	Vector2 v = ff + vt + vr;
	if (dist <= r) {
		Vector2 rel = v - ff;
		double inward = rel.dot(-radial);
		if (inward > 0)
			rel -= (-radial) * to_real(inward);
		v = ff + rel;
	}
	return limit_ff(v, ff, speed);
}
Vector2 NpcController::avoid_motion(Object *ship, Vector2 desired) {
	if (!kind(ship, symbols().type_ship) || !desired.is_finite() || !std::isfinite(desired.length_squared()))
		return {};
	return _impl->avoid_motion(ship, desired);
}

// 网格不包含临时挡路的船。用本船真实碰撞形状、掩码和例外扫掠，不移动实体。
Vector2 Impl::avoid_motion(Object *ship, Vector2 desired) {
	const uint64_t previous = _obstacle;
	_obstacle = 0;
	auto *body = Object::cast_to<CharacterBody2D>(ship);
	if (!body || !body->is_inside_tree() || !body->can_process() || body->is_queued_for_deletion() ||
		desired.length_squared() < 16)
		return desired;
	// 护航圈由相对速度控制，邻船本就密集。只在接近停滞时介入，避免离开护航槽。
	if (_intent._mode == Mode::GUARD && _intent._radius > 1 && body->get_velocity().length_squared() > 400)
		return desired;
	const Vector2 forward = desired.normalized();
	const Transform2D from = body->get_global_transform();
	const double speed = std::max(0.0, double(body->get_velocity().dot(forward)));
	const double acceleration = std::max(1.0, number(ship, symbols().propulsion_acceleration));
	// 留出转向与制动距离，限制远处编队成员对当前航向的影响。
	const double reach = clamp(64 + speed * .35 + speed * speed / (2 * acceleration), 64, 220);
	if (_sweep.is_null())
		_sweep.instantiate();
	++_motion_sweeps;
	if (!body->test_move(from, forward * to_real(reach), _sweep))
		return desired;
	const uint64_t obstacle = _sweep->get_collider_id();
	auto *other = Object::cast_to<CharacterBody2D>(resolve(obstacle));
	if (other && other->get_velocity().dot(forward) >= std::max(speed, double(desired.length())))
		return desired;

	// 斜遇取近侧，迎面相遇双方均向自身右侧让行。同一障碍前固定绕行侧，避免来回摆动。
	_obstacle = obstacle;
	const Vector2 normal = _sweep->get_normal();
	if (previous != obstacle)
		_pass_side = forward.cross(normal) < -.05 ? -1 : 1;
	// 以预测接触点为起点沿切线让行。越贴近障碍，前进分量越小。
	// 少量外推避免贴面时再次命中原障碍；每侧最多做一次实际船体校验。
	const Vector2 tangent(normal.y, -normal.x);
	const Vector2 approach = _sweep->get_travel() + normal * to_real(8);
	for (int side = 0; side < 2; ++side) {
		const Vector2 course = (approach + tangent * to_real(_pass_side * reach * .55)).normalized();
		++_motion_sweeps;
		if (!body->test_move(from, course * to_real(reach)))
			return course * desired.length();
		_pass_side = -_pass_side;
	}
	// 两侧都被封住时先退出接触面，下一次决策再找出口。
	return normal * to_real(std::min(60.0, double(desired.length())));
}

Vector2 Impl::avoid(Object *ship, Vector2 v, Object *grid) {
	if (v.length_squared() < 16 || !grid)
		return v;
	ObjectValue grid_value(grid);
	Vector2 dir = v.normalized();
	bool blocked = false;
	const std::array<double, 3> samples{52, 96, 140};
	for (double d : samples) {
		if (!grid_value)
			return v;
		blocked = grid_value->call(symbols().is_blocked, position(ship) + dir * to_real(d));
		if (blocked)
			break;
	}
	if (!blocked)
		return v;
	Vector2 best = v;
	int best_clear = -1;
	std::array<double, 4> angles{_avoid_sign * .61, -_avoid_sign * .61, _avoid_sign * 1.05, -_avoid_sign * 1.05};
	for (double angle : angles) {
		Vector2 candidate = dir.rotated(to_real(angle));
		int clear = 0;
		for (double d : samples) {
			if (!grid_value)
				return v;
			if (!bool(grid_value->call(symbols().is_blocked, position(ship) + candidate * to_real(d))))
				++clear;
		}
		if (clear > best_clear) {
			best_clear = clear;
			best = candidate * v.length();
			_avoid_sign = angle > 0 ? 1 : -1;
		}
	}
	return best;
}
namespace {
// 凸包按正面积排列。记录沿边界的弧长，以便在隔港相望时选择绕行侧。
struct PortPoint {
	Vector2 normal;
	double distance = 0;
	double arc = 0;
	double perimeter = 0;
};

PortPoint locate_port(const PackedVector2Array &hull, Vector2 pos) {
	PortPoint point;
	double best = std::numeric_limits<double>::infinity();
	bool inside = true;
	Vector2 delta;
	for (int64_t i = 0; i < hull.size(); ++i) {
		const Vector2 edge = hull[(i + 1) % hull.size()] - hull[i];
		const double length = edge.length();
		if (length < .001)
			continue;
		const Vector2 axis = edge / to_real(length);
		const Vector2 offset = pos - hull[i];
		const Vector2 outward(axis.y, -axis.x);
		inside = inside && offset.dot(outward) <= 0;
		const double along = clamp(offset.dot(axis), 0, length);
		const Vector2 d = offset - axis * to_real(along);
		if (d.length_squared() < best) {
			best = d.length_squared();
			delta = d;
			point.normal = outward;
			point.arc = point.perimeter + along;
		}
		point.perimeter += length;
	}
	point.distance = std::sqrt(best) * (inside ? -1 : 1);
	if (!inside && best > .0001)
		point.normal = delta.normalized();
	return point;
}
} // namespace

void Impl::route_station(Object *ship, Object *station, bool patrol) {
	const uint64_t station_id = id(station);
	const uint64_t ship_id = id(ship);
	const PackedVector2Array hull = station->get(symbols().guard_outline);
	if (hull.size() < 3 || !resolve(ship_id))
		return;
	const Vector2 pos = position(resolve(ship_id));
	const PortPoint here = locate_port(hull, pos);
	if (!std::isfinite(here.distance) || here.perimeter < 1)
		return;
	const double radius = double(ship->call(symbols().hull_radius));
	auto *body = Object::cast_to<CharacterBody2D>(resolve(ship_id));
	if (!body || !resolve(station_id) || !std::isfinite(radius) || radius <= 0)
		return;
	const double margin = radius + (patrol ? std::max(_profile._guard, 65.0) : 55.0);
	const double gap = here.distance - margin;
	const Vector2 n = here.normal, tangent(-n.y, n.x);
	const double acceleration = std::max(1.0, number(ship, symbols().propulsion_acceleration));
	const double cruise = std::min(_profile._max_speed, std::sqrt(acceleration * margin) * .72);
	const Vector2 current = body->get_velocity();
	const double closing = std::max(0.0, -double(current.dot(n)));
	const double stopping = closing * closing / (2 * acceleration) + closing * .35;
	Vector2 course;
	if (patrol) {
		// 以各自出生弧长为槽位，统一顺行。转角或脱困造成的落后逐步追回。
		if (_patrol_station != station_id) {
			_patrol_station = station_id;
			_patrol_offset = here.arc;
		}
		_patrol_offset = Math::fposmod(_patrol_offset, here.perimeter);
		// 以外扩轮廓周长换算原始凸包弧长，拐角处不累加虚假的追赶距离。
		_intent._patrol_speed = cruise * .75 * here.perimeter / (here.perimeter + NPC_TAU * margin);
		const double lag = Math::wrapf(_patrol_offset - here.arc, -.5 * here.perimeter, .5 * here.perimeter);
		const double along = clamp(cruise * .75 + lag * .5, cruise * .4, cruise);
		course = tangent * to_real(along) - n * to_real(clamp(gap * 1.4, -cruise, cruise));
		_intent._goal = pos - n * to_real(gap) + tangent * to_real(along);
	} else {
		// 僚机只在原槽位或抵达路线受港区阻挡时改道，离港即恢复玩家的移动编队。
		const PortPoint slot = locate_port(hull, _intent._goal);
		if (slot.distance < margin) {
			_intent._goal += slot.normal * to_real(margin - slot.distance);
			// 投影后仍为保护对象留出空间，避免在港壁与玩家之间来回挤压。
			const Vector2 side(-slot.normal.y, slot.normal.x);
			const Vector2 relative = _intent._goal - _intent._center;
			const double separation = std::max(_intent._radius * .75, radius * 2.5);
			if (relative.length_squared() < separation * separation) {
				const double along = relative.dot(side);
				_intent._goal += side * to_real((along < 0 ? -separation : separation) - along);
			}
		}
		const Vector2 to = _intent._goal - pos;
		const double approach = to.dot(n);
		// 两点同处当前边的外半平面时可以直达；否则沿轮廓行进到能直达为止。
		const bool across = approach < -gap - 4;
		if (gap > stopping + 32 && !across && slot.distance >= margin) {
			_pass_direction = 0;
			return;
		}
		if (across) {
			if (_pass_direction == 0) {
				const double arc = Math::wrapf(slot.arc - here.arc, -.5 * here.perimeter, .5 * here.perimeter);
				_pass_direction = arc < 0 ? -1 : 1;
			}
			course = tangent * to_real(_pass_direction * cruise) - n * to_real(clamp(gap, -cruise, cruise));
		} else {
			_pass_direction = 0;
			course = (to * to_real(1.4)).limit_length(to_real(std::max(cruise, double(_intent._ff.length()))));
		}
	}
	// 碰撞或深入安全带时，脱离优先于归位，避免下一次完整决策又压向原炮台。
	if (gap < -20 && body->get_slide_collision_count() > 0 && _escape_left <= 0) {
		const Ref<KinematicCollision2D> hit = body->get_slide_collision(0);
		if (hit.is_valid()) {
			const Vector2 wall = hit->get_normal();
			// 在站体内侧时，最近的外法线可能穿墙，沿接触面滑向出口。
			_escape_direction = n;
			if (wall.dot(n) < 0) {
				Vector2 slide(wall.y, -wall.x);
				if (slide.dot(pos - position(resolve(station_id))) < 0)
					slide = -slide;
				_escape_direction = (slide + wall * to_real(.25)).normalized();
			}
			_escape_left = .8;
		}
	}
	if (gap < -20 || _escape_left > 0)
		course = (_escape_left > 0 ? _escape_direction : n) * to_real(cruise);
	_intent._port_acceleration = acceleration;
	_intent._port = true;
	_intent._normal = n;
	_intent._port_clearance = gap;
	_intent._port_velocity = course.limit_length(to_real(_profile._max_speed));
}

Vector2 Impl::desired_velocity(Object *ship, double speed) {
	Vector2 pos = position(ship);
	ObjectValue grid(resolve(_intent._grid));
	if (_intent._mode == Mode::IDLE)
		return Vector2();
	if (_intent._mode == Mode::GUARD && _intent._radius > 1) {
		ContourVelocity contour;
		contour.from = pos;
		contour.slot = _intent._goal;
		contour.closest = _intent._closest;
		contour.normal = _intent._normal;
		contour.sdf = _intent._sdf;
		contour.formation_velocity = _intent._ff;
		contour.speed = speed;
		return _intent._contour
				   ? contour_velocity(contour)
				   : orbit_velocity(pos, _intent._center, _intent._goal, _intent._radius, _intent._ff, speed);
	}
	if (_intent._mode == Mode::GUARD && _intent._ff.length() <= 6)
		return arrive(pos, _intent._goal, speed);
	if (_intent._mode == Mode::TRAVEL || _intent._mode == Mode::GUARD) {
		Vector2 ff = _intent._ff, to = _intent._goal - pos, v;
		if (ff.length() < 6)
			v = to.length() < 26 ? Vector2() : arrive(pos, _intent._goal, speed * .6);
		else {
			// 局部名不用 heading，避免遮蔽转向状态里的同名成员。
			Vector2 travel_axis = ff.normalized();
			double along = to.dot(travel_axis);
			Vector2 lateral = to - travel_axis * to_real(along);
			double correction = along >= 0	   ? std::min(along * 1.1, speed * .6)
								: along > -420 ? std::max(along * 1.1, -double(ff.length()))
											   : along * 1.1;
			v = ff + travel_axis * to_real(correction) + (lateral * 1.4).limit_length(to_real(speed * .45));
		}
		if (v.length() > speed)
			v = v.limit_length(to_real(speed));
		if (v.length() > 8) {
			Vector2 ahead = v.normalized(), lat(-ahead.y, ahead.x);
			v -= lat * velocity(ship).dot(lat) * .35;
			if (v.length() > speed)
				v = v.limit_length(to_real(speed));
		}
		return grid ? avoid(ship, v, grid) : v;
	}
	if (_intent._mode == Mode::FLEE) {
		Vector2 d = _intent._goal - pos;
		if (d.length_squared() < .0001)
			d = facing(ship);
		Vector2 v = d.normalized() * to_real(speed);
		return grid ? avoid(ship, v, grid) : v;
	}
	if (_intent._mode == Mode::RETURN || (_intent._mode == Mode::ATTACK && !_intent._fire)) {
		Vector2 goal = _intent._goal;
		if (grid && grid->has_method(symbols().has_line_of_sight) &&
			!bool(grid->call(symbols().has_line_of_sight, pos, goal)) && grid) {
			PackedVector2Array path = grid->call(symbols().find_path, pos, goal, false);
			if (path.size() >= 2)
				goal = path[1];
		}
		Vector2 v = arrive(pos, goal, speed * .85);
		return grid ? avoid(ship, v, grid) : v;
	}
	Vector2 v = arrive(pos, _intent._goal, speed);
	Object *t = live(resolve(_intent._target));
	_intent._target = id(t);
	if (!t)
		return v;
	Object *host = host_building(t);
	Vector2 offset = pos - position(host ? host : t);
	double dist = offset.length();
	Vector2 radial = dist > .001 ? offset / to_real(dist) : Vector2(1, 0), tangent(-radial.y, radial.x);
	double along = tangent.dot(velocity(ship));
	if (_orbit_sign == 0)
		_orbit_sign = along >= 0 ? 1 : -1;
	else if (along * _orbit_sign < -45)
		_orbit_sign *= -1;
	double error = std::abs(dist - _intent._range);
	if (error < 36)
		v = Vector2();
	double weight = 1 - clamp(error / std::max(_intent._range, 1.0), 0, 1);
	if (error < 36)
		weight = 1;
	Vector2 mixed =
		v * to_real(1 - weight * .45) + tangent * to_real(_orbit_sign) * to_real(speed) * .55 * to_real(weight);
	return mixed.length() > speed ? mixed.limit_length(to_real(speed)) : mixed;
}
Vector2 Impl::orbit_heading(Object *ship) {
	if (_intent._contour && _intent._normal.length_squared() > .0001) {
		Vector2 n = _intent._normal.normalized(), tan(-n.y, n.x);
		if (tan.dot(_intent._goal - _intent._closest) < 0)
			tan = -tan;
		return tan.length_squared() > .0001 ? tan.normalized() : n;
	}
	Vector2 from = position(ship) - _intent._center;
	if (from.length_squared() <= 1) {
		Vector2 out = _intent._goal - _intent._center;
		return out.length_squared() > 1 ? out.normalized() : facing(ship);
	}
	Vector2 radial = from.normalized(), to = _intent._goal - position(ship), tan = to - radial * to.dot(radial);
	return tan.length_squared() > 1 ? tan.normalized() : Vector2(-radial.y, radial.x);
}
Vector2 Impl::outward(Vector2 from) const {
	return _intent._contour && _intent._normal.length_squared() > .0001 ? _intent._normal.normalized()
		   : from.length_squared() > .0001								? from.normalized()
																		: Vector2(1, 0);
}
bool Impl::inward(Object *ship, Vector2 direction) {
	if (direction.length_squared() < .0001)
		return false;
	if (_intent._contour && _intent._normal.length_squared() > .0001)
		return direction.normalized().dot(-_intent._normal.normalized()) > .18;
	Vector2 from = position(ship) - _intent._center;
	return from.length_squared() >= 1 && direction.normalized().dot(-from.normalized()) > .18;
}
Vector2 Impl::reject_inward(Object *ship, Vector2 direction) {
	if (direction.length_squared() < .0001)
		return direction;
	Vector2 radial;
	bool near;
	if (_intent._contour) {
		radial = outward(position(ship) - _intent._center);
		near = _intent._sdf < 28;
	} else {
		Vector2 from = position(ship) - _intent._center;
		double dist = from.length();
		if (dist < 1)
			return direction;
		radial = from / to_real(dist);
		near = dist <= _intent._radius + 28;
	}
	if (!near)
		return direction;
	double inward_speed = direction.normalized().dot(-radial);
	if (inward_speed <= 0)
		return direction;
	Vector2 stripped = direction.normalized() + radial * to_real(inward_speed);
	return stripped.length_squared() < .0001 ? Vector2(-radial.y, radial.x) : stripped.normalized();
}
Vector2 Impl::shot_direction(Object *ship, double delta) {
	Object *t = live(resolve(_intent._target));
	_intent._target = id(t);
	if (t) {
		if (_aim_point != Vector2()) {
			Vector2 p = _aim_point;
			if (_intent._fire) {
				if (id(t) != _aim_target || _smooth_aim == Vector2()) {
					_aim_target = id(t);
					_smooth_aim = p;
				} else
					_smooth_aim = _smooth_aim.lerp(p, to_real(1 - std::exp(-delta / .14)));
				p = _smooth_aim;
			}
			Vector2 to = p - position(ship);
			if (to.length_squared() > .0001)
				return to.normalized();
		}
		Vector2 to = position(t) - position(ship);
		if (to.length_squared() > .0001)
			return to.normalized();
	}
	if (_intent._radius > 1)
		return orbit_heading(ship);
	Vector2 goal = _intent._goal - position(ship);
	return goal.length_squared() > 1 ? goal.normalized() : facing(ship);
}
bool Impl::thrust_aligned(Vector2 face, Vector2 direction) const {
	return direction.length_squared() >= .0001 &&
		   std::abs(double(face.angle_to(direction))) * 180 / NPC_PI < (_was_thrusting ? 62.0 : 50.0);
}
void Impl::steer(Object *ship, double delta, bool full, double decision_dt) {
	delta = std::max(delta, .0001);
	// 普通间帧一定经过 shot_direction，在那里重验并清理失效目标即可。
	if (full || _intent._port)
		_intent._target = id(live(resolve(_intent._target)));
	Vector2 face = facing(ship), raw;
	_escape_left = std::max(0.0, _escape_left - delta);
	_patrol_offset += _intent._patrol_speed * delta;
	if (!_intent._port) {
		_patrol_station = 0;
		_escape_left = 0;
		_pass_direction = 0;
	}
	if (_intent._port) {
		// 港区只跟踪沿边速度，避免普通环绕逻辑再次把船拉向被遮挡的槽位。
		_detour = Vector2();
		_obstacle = 0;
		_v_smooth = _intent._port_velocity;
		const Vector2 correction = _v_smooth - velocity(ship);
		_want_speed = _intent._thrust && correction.length_squared() > 64;
		_commit_aim = !_want_speed && _intent._fire;
		raw = _commit_aim ? shot_direction(ship, delta) : (_want_speed ? correction.normalized() : face);
	} else if (full) {
		raw = decision_heading(ship, delta, face, decision_dt);
	} else {
		Vector2 shot = shot_direction(ship, delta);
		if (_commit_aim && _intent._fire)
			raw = shot;
		else if (_intent._radius > 1)
			// 与完整决策沿用同一移动方向；近距离仍执行防穿心投影。
			raw = reject_inward(ship, _use_velocity ? _v_smooth.normalized() : orbit_heading(ship));
		else if (_use_velocity && _v_smooth.length_squared() >= 36)
			raw = _v_smooth.normalized();
		else {
			Vector2 goal = _intent._goal - position(ship);
			raw = goal.length_squared() > 1 ? goal.normalized() : shot.length_squared() > .0001 ? shot : face;
		}
	}
	const bool follow_velocity =
		!_intent._port && _intent._mode == Mode::GUARD && _intent._radius > 1 && !_intent._fire;
	if (follow_velocity) {
		raw = guard_heading(ship, face);
	}
	// 只在完整决策时扫掠，间帧按实时速度抵消惯性。贴住障碍时优先脱困。
	const bool detouring = _detour.length_squared() > .0001;
	if (detouring) {
		_commit_aim = false;
		Vector2 correction = _detour - velocity(ship);
		_want_speed = correction.length_squared() > 36;
		raw = _want_speed ? correction.normalized() : _detour.normalized();
	}
	if (raw.length_squared() >= .0001) {
		raw = raw.normalized();
		if (_heading.length_squared() < .0001)
			_heading = raw;
		else {
			double step = (_commit_aim && _intent._fire ? 200 : 420) * NPC_PI / 180 * delta;
			_heading = Vector2::from_angle(
				to_real(_heading.angle() + clamp(wrap(double(raw.angle()) - double(_heading.angle())), -step, step)));
		}
	}
	if (!full || follow_velocity || detouring || _intent._port)
		_thrusting = _want_speed && thrust_aligned(face, _heading);
	if (_intent._mode != Mode::TRAVEL && !_commit_aim) {
		if (_rng.is_null() || _profile._noise <= .001)
			_noise_rad = 0;
		else {
			double sigma = _profile._noise * NPC_PI / 180;
			double u = std::max(double(_rng->randf()), 1e-6), v = _rng->randf();
			_noise_rad += -_noise_rad * (delta / .5);
			_noise_rad += std::sqrt(-2 * std::log(u)) * std::cos(NPC_TAU * v) * sigma * std::sqrt(delta / .5) * .28;
			_noise_rad = clamp(_noise_rad, -sigma * 2.2, sigma * 2.2);
		}
	} else if (_commit_aim)
		_noise_rad += (0 - _noise_rad) * (1 - std::exp(-delta / .08));
	else
		_noise_rad = 0;
	_aim = _heading.rotated(to_real(_noise_rad));
	_aim = _aim.length_squared() < .0001 ? face : _aim.normalized();
	update_brake(ship, face, detouring);
}
Vector2 Impl::decision_heading(Object *ship, double delta, Vector2 face, double decision_dt) {
	Vector2 raw;
	Vector2 desired = desired_velocity(ship, _profile._max_speed);
	// 只衰减向外的追击分量，保留切向机动和后续避障。
	if (_profile._arena.z > 0 && _intent._mode == Mode::ATTACK) {
		const Vector2 pos = position(ship);
		const auto radius = pos.length();
		if (radius > _profile._arena.y && desired.dot(pos) > 0) {
			const auto weight = (radius - _profile._arena.y) / (_profile._arena.z - _profile._arena.y);
			desired -= desired.project(pos) * weight;
		}
	}
	const Vector2 course = avoid_motion(ship, _intent._thrust ? desired : Vector2());
	// 护航绕行仍须经过后续的相对限速与防穿心制动。
	const bool guarding = _intent._mode == Mode::GUARD && _intent._radius > 1;
	if (guarding && _obstacle != 0)
		desired = course;
	_detour = !guarding && _obstacle != 0 ? course : Vector2();
	_v_smooth = _v_smooth.length_squared() < .0001 ? desired
												   : _v_smooth.lerp(desired, to_real(1 - std::exp(-decision_dt / .16)));
	Vector2 shot = shot_direction(ship, delta), go = shot;
	double on = _intent._radius > 1 ? 10 : 14, off = _intent._radius > 1 ? 6 : 8;
	if (_v_smooth.length() > on)
		_use_velocity = true;
	else if (_v_smooth.length() < off)
		_use_velocity = false;
	if (_intent._radius > 1)
		go = reject_inward(ship, _use_velocity ? _v_smooth.normalized() : orbit_heading(ship));
	else if (_use_velocity)
		go = _v_smooth.normalized();
	else if (!_intent._fire) {
		Vector2 to = _intent._goal - position(ship);
		go = to.length_squared() > 1 ? to.normalized() : face;
	}
	double along = velocity(ship).dot(go), wanted = _v_smooth.length(),
		   over = std::min(18.0, std::max(wanted * .35, 6.0));
	double on_margin = std::min(28.0, std::max(wanted * .45, 4.0)),
		   off_margin = std::min(10.0, std::max(on_margin * .4, 2.0));
	bool need = _intent._thrust && along <= wanted + over && along < wanted - (_was_thrusting ? off_margin : on_margin),
		 escape = false;
	if (_intent._radius > 1) {
		Vector2 from = position(ship) - _intent._center;
		double dist = from.length();
		if (_intent._contour) {
			Vector2 n = outward(from);
			if (_intent._sdf < 0 && (velocity(ship).dot(-n) > 12 || _intent._sdf < -8)) {
				go = n;
				need = _intent._thrust;
				escape = true;
			}
		} else if (dist > 1 && dist < _intent._radius) {
			Vector2 radial = from / to_real(dist);
			if (velocity(ship).dot(-radial) > 12 || dist < _intent._radius * .85) {
				go = radial;
				need = _intent._thrust;
				escape = true;
			}
		}
	}
	Object *t = live(resolve(_intent._target));
	bool in_range = t && position(ship).distance_to(position(t)) <= _max_range;
	bool want_aim = _intent._fire && in_range && (_can_fire || ready(ship, _primary_slot));
	if (_intent._mode == Mode::TRAVEL || (_intent._mode == Mode::ATTACK && !_intent._fire) ||
		_intent._mode == Mode::FLEE || _intent._mode == Mode::RETURN ||
		(_intent._mode == Mode::GUARD && _intent._radius > 1 && (!want_aim || escape))) {
		_commit_aim = false;
		_thrust_left = std::max(_thrust_left, .05);
	}
	bool both = std::abs(double(go.angle_to(shot))) * 180 / NPC_PI < 28;
	if (_commit_aim) {
		_shoot_left -= delta;
		if (_shoot_left <= 0 && need && !both) {
			_commit_aim = false;
			_thrust_left = .4;
		}
	} else {
		_thrust_left -= delta;
		if (_thrust_left <= 0) {
			if (want_aim && (!need || both)) {
				_commit_aim = true;
				_shoot_left = .5;
			} else if (!need && !want_aim) {
				_commit_aim = true;
				_shoot_left = 0;
			}
		}
	}
	if (_commit_aim) {
		raw = _intent._fire ? shot : go;
		_thrusting = need && both && thrust_aligned(face, raw);
		if (_thrusting && _intent._radius > 1 && inward(ship, shot))
			_thrusting = false;
	} else {
		raw = go;
		_thrusting = need && thrust_aligned(face, go);
		if (escape && _intent._thrust)
			_thrusting = face.dot(go) > .15;
	}
	bool near = _intent._contour && _intent._sdf < 28;
	if (!near)
		near = position(ship).distance_to(_intent._center) < _intent._radius + 28;
	if (_thrusting && _intent._radius > 1 && near && inward(ship, face))
		_thrusting = false;
	if (raw.length_squared() < .0001)
		raw = face;
	_want_speed = need;
	return raw;
}
Vector2 Impl::guard_heading(Object *ship, Vector2 face) {
	Vector2 raw;
	// 速度目标不是推力方向：必须抵消已有横向惯性，否则围绕移动目标持续漂移。
	// 转弯及接近速度受真实推进能力约束，不能以配置最高速度冲进小护航圈。
	double acceleration = std::max(number(ship, symbols().propulsion_acceleration), 1.0);
	const bool contour = _intent._contour && _intent._normal.length_squared() > .0001;
	double gap =
		std::max(contour ? _intent._sdf : double(position(ship).distance_to(_intent._center)) - _intent._radius, 0.0);
	double relative_limit = std::min(_profile._max_speed, std::max(std::sqrt(acceleration * _intent._radius) * .8,
																   std::sqrt(2 * acceleration * gap) * .65));
	Vector2 relative = (_v_smooth - _intent._ff).limit_length(to_real(relative_limit));
	Vector2 offset = position(ship) - _intent._center;
	double distance = offset.length();
	if (distance > 1) {
		Vector2 radial = contour ? _intent._normal.normalized() : offset / to_real(distance);
		double inward_speed = std::max(-double((velocity(ship) - _intent._ff).dot(radial)), 0.0);
		// 提前抵消惯性；几何方向不穿心并不意味着已经向内运动的船能够及时停下。
		double stopping = inward_speed * inward_speed / (2 * acceleration) + inward_speed * .3;
		if ((contour ? _intent._sdf + _intent._radius * (1.0 - .72) : distance - _intent._radius * .72) < stopping)
			relative = (relative + radial * to_real(std::max(relative_limit - double(relative.dot(radial)), 0.0)))
						   .limit_length(to_real(relative_limit));
	}
	Vector2 desired = (_intent._ff + relative).limit_length(to_real(_profile._max_speed));
	Vector2 correction = desired - velocity(ship);
	_want_speed = _intent._thrust && correction.length() > 6;
	raw = correction.length_squared() > .0001 ? correction.normalized() : face;
	return raw;
}
void Impl::update_brake(Object *ship, Vector2 face, bool detouring) {
	// 制动不占用瞄准方向。按帧复核实际速度，不能把一次决策的刹车一直保持到倒车。
	const bool was_braking = _brake_strength > 0;
	_brake_strength = 0;
	auto *body = Object::cast_to<CharacterBody2D>(ship);
	if (body && _intent._thrust && (!_low_cooling || _intent._mode == Mode::FLEE)) {
		const Vector2 current = body->get_velocity();
		const Vector2 wanted = detouring ? _detour : _v_smooth;
		const double speed = current.length();
		const double excess = speed - wanted.length();
		const bool turning = speed > 35 && current.dot(wanted) < 0;
		if (_intent._port) {
			const double closing = -current.dot(_intent._normal);
			const double stopping = closing * closing / (2 * _intent._port_acceleration) + closing * .35;
			if (closing > 8 && stopping > _intent._port_clearance && _escape_left <= 0)
				_brake_strength = 1;
		} else if (_intent._mode == Mode::GUARD && _intent._radius > 1) {
			const Vector2 relative = current - _intent._ff;
			if (relative.length_squared() > 10000 && inward(ship, relative) && current.dot(relative) > 0 &&
				position(ship).distance_to(_intent._center) < _intent._radius + 28)
				_brake_strength = 1;
		} else if (_intent._mode == Mode::TRAVEL && _intent._ff.length_squared() > 36) {
			// 随移动锚点编队时保留共同巡航速度，横向修正仍由编队控制。
			const Vector2 axis = _intent._ff.normalized();
			const double along = current.dot(axis);
			const double overrun = along - std::max(double(_intent._ff.length()), double(wanted.dot(axis)));
			if (along < 0 && speed > 15)
				_brake_strength = 1;
			else if (overrun > (was_braking ? 10 : 25))
				_brake_strength = clamp(overrun / 60, .25, 1);
		} else if (turning || (detouring && speed > 45 && current.dot(wanted) < speed * wanted.length() * .45)) {
			_brake_strength = 1;
		} else if (excess > (was_braking ? 8 : 20)) {
			_brake_strength = clamp(excess / 60, .25, 1);
		} else if (_intent._mode == Mode::ATTACK && _commit_aim && _intent._fire && !detouring &&
				   wanted.dot(face) < -30 && speed < (was_braking ? 45 : 8)) {
			// 保持朝向、低速后退，留出距离后立即交还常规转向。
			_brake_strength = 1;
		}
	}
	if (_brake_strength > 0)
		_thrusting = false;
	_was_thrusting = _thrusting;
}
