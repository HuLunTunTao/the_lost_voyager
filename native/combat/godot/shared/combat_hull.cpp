#include "combat_hull.h"
#include <godot_cpp/core/class_db.hpp>

using namespace godot;

void CombatHull::_bind_methods() {
	ClassDB::bind_static_method("CombatHull", D_METHOD("surface", "shape", "xf", "point", "inflate"),
								&CombatHull::surface);
	ClassDB::bind_static_method("CombatHull", D_METHOD("sdf", "shape", "xf", "point", "inflate"), &CombatHull::sdf);
	ClassDB::bind_static_method("CombatHull", D_METHOD("ray", "shape", "xf", "origin", "direction", "inflate"),
								&CombatHull::ray);
	ClassDB::bind_static_method("CombatHull", D_METHOD("half_extent", "shape", "xf"), &CombatHull::half_extent);
	ClassDB::bind_static_method("CombatHull", D_METHOD("extent", "shape", "xf", "origin"), &CombatHull::extent);
}

Dictionary CombatHull::surface(const ShapeRef &shape, Transform2D xf, Vector2 point, double inflate) {
	const auto q = npc::query({shape, xf}, point, inflate);
	Dictionary result;
	result["closest"] = q.closest;
	result["normal"] = q.normal;
	result["sdf"] = q.sdf;
	return result;
}

double CombatHull::sdf(const ShapeRef &shape, Transform2D xf, Vector2 point, double inflate) {
	return npc::query({shape, xf}, point, inflate).sdf;
}

Vector2 CombatHull::ray(const ShapeRef &shape, Transform2D xf, Vector2 origin, Vector2 direction, double inflate) {
	return npc::ray_surface({shape, xf}, origin, direction, inflate);
}

double CombatHull::half_extent(const ShapeRef &shape, Transform2D xf) {
	return npc::half_extent({shape, xf});
}

double CombatHull::extent(const ShapeRef &shape, Transform2D xf, Vector2 origin) {
	return npc::shape_extent({shape, xf}, origin);
}
