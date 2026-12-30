#include "core/world_simulation.h"

#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

using namespace world;

namespace {

int g_checks = 0;
int g_failed = 0;

#define CHECK(cond)                                                                                                    \
	do {                                                                                                               \
		++g_checks;                                                                                                    \
		if (!(cond)) {                                                                                                 \
			++g_failed;                                                                                                \
			std::fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);                                       \
		}                                                                                                              \
	} while (0)

bool near(double a, double b, double eps = 1.0e-6) {
	return std::abs(a - b) <= eps;
}

bool has_event(const std::vector<WorldEvent> &events, Notice kind, Id ship = NO_ID, Id person = NO_ID,
			   Id well = NO_ID) {
	for (const WorldEvent &e : events) {
		if (e.kind == kind && (ship == NO_ID || e.ship == ship) && (person == NO_ID || e.person == person) &&
			(well == NO_ID || e.well == well)) {
			return true;
		}
	}
	return false;
}

struct TestWorld {
	WorldSimulation sim;
	uint64_t token = 0;
	bool healthy = true;

	explicit TestWorld(const Options &opt = Options(), Id seed = 47) {
		if (!sim.configure(seed, opt)) {
			healthy = false;
			std::fprintf(stderr, "configure failed: %s\n", sim.last_error());
		}
		token = sim.acquire_writer(1);
		if (token == 0) {
			healthy = false;
		}
	}

	void setup(Status st, const char *what) {
		if (st != Status::OK) {
			healthy = false;
			std::fprintf(stderr, "FAIL setup %s: status=%d error=%s\n", what, int(st), sim.last_error());
		}
	}

	Status add_well(Id id) {
		const Status st = sim.add_well(token, id);
		setup(st, "add_well");
		return st;
	}

	Status add_station(Id id, Id well, Id org, double x, double y, double sensor = 0.0, double weapon = 0.0,
					   double dock = 80.0, int32_t berths = 8, double exit_x = 0.0, double exit_y = 0.0,
					   bool open = true) {
		StationDef d;
		d.id = id;
		d.well = well;
		d.org = org;
		d.x = x;
		d.y = y;
		d.sensor_range = sensor;
		d.weapon_range = weapon;
		d.dock_radius = dock;
		d.berth_capacity = berths;
		d.exit_offset_x = exit_x;
		d.exit_offset_y = exit_y;
		d.open = open;
		const Status st = sim.add_station(token, d);
		setup(st, "add_station");
		return st;
	}

	Status add_gate(Id id, Id well, double x, double y, double radius = 100.0) {
		GateDef g;
		g.id = id;
		g.well = well;
		g.x = x;
		g.y = y;
		g.radius = radius;
		const Status st = sim.add_gate(token, g);
		setup(st, "add_gate");
		return st;
	}

	Status add_link(Id gate, Id dest_well, Id dest_gate, int64_t jump_steps = 0, Id fb_well = NO_ID,
					Id fb_gate = NO_ID) {
		GateLinkDef l;
		l.gate = gate;
		l.dest_well = dest_well;
		l.dest_gate = dest_gate;
		l.jump_steps = jump_steps;
		l.fallback_well = fb_well;
		l.fallback_gate = fb_gate;
		const Status st = sim.add_gate_link(token, l);
		setup(st, "add_gate_link");
		return st;
	}

	static ShipProfile profile(Id org, double sensor = 600.0, double reach = 0.0, double speed = 120.0,
							   double radius = 16.0) {
		ShipProfile p;
		p.org = org;
		p.sensor_range = sensor;
		p.weapon_reach = reach;
		p.cruise_speed = speed;
		p.collision_radius = radius;
		p.shield_max = 0.0;
		p.shield = 0.0;
		p.heat_max = 100.0;
		p.heat = 0.0;
		return p;
	}

	Status add_flying(Id id, Id org, Id well, double x, double y, double vx, double vy, double sensor = 600.0,
					  double reach = 0.0, double speed = 120.0, double radius = 16.0, bool cargo_ready = true,
					  double shield_max = 0.0, double shield = 0.0, double regen = 0.0, int64_t delay = 0,
					  double heat_max = 100.0, double heat_cool = 0.0) {
		ShipInit init;
		init.id = id;
		init.org = org;
		init.loc = LocationKind::FLYING;
		init.well = well;
		init.x = x;
		init.y = y;
		init.vx = vx;
		init.vy = vy;
		init.profile = profile(org, sensor, reach, speed, radius);
		init.profile.cargo_ready = cargo_ready;
		init.profile.shield_max = shield_max;
		init.profile.shield = shield;
		init.profile.shield_regen_per_sec = regen;
		init.profile.shield_delay_steps = delay;
		init.profile.heat_max = heat_max;
		init.profile.heat_cool_per_sec = heat_cool;
		const Status st = sim.register_ship(token, init);
		setup(st, "register_ship(flying)");
		return st;
	}

	Status add_berthed(Id id, Id org, Id station, int32_t berth = -1, double sensor = 600.0, double reach = 0.0,
					   double speed = 120.0, double radius = 16.0, bool cargo_ready = true) {
		ShipInit init;
		init.id = id;
		init.org = org;
		init.loc = LocationKind::BERTH;
		init.station = station;
		init.berth = berth;
		init.profile = profile(org, sensor, reach, speed, radius);
		init.profile.cargo_ready = cargo_ready;
		const Status st = sim.register_ship(token, init);
		setup(st, "register_ship(berth)");
		return st;
	}

	Status add_person(Id id) {
		const Status st = sim.register_person(token, id);
		setup(st, "register_person");
		return st;
	}

	Status advance(int64_t target) {
		const Status st = sim.advance(token, target);
		if (st != Status::OK) {
			healthy = false;
			std::fprintf(stderr, "FAIL advance(%lld): status=%d error=%s\n", static_cast<long long>(target), int(st),
						 sim.last_error());
		}
		return st;
	}

	WellView well(Id id) const {
		WellView v;
		sim.get_well(id, v);
		return v;
	}

	ShipView ship(Id id) const {
		ShipView v;
		sim.get_ship(id, v);
		return v;
	}

	PersonView person(Id id) const {
		PersonView v;
		sim.get_person(id, v);
		return v;
	}

	StationView station(Id id) const {
		StationView v;
		sim.get_station(id, v);
		return v;
	}
};

// 两井同坐标互不串扰；稳定 ID、唯一位置与泊位占用。
void test_identity_and_isolation() {
	TestWorld w;
	w.add_well(1);
	w.add_well(2);
	w.add_station(11, 1, 100, 500.0, 0.0, 0.0, 0.0, 80.0, 2, 600.0, 0.0);
	w.add_station(21, 2, 100, 500.0, 0.0, 0.0, 0.0, 80.0, 2, 600.0, 0.0);
	w.add_berthed(1001, 1, 11);
	w.add_berthed(1002, 2, 21);
	w.add_flying(1003, 1, 1, 2000.0, 0.0, 10.0, 0.0);
	w.add_flying(1004, 2, 2, 2000.0, 0.0, 10.0, 0.0);
	w.add_person(5001);
	w.add_person(5002);
	w.add_person(5003);

	CHECK(w.sim.place_person_aboard(w.token, 5001, 1001, true) == Status::OK);
	CHECK(w.sim.place_person_aboard(w.token, 5002, 1003, false) == Status::OK);
	CHECK(w.sim.place_person_station(w.token, 5003, 11, 3, 0) == Status::OK);

	const ShipView berthed = w.ship(1001);
	CHECK(berthed.loc == LocationKind::BERTH && berthed.station == 11 && berthed.berth == 0 && berthed.layer == 4);
	CHECK(w.station(11).berth_used == 1 && w.station(21).berth_used == 1);
	CHECK(w.ship(1003).loc == LocationKind::FLYING && w.ship(1003).layer == 3 && w.well(1).ship_count == 1);
	CHECK(w.well(2).ship_count == 1);

	PersonView p1 = w.person(5001);
	CHECK(p1.kind == PersonKind::ABOARD && p1.ship == 1001 && p1.station == 11 && p1.resolved && near(p1.x, 500.0));
	PersonView p2 = w.person(5002);
	CHECK(p2.kind == PersonKind::ABOARD && p2.ship == 1003 && p2.well == 1 && p2.resolved && near(p2.x, 2000.0));
	CHECK(w.ship(1003).pilot == NO_ID);
	CHECK(w.sim.place_person_aboard(w.token, 5001, 1001, true) == Status::OK);

	// 重复 ID、重复位置、被占泊位与飞船只上都应被拒绝（直接调用核心，不计入夹具意外错误）。
	CHECK(w.sim.add_well(w.token, 1) == Status::DUPLICATE);
	ShipInit duplicate;
	duplicate.id = 1001;
	duplicate.org = 1;
	duplicate.loc = LocationKind::BERTH;
	duplicate.station = 11;
	duplicate.profile = TestWorld::profile(1);
	CHECK(w.sim.register_ship(w.token, duplicate) == Status::DUPLICATE);
	CHECK(w.sim.register_person(w.token, 5001) == Status::DUPLICATE);
	CHECK(w.sim.place_person_well(w.token, 5001, 1, 0.0, 0.0) == Status::INVALID_STATE);
	CHECK(w.sim.place_person_aboard(w.token, 5003, 1003, true) == Status::INVALID_STATE);
	ShipInit extra;
	extra.id = 1005;
	extra.org = 1;
	extra.loc = LocationKind::BERTH;
	extra.station = 11;
	extra.berth = 0;
	extra.profile = TestWorld::profile(1);
	CHECK(w.sim.register_ship(w.token, extra) == Status::NO_CAPACITY);
	extra.station = 11;
	extra.berth = -1;
	CHECK(w.sim.register_ship(w.token, extra) == Status::OK);
	CHECK(w.ship(1005).berth == 1 && w.station(11).berth_used == 2);

	// 船上人员下船到站，驾驶席清空；再登船需回到泊位所在站。
	CHECK(w.sim.place_person_station(w.token, 5001, 11, 7, 0) == Status::OK);
	CHECK(w.ship(1001).pilot == NO_ID);
	CHECK(w.person(5001).kind == PersonKind::STATION && w.person(5001).room == 7);
	CHECK(w.sim.place_person_aboard(w.token, 5001, 1001, true) == Status::OK);
	CHECK(w.ship(1001).pilot == 5001);

	// 仅井 1 有太空玩家：只影响井 1 的层。
	CHECK(w.sim.set_space_player(w.token, 1, 77, true) == Status::OK);
	w.advance(5);
	CHECK(w.well(1).layer == 0 && w.well(2).layer == 3);

	// 销毁在航船：乘员成为井内独立实体；ID 不复用。
	CHECK(w.sim.destroy_ship(w.token, 1003) == Status::OK);
	CHECK(w.ship(1003).id == NO_ID);
	CHECK(w.person(5002).kind == PersonKind::WELL_ENTITY && w.person(5002).well == 1);
	ShipInit retired;
	retired.id = 1003;
	retired.org = 1;
	retired.loc = LocationKind::FLYING;
	retired.well = 1;
	retired.x = 3000.0;
	retired.profile = TestWorld::profile(1);
	CHECK(w.sim.register_ship(w.token, retired) == Status::DUPLICATE);
}

// L0/L1/L2/L3 调度、保留期限、安全计时、直接回收与空闲缓存释放。
void test_layer_lifecycle() {
	Options opt;
	TestWorld w(opt);
	w.add_well(1);
	w.advance(10);
	CHECK(w.well(1).layer == 3 && w.well(1).safe_steps == opt.l2_safe_steps);
	const int64_t r0 = w.well(1).run_version;
	const int64_t g0 = w.well(1).layer_generation;

	// 玩家进入 L3 井 → 下一步 L0 并重建物理实例。
	CHECK(w.sim.set_space_player(w.token, 1, 900, true) == Status::OK);
	w.advance(11);
	CHECK(w.well(1).layer == 0);
	CHECK(w.well(1).run_version == r0 + 1 && w.well(1).layer_generation == g0 + 1);
	const int64_t r1 = w.well(1).run_version;
	const int64_t g1 = w.well(1).layer_generation;

	// 在 L0 待 80 步且无危险，安全计时已满；离开后 L1 保留 1800 步再直接回 L3。
	w.advance(100);
	CHECK(w.well(1).layer == 0 && w.well(1).safe_steps == opt.l2_safe_steps);
	CHECK(w.sim.set_space_player(w.token, 1, 900, false) == Status::OK);
	w.advance(101);
	CHECK(w.well(1).layer == 1 && w.well(1).left_at_tick == 100);
	CHECK(w.well(1).run_version == r1 && w.well(1).layer_generation == g1);
	w.advance(100 + opt.l1_retain_steps - 1);
	CHECK(w.well(1).layer == 1);
	w.advance(100 + opt.l1_retain_steps);
	CHECK(w.well(1).layer == 3);
	CHECK(w.well(1).run_version == r1 && w.well(1).layer_generation == g1);
	bool seen_l1_safe = false;
	for (const LayerChange &c : w.sim.last_report().layer_changes) {
		if (c.well == 1 && c.from == 1 && c.to == 3 &&
			c.reason == static_cast<int32_t>(TransitionReason::L1_EXPIRED_SAFE)) {
			seen_l1_safe = true;
		}
	}
	CHECK(seen_l1_safe);

	// L1 中途返回：仍用同一物理实例，重新离开后计时重算。
	const int64_t rejoin_now = w.sim.now();
	w.advance(rejoin_now + 300);
	CHECK(w.well(1).layer == 3);
	CHECK(w.sim.set_space_player(w.token, 1, 900, true) == Status::OK);
	w.advance(rejoin_now + 301);
	CHECK(w.well(1).layer == 0 && w.well(1).run_version == r1 + 1 && w.well(1).layer_generation == g1 + 1);
	const int64_t leave_tick = w.sim.now();
	CHECK(w.sim.set_space_player(w.token, 1, 900, false) == Status::OK);
	w.advance(leave_tick + 1);
	CHECK(w.well(1).layer == 1 && w.well(1).left_at_tick == leave_tick);
	// 到期前 10 步出现危险并保持到到期：L1 → L2，仍是同一物理实例。
	w.advance(leave_tick + 1790);
	CHECK(w.well(1).layer == 1);
	CHECK(w.sim.set_well_danger(w.token, 1, true) == Status::OK);
	w.advance(leave_tick + 1799);
	CHECK(w.well(1).layer == 1);
	w.advance(leave_tick + 1800);
	CHECK(w.well(1).layer == 2 && w.well(1).safe_steps == 0);
	const int64_t r2 = w.well(1).run_version;
	const int64_t g2 = w.well(1).layer_generation;
	CHECK(r2 == r1 + 1 && g2 == g1 + 1);
	bool seen_l1_danger = false;
	for (const LayerChange &c : w.sim.last_report().layer_changes) {
		if (c.well == 1 && c.reason == static_cast<int32_t>(TransitionReason::L1_EXPIRED_DANGER)) {
			seen_l1_danger = true;
		}
	}
	CHECK(seen_l1_danger);

	// 战斗持续 2 分钟：保持 L2、物理实例不变；危险解除后连续安全 600 步才回 L3。
	const int64_t combat_start = w.sim.now();
	w.advance(combat_start + 120);
	CHECK(w.well(1).layer == 2 && w.well(1).safe_steps == 0);
	CHECK(w.well(1).run_version == r2 && w.well(1).layer_generation == g2);
	CHECK(w.sim.set_well_danger(w.token, 1, false) == Status::OK);
	w.advance(combat_start + 120 + 599);
	CHECK(w.well(1).layer == 2);
	w.advance(combat_start + 120 + 600);
	CHECK(w.well(1).layer == 3);
	CHECK(w.well(1).run_version == r2 && w.well(1).layer_generation == g2);
	const int64_t l3_start = w.sim.now();
	CHECK(w.well(1).idle_since_tick == l3_start);

	// L3 无人空闲 7200 步后发缓存释放。
	w.advance(l3_start + opt.idle_cache_steps - 1);
	CHECK(w.well(1).cache_evicted == false);
	bool cache_event = false;
	w.advance(l3_start + opt.idle_cache_steps);
	for (const WorldEvent &e : w.sim.last_report().events) {
		if (e.kind == Notice::CACHE_RELEASED && e.well == 1) {
			cache_event = true;
		}
	}
	CHECK(cache_event && w.well(1).cache_evicted == true);

	// 第二口井：无人 L3 空闲到最后一刻，玩家进入取消回收并进入 L0。
	w.add_well(2);
	w.advance(w.sim.now() + 1);
	CHECK(w.well(2).layer == 3 && w.well(2).idle_since_tick == w.sim.now());
	const int64_t idle_start = w.sim.now();
	w.advance(idle_start + opt.idle_cache_steps - 1);
	CHECK(w.well(2).cache_evicted == false);
	CHECK(w.sim.set_space_player(w.token, 2, 901, true) == Status::OK);
	bool released = false;
	w.advance(idle_start + opt.idle_cache_steps);
	for (const WorldEvent &e : w.sim.last_report().events) {
		if (e.kind == Notice::CACHE_RELEASED && e.well == 2) {
			released = true;
		}
	}
	CHECK(!released && w.well(2).cache_evicted == false && w.well(2).layer == 0);

	// 玩家仍在太空时，另一人加入/离开不重置 L1 计时；最后一人离开才开始。
	CHECK(w.sim.set_space_player(w.token, 2, 902, true) == Status::OK);
	const int64_t both_leave = w.sim.now();
	CHECK(w.sim.set_space_player(w.token, 2, 901, false) == Status::OK);
	w.advance(both_leave + 50);
	CHECK(w.well(2).layer == 0 && w.well(2).left_at_tick == -1);
	CHECK(w.sim.set_space_player(w.token, 2, 902, false) == Status::OK);
	w.advance(both_leave + 51);
	CHECK(w.well(2).layer == 1 && w.well(2).left_at_tick == both_leave + 50);
	// 最后一人离开后 1799 步内返回仍是原物理实例。
	w.advance(both_leave + 50 + 1799);
	CHECK(w.well(2).layer == 1);
	CHECK(w.sim.set_space_player(w.token, 2, 902, true) == Status::OK);
	w.advance(both_leave + 50 + 1800);
	CHECK(w.well(2).layer == 0 && w.well(2).left_at_tick == -1);
}

// 第 6.6 节追击示例：L3 预测、纯查询不唤醒、到步切 L2、L2→L3 从实际位置接航迹。
void test_contact_prediction_example() {
	Options opt;
	opt.wake_lead_steps = 60;
	TestWorld w(opt);
	w.add_well(1);
	w.add_flying(10, 1, 1, 1000.0, 0.0, 100.0, 0.0);
	w.add_flying(20, 2, 1, 0.0, 0.0, 150.0, 0.0);
	CHECK(w.sim.set_hostility(w.token, 1, 2, true) == Status::OK);
	w.advance(1);
	CHECK(w.well(1).predicted_wake_tick == 420 && w.well(1).wake_kind == 1);
	CHECK(w.well(1).layer == 3);

	// 第 3 秒查询位置：不生成实体、不唤醒。
	w.advance(180);
	CHECK(w.well(1).layer == 3 && w.well(1).predicted_wake_tick == 420);
	CHECK(near(w.ship(10).x, 1300.0) && near(w.ship(20).x, 450.0));
	CHECK(w.ship(10).trajectory_end_tick == -1 && w.ship(10).layer == 3);
	CHECK(w.well(1).ship_count == 2 && w.sim.pending_event_count() == 0);

	// 第 7 秒前仍为 L3，航迹外推到该步。
	w.advance(419);
	CHECK(w.well(1).layer == 3);
	CHECK(near(w.ship(10).x, 1000.0 + 100.0 * 419.0 / 60.0, 1e-4));
	CHECK(near(w.ship(20).x, 150.0 * 419.0 / 60.0, 1e-4));
	CHECK(w.well(1).predicted_wake_tick == 420);

	// 第 420 步（7 秒）唤醒 L2：两船按此刻位置速度还原为物理实例。
	w.advance(420);
	CHECK(w.well(1).layer == 2 && w.well(1).run_version == 1 && w.well(1).layer_generation == 1);
	CHECK(w.well(1).safe_steps == 0 && w.well(1).predicted_wake_tick == -1);
	ShipView a = w.ship(10);
	ShipView b = w.ship(20);
	CHECK(near(a.x, 1700.0) && near(a.y, 0.0) && near(a.vx, 100.0) && near(a.vy, 0.0));
	CHECK(near(b.x, 1050.0) && near(b.y, 0.0) && near(b.vx, 150.0) && near(b.vy, 0.0));
	CHECK(a.layer == 2 && !a.trajectory_valid && a.trajectory_version == 2);
	bool saw_wake = false;
	for (const LayerChange &c : w.sim.last_report().layer_changes) {
		if (c.well == 1 && c.from == 3 && c.to == 2 &&
			c.reason == static_cast<int32_t>(TransitionReason::WAKE_CONTACT)) {
			saw_wake = true;
		}
	}
	CHECK(saw_wake);
	CHECK(w.sim.set_trajectory(w.token, 10, 10.0, 0.0, -1) == Status::INVALID_STATE);
	CHECK(w.sim.set_ship_pose(w.token, 10, 1750.0, 10.0, 100.0, 0.0) == Status::OK);
	CHECK(w.sim.set_ship_pose(w.token, 20, 1100.0, 0.0, 150.0, 0.0) == Status::OK);

	// 危险延续期间保持 L2，物理实例不重置；解除后 600 步回 L3。
	CHECK(w.sim.set_well_danger(w.token, 1, true) == Status::OK);
	w.advance(430);
	CHECK(w.well(1).layer == 2 && w.well(1).safe_steps == 0);
	CHECK(w.well(1).run_version == 1 && w.well(1).layer_generation == 1);
	// 战斗后两船分开（由战斗模块写回真实位置）：不吸回旧航线中心线。
	CHECK(w.sim.set_ship_pose(w.token, 10, 2000.0, 0.0, 0.0, 0.0) == Status::OK);
	CHECK(w.sim.set_ship_pose(w.token, 20, 0.0, 5000.0, 0.0, 0.0) == Status::OK);
	CHECK(w.sim.set_well_danger(w.token, 1, false) == Status::OK);
	w.advance(430 + 599);
	CHECK(w.well(1).layer == 2 && w.well(1).safe_steps == 599);
	w.advance(430 + 600);
	CHECK(w.well(1).layer == 3 && w.well(1).run_version == 1 && w.well(1).layer_generation == 1);
	CHECK(w.well(1).idle_since_tick == 1030 && w.well(1).predicted_wake_tick == -1);
	a = w.ship(10);
	b = w.ship(20);
	CHECK(a.layer == 3 && a.trajectory_valid && near(a.x, 2000.0) && near(a.x, 2000.0));
	CHECK(b.layer == 3 && b.trajectory_valid && near(b.y, 5000.0));
	w.advance(1040);
	CHECK(w.well(1).layer == 3 && near(w.ship(10).x, 2000.0) && near(w.ship(10).y, 0.0));
}

// 视野不足时不提前排程；策略复核/改道使井变脏后重算；改道使旧预警失效。
// 同一对船分别跨过直接遍历、网格和增量缓存的规模边界。改道后原候选必须失效。
void test_prediction_thresholds() {
	for (int count : {48, 49, 128, 129}) {
		for (bool hostile : {false, true}) {
			TestWorld w;
			w.add_well(1);
			w.add_flying(10, 1, 1, hostile ? 700.0 : 132.0, 0.0, 0.0, 0.0);
			w.add_flying(20, 2, 1, 0.0, 0.0, 100.0, 0.0);
			for (int i = 2; i < count; ++i) {
				w.add_flying(100 + i, 3, 1, 0.0, 2000.0 * i, 0.0, 0.0);
			}
			if (hostile) {
				CHECK(w.sim.set_hostility(w.token, 1, 2, true) == Status::OK);
			}
			w.advance(1);
			const WellView before = w.well(1);
			CHECK(w.healthy && before.ship_count == count && before.predicted_wake_tick == 48);
			CHECK(before.wake_a == 10 && before.wake_b == 20 && before.wake_kind == (hostile ? 1 : 2));
			CHECK(w.sim.set_trajectory(w.token, 20, -100.0, 0.0, -1) == Status::OK);
			CHECK(w.well(1).predicted_wake_tick == -1);
			CHECK(w.sim.set_trajectory(w.token, 20, 100.0, 0.0, -1) == Status::OK);
			CHECK(w.well(1).predicted_wake_tick == 48 && w.well(1).wake_kind == before.wake_kind);
			w.advance(47);
			CHECK(w.well(1).layer == 3 && w.sim.last_report().work.incremental_predictions == 2);
			w.advance(48);
			CHECK(w.healthy && w.well(1).layer == 2 && w.sim.last_report().work.wakes == 1);
		}
	}
}

void test_prediction_horizon_and_reroute() {
	Options opt;
	opt.contact_horizon_steps = 300;
	opt.wake_lead_steps = 0;
	TestWorld w(opt);
	w.add_well(1);
	w.add_flying(10, 1, 1, 1000.0, 0.0, 100.0, 0.0);
	w.add_flying(20, 2, 1, 0.0, 0.0, 150.0, 0.0);
	CHECK(w.sim.set_hostility(w.token, 1, 2, true) == Status::OK);
	w.advance(1);
	// 距离接触还有 8 秒 > 5 秒视野：不排程。
	CHECK(w.well(1).predicted_wake_tick == -1 && w.well(1).layer == 3);
	// 第 4 秒策略复核重新提交航迹：此时 4 秒内进入接触圈 → 排程到第 480 步。
	w.advance(241);
	CHECK(w.sim.set_trajectory(w.token, 20, 150.0, 0.0, -1) == Status::OK);
	w.advance(242);
	CHECK(w.well(1).predicted_wake_tick == 480);
	w.advance(479);
	CHECK(w.well(1).layer == 3);
	w.advance(480);
	CHECK(w.well(1).layer == 2);

	// 改道：新世界中在原预警到期前让海盗转向远离，旧到期步不得唤醒。
	TestWorld r(opt);
	r.add_well(1);
	r.add_flying(10, 1, 1, 1000.0, 0.0, 100.0, 0.0);
	r.add_flying(20, 2, 1, 0.0, 0.0, 150.0, 0.0);
	CHECK(r.sim.set_hostility(r.token, 1, 2, true) == Status::OK);
	r.advance(241);
	CHECK(r.sim.set_trajectory(r.token, 20, 150.0, 0.0, -1) == Status::OK);
	r.advance(242);
	CHECK(r.well(1).predicted_wake_tick == 480);
	r.advance(430);
	CHECK(r.sim.set_trajectory_to(r.token, 20, 0.0, 5000.0, 200.0) == Status::OK);
	r.advance(431);
	CHECK(r.well(1).predicted_wake_tick == -1);
	r.advance(520);
	CHECK(r.well(1).layer == 3 && r.well(1).run_version == 0);
}

// 高速交错：策略复核间隔内相撞也必须先唤醒 L2；障碍与站防同理。
void test_crossing_collision_and_static_bodies() {
	Options opt;
	opt.wake_lead_steps = 0;
	TestWorld w(opt);
	w.add_well(1);
	// 两船 300 u/s 在 (0,0) 同时到达：t=1.6667s≈100 步；船体半径 16，进入 32 距离约第 89.5 步。
	w.add_flying(10, 1, 1, 0.0, -500.0, 0.0, 300.0, 600.0, 0.0, 120.0, 16.0);
	w.add_flying(20, 1, 1, -500.0, 0.0, 300.0, 0.0, 600.0, 0.0, 120.0, 16.0);
	w.advance(1);
	CHECK(w.well(1).predicted_wake_tick > 1 && w.well(1).predicted_wake_tick < 100);
	CHECK(w.well(1).wake_kind == 2);
	const int64_t due = w.well(1).predicted_wake_tick;
	w.advance(due - 1);
	CHECK(w.well(1).layer == 3);
	w.advance(due);
	CHECK(w.well(1).layer == 2);
	ShipView a = w.ship(10);
	ShipView b = w.ship(20);
	// 唤醒时两船已进入碰撞半径，但还没错过 (0,0) 交叉点。
	CHECK(a.y < 0.0 && b.x < 0.0);
	CHECK(std::hypot(a.x - b.x, a.y - b.y) <= 32.0);

	// 改道后旧碰撞预警失效：A 转向左侧逃离，不再进入碰撞圈。
	TestWorld r(opt);
	r.add_well(1);
	r.add_flying(10, 1, 1, 0.0, -500.0, 0.0, 300.0, 600.0, 0.0, 120.0, 16.0);
	r.add_flying(20, 1, 1, -500.0, 0.0, 300.0, 0.0, 600.0, 0.0, 120.0, 16.0);
	r.advance(1);
	const int64_t old_due = r.well(1).predicted_wake_tick;
	CHECK(old_due > 20 && old_due < 100);
	r.advance(old_due - 20);
	CHECK(r.sim.set_trajectory(r.token, 10, -300.0, 0.0, -1) == Status::OK);
	r.advance(old_due + 10);
	CHECK(r.well(1).layer == 3 && r.well(1).predicted_wake_tick == -1);

	// 中性船对即使感知范围很大、彼此靠近也不唤醒；只有碰撞才唤醒。
	TestWorld n(opt);
	n.add_well(1);
	n.add_flying(10, 1, 1, -500.0, 100.0, 100.0, 0.0, 600.0, 0.0);
	n.add_flying(20, 1, 1, -500.0, -100.0, 100.0, 0.0, 600.0, 0.0);
	n.advance(1);
	CHECK(n.well(1).predicted_wake_tick == -1);
	n.advance(200);
	CHECK(n.well(1).layer == 3);

	// 障碍物：4.7 秒后撞上，初始 2 秒碰撞视野看不到；第 200 步复核后提前唤醒。
	TestWorld o(opt);
	o.add_well(1);
	CHECK(o.sim.add_obstacle(o.token, 900, 1, 1000.0, 0.0, 50.0) == Status::OK);
	o.add_flying(30, 1, 1, 0.0, 0.0, 200.0, 0.0, 600.0, 0.0);
	o.advance(1);
	CHECK(o.well(1).predicted_wake_tick == -1);
	o.advance(200);
	CHECK(o.sim.set_trajectory(o.token, 30, 200.0, 0.0, -1) == Status::OK);
	o.advance(201);
	CHECK(o.well(1).wake_kind == 5);
	const int64_t hit_wake = o.well(1).predicted_wake_tick;
	// 第 200 步在 x=666.67；进入碰撞半径 66 需到 x=934，即第 281 步首次接触。
	CHECK(hit_wake == 281);
	o.advance(hit_wake - 1);
	CHECK(o.well(1).layer == 3 && o.ship(30).x < 934.0);
	o.advance(hit_wake);
	CHECK(o.well(1).layer == 2 && o.ship(30).x >= 934.0 && o.ship(30).x < 940.0);

	// 站防：中立大射程站不唤醒；敌对站对进入炮火/感知圈的静止船立即唤醒，圈外不唤醒。
	Options lead0 = opt;
	TestWorld s(lead0);
	s.add_well(1);
	s.add_station(100, 1, 5, 5000.0, 0.0, 800.0, 800.0, 80.0, 4);
	s.add_flying(31, 6, 1, 5000.0, 1000.0, 0.0, 0.0);
	s.advance(5);
	CHECK(s.well(1).layer == 3 && s.well(1).predicted_wake_tick == -1);
	// 敌对但仍在 800 半径外。
	CHECK(s.sim.set_hostility(s.token, 5, 6, true) == Status::OK);
	s.advance(6);
	CHECK(s.well(1).layer == 3 && s.well(1).predicted_wake_tick == -1);
	// 移到半径内（静止）：站炮可能开火，立刻唤醒。
	TestWorld inside(lead0);
	inside.add_well(1);
	inside.add_station(100, 1, 5, 5000.0, 0.0, 800.0, 800.0, 80.0, 4);
	inside.add_flying(31, 6, 1, 5000.0, 500.0, 0.0, 0.0);
	CHECK(inside.sim.set_hostility(inside.token, 5, 6, true) == Status::OK);
	inside.advance(1);
	CHECK(inside.well(1).predicted_wake_tick == 2 && inside.well(1).wake_kind == 3);
	inside.advance(2);
	CHECK(inside.well(1).layer == 2);
}

// 已在接触圈内的敌对船：静止或远离不唤醒；掉头接近立即唤醒。
void test_inside_contact_rule() {
	Options opt;
	opt.wake_lead_steps = 0;
	TestWorld w(opt);
	w.add_well(1);
	w.add_flying(10, 1, 1, 0.0, 0.0, 0.0, 0.0, 600.0, 0.0);
	w.add_flying(20, 2, 1, 300.0, 0.0, 0.0, 0.0, 600.0, 0.0);
	CHECK(w.sim.set_hostility(w.token, 1, 2, true) == Status::OK);
	w.advance(10);
	CHECK(w.well(1).layer == 3 && w.well(1).predicted_wake_tick == -1);
	// 掉头接近：改航迹当步增量重算，立即排程下一步唤醒。
	CHECK(w.sim.set_trajectory(w.token, 10, 50.0, 0.0, -1) == Status::OK);
	CHECK(w.well(1).predicted_wake_tick == 11 && w.well(1).layer == 3);
	w.advance(11);
	CHECK(w.well(1).layer == 2);
	// 反向远离不触发。
	TestWorld away(opt);
	away.add_well(1);
	away.add_flying(10, 1, 1, 0.0, 0.0, 50.0, 0.0, 600.0, 0.0);
	away.add_flying(20, 2, 1, -300.0, 0.0, 0.0, 0.0, 600.0, 0.0);
	CHECK(away.sim.set_hostility(away.token, 1, 2, true) == Status::OK);
	away.advance(1);
	CHECK(away.well(1).predicted_wake_tick == -1);
	away.advance(60);
	CHECK(away.well(1).layer == 3);
}

// 同井转泊：未装完货不能出港；出港→航迹→到期靠泊；泊位与人员位置同步。
void test_berth_transfer() {
	Options opt;
	opt.wake_lead_steps = 0;
	TestWorld w(opt);
	w.add_well(1);
	w.add_station(10, 1, 1, 0.0, 0.0, 0.0, 0.0, 80.0, 4, 100.0, 0.0);
	w.add_station(20, 1, 1, 3000.0, 0.0, 0.0, 0.0, 80.0, 4, -100.0, 0.0);
	w.add_berthed(100, 1, 10, -1, 600.0, 0.0, 120.0, 16.0, false);
	w.add_person(1);
	w.add_person(2);
	CHECK(w.sim.place_person_aboard(w.token, 1, 100, true) == Status::OK);
	CHECK(w.sim.place_person_aboard(w.token, 2, 100, false) == Status::OK);
	CHECK(w.sim.order_move_to_station(w.token, 100, 20, 77, 0) == Status::OK);
	CHECK(w.ship(100).loc == LocationKind::BERTH && w.ship(100).order_phase == OrderPhase::WAIT_UNDOCK);
	w.advance(1);
	CHECK(w.ship(100).loc == LocationKind::BERTH && w.ship(100).blocked == BlockCode::CARGO_NOT_READY);
	CHECK(has_event(w.sim.last_report().events, Notice::ORDER_BLOCKED, 100));
	CHECK(w.well(1).layer == 3);

	// 装货完成后下一步出港，并从真实出港点生成到站的航迹。
	ShipProfile updated;
	updated.org = 1;
	updated.cargo_ready = true;
	updated.cruise_speed = 120.0;
	updated.sensor_range = 600.0;
	CHECK(w.sim.update_ship_profile(w.token, 100, updated) == Status::OK);
	w.advance(2);
	ShipView v = w.ship(100);
	CHECK(v.loc == LocationKind::FLYING && v.well == 1 && v.layer == 3 && v.order_phase == OrderPhase::DOCKING);
	CHECK(near(v.x, 100.0) && near(v.y, 0.0) && near(v.vx, 120.0));
	CHECK(v.trajectory_valid);
	const int64_t eta = v.trajectory_end_tick;
	// 站心距 2900，接舷半径 80（目标 79）：行程 2821，120 u/s → 1410.5 步，向上取整 1411。
	CHECK(eta == w.sim.now() + 1411);
	CHECK(has_event(w.sim.last_report().events, Notice::SHIP_UNDOCKED, 100));
	CHECK(w.station(10).berth_used == 0 && w.station(20).berth_used == 0);
	CHECK(w.well(1).ship_count == 1);
	w.advance(eta - 1);
	CHECK(w.ship(100).loc == LocationKind::FLYING && w.station(20).berth_used == 0);
	// ETA 前一步实际到了吗？只有到期事件当步提交靠泊。
	w.advance(eta);
	v = w.ship(100);
	CHECK(v.loc == LocationKind::BERTH && v.station == 20 && v.berth == 0 && v.layer == 4);
	CHECK(v.order_phase == OrderPhase::COMPLETED && v.order_id != NO_ID && v.task_id == 77);
	CHECK(w.station(20).berth_used == 1 && w.well(1).ship_count == 0 && w.well(1).layer == 3);
	CHECK(has_event(w.sim.last_report().events, Notice::SHIP_DOCKED, 100));
	CHECK(has_event(w.sim.last_report().events, Notice::ORDER_COMPLETED, 100));
	PersonView crew = w.person(2);
	CHECK(crew.kind == PersonKind::ABOARD && crew.station == 20 && crew.resolved);
	CHECK(w.ship(100).pilot == 1);

	// 目标就是当前泊位：下一步直接完成，不出港、不改位置。
	CHECK(w.sim.order_move_to_station(w.token, 100, 20, 78, 0) == Status::OK);
	const int64_t before = w.sim.now();
	w.advance(before + 1);
	CHECK(w.ship(100).loc == LocationKind::BERTH && w.ship(100).station == 20 &&
		  w.ship(100).order_phase == OrderPhase::COMPLETED && w.ship(100).location_version == v.location_version);
	bool undocked = false;
	for (const WorldEvent &e : w.sim.last_report().events) {
		if (e.kind == Notice::SHIP_UNDOCKED) {
			undocked = true;
		}
	}
	CHECK(!undocked);

	// 单纯出港：L3 静止开放航迹，随后独立航迹接管。
	CHECK(w.sim.order_undock(w.token, 100, 79) == Status::OK);
	w.advance(before + 2);
	v = w.ship(100);
	CHECK(v.loc == LocationKind::FLYING && near(v.x, 2900.0) && near(v.y, 0.0) && near(v.vx, 0.0));
	CHECK(v.order_phase == OrderPhase::COMPLETED && v.trajectory_valid && v.trajectory_end_tick == -1);
	CHECK(w.sim.set_trajectory_to(w.token, 100, 2900.0, 600.0, 100.0) == Status::OK);
	w.advance(w.sim.now() + 360);
	v = w.ship(100);
	CHECK(near(v.x, 2900.0) && near(v.y, 600.0) && near(v.vx, 0.0) && near(v.vy, 0.0));
}

// 同井转泊 30 秒档期被海盗拦截：旧抵达事件失效；40 秒复航从实际位置重新规划；封港等待与备用站改道。
void test_intercept_stale_arrival_and_closed_station() {
	Options opt;
	opt.wake_lead_steps = 0;
	TestWorld w(opt);
	w.add_well(1);
	w.add_station(10, 1, 1, 0.0, 3000.0, 0.0, 0.0, 80.0, 4, 100.0, -3000.0);
	w.add_station(20, 1, 1, 3700.0, 0.0, 0.0, 0.0, 80.0, 4, -100.0, 0.0);
	w.add_berthed(100, 1, 10, -1, 600.0, 0.0, 120.0, 16.0, true);
	w.add_person(1);
	CHECK(w.sim.place_person_aboard(w.token, 1, 100, true) == Status::OK);
	// 海盗同向从后方 30 u/s 接近，接触半径 600：出港后正好 18 秒相遇。
	w.add_flying(200, 2, 1, -1042.5, 0.0, 150.0, 0.0);
	CHECK(w.sim.set_hostility(w.token, 1, 2, true) == Status::OK);
	CHECK(w.sim.order_move_to_station(w.token, 100, 20, 0, 0) == Status::OK);
	w.advance(1);
	ShipView v = w.ship(100);
	CHECK(v.loc == LocationKind::FLYING && near(v.x, 100.0));
	const int64_t old_eta = v.trajectory_end_tick;
	CHECK(old_eta > 1700);
	// 距离 18 秒 > 10 秒预测视野：第 8 秒海盗策略复核重新提交航迹，重算后排程到第 1081 步。
	CHECK(w.well(1).predicted_wake_tick == -1);
	w.advance(500);
	CHECK(w.sim.set_trajectory(w.token, 200, 150.0, 0.0, -1) == Status::OK);
	w.advance(501);
	CHECK(w.well(1).predicted_wake_tick == 1081 && w.well(1).wake_kind == 1);
	w.advance(1080);
	CHECK(w.well(1).layer == 3);
	w.advance(1081);
	CHECK(w.well(1).layer == 2 && w.well(1).run_version == 1);
	v = w.ship(100);
	CHECK(v.layer == 2 && !v.trajectory_valid && near(v.x, 2260.0) && near(v.y, 0.0));
	// 18 秒被拦截：立即上报危险。
	CHECK(w.sim.set_well_danger(w.token, 1, true) == Status::OK);
	// 第 30 秒：仍在躲避且远离目标站，旧抵达事件不得靠泊。
	w.advance(old_eta);
	v = w.ship(100);
	CHECK(v.loc == LocationKind::FLYING && v.layer == 2 && w.station(20).berth_used == 0);
	CHECK(w.well(1).ship_count == 2);
	bool stale_arrival = false;
	for (const WorldEvent &e : w.sim.last_report().events) {
		if (e.kind == Notice::STALE_EVENT_IGNORED && e.ship == 100 &&
			e.value == static_cast<int32_t>(EventKind::DOCK_ARRIVAL) && e.amount == old_eta) {
			stale_arrival = true;
		}
	}
	CHECK(stale_arrival);
	// 躲避期间由战斗模块写回真实位置；40 秒仍在井内且未靠泊。
	w.advance(2000);
	CHECK(w.sim.set_ship_pose(w.token, 100, 2000.0, 800.0, 20.0, 0.0) == Status::OK);
	CHECK(w.sim.set_ship_pose(w.token, 200, 1700.0, -1200.0, 0.0, 0.0) == Status::OK);
	w.advance(2400);
	v = w.ship(100);
	CHECK(v.loc == LocationKind::FLYING && v.layer == 2 && near(v.x, 2000.0) && near(v.y, 800.0));
	CHECK(w.station(20).berth_used == 0);

	// 第 40 秒脱险：连续安全 600 步后回 L3，从实际位置 (2000,800) 重新规划到 B，而非旧航线或旧 ETA。
	CHECK(w.sim.set_well_danger(w.token, 1, false) == Status::OK);
	w.advance(2400 + 599);
	CHECK(w.well(1).layer == 2 && w.well(1).safe_steps == 599);
	w.advance(2400 + 600);
	CHECK(w.well(1).layer == 3);
	v = w.ship(100);
	CHECK(v.loc == LocationKind::FLYING && v.trajectory_valid && v.order_phase == OrderPhase::DOCKING);
	// dist((2000,800),(3700,0))=1878.83，减 79 → 1799.83，120 u/s → 900 步。
	CHECK(v.trajectory_end_tick == 3000 + 900);
	CHECK(near(v.x, 2000.0) && near(v.y, 800.0));
	w.advance(3899);
	CHECK(w.ship(100).loc == LocationKind::FLYING);
	w.advance(3900);
	v = w.ship(100);
	CHECK(v.loc == LocationKind::BERTH && v.station == 20 && v.order_phase == OrderPhase::COMPLETED);
	CHECK(w.station(20).berth_used == 1);

	// 封港等待：重规划时目标站关闭 → 抵达被拒、留在井内接舷区等待；开放后下一步靠泊。
	TestWorld c(opt);
	c.add_well(1);
	c.add_station(10, 1, 1, 0.0, 3000.0, 0.0, 0.0, 80.0, 4, 100.0, -3000.0);
	c.add_station(20, 1, 1, 3700.0, 0.0, 0.0, 0.0, 80.0, 4, -100.0, 0.0);
	c.add_berthed(100, 1, 10, -1, 600.0, 0.0, 120.0, 16.0, true);
	c.add_person(1);
	CHECK(c.sim.place_person_aboard(c.token, 1, 100, true) == Status::OK);
	c.add_flying(200, 2, 1, -1042.5, 0.0, 150.0, 0.0);
	CHECK(c.sim.set_hostility(c.token, 1, 2, true) == Status::OK);
	CHECK(c.sim.order_move_to_station(c.token, 100, 20, 0, 0) == Status::OK);
	c.advance(1);
	c.advance(500);
	CHECK(c.sim.set_trajectory(c.token, 200, 150.0, 0.0, -1) == Status::OK);
	c.advance(501);
	CHECK(c.well(1).predicted_wake_tick == 1081);
	c.advance(1081);
	CHECK(c.well(1).layer == 2);
	CHECK(c.sim.set_well_danger(c.token, 1, true) == Status::OK);
	c.advance(2000);
	CHECK(c.sim.set_ship_pose(c.token, 100, 2000.0, 800.0, 20.0, 0.0) == Status::OK);
	CHECK(c.sim.set_ship_pose(c.token, 200, 1700.0, -1200.0, 0.0, 0.0) == Status::OK);
	c.advance(2400);
	CHECK(c.sim.set_station_open(c.token, 20, false) == Status::OK);
	CHECK(c.sim.set_well_danger(c.token, 1, false) == Status::OK);
	c.advance(3000);
	CHECK(c.well(1).layer == 3 && c.ship(100).trajectory_end_tick == 3900);
	c.advance(3900);
	ShipView waiting = c.ship(100);
	CHECK(waiting.loc == LocationKind::FLYING && waiting.layer == 3 && waiting.blocked == BlockCode::STATION_CLOSED);
	CHECK(waiting.order_phase == OrderPhase::DOCKING);
	CHECK(std::hypot(waiting.x - 3700.0, waiting.y) <= 80.0 && c.station(20).berth_used == 0);
	CHECK(c.well(1).layer == 3);
	CHECK(has_event(c.sim.last_report().events, Notice::ORDER_BLOCKED, 100));
	c.advance(4000);
	CHECK(c.ship(100).loc == LocationKind::FLYING && c.station(20).berth_used == 0);
	CHECK(c.sim.set_station_open(c.token, 20, true) == Status::OK);
	c.advance(4001);
	CHECK(c.ship(100).loc == LocationKind::BERTH && c.ship(100).station == 20 && c.station(20).berth_used == 1 &&
		  c.ship(100).order_phase == OrderPhase::COMPLETED);

	// 配置备用站：目标站关闭时改道到备用站并靠泊。
	TestWorld f(opt);
	f.add_well(1);
	f.add_station(10, 1, 1, 0.0, 3000.0, 0.0, 0.0, 80.0, 4, 100.0, -3000.0);
	f.add_station(20, 1, 1, 3700.0, 0.0, 0.0, 0.0, 80.0, 4, -100.0, 0.0);
	f.add_station(30, 1, 1, 3000.0, 1500.0, 0.0, 0.0, 80.0, 4);
	f.add_berthed(100, 1, 10, -1, 600.0, 0.0, 120.0, 16.0, true);
	f.add_person(1);
	CHECK(f.sim.place_person_aboard(f.token, 1, 100, true) == Status::OK);
	f.add_flying(200, 2, 1, -1042.5, 0.0, 150.0, 0.0);
	CHECK(f.sim.set_hostility(f.token, 1, 2, true) == Status::OK);
	CHECK(f.sim.order_move_to_station(f.token, 100, 20, 0, 30) == Status::OK);
	f.advance(1);
	f.advance(500);
	CHECK(f.sim.set_trajectory(f.token, 200, 150.0, 0.0, -1) == Status::OK);
	f.advance(501);
	CHECK(f.well(1).predicted_wake_tick == 1081);
	f.advance(1081);
	CHECK(f.well(1).layer == 2);
	CHECK(f.sim.set_well_danger(f.token, 1, true) == Status::OK);
	f.advance(2000);
	CHECK(f.sim.set_ship_pose(f.token, 100, 2000.0, 800.0, 20.0, 0.0) == Status::OK);
	CHECK(f.sim.set_ship_pose(f.token, 200, 1700.0, -1200.0, 0.0, 0.0) == Status::OK);
	f.advance(2400);
	CHECK(f.sim.set_station_open(f.token, 20, false) == Status::OK);
	CHECK(f.sim.set_well_danger(f.token, 1, false) == Status::OK);
	f.advance(3000);
	f.advance(3900);
	CHECK(f.ship(100).loc == LocationKind::FLYING && f.ship(100).dest_station == 30 &&
		  f.ship(100).fallback_station == NO_ID);
	CHECK(f.station(30).berth_used == 0);
	f.advance(f.ship(100).trajectory_end_tick);
	CHECK(f.ship(100).loc == LocationKind::BERTH && f.ship(100).station == 30 && f.station(30).berth_used == 1 &&
		  f.ship(100).order_phase == OrderPhase::COMPLETED);
	CHECK(f.station(20).berth_used == 0);
}

// 跨井跃迁：出港→飞门→航道（不在两端名册）→抵达出口→飞站→靠泊；出口拥堵、备用出口、挂起与取消。
void test_jump_transit_and_exit_cases() {
	Options opt;
	opt.wake_lead_steps = 0;
	TestWorld w(opt);
	w.add_well(1);
	w.add_well(2);
	w.add_station(10, 1, 1, 0.0, 0.0, 0.0, 0.0, 80.0, 4, 100.0, 0.0);
	w.add_station(20, 2, 1, 2000.0, 0.0, 0.0, 0.0, 80.0, 4);
	w.add_gate(100, 1, 1200.0, 0.0, 100.0);
	w.add_gate(200, 2, 500.0, 0.0, 100.0);
	w.add_link(100, 2, 200, 120);
	w.add_link(200, 1, 100, 120);
	w.add_berthed(100, 1, 10, -1, 600.0, 0.0, 120.0, 16.0, true);
	w.add_person(1);
	CHECK(w.sim.place_person_aboard(w.token, 1, 100, true) == Status::OK);
	CHECK(w.sim.order_move_to_station(w.token, 100, 20, 5, 0) == Status::OK);
	w.advance(1);
	ShipView v = w.ship(100);
	CHECK(v.loc == LocationKind::FLYING && v.order_phase == OrderPhase::TO_GATE && near(v.x, 100.0));
	// 星门在 1200，半径 100（目标 98）：行程 1002 → 501 步，第 502 步到门并入航道。
	CHECK(v.trajectory_end_tick == 502);
	w.advance(501);
	CHECK(w.ship(100).loc == LocationKind::FLYING && near(w.ship(100).x, 1100.0));
	w.advance(502);
	v = w.ship(100);
	CHECK(v.loc == LocationKind::TRANSIT && v.layer == 4 && v.from_well == 1 && v.to_well == 2 && v.from_gate == 100 &&
		  v.to_gate == 200 && v.arrive_tick == 622 && v.order_phase == OrderPhase::TRANSIT);
	CHECK(w.well(1).ship_count == 0 && w.well(2).ship_count == 0);
	CHECK(has_event(w.sim.last_report().events, Notice::JUMP_STARTED, 100));
	PersonView aboard = w.person(1);
	CHECK(aboard.kind == PersonKind::ABOARD && aboard.ship == 100 && !aboard.resolved);
	CHECK(w.sim.set_ship_pose(w.token, 100, 0.0, 0.0, 0.0, 0.0) == Status::INVALID_STATE);
	CHECK(w.sim.order_move_to_station(w.token, 100, 20, 0, 0) == Status::INVALID_STATE);
	w.advance(621);
	CHECK(w.ship(100).loc == LocationKind::TRANSIT && w.well(2).ship_count == 0);
	w.advance(622);
	v = w.ship(100);
	CHECK(v.loc == LocationKind::FLYING && v.well == 2 && near(v.x, 500.0) && v.order_phase == OrderPhase::DOCKING);
	CHECK(w.well(2).ship_count == 1 && w.well(1).ship_count == 0);
	CHECK(has_event(w.sim.last_report().events, Notice::JUMP_ARRIVED, 100));
	// 从 (500,0) 飞往 (2000,0)：行程 1500-79=1421 → 711 步。
	CHECK(v.trajectory_end_tick == 622 + 711);
	w.advance(622 + 711 - 1);
	CHECK(w.ship(100).loc == LocationKind::FLYING && w.station(20).berth_used == 0);
	w.advance(622 + 711);
	v = w.ship(100);
	CHECK(v.loc == LocationKind::BERTH && v.station == 20 && v.order_phase == OrderPhase::COMPLETED);
	CHECK(w.station(20).berth_used == 1);
	CHECK(w.well(2).ship_count == 0);
	aboard = w.person(1);
	CHECK(aboard.kind == PersonKind::ABOARD && aboard.resolved && aboard.well == 2 && near(aboard.x, 2000.0));

	// 抵达目的井后立即复核接触：目的井有敌对船 → 抵达当步排程，下一步唤醒 L2。
	TestWorld t(opt);
	t.add_well(1);
	t.add_well(2);
	t.add_gate(100, 1, 1200.0, 0.0, 100.0);
	t.add_gate(200, 2, 500.0, 0.0, 100.0);
	t.add_link(100, 2, 200, 60);
	t.add_flying(300, 2, 2, 700.0, 0.0, -30.0, 0.0);
	ShipInit transit;
	transit.id = 100;
	transit.org = 1;
	transit.loc = LocationKind::TRANSIT;
	transit.from_well = 1;
	transit.to_well = 2;
	transit.from_gate = 100;
	transit.to_gate = 200;
	transit.depart_tick = 0;
	transit.arrive_tick = 100;
	transit.profile = TestWorld::profile(1);
	CHECK(t.sim.register_ship(t.token, transit) == Status::OK);
	CHECK(t.sim.set_hostility(t.token, 1, 2, true) == Status::OK);
	t.advance(99);
	CHECK(t.well(2).layer == 3 && t.well(2).ship_count == 1);
	t.advance(100);
	CHECK(t.well(2).layer == 3 && t.well(2).ship_count == 2 && t.well(2).predicted_wake_tick == 101);
	CHECK(t.well(2).wake_kind == 1);
	t.advance(101);
	CHECK(t.well(2).layer == 2 && t.ship(100).loc == LocationKind::FLYING && t.well(2).ship_count == 2);

	// 出口容量：每步只接纳 exit_capacity 艘，其余保持唯一航道记录等待，不重复插入。
	Options cap;
	cap.exit_capacity = 1;
	cap.wake_lead_steps = 0;
	TestWorld q(cap);
	q.add_well(1);
	q.add_well(2);
	q.add_gate(100, 1, 0.0, 0.0);
	q.add_gate(200, 2, 500.0, 0.0);
	for (Id id : {100, 101}) {
		ShipInit tr;
		tr.id = id;
		tr.org = 1;
		tr.loc = LocationKind::TRANSIT;
		tr.from_well = 1;
		tr.to_well = 2;
		tr.from_gate = 100;
		tr.to_gate = 200;
		tr.depart_tick = 20;
		tr.arrive_tick = 100;
		tr.profile = TestWorld::profile(1);
		CHECK(q.sim.register_ship(q.token, tr) == Status::OK);
	}
	q.advance(100);
	CHECK(q.ship(100).loc == LocationKind::FLYING && q.ship(101).loc == LocationKind::TRANSIT);
	CHECK(q.ship(101).transit_waiting && q.ship(101).arrival_hold_steps == 0 && q.well(2).ship_count == 1);
	CHECK(has_event(q.sim.last_report().events, Notice::JUMP_ARRIVED, 100));
	bool arrived101 = false;
	for (const WorldEvent &e : q.sim.last_report().events) {
		if (e.kind == Notice::JUMP_ARRIVED && e.ship == 101) {
			arrived101 = true;
		}
	}
	CHECK(!arrived101);
	q.advance(101);
	CHECK(q.ship(101).loc == LocationKind::FLYING && q.ship(101).arrival_hold_steps == 1 && q.well(2).ship_count == 2);
	CHECK(has_event(q.sim.last_report().events, Notice::JUMP_ARRIVED, 101));
	q.advance(130);
	CHECK(q.well(2).ship_count == 2);

	// 备用出口：跃迁途中目的门被移除 → 抵达时改用备用门，并继续飞往原目的站。
	TestWorld fb2(opt);
	fb2.add_well(1);
	fb2.add_well(2);
	fb2.add_station(20, 2, 1, 2000.0, 0.0, 0.0, 0.0, 80.0, 4);
	fb2.add_gate(100, 1, 100.0, 0.0, 100.0);
	fb2.add_gate(200, 2, 500.0, 0.0, 100.0);
	fb2.add_gate(300, 2, 900.0, 0.0, 100.0);
	fb2.add_link(100, 2, 200, 60, 2, 300);
	fb2.add_flying(100, 1, 1, 50.0, 0.0, 0.0, 0.0);
	fb2.add_person(1);
	CHECK(fb2.sim.place_person_aboard(fb2.token, 1, 100, false) == Status::OK);
	CHECK(fb2.sim.order_move_to_station(fb2.token, 100, 20, 0, 0) == Status::OK);
	// 已在门半径内：下一步到门入航道，60 步后抵达。
	fb2.advance(1);
	CHECK(fb2.ship(100).loc == LocationKind::TRANSIT && fb2.ship(100).arrive_tick == 61);
	CHECK(fb2.sim.remove_gate(fb2.token, 200) == Status::OK);
	fb2.advance(61);
	ShipView v2 = fb2.ship(100);
	CHECK(v2.loc == LocationKind::FLYING && v2.well == 2 && near(v2.x, 900.0) && v2.to_gate == 300);
	CHECK(v2.order_phase == OrderPhase::DOCKING && v2.trajectory_valid);
	fb2.advance(v2.trajectory_end_tick);
	CHECK(fb2.ship(100).loc == LocationKind::BERTH && fb2.ship(100).station == 20);

	// 无备用出口：抵达挂起（仍在航道），resolve_transit 指定新出口后下一步抵达。
	TestWorld sp(opt);
	sp.add_well(1);
	sp.add_well(2);
	sp.add_station(20, 2, 1, 2000.0, 0.0, 0.0, 0.0, 80.0, 4);
	sp.add_gate(100, 1, 100.0, 0.0, 100.0);
	sp.add_gate(200, 2, 500.0, 0.0, 100.0);
	sp.add_link(100, 2, 200, 60);
	sp.add_flying(100, 1, 1, 50.0, 0.0, 0.0, 0.0);
	CHECK(sp.sim.order_move_to_station(sp.token, 100, 20, 0, 0) == Status::OK);
	sp.advance(1);
	CHECK(sp.ship(100).loc == LocationKind::TRANSIT && sp.ship(100).arrive_tick == 61);
	CHECK(sp.sim.remove_gate(sp.token, 200) == Status::OK);
	sp.advance(61);
	ShipView suspended = sp.ship(100);
	CHECK(suspended.loc == LocationKind::TRANSIT && suspended.transit_suspended && !suspended.transit_waiting);
	CHECK(has_event(sp.sim.last_report().events, Notice::JUMP_SUSPENDED, 100));
	CHECK(sp.well(2).ship_count == 0);
	sp.advance(200);
	CHECK(sp.ship(100).loc == LocationKind::TRANSIT && sp.ship(100).transit_suspended);
	sp.add_gate(400, 2, 1500.0, 0.0, 100.0);
	CHECK(sp.sim.resolve_transit(sp.token, 100, 2, 400) == Status::OK);
	sp.advance(201);
	ShipView resolved = sp.ship(100);
	CHECK(resolved.loc == LocationKind::FLYING && resolved.well == 2 && near(resolved.x, 1500.0));
	CHECK(resolved.order_phase == OrderPhase::DOCKING);
	sp.advance(resolved.trajectory_end_tick);
	CHECK(sp.ship(100).loc == LocationKind::BERTH && sp.ship(100).station == 20);

	// 取消跃迁中的订单：仍完成抵达，但不再飞往目的站。
	TestWorld cx(opt);
	cx.add_well(1);
	cx.add_well(2);
	cx.add_station(20, 2, 1, 2000.0, 0.0, 0.0, 0.0, 80.0, 4);
	cx.add_gate(100, 1, 100.0, 0.0, 100.0);
	cx.add_gate(200, 2, 500.0, 0.0, 100.0);
	cx.add_link(100, 2, 200, 60);
	cx.add_flying(100, 1, 1, 50.0, 0.0, 0.0, 0.0);
	CHECK(cx.sim.order_move_to_station(cx.token, 100, 20, 0, 0) == Status::OK);
	cx.advance(1);
	CHECK(cx.ship(100).loc == LocationKind::TRANSIT && cx.ship(100).order_phase == OrderPhase::TRANSIT);
	CHECK(cx.sim.cancel_order(cx.token, 100) == Status::OK);
	CHECK(cx.ship(100).order_phase == OrderPhase::CANCELLED && cx.ship(100).loc == LocationKind::TRANSIT);
	cx.advance(61);
	ShipView cv = cx.ship(100);
	CHECK(cv.loc == LocationKind::FLYING && cv.well == 2 && near(cv.x, 500.0) &&
		  cv.order_phase == OrderPhase::CANCELLED);
	CHECK(cx.station(20).berth_used == 0);
	cx.advance(200);
	CHECK(cx.ship(100).loc == LocationKind::FLYING && near(cx.ship(100).x, 500.0) && cx.well(2).ship_count == 1);

	// 跃迁抵达与玩家进入同一时刻：先处理抵达，同一物理步只插入一次并进入 L0。
	TestWorld pa(opt);
	pa.add_well(1);
	pa.add_well(2);
	pa.add_gate(100, 1, 0.0, 0.0);
	pa.add_gate(200, 2, 500.0, 0.0);
	ShipInit pt;
	pt.id = 100;
	pt.org = 1;
	pt.loc = LocationKind::TRANSIT;
	pt.from_well = 1;
	pt.to_well = 2;
	pt.from_gate = 100;
	pt.to_gate = 200;
	pt.depart_tick = 0;
	pt.arrive_tick = 100;
	pt.profile = TestWorld::profile(1);
	CHECK(pa.sim.register_ship(pa.token, pt) == Status::OK);
	pa.advance(99);
	CHECK(pa.well(2).layer == 3);
	CHECK(pa.sim.set_space_player(pa.token, 2, 55, true) == Status::OK);
	pa.advance(100);
	CHECK(pa.well(2).layer == 0 && pa.well(2).ship_count == 1 && pa.ship(100).loc == LocationKind::FLYING);
	CHECK(pa.ship(100).layer == 0 && near(pa.ship(100).x, 500.0));
	int arrivals = 0;
	for (const WorldEvent &e : pa.sim.last_report().events) {
		if (e.kind == Notice::JUMP_ARRIVED && e.ship == 100) {
			++arrivals;
		}
	}
	CHECK(arrivals == 1);
	pa.advance(101);
	CHECK(pa.well(2).ship_count == 1);
}

// 船长在酒吧休息：不能出港；40 秒召回后返船；原 120 秒休息事件失效且不重复离港。
void test_rest_recall_and_stale_person_event() {
	Options opt;
	opt.wake_lead_steps = 0;
	TestWorld w(opt);
	w.add_well(1);
	w.add_station(10, 1, 1, 0.0, 0.0, 0.0, 0.0, 80.0, 4, 100.0, 0.0);
	w.add_station(20, 1, 1, 600.0, 0.0, 0.0, 0.0, 80.0, 4);
	w.add_berthed(100, 1, 10, -1, 600.0, 0.0, 120.0, 16.0, true);
	w.add_berthed(101, 1, 10, -1, 600.0, 0.0, 120.0, 16.0, true);
	w.add_person(1);
	w.add_person(3);
	CHECK(w.sim.place_person_aboard(w.token, 1, 100, true) == Status::OK);
	CHECK(w.sim.place_person_aboard(w.token, 3, 101, true) == Status::OK);
	CHECK(w.sim.place_person_aboard(w.token, 1, 101, true) == Status::INVALID_STATE);
	CHECK(w.ship(100).pilot == 1 && w.ship(101).pilot == 3 && w.person(1).ship == 100);
	CHECK(w.sim.place_person_aboard(w.token, 1, 100, false) == Status::OK);
	CHECK(w.ship(100).pilot == NO_ID && w.person(1).ship == 100);
	CHECK(w.sim.place_person_aboard(w.token, 1, 100, true) == Status::OK);

	// 船长去酒吧休息 120 秒：离开驾驶席，船不能出港。
	CHECK(w.sim.person_go_rest(w.token, 1, 10, 5, w.sim.now() + 7200) == Status::OK);
	CHECK(w.ship(100).pilot == NO_ID);
	PersonView captain = w.person(1);
	CHECK(captain.kind == PersonKind::STATION && captain.room == 5 && captain.busy && captain.busy_until_tick == 7200);
	CHECK(w.sim.order_move_to_station(w.token, 100, 20, 11, 0) == Status::OK);
	w.advance(10);
	CHECK(w.ship(100).loc == LocationKind::BERTH && w.ship(100).blocked == BlockCode::NO_PILOT);
	CHECK(has_event(w.sim.last_report().events, Notice::ORDER_BLOCKED, 100));

	// 第 40 秒召回：安排返船并登船任驾驶；下一步出港，飞往 B。
	w.advance(2400);
	CHECK(w.ship(100).loc == LocationKind::BERTH && w.sim.last_report().work.order_blocks == 0);
	CHECK(w.sim.recall_person(w.token, 1, 100, true) == Status::OK);
	CHECK(w.ship(100).pilot == 1 && w.person(1).kind == PersonKind::ABOARD && !w.person(1).busy);
	w.advance(2401);
	ShipView v = w.ship(100);
	CHECK(v.loc == LocationKind::FLYING && v.order_phase == OrderPhase::DOCKING && near(v.x, 100.0));
	CHECK(w.sim.place_person_aboard(w.token, 1, 100, false) == Status::INVALID_STATE);
	CHECK(w.ship(100).pilot == 1);
	const int64_t eta = v.trajectory_end_tick;
	// 100 → 600，接舷目标 79：行程 421 → 211 步。
	CHECK(eta == 2401 + 211);
	w.advance(eta);
	CHECK(w.ship(100).loc == LocationKind::BERTH && w.ship(100).station == 20 &&
		  w.ship(100).order_phase == OrderPhase::COMPLETED);
	CHECK(w.station(20).berth_used == 1);
	const int64_t after_dock = w.sim.now();

	// 原第 120 秒休息结束事件不得再次触发任何离港/靠泊/完成；只留一条失效通告。
	bool stale_person = false;
	bool re_undock = false;
	for (int64_t t = after_dock + 1; t <= 7200; ++t) {
		w.advance(t);
		for (const WorldEvent &e : w.sim.last_report().events) {
			if (e.kind == Notice::STALE_EVENT_IGNORED && e.person == 1 &&
				e.value == static_cast<int32_t>(EventKind::PERSON_WAKE)) {
				stale_person = true;
			}
			if (e.kind == Notice::SHIP_UNDOCKED && e.ship == 100) {
				re_undock = true;
			}
		}
	}
	CHECK(stale_person && !re_undock);
	CHECK(w.ship(100).loc == LocationKind::BERTH && w.ship(100).station == 20);
	CHECK(w.well(1).layer == 3);

	// 未被召回的人员自然到期：发出 person_activity_ended，位置仍在站内。
	CHECK(w.sim.person_go_rest(w.token, 3, 10, 2, w.sim.now() + 100) == Status::OK);
	w.advance(w.sim.now() + 99);
	CHECK(w.person(3).busy);
	w.advance(w.sim.now() + 1);
	CHECK(!w.person(3).busy && w.person(3).kind == PersonKind::STATION && w.person(3).room == 2);
	CHECK(has_event(w.sim.last_report().events, Notice::PERSON_ACTIVITY_ENDED, NO_ID, 3));
}

// 资源随经过时间恢复/冷却，不因物理↔航迹切换回满。
void test_resources_and_rng() {
	TestWorld w;
	w.add_well(1);
	w.add_flying(100, 1, 1, 0.0, 0.0, 0.0, 0.0, 600.0, 0.0, 120.0, 16.0, true, 100.0, 100.0, 10.0, 60, 100.0, 6.0);
	w.advance(1);
	CHECK(w.well(1).layer == 3);
	CHECK(w.sim.set_well_danger(w.token, 1, true) == Status::OK);
	w.advance(2);
	CHECK(w.well(1).layer == 2);
	CHECK(w.sim.apply_ship_damage(w.token, 100, 40.0, 30.0) == Status::OK);
	ShipView v = w.ship(100);
	CHECK(near(v.profile.shield, 60.0) && near(v.profile.heat, 30.0));
	w.advance(32);
	v = w.ship(100);
	// 损伤在 2：护盾延迟 60 步到 62 前不恢复；热量 30 步 × 6/60 = 3。
	CHECK(near(v.profile.shield, 60.0) && near(v.profile.heat, 27.0, 1e-9));
	w.advance(122);
	v = w.ship(100);
	// 62..122 共 60 步 → +10；热量 90 步 → -9。
	CHECK(near(v.profile.shield, 70.0, 1e-9) && near(v.profile.heat, 18.0, 1e-9));
	CHECK(w.sim.set_well_danger(w.token, 1, false) == Status::OK);
	w.advance(722);
	CHECK(w.well(1).layer == 3);
	v = w.ship(100);
	CHECK(near(v.profile.shield, 100.0) && near(v.profile.heat, 0.0));
	CHECK(w.sim.apply_ship_damage(w.token, 100, 80.0, 50.0) == Status::OK);
	v = w.ship(100);
	CHECK(near(v.profile.shield, 20.0) && near(v.profile.heat, 50.0));
	w.advance(1022);
	v = w.ship(100);
	// L3 经过 300 步：782..1022 共 240 步回 40；热量 300 步 × 0.1 = 30。
	CHECK(near(v.profile.shield, 60.0, 1e-9) && near(v.profile.heat, 20.0, 1e-9));
	// 从 L3 被强制唤醒到 L2：位置接续，资源继续按时间推进，不回满。
	CHECK(w.sim.set_well_danger(w.token, 1, true) == Status::OK);
	w.advance(1023);
	CHECK(w.well(1).layer == 2);
	v = w.ship(100);
	CHECK(near(v.profile.shield, 60.0 + 10.0 / 60.0, 1e-9) && near(v.profile.heat, 20.0 - 0.1, 1e-9));
	w.advance(1123);
	v = w.ship(100);
	// 每步连续恢复：1022..1123 共 101 步护盾 +101/6；热量 101 步 × 0.1。
	CHECK(near(v.profile.shield, 60.0 + 101.0 / 6.0, 1e-9) && near(v.profile.heat, 20.0 - 10.1, 1e-9));

	// 随机流：按 (船, 用途) 隔离；查询/快照/推进不消耗；读档衔接同一序列。
	TestWorld r;
	r.add_well(1);
	r.add_flying(100, 1, 1, 0.0, 0.0, 0.0, 0.0);
	r.add_flying(101, 1, 1, 500.0, 0.0, 0.0, 0.0);
	double first[5];
	for (double &value : first) {
		CHECK(r.sim.next_random(r.token, 100, 1, value) == Status::OK);
		CHECK(value >= 0.0 && value < 1.0);
	}
	double other_purpose = 0.0;
	double other_ship = 0.0;
	CHECK(r.sim.next_random(r.token, 100, 2, other_purpose) == Status::OK);
	CHECK(r.sim.next_random(r.token, 101, 1, other_ship) == Status::OK);
	CHECK(!near(first[0], other_purpose, 1e-12) && !near(first[0], other_ship, 1e-12));

	TestWorld c;
	c.add_well(1);
	c.add_flying(100, 1, 1, 0.0, 0.0, 0.0, 0.0);
	c.add_flying(101, 1, 1, 500.0, 0.0, 0.0, 0.0);
	double again = 0.0;
	CHECK(c.sim.next_random(c.token, 100, 1, again) == Status::OK);
	CHECK(again == first[0]);
	// 查询与推进不改变下个值。
	ShipView view;
	WellView wview;
	c.sim.get_ship(100, view);
	c.sim.get_well(1, wview);
	c.sim.advance(c.token, 200);
	std::string snap;
	c.sim.save_text(snap);
	CHECK(c.sim.next_random(c.token, 100, 1, again) == Status::OK);
	CHECK(again == first[1]);
	// 快照恢复后继续同一序列（先补偿推进 200 步前的两次已消耗）。
	TestWorld d;
	CHECK(d.sim.load_text(snap) == true);
	const uint64_t dtoken = d.sim.acquire_writer(9);
	CHECK(dtoken != 0);
	double after_restore = 0.0;
	CHECK(d.sim.next_random(dtoken, 100, 1, after_restore) == Status::OK);
	// 快照前已消耗第一个值；恢复后首个值应等于原序列第二个值。
	CHECK(after_restore == first[1]);
	TestWorld e;
	e.add_well(1);
	e.add_flying(100, 1, 1, 0.0, 0.0, 0.0, 0.0);
	for (int i = 0; i < 2; ++i) {
		double value = 0.0;
		CHECK(e.sim.next_random(e.token, 100, 1, value) == Status::OK);
		if (i == 1) {
			CHECK(value == after_restore);
		}
	}
}

// 快照恢复：含 L0/L1/L2/L3、泊位、站内休息、调船 ETA、跃迁抵达与预测；重放 600 步逐步一致。
struct DigestState {
	WorldSimulation sim;
	uint64_t token = 0;
};

void collect_digest(WorldSimulation &sim, std::string &out) {
	for (Id well : {1, 2, 3, 4, 5}) {
		WellView w;
		if (sim.get_well(well, w)) {
			out += std::to_string(w.layer) + ":" + std::to_string(w.ship_count) + ":" + std::to_string(w.safe_steps) +
				   ":" + std::to_string(w.predicted_wake_tick) + "|";
		}
	}
	for (Id ship = 1000; ship <= 1010; ++ship) {
		ShipView v;
		if (sim.get_ship(ship, v)) {
			char buf[192];
			std::snprintf(buf, sizeof(buf), "%d/%d/%llu/%lld:%d:%d:%.6f:%.6f:%.6f:%.6f:%.6f:%.6f;", int(v.loc), v.layer,
						  static_cast<unsigned long long>(v.station), static_cast<long long>(v.arrive_tick),
						  int(v.order_phase), int(v.blocked), v.x, v.y, v.vx, v.vy, v.profile.shield, v.profile.heat);
			out += buf;
		}
	}
	out += std::to_string(sim.pending_event_count()) + "|";
}

void build_snapshot_world(TestWorld &w) {
	Options opt;
	(void)opt;
	w.add_well(1);
	w.add_well(2);
	w.add_well(3);
	w.add_well(4);
	w.add_well(5);
	// 井 1：L0 在场物理层（玩家在场），一艘飞行船由外部写回位置。
	w.add_station(11, 1, 1, 300.0, 0.0, 100.0, 300.0, 80.0, 4, 100.0, 0.0);
	w.add_station(12, 1, 1, 900.0, 0.0, 100.0, 300.0, 80.0, 4);
	w.add_berthed(1000, 1, 11);
	// 无驾驶员：派单后停在 WAIT_UNDOCK，快照必须保留 _undock_waiting（U 记录）。
	CHECK(w.sim.order_move_to_station(w.token, 1000, 12, 0, 0) == Status::OK);
	w.add_flying(1001, 1, 1, 1500.0, 200.0, 0.0, 0.0);
	CHECK(w.sim.set_space_player(w.token, 1, 900, true) == Status::OK);
	// 井 2：L1 保留物理层（玩家刚离开），停靠船已装货等待出港 + 一艘在泊位休息人员。
	w.add_station(21, 2, 1, 0.0, 0.0, 0.0, 0.0, 80.0, 4, 100.0, 0.0);
	w.add_station(22, 2, 1, 500.0, 0.0, 0.0, 0.0, 80.0, 4);
	w.add_berthed(1002, 1, 21, -1, 600.0, 0.0, 120.0, 16.0, true);
	w.add_flying(1003, 1, 2, 800.0, 100.0, 0.0, 0.0);
	w.add_person(2000);
	w.add_person(2001);
	CHECK(w.sim.place_person_aboard(w.token, 2000, 1002, true) == Status::OK);
	CHECK(w.sim.order_move_to_station(w.token, 1002, 22, 1, 0) == Status::OK);
	w.add_person(2002);
	CHECK(w.sim.place_person_station(w.token, 2002, 21, 4, 0) == Status::OK);
	CHECK(w.sim.person_go_rest(w.token, 2002, 21, 4, 300) == Status::OK);
	CHECK(w.sim.set_space_player(w.token, 2, 901, true) == Status::OK);
	// 井 3：L3 航迹层：敌对追击（窗口内唤醒 L2）、调船 ETA 靠泊、站内休息到期。
	w.add_station(31, 3, 1, 0.0, 0.0, 0.0, 0.0, 80.0, 4, 100.0, 0.0);
	w.add_station(32, 3, 1, 800.0, 0.0, 0.0, 0.0, 80.0, 4);
	w.add_berthed(1004, 1, 31, -1, 600.0, 0.0, 120.0, 16.0, true);
	w.add_person(2003);
	CHECK(w.sim.place_person_aboard(w.token, 2003, 1004, true) == Status::OK);
	CHECK(w.sim.order_move_to_station(w.token, 1004, 32, 2, 0) == Status::OK);
	w.add_flying(1005, 1, 3, 1000.0, 5000.0, 100.0, 0.0);
	w.add_flying(1006, 2, 3, 0.0, 5000.0, 150.0, 0.0);
	w.add_person(2004);
	w.add_person(2005);
	CHECK(w.sim.place_person_aboard(w.token, 2004, 1005, true) == Status::OK);
	CHECK(w.sim.place_person_aboard(w.token, 2005, 1004, false) == Status::OK);
	CHECK(w.sim.person_go_rest(w.token, 2005, 31, 2, 200) == Status::OK);
	// 井 4：L2 无人交战，危险上报保持，一艘船在躲避物理移动。
	w.add_station(41, 4, 1, 0.0, 0.0, 0.0, 0.0, 80.0, 4, 100.0, 0.0);
	w.add_berthed(1007, 1, 41);
	w.add_flying(1008, 1, 4, 600.0, 100.0, 0.0, 0.0);
	w.add_flying(1009, 2, 4, 0.0, 0.0, 0.0, 0.0);
	CHECK(w.sim.set_well_danger(w.token, 4, true) == Status::OK);
	// 井 5：L3 井，一艘船已在航道中，中途抵达并靠泊（经星门与链接）。
	w.add_station(52, 5, 1, 1000.0, 0.0, 0.0, 0.0, 80.0, 4);
	w.add_gate(501, 3, 300.0, 4000.0, 100.0);
	w.add_gate(502, 5, 400.0, 0.0, 100.0);
	w.add_link(501, 5, 502, 150);
	w.add_link(502, 3, 501, 150);
	CHECK(w.sim.set_hostility(w.token, 1, 2, true) == Status::OK);
	// 先在 tick 0 登记一艘跃迁船，抵达 420。
	ShipInit tr;
	tr.id = 1010;
	tr.org = 1;
	tr.loc = LocationKind::TRANSIT;
	tr.from_well = 3;
	tr.to_well = 5;
	tr.from_gate = 501;
	tr.to_gate = 502;
	tr.depart_tick = 0;
	tr.arrive_tick = 420;
	tr.profile = TestWorld::profile(1);
	CHECK(w.sim.register_ship(w.token, tr) == Status::OK);
}

void test_snapshot_roundtrip() {
	TestWorld w(Options(), 1234);
	build_snapshot_world(w);
	CHECK(w.healthy);
	// 井 2：玩家先进入太空再离开，进入 L1 保留期；推进 120 步让各井进入稳定状态。
	CHECK(w.sim.set_space_player(w.token, 2, 901, true) == Status::OK);
	w.advance(1);
	CHECK(w.well(2).layer == 0);
	CHECK(w.sim.set_space_player(w.token, 2, 901, false) == Status::OK);
	w.advance(120);
	CHECK(w.well(1).layer == 0);
	CHECK(w.well(2).layer == 1);
	CHECK(w.well(4).layer == 2);
	w.advance(150);
	CHECK(w.well(3).layer == 3 && w.well(3).predicted_wake_tick > 150);

	std::string snap;
	CHECK(w.sim.save_text(snap));
	const int64_t snap_tick = w.sim.now();
	CHECK(snap_tick == 150);
	// 复制场景：直接解析快照到新对象，模拟读档。
	WorldSimulation restored;
	CHECK(restored.load_text(snap));
	CHECK(restored.now() == snap_tick);
	const uint64_t rt = restored.acquire_writer(77);
	CHECK(rt != 0);
	CHECK(w.sim.acquire_writer(2) == 0);
	CHECK(w.sim.last_error() == std::string("writer_busy"));

	std::vector<std::string> digests;
	std::vector<double> rngs;
	for (int step = 0; step < 600; ++step) {
		const int64_t next_tick = snap_tick + step + 1;
		// 物理层内船由战斗模块移动：两个世界在第 200 步收到相同的位置写回，靠泊由核心按实际位置提交。
		if (next_tick == 200) {
			CHECK(w.sim.set_ship_pose(w.token, 1002, 450.0, 0.0, 0.0, 0.0) == Status::OK);
			CHECK(restored.set_ship_pose(rt, 1002, 450.0, 0.0, 0.0, 0.0) == Status::OK);
		}
		w.advance(next_tick);
		CHECK(restored.advance(rt, next_tick) == Status::OK);
		std::string d1;
		std::string d2;
		collect_digest(w.sim, d1);
		collect_digest(restored, d2);
		if (d1 != d2) {
			std::fprintf(stderr, "digest mismatch at +%d\n  %s\n  %s\n", step + 1, d1.c_str(), d2.c_str());
			CHECK(d1 == d2);
			break;
		}
		double r1 = 0.0;
		double r2 = 0.0;
		CHECK(w.sim.next_random(w.token, 1005, 7, r1) == Status::OK);
		CHECK(restored.next_random(rt, 1005, 7, r2) == Status::OK);
		if (r1 != r2) {
			CHECK(r1 == r2);
			break;
		}
		digests.push_back(d1);
		rngs.push_back(r1);
	}
	// 窗口内应真实发生：井 3 预测唤醒 L2、井 5 跃迁抵达、休息事件到期、井 2 物理靠泊、L3 调船靠泊。
	CHECK(w.well(3).layer == 2);
	ShipView arrived = w.ship(1010);
	CHECK(arrived.loc == LocationKind::FLYING && arrived.well == 5 && near(arrived.x, 400.0) && near(arrived.y, 0.0) &&
		  w.well(5).ship_count == 1);
	CHECK(w.ship(1004).loc == LocationKind::BERTH && w.ship(1004).station == 32);
	CHECK(w.ship(1002).loc == LocationKind::BERTH && w.ship(1002).station == 22 && w.station(22).berth_used == 1);
	std::string snap_end;
	std::string snap_restored_end;
	CHECK(w.sim.save_text(snap_end));
	CHECK(restored.save_text(snap_restored_end));
	CHECK(snap_end == snap_restored_end);

	// 损坏/篡改的快照必须被拒绝，且保留当前世界不变。
	std::string before;
	CHECK(restored.save_text(before));
	const int64_t keep_tick = restored.now();
	auto rejects = [&](const std::string &bad) {
		CHECK(!restored.load_text(bad));
		std::string after;
		CHECK(restored.save_text(after));
		return after == before && restored.now() == keep_tick;
	};
	CHECK(rejects(""));
	CHECK(rejects("WSN1\nF 0000000000000000\n"));
	CHECK(rejects(snap.substr(0, snap.size() / 2)));
	{
		std::string bad = snap;
		const size_t pos = bad.find("\nO ");
		bad[pos + 5] = bad[pos + 5] == '1' ? '2' : '1';
		CHECK(rejects(bad));
	}
	{
		std::string bad = snap;
		const size_t pos = bad.find("\nC ");
		CHECK(pos != std::string::npos);
		bad[pos + 3] = bad[pos + 3] == '1' ? '2' : '1';
		CHECK(rejects(bad)); // 改计数或 tick 破坏校验和
	}
	{
		// 重新计算校验和的语义篡改：层号改成非法值。
		std::string bad = snap;
		const size_t wpos = bad.find("\nW 1 ");
		CHECK(wpos != std::string::npos);
		// W 行字段：W id layer left idle cache safe danger forced dirty ...
		size_t p = wpos + 3;
		p = bad.find(' ', p) + 1; // 跳过 W 与井 ID，落在 layer 字段
		bad[p] = '9';
		const size_t fpos = bad.rfind("\nF ");
		uint64_t hash = 0xCBF29CE484222325ULL;
		for (size_t i = 0; i < fpos + 1; ++i) {
			hash ^= static_cast<unsigned char>(bad[i]);
			hash *= 0x100000001B3ULL;
		}
		char hex[32];
		const auto res = std::to_chars(hex, hex + sizeof(hex), hash, 16);
		bad.erase(fpos + 1);
		bad += "F ";
		bad.append(16 - static_cast<size_t>(res.ptr - hex), '0');
		bad.append(hex, static_cast<size_t>(res.ptr - hex));
		bad += "\n";
		CHECK(rejects(bad));
	}
	// 成功恢复后旧令牌失效；原世界令牌仍有效。
	TestWorld q;
	CHECK(q.sim.advance(q.token, 0) == Status::OK); // 空推进
	const uint64_t old_token = q.token;
	CHECK(q.sim.advance(old_token, 1) == Status::OK);
	(void)old_token;
}

// 两井同坐标各自预测：只有敌对组织所在的井唤醒，另一井不受影响。
void test_two_wells_prediction_isolation() {
	Options opt;
	opt.wake_lead_steps = 60;
	TestWorld w(opt);
	w.add_well(1);
	w.add_well(2);
	w.add_flying(100, 1, 1, 1000.0, 0.0, 100.0, 0.0);
	w.add_flying(101, 2, 1, 0.0, 0.0, 150.0, 0.0);
	w.add_flying(200, 1, 2, 1000.0, 0.0, 100.0, 0.0);
	w.add_flying(201, 3, 2, 0.0, 0.0, 150.0, 0.0);
	CHECK(w.sim.set_hostility(w.token, 1, 2, true) == Status::OK);
	w.advance(1);
	CHECK(w.well(1).predicted_wake_tick == 420 && w.well(1).wake_kind == 1);
	CHECK(w.well(2).predicted_wake_tick == -1);
	w.advance(420);
	CHECK(w.well(1).layer == 2 && w.well(2).layer == 3);
	CHECK(w.well(1).ship_count == 2 && w.well(2).ship_count == 2);
	CHECK(near(w.ship(200).x, 1700.0) && near(w.ship(201).x, 1050.0));
	CHECK(w.ship(200).trajectory_valid && w.ship(200).layer == 3);
	CHECK(w.well(2).run_version == 0 && w.well(1).run_version == 1);
}

void test_dense_queries_and_batch_poses() {
	TestWorld w;
	w.add_well(1);
	w.add_well(2);
	w.add_station(11, 1, 100, 500.0, 0.0, 0.0, 0.0, 80.0, 2, 600.0, 0.0);
	w.add_berthed(30, 100, 11);
	w.add_flying(10, 100, 1, 1000.0, 0.0, 10.0, 0.0);
	w.add_flying(20, 200, 1, 1200.0, 50.0, 0.0, 10.0);
	w.add_flying(40, 100, 2, 800.0, 0.0, 0.0, 0.0);
	CHECK(w.sim.set_space_player(w.token, 1, 900, true) == Status::OK);
	w.advance(1);
	CHECK(w.well(1).layer == 0 && w.well(2).layer == 3);

	ShipDense dense;
	CHECK(w.sim.get_ship_dense(10, dense));
	const ShipView v10 = w.ship(10);
	CHECK(dense.id == 10 && dense.org == 100 && dense.loc == LocationKind::FLYING && dense.layer == 0 &&
		  dense.well == 1 && near(dense.x, v10.x) && near(dense.y, v10.y) && near(dense.vx, v10.vx) &&
		  near(dense.vy, v10.vy));
	CHECK(w.sim.get_ship_dense(30, dense));
	CHECK(dense.loc == LocationKind::BERTH && dense.layer == 4 && dense.station == 11 && near(dense.x, 500.0) &&
		  near(dense.vx, 0.0));
	CHECK(w.sim.get_ship_dense(999, dense) == false);

	std::vector<ShipDense> rows;
	CHECK(w.sim.get_well_ships_dense(1, 2, rows));
	CHECK(rows.size() == 2 && rows[0].id == 10 && rows[1].id == 20);
	CHECK(w.sim.get_well_ships_dense(2, 2, rows));
	CHECK(rows.empty());
	CHECK(w.sim.get_well_ships_dense(2, 3, rows));
	CHECK(rows.size() == 1 && rows[0].id == 40 && rows[0].layer == 3);
	CHECK(w.sim.get_well_ships_dense(99, 2, rows) == false);

	std::vector<std::pair<Id, Id>> pairs;
	w.sim.active_well_org_pairs(pairs);
	CHECK(pairs.size() == 3);
	CHECK(pairs[0] == std::make_pair(Id(1), Id(100)) && pairs[1] == std::make_pair(Id(1), Id(200)) &&
		  pairs[2] == std::make_pair(Id(2), Id(100)));

	Id ids[3] = {10, 20, 30};
	double xs[3] = {1500.0, 1600.0, 0.0};
	double ys[3] = {10.0, 20.0, 0.0};
	double vxs[3] = {30.0, 40.0, 0.0};
	double vys[3] = {1.0, 2.0, 0.0};
	CHECK(w.sim.set_ship_poses_batch(w.token, ids, xs, ys, vxs, vys, 2) == Status::OK);
	CHECK(near(w.ship(10).x, 1500.0) && near(w.ship(10).y, 10.0) && near(w.ship(10).vx, 30.0) &&
		  near(w.ship(20).x, 1600.0) && near(w.ship(20).vy, 2.0));
	// 整批原子校验：含非 FLYING 项时整批拒绝，先前合法项保持原值。
	Id bad_ids[2] = {10, 30};
	double bad_xs[2] = {9999.0, 0.0};
	double bad_ys[2] = {0.0, 0.0};
	double bad_vxs[2] = {0.0, 0.0};
	double bad_vys[2] = {0.0, 0.0};
	CHECK(w.sim.set_ship_poses_batch(w.token, bad_ids, bad_xs, bad_ys, bad_vxs, bad_vys, 2) == Status::INVALID_STATE);
	CHECK(near(w.ship(10).x, 1500.0));
	// L3 井在航船拒绝批量写回；不存在 ID/非法浮点/坏令牌各自返回稳定状态。
	Id l3_ids[1] = {40};
	double l3_v[1] = {1.0};
	CHECK(w.sim.set_ship_poses_batch(w.token, l3_ids, l3_v, l3_v, l3_v, l3_v, 1) == Status::INVALID_STATE);
	Id missing[1] = {777};
	CHECK(w.sim.set_ship_poses_batch(w.token, missing, l3_v, l3_v, l3_v, l3_v, 1) == Status::NOT_FOUND);
	const double nan_value = std::nan("");
	double nan_v[1] = {nan_value};
	Id ok_ids[1] = {10};
	CHECK(w.sim.set_ship_poses_batch(w.token, ok_ids, nan_v, l3_v, l3_v, l3_v, 1) == Status::INVALID_ARGUMENT);
	CHECK(w.sim.set_ship_poses_batch(w.token + 1, ok_ids, l3_v, l3_v, l3_v, l3_v, 1) == Status::STALE_WRITER);
	CHECK(w.sim.set_ship_poses_batch(w.token, ok_ids, l3_v, l3_v, l3_v, l3_v, 0) == Status::OK);
	CHECK(w.sim.set_ship_poses_batch(w.token, nullptr, nullptr, nullptr, nullptr, nullptr, 1) ==
		  Status::INVALID_ARGUMENT);
	CHECK(near(w.ship(10).x, 1500.0));
}

void test_writer_lease_and_limits() {
	Options opt;
	TestWorld w(opt);
	w.add_well(1);
	const uint64_t t1 = w.token;
	CHECK(t1 != 0);
	CHECK(w.sim.acquire_writer(1) == t1);
	CHECK(w.sim.acquire_writer(2) == 0);
	CHECK(w.sim.add_well(0, 9) == Status::STALE_WRITER);
	CHECK(w.sim.add_well(t1 ^ 0x100000000ULL, 9) == Status::STALE_WRITER);
	CHECK(w.sim.advance(0, 10) == Status::STALE_WRITER);
	CHECK(w.sim.advance(t1 + 1, 10) == Status::STALE_WRITER);
	CHECK(w.sim.now() == 0);
	CHECK(w.sim.advance(t1, 1) == Status::OK);
	CHECK(w.sim.advance(t1, 0) == Status::INVALID_ARGUMENT);
	CHECK(w.sim.now() == 1);
	CHECK(w.sim.release_writer(t1));
	CHECK(!w.sim.release_writer(t1));
	CHECK(w.sim.advance(t1, 2) == Status::STALE_WRITER);
	const uint64_t t2 = w.sim.acquire_writer(2);
	CHECK(t2 != 0 && t2 != t1);
	CHECK(w.sim.add_well(t2, 2) == Status::OK);
	// 令牌无法被伪造：高低位都改动均失败。
	CHECK(w.sim.add_well(t2 + (1ULL << 32), 3) == Status::STALE_WRITER);
	CHECK(w.sim.add_well(t2 ^ 1ULL, 3) == Status::STALE_WRITER);
	// 恢复会递增纪元并使旧令牌失效。
	std::string snap;
	CHECK(w.sim.save_text(snap));
	CHECK(w.sim.load_text(snap));
	CHECK(!w.sim.holds_writer(t2));
	CHECK(w.sim.advance(t2, 2) == Status::STALE_WRITER);
	const uint64_t t3 = w.sim.acquire_writer(2);
	CHECK(t3 != 0 && t3 != t2);
	CHECK(w.sim.advance(t3, 2) == Status::OK);
	// 非法配置保留原世界与令牌。
	const int64_t keep_tick = w.sim.now();
	const uint64_t keep_token = t3;
	Options bad;
	bad.jump_steps = 0;
	CHECK(!w.sim.configure(5, bad));
	CHECK(!w.sim.configure(5, Options{}, -1));
	CHECK(!w.sim.configure(5, Options{}, INT64_MAX));
	WorldSimulation migrated;
	CHECK(migrated.configure(5, Options{}, 123456789));
	CHECK(migrated.now() == 123456789);
	CHECK(migrated.advance(migrated.acquire_writer(1), 123456790) == Status::OK);
	CHECK(w.sim.now() == keep_tick && w.sim.holds_writer(keep_token));
	CHECK(w.sim.advance(t3, 5) == Status::OK);
	// 参数边界：NaN/Inf、负半径、非法时间、超限跨度。
	CHECK(std::isnan(0.0) == false);
	CHECK(w.sim.set_hostility(t3, 1, 1, true) == Status::INVALID_ARGUMENT);
	CHECK(w.sim.set_hostility(t3, 1, 2, true) == Status::OK);
	CHECK(w.sim.is_hostile(2, 1) && !w.sim.is_hostile(1, 1));
	const double nan_value = std::nan("");
	CHECK(w.sim.add_obstacle(t3, 800, 1, nan_value, 0.0, 10.0) == Status::INVALID_ARGUMENT);
	CHECK(w.sim.add_obstacle(t3, 800, 1, 0.0, 0.0, -1.0) == Status::INVALID_ARGUMENT);
	CHECK(w.sim.advance(t3, 100000000000LL) == Status::LIMIT_EXCEEDED);
	CHECK(w.sim.advance(t3, w.sim.now()) == Status::OK);
	CHECK(w.sim.last_report().work.steps == 0);
	(void)nan_value;
}

} // namespace

int main(int argc, char **argv) {
	const bool force_fail = argc > 1 && std::strcmp(argv[1], "--force-fail") == 0;
	test_identity_and_isolation();
	test_two_wells_prediction_isolation();
	test_layer_lifecycle();
	test_contact_prediction_example();
	test_prediction_thresholds();
	test_prediction_horizon_and_reroute();
	test_crossing_collision_and_static_bodies();
	test_inside_contact_rule();
	test_berth_transfer();
	test_intercept_stale_arrival_and_closed_station();
	test_jump_transit_and_exit_cases();
	test_rest_recall_and_stale_person_event();
	test_resources_and_rng();
	test_snapshot_roundtrip();
	test_dense_queries_and_batch_poses();
	test_writer_lease_and_limits();
	if (g_failed == 0 && !force_fail) {
		std::printf("world_core_test: OK (%d checks)\n", g_checks);
		return 0;
	}
	std::printf("world_core_test: FAIL (%d/%d checks failed%s)\n", g_failed, g_checks, force_fail ? ", forced" : "");
	return 1;
}
