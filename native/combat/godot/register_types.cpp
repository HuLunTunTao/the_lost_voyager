#include "godot/candidate/combat_candidate_query.h"
#include "godot/npc/npc_controller.h"
#include "godot/projectile/laser_particles.h"
#include "godot/projectile/missile_simulation.h"
#include "godot/projectile/projectile_simulation.h"
#include "godot/shared/combat_hull.h"
#include "godot/shared/interface_names.h"
#include "godot/world/native_world_simulation.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/godot.hpp>

static void initialize_combat(godot::ModuleInitializationLevel level) {
	if (level == godot::MODULE_INITIALIZATION_LEVEL_SCENE) {
		npc::initialize_symbols();
		GDREGISTER_CLASS(CombatHull);
		GDREGISTER_CLASS(LaserParticles);
		GDREGISTER_CLASS(MissileSimulation);
		GDREGISTER_CLASS(ProjectileSimulation);
		GDREGISTER_CLASS(CombatCandidateQuery);
		GDREGISTER_CLASS(NpcController);
		GDREGISTER_CLASS(NativeWorldSimulation);
	}
}

static void uninitialize_combat(godot::ModuleInitializationLevel level) {
	if (level == godot::MODULE_INITIALIZATION_LEVEL_SCENE)
		npc::clear_symbols();
}

extern "C" {
GDExtensionBool GDE_EXPORT combat_library_init(GDExtensionInterfaceGetProcAddress get_proc_address,
											   GDExtensionClassLibraryPtr library,
											   GDExtensionInitialization *initialization) {
	godot::GDExtensionBinding::InitObject init(get_proc_address, library, initialization);
	init.register_initializer(initialize_combat);
	init.register_terminator(uninitialize_combat);
	init.set_minimum_library_initialization_level(godot::MODULE_INITIALIZATION_LEVEL_SCENE);
	return init.init();
}
}
