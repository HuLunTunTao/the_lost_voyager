#include "core/world_simulation.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <limits>
#include <unordered_map>
#include <utility>

// L3 航迹接触预警。位置按当前线性分段（截断到 end_tick）求值，两两相对运动求最早进入碰撞半径或
// 敌对接触半径的世界步。预警候选按 (due, kind, a, b) 最小堆保存；整井只在全局关系/站点变化、进入 L3
// 或读档时重建，单船改道只重算该船与同井其余船的配对（O(n)），旧候选按航迹版本惰性丢弃。
namespace world {

namespace {

constexpr double kInfinity = std::numeric_limits<double>::infinity();
// 同井船数超过该阈值才维护/查询按步缓存的空间网格：小井直接扫描更省，极端单井避免逐对 O(n²)。
constexpr size_t kPredictionCacheMinShips = 128;

struct StaticBody {
	Id id = NO_ID;
	Id org = NO_ID;
	double x = 0.0;
	double y = 0.0;
	double radius = 0.0;
	double sensor_range = 0.0;
	double weapon_reach = 0.0;
};

struct CellKey {
	int64_t x = 0;
	int64_t y = 0;
	bool operator==(const CellKey &other) const {
		return x == other.x && y == other.y;
	}
};

struct CellHash {
	size_t operator()(const CellKey &key) const {
		const uint64_t a = static_cast<uint64_t>(key.x) * 0x9E3779B97F4A7C15ULL;
		const uint64_t b = static_cast<uint64_t>(key.y) * 0xC2B2AE3D27D4EB4FULL;
		return static_cast<size_t>(a ^ (b + 0x165667B19E3779F9ULL + (a << 6) + (a >> 2)));
	}
};

// 两体相对运动在 [0, horizon] 内首次进入 radius 的最早秒数。船到分段末端后停在端点（速度归零），
// 因而最多分三段求解。wake_inside 为真时已重叠立即触发（碰撞/敌对站点）；为假时已进入半径只有仍在接近才触发。
bool pair_earliest_entry(double pax, double pay, double vax, double vay, double t_end_a, double pbx, double pby,
						 double vbx, double vby, double t_end_b, double radius, double horizon, bool wake_inside,
						 double &t_abs, bool &immediate) {
	bool done_a = !std::isfinite(t_end_a);
	bool done_b = !std::isfinite(t_end_b);
	const double r2 = radius * radius;
	double elapsed = 0.0;
	for (int phase = 0; phase < 3; ++phase) {
		double h = horizon - elapsed;
		if (h <= 0.0) {
			return false;
		}
		if (!done_a) {
			h = std::min(h, std::max(0.0, t_end_a - elapsed));
		}
		if (!done_b) {
			h = std::min(h, std::max(0.0, t_end_b - elapsed));
		}
		if (h > 0.0) {
			const double px = pax - pbx;
			const double py = pay - pby;
			const double vx = vax - vbx;
			const double vy = vay - vby;
			const double f0 = px * px + py * py - r2;
			if (f0 <= 0.0) {
				if (wake_inside || px * vx + py * vy < 0.0) {
					immediate = true;
					t_abs = elapsed;
					return true;
				}
			} else {
				const double a = vx * vx + vy * vy;
				if (a > 1e-18) {
					const double b = px * vx + py * vy;
					if (b < 0.0) {
						const double disc = b * b - a * f0;
						if (disc >= 0.0) {
							const double t = (-b - std::sqrt(disc)) / a;
							if (t >= 0.0 && t <= h) {
								t_abs = elapsed + t;
								immediate = false;
								return true;
							}
						}
					}
				}
			}
			pax += vax * h;
			pay += vay * h;
			pbx += vbx * h;
			pby += vby * h;
			elapsed += h;
		}
		if (elapsed >= horizon - 1.0e-12) {
			return false;
		}
		bool changed = false;
		if (!done_a && elapsed >= t_end_a - 1.0e-9) {
			done_a = true;
			vax = 0.0;
			vay = 0.0;
			changed = true;
		}
		if (!done_b && elapsed >= t_end_b - 1.0e-9) {
			done_b = true;
			vbx = 0.0;
			vby = 0.0;
			changed = true;
		}
		if (!changed || (done_a && done_b)) {
			return false;
		}
	}
	return false;
}

// std::push_heap 比较器：让 front 成为 (due, kind, a, b) 最小者。
bool wake_key_greater(const WakeCandidate &a, const WakeCandidate &b) {
	if (a.due != b.due) {
		return a.due > b.due;
	}
	if (a.kind != b.kind) {
		return a.kind > b.kind;
	}
	if (a.a != b.a) {
		return a.a > b.a;
	}
	return a.b > b.b;
}

// 保守距离下界剪枝：若两船在各自分段航迹截断到视野内所能移动的距离之和仍不足以跨越半径，则不可能进入。
// 使用略放大的安全系数避免边界舍入误差影响原有命中判定。
inline bool pair_too_far(const PredictShip &a, const PredictShip &b, double radius, bool contact) {
	const double travel = contact ? (a.travel_contact + b.travel_contact) : (a.travel_collision + b.travel_collision);
	const double bound = radius + travel;
	const double safe = bound * 1.000000001 + 1.0e-6;
	const double dx = a.px - b.px;
	const double dy = a.py - b.py;
	return dx * dx + dy * dy > safe * safe;
}

inline bool body_too_far(const PredictShip &a, double bx, double by, double radius, bool contact) {
	const double bound = radius + (contact ? a.travel_contact : a.travel_collision);
	const double safe = bound * 1.000000001 + 1.0e-6;
	const double dx = a.px - bx;
	const double dy = a.py - by;
	return dx * dx + dy * dy > safe * safe;
}

} // namespace

void WorldSimulation::invalidate_predictions(Well &well) {
	well.dirty = true;
	well.wake_heap.clear();
	well.predicted_due_tick = -1;
	well.wake_kind = 0;
	well.wake_a = NO_ID;
	well.wake_b = NO_ID;
	well.wake_version_a = 0;
	well.wake_version_b = 0;
	invalidate_prediction_cache(well);
}

PredictShip WorldSimulation::make_predict_ship(const Ship &ship, int64_t tick, double collision_horizon,
											   double contact_horizon) const {
	PredictShip entry;
	entry.id = ship.id;
	entry.org = ship.org;
	entry.version = ship.traj_version;
	entry.collision_radius = ship.collision_radius;
	entry.sensor_range = ship.sensor_range;
	entry.weapon_reach = ship.weapon_reach;
	if (ship.traj_valid) {
		const Position pos = ship_position_at(ship, tick);
		entry.px = pos.x;
		entry.py = pos.y;
		entry.vx = ship.traj_vx;
		entry.vy = ship.traj_vy;
		entry.t_end = ship.traj_end_tick < 0
						  ? kInfinity
						  : std::max(0.0, double(ship.traj_end_tick - tick) / double(TICKS_PER_SECOND));
	} else {
		entry.px = ship.x;
		entry.py = ship.y;
		entry.vx = ship.vx;
		entry.vy = ship.vy;
	}
	const double speed = std::hypot(entry.vx, entry.vy);
	const double t_col = std::isfinite(entry.t_end) ? std::min(entry.t_end, collision_horizon) : collision_horizon;
	const double t_con = std::isfinite(entry.t_end) ? std::min(entry.t_end, contact_horizon) : contact_horizon;
	entry.travel_collision = speed * std::max(0.0, t_col);
	entry.travel_contact = speed * std::max(0.0, t_con);
	return entry;
}

void WorldSimulation::invalidate_prediction_cache(Well &well) {
	if (!well.pred_cache_valid) {
		return;
	}
	well.pred_cache_valid = false;
	well.pred_cache_tick = -1;
	well.pred_cache_hostile_orgs.clear();
	well.pred_cache_contact.clear();
	well.pred_cache_ships.clear();
	well.pred_cache_collision_grid.clear();
	well.pred_cache_contact_grid.clear();
}

void WorldSimulation::ensure_prediction_cache(Well &well, int64_t tick) {
	if (well.pred_cache_valid && well.pred_cache_tick == tick) {
		return;
	}
	invalidate_prediction_cache(well);
	const double contact_horizon = double(_options.contact_horizon_steps) / double(TICKS_PER_SECOND);
	const double collision_horizon = double(_options.collision_horizon_steps) / double(TICKS_PER_SECOND);
	const double margin = _options.collision_margin;
	const auto safe_cell = [](double value) { return std::max(value * 1.000000001 + 1.0e-6, 0.01); };
	std::vector<PredictShip> ships;
	ships.reserve(well.ships.size());
	double max_collision = 0.0;
	double max_ship_reach = 0.0;
	double max_travel_collision = 0.0;
	double max_travel_contact = 0.0;
	for (Id id : well.ships) {
		const Ship *ship = find_ship(id);
		if (!ship) {
			continue;
		}
		const PredictShip entry = make_predict_ship(*ship, tick, collision_horizon, contact_horizon);
		max_collision = std::max(max_collision, entry.collision_radius);
		max_ship_reach = std::max(max_ship_reach, std::max(entry.sensor_range, entry.weapon_reach));
		max_travel_collision = std::max(max_travel_collision, entry.travel_collision);
		max_travel_contact = std::max(max_travel_contact, entry.travel_contact);
		ships.push_back(entry);
	}
	std::vector<Id> hostile_orgs;
	if (!_hostile_pairs.empty()) {
		hostile_orgs.reserve(_hostile_pairs.size() * 2);
		for (const auto &pair : _hostile_pairs) {
			hostile_orgs.push_back(pair.first);
			hostile_orgs.push_back(pair.second);
		}
		std::sort(hostile_orgs.begin(), hostile_orgs.end());
		hostile_orgs.erase(std::unique(hostile_orgs.begin(), hostile_orgs.end()), hostile_orgs.end());
	}
	well.pred_cache_ships = std::move(ships);
	well.pred_cache_hostile_orgs = std::move(hostile_orgs);
	well.pred_cache_contact.assign(well.pred_cache_ships.size(), 0);
	for (size_t i = 0; i < well.pred_cache_ships.size(); ++i) {
		well.pred_cache_contact[i] =
			std::binary_search(well.pred_cache_hostile_orgs.begin(), well.pred_cache_hostile_orgs.end(),
							   well.pred_cache_ships[i].org)
				? 1
				: 0;
	}
	well.pred_cache_max_collision = max_collision;
	well.pred_cache_max_ship_reach = max_ship_reach;
	well.pred_cache_max_travel_collision = max_travel_collision;
	well.pred_cache_max_travel_contact = max_travel_contact;
	well.pred_cache_cell_collision = safe_cell(2.0 * max_collision + margin + 2.0 * max_travel_collision);
	well.pred_cache_cell_contact =
		safe_cell(std::max(max_ship_reach, 2.0 * max_collision + margin) + 2.0 * max_travel_contact);
	for (size_t i = 0; i < well.pred_cache_ships.size(); ++i) {
		const PredictShip &ship = well.pred_cache_ships[i];
		const int64_t cx = static_cast<int64_t>(std::floor(ship.px / well.pred_cache_cell_collision));
		const int64_t cy = static_cast<int64_t>(std::floor(ship.py / well.pred_cache_cell_collision));
		well.pred_cache_collision_grid[{cx, cy}].push_back(i);
		if (well.pred_cache_contact[i]) {
			const int64_t kx = static_cast<int64_t>(std::floor(ship.px / well.pred_cache_cell_contact));
			const int64_t ky = static_cast<int64_t>(std::floor(ship.py / well.pred_cache_cell_contact));
			well.pred_cache_contact_grid[{kx, ky}].push_back(i);
		}
	}
	well.pred_cache_valid = true;
	well.pred_cache_tick = tick;
}

bool WorldSimulation::update_prediction_cache_ship(Well &well, const PredictShip &entry, int64_t tick) {
	if (!well.pred_cache_valid || well.pred_cache_tick != tick) {
		return false;
	}
	auto it = std::lower_bound(well.pred_cache_ships.begin(), well.pred_cache_ships.end(), entry.id,
							   [](const PredictShip &s, Id id) { return s.id < id; });
	if (it == well.pred_cache_ships.end() || it->id != entry.id) {
		invalidate_prediction_cache(well);
		return false;
	}
	const size_t idx = static_cast<size_t>(it - well.pred_cache_ships.begin());
	const PredictShip old = well.pred_cache_ships[idx];
	if (old.version == entry.version && old.px == entry.px && old.py == entry.py && old.vx == entry.vx &&
		old.vy == entry.vy && old.t_end == entry.t_end && old.org == entry.org) {
		return true;
	}
	const auto remove_index = [&](std::map<std::pair<int64_t, int64_t>, std::vector<size_t>> &grid, int64_t x,
								  int64_t y, size_t target) {
		auto git = grid.find({x, y});
		if (git == grid.end()) {
			return;
		}
		std::vector<size_t> &list = git->second;
		for (size_t k = 0; k < list.size(); ++k) {
			if (list[k] == target) {
				list[k] = list.back();
				list.pop_back();
				break;
			}
		}
		if (list.empty()) {
			grid.erase(git);
		}
	};
	const int64_t old_cx = static_cast<int64_t>(std::floor(old.px / well.pred_cache_cell_collision));
	const int64_t old_cy = static_cast<int64_t>(std::floor(old.py / well.pred_cache_cell_collision));
	remove_index(well.pred_cache_collision_grid, old_cx, old_cy, idx);
	const bool is_contact = idx < well.pred_cache_contact.size() && well.pred_cache_contact[idx] != 0;
	if (is_contact) {
		const int64_t old_kx = static_cast<int64_t>(std::floor(old.px / well.pred_cache_cell_contact));
		const int64_t old_ky = static_cast<int64_t>(std::floor(old.py / well.pred_cache_cell_contact));
		remove_index(well.pred_cache_contact_grid, old_kx, old_ky, idx);
	}
	well.pred_cache_ships[idx] = entry;
	const int64_t new_cx = static_cast<int64_t>(std::floor(entry.px / well.pred_cache_cell_collision));
	const int64_t new_cy = static_cast<int64_t>(std::floor(entry.py / well.pred_cache_cell_collision));
	well.pred_cache_collision_grid[{new_cx, new_cy}].push_back(idx);
	if (is_contact) {
		const int64_t new_kx = static_cast<int64_t>(std::floor(entry.px / well.pred_cache_cell_contact));
		const int64_t new_ky = static_cast<int64_t>(std::floor(entry.py / well.pred_cache_cell_contact));
		well.pred_cache_contact_grid[{new_kx, new_ky}].push_back(idx);
	}
	well.pred_cache_max_collision = std::max(well.pred_cache_max_collision, entry.collision_radius);
	well.pred_cache_max_ship_reach =
		std::max(well.pred_cache_max_ship_reach, std::max(entry.sensor_range, entry.weapon_reach));
	well.pred_cache_max_travel_collision = std::max(well.pred_cache_max_travel_collision, entry.travel_collision);
	well.pred_cache_max_travel_contact = std::max(well.pred_cache_max_travel_contact, entry.travel_contact);
	return true;
}

void WorldSimulation::mark_all_l3_dirty() {
	for (auto &kv : _wells) {
		if (kv.second.layer == Layer::L3) {
			invalidate_predictions(kv.second);
		}
	}
}

void WorldSimulation::refresh_prediction(Well &well) {
	const auto valid = [&](const WakeCandidate &c) -> bool {
		const Ship *a = find_ship(c.a);
		if (!a || a->loc != LocationKind::FLYING || a->well != well.id || a->traj_version != c.version_a) {
			return false;
		}
		if (c.kind == 1 || c.kind == 2) {
			const Ship *b = find_ship(c.b);
			return b && b != a && b->loc == LocationKind::FLYING && b->well == well.id &&
				   b->traj_version == c.version_b;
		}
		if (c.kind == 3 || c.kind == 4) {
			const Station *st = find_station(c.b);
			return st && st->well == well.id;
		}
		if (c.kind == 5) {
			const auto it = _obstacles.find(c.b);
			return it != _obstacles.end() && it->second.well == well.id;
		}
		return false;
	};
	while (!well.wake_heap.empty()) {
		if (valid(well.wake_heap.front())) {
			break;
		}
		std::pop_heap(well.wake_heap.begin(), well.wake_heap.end(), wake_key_greater);
		well.wake_heap.pop_back();
	}
	if (well.wake_heap.empty()) {
		well.predicted_due_tick = -1;
		well.wake_kind = 0;
		well.wake_a = NO_ID;
		well.wake_b = NO_ID;
		well.wake_version_a = 0;
		well.wake_version_b = 0;
		return;
	}
	const WakeCandidate &top = well.wake_heap.front();
	well.predicted_due_tick = top.due;
	well.wake_kind = top.kind;
	well.wake_a = top.a;
	well.wake_b = top.b;
	well.wake_version_a = top.version_a;
	well.wake_version_b = top.version_b;
}

void WorldSimulation::recompute_predictions(Well &well, int64_t tick) {
	well.dirty = false;
	well.wake_heap.clear();
	well.predicted_due_tick = -1;
	well.wake_kind = 0;
	well.wake_a = NO_ID;
	well.wake_b = NO_ID;
	well.wake_version_a = 0;
	well.wake_version_b = 0;
	_report.work.predictions++;
	_report.work.dirty_wells++;
	invalidate_prediction_cache(well);

	const double contact_horizon = double(_options.contact_horizon_steps) / double(TICKS_PER_SECOND);
	const double collision_horizon = double(_options.collision_horizon_steps) / double(TICKS_PER_SECOND);
	const double margin = _options.collision_margin;
	const auto due_from = [&](bool immediate, double t_abs) -> int64_t {
		if (immediate) {
			return tick + 1;
		}
		const double steps = std::ceil(t_abs * double(TICKS_PER_SECOND) - 1.0e-9);
		const int64_t due = tick + static_cast<int64_t>(steps) - static_cast<int64_t>(_options.wake_lead_steps);
		return std::max(tick + 1, due);
	};
	const auto push = [&](int32_t kind, int64_t due, Id a, Id b, int64_t va, int64_t vb) {
		WakeCandidate c;
		c.due = due;
		c.kind = kind;
		c.a = a;
		c.b = b;
		c.version_a = va;
		c.version_b = vb;
		well.wake_heap.push_back(c);
	};

	std::vector<PredictShip> ships;
	ships.reserve(well.ships.size());
	double max_collision = 0.0;
	double max_ship_reach = 0.0;
	double max_travel_collision = 0.0;
	double max_travel_contact = 0.0;
	for (Id id : well.ships) {
		const Ship *ship = find_ship(id);
		if (!ship) {
			continue;
		}
		const PredictShip entry = make_predict_ship(*ship, tick, collision_horizon, contact_horizon);
		max_collision = std::max(max_collision, entry.collision_radius);
		max_ship_reach = std::max(max_ship_reach, std::max(entry.sensor_range, entry.weapon_reach));
		max_travel_collision = std::max(max_travel_collision, entry.travel_collision);
		max_travel_contact = std::max(max_travel_contact, entry.travel_contact);
		ships.push_back(entry);
	}

	std::vector<StaticBody> stations;
	for (Id sid : well.station_ids) {
		const auto it = _stations.find(sid);
		if (it == _stations.end()) {
			continue;
		}
		const Station &st = it->second;
		StaticBody body;
		body.id = st.id;
		body.org = st.org;
		body.x = st.x;
		body.y = st.y;
		body.radius = st.hull_radius;
		body.sensor_range = st.sensor_range;
		body.weapon_reach = st.weapon_range;
		stations.push_back(body);
	}
	std::vector<StaticBody> obstacles;
	for (Id oid : well.obstacle_ids) {
		const auto it = _obstacles.find(oid);
		if (it == _obstacles.end()) {
			continue;
		}
		const Obstacle &ob = it->second;
		StaticBody body;
		body.id = ob.id;
		body.x = ob.x;
		body.y = ob.y;
		body.radius = ob.radius;
		obstacles.push_back(body);
	}

	int64_t pairs_examined = 0;
	const auto evaluate_collision = [&](const PredictShip &a, const PredictShip &b) {
		pairs_examined++;
		const PredictShip &first = a.id <= b.id ? a : b;
		const PredictShip &second = a.id <= b.id ? b : a;
		const double collision_radius = first.collision_radius + second.collision_radius + margin;
		if (pair_too_far(first, second, collision_radius, false)) {
			return;
		}
		bool immediate = false;
		double t_abs = 0.0;
		if (pair_earliest_entry(first.px, first.py, first.vx, first.vy, first.t_end, second.px, second.py, second.vx,
								second.vy, second.t_end, collision_radius, collision_horizon, true, t_abs, immediate)) {
			push(2, due_from(immediate, t_abs), first.id, second.id, first.version, second.version);
		}
	};
	const auto evaluate_contact = [&](const PredictShip &a, const PredictShip &b) {
		if (!is_hostile(a.org, b.org)) {
			return;
		}
		pairs_examined++;
		const PredictShip &first = a.id <= b.id ? a : b;
		const PredictShip &second = a.id <= b.id ? b : a;
		const double collision_radius = first.collision_radius + second.collision_radius + margin;
		const double contact_radius = std::max(
			{collision_radius, first.sensor_range, second.sensor_range, first.weapon_reach, second.weapon_reach});
		if (pair_too_far(first, second, contact_radius, true)) {
			return;
		}
		bool immediate = false;
		double t_abs = 0.0;
		if (pair_earliest_entry(first.px, first.py, first.vx, first.vy, first.t_end, second.px, second.py, second.vx,
								second.vy, second.t_end, contact_radius, contact_horizon, false, t_abs, immediate)) {
			push(1, due_from(immediate, t_abs), first.id, second.id, first.version, second.version);
		}
	};

	const size_t n = ships.size();
	if (n <= 48) {
		for (size_t i = 0; i < n; ++i) {
			for (size_t j = i + 1; j < n; ++j) {
				pairs_examined++;
				const PredictShip &first = ships[i].id <= ships[j].id ? ships[i] : ships[j];
				const PredictShip &second = ships[i].id <= ships[j].id ? ships[j] : ships[i];
				const double collision_radius = first.collision_radius + second.collision_radius + margin;
				if (!pair_too_far(first, second, collision_radius, false)) {
					bool immediate = false;
					double t_abs = 0.0;
					if (pair_earliest_entry(first.px, first.py, first.vx, first.vy, first.t_end, second.px, second.py,
											second.vx, second.vy, second.t_end, collision_radius, collision_horizon,
											true, t_abs, immediate)) {
						push(2, due_from(immediate, t_abs), first.id, second.id, first.version, second.version);
					}
				}
				if (!is_hostile(first.org, second.org)) {
					continue;
				}
				const double contact_radius = std::max({collision_radius, first.sensor_range, second.sensor_range,
														first.weapon_reach, second.weapon_reach});
				if (pair_too_far(first, second, contact_radius, true)) {
					continue;
				}
				bool immediate = false;
				double t_abs = 0.0;
				if (pair_earliest_entry(first.px, first.py, first.vx, first.vy, first.t_end, second.px, second.py,
										second.vx, second.vy, second.t_end, contact_radius, contact_horizon, false,
										t_abs, immediate)) {
					push(1, due_from(immediate, t_abs), first.id, second.id, first.version, second.version);
				}
			}
		}
	} else {
		// 碰撞网格只按碰撞视野半径分格；接触预警另建只含敌意组织船的稀疏网格，避免把感知/武器大半径
		// 放大到所有中立船对上，从而消除单井大规模编队的二次粗筛。
		const auto safe_cell = [](double value) { return std::max(value * 1.000000001 + 1.0e-6, 0.01); };
		const double cell_collision = safe_cell(2.0 * max_collision + margin + 2.0 * max_travel_collision);
		std::unordered_map<CellKey, std::vector<size_t>, CellHash> grid;
		grid.reserve(n * 2);
		std::vector<CellKey> cells(n);
		for (size_t i = 0; i < n; ++i) {
			const CellKey key{static_cast<int64_t>(std::floor(ships[i].px / cell_collision)),
							  static_cast<int64_t>(std::floor(ships[i].py / cell_collision))};
			cells[i] = key;
			grid[key].push_back(i);
		}
		for (size_t i = 0; i < n; ++i) {
			const CellKey key = cells[i];
			for (int32_t dx = -1; dx <= 1; ++dx) {
				for (int32_t dy = -1; dy <= 1; ++dy) {
					const auto it = grid.find(CellKey{key.x + dx, key.y + dy});
					if (it == grid.end()) {
						continue;
					}
					for (size_t j : it->second) {
						if (j > i) {
							evaluate_collision(ships[i], ships[j]);
						}
					}
				}
			}
		}

		std::vector<Id> hostile_orgs;
		if (!_hostile_pairs.empty()) {
			hostile_orgs.reserve(_hostile_pairs.size() * 2);
			for (const auto &pair : _hostile_pairs) {
				hostile_orgs.push_back(pair.first);
				hostile_orgs.push_back(pair.second);
			}
			std::sort(hostile_orgs.begin(), hostile_orgs.end());
			hostile_orgs.erase(std::unique(hostile_orgs.begin(), hostile_orgs.end()), hostile_orgs.end());
		}
		std::vector<size_t> contact_ships;
		if (!hostile_orgs.empty()) {
			for (size_t i = 0; i < n; ++i) {
				if (std::binary_search(hostile_orgs.begin(), hostile_orgs.end(), ships[i].org)) {
					contact_ships.push_back(i);
				}
			}
		}
		if (contact_ships.size() > 1) {
			const double cell_contact =
				safe_cell(std::max(max_ship_reach, 2.0 * max_collision + margin) + 2.0 * max_travel_contact);
			std::unordered_map<CellKey, std::vector<size_t>, CellHash> contact_grid;
			contact_grid.reserve(contact_ships.size() * 2);
			std::vector<CellKey> contact_cells(contact_ships.size());
			for (size_t k = 0; k < contact_ships.size(); ++k) {
				const PredictShip &ship = ships[contact_ships[k]];
				const CellKey key{static_cast<int64_t>(std::floor(ship.px / cell_contact)),
								  static_cast<int64_t>(std::floor(ship.py / cell_contact))};
				contact_cells[k] = key;
				contact_grid[key].push_back(k);
			}
			for (size_t k = 0; k < contact_ships.size(); ++k) {
				const CellKey key = contact_cells[k];
				for (int32_t dx = -1; dx <= 1; ++dx) {
					for (int32_t dy = -1; dy <= 1; ++dy) {
						const auto it = contact_grid.find(CellKey{key.x + dx, key.y + dy});
						if (it == contact_grid.end()) {
							continue;
						}
						for (size_t m : it->second) {
							if (m > k) {
								evaluate_contact(ships[contact_ships[k]], ships[contact_ships[m]]);
							}
						}
					}
				}
			}
		}
	}

	for (const PredictShip &ship : ships) {
		for (const StaticBody &st : stations) {
			pairs_examined++;
			const double collision_radius = ship.collision_radius + st.radius + margin;
			if (!body_too_far(ship, st.x, st.y, collision_radius, false)) {
				bool immediate = false;
				double t_abs = 0.0;
				if (pair_earliest_entry(ship.px, ship.py, ship.vx, ship.vy, ship.t_end, st.x, st.y, 0.0, 0.0, kInfinity,
										collision_radius, collision_horizon, true, t_abs, immediate)) {
					push(4, due_from(immediate, t_abs), ship.id, st.id, ship.version, 0);
				}
			}
			if (!is_hostile(ship.org, st.org)) {
				continue;
			}
			const double contact_radius =
				std::max({collision_radius, ship.sensor_range, ship.weapon_reach, st.sensor_range, st.weapon_reach});
			// 敌对站点：进入其炮火/感知可达圈（含已在内静止）即可能被站炮攻击，立即或按时唤醒。
			if (body_too_far(ship, st.x, st.y, contact_radius, true)) {
				continue;
			}
			bool immediate = false;
			double t_abs = 0.0;
			if (pair_earliest_entry(ship.px, ship.py, ship.vx, ship.vy, ship.t_end, st.x, st.y, 0.0, 0.0, kInfinity,
									contact_radius, contact_horizon, true, t_abs, immediate)) {
				push(3, due_from(immediate, t_abs), ship.id, st.id, ship.version, 0);
			}
		}
		for (const StaticBody &ob : obstacles) {
			pairs_examined++;
			const double collision_radius = ship.collision_radius + ob.radius + margin;
			if (body_too_far(ship, ob.x, ob.y, collision_radius, false)) {
				continue;
			}
			bool immediate = false;
			double t_abs = 0.0;
			if (pair_earliest_entry(ship.px, ship.py, ship.vx, ship.vy, ship.t_end, ob.x, ob.y, 0.0, 0.0, kInfinity,
									collision_radius, collision_horizon, true, t_abs, immediate)) {
				push(5, due_from(immediate, t_abs), ship.id, ob.id, ship.version, 0);
			}
		}
	}

	std::make_heap(well.wake_heap.begin(), well.wake_heap.end(), wake_key_greater);
	_report.work.pairs_examined += pairs_examined;
	if (well.ships.size() > kPredictionCacheMinShips) {
		ensure_prediction_cache(well, tick);
	}
	refresh_prediction(well);
}

// 单船航迹变化后的增量重算：只评估该船与同井其余船、站、障碍的配对，并清理堆顶失效候选。
void WorldSimulation::on_ship_changed(Ship &ship, int64_t tick_arg) {
	if (ship.loc != LocationKind::FLYING) {
		return;
	}
	Well *well = find_well(ship.well);
	if (!well || well->layer != Layer::L3 || well->dirty) {
		return;
	}
	const int64_t tick = tick_arg >= 0 ? tick_arg : _now;
	const double contact_horizon = double(_options.contact_horizon_steps) / double(TICKS_PER_SECOND);
	const double collision_horizon = double(_options.collision_horizon_steps) / double(TICKS_PER_SECOND);
	const double margin = _options.collision_margin;
	const auto due_from = [&](bool immediate, double t_abs) -> int64_t {
		if (immediate) {
			return tick + 1;
		}
		const double steps = std::ceil(t_abs * double(TICKS_PER_SECOND) - 1.0e-9);
		const int64_t due = tick + static_cast<int64_t>(steps) - static_cast<int64_t>(_options.wake_lead_steps);
		return std::max(tick + 1, due);
	};
	const auto push = [&](int32_t kind, int64_t due, Id a, Id b, int64_t va, int64_t vb) {
		WakeCandidate c;
		c.due = due;
		c.kind = kind;
		c.a = a;
		c.b = b;
		c.version_a = va;
		c.version_b = vb;
		well->wake_heap.push_back(c);
		std::push_heap(well->wake_heap.begin(), well->wake_heap.end(), wake_key_greater);
	};
	const auto evaluate_collision = [&](const PredictShip &x, const PredictShip &y) {
		const PredictShip &first = x.id <= y.id ? x : y;
		const PredictShip &second = x.id <= y.id ? y : x;
		const double collision_radius = first.collision_radius + second.collision_radius + margin;
		if (pair_too_far(first, second, collision_radius, false)) {
			return;
		}
		bool immediate = false;
		double t_abs = 0.0;
		if (pair_earliest_entry(first.px, first.py, first.vx, first.vy, first.t_end, second.px, second.py, second.vx,
								second.vy, second.t_end, collision_radius, collision_horizon, true, t_abs, immediate)) {
			push(2, due_from(immediate, t_abs), first.id, second.id, first.version, second.version);
		}
	};
	const auto evaluate_contact = [&](const PredictShip &x, const PredictShip &y) {
		if (!is_hostile(x.org, y.org)) {
			return;
		}
		const PredictShip &first = x.id <= y.id ? x : y;
		const PredictShip &second = x.id <= y.id ? y : x;
		const double collision_radius = first.collision_radius + second.collision_radius + margin;
		const double contact_radius = std::max(
			{collision_radius, first.sensor_range, second.sensor_range, first.weapon_reach, second.weapon_reach});
		if (pair_too_far(first, second, contact_radius, true)) {
			return;
		}
		bool immediate = false;
		double t_abs = 0.0;
		if (pair_earliest_entry(first.px, first.py, first.vx, first.vy, first.t_end, second.px, second.py, second.vx,
								second.vy, second.t_end, contact_radius, contact_horizon, false, t_abs, immediate)) {
			push(1, due_from(immediate, t_abs), first.id, second.id, first.version, second.version);
		}
	};
	const PredictShip self = make_predict_ship(ship, tick, collision_horizon, contact_horizon);
	int64_t pairs_examined = 0;
	bool cache_ok = false;
	if (!_in_step && well->ships.size() > kPredictionCacheMinShips) {
		ensure_prediction_cache(*well, tick);
		if (well->pred_cache_valid && well->pred_cache_tick == tick) {
			cache_ok = update_prediction_cache_ship(*well, self, tick);
		}
	}
	if (cache_ok) {
		const auto visit_collision = [&](const PredictShip &other) {
			if (other.id == self.id) {
				return;
			}
			pairs_examined++;
			evaluate_collision(self, other);
		};
		const auto query_collision = [&]() {
			const double cell = well->pred_cache_cell_collision;
			const double radius = self.collision_radius + well->pred_cache_max_collision + margin +
								  self.travel_collision + well->pred_cache_max_travel_collision;
			if (cell <= 0.0) {
				for (const PredictShip &other : well->pred_cache_ships) {
					visit_collision(other);
				}
				return;
			}
			const int64_t x0 = static_cast<int64_t>(std::floor((self.px - radius) / cell));
			const int64_t x1 = static_cast<int64_t>(std::floor((self.px + radius) / cell));
			const int64_t y0 = static_cast<int64_t>(std::floor((self.py - radius) / cell));
			const int64_t y1 = static_cast<int64_t>(std::floor((self.py + radius) / cell));
			if (x1 - x0 > 16 || y1 - y0 > 16) {
				for (const PredictShip &other : well->pred_cache_ships) {
					visit_collision(other);
				}
				return;
			}
			for (int64_t cx = x0; cx <= x1; ++cx) {
				for (int64_t cy = y0; cy <= y1; ++cy) {
					const auto it = well->pred_cache_collision_grid.find({cx, cy});
					if (it == well->pred_cache_collision_grid.end()) {
						continue;
					}
					for (size_t idx : it->second) {
						visit_collision(well->pred_cache_ships[idx]);
					}
				}
			}
		};
		const auto visit_contact = [&](const PredictShip &other) {
			if (other.id == self.id || !is_hostile(self.org, other.org)) {
				return;
			}
			pairs_examined++;
			evaluate_contact(self, other);
		};
		const auto query_contact = [&]() {
			if (!std::binary_search(well->pred_cache_hostile_orgs.begin(), well->pred_cache_hostile_orgs.end(),
									self.org)) {
				return;
			}
			const double cell = well->pred_cache_cell_contact;
			const double base_radius =
				std::max({self.collision_radius + well->pred_cache_max_collision + margin, self.sensor_range,
						  self.weapon_reach, well->pred_cache_max_ship_reach});
			const double radius = base_radius + self.travel_contact + well->pred_cache_max_travel_contact;
			if (cell <= 0.0) {
				for (size_t idx = 0; idx < well->pred_cache_ships.size(); ++idx) {
					if (well->pred_cache_contact[idx]) {
						visit_contact(well->pred_cache_ships[idx]);
					}
				}
				return;
			}
			const int64_t x0 = static_cast<int64_t>(std::floor((self.px - radius) / cell));
			const int64_t x1 = static_cast<int64_t>(std::floor((self.px + radius) / cell));
			const int64_t y0 = static_cast<int64_t>(std::floor((self.py - radius) / cell));
			const int64_t y1 = static_cast<int64_t>(std::floor((self.py + radius) / cell));
			if (x1 - x0 > 16 || y1 - y0 > 16) {
				for (size_t idx = 0; idx < well->pred_cache_ships.size(); ++idx) {
					if (well->pred_cache_contact[idx]) {
						visit_contact(well->pred_cache_ships[idx]);
					}
				}
				return;
			}
			for (int64_t cx = x0; cx <= x1; ++cx) {
				for (int64_t cy = y0; cy <= y1; ++cy) {
					const auto it = well->pred_cache_contact_grid.find({cx, cy});
					if (it == well->pred_cache_contact_grid.end()) {
						continue;
					}
					for (size_t idx : it->second) {
						visit_contact(well->pred_cache_ships[idx]);
					}
				}
			}
		};
		query_collision();
		query_contact();
	} else {
		const auto evaluate_ships = [&](const PredictShip &other) {
			evaluate_collision(self, other);
			evaluate_contact(self, other);
		};
		for (Id other_id : well->ships) {
			if (other_id == ship.id) {
				continue;
			}
			const Ship *other = find_ship(other_id);
			if (!other) {
				continue;
			}
			pairs_examined++;
			evaluate_ships(make_predict_ship(*other, tick, collision_horizon, contact_horizon));
		}
	}
	for (Id sid : well->station_ids) {
		const auto sit = _stations.find(sid);
		if (sit == _stations.end()) {
			continue;
		}
		const Station &st = sit->second;
		StaticBody body;
		body.id = st.id;
		body.org = st.org;
		body.x = st.x;
		body.y = st.y;
		body.radius = st.hull_radius;
		body.sensor_range = st.sensor_range;
		body.weapon_reach = st.weapon_range;
		pairs_examined++;
		const double collision_radius = self.collision_radius + body.radius + margin;
		if (!body_too_far(self, body.x, body.y, collision_radius, false)) {
			bool immediate = false;
			double t_abs = 0.0;
			if (pair_earliest_entry(self.px, self.py, self.vx, self.vy, self.t_end, body.x, body.y, 0.0, 0.0, kInfinity,
									collision_radius, collision_horizon, true, t_abs, immediate)) {
				push(4, due_from(immediate, t_abs), self.id, body.id, self.version, 0);
			}
		}
		if (is_hostile(self.org, body.org)) {
			const double contact_radius = std::max(
				{collision_radius, self.sensor_range, self.weapon_reach, body.sensor_range, body.weapon_reach});
			if (!body_too_far(self, body.x, body.y, contact_radius, true)) {
				bool immediate = false;
				double t_abs = 0.0;
				if (pair_earliest_entry(self.px, self.py, self.vx, self.vy, self.t_end, body.x, body.y, 0.0, 0.0,
										kInfinity, contact_radius, contact_horizon, true, t_abs, immediate)) {
					push(3, due_from(immediate, t_abs), self.id, body.id, self.version, 0);
				}
			}
		}
	}
	for (Id oid : well->obstacle_ids) {
		const auto oit = _obstacles.find(oid);
		if (oit == _obstacles.end()) {
			continue;
		}
		const Obstacle &ob = oit->second;
		pairs_examined++;
		const double collision_radius = self.collision_radius + ob.radius + margin;
		if (body_too_far(self, ob.x, ob.y, collision_radius, false)) {
			continue;
		}
		bool immediate = false;
		double t_abs = 0.0;
		if (pair_earliest_entry(self.px, self.py, self.vx, self.vy, self.t_end, ob.x, ob.y, 0.0, 0.0, kInfinity,
								collision_radius, collision_horizon, true, t_abs, immediate)) {
			push(5, due_from(immediate, t_abs), self.id, ob.id, self.version, 0);
		}
	}
	WorkStats &work = _in_step ? _report.work : _pending_work;
	work.incremental_predictions++;
	work.pairs_examined += pairs_examined;
	refresh_prediction(*well);
}

} // namespace world
