#pragma once

#include "godot/shared/combat_support.h"

// 脚本保留按 epoch 维护的形状缓存，几何计算与原生战斗共用。
class CombatHull : public godot::RefCounted {
	GDCLASS(CombatHull, godot::RefCounted)
protected:
	static void _bind_methods();

public:
	using ShapeRef = godot::Ref<godot::Shape2D>;
	static godot::Dictionary surface(const ShapeRef &shape, godot::Transform2D xf, godot::Vector2 point,
									 double inflate);
	static double sdf(const ShapeRef &shape, godot::Transform2D xf, godot::Vector2 point, double inflate);
	static godot::Vector2 ray(const ShapeRef &shape, godot::Transform2D xf, godot::Vector2 origin,
							  godot::Vector2 direction, double inflate);
	static double half_extent(const ShapeRef &shape, godot::Transform2D xf);
	static double extent(const ShapeRef &shape, godot::Transform2D xf, godot::Vector2 origin);
};
