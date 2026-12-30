#include "godot/world/native_world_simulation.h"

#include <godot_cpp/core/class_db.hpp>

#include <cmath>
#include <string>

using namespace godot;

namespace {

world::Id to_id(int64_t value) {
	return value > 0 ? static_cast<world::Id>(value) : 0;
}

uint64_t to_token(int64_t value) {
	return value > 0 ? static_cast<uint64_t>(value) : 0;
}

int64_t from_id(world::Id value) {
	return static_cast<int64_t>(value);
}

bool get_int(const Dictionary &dict, const char *key, int64_t &out) {
	const Variant value = dict.get(key, Variant());
	if (value.get_type() != Variant::INT) {
		return false;
	}
	out = static_cast<int64_t>(value);
	return true;
}

bool opt_int(const Dictionary &dict, const char *key, int64_t &out) {
	return !dict.has(key) || get_int(dict, key, out);
}

bool get_num(const Dictionary &dict, const char *key, double &out) {
	const Variant value = dict.get(key, Variant());
	if (value.get_type() == Variant::FLOAT) {
		out = static_cast<double>(value);
		return true;
	}
	if (value.get_type() == Variant::INT) {
		out = static_cast<double>(static_cast<int64_t>(value));
		return true;
	}
	return false;
}

bool opt_num(const Dictionary &dict, const char *key, double &out) {
	return !dict.has(key) || get_num(dict, key, out);
}

bool opt_bool(const Dictionary &dict, const char *key, bool &out) {
	if (!dict.has(key)) {
		return true;
	}
	const Variant value = dict.get(key, Variant());
	if (value.get_type() != Variant::BOOL) {
		return false;
	}
	out = static_cast<bool>(value);
	return true;
}

bool get_string(const Dictionary &dict, const char *key, String &out) {
	const Variant value = dict.get(key, Variant());
	if (value.get_type() != Variant::STRING && value.get_type() != Variant::STRING_NAME) {
		return false;
	}
	out = String(value);
	return true;
}

const char *notice_name(world::Notice kind) {
	switch (kind) {
	case world::Notice::LAYER_CHANGED:
		return "layer_changed";
	case world::Notice::SHIP_UNDOCKED:
		return "ship_undocked";
	case world::Notice::SHIP_DOCKED:
		return "ship_docked";
	case world::Notice::JUMP_STARTED:
		return "jump_started";
	case world::Notice::JUMP_ARRIVED:
		return "jump_arrived";
	case world::Notice::JUMP_SUSPENDED:
		return "jump_suspended";
	case world::Notice::ORDER_COMPLETED:
		return "order_completed";
	case world::Notice::ORDER_CANCELLED:
		return "order_cancelled";
	case world::Notice::ORDER_BLOCKED:
		return "order_blocked";
	case world::Notice::PERSON_ACTIVITY_ENDED:
		return "person_activity_ended";
	case world::Notice::STALE_EVENT_IGNORED:
		return "stale_event_ignored";
	case world::Notice::CACHE_RELEASED:
		return "cache_released";
	case world::Notice::SHIP_DESTROYED:
		return "ship_destroyed";
	default:
		return "none";
	}
}

const char *block_name(world::BlockCode code) {
	switch (code) {
	case world::BlockCode::NONE:
		return "none";
	case world::BlockCode::NO_PILOT:
		return "no_pilot";
	case world::BlockCode::CARGO_NOT_READY:
		return "cargo_not_ready";
	case world::BlockCode::STATION_CLOSED:
		return "station_closed";
	case world::BlockCode::NO_BERTH:
		return "no_berth";
	case world::BlockCode::NOT_IN_RANGE:
		return "not_in_range";
	case world::BlockCode::NO_ROUTE:
		return "no_route";
	case world::BlockCode::GATE_MISSING:
		return "gate_missing";
	case world::BlockCode::DEST_GONE:
		return "dest_gone";
	default:
		return "unknown";
	}
}

const char *location_name(world::LocationKind kind) {
	switch (kind) {
	case world::LocationKind::BERTH:
		return "berth";
	case world::LocationKind::FLYING:
		return "flying";
	case world::LocationKind::TRANSIT:
		return "transit";
	default:
		return "none";
	}
}

const char *person_kind_name(world::PersonKind kind) {
	switch (kind) {
	case world::PersonKind::ABOARD:
		return "aboard";
	case world::PersonKind::STATION:
		return "station";
	case world::PersonKind::WELL_ENTITY:
		return "well_entity";
	default:
		return "none";
	}
}

Dictionary profile_to_dict(const world::ShipProfile &p) {
	Dictionary d;
	d["org"] = from_id(p.org);
	d["cruise_speed"] = p.cruise_speed;
	d["sensor_range"] = p.sensor_range;
	d["weapon_reach"] = p.weapon_reach;
	d["collision_radius"] = p.collision_radius;
	d["shield_max"] = p.shield_max;
	d["shield"] = p.shield;
	d["shield_regen_per_sec"] = p.shield_regen_per_sec;
	d["shield_delay_steps"] = p.shield_delay_steps;
	d["heat_max"] = p.heat_max;
	d["heat"] = p.heat;
	d["heat_cool_per_sec"] = p.heat_cool_per_sec;
	d["jump_range_hops"] = p.jump_range_hops;
	d["cargo_ready"] = p.cargo_ready;
	return d;
}

Dictionary ship_to_dict(const world::ShipView &v) {
	Dictionary d;
	d["id"] = from_id(v.id);
	d["org"] = from_id(v.org);
	d["location"] = String(location_name(v.loc));
	d["layer"] = v.layer;
	d["station"] = from_id(v.station);
	d["berth"] = v.berth;
	d["well"] = from_id(v.well);
	d["x"] = v.x;
	d["y"] = v.y;
	d["vx"] = v.vx;
	d["vy"] = v.vy;
	d["from_well"] = from_id(v.from_well);
	d["to_well"] = from_id(v.to_well);
	d["from_gate"] = from_id(v.from_gate);
	d["to_gate"] = from_id(v.to_gate);
	d["depart_tick"] = v.depart_tick;
	d["arrive_tick"] = v.arrive_tick;
	d["transit_waiting"] = v.transit_waiting;
	d["transit_suspended"] = v.transit_suspended;
	d["arrival_hold_steps"] = v.arrival_hold_steps;
	d["pilot"] = from_id(v.pilot);
	d["order_id"] = from_id(v.order_id);
	d["order_phase"] = static_cast<int32_t>(v.order_phase);
	d["dest_station"] = from_id(v.dest_station);
	d["fallback_station"] = from_id(v.fallback_station);
	d["dest_well"] = from_id(v.dest_well);
	d["gate"] = from_id(v.gate);
	d["task_id"] = from_id(v.task_id);
	d["blocked"] = static_cast<int32_t>(v.blocked);
	d["blocked_name"] = String(block_name(v.blocked));
	d["blocked_tick"] = v.blocked_tick;
	d["location_version"] = v.location_version;
	d["order_version"] = v.order_version;
	d["action_seq"] = v.action_seq;
	d["trajectory_version"] = v.trajectory_version;
	d["trajectory_valid"] = v.trajectory_valid;
	d["trajectory_end_tick"] = v.trajectory_end_tick;
	d["profile"] = profile_to_dict(v.profile);
	return d;
}

Dictionary person_to_dict(const world::PersonView &v) {
	Dictionary d;
	d["id"] = from_id(v.id);
	d["kind"] = String(person_kind_name(v.kind));
	d["ship"] = from_id(v.ship);
	d["station"] = from_id(v.station);
	d["room"] = v.room;
	d["well"] = from_id(v.well);
	d["x"] = v.x;
	d["y"] = v.y;
	d["resolved"] = v.resolved;
	d["busy"] = v.busy;
	d["busy_until_tick"] = v.busy_until_tick;
	d["location_version"] = v.location_version;
	d["activity_version"] = v.activity_version;
	return d;
}

Array steps_to_array(const int64_t values[4]) {
	Array out;
	for (int i = 0; i < 4; ++i) {
		out.push_back(values[i]);
	}
	return out;
}

Dictionary report_to_dict(const world::StepReport &report, int32_t status, const String &error) {
	Dictionary d;
	d["status"] = status;
	d["error"] = error;
	if (status != 0) {
		return d;
	}
	d["from_tick"] = report.from_tick;
	d["to_tick"] = report.to_tick;
	const world::WorkStats &w = report.work;
	Dictionary work;
	work["steps"] = w.steps;
	work["dirty_wells"] = w.dirty_wells;
	work["predictions"] = w.predictions;
	work["incremental_predictions"] = w.incremental_predictions;
	work["pairs_examined"] = w.pairs_examined;
	work["events_processed"] = w.events_processed;
	work["events_stale"] = w.events_stale;
	work["layer_changes"] = w.layer_changes;
	work["wakes"] = w.wakes;
	work["undocks"] = w.undocks;
	work["docks"] = w.docks;
	work["jumps_started"] = w.jumps_started;
	work["jump_arrivals"] = w.jump_arrivals;
	work["person_wakes"] = w.person_wakes;
	work["cache_releases"] = w.cache_releases;
	work["order_blocks"] = w.order_blocks;
	work["well_steps"] = steps_to_array(w.well_steps);
	work["ship_steps"] = steps_to_array(w.ship_steps);
	d["work"] = work;
	Array changes;
	for (const world::LayerChange &c : report.layer_changes) {
		Dictionary item;
		item["well"] = from_id(c.well);
		item["from"] = c.from;
		item["to"] = c.to;
		item["reason"] = c.reason;
		changes.push_back(item);
	}
	d["layer_changes"] = changes;
	Array events;
	for (const world::WorldEvent &e : report.events) {
		Dictionary item;
		item["tick"] = e.tick;
		item["kind"] = String(notice_name(e.kind));
		item["well"] = from_id(e.well);
		item["ship"] = from_id(e.ship);
		item["station"] = from_id(e.station);
		item["person"] = from_id(e.person);
		item["gate"] = from_id(e.gate);
		item["other"] = from_id(e.other);
		item["order"] = from_id(e.order);
		item["value"] = e.value;
		item["value2"] = e.value2;
		item["amount"] = e.amount;
		events.push_back(item);
	}
	d["events"] = events;
	return d;
}

void fill_dense_base(Dictionary &out, const world::ShipDense *rows, int64_t count, bool include_profile) {
	PackedInt64Array ids;
	PackedInt64Array orgs;
	PackedInt32Array locs;
	PackedInt32Array layers;
	PackedInt64Array wells;
	PackedInt64Array stations;
	PackedFloat64Array xs;
	PackedFloat64Array ys;
	PackedFloat64Array vxs;
	PackedFloat64Array vys;
	PackedInt32Array order_phases;
	PackedInt64Array dest_stations;
	PackedInt64Array dest_wells;
	PackedInt64Array pilots;
	PackedInt64Array arrive_ticks;
	PackedInt64Array traj_end_ticks;
	PackedInt32Array traj_valids;
	ids.resize(count);
	orgs.resize(count);
	locs.resize(count);
	layers.resize(count);
	wells.resize(count);
	stations.resize(count);
	xs.resize(count);
	ys.resize(count);
	vxs.resize(count);
	vys.resize(count);
	order_phases.resize(count);
	dest_stations.resize(count);
	dest_wells.resize(count);
	pilots.resize(count);
	arrive_ticks.resize(count);
	traj_end_ticks.resize(count);
	traj_valids.resize(count);
	int64_t *p_ids = ids.ptrw();
	int64_t *p_orgs = orgs.ptrw();
	int32_t *p_locs = locs.ptrw();
	int32_t *p_layers = layers.ptrw();
	int64_t *p_wells = wells.ptrw();
	int64_t *p_stations = stations.ptrw();
	double *p_xs = xs.ptrw();
	double *p_ys = ys.ptrw();
	double *p_vxs = vxs.ptrw();
	double *p_vys = vys.ptrw();
	int32_t *p_order = order_phases.ptrw();
	int64_t *p_dest_st = dest_stations.ptrw();
	int64_t *p_dest_well = dest_wells.ptrw();
	int64_t *p_pilots = pilots.ptrw();
	int64_t *p_arrive = arrive_ticks.ptrw();
	int64_t *p_traj_end = traj_end_ticks.ptrw();
	int32_t *p_traj_valid = traj_valids.ptrw();
	for (int64_t i = 0; i < count; ++i) {
		const world::ShipDense &r = rows[i];
		p_ids[i] = from_id(r.id);
		p_orgs[i] = from_id(r.org);
		p_locs[i] = static_cast<int32_t>(r.loc);
		p_layers[i] = r.layer;
		p_wells[i] = from_id(r.well);
		p_stations[i] = from_id(r.station);
		p_xs[i] = r.x;
		p_ys[i] = r.y;
		p_vxs[i] = r.vx;
		p_vys[i] = r.vy;
		p_order[i] = static_cast<int32_t>(r.order_phase);
		p_dest_st[i] = from_id(r.dest_station);
		p_dest_well[i] = from_id(r.dest_well);
		p_pilots[i] = from_id(r.pilot);
		p_arrive[i] = r.arrive_tick;
		p_traj_end[i] = r.trajectory_end_tick;
		p_traj_valid[i] = r.trajectory_valid ? 1 : 0;
	}
	out["ids"] = ids;
	out["org"] = orgs;
	out["loc"] = locs;
	out["layer"] = layers;
	out["well"] = wells;
	out["station"] = stations;
	out["x"] = xs;
	out["y"] = ys;
	out["vx"] = vxs;
	out["vy"] = vys;
	out["order_phase"] = order_phases;
	out["dest_station"] = dest_stations;
	out["dest_well"] = dest_wells;
	out["pilot"] = pilots;
	out["arrive_tick"] = arrive_ticks;
	out["trajectory_end_tick"] = traj_end_ticks;
	out["trajectory_valid"] = traj_valids;
	if (!include_profile) {
		return;
	}
	PackedFloat64Array cruise;
	PackedFloat64Array sensor;
	PackedFloat64Array reach;
	PackedFloat64Array radius;
	PackedFloat64Array shield_max;
	PackedFloat64Array shield;
	PackedFloat64Array heat_max;
	PackedFloat64Array heat;
	PackedInt32Array cargo_ready;
	cruise.resize(count);
	sensor.resize(count);
	reach.resize(count);
	radius.resize(count);
	shield_max.resize(count);
	shield.resize(count);
	heat_max.resize(count);
	heat.resize(count);
	cargo_ready.resize(count);
	double *p_cruise = cruise.ptrw();
	double *p_sensor = sensor.ptrw();
	double *p_reach = reach.ptrw();
	double *p_radius = radius.ptrw();
	double *p_smax = shield_max.ptrw();
	double *p_shield = shield.ptrw();
	double *p_hmax = heat_max.ptrw();
	double *p_heat = heat.ptrw();
	int32_t *p_cargo = cargo_ready.ptrw();
	for (int64_t i = 0; i < count; ++i) {
		const world::ShipDense &r = rows[i];
		p_cruise[i] = r.cruise_speed;
		p_sensor[i] = r.sensor_range;
		p_reach[i] = r.weapon_reach;
		p_radius[i] = r.collision_radius;
		p_smax[i] = r.shield_max;
		p_shield[i] = r.shield;
		p_hmax[i] = r.heat_max;
		p_heat[i] = r.heat;
		p_cargo[i] = r.cargo_ready ? 1 : 0;
	}
	out["cruise_speed"] = cruise;
	out["sensor_range"] = sensor;
	out["weapon_reach"] = reach;
	out["collision_radius"] = radius;
	out["shield_max"] = shield_max;
	out["shield"] = shield;
	out["heat_max"] = heat_max;
	out["heat"] = heat;
	out["cargo_ready"] = cargo_ready;
}

} // namespace

void NativeWorldSimulation::sync_from_core() {
	_error = String(_core.last_error());
	_status = static_cast<int32_t>(_core.last_status());
}

int32_t NativeWorldSimulation::fail_local(int32_t status, const char *error) {
	_status = status;
	_error = String(error);
	return status;
}

void NativeWorldSimulation::_bind_methods() {
	ClassDB::bind_method(D_METHOD("configure", "seed", "options"), &NativeWorldSimulation::configure, Dictionary());
	ClassDB::bind_method(D_METHOD("acquire_writer", "writer_id"), &NativeWorldSimulation::acquire_writer);
	ClassDB::bind_method(D_METHOD("release_writer", "token"), &NativeWorldSimulation::release_writer);
	ClassDB::bind_method(D_METHOD("holds_writer", "token"), &NativeWorldSimulation::holds_writer);
	ClassDB::bind_method(D_METHOD("now"), &NativeWorldSimulation::now);
	ClassDB::bind_method(D_METHOD("get_last_error"), &NativeWorldSimulation::get_last_error);
	ClassDB::bind_method(D_METHOD("get_last_status"), &NativeWorldSimulation::get_last_status);

	ClassDB::bind_method(D_METHOD("add_well", "token", "well_id"), &NativeWorldSimulation::add_well);
	ClassDB::bind_method(D_METHOD("add_station", "token", "def"), &NativeWorldSimulation::add_station);
	ClassDB::bind_method(D_METHOD("set_station_open", "token", "station_id", "open"),
						 &NativeWorldSimulation::set_station_open);
	ClassDB::bind_method(D_METHOD("add_gate", "token", "def"), &NativeWorldSimulation::add_gate);
	ClassDB::bind_method(D_METHOD("add_gate_link", "token", "def"), &NativeWorldSimulation::add_gate_link);
	ClassDB::bind_method(D_METHOD("remove_gate", "token", "gate_id"), &NativeWorldSimulation::remove_gate);
	ClassDB::bind_method(D_METHOD("add_obstacle", "token", "obstacle_id", "well_id", "x", "y", "radius"),
						 &NativeWorldSimulation::add_obstacle);

	ClassDB::bind_method(D_METHOD("register_ship", "token", "init"), &NativeWorldSimulation::register_ship);
	ClassDB::bind_method(D_METHOD("update_ship_profile", "token", "ship_id", "fields"),
						 &NativeWorldSimulation::update_ship_profile);
	ClassDB::bind_method(D_METHOD("destroy_ship", "token", "ship_id"), &NativeWorldSimulation::destroy_ship);
	ClassDB::bind_method(D_METHOD("set_trajectory", "token", "ship_id", "vx", "vy", "end_tick"),
						 &NativeWorldSimulation::set_trajectory, int64_t(-1));
	ClassDB::bind_method(D_METHOD("set_trajectory_to", "token", "ship_id", "x", "y", "speed"),
						 &NativeWorldSimulation::set_trajectory_to);
	ClassDB::bind_method(D_METHOD("set_ship_pose", "token", "ship_id", "x", "y", "vx", "vy"),
						 &NativeWorldSimulation::set_ship_pose);
	ClassDB::bind_method(D_METHOD("set_ship_poses_batch", "token", "ship_ids", "xs", "ys", "vxs", "vys"),
						 &NativeWorldSimulation::set_ship_poses_batch);
	ClassDB::bind_method(D_METHOD("apply_ship_damage", "token", "ship_id", "shield_damage", "heat_gain"),
						 &NativeWorldSimulation::apply_ship_damage);
	ClassDB::bind_method(D_METHOD("next_random", "token", "ship_id", "purpose"), &NativeWorldSimulation::next_random);

	ClassDB::bind_method(D_METHOD("register_person", "token", "person_id"), &NativeWorldSimulation::register_person);
	ClassDB::bind_method(D_METHOD("place_person_aboard", "token", "person_id", "ship_id", "as_pilot"),
						 &NativeWorldSimulation::place_person_aboard, false);
	ClassDB::bind_method(
		D_METHOD("place_person_station", "token", "person_id", "station_id", "room", "busy_until_tick"),
		&NativeWorldSimulation::place_person_station, int64_t(0), int64_t(0));
	ClassDB::bind_method(D_METHOD("place_person_well", "token", "person_id", "well_id", "x", "y"),
						 &NativeWorldSimulation::place_person_well);
	ClassDB::bind_method(D_METHOD("person_go_rest", "token", "person_id", "station_id", "room", "until_tick"),
						 &NativeWorldSimulation::person_go_rest);
	ClassDB::bind_method(D_METHOD("recall_person", "token", "person_id", "ship_id", "as_pilot"),
						 &NativeWorldSimulation::recall_person, false);
	ClassDB::bind_method(D_METHOD("set_space_player", "token", "well_id", "player_id", "present"),
						 &NativeWorldSimulation::set_space_player);
	ClassDB::bind_method(D_METHOD("set_hostility", "token", "org_a", "org_b", "hostile"),
						 &NativeWorldSimulation::set_hostility);
	ClassDB::bind_method(D_METHOD("set_well_danger", "token", "well_id", "danger"),
						 &NativeWorldSimulation::set_well_danger);
	ClassDB::bind_method(D_METHOD("is_hostile", "org_a", "org_b"), &NativeWorldSimulation::is_hostile);
	ClassDB::bind_method(D_METHOD("hostile_pairs"), &NativeWorldSimulation::hostile_pairs);

	ClassDB::bind_method(
		D_METHOD("order_move_to_station", "token", "ship_id", "station_id", "task_id", "fallback_station"),
		&NativeWorldSimulation::order_move_to_station, int64_t(0), int64_t(0));
	ClassDB::bind_method(D_METHOD("order_undock", "token", "ship_id", "task_id"), &NativeWorldSimulation::order_undock,
						 int64_t(0));
	ClassDB::bind_method(D_METHOD("order_dock", "token", "ship_id", "station_id", "task_id", "fallback_station"),
						 &NativeWorldSimulation::order_dock, int64_t(0), int64_t(0));
	ClassDB::bind_method(D_METHOD("cancel_order", "token", "ship_id"), &NativeWorldSimulation::cancel_order);
	ClassDB::bind_method(D_METHOD("resolve_transit", "token", "ship_id", "well_id", "gate_id"),
						 &NativeWorldSimulation::resolve_transit);
	ClassDB::bind_method(D_METHOD("pending_event_count"), &NativeWorldSimulation::pending_event_count);
	ClassDB::bind_method(D_METHOD("advance", "token", "target_tick"), &NativeWorldSimulation::advance);

	ClassDB::bind_method(D_METHOD("ship_info", "ship_id"), &NativeWorldSimulation::ship_info);
	ClassDB::bind_method(D_METHOD("ships_dense", "ship_ids"), &NativeWorldSimulation::ships_dense);
	ClassDB::bind_method(D_METHOD("ships_motion_dense", "ship_ids"), &NativeWorldSimulation::ships_motion_dense);
	ClassDB::bind_method(D_METHOD("well_ships_dense", "well_id", "max_layer"), &NativeWorldSimulation::well_ships_dense,
						 int64_t(3));
	ClassDB::bind_method(D_METHOD("active_well_org_pairs"), &NativeWorldSimulation::active_well_org_pairs);
	ClassDB::bind_method(D_METHOD("person_info", "person_id"), &NativeWorldSimulation::person_info);
	ClassDB::bind_method(D_METHOD("well_info", "well_id"), &NativeWorldSimulation::well_info);
	ClassDB::bind_method(D_METHOD("station_info", "station_id"), &NativeWorldSimulation::station_info);
	ClassDB::bind_method(D_METHOD("snapshot"), &NativeWorldSimulation::snapshot);
	ClassDB::bind_method(D_METHOD("restore", "data"), &NativeWorldSimulation::restore);
}

void NativeWorldSimulation::apply_options(const Dictionary &options, world::Options &opt, int32_t &status,
										  String &error) {
	status = 0;
	error = "ok";
	int64_t i = 0;
	double d = 0.0;
	if (options.has("l1_retain_steps")) {
		if (!get_int(options, "l1_retain_steps", i)) {
			status = 1;
			error = "invalid_options.l1_retain_steps";
			return;
		}
		opt.l1_retain_steps = i;
	}
	if (options.has("l2_safe_steps")) {
		if (!get_int(options, "l2_safe_steps", i) || i < 0 || i > 1000000000LL) {
			status = 1;
			error = "invalid_options.l2_safe_steps";
			return;
		}
		opt.l2_safe_steps = static_cast<int32_t>(i);
	}
	if (options.has("idle_cache_steps")) {
		if (!get_int(options, "idle_cache_steps", i)) {
			status = 1;
			error = "invalid_options.idle_cache_steps";
			return;
		}
		opt.idle_cache_steps = i;
	}
	if (options.has("contact_horizon_steps")) {
		if (!get_int(options, "contact_horizon_steps", i)) {
			status = 1;
			error = "invalid_options.contact_horizon_steps";
			return;
		}
		opt.contact_horizon_steps = i;
	}
	if (options.has("collision_horizon_steps")) {
		if (!get_int(options, "collision_horizon_steps", i)) {
			status = 1;
			error = "invalid_options.collision_horizon_steps";
			return;
		}
		opt.collision_horizon_steps = i;
	}
	if (options.has("wake_lead_steps")) {
		if (!get_int(options, "wake_lead_steps", i) || i < 0 || i > 1000000) {
			status = 1;
			error = "invalid_options.wake_lead_steps";
			return;
		}
		opt.wake_lead_steps = static_cast<int32_t>(i);
	}
	if (options.has("jump_steps")) {
		if (!get_int(options, "jump_steps", i)) {
			status = 1;
			error = "invalid_options.jump_steps";
			return;
		}
		opt.jump_steps = i;
	}
	if (options.has("exit_capacity")) {
		if (!get_int(options, "exit_capacity", i) || i < 1 || i > 1000000) {
			status = 1;
			error = "invalid_options.exit_capacity";
			return;
		}
		opt.exit_capacity = static_cast<int32_t>(i);
	}
	if (options.has("dock_radius_default")) {
		if (!get_num(options, "dock_radius_default", d)) {
			status = 1;
			error = "invalid_options.dock_radius_default";
			return;
		}
		opt.dock_radius_default = d;
	}
	if (options.has("collision_margin")) {
		if (!get_num(options, "collision_margin", d)) {
			status = 1;
			error = "invalid_options.collision_margin";
			return;
		}
		opt.collision_margin = d;
	}
	if (options.has("default_cruise_speed")) {
		if (!get_num(options, "default_cruise_speed", d)) {
			status = 1;
			error = "invalid_options.default_cruise_speed";
			return;
		}
		opt.default_cruise_speed = d;
	}
}

bool NativeWorldSimulation::configure(int64_t seed, const Dictionary &options) {
	world::Options opt;
	int32_t status = 0;
	String error;
	apply_options(options, opt, status, error);
	if (status != 0) {
		_status = status;
		_error = error;
		return false;
	}
	int64_t initial_tick = 0;
	if (!opt_int(options, "initial_tick", initial_tick)) {
		_status = static_cast<int32_t>(world::Status::INVALID_ARGUMENT);
		_error = "invalid_initial_tick";
		return false;
	}
	const bool ok = _core.configure(static_cast<uint64_t>(seed), opt, initial_tick);
	sync_from_core();
	return ok;
}

int64_t NativeWorldSimulation::acquire_writer(int64_t writer_id) {
	const uint64_t token = _core.acquire_writer(writer_id > 0 ? static_cast<uint64_t>(writer_id) : 0);
	sync_from_core();
	return static_cast<int64_t>(token);
}

bool NativeWorldSimulation::release_writer(int64_t token) {
	const bool ok = _core.release_writer(to_token(token));
	sync_from_core();
	return ok;
}

bool NativeWorldSimulation::holds_writer(int64_t token) const {
	return _core.holds_writer(to_token(token));
}

int64_t NativeWorldSimulation::now() const {
	return _core.now();
}

String NativeWorldSimulation::get_last_error() const {
	return _error;
}

int32_t NativeWorldSimulation::get_last_status() const {
	return _status;
}

int32_t NativeWorldSimulation::add_well(int64_t token, int64_t well_id) {
	_core.add_well(to_token(token), to_id(well_id));
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::add_station(int64_t token, const Dictionary &def) {
	world::StationDef st;
	int64_t i = 0;
	double d = 0.0;
	bool b = true;
	if (!get_int(def, "id", i)) {
		return fail_local(1, "invalid_station.id");
	}
	st.id = to_id(i);
	if (!get_int(def, "well", i)) {
		return fail_local(1, "invalid_station.well");
	}
	st.well = to_id(i);
	if (!get_int(def, "org", i)) {
		return fail_local(1, "invalid_station.org");
	}
	st.org = to_id(i);
	if (!get_num(def, "x", d)) {
		return fail_local(1, "invalid_station.x");
	}
	st.x = d;
	if (!get_num(def, "y", d)) {
		return fail_local(1, "invalid_station.y");
	}
	st.y = d;
	d = 0.0;
	if (!opt_num(def, "sensor_range", d) || d < 0.0) {
		return fail_local(1, "invalid_station.sensor_range");
	}
	st.sensor_range = d;
	d = 0.0;
	if (!opt_num(def, "weapon_range", d) || d < 0.0) {
		return fail_local(1, "invalid_station.weapon_range");
	}
	st.weapon_range = d;
	d = 40.0;
	if (!opt_num(def, "hull_radius", d) || d < 0.0) {
		return fail_local(1, "invalid_station.hull_radius");
	}
	st.hull_radius = d;
	d = 0.0;
	if (!opt_num(def, "dock_radius", d) || d < 0.0) {
		return fail_local(1, "invalid_station.dock_radius");
	}
	st.dock_radius = d;
	d = 0.0;
	if (!opt_num(def, "exit_offset_x", d)) {
		return fail_local(1, "invalid_station.exit_offset_x");
	}
	st.exit_offset_x = d;
	d = 0.0;
	if (!opt_num(def, "exit_offset_y", d)) {
		return fail_local(1, "invalid_station.exit_offset_y");
	}
	st.exit_offset_y = d;
	i = 4;
	if (!opt_int(def, "berth_capacity", i) || i < 0 || i > 100000) {
		return fail_local(1, "invalid_station.berth_capacity");
	}
	st.berth_capacity = static_cast<int32_t>(i);
	b = true;
	if (!opt_bool(def, "open", b)) {
		return fail_local(1, "invalid_station.open");
	}
	st.open = b;
	_core.add_station(to_token(token), st);
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::set_station_open(int64_t token, int64_t station_id, bool open) {
	_core.set_station_open(to_token(token), to_id(station_id), open);
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::add_gate(int64_t token, const Dictionary &def) {
	world::GateDef gate;
	int64_t i = 0;
	double d = 0.0;
	if (!get_int(def, "id", i)) {
		return fail_local(1, "invalid_gate.id");
	}
	gate.id = to_id(i);
	if (!get_int(def, "well", i)) {
		return fail_local(1, "invalid_gate.well");
	}
	gate.well = to_id(i);
	if (!get_num(def, "x", d)) {
		return fail_local(1, "invalid_gate.x");
	}
	gate.x = d;
	if (!get_num(def, "y", d)) {
		return fail_local(1, "invalid_gate.y");
	}
	gate.y = d;
	d = 100.0;
	if (!opt_num(def, "radius", d)) {
		return fail_local(1, "invalid_gate.radius");
	}
	gate.radius = d;
	_core.add_gate(to_token(token), gate);
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::add_gate_link(int64_t token, const Dictionary &def) {
	world::GateLinkDef link;
	int64_t i = 0;
	if (!get_int(def, "gate", i)) {
		return fail_local(1, "invalid_link.gate");
	}
	link.gate = to_id(i);
	if (!get_int(def, "dest_well", i)) {
		return fail_local(1, "invalid_link.dest_well");
	}
	link.dest_well = to_id(i);
	if (!get_int(def, "dest_gate", i)) {
		return fail_local(1, "invalid_link.dest_gate");
	}
	link.dest_gate = to_id(i);
	i = 0;
	if (!opt_int(def, "jump_steps", i)) {
		return fail_local(1, "invalid_link.jump_steps");
	}
	link.jump_steps = i;
	i = 0;
	if (!opt_int(def, "fallback_well", i)) {
		return fail_local(1, "invalid_link.fallback_well");
	}
	link.fallback_well = to_id(i);
	i = 0;
	if (!opt_int(def, "fallback_gate", i)) {
		return fail_local(1, "invalid_link.fallback_gate");
	}
	link.fallback_gate = to_id(i);
	_core.add_gate_link(to_token(token), link);
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::remove_gate(int64_t token, int64_t gate_id) {
	_core.remove_gate(to_token(token), to_id(gate_id));
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::add_obstacle(int64_t token, int64_t obstacle_id, int64_t well_id, double x, double y,
											double radius) {
	_core.add_obstacle(to_token(token), to_id(obstacle_id), to_id(well_id), x, y, radius);
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::register_ship(int64_t token, const Dictionary &init) {
	world::ShipInit ship;
	int64_t i = 0;
	double d = 0.0;
	bool b = true;
	if (!get_int(init, "id", i)) {
		return fail_local(1, "invalid_ship.id");
	}
	ship.id = to_id(i);
	world::ShipProfile profile;
	profile.org = 0;
	bool has_shield = false;
	if (init.has("profile")) {
		const Variant raw = init.get("profile", Variant());
		if (raw.get_type() != Variant::DICTIONARY) {
			return fail_local(1, "invalid_ship.profile");
		}
		const Dictionary pd = raw;
		profile.org = 0;
		i = 0;
		if (!opt_int(pd, "org", i)) {
			return fail_local(1, "invalid_profile.org");
		}
		profile.org = to_id(i);
		d = 120.0;
		if (!opt_num(pd, "cruise_speed", d)) {
			return fail_local(1, "invalid_profile.cruise_speed");
		}
		profile.cruise_speed = d;
		d = 600.0;
		if (!opt_num(pd, "sensor_range", d)) {
			return fail_local(1, "invalid_profile.sensor_range");
		}
		profile.sensor_range = d;
		d = 0.0;
		if (!opt_num(pd, "weapon_reach", d)) {
			return fail_local(1, "invalid_profile.weapon_reach");
		}
		profile.weapon_reach = d;
		d = 16.0;
		if (!opt_num(pd, "collision_radius", d)) {
			return fail_local(1, "invalid_profile.collision_radius");
		}
		profile.collision_radius = d;
		d = 0.0;
		if (!opt_num(pd, "shield_max", d)) {
			return fail_local(1, "invalid_profile.shield_max");
		}
		profile.shield_max = d;
		if (pd.has("shield")) {
			if (!get_num(pd, "shield", d)) {
				return fail_local(1, "invalid_profile.shield");
			}
			profile.shield = d;
			has_shield = true;
		}
		d = 0.0;
		if (!opt_num(pd, "shield_regen_per_sec", d)) {
			return fail_local(1, "invalid_profile.shield_regen_per_sec");
		}
		profile.shield_regen_per_sec = d;
		i = 0;
		if (!opt_int(pd, "shield_delay_steps", i)) {
			return fail_local(1, "invalid_profile.shield_delay_steps");
		}
		profile.shield_delay_steps = i;
		d = 100.0;
		if (!opt_num(pd, "heat_max", d)) {
			return fail_local(1, "invalid_profile.heat_max");
		}
		profile.heat_max = d;
		d = 0.0;
		if (!opt_num(pd, "heat", d)) {
			return fail_local(1, "invalid_profile.heat");
		}
		profile.heat = d;
		d = 0.0;
		if (!opt_num(pd, "heat_cool_per_sec", d)) {
			return fail_local(1, "invalid_profile.heat_cool_per_sec");
		}
		profile.heat_cool_per_sec = d;
		i = 1;
		if (!opt_int(pd, "jump_range_hops", i)) {
			return fail_local(1, "invalid_profile.jump_range_hops");
		}
		profile.jump_range_hops = static_cast<int32_t>(i);
		b = true;
		if (!opt_bool(pd, "cargo_ready", b)) {
			return fail_local(1, "invalid_profile.cargo_ready");
		}
		profile.cargo_ready = b;
	}
	if (init.has("org")) {
		if (!get_int(init, "org", i)) {
			return fail_local(1, "invalid_ship.org");
		}
		profile.org = to_id(i);
	}
	if (!has_shield && profile.shield_max > 0.0) {
		profile.shield = profile.shield_max;
	}
	ship.org = profile.org;
	ship.profile = profile;
	String location;
	if (!get_string(init, "location", location)) {
		return fail_local(1, "invalid_ship.location");
	}
	if (location == "berth") {
		ship.loc = world::LocationKind::BERTH;
		if (!get_int(init, "station", i)) {
			return fail_local(1, "invalid_ship.station");
		}
		ship.station = to_id(i);
		i = -1;
		if (!opt_int(init, "berth", i)) {
			return fail_local(1, "invalid_ship.berth");
		}
		if (i < -1 || i > 100000) {
			return fail_local(1, "invalid_ship.berth");
		}
		ship.berth = static_cast<int32_t>(i);
	} else if (location == "flying") {
		ship.loc = world::LocationKind::FLYING;
		if (!get_int(init, "well", i)) {
			return fail_local(1, "invalid_ship.well");
		}
		ship.well = to_id(i);
		if (!get_num(init, "x", d)) {
			return fail_local(1, "invalid_ship.x");
		}
		ship.x = d;
		if (!get_num(init, "y", d)) {
			return fail_local(1, "invalid_ship.y");
		}
		ship.y = d;
		d = 0.0;
		if (!opt_num(init, "vx", d)) {
			return fail_local(1, "invalid_ship.vx");
		}
		ship.vx = d;
		d = 0.0;
		if (!opt_num(init, "vy", d)) {
			return fail_local(1, "invalid_ship.vy");
		}
		ship.vy = d;
	} else if (location == "transit") {
		ship.loc = world::LocationKind::TRANSIT;
		if (!get_int(init, "from_well", i)) {
			return fail_local(1, "invalid_ship.from_well");
		}
		ship.from_well = to_id(i);
		if (!get_int(init, "to_well", i)) {
			return fail_local(1, "invalid_ship.to_well");
		}
		ship.to_well = to_id(i);
		if (!get_int(init, "from_gate", i)) {
			return fail_local(1, "invalid_ship.from_gate");
		}
		ship.from_gate = to_id(i);
		if (!get_int(init, "to_gate", i)) {
			return fail_local(1, "invalid_ship.to_gate");
		}
		ship.to_gate = to_id(i);
		i = 0;
		if (!opt_int(init, "depart_tick", i)) {
			return fail_local(1, "invalid_ship.depart_tick");
		}
		ship.depart_tick = i;
		if (!get_int(init, "arrive_tick", i)) {
			return fail_local(1, "invalid_ship.arrive_tick");
		}
		ship.arrive_tick = i;
	} else {
		return fail_local(1, "invalid_ship.location_value");
	}
	_core.register_ship(to_token(token), ship);
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::update_ship_profile(int64_t token, int64_t ship_id, const Dictionary &fields) {
	world::ShipView view;
	if (!_core.get_ship(to_id(ship_id), view)) {
		return fail_local(2, "ship_not_found");
	}
	world::ShipProfile p = view.profile;
	int64_t i = 0;
	double d = 0.0;
	bool b = true;
	if (fields.has("org")) {
		if (!get_int(fields, "org", i)) {
			return fail_local(1, "invalid_profile.org");
		}
		p.org = to_id(i);
	}
	if (fields.has("cruise_speed")) {
		if (!get_num(fields, "cruise_speed", d)) {
			return fail_local(1, "invalid_profile.cruise_speed");
		}
		p.cruise_speed = d;
	}
	if (fields.has("sensor_range")) {
		if (!get_num(fields, "sensor_range", d)) {
			return fail_local(1, "invalid_profile.sensor_range");
		}
		p.sensor_range = d;
	}
	if (fields.has("weapon_reach")) {
		if (!get_num(fields, "weapon_reach", d)) {
			return fail_local(1, "invalid_profile.weapon_reach");
		}
		p.weapon_reach = d;
	}
	if (fields.has("collision_radius")) {
		if (!get_num(fields, "collision_radius", d)) {
			return fail_local(1, "invalid_profile.collision_radius");
		}
		p.collision_radius = d;
	}
	if (fields.has("shield_max")) {
		if (!get_num(fields, "shield_max", d)) {
			return fail_local(1, "invalid_profile.shield_max");
		}
		p.shield_max = d;
	}
	if (fields.has("shield_regen_per_sec")) {
		if (!get_num(fields, "shield_regen_per_sec", d)) {
			return fail_local(1, "invalid_profile.shield_regen_per_sec");
		}
		p.shield_regen_per_sec = d;
	}
	if (fields.has("shield_delay_steps")) {
		if (!get_int(fields, "shield_delay_steps", i)) {
			return fail_local(1, "invalid_profile.shield_delay_steps");
		}
		p.shield_delay_steps = i;
	}
	if (fields.has("heat_max")) {
		if (!get_num(fields, "heat_max", d)) {
			return fail_local(1, "invalid_profile.heat_max");
		}
		p.heat_max = d;
	}
	if (fields.has("heat_cool_per_sec")) {
		if (!get_num(fields, "heat_cool_per_sec", d)) {
			return fail_local(1, "invalid_profile.heat_cool_per_sec");
		}
		p.heat_cool_per_sec = d;
	}
	if (fields.has("jump_range_hops")) {
		if (!get_int(fields, "jump_range_hops", i)) {
			return fail_local(1, "invalid_profile.jump_range_hops");
		}
		p.jump_range_hops = static_cast<int32_t>(i);
	}
	if (fields.has("cargo_ready")) {
		if (!opt_bool(fields, "cargo_ready", b)) {
			return fail_local(1, "invalid_profile.cargo_ready");
		}
		p.cargo_ready = b;
	}
	// 当前盾/热由核心保留并按新上限截断；这里避免旧值触发 profile 自身上限校验。
	if (p.shield_max >= 0.0) {
		p.shield = std::min(p.shield, p.shield_max);
	}
	if (p.heat_max >= 0.0) {
		p.heat = std::min(p.heat, p.heat_max);
	}
	_core.update_ship_profile(to_token(token), to_id(ship_id), p);
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::destroy_ship(int64_t token, int64_t ship_id) {
	_core.destroy_ship(to_token(token), to_id(ship_id));
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::set_trajectory(int64_t token, int64_t ship_id, double vx, double vy, int64_t end_tick) {
	_core.set_trajectory(to_token(token), to_id(ship_id), vx, vy, end_tick);
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::set_trajectory_to(int64_t token, int64_t ship_id, double x, double y, double speed) {
	_core.set_trajectory_to(to_token(token), to_id(ship_id), x, y, speed);
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::set_ship_pose(int64_t token, int64_t ship_id, double x, double y, double vx, double vy) {
	_core.set_ship_pose(to_token(token), to_id(ship_id), x, y, vx, vy);
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::set_ship_poses_batch(int64_t token, const PackedInt64Array &ship_ids,
													const PackedFloat64Array &xs, const PackedFloat64Array &ys,
													const PackedFloat64Array &vxs, const PackedFloat64Array &vys) {
	const int64_t count = ship_ids.size();
	if (xs.size() != count || ys.size() != count || vxs.size() != count || vys.size() != count) {
		return fail_local(1, "invalid_ship_poses");
	}
	if (count == 0) {
		_core.set_ship_poses_batch(to_token(token), nullptr, nullptr, nullptr, nullptr, nullptr, 0);
		sync_from_core();
		return _status;
	}
	const int64_t *p_ids = ship_ids.ptr();
	const double *p_xs = xs.ptr();
	const double *p_ys = ys.ptr();
	const double *p_vxs = vxs.ptr();
	const double *p_vys = vys.ptr();
	std::vector<world::Id> ids;
	ids.resize(static_cast<size_t>(count));
	for (int64_t i = 0; i < count; ++i) {
		ids[static_cast<size_t>(i)] = to_id(p_ids[i]);
	}
	_core.set_ship_poses_batch(to_token(token), ids.data(), p_xs, p_ys, p_vxs, p_vys, static_cast<size_t>(count));
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::apply_ship_damage(int64_t token, int64_t ship_id, double shield_damage,
												 double heat_gain) {
	_core.apply_ship_damage(to_token(token), to_id(ship_id), shield_damage, heat_gain);
	sync_from_core();
	return _status;
}

double NativeWorldSimulation::next_random(int64_t token, int64_t ship_id, int64_t purpose) {
	if (purpose < 0 || purpose > 0xFFFFFFFFLL) {
		fail_local(1, "invalid_purpose");
		return -1.0;
	}
	double out = 0.0;
	_core.next_random(to_token(token), to_id(ship_id), static_cast<uint32_t>(purpose), out);
	sync_from_core();
	return _status == 0 ? out : -1.0;
}

int32_t NativeWorldSimulation::register_person(int64_t token, int64_t person_id) {
	_core.register_person(to_token(token), to_id(person_id));
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::place_person_aboard(int64_t token, int64_t person_id, int64_t ship_id, bool as_pilot) {
	_core.place_person_aboard(to_token(token), to_id(person_id), to_id(ship_id), as_pilot);
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::place_person_station(int64_t token, int64_t person_id, int64_t station_id, int64_t room,
													int64_t busy_until_tick) {
	if (room < 0 || room > 1000000) {
		return fail_local(1, "invalid_room");
	}
	_core.place_person_station(to_token(token), to_id(person_id), to_id(station_id), static_cast<int32_t>(room),
							   busy_until_tick);
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::place_person_well(int64_t token, int64_t person_id, int64_t well_id, double x,
												 double y) {
	_core.place_person_well(to_token(token), to_id(person_id), to_id(well_id), x, y);
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::person_go_rest(int64_t token, int64_t person_id, int64_t station_id, int64_t room,
											  int64_t until_tick) {
	if (room < 0 || room > 1000000) {
		return fail_local(1, "invalid_room");
	}
	_core.person_go_rest(to_token(token), to_id(person_id), to_id(station_id), static_cast<int32_t>(room), until_tick);
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::recall_person(int64_t token, int64_t person_id, int64_t ship_id, bool as_pilot) {
	_core.recall_person(to_token(token), to_id(person_id), to_id(ship_id), as_pilot);
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::set_space_player(int64_t token, int64_t well_id, int64_t player_id, bool present) {
	_core.set_space_player(to_token(token), to_id(well_id), to_id(player_id), present);
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::set_hostility(int64_t token, int64_t org_a, int64_t org_b, bool hostile) {
	_core.set_hostility(to_token(token), to_id(org_a), to_id(org_b), hostile);
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::set_well_danger(int64_t token, int64_t well_id, bool danger) {
	_core.set_well_danger(to_token(token), to_id(well_id), danger);
	sync_from_core();
	return _status;
}

bool NativeWorldSimulation::is_hostile(int64_t org_a, int64_t org_b) const {
	return _core.is_hostile(to_id(org_a), to_id(org_b));
}

PackedInt64Array NativeWorldSimulation::hostile_pairs() const {
	// 相邻两个 ID 为一对，按原生集合顺序返回，不依赖快照文本格式。
	PackedInt64Array ids;
	for (const auto &pair : _core.hostile_pairs()) {
		ids.push_back(from_id(pair.first));
		ids.push_back(from_id(pair.second));
	}
	return ids;
}

int32_t NativeWorldSimulation::order_move_to_station(int64_t token, int64_t ship_id, int64_t station_id,
													 int64_t task_id, int64_t fallback_station) {
	_core.order_move_to_station(to_token(token), to_id(ship_id), to_id(station_id), to_id(task_id),
								to_id(fallback_station));
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::order_undock(int64_t token, int64_t ship_id, int64_t task_id) {
	_core.order_undock(to_token(token), to_id(ship_id), to_id(task_id));
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::order_dock(int64_t token, int64_t ship_id, int64_t station_id, int64_t task_id,
										  int64_t fallback_station) {
	_core.order_dock(to_token(token), to_id(ship_id), to_id(station_id), to_id(task_id), to_id(fallback_station));
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::cancel_order(int64_t token, int64_t ship_id) {
	_core.cancel_order(to_token(token), to_id(ship_id));
	sync_from_core();
	return _status;
}

int32_t NativeWorldSimulation::resolve_transit(int64_t token, int64_t ship_id, int64_t well_id, int64_t gate_id) {
	_core.resolve_transit(to_token(token), to_id(ship_id), to_id(well_id), to_id(gate_id));
	sync_from_core();
	return _status;
}

int64_t NativeWorldSimulation::pending_event_count() const {
	return _core.pending_event_count();
}

Dictionary NativeWorldSimulation::advance(int64_t token, int64_t target_tick) {
	_core.advance(to_token(token), target_tick);
	sync_from_core();
	return report_to_dict(_core.last_report(), _status, _error);
}

Dictionary NativeWorldSimulation::ship_info(int64_t ship_id) {
	world::ShipView view;
	if (!_core.get_ship(to_id(ship_id), view)) {
		fail_local(2, "ship_not_found");
		return Dictionary();
	}
	_status = 0;
	_error = "ok";
	return ship_to_dict(view);
}

Dictionary NativeWorldSimulation::ships_dense(const PackedInt64Array &ship_ids) {
	const int64_t count = ship_ids.size();
	const int64_t *in_ids = count > 0 ? ship_ids.ptr() : nullptr;
	std::vector<world::ShipDense> rows;
	rows.resize(static_cast<size_t>(count));
	for (int64_t i = 0; i < count; ++i) {
		const int64_t raw_id = in_ids[i];
		world::ShipDense row;
		row.id = to_id(raw_id);
		if (row.id != world::NO_ID) {
			if (!_core.get_ship_dense(row.id, row)) {
				row = world::ShipDense{};
				row.id = to_id(raw_id);
			}
		}
		rows[static_cast<size_t>(i)] = row;
	}
	Dictionary out;
	fill_dense_base(out, rows.data(), count, false);
	_status = 0;
	_error = "ok";
	return out;
}

Dictionary NativeWorldSimulation::ships_motion_dense(const PackedInt64Array &ship_ids) {
	const int64_t count = ship_ids.size();
	const int64_t *in_ids = count > 0 ? ship_ids.ptr() : nullptr;
	PackedInt32Array locs;
	PackedFloat64Array xs;
	PackedFloat64Array ys;
	PackedFloat64Array vxs;
	PackedFloat64Array vys;
	PackedInt64Array arrive_ticks;
	PackedInt64Array traj_end_ticks;
	locs.resize(count);
	xs.resize(count);
	ys.resize(count);
	vxs.resize(count);
	vys.resize(count);
	arrive_ticks.resize(count);
	traj_end_ticks.resize(count);
	int32_t *p_locs = locs.ptrw();
	double *p_xs = xs.ptrw();
	double *p_ys = ys.ptrw();
	double *p_vxs = vxs.ptrw();
	double *p_vys = vys.ptrw();
	int64_t *p_arrive = arrive_ticks.ptrw();
	int64_t *p_traj_end = traj_end_ticks.ptrw();
	for (int64_t i = 0; i < count; ++i) {
		world::ShipDense row;
		const world::Id sid = to_id(in_ids[i]);
		if (sid == world::NO_ID || !_core.get_ship_dense(sid, row)) {
			p_locs[i] = 0;
			p_xs[i] = 0.0;
			p_ys[i] = 0.0;
			p_vxs[i] = 0.0;
			p_vys[i] = 0.0;
			p_arrive[i] = 0;
			p_traj_end[i] = -1;
			continue;
		}
		p_locs[i] = static_cast<int32_t>(row.loc);
		p_xs[i] = row.x;
		p_ys[i] = row.y;
		p_vxs[i] = row.vx;
		p_vys[i] = row.vy;
		p_arrive[i] = row.arrive_tick;
		p_traj_end[i] = row.trajectory_end_tick;
	}
	Dictionary out;
	out["loc"] = locs;
	out["x"] = xs;
	out["y"] = ys;
	out["vx"] = vxs;
	out["vy"] = vys;
	out["arrive_tick"] = arrive_ticks;
	out["trajectory_end_tick"] = traj_end_ticks;
	_status = 0;
	_error = "ok";
	return out;
}

Dictionary NativeWorldSimulation::well_ships_dense(int64_t well_id, int64_t max_layer) {
	if (max_layer < 0 || max_layer > 3) {
		fail_local(1, "invalid_max_layer");
		return Dictionary();
	}
	std::vector<world::ShipDense> rows;
	if (!_core.get_well_ships_dense(to_id(well_id), static_cast<int32_t>(max_layer), rows)) {
		fail_local(2, "well_not_found");
		return Dictionary();
	}
	Dictionary out;
	fill_dense_base(out, rows.data(), static_cast<int64_t>(rows.size()), true);
	_status = 0;
	_error = "ok";
	return out;
}

Dictionary NativeWorldSimulation::active_well_org_pairs() {
	std::vector<std::pair<world::Id, world::Id>> pairs;
	_core.active_well_org_pairs(pairs);
	PackedInt64Array wells;
	PackedInt64Array orgs;
	const int64_t count = static_cast<int64_t>(pairs.size());
	wells.resize(count);
	orgs.resize(count);
	int64_t *p_wells = wells.ptrw();
	int64_t *p_orgs = orgs.ptrw();
	for (int64_t i = 0; i < count; ++i) {
		p_wells[i] = from_id(pairs[static_cast<size_t>(i)].first);
		p_orgs[i] = from_id(pairs[static_cast<size_t>(i)].second);
	}
	Dictionary out;
	out["wells"] = wells;
	out["orgs"] = orgs;
	_status = 0;
	_error = "ok";
	return out;
}

Dictionary NativeWorldSimulation::person_info(int64_t person_id) {
	world::PersonView view;
	if (!_core.get_person(to_id(person_id), view)) {
		fail_local(2, "person_not_found");
		return Dictionary();
	}
	_status = 0;
	_error = "ok";
	return person_to_dict(view);
}

Dictionary NativeWorldSimulation::well_info(int64_t well_id) {
	world::WellView view;
	if (!_core.get_well(to_id(well_id), view)) {
		fail_local(2, "well_not_found");
		return Dictionary();
	}
	Dictionary d;
	d["id"] = from_id(view.id);
	d["layer"] = view.layer;
	d["ship_count"] = view.ship_count;
	d["player_count"] = view.player_count;
	d["safe_steps"] = view.safe_steps;
	d["dangerous"] = view.dangerous;
	d["forced_wake"] = view.forced_wake;
	d["predicted_wake_tick"] = view.predicted_wake_tick;
	d["wake_kind"] = view.wake_kind;
	d["wake_a"] = from_id(view.wake_a);
	d["wake_b"] = from_id(view.wake_b);
	d["left_at_tick"] = view.left_at_tick;
	d["idle_since_tick"] = view.idle_since_tick;
	d["cache_evicted"] = view.cache_evicted;
	d["run_version"] = view.run_version;
	d["layer_generation"] = view.layer_generation;
	d["last_change_tick"] = view.last_change_tick;
	_status = 0;
	_error = "ok";
	return d;
}

Dictionary NativeWorldSimulation::station_info(int64_t station_id) {
	world::StationView view;
	if (!_core.get_station(to_id(station_id), view)) {
		fail_local(2, "station_not_found");
		return Dictionary();
	}
	Dictionary d;
	d["id"] = from_id(view.id);
	d["well"] = from_id(view.well);
	d["org"] = from_id(view.org);
	d["x"] = view.x;
	d["y"] = view.y;
	d["berth_capacity"] = view.berth_capacity;
	d["berth_used"] = view.berth_used;
	d["open"] = view.open;
	_status = 0;
	_error = "ok";
	return d;
}

Dictionary NativeWorldSimulation::snapshot() {
	std::string text;
	_core.save_text(text);
	sync_from_core();
	Dictionary d;
	d["version"] = 1;
	d["tick"] = _core.now();
	d["size"] = static_cast<int64_t>(text.size());
	d["data"] = String::utf8(text.data(), static_cast<int>(text.size()));
	return d;
}

bool NativeWorldSimulation::restore(const Dictionary &data) {
	int64_t version = 0;
	if (!get_int(data, "version", version) || version != 1) {
		fail_local(8, "invalid_snapshot_version");
		return false;
	}
	String text;
	if (!get_string(data, "data", text)) {
		fail_local(8, "invalid_snapshot_data");
		return false;
	}
	const CharString utf8 = text.utf8();
	const std::string raw(utf8.get_data(), static_cast<size_t>(utf8.length()));
	const bool ok = _core.load_text(raw);
	sync_from_core();
	return ok;
}
