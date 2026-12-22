#pragma once
#include <cstddef>
#include <godot_cpp/classes/node2d.hpp>
#include <godot_cpp/classes/script.hpp>
#include <godot_cpp/classes/shape2d.hpp>
#include <godot_cpp/core/math_defs.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <vector>

namespace npc {
using godot::Object;
using godot::Transform2D;
using godot::Vector2;
// NPC 规则参数与中间计算保持 double；Godot single precision 的 Vector2 运算只接受 real_t(float)。
// 进入向量接口（乘除、limit_length、rotated、lerp、Vector2 构造）的收窄必须写在这里，
// 调用点不再隐式降精度。游戏尺度的距离/速度远小于 float 上限，收窄只丢小数位，
// 与引擎原本的隐式转换结果一致；超出范围的情况由上游参数校验负责，不在本函数兜底。
constexpr godot::real_t to_real(double value) {
	return static_cast<godot::real_t>(value);
}
// Variant 必须先校验 ObjectID；临时资源保持 Variant 所有权，Node 仍由场景树管理。
Object *validated_object(const godot::Variant &value);
class ObjectValue {
	godot::Variant _value;

public:
	ObjectValue() = default;
	ObjectValue(std::nullptr_t) {}
	ObjectValue(Object *value) : _value(value) {}
	ObjectValue(const godot::Variant &value) : _value(value) {}
	operator Object *() const {
		return validated_object(_value);
	}
	Object *operator->() const {
		return validated_object(_value);
	}
};
// 当次调用借用 Node 指针；持久状态只存引擎句柄，不持有活动场景节点。
Object *resolve(uint64_t id);
uint64_t id(Object *o);
bool kind(Object *o, const char *name);
bool kind(Object *o, const godot::StringName &name);
// 仅匹配项目自带脚本本身，派生脚本可能重写存活和碰撞逻辑。
enum class StandardBody { OTHER, SHIP, TURRET };
StandardBody standard_body(Object *o);
Object *live(Object *o);
Object *live(const godot::Variant &value);
Vector2 position(Object *o);
Vector2 velocity(Object *o);
Vector2 facing(Object *o);
double number(Object *o, const char *key, double fallback = 0.0);
double number(Object *o, const godot::StringName &key, double fallback = 0.0);
int64_t integer(Object *o, const char *key, int64_t fallback = 0);
int64_t integer(Object *o, const godot::StringName &key, int64_t fallback = 0);
bool boolean(Object *o, const char *key);
bool boolean(Object *o, const godot::StringName &key);
ObjectValue object(Object *o, const char *key);
ObjectValue object(Object *o, const godot::StringName &key);
// 场景组织引用失效时清空属性；资源属性不得经过此入口。
ObjectValue node_property(Object *o, const char *key);
ObjectValue node_property(Object *o, const godot::StringName &key);
ObjectValue roster(Object *ship);
ObjectValue nav_grid(Object *ship);
Object *host_building(Object *target);
struct Shape {
	godot::Ref<godot::Shape2D> shape;
	Transform2D xf;
};
struct Surface {
	Vector2 closest;
	Vector2 normal = Vector2(1, 0);
	double sdf = 0.0;
};
std::vector<Shape> shapes(Object *body);
Shape primary(Object *body);
double half_extent(const Shape &s);
double shape_extent(const Shape &s, Vector2 origin);
double extent(Object *body);
Surface query(const Shape &s, Vector2 from, double inflate);
Surface query_body(Object *body, Vector2 from, double inflate);
Vector2 ray_surface(const Shape &s, Vector2 origin, Vector2 direction, double inflate);
bool blocked_building(Object *ship, Object *target, Object *building);
Object *blocker(Object *ship, Object *target);
Vector2 approach(Object *ship, Object *target, Vector2 goal, Object *grid);
} // namespace npc
