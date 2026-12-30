#pragma once

#include "core/world_simulation.h"

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/string.hpp>

// 持久世界核心的 Godot 适配层：只做 Dictionary/ID 转换与错误串同步，全部规则在 core/world_* 内。
// 所有修改接口都需要当前写权令牌；查询与快照不需要令牌且不唤醒战斗。协议见 AGENTS/plan/native_world_api.md。
class NativeWorldSimulation : public godot::RefCounted {
	GDCLASS(NativeWorldSimulation, godot::RefCounted)

	world::WorldSimulation _core;
	godot::String _error = "ok";
	int32_t _status = 0;

	void sync_from_core();
	int32_t fail_local(int32_t status, const char *error);
	static void apply_options(const godot::Dictionary &options, world::Options &opt, int32_t &status,
							  godot::String &error);

protected:
	static void _bind_methods();

public:
	NativeWorldSimulation() = default;

	// 生命周期与写权
	bool configure(int64_t seed, const godot::Dictionary &options = godot::Dictionary());
	int64_t acquire_writer(int64_t writer_id);
	bool release_writer(int64_t token);
	bool holds_writer(int64_t token) const;
	int64_t now() const;
	godot::String get_last_error() const;
	int32_t get_last_status() const;

	// 注册与静态对象
	int32_t add_well(int64_t token, int64_t well_id);
	int32_t add_station(int64_t token, const godot::Dictionary &def);
	int32_t set_station_open(int64_t token, int64_t station_id, bool open);
	int32_t add_gate(int64_t token, const godot::Dictionary &def);
	int32_t add_gate_link(int64_t token, const godot::Dictionary &def);
	int32_t remove_gate(int64_t token, int64_t gate_id);
	int32_t add_obstacle(int64_t token, int64_t obstacle_id, int64_t well_id, double x, double y, double radius);

	// 船
	int32_t register_ship(int64_t token, const godot::Dictionary &init);
	int32_t update_ship_profile(int64_t token, int64_t ship_id, const godot::Dictionary &fields);
	int32_t destroy_ship(int64_t token, int64_t ship_id);
	int32_t set_trajectory(int64_t token, int64_t ship_id, double vx, double vy, int64_t end_tick = -1);
	int32_t set_trajectory_to(int64_t token, int64_t ship_id, double x, double y, double speed);
	int32_t set_ship_pose(int64_t token, int64_t ship_id, double x, double y, double vx, double vy);
	int32_t set_ship_poses_batch(int64_t token, const godot::PackedInt64Array &ship_ids,
								 const godot::PackedFloat64Array &xs, const godot::PackedFloat64Array &ys,
								 const godot::PackedFloat64Array &vxs, const godot::PackedFloat64Array &vys);
	int32_t apply_ship_damage(int64_t token, int64_t ship_id, double shield_damage, double heat_gain);
	double next_random(int64_t token, int64_t ship_id, int64_t purpose);

	// 人与玩家
	int32_t register_person(int64_t token, int64_t person_id);
	int32_t place_person_aboard(int64_t token, int64_t person_id, int64_t ship_id, bool as_pilot = false);
	int32_t place_person_station(int64_t token, int64_t person_id, int64_t station_id, int64_t room = 0,
								 int64_t busy_until_tick = 0);
	int32_t place_person_well(int64_t token, int64_t person_id, int64_t well_id, double x, double y);
	int32_t person_go_rest(int64_t token, int64_t person_id, int64_t station_id, int64_t room, int64_t until_tick);
	int32_t recall_person(int64_t token, int64_t person_id, int64_t ship_id, bool as_pilot = false);
	int32_t set_space_player(int64_t token, int64_t well_id, int64_t player_id, bool present);
	int32_t set_hostility(int64_t token, int64_t org_a, int64_t org_b, bool hostile);
	int32_t set_well_danger(int64_t token, int64_t well_id, bool danger);
	bool is_hostile(int64_t org_a, int64_t org_b) const;
	godot::PackedInt64Array hostile_pairs() const;

	// 调船与推进
	int32_t order_move_to_station(int64_t token, int64_t ship_id, int64_t station_id, int64_t task_id = 0,
								  int64_t fallback_station = 0);
	int32_t order_undock(int64_t token, int64_t ship_id, int64_t task_id = 0);
	int32_t order_dock(int64_t token, int64_t ship_id, int64_t station_id, int64_t task_id = 0,
					   int64_t fallback_station = 0);
	int32_t cancel_order(int64_t token, int64_t ship_id);
	int32_t resolve_transit(int64_t token, int64_t ship_id, int64_t well_id, int64_t gate_id);
	int64_t pending_event_count() const;
	godot::Dictionary advance(int64_t token, int64_t target_tick);

	// 只读查询
	godot::Dictionary ship_info(int64_t ship_id);
	// 批量/稠密只读：按输入顺序对齐（缺失 ID 返回 loc=0/layer=4）；按井物理层名册（max_layer=2 时 L3 井为空）。
	godot::Dictionary ships_dense(const godot::PackedInt64Array &ship_ids);
	// 商船每 tick 同步专用精简稠密读：loc/x/y/vx/vy/arrive_tick/trajectory_end_tick（7 个 Packed 数组）。
	godot::Dictionary ships_motion_dense(const godot::PackedInt64Array &ship_ids);
	godot::Dictionary well_ships_dense(int64_t well_id, int64_t max_layer = 3);
	godot::Dictionary active_well_org_pairs();
	godot::Dictionary person_info(int64_t person_id);
	godot::Dictionary well_info(int64_t well_id);
	godot::Dictionary station_info(int64_t station_id);

	// 快照
	godot::Dictionary snapshot();
	bool restore(const godot::Dictionary &data);
};
