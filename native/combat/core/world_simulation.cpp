#include "core/world_simulation.h"

#include <algorithm>
#include <cmath>
#include <limits>

namespace world {

namespace {

constexpr double kMaxMagnitude = 1.0e12;
constexpr int64_t kMaxAdvanceSpan = 100000000LL;
constexpr int64_t kMaxFutureTicks = 1000000000LL;

bool finite_in(double value, double limit = kMaxMagnitude) {
	return std::isfinite(value) && std::abs(value) <= limit;
}

uint64_t mix64(uint64_t value) {
	value += 0x9E3779B97F4A7C15ULL;
	value = (value ^ (value >> 30)) * 0xBF58476D1CE4E5B9ULL;
	value = (value ^ (value >> 27)) * 0x94D049BB133111EBULL;
	return value ^ (value >> 31);
}

bool is_active_order(OrderPhase phase) {
	return phase == OrderPhase::WAIT_UNDOCK || phase == OrderPhase::TO_GATE || phase == OrderPhase::DOCKING ||
		   phase == OrderPhase::TRANSIT;
}

void clear_block(Ship &ship) {
	ship.order.blocked = BlockCode::NONE;
	ship.order.blocked_id = NO_ID;
	ship.order.blocked_tick = 0;
}

bool validate_profile(const ShipProfile &p, const char *&error) {
	if (p.org == NO_ID) {
		error = "invalid_profile_org";
		return false;
	}
	if (!finite_in(p.cruise_speed, 1.0e6) || p.cruise_speed <= 0.0) {
		error = "invalid_cruise_speed";
		return false;
	}
	if (!finite_in(p.sensor_range) || p.sensor_range < 0.0 || !finite_in(p.weapon_reach) || p.weapon_reach < 0.0 ||
		!finite_in(p.collision_radius, 1.0e6) || p.collision_radius < 0.0) {
		error = "invalid_ship_ranges";
		return false;
	}
	if (!finite_in(p.shield_max) || p.shield_max < 0.0 || !finite_in(p.shield) || p.shield < 0.0 ||
		p.shield > p.shield_max || !finite_in(p.shield_regen_per_sec) || p.shield_regen_per_sec < 0.0 ||
		p.shield_delay_steps < 0 || p.shield_delay_steps > kMaxFutureTicks) {
		error = "invalid_shield_profile";
		return false;
	}
	if (!finite_in(p.heat_max) || p.heat_max < 0.0 || !finite_in(p.heat) || p.heat < 0.0 || p.heat > p.heat_max ||
		!finite_in(p.heat_cool_per_sec) || p.heat_cool_per_sec < 0.0) {
		error = "invalid_heat_profile";
		return false;
	}
	if (p.jump_range_hops < 0 || p.jump_range_hops > 1000) {
		error = "invalid_jump_range";
		return false;
	}
	return true;
}

void apply_profile(Ship &ship, const ShipProfile &p) {
	ship.org = p.org;
	ship.cruise_speed = p.cruise_speed;
	ship.sensor_range = p.sensor_range;
	ship.weapon_reach = p.weapon_reach;
	ship.collision_radius = p.collision_radius;
	ship.shield_max = p.shield_max;
	ship.shield_regen_per_sec = p.shield_regen_per_sec;
	ship.shield_delay_steps = p.shield_delay_steps;
	ship.shield = std::min(p.shield, p.shield_max);
	ship.heat_max = p.heat_max;
	ship.heat_cool_per_sec = p.heat_cool_per_sec;
	ship.heat = std::min(p.heat, p.heat_max);
	ship.jump_range_hops = p.jump_range_hops;
	ship.cargo_ready = p.cargo_ready;
}

double effective_shield(const Ship &ship, int64_t tick) {
	if (tick <= ship.resource_tick) {
		return ship.shield;
	}
	double shield = ship.shield;
	if (ship.shield_regen_per_sec > 0.0 && shield < ship.shield_max) {
		const int64_t regen_start =
			(ship.last_damage_tick >= 0 ? ship.last_damage_tick : -kMaxFutureTicks * 4) + ship.shield_delay_steps;
		const int64_t begin = std::max(ship.resource_tick, regen_start);
		if (tick > begin) {
			shield = std::min(ship.shield_max, shield + ship.shield_regen_per_sec * double(tick - begin) / 60.0);
		}
	}
	return shield;
}

double effective_heat(const Ship &ship, int64_t tick) {
	if (tick <= ship.resource_tick) {
		return ship.heat;
	}
	double heat = ship.heat;
	if (ship.heat_cool_per_sec > 0.0) {
		heat = std::max(0.0, heat - ship.heat_cool_per_sec * double(tick - ship.resource_tick) / 60.0);
	}
	return heat;
}

} // namespace

// ---------------------------------------------------------------------------
// 基础、写权与配置
// ---------------------------------------------------------------------------

Status WorldSimulation::ok() const {
	_last_status = Status::OK;
	_last_error = "ok";
	return Status::OK;
}

Status WorldSimulation::fail(Status status, const char *error) const {
	_last_status = status;
	_last_error = error;
	return status;
}

void WorldSimulation::clear_world() {
	_now = 0;
	_next_order_id = 1;
	_next_event_id = 1;
	_next_transit_serial = 1;
	_wells.clear();
	_stations.clear();
	_gates.clear();
	_gate_links.clear();
	_obstacles.clear();
	_ships.clear();
	_persons.clear();
	_ship_index.clear();
	_well_index.clear();
	_station_index.clear();
	_obstacle_index.clear();
	_retired_ships.clear();
	_hostile_pairs.clear();
	_events.clear();
	_undock_waiting.clear();
	_dock_waiting.clear();
	_arrival_waiting.clear();
	_rng_states.clear();
	_arrivals_this_step.clear();
	_report = StepReport{};
	_pending_work = WorkStats{};
	_in_step = false;
}

bool WorldSimulation::validate_options(const Options &opt, const char *&error) const {
	if (opt.l1_retain_steps < 0 || opt.l1_retain_steps > kMaxFutureTicks) {
		error = "invalid_l1_retain_steps";
		return false;
	}
	if (opt.l2_safe_steps < 0 || opt.l2_safe_steps > kMaxFutureTicks) {
		error = "invalid_l2_safe_steps";
		return false;
	}
	if (opt.idle_cache_steps < 0 || opt.idle_cache_steps > kMaxFutureTicks) {
		error = "invalid_idle_cache_steps";
		return false;
	}
	if (opt.contact_horizon_steps < 1 || opt.contact_horizon_steps > 1000000 || opt.collision_horizon_steps < 1 ||
		opt.collision_horizon_steps > 1000000) {
		error = "invalid_horizon_steps";
		return false;
	}
	if (opt.wake_lead_steps < 0 || opt.wake_lead_steps > 1000000) {
		error = "invalid_wake_lead_steps";
		return false;
	}
	if (opt.jump_steps < 1 || opt.jump_steps > kMaxFutureTicks) {
		error = "invalid_jump_steps";
		return false;
	}
	if (opt.exit_capacity < 1 || opt.exit_capacity > 1000000) {
		error = "invalid_exit_capacity";
		return false;
	}
	if (!finite_in(opt.dock_radius_default, 1.0e6) || opt.dock_radius_default <= 0.0) {
		error = "invalid_dock_radius_default";
		return false;
	}
	if (!finite_in(opt.collision_margin, 1.0e6) || opt.collision_margin < 0.0) {
		error = "invalid_collision_margin";
		return false;
	}
	if (!finite_in(opt.default_cruise_speed, 1.0e6) || opt.default_cruise_speed <= 0.0) {
		error = "invalid_default_cruise_speed";
		return false;
	}
	return true;
}

bool WorldSimulation::configure(Id seed, const Options &options) {
	const char *error = "invalid_options";
	if (!validate_options(options, error)) {
		fail(Status::INVALID_ARGUMENT, error);
		return false;
	}
	_options = options;
	_seed = seed;
	clear_world();
	++_epoch;
	if (_epoch == 0 || _epoch > 0x7FFFFFFFULL) {
		_epoch = 1;
	}
	_writer_token = 0;
	_writer_id = NO_ID;
	ok();
	return true;
}

uint64_t WorldSimulation::acquire_writer(Id writer_id) {
	if (writer_id == NO_ID) {
		fail(Status::INVALID_ARGUMENT, "invalid_writer");
		return 0;
	}
	if (_writer_token != 0) {
		if (_writer_id == writer_id) {
			ok();
			return _writer_token;
		}
		fail(Status::INVALID_STATE, "writer_busy");
		return 0;
	}
	++_epoch;
	if (_epoch == 0 || _epoch > 0x7FFFFFFFULL) {
		_epoch = 1;
	}
	_writer_id = writer_id;
	_writer_token = (_epoch << 32) | (writer_id & 0xFFFFFFFFULL);
	ok();
	return _writer_token;
}

bool WorldSimulation::release_writer(uint64_t token) {
	if (token == 0 || token != _writer_token) {
		fail(Status::STALE_WRITER, "stale_writer");
		return false;
	}
	_writer_token = 0;
	_writer_id = NO_ID;
	ok();
	return true;
}

Status WorldSimulation::advance(uint64_t token, int64_t target_tick) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	if (target_tick < _now) {
		return fail(Status::INVALID_ARGUMENT, "target_tick_before_now");
	}
	if (target_tick - _now > kMaxAdvanceSpan) {
		return fail(Status::LIMIT_EXCEEDED, "advance_span_too_large");
	}
	_report = StepReport{};
	_report.work = _pending_work;
	_pending_work = WorkStats{};
	_report.from_tick = _now;
	while (_now < target_tick) {
		step_world();
	}
	_report.to_tick = _now;
	ok();
	return Status::OK;
}

// ---------------------------------------------------------------------------
// 查找与索引
// ---------------------------------------------------------------------------

Ship *WorldSimulation::find_ship(Id id) {
	auto it = _ship_index.find(id);
	return it == _ship_index.end() ? nullptr : it->second;
}

const Ship *WorldSimulation::find_ship(Id id) const {
	auto it = _ship_index.find(id);
	return it == _ship_index.end() ? nullptr : it->second;
}

Person *WorldSimulation::find_person(Id id) {
	auto it = _persons.find(id);
	return it == _persons.end() ? nullptr : &it->second;
}

const Person *WorldSimulation::find_person(Id id) const {
	auto it = _persons.find(id);
	return it == _persons.end() ? nullptr : &it->second;
}

Station *WorldSimulation::find_station(Id id) {
	auto it = _station_index.find(id);
	return it == _station_index.end() ? nullptr : it->second;
}

const Station *WorldSimulation::find_station(Id id) const {
	auto it = _station_index.find(id);
	return it == _station_index.end() ? nullptr : it->second;
}

Obstacle *WorldSimulation::find_obstacle(Id id) {
	auto it = _obstacle_index.find(id);
	return it == _obstacle_index.end() ? nullptr : it->second;
}

const Obstacle *WorldSimulation::find_obstacle(Id id) const {
	auto it = _obstacle_index.find(id);
	return it == _obstacle_index.end() ? nullptr : it->second;
}

Gate *WorldSimulation::find_gate(Id id) {
	auto it = _gates.find(id);
	return it == _gates.end() ? nullptr : &it->second;
}

const Gate *WorldSimulation::find_gate(Id id) const {
	auto it = _gates.find(id);
	return it == _gates.end() ? nullptr : &it->second;
}

Well *WorldSimulation::find_well(Id id) {
	auto it = _well_index.find(id);
	return it == _well_index.end() ? nullptr : it->second;
}

const Well *WorldSimulation::find_well(Id id) const {
	auto it = _well_index.find(id);
	return it == _well_index.end() ? nullptr : it->second;
}

void WorldSimulation::rebuild_indices() {
	_ship_index.clear();
	_well_index.clear();
	_station_index.clear();
	_obstacle_index.clear();
	_ship_index.reserve(_ships.size() * 2);
	_well_index.reserve(_wells.size() * 2);
	_station_index.reserve(_stations.size() * 2);
	_obstacle_index.reserve(_obstacles.size() * 2);
	for (auto &kv : _ships) {
		_ship_index.emplace(kv.first, &kv.second);
	}
	for (auto &kv : _wells) {
		_well_index.emplace(kv.first, &kv.second);
	}
	for (auto &kv : _stations) {
		_station_index.emplace(kv.first, &kv.second);
	}
	for (auto &kv : _obstacles) {
		_obstacle_index.emplace(kv.first, &kv.second);
	}
}

GateLink *WorldSimulation::find_link(Id gate, Id dest_well) {
	for (auto &kv : _gate_links) {
		if (kv.second.gate == gate && kv.second.dest_well == dest_well) {
			return &kv.second;
		}
	}
	return nullptr;
}

const GateLink *WorldSimulation::find_link(Id gate, Id dest_well) const {
	for (const auto &kv : _gate_links) {
		if (kv.second.gate == gate && kv.second.dest_well == dest_well) {
			return &kv.second;
		}
	}
	return nullptr;
}

void WorldSimulation::advance_ship_resources(Ship &ship, int64_t tick) const {
	if (tick <= ship.resource_tick) {
		return;
	}
	ship.shield = effective_shield(ship, tick);
	ship.heat = effective_heat(ship, tick);
	ship.resource_tick = tick;
}

WorldSimulation::Position WorldSimulation::ship_position_at(const Ship &ship, int64_t tick) const {
	if (ship.traj_valid) {
		int64_t t = tick;
		if (ship.traj_end_tick >= 0 && t > ship.traj_end_tick) {
			t = ship.traj_end_tick;
		}
		if (t < ship.traj_start_tick) {
			t = ship.traj_start_tick;
		}
		const double dt = double(t - ship.traj_start_tick) / 60.0;
		return {ship.traj_x + ship.traj_vx * dt, ship.traj_y + ship.traj_vy * dt};
	}
	return {ship.x, ship.y};
}

// ---------------------------------------------------------------------------
// 通告、事件队列与占位
// ---------------------------------------------------------------------------

void WorldSimulation::emit(WorldEvent ev) {
	_report.events.push_back(ev);
}

void WorldSimulation::emit_blocked(Ship &ship, BlockCode code, Id id, int64_t tick) {
	if (ship.order.blocked == code && ship.order.blocked_id == id) {
		return;
	}
	ship.order.blocked = code;
	ship.order.blocked_id = id;
	ship.order.blocked_tick = tick;
	WorldEvent ev;
	ev.tick = tick;
	ev.kind = Notice::ORDER_BLOCKED;
	ev.ship = ship.id;
	ev.order = ship.order.id;
	ev.other = ship.order.task_id;
	ev.station = ship.order.dest_station;
	ev.value = static_cast<int32_t>(code);
	ev.amount = tick;
	emit(ev);
	_report.work.order_blocks++;
}

void WorldSimulation::emit_order_completed(Ship &ship, Id station, int64_t tick) {
	WorldEvent ev;
	ev.tick = tick;
	ev.kind = Notice::ORDER_COMPLETED;
	ev.ship = ship.id;
	ev.station = station;
	ev.order = ship.order.id;
	ev.other = ship.order.task_id;
	emit(ev);
}

void WorldSimulation::add_event(PendingEvent ev) {
	ev.id = _next_event_id++;
	const auto less = [](const PendingEvent &a, const PendingEvent &b) {
		return a.due_tick < b.due_tick || (a.due_tick == b.due_tick && a.id < b.id);
	};
	_events.insert(std::lower_bound(_events.begin(), _events.end(), ev, less), ev);
}

void WorldSimulation::purge_ship_order_events(Id ship) {
	_events.erase(std::remove_if(_events.begin(), _events.end(),
								 [ship](const PendingEvent &ev) {
									 return ev.ship == ship && ev.kind != EventKind::JUMP_COMPLETE;
								 }),
				  _events.end());
}

void WorldSimulation::insert_into_well(Ship &ship, Well &well) {
	ship.loc = LocationKind::FLYING;
	ship.well = well.id;
	ship.station = NO_ID;
	ship.berth = -1;
	const auto pos = std::lower_bound(well.ships.begin(), well.ships.end(), ship.id);
	if (pos == well.ships.end() || *pos != ship.id) {
		well.ships.insert(pos, ship.id);
	}
	invalidate_prediction_cache(well);
}

void WorldSimulation::remove_from_well(Ship &ship, Well &well, int64_t) {
	well.ships.erase(std::remove(well.ships.begin(), well.ships.end(), ship.id), well.ships.end());
	invalidate_prediction_cache(well);
	_dock_waiting.erase(ship.id);
}

// ---------------------------------------------------------------------------
// 注册与对象位置
// ---------------------------------------------------------------------------

Status WorldSimulation::add_well(uint64_t token, Id well) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	if (well == NO_ID) {
		return fail(Status::INVALID_ARGUMENT, "invalid_well");
	}
	if (_wells.find(well) != _wells.end()) {
		return fail(Status::DUPLICATE, "duplicate_well");
	}
	Well w;
	w.id = well;
	w.safe_steps = _options.l2_safe_steps;
	w.dirty = false;
	auto inserted = _wells.emplace(well, w);
	_well_index.emplace(well, &inserted.first->second);
	return ok();
}

Status WorldSimulation::add_station(uint64_t token, const StationDef &def) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	if (def.id == NO_ID || def.well == NO_ID || def.org == NO_ID) {
		return fail(Status::INVALID_ARGUMENT, "invalid_station_ids");
	}
	if (_wells.find(def.well) == _wells.end()) {
		return fail(Status::NOT_FOUND, "well_not_found");
	}
	if (_stations.find(def.id) != _stations.end()) {
		return fail(Status::DUPLICATE, "duplicate_station");
	}
	const double dock_radius = def.dock_radius == 0.0 ? _options.dock_radius_default : def.dock_radius;
	if (!finite_in(def.x) || !finite_in(def.y) || !finite_in(def.sensor_range) || def.sensor_range < 0.0 ||
		!finite_in(def.weapon_range) || def.weapon_range < 0.0 || !finite_in(def.hull_radius, 1.0e6) ||
		def.hull_radius < 0.0 || !finite_in(def.dock_radius, 1.0e6) || def.dock_radius < 0.0 ||
		!finite_in(dock_radius, 1.0e6) || dock_radius <= 0.0 || !finite_in(def.exit_offset_x, 1.0e6) ||
		!finite_in(def.exit_offset_y, 1.0e6) || def.berth_capacity < 0 || def.berth_capacity > 100000) {
		return fail(Status::INVALID_ARGUMENT, "invalid_station_fields");
	}
	Station st;
	st.id = def.id;
	st.well = def.well;
	st.org = def.org;
	st.x = def.x;
	st.y = def.y;
	st.sensor_range = def.sensor_range;
	st.weapon_range = def.weapon_range;
	st.hull_radius = def.hull_radius;
	st.dock_radius = dock_radius;
	st.exit_offset_x = def.exit_offset_x;
	st.exit_offset_y = def.exit_offset_y;
	st.berth_capacity = def.berth_capacity;
	st.berths.assign(static_cast<size_t>(def.berth_capacity), NO_ID);
	st.open = def.open;
	auto inserted = _stations.emplace(def.id, st);
	_station_index.emplace(def.id, &inserted.first->second);
	Well *well = find_well(def.well);
	if (well) {
		well->station_ids.push_back(def.id);
		if (well->layer == Layer::L3) {
			invalidate_predictions(*well);
		}
	}
	return ok();
}

Status WorldSimulation::set_station_open(uint64_t token, Id station, bool open) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Station *st = find_station(station);
	if (!st) {
		return fail(Status::NOT_FOUND, "station_not_found");
	}
	if (st->open != open) {
		st->open = open;
		Well *well = find_well(st->well);
		if (well && well->layer == Layer::L3) {
			invalidate_predictions(*well);
		}
	}
	return ok();
}

Status WorldSimulation::add_gate(uint64_t token, const GateDef &def) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	if (def.id == NO_ID || def.well == NO_ID || !finite_in(def.x) || !finite_in(def.y) ||
		!finite_in(def.radius, 1.0e6) || def.radius <= 0.0) {
		return fail(Status::INVALID_ARGUMENT, "invalid_gate");
	}
	if (_wells.find(def.well) == _wells.end()) {
		return fail(Status::NOT_FOUND, "well_not_found");
	}
	if (_gates.find(def.id) != _gates.end()) {
		return fail(Status::DUPLICATE, "duplicate_gate");
	}
	Gate gate;
	gate.id = def.id;
	gate.well = def.well;
	gate.x = def.x;
	gate.y = def.y;
	gate.radius = def.radius;
	_gates.emplace(def.id, gate);
	return ok();
}

Status WorldSimulation::add_gate_link(uint64_t token, const GateLinkDef &def) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Gate *gate = find_gate(def.gate);
	if (!gate) {
		return fail(Status::NOT_FOUND, "gate_not_found");
	}
	if (def.dest_well == NO_ID || _wells.find(def.dest_well) == _wells.end()) {
		return fail(Status::NOT_FOUND, "dest_well_not_found");
	}
	Gate *dest_gate = find_gate(def.dest_gate);
	if (!dest_gate || dest_gate->well != def.dest_well) {
		return fail(Status::INVALID_ARGUMENT, "dest_gate_invalid");
	}
	if (def.jump_steps < 0 || def.jump_steps > kMaxFutureTicks) {
		return fail(Status::INVALID_ARGUMENT, "invalid_jump_steps");
	}
	if ((def.fallback_well == NO_ID) != (def.fallback_gate == NO_ID)) {
		return fail(Status::INVALID_ARGUMENT, "fallback_pair_incomplete");
	}
	if (def.fallback_well != NO_ID) {
		Gate *fb = find_gate(def.fallback_gate);
		if (_wells.find(def.fallback_well) == _wells.end() || !fb || fb->well != def.fallback_well) {
			return fail(Status::INVALID_ARGUMENT, "fallback_invalid");
		}
	}
	if (find_link(def.gate, def.dest_well)) {
		return fail(Status::DUPLICATE, "duplicate_gate_link");
	}
	GateLink link;
	link.id = _gate_links.empty() ? 1 : _gate_links.rbegin()->first + 1;
	link.gate = def.gate;
	link.dest_well = def.dest_well;
	link.dest_gate = def.dest_gate;
	link.jump_steps = def.jump_steps;
	link.fallback_well = def.fallback_well;
	link.fallback_gate = def.fallback_gate;
	_gate_links.emplace(link.id, link);
	return ok();
}

Status WorldSimulation::remove_gate(uint64_t token, Id gate) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	auto it = _gates.find(gate);
	if (it == _gates.end()) {
		return fail(Status::NOT_FOUND, "gate_not_found");
	}
	const Id well_id = it->second.well;
	_gates.erase(it);
	for (auto link = _gate_links.begin(); link != _gate_links.end();) {
		if (link->second.gate == gate || link->second.dest_gate == gate) {
			link = _gate_links.erase(link);
		} else {
			++link;
		}
	}
	Well *well = find_well(well_id);
	if (well && well->layer == Layer::L3) {
		invalidate_predictions(*well);
	}
	return ok();
}

Status WorldSimulation::add_obstacle(uint64_t token, Id obstacle, Id well, double x, double y, double radius) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	if (obstacle == NO_ID || !finite_in(x) || !finite_in(y) || !finite_in(radius, 1.0e6) || radius <= 0.0) {
		return fail(Status::INVALID_ARGUMENT, "invalid_obstacle");
	}
	Well *w = find_well(well);
	if (!w) {
		return fail(Status::NOT_FOUND, "well_not_found");
	}
	if (_obstacles.find(obstacle) != _obstacles.end()) {
		return fail(Status::DUPLICATE, "duplicate_obstacle");
	}
	Obstacle ob;
	ob.id = obstacle;
	ob.well = well;
	ob.x = x;
	ob.y = y;
	ob.radius = radius;
	auto inserted = _obstacles.emplace(obstacle, ob);
	_obstacle_index.emplace(obstacle, &inserted.first->second);
	w->obstacle_ids.push_back(obstacle);
	if (w->layer == Layer::L3) {
		invalidate_predictions(*w);
	}
	return ok();
}

Status WorldSimulation::register_ship(uint64_t token, const ShipInit &init) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	const char *error = "invalid_ship";
	if (init.id == NO_ID || init.org == NO_ID) {
		return fail(Status::INVALID_ARGUMENT, "invalid_ship_ids");
	}
	if (!validate_profile(init.profile, error)) {
		return fail(Status::INVALID_ARGUMENT, error);
	}
	if (_ships.find(init.id) != _ships.end() || _retired_ships.find(init.id) != _retired_ships.end()) {
		return fail(Status::DUPLICATE, "duplicate_ship");
	}
	Ship ship;
	ship.id = init.id;
	ship.pilot = NO_ID;
	ship.location_version = 1;
	ship.order_version = 1;
	ship.action_seq = 0;
	ship.resource_tick = _now;
	ship.last_damage_tick = -1;
	apply_profile(ship, init.profile);
	if (init.loc == LocationKind::BERTH) {
		Station *st = find_station(init.station);
		if (!st) {
			return fail(Status::NOT_FOUND, "station_not_found");
		}
		int32_t slot = init.berth;
		if (slot == -1) {
			slot = -1;
			for (int32_t i = 0; i < st->berth_capacity; ++i) {
				if (st->berths[static_cast<size_t>(i)] == NO_ID) {
					slot = i;
					break;
				}
			}
			if (slot < 0) {
				return fail(Status::NO_CAPACITY, "station_full");
			}
		} else if (slot < 0 || slot >= st->berth_capacity) {
			return fail(Status::INVALID_ARGUMENT, "berth_out_of_range");
		} else if (st->berths[static_cast<size_t>(slot)] != NO_ID) {
			return fail(Status::NO_CAPACITY, "berth_occupied");
		}
		ship.loc = LocationKind::BERTH;
		ship.station = st->id;
		ship.berth = slot;
		ship.x = st->x;
		ship.y = st->y;
		st->berths[static_cast<size_t>(slot)] = ship.id;
	} else if (init.loc == LocationKind::FLYING) {
		Well *well = find_well(init.well);
		if (!well) {
			return fail(Status::NOT_FOUND, "well_not_found");
		}
		if (!finite_in(init.x) || !finite_in(init.y) || !finite_in(init.vx) || !finite_in(init.vy)) {
			return fail(Status::INVALID_ARGUMENT, "invalid_ship_pose");
		}
		ship.x = init.x;
		ship.y = init.y;
		ship.vx = init.vx;
		ship.vy = init.vy;
		insert_into_well(ship, *well);
		if (well->layer == Layer::L3) {
			ship.traj_valid = true;
			ship.traj_version = 1;
			ship.traj_start_tick = _now;
			ship.traj_x = init.x;
			ship.traj_y = init.y;
			ship.traj_vx = init.vx;
			ship.traj_vy = init.vy;
			ship.traj_end_tick = -1;
		}
	} else if (init.loc == LocationKind::TRANSIT) {
		Gate *from_gate = find_gate(init.from_gate);
		Gate *to_gate = find_gate(init.to_gate);
		if (_wells.find(init.from_well) == _wells.end() || _wells.find(init.to_well) == _wells.end() || !from_gate ||
			!to_gate || from_gate->well != init.from_well || to_gate->well != init.to_well) {
			return fail(Status::INVALID_ARGUMENT, "invalid_transit_route");
		}
		if (init.arrive_tick <= _now || init.arrive_tick > _now + kMaxFutureTicks ||
			init.depart_tick > init.arrive_tick || init.depart_tick < 0) {
			return fail(Status::INVALID_ARGUMENT, "invalid_transit_ticks");
		}
		ship.loc = LocationKind::TRANSIT;
		ship.from_well = init.from_well;
		ship.to_well = init.to_well;
		ship.from_gate = init.from_gate;
		ship.to_gate = init.to_gate;
		ship.depart_tick = init.depart_tick;
		ship.arrive_tick = init.arrive_tick;
		ship.transit_serial = _next_transit_serial++;
		ship.x = 0.0;
		ship.y = 0.0;
		ship.vx = 0.0;
		ship.vy = 0.0;
	} else {
		return fail(Status::INVALID_ARGUMENT, "invalid_ship_location");
	}
	auto inserted = _ships.emplace(init.id, ship);
	Ship &stored = inserted.first->second;
	_ship_index.emplace(init.id, &stored);
	if (stored.loc == LocationKind::TRANSIT) {
		PendingEvent ev;
		ev.due_tick = stored.arrive_tick;
		ev.kind = EventKind::JUMP_COMPLETE;
		ev.ship = stored.id;
		ev.well = stored.to_well;
		ev.gate = stored.to_gate;
		ev.location_version = stored.location_version;
		ev.aux = stored.transit_serial;
		add_event(ev);
	} else if (stored.loc == LocationKind::FLYING) {
		Well *well = find_well(stored.well);
		if (well && well->layer == Layer::L3) {
			on_ship_changed(stored);
		}
	}
	return ok();
}

Status WorldSimulation::update_ship_profile(uint64_t token, Id ship_id, const ShipProfile &profile) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Ship *ship = find_ship(ship_id);
	if (!ship) {
		return fail(Status::NOT_FOUND, "ship_not_found");
	}
	const char *error = "invalid_profile";
	if (!validate_profile(profile, error)) {
		return fail(Status::INVALID_ARGUMENT, error);
	}
	advance_ship_resources(*ship, _now);
	ship->org = profile.org;
	ship->cruise_speed = profile.cruise_speed;
	ship->sensor_range = profile.sensor_range;
	ship->weapon_reach = profile.weapon_reach;
	ship->collision_radius = profile.collision_radius;
	ship->shield_max = profile.shield_max;
	ship->shield_regen_per_sec = profile.shield_regen_per_sec;
	ship->shield_delay_steps = profile.shield_delay_steps;
	ship->shield = std::min(ship->shield, ship->shield_max);
	ship->heat_max = profile.heat_max;
	ship->heat_cool_per_sec = profile.heat_cool_per_sec;
	ship->heat = std::min(ship->heat, ship->heat_max);
	ship->jump_range_hops = profile.jump_range_hops;
	ship->cargo_ready = profile.cargo_ready;
	mark_all_l3_dirty();
	return ok();
}

Status WorldSimulation::destroy_ship(uint64_t token, Id ship_id) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Ship *ship = find_ship(ship_id);
	if (!ship) {
		return fail(Status::NOT_FOUND, "ship_not_found");
	}
	if (ship->loc == LocationKind::TRANSIT) {
		for (const auto &kv : _persons) {
			if (kv.second.kind == PersonKind::ABOARD && kv.second.ship == ship_id) {
				return fail(Status::INVALID_STATE, "crew_aboard_transit");
			}
		}
	}
	const LocationKind old_loc = ship->loc;
	const Id old_well = ship->well;
	const Id old_station = ship->station;
	Well *old_well_ptr = ship->loc == LocationKind::FLYING ? find_well(ship->well) : nullptr;
	Position pos = ship_position_at(*ship, _now);
	if (ship->loc == LocationKind::FLYING) {
		if (old_well_ptr) {
			remove_from_well(*ship, *old_well_ptr, _now);
		}
	} else if (ship->loc == LocationKind::BERTH) {
		Station *st = find_station(ship->station);
		if (st && ship->berth >= 0 && ship->berth < st->berth_capacity) {
			st->berths[static_cast<size_t>(ship->berth)] = NO_ID;
		}
	}
	for (auto &kv : _persons) {
		Person &person = kv.second;
		if (person.kind != PersonKind::ABOARD || person.ship != ship_id) {
			continue;
		}
		if (ship->loc == LocationKind::FLYING) {
			person.kind = PersonKind::WELL_ENTITY;
			person.well = ship->well;
			person.x = pos.x;
			person.y = pos.y;
			person.ship = NO_ID;
		} else if (ship->loc == LocationKind::BERTH) {
			person.kind = PersonKind::STATION;
			person.station = ship->station;
			person.room = 0;
			person.ship = NO_ID;
		}
		person.busy = false;
		person.busy_until_tick = 0;
		person.location_version++;
		person.activity_version++;
	}
	_events.erase(std::remove_if(_events.begin(), _events.end(),
								 [ship_id](const PendingEvent &ev) { return ev.ship == ship_id; }),
				  _events.end());
	_undock_waiting.erase(ship_id);
	_dock_waiting.erase(ship_id);
	_arrival_waiting.erase(ship_id);
	WorldEvent ev;
	ev.tick = _now;
	ev.kind = Notice::SHIP_DESTROYED;
	ev.ship = ship_id;
	ev.well = old_well;
	ev.station = old_station;
	ev.value = static_cast<int32_t>(old_loc);
	emit(ev);
	_ships.erase(ship_id);
	_ship_index.erase(ship_id);
	_retired_ships.insert(ship_id);
	if (old_well_ptr && old_well_ptr->layer == Layer::L3) {
		refresh_prediction(*old_well_ptr);
	}
	return ok();
}

// ---------------------------------------------------------------------------
// 人物与位置唯一性
// ---------------------------------------------------------------------------

Status WorldSimulation::register_person(uint64_t token, Id person_id) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	if (person_id == NO_ID) {
		return fail(Status::INVALID_ARGUMENT, "invalid_person");
	}
	if (_persons.find(person_id) != _persons.end()) {
		return fail(Status::DUPLICATE, "duplicate_person");
	}
	Person person;
	person.id = person_id;
	person.location_version = 1;
	person.activity_version = 0;
	_persons.emplace(person_id, person);
	return ok();
}

Status WorldSimulation::place_person_aboard(uint64_t token, Id person_id, Id ship_id, bool as_pilot) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Person *person = find_person(person_id);
	Ship *ship = find_ship(ship_id);
	if (!person || !ship) {
		return fail(Status::NOT_FOUND, person ? "ship_not_found" : "person_not_found");
	}
	if (person->kind == PersonKind::ABOARD && person->ship == ship_id) {
		if (as_pilot) {
			if (ship->pilot != NO_ID && ship->pilot != person_id) {
				return fail(Status::INVALID_STATE, "pilot_occupied");
			}
			ship->pilot = person_id;
		}
		return ok();
	}
	if (person->kind == PersonKind::WELL_ENTITY) {
		return fail(Status::INVALID_STATE, "person_in_well_entity");
	}
	if (person->kind == PersonKind::ABOARD && person->ship != ship_id) {
		Ship *old_ship = find_ship(person->ship);
		Ship *new_ship = ship;
		if (!old_ship || old_ship->loc != LocationKind::BERTH || new_ship->loc != LocationKind::BERTH ||
			old_ship->station != new_ship->station) {
			return fail(Status::INVALID_STATE, "transfer_requires_same_station");
		}
		if (old_ship->pilot == person_id) {
			old_ship->pilot = NO_ID;
		}
	} else if (person->kind == PersonKind::STATION) {
		if (ship->loc != LocationKind::BERTH || ship->station != person->station) {
			return fail(Status::INVALID_STATE, "board_requires_docked_ship");
		}
	}
	if (as_pilot) {
		if (ship->pilot != NO_ID && ship->pilot != person_id) {
			return fail(Status::INVALID_STATE, "pilot_occupied");
		}
		ship->pilot = person_id;
	}
	person->kind = PersonKind::ABOARD;
	person->ship = ship_id;
	person->station = NO_ID;
	person->room = 0;
	person->well = NO_ID;
	person->x = 0.0;
	person->y = 0.0;
	person->busy = false;
	person->busy_until_tick = 0;
	person->location_version++;
	person->activity_version++;
	return ok();
}

Status WorldSimulation::place_person_station(uint64_t token, Id person_id, Id station_id, int32_t room,
											 int64_t busy_until_tick) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Person *person = find_person(person_id);
	Station *station = find_station(station_id);
	if (!person || !station) {
		return fail(Status::NOT_FOUND, person ? "station_not_found" : "person_not_found");
	}
	if (room < 0 || room > 1000000 || busy_until_tick < 0) {
		return fail(Status::INVALID_ARGUMENT, "invalid_room");
	}
	if (person->kind == PersonKind::ABOARD) {
		Ship *ship = find_ship(person->ship);
		if (!ship || ship->loc != LocationKind::BERTH || ship->station != station_id) {
			return fail(Status::INVALID_STATE, "leave_requires_docked_ship");
		}
		if (ship->pilot == person_id) {
			ship->pilot = NO_ID;
		}
	} else if (person->kind == PersonKind::STATION) {
		if (person->station != station_id) {
			return fail(Status::INVALID_STATE, "station_change_not_adjacent");
		}
	} else if (person->kind == PersonKind::WELL_ENTITY) {
		return fail(Status::INVALID_STATE, "person_in_well_entity");
	}
	person->kind = PersonKind::STATION;
	person->station = station_id;
	person->room = room;
	person->ship = NO_ID;
	person->well = NO_ID;
	person->x = 0.0;
	person->y = 0.0;
	person->location_version++;
	person->activity_version++;
	const bool busy = busy_until_tick > _now;
	person->busy = busy;
	person->busy_until_tick = busy ? busy_until_tick : 0;
	if (busy) {
		PendingEvent ev;
		ev.due_tick = busy_until_tick;
		ev.kind = EventKind::PERSON_WAKE;
		ev.person = person_id;
		ev.station = station_id;
		ev.well = station->well;
		ev.location_version = person->location_version;
		ev.aux = person->activity_version;
		add_event(ev);
	}
	return ok();
}

Status WorldSimulation::place_person_well(uint64_t token, Id person_id, Id well_id, double x, double y) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Person *person = find_person(person_id);
	if (!person) {
		return fail(Status::NOT_FOUND, "person_not_found");
	}
	if (_wells.find(well_id) == _wells.end()) {
		return fail(Status::NOT_FOUND, "well_not_found");
	}
	if (!finite_in(x) || !finite_in(y)) {
		return fail(Status::INVALID_ARGUMENT, "invalid_person_pose");
	}
	if (person->kind != PersonKind::NONE && person->kind != PersonKind::WELL_ENTITY) {
		return fail(Status::INVALID_STATE, "person_has_location");
	}
	person->kind = PersonKind::WELL_ENTITY;
	person->well = well_id;
	person->x = x;
	person->y = y;
	person->ship = NO_ID;
	person->station = NO_ID;
	person->room = 0;
	person->busy = false;
	person->busy_until_tick = 0;
	person->location_version++;
	person->activity_version++;
	return ok();
}

Status WorldSimulation::person_go_rest(uint64_t token, Id person_id, Id station_id, int32_t room, int64_t until_tick) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Person *person = find_person(person_id);
	Station *station = find_station(station_id);
	if (!person || !station) {
		return fail(Status::NOT_FOUND, person ? "station_not_found" : "person_not_found");
	}
	if (until_tick <= _now || until_tick > _now + kMaxFutureTicks || room < 0 || room > 1000000) {
		return fail(Status::INVALID_ARGUMENT, "invalid_rest_schedule");
	}
	if (person->kind == PersonKind::ABOARD) {
		Ship *ship = find_ship(person->ship);
		if (!ship || ship->loc != LocationKind::BERTH || ship->station != station_id) {
			return fail(Status::INVALID_STATE, "rest_requires_station");
		}
		if (ship->pilot == person_id) {
			ship->pilot = NO_ID;
		}
	} else if (person->kind != PersonKind::STATION || person->station != station_id) {
		return fail(Status::INVALID_STATE, "rest_requires_station");
	}
	person->kind = PersonKind::STATION;
	person->station = station_id;
	person->room = room;
	person->ship = NO_ID;
	person->well = NO_ID;
	person->x = 0.0;
	person->y = 0.0;
	person->busy = true;
	person->busy_until_tick = until_tick;
	person->location_version++;
	person->activity_version++;
	PendingEvent ev;
	ev.due_tick = until_tick;
	ev.kind = EventKind::PERSON_WAKE;
	ev.person = person_id;
	ev.station = station_id;
	ev.well = station->well;
	ev.location_version = person->location_version;
	ev.aux = person->activity_version;
	add_event(ev);
	return ok();
}

Status WorldSimulation::recall_person(uint64_t token, Id person_id, Id ship_id, bool as_pilot) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Person *person = find_person(person_id);
	Ship *ship = find_ship(ship_id);
	if (!person || !ship) {
		return fail(Status::NOT_FOUND, person ? "ship_not_found" : "person_not_found");
	}
	if (person->kind != PersonKind::STATION) {
		return fail(Status::INVALID_STATE, "person_not_in_station");
	}
	if (ship->loc != LocationKind::BERTH || ship->station != person->station) {
		return fail(Status::INVALID_STATE, "recall_ship_not_at_station");
	}
	if (as_pilot && ship->pilot != NO_ID && ship->pilot != person_id) {
		return fail(Status::INVALID_STATE, "pilot_occupied");
	}
	person->kind = PersonKind::ABOARD;
	person->ship = ship_id;
	person->station = NO_ID;
	person->room = 0;
	person->well = NO_ID;
	person->x = 0.0;
	person->y = 0.0;
	person->busy = false;
	person->busy_until_tick = 0;
	person->location_version++;
	person->activity_version++;
	if (as_pilot) {
		ship->pilot = person_id;
	}
	return ok();
}

// ---------------------------------------------------------------------------
// 世界级设置：玩家、关系、危险、航迹、损伤与随机流
// ---------------------------------------------------------------------------

Status WorldSimulation::set_space_player(uint64_t token, Id well_id, Id player_id, bool present) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Well *well = find_well(well_id);
	if (!well) {
		return fail(Status::NOT_FOUND, "well_not_found");
	}
	if (player_id == NO_ID) {
		return fail(Status::INVALID_ARGUMENT, "invalid_player");
	}
	auto pos = std::lower_bound(well->players.begin(), well->players.end(), player_id);
	const bool listed = pos != well->players.end() && *pos == player_id;
	if (present) {
		if (!listed) {
			if (well->players.empty()) {
				well->left_at_tick = -1;
				well->idle_since_tick = -1;
				well->cache_evicted = false;
			}
			well->players.insert(pos, player_id);
		}
	} else if (listed) {
		well->players.erase(pos);
		if (well->players.empty()) {
			well->left_at_tick = _now;
		}
	}
	return ok();
}

Status WorldSimulation::set_hostility(uint64_t token, Id org_a, Id org_b, bool hostile) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	if (org_a == NO_ID || org_b == NO_ID || (hostile && org_a == org_b)) {
		return fail(Status::INVALID_ARGUMENT, "invalid_org_pair");
	}
	if (org_a == org_b) {
		return ok();
	}
	const std::pair<Id, Id> key = org_a < org_b ? std::make_pair(org_a, org_b) : std::make_pair(org_b, org_a);
	if (hostile) {
		_hostile_pairs.insert(key);
	} else {
		_hostile_pairs.erase(key);
	}
	mark_all_l3_dirty();
	return ok();
}

Status WorldSimulation::set_well_danger(uint64_t token, Id well_id, bool danger) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Well *well = find_well(well_id);
	if (!well) {
		return fail(Status::NOT_FOUND, "well_not_found");
	}
	well->danger = danger;
	if (danger) {
		well->safe_steps = 0;
		if (well->layer == Layer::L3) {
			well->forced_wake = true;
		}
	} else {
		well->forced_wake = false;
	}
	return ok();
}

Status WorldSimulation::set_trajectory(uint64_t token, Id ship_id, double vx, double vy, int64_t end_tick) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Ship *ship = find_ship(ship_id);
	if (!ship) {
		return fail(Status::NOT_FOUND, "ship_not_found");
	}
	if (ship->loc != LocationKind::FLYING) {
		return fail(Status::INVALID_STATE, "ship_not_flying");
	}
	Well *well = find_well(ship->well);
	if (!well || well->layer != Layer::L3) {
		return fail(Status::INVALID_STATE, "well_not_in_trajectory_layer");
	}
	if (is_active_order(ship->order.phase)) {
		return fail(Status::INVALID_STATE, "order_owns_trajectory");
	}
	if (!finite_in(vx) || !finite_in(vy) || end_tick < -1 || end_tick > _now + kMaxFutureTicks ||
		(end_tick >= 0 && end_tick <= _now)) {
		return fail(Status::INVALID_ARGUMENT, "invalid_trajectory");
	}
	const Position anchor = ship_position_at(*ship, _now);
	ship->traj_valid = true;
	ship->traj_version++;
	ship->traj_start_tick = _now;
	ship->traj_x = anchor.x;
	ship->traj_y = anchor.y;
	ship->traj_vx = vx;
	ship->traj_vy = vy;
	ship->traj_end_tick = end_tick;
	on_ship_changed(*ship);
	return ok();
}

Status WorldSimulation::set_trajectory_to(uint64_t token, Id ship_id, double x, double y, double speed) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Ship *ship = find_ship(ship_id);
	if (!ship) {
		return fail(Status::NOT_FOUND, "ship_not_found");
	}
	if (ship->loc != LocationKind::FLYING) {
		return fail(Status::INVALID_STATE, "ship_not_flying");
	}
	Well *well = find_well(ship->well);
	if (!well || well->layer != Layer::L3) {
		return fail(Status::INVALID_STATE, "well_not_in_trajectory_layer");
	}
	if (is_active_order(ship->order.phase)) {
		return fail(Status::INVALID_STATE, "order_owns_trajectory");
	}
	if (!finite_in(x) || !finite_in(y) || !finite_in(speed, 1.0e6) || speed <= 0.0) {
		return fail(Status::INVALID_ARGUMENT, "invalid_trajectory_target");
	}
	const Position anchor = ship_position_at(*ship, _now);
	const double dx = x - anchor.x;
	const double dy = y - anchor.y;
	const double dist = std::hypot(dx, dy);
	double vx = 0.0;
	double vy = 0.0;
	int64_t end_tick = _now + 1;
	if (dist > 1.0e-9) {
		vx = dx / dist * speed;
		vy = dy / dist * speed;
		const double ticks = std::ceil(dist / speed * 60.0);
		if (!std::isfinite(ticks) || ticks > double(kMaxFutureTicks)) {
			return fail(Status::LIMIT_EXCEEDED, "trajectory_too_long");
		}
		end_tick = _now + std::max<int64_t>(1, static_cast<int64_t>(ticks));
	}
	ship->traj_valid = true;
	ship->traj_version++;
	ship->traj_start_tick = _now;
	ship->traj_x = anchor.x;
	ship->traj_y = anchor.y;
	ship->traj_vx = vx;
	ship->traj_vy = vy;
	ship->traj_end_tick = end_tick;
	on_ship_changed(*ship);
	return ok();
}

Status WorldSimulation::set_ship_pose(uint64_t token, Id ship_id, double x, double y, double vx, double vy) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Ship *ship = find_ship(ship_id);
	if (!ship) {
		return fail(Status::NOT_FOUND, "ship_not_found");
	}
	if (ship->loc != LocationKind::FLYING) {
		return fail(Status::INVALID_STATE, "ship_not_flying");
	}
	Well *well = find_well(ship->well);
	if (!well || well->layer == Layer::L3) {
		return fail(Status::INVALID_STATE, "well_in_trajectory_layer");
	}
	if (!finite_in(x) || !finite_in(y) || !finite_in(vx) || !finite_in(vy)) {
		return fail(Status::INVALID_ARGUMENT, "invalid_ship_pose");
	}
	ship->x = x;
	ship->y = y;
	ship->vx = vx;
	ship->vy = vy;
	return ok();
}

Status WorldSimulation::set_ship_poses_batch(uint64_t token, const Id *ids, const double *xs, const double *ys,
											  const double *vxs, const double *vys, size_t count) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	if (count > 0 && (!ids || !xs || !ys || !vxs || !vys)) {
		return fail(Status::INVALID_ARGUMENT, "invalid_ship_poses");
	}
	// 先完整校验再提交，任一非法项拒绝整批且不留下半更新。
	for (size_t i = 0; i < count; ++i) {
		if (ids[i] == NO_ID) {
			return fail(Status::NOT_FOUND, "ship_not_found");
		}
		const Ship *ship = find_ship(ids[i]);
		if (!ship) {
			return fail(Status::NOT_FOUND, "ship_not_found");
		}
		if (ship->loc != LocationKind::FLYING) {
			return fail(Status::INVALID_STATE, "ship_not_flying");
		}
		const Well *well = find_well(ship->well);
		if (!well || well->layer == Layer::L3) {
			return fail(Status::INVALID_STATE, "well_in_trajectory_layer");
		}
		if (!finite_in(xs[i]) || !finite_in(ys[i]) || !finite_in(vxs[i]) || !finite_in(vys[i])) {
			return fail(Status::INVALID_ARGUMENT, "invalid_ship_pose");
		}
	}
	for (size_t i = 0; i < count; ++i) {
		Ship *ship = find_ship(ids[i]);
		ship->x = xs[i];
		ship->y = ys[i];
		ship->vx = vxs[i];
		ship->vy = vys[i];
	}
	return ok();
}

Status WorldSimulation::apply_ship_damage(uint64_t token, Id ship_id, double shield_damage, double heat_gain) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Ship *ship = find_ship(ship_id);
	if (!ship) {
		return fail(Status::NOT_FOUND, "ship_not_found");
	}
	if (!finite_in(shield_damage) || shield_damage < 0.0 || !finite_in(heat_gain)) {
		return fail(Status::INVALID_ARGUMENT, "invalid_damage");
	}
	advance_ship_resources(*ship, _now);
	ship->shield = std::max(0.0, ship->shield - shield_damage);
	ship->heat = std::min(ship->heat_max, std::max(0.0, ship->heat + heat_gain));
	if (shield_damage > 0.0) {
		ship->last_damage_tick = _now;
	}
	return ok();
}

Status WorldSimulation::next_random(uint64_t token, Id ship_id, uint32_t purpose, double &out) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	if (!find_ship(ship_id)) {
		return fail(Status::NOT_FOUND, "ship_not_found");
	}
	const std::pair<Id, uint32_t> key = {ship_id, purpose};
	auto it = _rng_states.find(key);
	uint64_t state;
	if (it == _rng_states.end()) {
		state = mix64(_seed ^ (ship_id * 0x9E3779B97F4A7C15ULL) ^ (uint64_t(purpose) * 0xD1B54A32D192ED03ULL));
	} else {
		state = it->second;
	}
	state = mix64(state);
	_rng_states[key] = state;
	out = double(state >> 11) * (1.0 / 9007199254740992.0);
	return ok();
}

// ---------------------------------------------------------------------------
// 调船/靠泊/跃迁命令
// ---------------------------------------------------------------------------

Status WorldSimulation::install_order(Ship &ship, OrderPhase phase, Id station, Id fallback, Id task_id, int64_t) {
	ship.order_version++;
	Order order;
	order.id = _next_order_id++;
	order.phase = phase;
	order.dest_station = station;
	order.fallback_station = fallback;
	const Station *dest = station != NO_ID ? find_station(station) : nullptr;
	order.dest_well = dest ? dest->well : NO_ID;
	order.task_id = task_id;
	ship.order = order;
	purge_ship_order_events(ship.id);
	_undock_waiting.erase(ship.id);
	_dock_waiting.erase(ship.id);
	return ok();
}

Status WorldSimulation::order_move_to_station(uint64_t token, Id ship_id, Id station_id, Id task_id,
											  Id fallback_station) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Ship *ship = find_ship(ship_id);
	if (!ship) {
		return fail(Status::NOT_FOUND, "ship_not_found");
	}
	Station *dest = find_station(station_id);
	if (!dest) {
		return fail(Status::NOT_FOUND, "station_not_found");
	}
	if (fallback_station != NO_ID) {
		Station *fb = find_station(fallback_station);
		if (!fb || fb->well != dest->well || fb->id == dest->id) {
			return fail(Status::INVALID_ARGUMENT, "invalid_fallback_station");
		}
	}
	if (ship->loc == LocationKind::TRANSIT) {
		return fail(Status::INVALID_STATE, "in_transit");
	}
	if (ship->loc == LocationKind::BERTH) {
		install_order(*ship, OrderPhase::WAIT_UNDOCK, dest->id, fallback_station, task_id, _now);
		ship->order.dest_well = dest->well;
		clear_block(*ship);
		_undock_waiting.insert(ship->id);
		return ok();
	}
	Well *well = find_well(ship->well);
	if (!well) {
		return fail(Status::INVALID_STATE, "ship_well_missing");
	}
	if (dest->well != ship->well) {
		if (ship->jump_range_hops < 1) {
			return fail(Status::NO_ROUTE, "jump_range_insufficient");
		}
		Id chosen_gate = NO_ID;
		for (const auto &kv : _gates) {
			if (kv.second.well == ship->well && find_link(kv.second.id, dest->well)) {
				chosen_gate = kv.second.id;
				break;
			}
		}
		if (chosen_gate == NO_ID) {
			return fail(Status::NO_ROUTE, "no_gate_route");
		}
		install_order(*ship, OrderPhase::TO_GATE, dest->id, fallback_station, task_id, _now);
		ship->order.dest_well = dest->well;
		ship->order.gate = chosen_gate;
	} else {
		install_order(*ship, OrderPhase::DOCKING, dest->id, fallback_station, task_id, _now);
		ship->order.dest_well = dest->well;
	}
	clear_block(*ship);
	if (well->layer == Layer::L3) {
		plan_route(*ship, *well, _now);
		on_ship_changed(*ship);
	}
	return ok();
}

Status WorldSimulation::order_dock(uint64_t token, Id ship_id, Id station_id, Id task_id, Id fallback_station) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Ship *ship = find_ship(ship_id);
	if (!ship) {
		return fail(Status::NOT_FOUND, "ship_not_found");
	}
	if (ship->loc != LocationKind::FLYING) {
		return fail(Status::INVALID_STATE, "ship_not_flying");
	}
	Station *dest = find_station(station_id);
	if (!dest) {
		return fail(Status::NOT_FOUND, "station_not_found");
	}
	if (dest->well != ship->well) {
		return fail(Status::NO_ROUTE, "station_in_other_well");
	}
	if (fallback_station != NO_ID) {
		Station *fb = find_station(fallback_station);
		if (!fb || fb->well != dest->well || fb->id == dest->id) {
			return fail(Status::INVALID_ARGUMENT, "invalid_fallback_station");
		}
	}
	Well *well = find_well(ship->well);
	if (!well) {
		return fail(Status::INVALID_STATE, "ship_well_missing");
	}
	install_order(*ship, OrderPhase::DOCKING, dest->id, fallback_station, task_id, _now);
	ship->order.dest_well = dest->well;
	clear_block(*ship);
	if (well->layer == Layer::L3) {
		plan_route(*ship, *well, _now);
		on_ship_changed(*ship);
	}
	return ok();
}

Status WorldSimulation::order_undock(uint64_t token, Id ship_id, Id task_id) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Ship *ship = find_ship(ship_id);
	if (!ship) {
		return fail(Status::NOT_FOUND, "ship_not_found");
	}
	if (ship->loc != LocationKind::BERTH) {
		return fail(Status::INVALID_STATE, "ship_not_berthed");
	}
	Station *station = find_station(ship->station);
	if (!station) {
		return fail(Status::INVALID_STATE, "station_missing");
	}
	install_order(*ship, OrderPhase::WAIT_UNDOCK, NO_ID, NO_ID, task_id, _now);
	ship->order.dest_well = station->well;
	clear_block(*ship);
	_undock_waiting.insert(ship->id);
	return ok();
}

Status WorldSimulation::cancel_order(uint64_t token, Id ship_id) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Ship *ship = find_ship(ship_id);
	if (!ship) {
		return fail(Status::NOT_FOUND, "ship_not_found");
	}
	if (!is_active_order(ship->order.phase)) {
		return fail(Status::INVALID_STATE, "no_active_order");
	}
	const OrderPhase old_phase = ship->order.phase;
	ship->order_version++;
	ship->order.phase = OrderPhase::CANCELLED;
	clear_block(*ship);
	purge_ship_order_events(ship->id);
	_undock_waiting.erase(ship->id);
	_dock_waiting.erase(ship->id);
	WorldEvent ev;
	ev.tick = _now;
	ev.kind = Notice::ORDER_CANCELLED;
	ev.ship = ship->id;
	ev.order = ship->order.id;
	ev.other = ship->order.task_id;
	ev.value = static_cast<int32_t>(old_phase);
	emit(ev);
	return ok();
}

Status WorldSimulation::resolve_transit(uint64_t token, Id ship_id, Id well_id, Id gate_id) {
	if (!holds_writer(token)) {
		return fail(Status::STALE_WRITER, "stale_writer");
	}
	Ship *ship = find_ship(ship_id);
	if (!ship) {
		return fail(Status::NOT_FOUND, "ship_not_found");
	}
	if (ship->loc != LocationKind::TRANSIT || !ship->transit_suspended) {
		return fail(Status::INVALID_STATE, "ship_not_suspended");
	}
	if (_wells.find(well_id) == _wells.end()) {
		return fail(Status::NOT_FOUND, "well_not_found");
	}
	Gate *gate = find_gate(gate_id);
	if (!gate || gate->well != well_id) {
		return fail(Status::INVALID_ARGUMENT, "gate_not_in_well");
	}
	ship->to_well = well_id;
	ship->to_gate = gate_id;
	ship->transit_suspended = false;
	ship->transit_waiting = false;
	ship->arrive_tick = _now + 1;
	ship->fallback_well = NO_ID;
	ship->fallback_gate = NO_ID;
	PendingEvent ev;
	ev.due_tick = _now + 1;
	ev.kind = EventKind::JUMP_COMPLETE;
	ev.ship = ship->id;
	ev.well = well_id;
	ev.gate = gate_id;
	ev.location_version = ship->location_version;
	ev.aux = ship->transit_serial;
	add_event(ev);
	return ok();
}

// ---------------------------------------------------------------------------
// 核心推进：L4 动作、事件、分层与交接
// ---------------------------------------------------------------------------

void WorldSimulation::plan_route(Ship &ship, Well &well, int64_t tick) {
	Order &order = ship.order;
	if (order.phase != OrderPhase::DOCKING && order.phase != OrderPhase::TO_GATE) {
		return;
	}
	const Position anchor = ship_position_at(ship, tick);
	const double speed = ship.cruise_speed;
	PendingEvent ev;
	ev.ship = ship.id;
	ev.well = well.id;
	ev.order = order.id;
	ev.order_version = ship.order_version;
	ev.action_seq = ship.action_seq;
	ev.location_version = ship.location_version;
	if (order.phase == OrderPhase::DOCKING) {
		Station *st = find_station(order.dest_station);
		if (!st || st->well != well.id) {
			emit_blocked(ship, BlockCode::DEST_GONE, order.dest_station, tick);
			return;
		}
		const double dx = st->x - anchor.x;
		const double dy = st->y - anchor.y;
		const double dist = std::hypot(dx, dy);
		double vx = 0.0;
		double vy = 0.0;
		int64_t due = tick + 1;
		if (dist > st->dock_radius) {
			const double approach = std::max(0.0, st->dock_radius - 1.0);
			const double travel = dist - approach;
			if (travel <= 1.0e-9) {
				due = tick + 1;
			} else {
				const double ticks = std::ceil(travel / speed * 60.0);
				if (!std::isfinite(ticks) || ticks > double(kMaxFutureTicks)) {
					emit_blocked(ship, BlockCode::NO_ROUTE, order.dest_station, tick);
					return;
				}
				vx = dx / dist * speed;
				vy = dy / dist * speed;
				due = tick + std::max<int64_t>(1, static_cast<int64_t>(ticks));
			}
		}
		ship.traj_valid = true;
		ship.traj_version++;
		ship.traj_start_tick = tick;
		ship.traj_x = anchor.x;
		ship.traj_y = anchor.y;
		ship.traj_vx = vx;
		ship.traj_vy = vy;
		ship.traj_end_tick = due;
		clear_block(ship);
		ev.due_tick = due;
		ev.kind = EventKind::DOCK_ARRIVAL;
		ev.station = st->id;
		ev.trajectory_version = ship.traj_version;
		add_event(ev);
		return;
	}
	Gate *gate = find_gate(order.gate);
	if (!gate || gate->well != well.id) {
		emit_blocked(ship, BlockCode::GATE_MISSING, order.gate, tick);
		return;
	}
	if (!find_link(gate->id, order.dest_well)) {
		emit_blocked(ship, BlockCode::NO_ROUTE, order.dest_well, tick);
		return;
	}
	const double dx = gate->x - anchor.x;
	const double dy = gate->y - anchor.y;
	const double dist = std::hypot(dx, dy);
	double vx = 0.0;
	double vy = 0.0;
	int64_t due = tick + 1;
	if (dist > gate->radius) {
		const double travel = dist - gate->radius * 0.98;
		if (travel > 1.0e-9) {
			const double ticks = std::ceil(travel / speed * 60.0);
			if (!std::isfinite(ticks) || ticks > double(kMaxFutureTicks)) {
				emit_blocked(ship, BlockCode::NO_ROUTE, order.dest_well, tick);
				return;
			}
			vx = dx / dist * speed;
			vy = dy / dist * speed;
			due = tick + std::max<int64_t>(1, static_cast<int64_t>(ticks));
		}
	}
	ship.traj_valid = true;
	ship.traj_version++;
	ship.traj_start_tick = tick;
	ship.traj_x = anchor.x;
	ship.traj_y = anchor.y;
	ship.traj_vx = vx;
	ship.traj_vy = vy;
	ship.traj_end_tick = due;
	clear_block(ship);
	ev.due_tick = due;
	ev.kind = EventKind::GATE_ARRIVAL;
	ev.gate = gate->id;
	ev.trajectory_version = ship.traj_version;
	add_event(ev);
}

bool WorldSimulation::divert_or_block(Ship &ship, BlockCode code, Id id, int64_t tick) {
	Order &order = ship.order;
	if ((code == BlockCode::STATION_CLOSED || code == BlockCode::DEST_GONE) && order.fallback_station != NO_ID) {
		Station *fb = find_station(order.fallback_station);
		if (fb && fb->well == ship.well && fb->id != order.dest_station) {
			order.dest_station = fb->id;
			order.fallback_station = NO_ID;
			ship.order_version++;
			ship.action_seq++;
			clear_block(ship);
			_dock_waiting.erase(ship.id);
			Well *well = find_well(ship.well);
			if (well && well->layer == Layer::L3) {
				plan_route(ship, *well, tick);
				on_ship_changed(ship, tick);
			}
			return false;
		}
	}
	emit_blocked(ship, code, id, tick);
	if (ship.loc == LocationKind::FLYING) {
		Well *well = find_well(ship.well);
		if (well && well->layer == Layer::L3) {
			_dock_waiting.insert(ship.id);
		}
	}
	return false;
}

bool WorldSimulation::try_dock(Ship &ship, int64_t tick, bool from_arrival) {
	if (ship.loc != LocationKind::FLYING || ship.order.phase != OrderPhase::DOCKING) {
		return false;
	}
	Station *st = find_station(ship.order.dest_station);
	if (!st || st->well != ship.well) {
		return divert_or_block(ship, BlockCode::DEST_GONE, ship.order.dest_station, tick);
	}
	const Position pos = ship_position_at(ship, tick);
	if (std::hypot(pos.x - st->x, pos.y - st->y) > st->dock_radius) {
		if (from_arrival) {
			emit_blocked(ship, BlockCode::NOT_IN_RANGE, st->id, tick);
		}
		return false;
	}
	if (!st->open) {
		return divert_or_block(ship, BlockCode::STATION_CLOSED, st->id, tick);
	}
	int32_t slot = -1;
	for (int32_t i = 0; i < st->berth_capacity; ++i) {
		if (st->berths[static_cast<size_t>(i)] == NO_ID) {
			slot = i;
			break;
		}
	}
	if (slot < 0) {
		emit_blocked(ship, BlockCode::NO_BERTH, st->id, tick);
		Well *well = find_well(ship.well);
		if (well && well->layer == Layer::L3) {
			_dock_waiting.insert(ship.id);
		}
		return false;
	}
	Well *well = find_well(ship.well);
	if (!well) {
		return false;
	}
	const Id well_id = well->id;
	remove_from_well(ship, *well, tick);
	st->berths[static_cast<size_t>(slot)] = ship.id;
	ship.loc = LocationKind::BERTH;
	ship.station = st->id;
	ship.berth = slot;
	ship.well = NO_ID;
	ship.x = st->x;
	ship.y = st->y;
	ship.vx = 0.0;
	ship.vy = 0.0;
	ship.traj_valid = false;
	ship.traj_version++;
	ship.location_version++;
	ship.action_seq++;
	ship.order.phase = OrderPhase::COMPLETED;
	clear_block(ship);
	_dock_waiting.erase(ship.id);
	_report.work.docks++;
	WorldEvent notice;
	notice.tick = tick;
	notice.kind = Notice::SHIP_DOCKED;
	notice.well = well_id;
	notice.ship = ship.id;
	notice.station = st->id;
	notice.order = ship.order.id;
	notice.other = ship.order.task_id;
	notice.value = slot;
	emit(notice);
	emit_order_completed(ship, st->id, tick);
	if (well->layer == Layer::L3) {
		refresh_prediction(*well);
	}
	return true;
}

bool WorldSimulation::try_gate(Ship &ship, int64_t tick) {
	if (ship.loc != LocationKind::FLYING || ship.order.phase != OrderPhase::TO_GATE) {
		return false;
	}
	Gate *gate = find_gate(ship.order.gate);
	if (!gate || gate->well != ship.well) {
		emit_blocked(ship, BlockCode::GATE_MISSING, ship.order.gate, tick);
		return false;
	}
	GateLink *link = find_link(gate->id, ship.order.dest_well);
	if (!link) {
		emit_blocked(ship, BlockCode::NO_ROUTE, ship.order.dest_well, tick);
		return false;
	}
	const Position pos = ship_position_at(ship, tick);
	if (std::hypot(pos.x - gate->x, pos.y - gate->y) > gate->radius) {
		return false;
	}
	Well *well = find_well(ship.well);
	if (!well) {
		return false;
	}
	begin_jump(ship, *well, *gate, *link, tick);
	return true;
}

bool WorldSimulation::begin_jump(Ship &ship, Well &well, Gate &gate, const GateLink &link, int64_t tick) {
	const int64_t jump_steps = link.jump_steps > 0 ? link.jump_steps : _options.jump_steps;
	if (jump_steps < 1 || jump_steps > kMaxFutureTicks) {
		emit_blocked(ship, BlockCode::NO_ROUTE, link.dest_well, tick);
		return false;
	}
	const Id from_well = well.id;
	remove_from_well(ship, well, tick);
	ship.loc = LocationKind::TRANSIT;
	ship.from_well = from_well;
	ship.to_well = link.dest_well;
	ship.from_gate = gate.id;
	ship.to_gate = link.dest_gate;
	ship.fallback_well = link.fallback_well;
	ship.fallback_gate = link.fallback_gate;
	ship.depart_tick = tick;
	ship.arrive_tick = tick + jump_steps;
	ship.transit_serial = _next_transit_serial++;
	ship.transit_waiting = false;
	ship.transit_suspended = false;
	ship.arrival_hold_steps = 0;
	ship.well = NO_ID;
	ship.station = NO_ID;
	ship.berth = -1;
	ship.x = 0.0;
	ship.y = 0.0;
	ship.vx = 0.0;
	ship.vy = 0.0;
	ship.traj_valid = false;
	ship.traj_version++;
	ship.location_version++;
	ship.action_seq++;
	ship.order.phase = OrderPhase::TRANSIT;
	clear_block(ship);
	_dock_waiting.erase(ship.id);
	PendingEvent ev;
	ev.due_tick = ship.arrive_tick;
	ev.kind = EventKind::JUMP_COMPLETE;
	ev.ship = ship.id;
	ev.well = ship.to_well;
	ev.gate = ship.to_gate;
	ev.order = ship.order.id;
	ev.order_version = ship.order_version;
	ev.action_seq = ship.action_seq;
	ev.location_version = ship.location_version;
	ev.aux = ship.transit_serial;
	add_event(ev);
	_report.work.jumps_started++;
	WorldEvent notice;
	notice.tick = tick;
	notice.kind = Notice::JUMP_STARTED;
	notice.ship = ship.id;
	notice.well = from_well;
	notice.other = ship.to_well;
	notice.gate = gate.id;
	notice.order = ship.order.id;
	notice.amount = ship.arrive_tick;
	emit(notice);
	if (well.layer == Layer::L3) {
		refresh_prediction(well);
	}
	return true;
}

bool WorldSimulation::complete_arrival(Ship &ship, int64_t tick) {
	Well *dest_well = find_well(ship.to_well);
	Gate *dest_gate = find_gate(ship.to_gate);
	if (!dest_well || !dest_gate || dest_gate->well != ship.to_well) {
		Gate *fb_gate = ship.fallback_gate != NO_ID ? find_gate(ship.fallback_gate) : nullptr;
		if (fb_gate && ship.fallback_well != NO_ID && _wells.find(ship.fallback_well) != _wells.end() &&
			fb_gate->well == ship.fallback_well) {
			ship.to_well = ship.fallback_well;
			ship.to_gate = ship.fallback_gate;
			ship.fallback_well = NO_ID;
			ship.fallback_gate = NO_ID;
		} else {
			ship.transit_waiting = false;
			ship.transit_suspended = true;
			_arrival_waiting.erase(ship.id);
			WorldEvent notice;
			notice.tick = tick;
			notice.kind = Notice::JUMP_SUSPENDED;
			notice.ship = ship.id;
			notice.well = ship.to_well;
			notice.gate = ship.to_gate;
			notice.order = ship.order.id;
			notice.other = ship.order.task_id;
			notice.amount = ship.arrive_tick;
			emit(notice);
			return false;
		}
		dest_well = find_well(ship.to_well);
		dest_gate = find_gate(ship.to_gate);
		if (!dest_well || !dest_gate) {
			ship.transit_waiting = false;
			ship.transit_suspended = true;
			_arrival_waiting.erase(ship.id);
			WorldEvent notice;
			notice.tick = tick;
			notice.kind = Notice::JUMP_SUSPENDED;
			notice.ship = ship.id;
			notice.well = ship.to_well;
			notice.gate = ship.to_gate;
			notice.order = ship.order.id;
			notice.other = ship.order.task_id;
			notice.amount = ship.arrive_tick;
			emit(notice);
			return false;
		}
	}
	const int32_t used = _arrivals_this_step[ship.to_well];
	if (used >= _options.exit_capacity) {
		ship.transit_waiting = true;
		_arrival_waiting.insert(ship.id);
		return false;
	}
	_arrivals_this_step[ship.to_well] = used + 1;
	const Id to_well_id = dest_well->id;
	const Id to_gate_id = dest_gate->id;
	ship.transit_waiting = false;
	ship.transit_suspended = false;
	ship.from_well = NO_ID;
	ship.from_gate = NO_ID;
	ship.fallback_well = NO_ID;
	ship.fallback_gate = NO_ID;
	ship.x = dest_gate->x;
	ship.y = dest_gate->y;
	ship.vx = 0.0;
	ship.vy = 0.0;
	insert_into_well(ship, *dest_well);
	ship.location_version++;
	ship.action_seq++;
	ship.traj_valid = false;
	ship.traj_version++;
	if (dest_well->layer == Layer::L3) {
		ship.traj_valid = true;
		ship.traj_start_tick = tick;
		ship.traj_x = ship.x;
		ship.traj_y = ship.y;
		ship.traj_vx = 0.0;
		ship.traj_vy = 0.0;
		ship.traj_end_tick = -1;
	}
	_arrival_waiting.erase(ship.id);
	if (ship.order.phase == OrderPhase::TRANSIT) {
		if (ship.order.dest_station != NO_ID && ship.order.dest_well == to_well_id) {
			ship.order.phase = OrderPhase::DOCKING;
			clear_block(ship);
			if (dest_well->layer == Layer::L3) {
				plan_route(ship, *dest_well, tick);
			}
		} else {
			ship.order.phase = OrderPhase::COMPLETED;
			emit_order_completed(ship, ship.order.dest_station, tick);
		}
	}
	_report.work.jump_arrivals++;
	WorldEvent notice;
	notice.tick = tick;
	notice.kind = Notice::JUMP_ARRIVED;
	notice.ship = ship.id;
	notice.well = to_well_id;
	notice.gate = to_gate_id;
	notice.order = ship.order.id;
	notice.other = ship.order.task_id;
	notice.amount = ship.arrival_hold_steps;
	emit(notice);
	if (dest_well->layer == Layer::L3) {
		on_ship_changed(ship, tick);
	}
	return true;
}

bool WorldSimulation::try_undock(Ship &ship, int64_t tick) {
	if (ship.loc != LocationKind::BERTH || ship.order.phase != OrderPhase::WAIT_UNDOCK) {
		return true;
	}
	Station *station = find_station(ship.station);
	if (!station) {
		emit_blocked(ship, BlockCode::DEST_GONE, ship.station, tick);
		return false;
	}
	if (ship.order.dest_station != NO_ID && ship.order.dest_station == ship.station) {
		ship.order.phase = OrderPhase::COMPLETED;
		clear_block(ship);
		emit_order_completed(ship, ship.station, tick);
		return true;
	}
	if (ship.pilot == NO_ID) {
		emit_blocked(ship, BlockCode::NO_PILOT, NO_ID, tick);
		return false;
	}
	Person *pilot = find_person(ship.pilot);
	if (!pilot || pilot->kind != PersonKind::ABOARD || pilot->ship != ship.id) {
		emit_blocked(ship, BlockCode::NO_PILOT, ship.pilot, tick);
		return false;
	}
	if (!ship.cargo_ready) {
		emit_blocked(ship, BlockCode::CARGO_NOT_READY, NO_ID, tick);
		return false;
	}
	if (!station->open) {
		emit_blocked(ship, BlockCode::STATION_CLOSED, station->id, tick);
		return false;
	}
	Well *well = find_well(station->well);
	if (!well) {
		emit_blocked(ship, BlockCode::DEST_GONE, station->id, tick);
		return false;
	}
	if (ship.berth < 0 || ship.berth >= station->berth_capacity ||
		station->berths[static_cast<size_t>(ship.berth)] != ship.id) {
		emit_blocked(ship, BlockCode::DEST_GONE, station->id, tick);
		return false;
	}
	Id chosen_gate = NO_ID;
	if (ship.order.dest_station != NO_ID && ship.order.dest_well != station->well) {
		if (ship.jump_range_hops < 1) {
			emit_blocked(ship, BlockCode::NO_ROUTE, ship.order.dest_well, tick);
			return false;
		}
		for (const auto &kv : _gates) {
			if (kv.second.well == station->well && find_link(kv.second.id, ship.order.dest_well)) {
				chosen_gate = kv.second.id;
				break;
			}
		}
		if (chosen_gate == NO_ID) {
			emit_blocked(ship, BlockCode::NO_ROUTE, ship.order.dest_well, tick);
			return false;
		}
	}
	station->berths[static_cast<size_t>(ship.berth)] = NO_ID;
	ship.station = NO_ID;
	ship.berth = -1;
	ship.x = station->x + station->exit_offset_x;
	ship.y = station->y + station->exit_offset_y;
	ship.vx = 0.0;
	ship.vy = 0.0;
	ship.traj_valid = false;
	ship.traj_version++;
	insert_into_well(ship, *well);
	ship.location_version++;
	ship.action_seq++;
	clear_block(ship);
	_report.work.undocks++;
	if (ship.order.dest_station == NO_ID) {
		ship.order.phase = OrderPhase::COMPLETED;
		if (well->layer == Layer::L3) {
			ship.traj_valid = true;
			ship.traj_start_tick = tick;
			ship.traj_x = ship.x;
			ship.traj_y = ship.y;
			ship.traj_vx = 0.0;
			ship.traj_vy = 0.0;
			ship.traj_end_tick = -1;
		}
	} else if (well->id == ship.order.dest_well) {
		ship.order.phase = OrderPhase::DOCKING;
	} else {
		ship.order.phase = OrderPhase::TO_GATE;
		ship.order.gate = chosen_gate;
	}
	WorldEvent notice;
	notice.tick = tick;
	notice.kind = Notice::SHIP_UNDOCKED;
	notice.well = well->id;
	notice.ship = ship.id;
	notice.station = station->id;
	notice.order = ship.order.id;
	notice.other = ship.order.task_id;
	emit(notice);
	if (ship.order.phase == OrderPhase::COMPLETED) {
		emit_order_completed(ship, NO_ID, tick);
	} else if (well->layer == Layer::L3) {
		plan_route(ship, *well, tick);
	}
	if (well->layer == Layer::L3) {
		on_ship_changed(ship, tick);
	}
	return true;
}

bool WorldSimulation::process_person_wake(const PendingEvent &ev, int64_t tick) {
	Person *person = find_person(ev.person);
	if (!person || person->kind != PersonKind::STATION || !person->busy ||
		person->location_version != ev.location_version || person->activity_version != ev.aux) {
		return false;
	}
	person->busy = false;
	person->busy_until_tick = 0;
	_report.work.person_wakes++;
	WorldEvent notice;
	notice.tick = tick;
	notice.kind = Notice::PERSON_ACTIVITY_ENDED;
	notice.person = person->id;
	notice.station = person->station;
	notice.well = ev.well;
	notice.value = person->room;
	notice.amount = tick;
	emit(notice);
	return true;
}

bool WorldSimulation::process_dock_arrival(const PendingEvent &ev, int64_t tick) {
	Ship *ship = find_ship(ev.ship);
	if (!ship || ship->loc != LocationKind::FLYING || ship->well != ev.well) {
		return false;
	}
	Well *well = find_well(ev.well);
	if (!well || well->layer != Layer::L3) {
		return false;
	}
	if (ship->location_version != ev.location_version || ship->traj_version != ev.trajectory_version ||
		ship->order.id != ev.order || ship->order_version != ev.order_version || ship->action_seq != ev.action_seq ||
		ship->order.phase != OrderPhase::DOCKING || ship->order.dest_station != ev.station) {
		return false;
	}
	try_dock(*ship, tick, true);
	return true;
}

bool WorldSimulation::process_gate_arrival(const PendingEvent &ev, int64_t tick) {
	Ship *ship = find_ship(ev.ship);
	if (!ship || ship->loc != LocationKind::FLYING || ship->well != ev.well) {
		return false;
	}
	Well *well = find_well(ev.well);
	if (!well || well->layer != Layer::L3) {
		return false;
	}
	if (ship->location_version != ev.location_version || ship->traj_version != ev.trajectory_version ||
		ship->order.id != ev.order || ship->order_version != ev.order_version || ship->action_seq != ev.action_seq ||
		ship->order.phase != OrderPhase::TO_GATE || ship->order.gate != ev.gate) {
		return false;
	}
	Gate *gate = find_gate(ship->order.gate);
	if (!gate || gate->well != well->id) {
		emit_blocked(*ship, BlockCode::GATE_MISSING, ship->order.gate, tick);
		return true;
	}
	GateLink *link = find_link(gate->id, ship->order.dest_well);
	if (!link) {
		emit_blocked(*ship, BlockCode::NO_ROUTE, ship->order.dest_well, tick);
		return true;
	}
	const Position pos = ship_position_at(*ship, tick);
	if (std::hypot(pos.x - gate->x, pos.y - gate->y) > gate->radius) {
		emit_blocked(*ship, BlockCode::NOT_IN_RANGE, gate->id, tick);
		return true;
	}
	begin_jump(*ship, *well, *gate, *link, tick);
	return true;
}

bool WorldSimulation::process_jump_complete(const PendingEvent &ev, int64_t tick) {
	Ship *ship = find_ship(ev.ship);
	if (!ship || ship->loc != LocationKind::TRANSIT || ship->transit_serial != ev.aux ||
		ship->location_version != ev.location_version || tick < ship->arrive_tick || ship->transit_suspended) {
		return false;
	}
	complete_arrival(*ship, tick);
	return true;
}

void WorldSimulation::process_events(int64_t tick) {
	std::vector<PendingEvent> due;
	size_t count = 0;
	while (count < _events.size() && _events[count].due_tick <= tick) {
		due.push_back(_events[count]);
		++count;
	}
	_events.erase(_events.begin(), _events.begin() + static_cast<std::ptrdiff_t>(count));
	for (const PendingEvent &ev : due) {
		_report.work.events_processed++;
		bool valid = false;
		switch (ev.kind) {
		case EventKind::PERSON_WAKE:
			valid = process_person_wake(ev, tick);
			break;
		case EventKind::DOCK_ARRIVAL:
			valid = process_dock_arrival(ev, tick);
			break;
		case EventKind::GATE_ARRIVAL:
			valid = process_gate_arrival(ev, tick);
			break;
		case EventKind::JUMP_COMPLETE:
			valid = process_jump_complete(ev, tick);
			break;
		}
		if (!valid) {
			_report.work.events_stale++;
			WorldEvent notice;
			notice.tick = tick;
			notice.kind = Notice::STALE_EVENT_IGNORED;
			notice.ship = ev.ship;
			notice.person = ev.person;
			notice.well = ev.well;
			notice.other = ev.id;
			notice.value = static_cast<int32_t>(ev.kind);
			notice.amount = ev.due_tick;
			emit(notice);
		}
	}
}

void WorldSimulation::process_undock(int64_t tick) {
	if (_undock_waiting.empty()) {
		return;
	}
	const std::vector<Id> ids(_undock_waiting.begin(), _undock_waiting.end());
	for (Id id : ids) {
		Ship *ship = find_ship(id);
		if (!ship || ship->loc != LocationKind::BERTH || ship->order.phase != OrderPhase::WAIT_UNDOCK) {
			_undock_waiting.erase(id);
			continue;
		}
		if (try_undock(*ship, tick)) {
			_undock_waiting.erase(id);
		}
	}
}

void WorldSimulation::process_dock_waiting(int64_t tick) {
	if (_dock_waiting.empty()) {
		return;
	}
	const std::vector<Id> ids(_dock_waiting.begin(), _dock_waiting.end());
	for (Id id : ids) {
		Ship *ship = find_ship(id);
		if (!ship || ship->loc != LocationKind::FLYING || ship->order.phase != OrderPhase::DOCKING) {
			_dock_waiting.erase(id);
			continue;
		}
		Well *well = find_well(ship->well);
		if (!well || well->layer != Layer::L3) {
			_dock_waiting.erase(id);
			continue;
		}
		try_dock(*ship, tick, false);
	}
}

void WorldSimulation::process_arrival_waiting(int64_t tick) {
	if (_arrival_waiting.empty()) {
		return;
	}
	const std::vector<Id> ids(_arrival_waiting.begin(), _arrival_waiting.end());
	for (Id id : ids) {
		Ship *ship = find_ship(id);
		if (!ship || ship->loc != LocationKind::TRANSIT || ship->transit_suspended) {
			_arrival_waiting.erase(id);
			continue;
		}
		if (!ship->transit_waiting || ship->arrive_tick >= tick) {
			continue;
		}
		ship->arrival_hold_steps++;
		complete_arrival(*ship, tick);
		Ship *after = find_ship(id);
		if (after && (after->loc != LocationKind::TRANSIT || after->transit_suspended)) {
			_arrival_waiting.erase(id);
		}
	}
}

void WorldSimulation::restore_well_to_physical(Well &well, int64_t tick) {
	for (Id id : well.ships) {
		Ship *ship = find_ship(id);
		if (!ship) {
			continue;
		}
		const Position pos = ship_position_at(*ship, tick);
		const bool moving = ship->traj_valid && (ship->traj_end_tick < 0 || tick < ship->traj_end_tick);
		const double vx = ship->traj_valid ? (moving ? ship->traj_vx : 0.0) : ship->vx;
		const double vy = ship->traj_valid ? (moving ? ship->traj_vy : 0.0) : ship->vy;
		advance_ship_resources(*ship, tick);
		ship->x = pos.x;
		ship->y = pos.y;
		ship->vx = vx;
		ship->vy = vy;
		ship->traj_valid = false;
		ship->traj_version++;
	}
	well.wake_heap.clear();
	well.predicted_due_tick = -1;
	well.wake_kind = 0;
	well.wake_a = NO_ID;
	well.wake_b = NO_ID;
	well.wake_version_a = 0;
	well.wake_version_b = 0;
	invalidate_prediction_cache(well);
	well.dirty = false;
	well.forced_wake = false;
	const std::vector<Id> ids(well.ships.begin(), well.ships.end());
	for (Id id : ids) {
		_dock_waiting.erase(id);
	}
}

void WorldSimulation::export_well_to_trajectory(Well &well, int64_t tick) {
	invalidate_prediction_cache(well);
	well.predicted_due_tick = -1;
	well.wake_kind = 0;
	well.wake_a = NO_ID;
	well.wake_b = NO_ID;
	well.wake_version_a = 0;
	well.wake_version_b = 0;
	const std::vector<Id> ids(well.ships.begin(), well.ships.end());
	for (Id id : ids) {
		Ship *ship = find_ship(id);
		if (!ship) {
			continue;
		}
		advance_ship_resources(*ship, tick);
		if (ship->order.phase == OrderPhase::DOCKING || ship->order.phase == OrderPhase::TO_GATE) {
			// 调船船从实际位置与速度重新规划，不吸回旧中心线或旧 ETA。
			plan_route(*ship, well, tick);
			continue;
		}
		ship->traj_valid = true;
		ship->traj_version++;
		ship->traj_start_tick = tick;
		ship->traj_x = ship->x;
		ship->traj_y = ship->y;
		ship->traj_vx = ship->vx;
		ship->traj_vy = ship->vy;
		ship->traj_end_tick = -1;
	}
	well.dirty = true;
}

void WorldSimulation::switch_layer(Well &well, Layer target, TransitionReason reason, int64_t tick) {
	const Layer from = well.layer;
	if (from == target) {
		return;
	}
	LayerChange change;
	change.well = well.id;
	change.from = static_cast<int32_t>(from);
	change.to = static_cast<int32_t>(target);
	change.reason = static_cast<int32_t>(reason);
	WorldEvent notice;
	notice.tick = tick;
	notice.kind = Notice::LAYER_CHANGED;
	notice.well = well.id;
	notice.value = change.from;
	notice.value2 = change.to;
	notice.amount = change.reason;
	if (from != Layer::L3 && target != Layer::L3) {
		well.layer = target;
		well.last_change_tick = tick;
		if (target == Layer::L0) {
			well.idle_since_tick = -1;
			well.cache_evicted = false;
		}
	} else if (from == Layer::L3) {
		restore_well_to_physical(well, tick);
		well.layer = target;
		well.run_version++;
		well.layer_generation++;
		well.last_change_tick = tick;
		well.idle_since_tick = -1;
		well.cache_evicted = false;
		if (target != Layer::L0) {
			well.safe_steps = 0;
		}
		if (target == Layer::L2) {
			_report.work.wakes++;
		}
	} else {
		well.layer = Layer::L3;
		export_well_to_trajectory(well, tick);
		well.last_change_tick = tick;
		well.idle_since_tick = tick;
		well.cache_evicted = false;
		recompute_predictions(well, tick);
	}
	_report.work.layer_changes++;
	_report.layer_changes.push_back(change);
	emit(notice);
}

void WorldSimulation::recalc_safe_and_layer(Well &well, int64_t tick) {
	const bool physical_before = well.layer != Layer::L3;
	if (well.layer == Layer::L3 && well.dirty) {
		recompute_predictions(well, tick);
	}
	if (physical_before) {
		if (well.danger) {
			well.safe_steps = 0;
		} else if (well.safe_steps < _options.l2_safe_steps) {
			well.safe_steps++;
		}
	}
	Layer target;
	TransitionReason reason = TransitionReason::NONE;
	if (!well.players.empty()) {
		target = Layer::L0;
		reason = TransitionReason::PLAYER_ARRIVED;
	} else if (well.left_at_tick >= 0 && tick - well.left_at_tick < _options.l1_retain_steps) {
		target = Layer::L1;
		reason = TransitionReason::LAST_PLAYER_LEFT;
	} else if (!physical_before) {
		const bool due = well.predicted_due_tick >= 0 && well.predicted_due_tick <= tick;
		if (well.forced_wake || due) {
			target = Layer::L2;
			reason = well.forced_wake ? TransitionReason::WAKE_FORCED : TransitionReason::WAKE_CONTACT;
		} else {
			target = Layer::L3;
		}
	} else {
		const bool safe = !well.danger && well.safe_steps >= _options.l2_safe_steps;
		if (safe) {
			target = Layer::L3;
			reason = well.layer == Layer::L1 ? TransitionReason::L1_EXPIRED_SAFE : TransitionReason::SAFE_TIMEOUT;
		} else {
			target = Layer::L2;
			reason = well.layer == Layer::L1 ? TransitionReason::L1_EXPIRED_DANGER : TransitionReason::NONE;
		}
	}
	if (target != well.layer) {
		switch_layer(well, target, reason, tick);
		return;
	}
	if (target == Layer::L3 && well.players.empty() && !well.cache_evicted) {
		if (well.idle_since_tick < 0) {
			well.idle_since_tick = tick;
		}
		if (tick - well.idle_since_tick >= _options.idle_cache_steps) {
			well.cache_evicted = true;
			well.idle_since_tick = -1;
			_report.work.cache_releases++;
			WorldEvent notice;
			notice.tick = tick;
			notice.kind = Notice::CACHE_RELEASED;
			notice.well = well.id;
			notice.amount = tick;
			emit(notice);
		}
	}
}

void WorldSimulation::process_wells(int64_t tick) {
	for (auto &kv : _wells) {
		recalc_safe_and_layer(kv.second, tick);
	}
}

void WorldSimulation::process_physical_orders(int64_t tick) {
	for (auto &kv : _wells) {
		Well &well = kv.second;
		if (well.layer == Layer::L3) {
			continue;
		}
		for (size_t i = 0; i < well.ships.size();) {
			const Id id = well.ships[i];
			Ship *ship = find_ship(id);
			if (!ship || ship->loc != LocationKind::FLYING || ship->well != well.id) {
				++i;
				continue;
			}
			if (ship->order.phase == OrderPhase::DOCKING) {
				Station *st = find_station(ship->order.dest_station);
				if (!st || st->well != well.id) {
					divert_or_block(*ship, BlockCode::DEST_GONE, ship->order.dest_station, tick);
				} else if (std::hypot(ship->x - st->x, ship->y - st->y) <= st->dock_radius) {
					try_dock(*ship, tick, false);
				}
			} else if (ship->order.phase == OrderPhase::TO_GATE) {
				try_gate(*ship, tick);
			}
			// 靠泊/跃迁会把船移出该井名册；仅当船仍在原位置时前移，避免重复或漏掉后续船。
			if (i < well.ships.size() && well.ships[i] == id) {
				++i;
			}
		}
	}
}

void WorldSimulation::step_world() {
	const int64_t tick = _now + 1;
	_arrivals_this_step.clear();
	_in_step = true;
	process_events(tick);
	process_undock(tick);
	process_dock_waiting(tick);
	process_arrival_waiting(tick);
	process_wells(tick);
	process_physical_orders(tick);
	for (const auto &kv : _wells) {
		const Well &well = kv.second;
		const int32_t index = static_cast<int32_t>(well.layer);
		_report.work.well_steps[index]++;
		_report.work.ship_steps[index] += static_cast<int64_t>(well.ships.size());
	}
	_report.work.steps++;
	_in_step = false;
	_now = tick;
}

// ---------------------------------------------------------------------------
// 只读查询
// ---------------------------------------------------------------------------

bool WorldSimulation::get_ship(Id ship_id, ShipView &out) const {
	const Ship *ship = find_ship(ship_id);
	if (!ship) {
		return false;
	}
	out = ShipView{};
	out.id = ship->id;
	out.org = ship->org;
	out.loc = ship->loc;
	out.station = ship->station;
	out.berth = ship->berth;
	out.well = ship->well;
	out.from_well = ship->from_well;
	out.to_well = ship->to_well;
	out.from_gate = ship->from_gate;
	out.to_gate = ship->to_gate;
	out.depart_tick = ship->depart_tick;
	out.arrive_tick = ship->arrive_tick;
	out.transit_waiting = ship->transit_waiting;
	out.transit_suspended = ship->transit_suspended;
	out.arrival_hold_steps = ship->arrival_hold_steps;
	out.pilot = ship->pilot;
	out.order_id = ship->order.id;
	out.order_phase = ship->order.phase;
	out.dest_station = ship->order.dest_station;
	out.fallback_station = ship->order.fallback_station;
	out.dest_well = ship->order.dest_well;
	out.gate = ship->order.gate;
	out.task_id = ship->order.task_id;
	out.blocked = ship->order.blocked;
	out.blocked_tick = ship->order.blocked_tick;
	out.location_version = ship->location_version;
	out.order_version = ship->order_version;
	out.action_seq = ship->action_seq;
	out.trajectory_version = ship->traj_version;
	out.trajectory_valid = ship->traj_valid;
	out.trajectory_end_tick = ship->traj_end_tick;
	out.profile.org = ship->org;
	out.profile.cruise_speed = ship->cruise_speed;
	out.profile.sensor_range = ship->sensor_range;
	out.profile.weapon_reach = ship->weapon_reach;
	out.profile.collision_radius = ship->collision_radius;
	out.profile.shield_max = ship->shield_max;
	out.profile.shield = effective_shield(*ship, _now);
	out.profile.shield_regen_per_sec = ship->shield_regen_per_sec;
	out.profile.shield_delay_steps = ship->shield_delay_steps;
	out.profile.heat_max = ship->heat_max;
	out.profile.heat = effective_heat(*ship, _now);
	out.profile.heat_cool_per_sec = ship->heat_cool_per_sec;
	out.profile.jump_range_hops = ship->jump_range_hops;
	out.profile.cargo_ready = ship->cargo_ready;
	out.layer = 4;
	if (ship->loc == LocationKind::FLYING) {
		if (const Well *well = find_well(ship->well)) {
			out.layer = static_cast<int32_t>(well->layer);
		}
		const Position pos = ship_position_at(*ship, _now);
		const bool moving = ship->traj_valid && (ship->traj_end_tick < 0 || _now < ship->traj_end_tick);
		out.x = pos.x;
		out.y = pos.y;
		out.vx = ship->traj_valid ? (moving ? ship->traj_vx : 0.0) : ship->vx;
		out.vy = ship->traj_valid ? (moving ? ship->traj_vy : 0.0) : ship->vy;
	} else if (ship->loc == LocationKind::BERTH) {
		if (const Station *st = find_station(ship->station)) {
			out.x = st->x;
			out.y = st->y;
		}
		out.vx = 0.0;
		out.vy = 0.0;
	}
	return true;
}

bool WorldSimulation::get_ship_dense(Id ship_id, ShipDense &out) const {
	const Ship *ship = find_ship(ship_id);
	if (!ship) {
		return false;
	}
	out = ShipDense{};
	out.id = ship->id;
	out.org = ship->org;
	out.loc = ship->loc;
	out.well = ship->well;
	out.station = ship->station;
	out.order_phase = ship->order.phase;
	out.dest_station = ship->order.dest_station;
	out.dest_well = ship->order.dest_well;
	out.pilot = ship->pilot;
	out.arrive_tick = ship->arrive_tick;
	out.trajectory_end_tick = ship->traj_end_tick;
	out.trajectory_valid = ship->traj_valid;
	out.cruise_speed = ship->cruise_speed;
	out.sensor_range = ship->sensor_range;
	out.weapon_reach = ship->weapon_reach;
	out.collision_radius = ship->collision_radius;
	out.shield_max = ship->shield_max;
	out.shield = effective_shield(*ship, _now);
	out.heat_max = ship->heat_max;
	out.heat = effective_heat(*ship, _now);
	out.cargo_ready = ship->cargo_ready;
	out.layer = 4;
	if (ship->loc == LocationKind::FLYING) {
		if (const Well *well = find_well(ship->well)) {
			out.layer = static_cast<int32_t>(well->layer);
		}
		const Position pos = ship_position_at(*ship, _now);
		const bool moving = ship->traj_valid && (ship->traj_end_tick < 0 || _now < ship->traj_end_tick);
		out.x = pos.x;
		out.y = pos.y;
		out.vx = ship->traj_valid ? (moving ? ship->traj_vx : 0.0) : ship->vx;
		out.vy = ship->traj_valid ? (moving ? ship->traj_vy : 0.0) : ship->vy;
	} else if (ship->loc == LocationKind::BERTH) {
		if (const Station *st = find_station(ship->station)) {
			out.x = st->x;
			out.y = st->y;
		}
	}
	return true;
}

bool WorldSimulation::get_well_ships_dense(Id well_id, int32_t max_layer, std::vector<ShipDense> &out) const {
	out.clear();
	const Well *well = find_well(well_id);
	if (!well) {
		return false;
	}
	if (max_layer < 0 || static_cast<int32_t>(well->layer) > max_layer) {
		return true;
	}
	out.reserve(well->ships.size());
	for (Id id : well->ships) {
		const Ship *ship = find_ship(id);
		if (!ship || ship->loc != LocationKind::FLYING) {
			continue;
		}
		ShipDense row;
		if (get_ship_dense(id, row)) {
			out.push_back(row);
		}
	}
	return true;
}

void WorldSimulation::active_well_org_pairs(std::vector<std::pair<Id, Id>> &out) const {
	out.clear();
	std::vector<Id> orgs;
	for (const auto &kv : _wells) {
		const Well &well = kv.second;
		if (well.ships.empty()) {
			continue;
		}
		orgs.clear();
		for (Id id : well.ships) {
			const Ship *ship = find_ship(id);
			if (ship && ship->loc == LocationKind::FLYING && ship->org != NO_ID) {
				orgs.push_back(ship->org);
			}
		}
		if (orgs.empty()) {
			continue;
		}
		std::sort(orgs.begin(), orgs.end());
		orgs.erase(std::unique(orgs.begin(), orgs.end()), orgs.end());
		for (Id org : orgs) {
			out.emplace_back(well.id, org);
		}
	}
}

bool WorldSimulation::get_person(Id person_id, PersonView &out) const {
	const Person *person = find_person(person_id);
	if (!person) {
		return false;
	}
	out = PersonView{};
	out.id = person->id;
	out.kind = person->kind;
	out.ship = person->ship;
	out.station = person->station;
	out.room = person->room;
	out.well = person->well;
	out.busy = person->busy;
	out.busy_until_tick = person->busy_until_tick;
	out.location_version = person->location_version;
	out.activity_version = person->activity_version;
	switch (person->kind) {
	case PersonKind::ABOARD: {
		const Ship *ship = find_ship(person->ship);
		if (!ship) {
			break;
		}
		if (ship->loc == LocationKind::FLYING) {
			const Position pos = ship_position_at(*ship, _now);
			out.well = ship->well;
			out.x = pos.x;
			out.y = pos.y;
			out.resolved = true;
		} else if (ship->loc == LocationKind::BERTH) {
			out.station = ship->station;
			if (const Station *st = find_station(ship->station)) {
				out.x = st->x;
				out.y = st->y;
				out.well = st->well;
				out.resolved = true;
			}
		}
		break;
	}
	case PersonKind::STATION: {
		if (const Station *st = find_station(person->station)) {
			out.well = st->well;
			out.x = st->x;
			out.y = st->y;
			out.resolved = true;
		}
		break;
	}
	case PersonKind::WELL_ENTITY:
		out.x = person->x;
		out.y = person->y;
		out.resolved = true;
		break;
	default:
		break;
	}
	return true;
}

bool WorldSimulation::get_well(Id well_id, WellView &out) const {
	const Well *well = find_well(well_id);
	if (!well) {
		return false;
	}
	out = WellView{};
	out.id = well->id;
	out.layer = static_cast<int32_t>(well->layer);
	out.ship_count = static_cast<int32_t>(well->ships.size());
	out.player_count = static_cast<int32_t>(well->players.size());
	out.safe_steps = well->safe_steps;
	out.dangerous = well->danger;
	out.forced_wake = well->forced_wake;
	out.predicted_wake_tick = well->predicted_due_tick;
	out.wake_kind = well->wake_kind;
	out.wake_a = well->wake_a;
	out.wake_b = well->wake_b;
	out.left_at_tick = well->left_at_tick;
	out.idle_since_tick = well->idle_since_tick;
	out.cache_evicted = well->cache_evicted;
	out.run_version = well->run_version;
	out.layer_generation = well->layer_generation;
	out.last_change_tick = well->last_change_tick;
	return true;
}

bool WorldSimulation::get_station(Id station_id, StationView &out) const {
	const Station *st = find_station(station_id);
	if (!st) {
		return false;
	}
	out = StationView{};
	out.id = st->id;
	out.well = st->well;
	out.org = st->org;
	out.x = st->x;
	out.y = st->y;
	out.berth_capacity = st->berth_capacity;
	out.open = st->open;
	for (Id id : st->berths) {
		if (id != NO_ID) {
			out.berth_used++;
		}
	}
	return true;
}

bool WorldSimulation::is_hostile(Id org_a, Id org_b) const {
	if (org_a == NO_ID || org_b == NO_ID || org_a == org_b) {
		return false;
	}
	const std::pair<Id, Id> key = org_a < org_b ? std::make_pair(org_a, org_b) : std::make_pair(org_b, org_a);
	return _hostile_pairs.find(key) != _hostile_pairs.end();
}

} // namespace world
