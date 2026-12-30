#include "core/world_simulation.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <map>
#include <queue>
#include <string>
#include <sys/resource.h>
#include <utility>
#include <vector>

// 纯核心压力夹具：200 井 4000 人、600/1200/4000 在航船，均匀/集中（hub 井）/更密集探针。
// 计时只包围 sim.advance()；场景调度（航点复核、玩家进出、危险上报、调船、站内人员休息）在计时外。
using namespace world;

namespace {

constexpr double kPi = 3.14159265358979323846;

struct Rng {
	uint64_t state = 0;
	explicit Rng(uint64_t seed) : state(seed ? seed : 0x9E3779B97F4A7C15ULL) {}
	uint64_t next() {
		uint64_t z = (state += 0x9E3779B97F4A7C15ULL);
		z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
		z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
		return z ^ (z >> 31);
	}
	double unit() {
		return double(next() >> 11) * (1.0 / 9007199254740992.0);
	}
	int64_t range(int64_t low, int64_t high) {
		if (high <= low) {
			return low;
		}
		return low + static_cast<int64_t>(next() % static_cast<uint64_t>(high - low + 1));
	}
};

struct Config {
	int ships = 600;
	int couriers = 24;
	int wells = 200;
	int persons = 4000;
	int hub_count = 8;
	double hub_share = 0.8;
	int64_t seconds = 300;
	int64_t warmup = 600;
	int review_min = 45;
	int review_max = 150;
	int pirate_permille = 12;
	int escort_permille = 12;
	uint64_t seed = 20261229;
	std::string mode = "uniform";
	std::string label = "uniform_600";
	std::string out;
	bool mid_restore = false;
};

struct Stats {
	std::vector<double> ticks_ms;
	std::vector<double> frame_ms;
	std::vector<double> buckets_ms;
	double save_ms = 0.0;
	double load_ms = 0.0;
	int64_t snapshot_bytes = 0;
};

double percentile(const std::vector<double> &sorted, double p) {
	if (sorted.empty()) {
		return 0.0;
	}
	size_t idx = static_cast<size_t>(std::ceil(p * static_cast<double>(sorted.size())));
	if (idx == 0) {
		idx = 1;
	}
	if (idx > sorted.size()) {
		idx = sorted.size();
	}
	return sorted[idx - 1];
}

double mean_of(const std::vector<double> &values) {
	if (values.empty()) {
		return 0.0;
	}
	double sum = 0.0;
	for (double v : values) {
		sum += v;
	}
	return sum / static_cast<double>(values.size());
}

struct Timing {
	double median = 0.0;
	double p95 = 0.0;
	double p99 = 0.0;
	double p99_9 = 0.0;
	double max = 0.0;
	double mean = 0.0;
	int64_t count = 0;
};

Timing summarize(std::vector<double> values) {
	Timing t;
	if (values.empty()) {
		return t;
	}
	t.count = static_cast<int64_t>(values.size());
	t.mean = mean_of(values);
	std::sort(values.begin(), values.end());
	t.median = percentile(values, 0.5);
	t.p95 = percentile(values, 0.95);
	t.p99 = percentile(values, 0.99);
	t.p99_9 = percentile(values, 0.999);
	t.max = values.back();
	return t;
}

StationDef make_station(Id id, Id well, Id org, double x, double y, double exit_x, double exit_y) {
	StationDef st;
	st.id = id;
	st.well = well;
	st.org = org;
	st.x = x;
	st.y = y;
	st.sensor_range = 900.0;
	st.weapon_range = 900.0;
	st.hull_radius = 120.0;
	st.dock_radius = 150.0;
	st.exit_offset_x = exit_x;
	st.exit_offset_y = exit_y;
	st.berth_capacity = 16;
	st.open = true;
	return st;
}

ShipProfile profile_for(int org, double cruise, double sensor, double reach, double shield, double regen) {
	ShipProfile p;
	p.org = static_cast<Id>(org);
	p.cruise_speed = cruise;
	p.sensor_range = sensor;
	p.weapon_reach = reach;
	p.collision_radius = 16.0;
	p.shield_max = shield;
	p.shield = shield;
	p.shield_regen_per_sec = regen;
	p.shield_delay_steps = 120;
	p.heat_max = 100.0;
	p.heat = 0.0;
	p.heat_cool_per_sec = 5.0;
	p.jump_range_hops = 1;
	p.cargo_ready = true;
	return p;
}

double peak_rss_mb() {
	struct rusage usage;
	if (getrusage(RUSAGE_SELF, &usage) != 0) {
		return 0.0;
	}
#ifdef __APPLE__
	return static_cast<double>(usage.ru_maxrss) / (1024.0 * 1024.0);
#else
	return static_cast<double>(usage.ru_maxrss) / 1024.0;
#endif
}

void write_json_string(std::FILE *f, const std::string &s) {
	std::fputc('"', f);
	for (char c : s) {
		if (c == '"' || c == '\\') {
			std::fputc('\\', f);
		}
		std::fputc(c, f);
	}
	std::fputc('"', f);
}

} // namespace

int main(int argc, char **argv) {
	Config cfg;
	for (int i = 1; i < argc; ++i) {
		const std::string arg = argv[i];
		auto need = [&](const char *name) -> const char * {
			if (i + 1 >= argc) {
				std::fprintf(stderr, "missing value for %s\n", name);
				std::exit(2);
			}
			return argv[++i];
		};
		if (arg == "--ships") {
			cfg.ships = std::atoi(need("--ships"));
		} else if (arg == "--couriers") {
			cfg.couriers = std::atoi(need("--couriers"));
		} else if (arg == "--wells") {
			cfg.wells = std::atoi(need("--wells"));
		} else if (arg == "--persons") {
			cfg.persons = std::atoi(need("--persons"));
		} else if (arg == "--seconds") {
			cfg.seconds = std::atoll(need("--seconds"));
		} else if (arg == "--warmup") {
			cfg.warmup = std::atoll(need("--warmup"));
		} else if (arg == "--review-min") {
			cfg.review_min = std::atoi(need("--review-min"));
		} else if (arg == "--review-max") {
			cfg.review_max = std::atoi(need("--review-max"));
		} else if (arg == "--pirate-permille") {
			cfg.pirate_permille = std::atoi(need("--pirate-permille"));
		} else if (arg == "--escort-permille") {
			cfg.escort_permille = std::atoi(need("--escort-permille"));
		} else if (arg == "--hub-count") {
			cfg.hub_count = std::atoi(need("--hub-count"));
		} else if (arg == "--hub-share") {
			cfg.hub_share = std::atof(need("--hub-share"));
		} else if (arg == "--seed") {
			cfg.seed = std::strtoull(need("--seed"), nullptr, 10);
		} else if (arg == "--mode") {
			cfg.mode = need("--mode");
		} else if (arg == "--label") {
			cfg.label = need("--label");
		} else if (arg == "--out") {
			cfg.out = need("--out");
		} else if (arg == "--mid-restore") {
			cfg.mid_restore = std::atoi(need("--mid-restore")) != 0;
		} else if (arg == "--help") {
			std::printf("world_stress_test --ships N --mode uniform|hub|dense --seconds S [--out file.json]\n");
			return 0;
		} else {
			std::fprintf(stderr, "unknown arg %s\n", arg.c_str());
			return 2;
		}
	}
	const int W = cfg.wells;
	const int N = cfg.ships;
	const int C = cfg.couriers;
	const int64_t total_ticks = cfg.seconds * 60;
	const double kStationRadius = 9000.0;
	const double kGateRadius = 12500.0;
	const double station_angle[4] = {0.5, 2.1, 3.7, 5.3};
	const double gate_angle = -0.9;
	const double kMerchantMaxR = 12000.0;
	const double kEscortMaxR = 14000.0;
	const double kPirateMinR = 9500.0;
	const double kPirateMaxR = 15000.0;
	const double kDenseR = 6000.0;

	WorldSimulation sim;
	Options opt;
	opt.wake_lead_steps = 12;
	opt.contact_horizon_steps = 600;
	opt.collision_horizon_steps = 120;
	opt.l1_retain_steps = 1800;
	opt.l2_safe_steps = 600;
	opt.idle_cache_steps = 7200;
	if (!sim.configure(cfg.seed, opt)) {
		std::fprintf(stderr, "configure failed: %s\n", sim.last_error());
		return 2;
	}
	uint64_t token = sim.acquire_writer(1);
	auto must = [&](Status st) {
		if (st != Status::OK) {
			std::fprintf(stderr, "setup failed at line %d: status=%d error=%s\n", __LINE__, int(st), sim.last_error());
			std::exit(3);
		}
	};

	// --- 静态世界：井、4 站/井、1 门/井（链到下一井）、1 障碍/井 ---
	for (int w = 1; w <= W; ++w) {
		must(sim.add_well(token, static_cast<Id>(w)));
	}
	for (int w = 1; w <= W; ++w) {
		for (int k = 0; k < 4; ++k) {
			const double x = kStationRadius * std::cos(station_angle[k]);
			const double y = kStationRadius * std::sin(station_angle[k]);
			const Id sid = static_cast<Id>(w) * 10 + static_cast<Id>(k + 1);
			must(sim.add_station(token, make_station(sid, static_cast<Id>(w), 4, x, y, x * 0.045, y * 0.045)));
		}
		GateDef g;
		g.id = static_cast<Id>(w) * 10 + 9;
		g.well = static_cast<Id>(w);
		g.x = kGateRadius * std::cos(gate_angle);
		g.y = kGateRadius * std::sin(gate_angle);
		g.radius = 220.0;
		must(sim.add_gate(token, g));
		must(sim.add_obstacle(token, static_cast<Id>(w) * 10 + 8, static_cast<Id>(w), -20000.0 * std::cos(2.1),
							  -20000.0 * std::sin(2.1), 200.0));
	}
	for (int w = 1; w <= W; ++w) {
		GateLinkDef link;
		link.gate = static_cast<Id>(w) * 10 + 9;
		link.dest_well = static_cast<Id>(w % W + 1);
		link.dest_gate = static_cast<Id>(w % W + 1) * 10 + 9;
		link.jump_steps = 360;
		must(sim.add_gate_link(token, link));
	}
	// 敌对关系：海盗(2) 与 商船/护航(1,3) 不敌对以降低无缘由警报；海盗(2) 与 护航(3) 敌对。
	// 这样多数井长期处于 L3，只有真实遭遇触发 L2。
	must(sim.set_hostility(token, 2, 3, true));

	Rng rng(cfg.seed * 0x9E3779B97F4A7C15ULL + 17);
	std::vector<Id> ship_id(N);
	std::vector<Id> ship_well(N);
	std::vector<int> ship_org(N);
	std::vector<double> ship_speed(N);
	std::vector<int64_t> ship_next_review(N);
	std::vector<int> well_ships(W + 1, 0);
	std::vector<std::vector<int>> well_ship_list(W + 1);

	auto in_zone = [&](int org) -> std::pair<double, double> {
		double r = 0.0;
		if (cfg.mode == "dense") {
			r = kDenseR * std::sqrt(rng.unit());
		} else if (org == 2) {
			r = std::sqrt(kPirateMinR * kPirateMinR +
						  (kPirateMaxR * kPirateMaxR - kPirateMinR * kPirateMinR) * rng.unit());
		} else if (org == 3) {
			r = kEscortMaxR * std::sqrt(rng.unit());
		} else {
			r = kMerchantMaxR * std::sqrt(rng.unit());
		}
		const double a = rng.unit() * 2.0 * kPi;
		return {r * std::cos(a), r * std::sin(a)};
	};
	auto pick_well = [&](int i) -> Id {
		if (cfg.mode == "dense") {
			return 1;
		}
		if (cfg.mode == "hub") {
			const int hub_ships = static_cast<int>(double(N) * cfg.hub_share);
			if (i < hub_ships) {
				return static_cast<Id>(i % cfg.hub_count + 1);
			}
			const int others = W - cfg.hub_count;
			return static_cast<Id>(cfg.hub_count + (i - hub_ships) % others + 1);
		}
		return static_cast<Id>(i % W + 1);
	};

	// 调船/跃迁船（已靠泊，有驾驶员；不改变巡航交通的层分布）。
	// 人员先登记驾驶席，剩余的人放入站内。
	std::vector<Id> courier_id(C);
	std::vector<Id> courier_well(C);
	std::vector<int64_t> courier_next(C, 60);
	std::vector<int> courier_station_k(C, 0);
	for (int c = 0; c < C; ++c) {
		courier_id[c] = static_cast<Id>(200000 + c);
		Id well = 1;
		if (cfg.mode == "hub") {
			well = static_cast<Id>(c < C * 3 / 4 ? (c % cfg.hub_count + 1) : (c % W + 1));
		} else if (cfg.mode == "dense") {
			well = 1;
		} else {
			well = static_cast<Id>(c % W + 1);
		}
		courier_well[c] = well;
		courier_station_k[c] = c % 4;
		const Id sid = well * 10 + static_cast<Id>(courier_station_k[c] + 1);
		ShipInit init;
		init.id = courier_id[c];
		init.org = 1;
		init.loc = LocationKind::BERTH;
		init.station = sid;
		init.berth = -1;
		init.profile = profile_for(1, 200.0, 600.0, 0.0, 80.0, 4.0);
		must(sim.register_ship(token, init));
	}

	for (int i = 0; i < N; ++i) {
		ship_id[i] = static_cast<Id>(100000 + i);
		ship_well[i] = pick_well(i);
		const int64_t roll = static_cast<int64_t>(rng.next() % 1000);
		const int org = roll < cfg.pirate_permille ? 2 : (roll < cfg.pirate_permille + cfg.escort_permille ? 3 : 1);
		ship_org[i] = org;
		ship_speed[i] = org == 2 ? 150.0 : (org == 3 ? 140.0 : 120.0);
		const std::pair<double, double> p = in_zone(org);
		ShipInit init;
		init.id = ship_id[i];
		init.org = static_cast<Id>(org);
		init.loc = LocationKind::FLYING;
		init.well = ship_well[i];
		init.x = p.first;
		init.y = p.second;
		init.vx = 0.0;
		init.vy = 0.0;
		if (org == 2) {
			init.profile = profile_for(2, 150.0, 700.0, 1400.0, 60.0, 5.0);
		} else if (org == 3) {
			init.profile = profile_for(3, 140.0, 800.0, 1800.0, 140.0, 8.0);
		} else {
			init.profile = profile_for(1, 120.0, 600.0, 0.0, 80.0, 4.0);
		}
		must(sim.register_ship(token, init));
		well_ships[ship_well[i]]++;
		well_ship_list[static_cast<int>(ship_well[i])].push_back(i);
		ship_next_review[i] = rng.range(1, cfg.review_max);
		const std::pair<double, double> wp = in_zone(org);
		must(sim.set_trajectory_to(token, ship_id[i], wp.first, wp.second, ship_speed[i]));
	}

	// 人员：先给调船船与在航船配驾驶员，剩余进站并周期休息。
	std::vector<Id> station_person;
	std::vector<Id> station_person_station;
	std::vector<int32_t> station_person_room;
	Id next_person = 1;
	for (int c = 0; c < C; ++c) {
		must(sim.register_person(token, next_person));
		must(sim.place_person_aboard(token, next_person, courier_id[c], true));
		++next_person;
	}
	for (int i = 0; i < N; ++i) {
		if (next_person > static_cast<Id>(cfg.persons)) {
			break;
		}
		must(sim.register_person(token, next_person));
		must(sim.place_person_aboard(token, next_person, ship_id[i], true));
		++next_person;
	}
	while (next_person <= static_cast<Id>(cfg.persons)) {
		const Id person = next_person++;
		must(sim.register_person(token, person));
		const int w = static_cast<int>(rng.range(1, W));
		const int k = static_cast<int>(rng.range(0, 3));
		const Id sid = static_cast<Id>(w) * 10 + static_cast<Id>(k + 1);
		const int32_t room = static_cast<int32_t>(rng.range(1, 8));
		must(sim.place_person_station(token, person, sid, room, 0));
		station_person.push_back(person);
		station_person_station.push_back(sid);
		station_person_room.push_back(room);
	}
	// 站内人员的周期休息/醒来（由事件驱动；不参与计时）。休息结束事件先发，之后空闲一段再排下一次休息。
	std::map<Id, int64_t> rest_until;
	std::priority_queue<std::pair<int64_t, size_t>, std::vector<std::pair<int64_t, size_t>>, std::greater<>> rest_due;
	for (size_t i = 0; i < station_person.size(); ++i) {
		const int64_t until = rng.range(120, 2400);
		if (sim.person_go_rest(token, station_person[i], station_person_station[i], station_person_room[i], until) ==
			Status::OK) {
			rest_until[station_person[i]] = until;
			rest_due.push({until + rng.range(30, 600), i});
		} else {
			rest_due.push({rng.range(60, 600), i});
		}
	}

	// 调船与玩家/危险调度状态。
	std::vector<int64_t> courier_dwell(C, 0);
	std::vector<int> layer(W + 1, 3);
	int64_t last_pred[201] = {0};
	int32_t last_kind[201] = {0};
	int64_t wake_by_kind[6] = {0, 0, 0, 0, 0, 0};
	auto refresh_layers = [&]() {
		for (int w = 1; w <= W; ++w) {
			WellView v;
			if (sim.get_well(static_cast<Id>(w), v)) {
				layer[w] = v.layer;
			}
		}
	};
	refresh_layers();

	struct Visit {
		Id player;
		Id well;
		int64_t leave_tick;
	};
	std::vector<Visit> visits;
	int64_t next_visit = rng.range(30, 240);
	int64_t next_player_id = 1000000;
	struct Danger {
		Id well;
		int64_t off_tick;
	};
	std::vector<Danger> dangers;
	int64_t next_danger = rng.range(600, 1800);

	// 物理层内由“战斗模块”推进位置：层切入物理时取真实位置速度，之后每步匀速写回。
	std::vector<double> phys_x(N, 0.0), phys_y(N, 0.0), phys_vx(N, 0.0), phys_vy(N, 0.0);
	std::vector<char> phys_active(N, 0);
	auto physics_enter = [&](int w) {
		for (int i : well_ship_list[w]) {
			ShipView sv;
			if (sim.get_ship(ship_id[i], sv) && sv.loc == LocationKind::FLYING && sv.well == static_cast<Id>(w)) {
				phys_x[i] = sv.x;
				phys_y[i] = sv.y;
				phys_vx[i] = sv.vx;
				phys_vy[i] = sv.vy;
				phys_active[i] = 1;
			}
		}
	};
	auto physics_leave = [&](int w) {
		for (int i : well_ship_list[w]) {
			phys_active[i] = 0;
		}
	};

	// 航点复核优先队列。
	using ReviewItem = std::pair<int64_t, int>;
	std::priority_queue<ReviewItem, std::vector<ReviewItem>, std::greater<ReviewItem>> reviews;
	for (int i = 0; i < N; ++i) {
		reviews.push({ship_next_review[i], i});
	}

	// 统计。
	Stats stats;
	WorkStats total_work;
	int64_t notices[32] = {0};
	int64_t peak_pending = 0;
	int64_t peak_flying = 0;
	int64_t sampled_predictions = 0;
	std::vector<int64_t> wake_latency;
	int64_t person_wake_latency_max = 0;
	int64_t measured_ships = 0;

	const int64_t measure_start = cfg.warmup + 1;
	const int64_t measure_end = cfg.warmup + total_ticks;
	const int64_t mid_tick = cfg.mid_restore ? (measure_start + measure_end) / 2 : -1;
	std::vector<double> bucket_acc;
	bucket_acc.reserve(64);
	double frame_bucket = 0.0;
	int bucket_ticks = 0;

	using Clock = std::chrono::steady_clock;

	for (int64_t tick = 1; tick <= measure_end; ++tick) {
		const auto frame_start = Clock::now();
		// 1) 站内人员空闲后再次安排休息（在计时外写入外部事实）。
		while (!rest_due.empty() && rest_due.top().first <= tick) {
			const size_t idx = rest_due.top().second;
			rest_due.pop();
			const int64_t until = tick + rng.range(300, 3600);
			const Status st = sim.person_go_rest(token, station_person[idx], station_person_station[idx],
												 station_person_room[idx], until);
			if (st == Status::OK) {
				rest_until[station_person[idx]] = until;
				rest_due.push({until + rng.range(30, 600), idx});
			} else {
				rest_due.push({tick + 60, idx});
			}
		}

		// 2) 玩家进入/离开太空。
		for (size_t i = 0; i < visits.size();) {
			if (visits[i].leave_tick <= tick) {
				must(sim.set_space_player(token, visits[i].well, visits[i].player, false));
				visits[i] = visits.back();
				visits.pop_back();
			} else {
				++i;
			}
		}
		if (tick >= next_visit) {
			const Id well = static_cast<Id>(rng.range(1, W));
			const Id player = next_player_id++;
			must(sim.set_space_player(token, well, player, true));
			visits.push_back({player, well, tick + rng.range(120, 480)});
			next_visit = tick + rng.range(90, 240);
		}

		// 3) 危险上报开/关（模拟战斗模块）。
		for (size_t i = 0; i < dangers.size();) {
			if (dangers[i].off_tick <= tick) {
				must(sim.set_well_danger(token, dangers[i].well, false));
				dangers[i] = dangers.back();
				dangers.pop_back();
			} else {
				++i;
			}
		}
		if (tick >= next_danger) {
			Id well = static_cast<Id>(rng.range(1, W));
			if (cfg.mode == "hub" && rng.unit() < 0.65) {
				well = static_cast<Id>(rng.range(1, cfg.hub_count));
			}
			must(sim.set_well_danger(token, well, true));
			dangers.push_back({well, tick + rng.range(120, 360)});
			next_danger = tick + rng.range(900, 2400);
		}

		// 4) 到期的 L3 航点复核：只对航迹层井内的船提交新航迹。
		while (!reviews.empty() && reviews.top().first <= tick) {
			const int i = reviews.top().second;
			reviews.pop();
			if (layer[ship_well[i]] == 3) {
				const std::pair<double, double> wp = in_zone(ship_org[i]);
				if (sim.set_trajectory_to(token, ship_id[i], wp.first, wp.second, ship_speed[i]) == Status::OK) {
					reviews.push({tick + rng.range(cfg.review_min, cfg.review_max), i});
				} else {
					reviews.push({tick + 15, i});
				}
			} else {
				reviews.push({tick + 15, i});
			}
		}

		// 5) 调船（泊位→泊位/跨井跃迁）。
		for (int c = 0; c < C; ++c) {
			if (tick < courier_next[c] || tick < courier_dwell[c]) {
				continue;
			}
			ShipView cv;
			if (!sim.get_ship(courier_id[c], cv)) {
				continue;
			}
			if (cv.loc != LocationKind::BERTH ||
				(cv.order_phase != OrderPhase::COMPLETED && cv.order_phase != OrderPhase::CANCELLED &&
				 cv.order_phase != OrderPhase::NONE)) {
				courier_next[c] = tick + 60;
				continue;
			}
			Id dest_well = courier_well[c];
			bool jump = false;
			if (rng.unit() < 0.35 && W > 1) {
				dest_well = static_cast<Id>(dest_well % W + 1);
				jump = true;
			}
			const int k = static_cast<int>(rng.range(0, 3));
			const Id dest_station = dest_well * 10 + static_cast<Id>(k + 1);
			const Status st =
				sim.order_move_to_station(token, courier_id[c], dest_station, static_cast<Id>(tick), NO_ID);
			if (st == Status::OK) {
				courier_well[c] = dest_well;
				courier_next[c] = tick + 120000;
				(void)jump;
			} else {
				courier_next[c] = tick + 120;
			}
		}

		// 6) 样本预测唤醒时刻（用于层切换延迟统计），每 60 步采样一次。
		if ((tick % 60) == 1 || tick == measure_start) {
			for (int w = 1; w <= W; ++w) {
				WellView wv;
				if (sim.get_well(static_cast<Id>(w), wv)) {
					last_pred[w] = wv.layer == 3 ? wv.predicted_wake_tick : 0;
					last_kind[w] = wv.layer == 3 ? wv.wake_kind : 0;
				}
			}
		}

		// 6b) 物理层船由外部按上一段真实速度匀速推进并写回（计时外）；层内调船仍由核心按位置提交。
		for (int w = 1; w <= W; ++w) {
			if (layer[w] == 3 || well_ship_list[w].empty()) {
				continue;
			}
			for (int i : well_ship_list[w]) {
				if (!phys_active[i]) {
					continue;
				}
				phys_x[i] += phys_vx[i] / 60.0;
				phys_y[i] += phys_vy[i] / 60.0;
				(void)sim.set_ship_pose(token, ship_id[i], phys_x[i], phys_y[i], phys_vx[i], phys_vy[i]);
			}
		}

		// 7) 权威推进（计时范围只包住这里）。
		const auto start = Clock::now();
		const Status st = sim.advance(token, tick);
		const auto finish = Clock::now();
		if (st != Status::OK) {
			std::fprintf(stderr, "advance failed at tick %lld: %s\n", static_cast<long long>(tick), sim.last_error());
			return 4;
		}
		const double elapsed_ms = std::chrono::duration<double, std::milli>(finish - start).count();
		const double frame_elapsed_ms = std::chrono::duration<double, std::milli>(finish - frame_start).count();
		const StepReport &report = sim.last_report();
		const bool measuring = tick >= measure_start;
		if (measuring) {
			stats.ticks_ms.push_back(elapsed_ms);
			stats.frame_ms.push_back(frame_elapsed_ms);
			frame_bucket += frame_elapsed_ms;
			++bucket_ticks;
			if (bucket_ticks == 60) {
				stats.buckets_ms.push_back(frame_bucket);
				frame_bucket = 0.0;
				bucket_ticks = 0;
			}
		}

		// 8) 计时外处理报告：层变化、休息/调船事件、统计。
		for (const LayerChange &c : report.layer_changes) {
			const int w = static_cast<int>(c.well);
			if (c.from == 3 && c.to != 3) {
				physics_enter(w);
			} else if (c.from != 3 && c.to == 3) {
				physics_leave(w);
			}
			layer[w] = c.to;
			if (measuring && c.to == 2 && c.reason == static_cast<int32_t>(TransitionReason::WAKE_CONTACT)) {
				const int64_t sampled = last_pred[static_cast<int>(c.well)];
				if (sampled > 0) {
					wake_latency.push_back(tick - sampled);
				}
				if (last_kind[static_cast<int>(c.well)] >= 0 && last_kind[static_cast<int>(c.well)] < 6) {
					wake_by_kind[last_kind[static_cast<int>(c.well)]]++;
				}
				++sampled_predictions;
			}
		}
		if (measuring) {
			const WorkStats &w = report.work;
			total_work.steps += w.steps;
			total_work.dirty_wells += w.dirty_wells;
			total_work.predictions += w.predictions;
			total_work.incremental_predictions += w.incremental_predictions;
			total_work.pairs_examined += w.pairs_examined;
			total_work.events_processed += w.events_processed;
			total_work.events_stale += w.events_stale;
			total_work.layer_changes += w.layer_changes;
			total_work.wakes += w.wakes;
			total_work.undocks += w.undocks;
			total_work.docks += w.docks;
			total_work.jumps_started += w.jumps_started;
			total_work.jump_arrivals += w.jump_arrivals;
			total_work.person_wakes += w.person_wakes;
			total_work.cache_releases += w.cache_releases;
			total_work.order_blocks += w.order_blocks;
			for (int l = 0; l < 4; ++l) {
				total_work.well_steps[l] += w.well_steps[l];
				total_work.ship_steps[l] += w.ship_steps[l];
				measured_ships += 0;
			}
		}
		for (const WorldEvent &e : report.events) {
			const int idx = static_cast<int>(e.kind);
			if (idx >= 0 && idx < 32) {
				notices[idx]++;
			}
			if (e.kind == Notice::ORDER_COMPLETED && e.ship >= 200000ULL) {
				const int ci = static_cast<int>(e.ship - 200000ULL);
				if (ci >= 0 && ci < C) {
					courier_next[ci] = tick + rng.range(60, 1200);
					if (e.station != NO_ID) {
						courier_well[ci] = e.station / 10;
					}
				}
			}
			if (e.kind == Notice::PERSON_ACTIVITY_ENDED && measuring) {
				const auto it = rest_until.find(e.person);
				if (it != rest_until.end()) {
					const int64_t lateness = e.tick - it->second;
					if (lateness > person_wake_latency_max) {
						person_wake_latency_max = lateness;
					}
					rest_until.erase(it);
				}
			}
		}
		const int64_t pending = sim.pending_event_count();
		if (pending > peak_pending) {
			peak_pending = pending;
		}
		if ((tick % 60) == 0) {
			const int64_t flying = report.work.ship_steps[0] + report.work.ship_steps[1] + report.work.ship_steps[2] +
								   report.work.ship_steps[3];
			if (flying > peak_flying) {
				peak_flying = flying;
			}
		}

		// 9) 中途存读档续跑：保存到文本、载入新实例并重新获取写权，随后继续同一时间线。
		if (tick == mid_tick) {
			std::string text;
			const auto s0 = Clock::now();
			sim.save_text(text);
			const auto s1 = Clock::now();
			WorldSimulation fresh;
			const bool loaded = fresh.load_text(text);
			const auto s2 = Clock::now();
			if (!loaded) {
				std::fprintf(stderr, "mid-run snapshot load failed: %s\n", fresh.last_error());
				return 5;
			}
			stats.save_ms = std::chrono::duration<double, std::milli>(s1 - s0).count();
			stats.load_ms = std::chrono::duration<double, std::milli>(s2 - s1).count();
			stats.snapshot_bytes = static_cast<int64_t>(text.size());
			const uint64_t new_token = fresh.acquire_writer(1);
			if (new_token == 0) {
				std::fprintf(stderr, "mid-run writer acquire failed\n");
				return 5;
			}
			sim = std::move(fresh);
			token = new_token;
			refresh_layers();
		}
	}
	if (bucket_ticks > 0) {
		stats.buckets_ms.push_back(frame_bucket);
	}

	// 结束状态统计。
	int end_layers[4] = {0, 0, 0, 0};
	int end_flying = 0;
	int end_berthed = 0;
	int end_transit = 0;
	for (int w = 1; w <= W; ++w) {
		WellView v;
		if (sim.get_well(static_cast<Id>(w), v)) {
			end_layers[v.layer]++;
			end_flying += v.ship_count;
		}
	}
	for (int c = 0; c < C; ++c) {
		ShipView v;
		if (sim.get_ship(courier_id[c], v)) {
			if (v.loc == LocationKind::BERTH) {
				++end_berthed;
			} else if (v.loc == LocationKind::TRANSIT) {
				++end_transit;
			}
		}
	}

	const Timing tick_t = summarize(stats.ticks_ms);
	const Timing frame_t = summarize(stats.frame_ms);
	const Timing bucket_t = summarize(stats.buckets_ms);
	const double measured = static_cast<double>(std::max<int64_t>(1, total_work.steps));
	const int64_t n_wakes = static_cast<int64_t>(wake_latency.size());
	int64_t wake_max = 0;
	if (!wake_latency.empty()) {
		wake_max = *std::max_element(wake_latency.begin(), wake_latency.end());
	}

	{
		std::FILE *f = cfg.out.empty() ? stdout : std::fopen(cfg.out.c_str(), "wb");
		if (!f) {
			std::fprintf(stderr, "cannot open %s\n", cfg.out.c_str());
			return 6;
		}
		std::fprintf(f, "{\n  \"label\": ");
		write_json_string(f, cfg.label);
		std::fprintf(f, ",\n  \"config\": {\"ships\": %d, \"couriers\": %d, \"wells\": %d, \"persons\": %d, ", N, C, W,
					 cfg.persons);
		std::fprintf(f, "\"mode\": ");
		write_json_string(f, cfg.mode);
		std::fprintf(f, ", \"seconds\": %lld, \"ticks\": %lld, \"warmup_ticks\": %lld, \"seed\": %llu, ",
					 static_cast<long long>(cfg.seconds), static_cast<long long>(total_ticks),
					 static_cast<long long>(cfg.warmup), static_cast<unsigned long long>(cfg.seed));
		std::fprintf(f,
					 "\"review_min\": %d, \"review_max\": %d, \"hub_count\": %d, \"hub_share\": %.2f, "
					 "\"mid_restore\": %s},\n",
					 cfg.review_min, cfg.review_max, cfg.hub_count, cfg.hub_share, cfg.mid_restore ? "true" : "false");
		std::fprintf(f,
					 "  \"timing_tick_ms\": {\"count\": %lld, \"mean\": %.4f, \"median\": %.4f, \"p95\": %.4f, "
					 "\"p99\": %.4f, \"p99_9\": %.4f, \"max\": %.4f},\n",
					 static_cast<long long>(tick_t.count), tick_t.mean, tick_t.median, tick_t.p95, tick_t.p99,
					 tick_t.p99_9, tick_t.max);
		std::fprintf(f,
					 "  \"timing_frame_tick_ms\": {\"count\": %lld, \"mean\": %.4f, \"median\": %.4f, \"p95\": %.4f, "
					 "\"p99\": %.4f, \"p99_9\": %.4f, \"max\": %.4f},\n",
					 static_cast<long long>(frame_t.count), frame_t.mean, frame_t.median, frame_t.p95, frame_t.p99,
					 frame_t.p99_9, frame_t.max);
		std::fprintf(f,
					 "  \"timing_game_second_ms\": {\"count\": %lld, \"mean\": %.4f, \"median\": %.4f, \"p95\": %.4f, "
					 "\"p99\": %.4f, \"p99_9\": %.4f, \"max\": %.4f, \"source\": \"frame_ms_sum_60ticks\"},\n",
					 static_cast<long long>(bucket_t.count), bucket_t.mean, bucket_t.median, bucket_t.p95, bucket_t.p99,
					 bucket_t.p99_9, bucket_t.max);
		std::fprintf(
			f,
			"  \"work\": {\"steps\": %lld, \"predictions\": %lld, \"incremental_predictions\": %lld, "
			"\"dirty_wells\": %lld, \"pairs_examined\": %lld, \"pairs_per_second\": %.1f, \"events_processed\": %lld, "
			"\"events_stale\": %lld, \"layer_changes\": %lld, \"wakes\": %lld, \"undocks\": %lld, "
			"\"docks\": %lld, \"jumps_started\": %lld, \"jump_arrivals\": %lld, \"person_wakes\": %lld, "
			"\"cache_releases\": %lld, \"order_blocks\": %lld, \"avg_wells_by_layer\": [%.3f, %.3f, %.3f, %.3f], "
			"\"avg_flying_by_layer\": [%.3f, %.3f, %.3f, %.3f], \"peak_flying_step_ships\": %lld, "
			"\"peak_pending_events\": %lld},\n",
			static_cast<long long>(total_work.steps), static_cast<long long>(total_work.predictions),
			static_cast<long long>(total_work.incremental_predictions), static_cast<long long>(total_work.dirty_wells),
			static_cast<long long>(total_work.pairs_examined),
			static_cast<double>(total_work.pairs_examined) / measured * 60.0,
			static_cast<long long>(total_work.events_processed), static_cast<long long>(total_work.events_stale),
			static_cast<long long>(total_work.layer_changes), static_cast<long long>(total_work.wakes),
			static_cast<long long>(total_work.undocks), static_cast<long long>(total_work.docks),
			static_cast<long long>(total_work.jumps_started), static_cast<long long>(total_work.jump_arrivals),
			static_cast<long long>(total_work.person_wakes), static_cast<long long>(total_work.cache_releases),
			static_cast<long long>(total_work.order_blocks), double(total_work.well_steps[0]) / measured,
			double(total_work.well_steps[1]) / measured, double(total_work.well_steps[2]) / measured,
			double(total_work.well_steps[3]) / measured, double(total_work.ship_steps[0]) / measured,
			double(total_work.ship_steps[1]) / measured, double(total_work.ship_steps[2]) / measured,
			double(total_work.ship_steps[3]) / measured, static_cast<long long>(peak_flying),
			static_cast<long long>(peak_pending));
		std::fprintf(
			f,
			"  \"end_state\": {\"wells_by_layer\": [%d, %d, %d, %d], \"flying\": %d, \"berthed_couriers\": %d, "
			"\"transit_couriers\": %d, \"pending_events\": %lld},\n",
			end_layers[0], end_layers[1], end_layers[2], end_layers[3], end_flying, end_berthed, end_transit,
			static_cast<long long>(sim.pending_event_count()));
		std::fprintf(
			f,
			"  \"latency\": {\"person_wake_max_ticks\": %lld, \"wake_contact_events\": %lld, "
			"\"wake_contact_max_ticks\": %lld, \"wake_contact_by_kind\": [%lld, %lld, %lld, %lld, %lld, %lld]},\n",
			static_cast<long long>(person_wake_latency_max), static_cast<long long>(n_wakes),
			static_cast<long long>(wake_max), static_cast<long long>(wake_by_kind[0]),
			static_cast<long long>(wake_by_kind[1]), static_cast<long long>(wake_by_kind[2]),
			static_cast<long long>(wake_by_kind[3]), static_cast<long long>(wake_by_kind[4]),
			static_cast<long long>(wake_by_kind[5]));
		std::fprintf(f,
					 "  \"snapshot\": {\"mid_restore\": %s, \"save_ms\": %.3f, \"load_ms\": %.3f, \"bytes\": %lld},\n",
					 cfg.mid_restore ? "true" : "false", stats.save_ms, stats.load_ms,
					 static_cast<long long>(stats.snapshot_bytes));
		std::fprintf(f, "  \"memory\": {\"peak_rss_mb\": %.2f},\n", peak_rss_mb());
		std::fprintf(f, "  \"notices\": {");
		bool first = true;
		const char *names[14] = {"none",		   "layer_changed",			"ship_undocked",
								 "ship_docked",	   "jump_started",			"jump_arrived",
								 "jump_suspended", "order_completed",		"order_cancelled",
								 "order_blocked",  "person_activity_ended", "stale_event_ignored",
								 "cache_released", "ship_destroyed"};
		for (int k = 1; k <= 13; ++k) {
			if (notices[k] > 0) {
				if (!first) {
					std::fprintf(f, ", ");
				}
				first = false;
				std::fprintf(f, "\"%s\": %lld", names[k], static_cast<long long>(notices[k]));
			}
		}
		std::fprintf(f, "}\n}\n");
		if (!cfg.out.empty()) {
			std::fclose(f);
		}
	}
	(void)sampled_predictions;
	(void)measured_ships;
	return 0;
}
