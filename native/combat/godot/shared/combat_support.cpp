#include "godot/shared/combat_support.h"
#include "godot/shared/interface_names.h"
#include <algorithm>
#include <cmath>
#include <godot_cpp/classes/area2d.hpp>
#include <godot_cpp/classes/capsule_shape2d.hpp>
#include <godot_cpp/classes/circle_shape2d.hpp>
#include <godot_cpp/classes/collision_shape2d.hpp>
#include <godot_cpp/classes/convex_polygon_shape2d.hpp>
#include <godot_cpp/classes/rectangle_shape2d.hpp>
#include <godot_cpp/classes/scene_tree.hpp>
#include <godot_cpp/core/object.hpp>
#include <limits>

namespace npc {
using namespace godot;
Object *validated_object(const Variant &value) {
	Object *o = value.get_validated_object();
	auto *node = Object::cast_to<Node>(o);
	return node && node->is_queued_for_deletion() ? nullptr : o;
}
Object *resolve(uint64_t value) {
	Object *o = value ? ObjectDB::get_instance(value) : nullptr;
	auto *node = Object::cast_to<Node>(o);
	return node && node->is_queued_for_deletion() ? nullptr : o;
}
uint64_t id(Object *o) {
	return o ? o->get_instance_id() : 0;
}
bool kind(Object *o, const char *name) {
	return kind(o, godot::StringName(name));
}
bool kind(Object *o, const godot::StringName &name) {
	if (!o)
		return false;
	// get_script 的 Variant 已持有脚本资源；逐层借用，避免另建 ObjectValue 再解析 Node。
	Variant value = o->get_script();
	while (auto *script = Object::cast_to<Script>(value.get_validated_object())) {
		if (script->get_global_name() == name)
			return true;
		value = script->get_base_script();
	}
	return false;
}
StandardBody standard_body(Object *o) {
	const Variant value = o->get_script();
	auto *script = Object::cast_to<Script>(value.get_validated_object());
	if (!script)
		return StandardBody::OTHER;
	const auto name = script->get_global_name();
	if (name == symbols().type_ship || name == symbols().type_battlecruiser)
		return StandardBody::SHIP;
	return name == symbols().type_station_turret ? StandardBody::TURRET : StandardBody::OTHER;
}
Object *live(Object *o) {
	Node *node = Object::cast_to<Node>(o);
	if (!node || node->is_queued_for_deletion())
		return nullptr;
	const auto body = standard_body(o);
	if (body == StandardBody::SHIP)
		return boolean(o, symbols().is_dead) ? nullptr : o;
	if (body == StandardBody::TURRET)
		return boolean(o, symbols().is_destroyed) ? nullptr : o;
	if (!kind(o, symbols().type_combatant) || !o->has_method(symbols().is_combat_dead))
		return nullptr;
	const uint64_t handle = id(o);
	const bool dead = o->call(symbols().is_combat_dead);
	// 回调可释放目标；不能继续返回调用前借用的地址。
	return dead ? nullptr : resolve(handle);
}
Object *live(const Variant &value) {
	return live(validated_object(value));
}
Vector2 position(Object *o) {
	auto *node = Object::cast_to<Node2D>(o);
	return node ? node->get_global_position() : Vector2();
}
Vector2 velocity(Object *o) {
	return o && o->has_method(symbols().combat_velocity) ? Vector2(o->call(symbols().combat_velocity)) : Vector2();
}
Vector2 facing(Object *o) {
	return o ? Vector2(o->call(symbols().facing_direction)) : Vector2(1, 0);
}
double number(Object *o, const char *key, double fallback) {
	return number(o, godot::StringName(key), fallback);
}
double number(Object *o, const godot::StringName &key, double fallback) {
	Variant v = o ? o->get(key) : Variant();
	return v.get_type() == Variant::NIL ? fallback : double(v);
}
int64_t integer(Object *o, const char *key, int64_t fallback) {
	return integer(o, godot::StringName(key), fallback);
}
int64_t integer(Object *o, const godot::StringName &key, int64_t fallback) {
	Variant v = o ? o->get(key) : Variant();
	// 协议整数保持 int64，不经过 double 再窄化，避免极端资源值触发未定义行为。
	return v.get_type() == Variant::INT ? int64_t(v) : fallback;
}
bool boolean(Object *o, const char *key) {
	return boolean(o, godot::StringName(key));
}
bool boolean(Object *o, const godot::StringName &key) {
	return o && bool(o->get(key));
}
ObjectValue object(Object *o, const char *key) {
	return object(o, godot::StringName(key));
}
ObjectValue object(Object *o, const godot::StringName &key) {
	return ObjectValue(o ? o->get(key) : Variant());
}
ObjectValue node_property(Object *o, const char *key) {
	return node_property(o, godot::StringName(key));
}
ObjectValue node_property(Object *o, const godot::StringName &key) {
	if (!o)
		return nullptr;
	Variant value = o->get(key);
	ObjectValue result(value);
	if (!Object::cast_to<Node2D>(result)) {
		if (value.get_type() != Variant::NIL)
			o->set(key, Variant());
		return nullptr;
	}
	return result;
}
ObjectValue roster(Object *ship) {
	auto *source = Object::cast_to<Node>(ship);
	if (!source || !source->is_inside_tree())
		return nullptr;
	// 与 CombatRoster.from_node 同序：分组优先、跳过空名册，再回退首个地面。
	for (Node *node = source; node; node = node->get_parent()) {
		if (node->is_in_group(symbols().ground)) {
			if (ObjectValue value = object(node, symbols().combat_roster))
				return value;
		}
	}
	Node *ground = source->get_tree()->get_first_node_in_group(symbols().ground);
	return object(ground, symbols().combat_roster);
}
ObjectValue nav_grid(Object *ship) {
	auto *node = Object::cast_to<Node>(ship);
	while (node) {
		if (kind(node, symbols().type_ground)) {
			ObjectValue grid = object(node, symbols().nav_grid);
			if (grid)
				return grid;
		}
		node = node->get_parent();
	}
	auto *source = Object::cast_to<Node>(ship);
	if (!source || !source->is_inside_tree())
		return nullptr;
	Array grids = source->get_tree()->get_nodes_in_group(symbols().nav_grid);
	for (int64_t i = 0; i < grids.size(); ++i) {
		ObjectValue grid(grids[i]);
		if (grid && grid->has_method(symbols().has_line_of_sight))
			return grid;
	}
	return nullptr;
}
Object *host_building(Object *target) {
	if (kind(target, symbols().type_building))
		return target;
	if (kind(target, symbols().type_station_turret)) {
		auto *node = Object::cast_to<Node>(target);
		if (node && kind(node->get_parent(), symbols().type_building))
			return node->get_parent();
	}
	return nullptr;
}
static void collect(Node *node, Node *root, std::vector<Shape> &out) {
	if (!node || Object::cast_to<Area2D>(node) || (node != root && kind(node, symbols().type_combatant)))
		return;
	auto *col = Object::cast_to<CollisionShape2D>(node);
	if (col && !col->is_disabled() && col->get_shape().is_valid())
		out.push_back({col->get_shape(), col->get_global_transform()});
	for (int i = 0; i < node->get_child_count(); ++i)
		collect(node->get_child(i), root, out);
}
std::vector<Shape> shapes(Object *body) {
	std::vector<Shape> out;
	auto *node = Object::cast_to<Node>(body);
	collect(node, node, out);
	return out;
}
static double scale(const Transform2D &xf) {
	Vector2 s = xf.get_scale();
	return std::max(std::abs(double(s.x)), std::abs(double(s.y)));
}
double half_extent(const Shape &s) {
	if (s.shape.is_null())
		return 16.0;
	if (auto *circle = Object::cast_to<CircleShape2D>(s.shape.ptr()))
		return circle->get_radius() * scale(s.xf);
	if (auto *rect = Object::cast_to<RectangleShape2D>(s.shape.ptr())) {
		Vector2 he = rect->get_size() * 0.5;
		Vector2 sc = s.xf.get_scale();
		return std::min(std::abs(double(he.x * sc.x)), std::abs(double(he.y * sc.y)));
	}
	if (auto *cap = Object::cast_to<CapsuleShape2D>(s.shape.ptr()))
		return cap->get_radius() * scale(s.xf);
	return 16.0 * scale(s.xf);
}
Shape primary(Object *body) {
	Shape best;
	double radius = -1;
	for (const Shape &s : shapes(body)) {
		double r = half_extent(s);
		if (r > radius) {
			best = s;
			radius = r;
		}
	}
	return best;
}
double extent(Object *body) {
	double result = 16.0;
	Vector2 origin = position(body);
	auto list = shapes(body);
	if (list.empty() && body && body->has_method(symbols().hull_radius))
		return body->call(symbols().hull_radius);
	for (const Shape &s : list)
		result = std::max(result, shape_extent(s, origin));
	return result;
}
double shape_extent(const Shape &s, Vector2 origin) {
	double result = 0;
	if (auto *circle = Object::cast_to<CircleShape2D>(s.shape.ptr()))
		result = std::max(result, double(origin.distance_to(s.xf.get_origin())) + circle->get_radius() * scale(s.xf));
	else if (auto *rect = Object::cast_to<RectangleShape2D>(s.shape.ptr())) {
		Vector2 h = rect->get_size() * 0.5;
		for (double x : {-1.0, 1.0})
			for (double y : {-1.0, 1.0})
				result = std::max(result,
								  double(origin.distance_to(s.xf.xform(Vector2(to_real(h.x * x), to_real(h.y * y))))));
	} else if (auto *cap = Object::cast_to<CapsuleShape2D>(s.shape.ptr())) {
		double h = cap->get_height() * 0.5;
		result = std::max(result, std::max(double(origin.distance_to(s.xf.xform(Vector2(0, to_real(-h))))),
										   double(origin.distance_to(s.xf.xform(Vector2(0, to_real(h)))))) +
									  cap->get_radius() * scale(s.xf));
	} else if (auto *poly = Object::cast_to<ConvexPolygonShape2D>(s.shape.ptr())) {
		auto points = poly->get_points();
		for (int64_t i = 0; i < points.size(); ++i)
			result = std::max(result, double(origin.distance_to(s.xf.xform(points[i]))));
	} else
		result = std::max(result, double(origin.distance_to(s.xf.get_origin())) + 16.0 * scale(s.xf));
	return result;
}
// 符号分量恒为 ±1，直接以 real_t 返回，供 Vector2 分量使用时不再隐式收窄。
static real_t sign_or(double x) {
	return std::abs(x) < 0.0001 ? real_t(1) : (x > 0 ? real_t(1) : real_t(-1));
}
Surface query(const Shape &s, Vector2 from, double inflate) {
	inflate = std::max(inflate, 0.0);
	Vector2 origin = s.xf.get_origin();
	double rot = s.xf.get_rotation();
	Vector2 sc = s.xf.get_scale();
	Vector2 p = (from - origin).rotated(to_real(-rot));
	Vector2 n(1, 0);
	double sdf;
	if (auto *rect = Object::cast_to<RectangleShape2D>(s.shape.ptr())) {
		Vector2 h = rect->get_size() * 0.5;
		h = Vector2(std::abs(h.x * sc.x), std::abs(h.y * sc.y));
		Vector2 q(std::abs(p.x) - h.x, std::abs(p.y) - h.y);
		if (q.x > 0 && q.y > 0) {
			double len = q.length();
			sdf = len;
			n = len > 0.0001 ? q / to_real(len) : Vector2(1, 0);
			// 法线符号只有 -1/0/1；先定型 real_t，避免条件表达式里的 int 隐式收窄。
			const real_t sign_x = p.x > 0 ? real_t(1) : (p.x < 0 ? real_t(-1) : real_t(0));
			const real_t sign_y = p.y > 0 ? real_t(1) : (p.y < 0 ? real_t(-1) : real_t(0));
			n = Vector2(n.x * sign_x, n.y * sign_y);
		} else if (q.x > q.y) {
			sdf = q.x;
			n = Vector2(sign_or(p.x), 0);
		} else {
			sdf = q.y;
			n = Vector2(0, sign_or(p.y));
		}
		sdf -= inflate;
		n = n.rotated(to_real(rot)).normalized();
	} else if (auto *cap = Object::cast_to<CapsuleShape2D>(s.shape.ptr())) {
		double rad = cap->get_radius() * scale(s.xf);
		double half = std::max(cap->get_height() * std::abs(double(sc.y)) * 0.5 - rad, 0.0);
		Vector2 d = p - Vector2(0, to_real(std::clamp(double(p.y), -half, half)));
		double len = d.length();
		if (len > 0.0001) {
			n = d / to_real(len);
			sdf = len - rad;
		} else
			sdf = -rad;
		sdf -= inflate;
		n = n.rotated(to_real(rot)).normalized();
	} else {
		auto *circle = Object::cast_to<CircleShape2D>(s.shape.ptr());
		double rad = circle ? circle->get_radius() * scale(s.xf) : 16.0 * scale(s.xf);
		rad = std::max(rad + inflate, 1.0);
		Vector2 d = from - origin;
		double len = d.length();
		if (len > 0.0001)
			n = d / to_real(len);
		return {origin + n * to_real(rad), n, len - rad};
	}
	return {from - n * to_real(sdf), n, sdf};
}
Surface query_body(Object *body, Vector2 from, double inflate) {
	auto list = shapes(body);
	if (list.empty()) {
		Vector2 d = from - position(body);
		double len = d.length(), r = std::max(16.0 + inflate, 1.0);
		Vector2 n = len > 0.0001 ? d / to_real(len) : Vector2(1, 0);
		return {position(body) + n * to_real(r), n, len - r};
	}
	Surface best;
	best.sdf = std::numeric_limits<double>::infinity();
	for (const auto &s : list) {
		Surface q = query(s, from, inflate);
		if (q.sdf < best.sdf)
			best = q;
	}
	return best;
}
Vector2 ray_surface(const Shape &s, Vector2 origin, Vector2 dir, double inflate) {
	dir = dir.length_squared() < 0.0001 ? Vector2(1, 0) : dir.normalized();
	if (query(s, origin, inflate).sdf >= 0)
		return origin;
	if (auto *circle = Object::cast_to<CircleShape2D>(s.shape.ptr())) {
		double r = std::max(circle->get_radius() * scale(s.xf) + inflate, 1.0);
		Vector2 oc = origin - s.xf.get_origin();
		double b = oc.dot(dir), c = oc.dot(oc) - r * r, disc = b * b - c;
		if (disc < 0)
			return s.xf.get_origin() + dir * to_real(r);
		double t = -b + std::sqrt(disc);
		if (t < 0)
			t = -b - std::sqrt(disc);
		return origin + dir * to_real(std::max(t, 0.0));
	}
	double lo = 0, hi = 8000;
	for (int i = 0; i < 28; ++i) {
		double t = (lo + hi) * 0.5;
		if (query(s, origin + dir * to_real(t), inflate).sdf < 0)
			lo = t;
		else
			hi = t;
	}
	return origin + dir * to_real(hi);
}
// NOLINTNEXTLINE(bugprone-easily-swappable-parameters) 自己/目标/遮挡建筑按位置传递是既有调用契约
bool blocked_building(Object *ship, Object *target, Object *building) {
	Vector2 from = position(ship), to = position(target), segment = to - from;
	double len = segment.length();
	if (len < 8)
		return false;
	Vector2 dir = segment / to_real(len);
	double inflate = double(ship->call(symbols().hull_radius)) * 0.35;
	for (int i = 1; i < 4; ++i)
		if (query_body(building, from + dir * to_real(len * i / 4.0), inflate).sdf < 0)
			return true;
	return false;
}
Object *blocker(Object *ship, Object *target) {
	auto *node = Object::cast_to<Node>(ship);
	if (!node || !target || !node->is_inside_tree())
		return nullptr;
	Array obstacles = node->get_tree()->get_nodes_in_group(symbols().obstacle);
	for (int64_t i = 0; i < obstacles.size(); ++i) {
		Object *b = live(obstacles[i]);
		if (kind(b, symbols().type_building) && blocked_building(ship, target, b))
			return b;
	}
	return nullptr;
}
Vector2 approach(Object *ship, Object *target, Vector2 goal, Object *grid) {
	if (grid && grid->has_method(symbols().find_path)) {
		PackedVector2Array path = grid->call(symbols().find_path, position(ship), goal, false);
		if (path.size() >= 2)
			return path[1];
	}
	if (Object *b = blocker(ship, target)) {
		Vector2 away = position(target) - position(b);
		if (away.length_squared() < 1)
			away = Vector2(1, 0);
		return position(b) + away.normalized() * to_real(extent(b) + 96.0);
	}
	return goal;
}
} // namespace npc
