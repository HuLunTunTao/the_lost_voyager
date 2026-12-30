#pragma once
#include <array>
#include <godot_cpp/classes/multi_mesh.hpp>
#include <godot_cpp/classes/node2d.hpp>
#include <godot_cpp/classes/physics_ray_query_parameters2d.hpp>
#include <vector>

class MissileSimulation : public godot::Node2D {
	GDCLASS(MissileSimulation, godot::Node2D)
	struct Missile {
		godot::Vector2 position{}, velocity{};
		uint64_t target = 0;
		int64_t volley = 0;
		double age = 0, proximity = 0;
		int64_t team = 0, damage = 0, type = 0;
		godot::Ref<godot::PhysicsRayQueryParameters2D> ray;
	};
	std::vector<Missile> _live;
	std::array<godot::Ref<godot::MultiMesh>, 3> _meshes{};
	int64_t _launched = 0, _detonated = 0, _peak = 0;
	int64_t _last_volley = 0, _detonating_volley = 0;
	void draw_batch();

protected:
	static void _bind_methods();

public:
	int64_t last_volley() const {
		return _last_volley;
	}
	int64_t detonating_volley() const {
		return _detonating_volley;
	}
	void step_missiles(double delta) {
		_physics_process(delta);
	}
	bool configure_draw(const godot::Array &meshes);
	bool launch_volley(godot::Vector2 origin, godot::Vector2 velocity, godot::Object *source, godot::Object *target,
					   double proximity, int64_t team, int64_t damage, int64_t type);
	int64_t get_live_count() const;
	godot::Dictionary get_motion_stats(bool reset);
	void _physics_process(double delta) override;
	void _exit_tree() override;
};
