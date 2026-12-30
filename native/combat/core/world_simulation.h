#pragma once

#include <cstdint>
#include <map>
#include <set>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

// 纯 C++17 持久世界核心：不依赖 Godot、不抛异常、不依赖 RTTI。时间单位为 60 Hz 整数步（tick），
// 坐标/速度/射程为游戏空间单位与单位每秒。所有 ID 非零，由调用方分配且在存档间稳定；井 ID 不透明，
// 不要求连续。(x, y) 与速度只在对象所属井或航道内有意义，跨井不共享坐标空间。
namespace world {

using Id = uint64_t;
constexpr Id NO_ID = 0;

// 井运行层；L4 不是井层，而是停靠船/站内人员/跃迁船的对象状态。
enum class Layer : int32_t { L0 = 0, L1 = 1, L2 = 2, L3 = 3 };
enum class LocationKind : int32_t { NONE = 0, BERTH = 1, FLYING = 2, TRANSIT = 3 };
enum class PersonKind : int32_t { NONE = 0, ABOARD = 1, STATION = 2, WELL_ENTITY = 3 };
enum class OrderPhase : int32_t {
	NONE = 0,
	WAIT_UNDOCK = 1,
	TO_GATE = 2,
	DOCKING = 3,
	TRANSIT = 4,
	COMPLETED = 5,
	CANCELLED = 6
};
enum class EventKind : int32_t { PERSON_WAKE = 1, DOCK_ARRIVAL = 2, GATE_ARRIVAL = 3, JUMP_COMPLETE = 4 };
enum class Status : int32_t {
	OK = 0,
	INVALID_ARGUMENT = 1,
	NOT_FOUND = 2,
	DUPLICATE = 3,
	INVALID_STATE = 4,
	STALE_WRITER = 5,
	NO_CAPACITY = 6,
	NO_ROUTE = 7,
	STALE_SNAPSHOT = 8,
	LIMIT_EXCEEDED = 9
};
enum class BlockCode : int32_t {
	NONE = 0,
	NO_PILOT = 1,
	CARGO_NOT_READY = 2,
	STATION_CLOSED = 3,
	NO_BERTH = 4,
	NOT_IN_RANGE = 5,
	NO_ROUTE = 6,
	GATE_MISSING = 7,
	DEST_GONE = 8
};
// 单步通告；字段含义随 kind 变化，见 AGENTS/plan/native_world_api.md。
enum class Notice : int32_t {
	NONE = 0,
	LAYER_CHANGED = 1,
	SHIP_UNDOCKED = 2,
	SHIP_DOCKED = 3,
	JUMP_STARTED = 4,
	JUMP_ARRIVED = 5,
	JUMP_SUSPENDED = 6,
	ORDER_COMPLETED = 7,
	ORDER_CANCELLED = 8,
	ORDER_BLOCKED = 9,
	PERSON_ACTIVITY_ENDED = 10,
	STALE_EVENT_IGNORED = 11,
	CACHE_RELEASED = 12,
	SHIP_DESTROYED = 13
};
enum class TransitionReason : int32_t {
	NONE = 0,
	PLAYER_ARRIVED = 1,
	LAST_PLAYER_LEFT = 2,
	L1_EXPIRED_DANGER = 3,
	L1_EXPIRED_SAFE = 4,
	WAKE_CONTACT = 5,
	WAKE_FORCED = 6,
	SAFE_TIMEOUT = 7
};

constexpr int32_t TICKS_PER_SECOND = 60;

struct Options {
	// 最后一名太空玩家离开后保留原战场（L1）的步数。
	int64_t l1_retain_steps = 1800;
	// L2 连续安全达到该步数后才能转 L3；每次危险都会清零。
	int32_t l2_safe_steps = 600;
	// L3 无人井保持空闲多少步后发出 CACHE_RELEASED，提示可回收场景缓存。
	int64_t idle_cache_steps = 7200;
	// L3 对敌对接触（感知/武器可达）与碰撞分别预测的向前视野。
	int64_t contact_horizon_steps = 600;
	int64_t collision_horizon_steps = 120;
	// 预测唤醒比最早接触时刻提前的步数，给控制器反应和制动留余量；至少 0。
	int32_t wake_lead_steps = 12;
	// 默认跃迁时长；门链接可单独覆盖。
	int64_t jump_steps = 360;
	// 同一目标井每步最多接纳的跃迁抵达舰数，超出的船保持唯一航道记录等待。
	int32_t exit_capacity = 4;
	// 进港接驳半径默认值（站点定义未给定时使用）。
	double dock_radius_default = 80.0;
	// 碰撞预测在船体半径之和外加的安全余量。
	double collision_margin = 0.0;
	// 默认巡航速度与独立航迹/调船命令最小速度。
	double default_cruise_speed = 120.0;
};

struct ShipProfile {
	Id org = 0;
	double cruise_speed = 120.0;
	double sensor_range = 600.0;
	// 保守最大武器可达距离，由调用方按实际配装计算；只用于预警与唤醒。
	double weapon_reach = 0.0;
	double collision_radius = 16.0;
	double shield_max = 0.0;
	double shield = 0.0;
	double shield_regen_per_sec = 0.0;
	int64_t shield_delay_steps = 0;
	double heat_max = 100.0;
	double heat = 0.0;
	double heat_cool_per_sec = 0.0;
	int32_t jump_range_hops = 1;
	bool cargo_ready = true;
};

struct ShipInit {
	Id id = NO_ID;
	Id org = NO_ID;
	LocationKind loc = LocationKind::NONE;
	// BERTH：station 必填，berth=-1 自动选最低空泊位。
	Id station = NO_ID;
	int32_t berth = -1;
	// FLYING：well、坐标与物理速度；井当前为 L3 时据此生成首段开放航迹。
	Id well = NO_ID;
	double x = 0.0;
	double y = 0.0;
	double vx = 0.0;
	double vy = 0.0;
	// TRANSIT：起讫井、门与预计抵达步；depart_tick 仅作记录。
	Id from_well = NO_ID;
	Id to_well = NO_ID;
	Id from_gate = NO_ID;
	Id to_gate = NO_ID;
	int64_t depart_tick = 0;
	int64_t arrive_tick = 0;
	ShipProfile profile;
};

struct StationDef {
	Id id = NO_ID;
	Id well = NO_ID;
	Id org = NO_ID;
	double x = 0.0;
	double y = 0.0;
	double sensor_range = 0.0;
	double weapon_range = 0.0;
	double hull_radius = 40.0;
	double dock_radius = 0.0;
	double exit_offset_x = 0.0;
	double exit_offset_y = 0.0;
	int32_t berth_capacity = 4;
	bool open = true;
};

struct GateDef {
	Id id = NO_ID;
	Id well = NO_ID;
	double x = 0.0;
	double y = 0.0;
	double radius = 100.0;
};

struct GateLinkDef {
	Id gate = NO_ID;
	Id dest_well = NO_ID;
	Id dest_gate = NO_ID;
	// 0 表示沿用 Options::jump_steps。
	int64_t jump_steps = 0;
	// 目的出口失效时的备用出口；两者要么都给，要么都为 0。
	Id fallback_well = NO_ID;
	Id fallback_gate = NO_ID;
};

struct WorkStats {
	int64_t steps = 0;
	int64_t dirty_wells = 0;
	int64_t predictions = 0;
	// 单船航迹变化只重算该船与同井其余船的配对（增量），不重建整井。
	int64_t incremental_predictions = 0;
	int64_t pairs_examined = 0;
	int64_t events_processed = 0;
	int64_t events_stale = 0;
	int64_t layer_changes = 0;
	int64_t wakes = 0;
	int64_t undocks = 0;
	int64_t docks = 0;
	int64_t jumps_started = 0;
	int64_t jump_arrivals = 0;
	int64_t person_wakes = 0;
	int64_t cache_releases = 0;
	int64_t order_blocks = 0;
	// 每步结束时各层井数与在航船步数（真实工作量范围）。
	int64_t well_steps[4] = {0, 0, 0, 0};
	int64_t ship_steps[4] = {0, 0, 0, 0};
};

struct WorldEvent {
	int64_t tick = 0;
	Notice kind = Notice::NONE;
	Id well = NO_ID;
	Id ship = NO_ID;
	Id station = NO_ID;
	Id person = NO_ID;
	Id gate = NO_ID;
	Id other = NO_ID;
	Id order = NO_ID;
	int32_t value = 0;
	int32_t value2 = 0;
	int64_t amount = 0;
};

struct LayerChange {
	Id well = NO_ID;
	int32_t from = 0;
	int32_t to = 0;
	int32_t reason = 0;
};

struct StepReport {
	int64_t from_tick = 0;
	int64_t to_tick = 0;
	WorkStats work;
	std::vector<WorldEvent> events;
	std::vector<LayerChange> layer_changes;
};

// 只读查询结果：值拷贝，不借用内部存储。位置已求值到当前世界步。
struct ShipView {
	Id id = NO_ID;
	Id org = NO_ID;
	LocationKind loc = LocationKind::NONE;
	Id station = NO_ID;
	int32_t berth = -1;
	Id well = NO_ID;
	double x = 0.0;
	double y = 0.0;
	double vx = 0.0;
	double vy = 0.0;
	// 飞行船取所属井的层 0..3；停靠船与跃迁船为 L4 对象，固定为 4。
	int32_t layer = 4;
	Id from_well = NO_ID;
	Id to_well = NO_ID;
	Id from_gate = NO_ID;
	Id to_gate = NO_ID;
	int64_t depart_tick = 0;
	int64_t arrive_tick = 0;
	bool transit_waiting = false;
	bool transit_suspended = false;
	Id pilot = NO_ID;
	Id order_id = NO_ID;
	OrderPhase order_phase = OrderPhase::NONE;
	Id dest_station = NO_ID;
	Id fallback_station = NO_ID;
	Id dest_well = NO_ID;
	Id gate = NO_ID;
	Id task_id = NO_ID;
	BlockCode blocked = BlockCode::NONE;
	int64_t blocked_tick = 0;
	int64_t location_version = 0;
	int64_t order_version = 0;
	int64_t action_seq = 0;
	int64_t trajectory_version = 0;
	bool trajectory_valid = false;
	int64_t trajectory_end_tick = -1;
	int64_t arrival_hold_steps = 0;
	ShipProfile profile;
};

// 批量/稠密只读视图：字段与 ShipView 同源，但去掉 profile 等嵌套结构，供批量绑定与按井名册使用。
struct ShipDense {
	Id id = NO_ID;
	Id org = NO_ID;
	LocationKind loc = LocationKind::NONE;
	Id well = NO_ID;
	Id station = NO_ID;
	int32_t layer = 4;
	double x = 0.0;
	double y = 0.0;
	double vx = 0.0;
	double vy = 0.0;
	OrderPhase order_phase = OrderPhase::NONE;
	Id dest_station = NO_ID;
	Id dest_well = NO_ID;
	Id pilot = NO_ID;
	int64_t arrive_tick = 0;
	int64_t trajectory_end_tick = -1;
	bool trajectory_valid = false;
	// 供物理层名册使用的 profile 标量（ships_dense 不输出这些列）。
	double cruise_speed = 120.0;
	double sensor_range = 600.0;
	double weapon_reach = 0.0;
	double collision_radius = 16.0;
	double shield_max = 0.0;
	double shield = 0.0;
	double heat_max = 100.0;
	double heat = 0.0;
	bool cargo_ready = true;
};

struct PersonView {
	Id id = NO_ID;
	PersonKind kind = PersonKind::NONE;
	Id ship = NO_ID;
	Id station = NO_ID;
	int32_t room = 0;
	Id well = NO_ID;
	double x = 0.0;
	double y = 0.0;
	bool resolved = false;
	bool busy = false;
	int64_t busy_until_tick = 0;
	int64_t location_version = 0;
	int64_t activity_version = 0;
};

struct WellView {
	Id id = NO_ID;
	int32_t layer = 3;
	int32_t ship_count = 0;
	int32_t player_count = 0;
	int32_t safe_steps = 0;
	bool dangerous = false;
	bool forced_wake = false;
	int64_t predicted_wake_tick = -1;
	int32_t wake_kind = 0;
	Id wake_a = NO_ID;
	Id wake_b = NO_ID;
	int64_t left_at_tick = -1;
	int64_t idle_since_tick = -1;
	bool cache_evicted = false;
	int64_t run_version = 0;
	int64_t layer_generation = 0;
	int64_t last_change_tick = 0;
};

struct StationView {
	Id id = NO_ID;
	Id well = NO_ID;
	Id org = NO_ID;
	double x = 0.0;
	double y = 0.0;
	int32_t berth_capacity = 0;
	int32_t berth_used = 0;
	bool open = true;
};

// 内部持久记录；公开给同一核心的分文件实现（预测/快照），不跨扩展 ABI。
struct Order {
	Id id = NO_ID;
	OrderPhase phase = OrderPhase::NONE;
	Id dest_station = NO_ID;
	Id fallback_station = NO_ID;
	Id dest_well = NO_ID;
	Id gate = NO_ID;
	Id task_id = NO_ID;
	BlockCode blocked = BlockCode::NONE;
	int64_t blocked_tick = 0;
	Id blocked_id = NO_ID;
};

struct Ship {
	Id id = NO_ID;
	Id org = NO_ID;
	LocationKind loc = LocationKind::NONE;
	Id station = NO_ID;
	int32_t berth = -1;
	Id well = NO_ID;
	double x = 0.0;
	double y = 0.0;
	double vx = 0.0;
	double vy = 0.0;
	Id from_well = NO_ID;
	Id to_well = NO_ID;
	Id from_gate = NO_ID;
	Id to_gate = NO_ID;
	Id fallback_well = NO_ID;
	Id fallback_gate = NO_ID;
	int64_t depart_tick = 0;
	int64_t arrive_tick = 0;
	int64_t transit_serial = 0;
	bool transit_waiting = false;
	bool transit_suspended = false;
	int64_t arrival_hold_steps = 0;
	Id pilot = NO_ID;
	bool cargo_ready = true;
	double cruise_speed = 120.0;
	double sensor_range = 600.0;
	double weapon_reach = 0.0;
	double collision_radius = 16.0;
	double shield_max = 0.0;
	double shield = 0.0;
	double shield_regen_per_sec = 0.0;
	int64_t shield_delay_steps = 0;
	int64_t last_damage_tick = -1;
	double heat_max = 100.0;
	double heat = 0.0;
	double heat_cool_per_sec = 0.0;
	int32_t jump_range_hops = 1;
	int64_t resource_tick = 0;
	// 航迹只在 FLYING 且所属井为 L3 时有效；位置 = 锚点 + 速度 × 经过时间，截断到 end_tick。
	bool traj_valid = false;
	int64_t traj_version = 0;
	int64_t traj_start_tick = 0;
	double traj_x = 0.0;
	double traj_y = 0.0;
	double traj_vx = 0.0;
	double traj_vy = 0.0;
	int64_t traj_end_tick = -1;
	int64_t location_version = 0;
	int64_t order_version = 0;
	int64_t action_seq = 0;
	Order order;
};

struct Person {
	Id id = NO_ID;
	PersonKind kind = PersonKind::NONE;
	Id ship = NO_ID;
	Id station = NO_ID;
	int32_t room = 0;
	Id well = NO_ID;
	double x = 0.0;
	double y = 0.0;
	bool busy = false;
	int64_t busy_until_tick = 0;
	int64_t location_version = 0;
	int64_t activity_version = 0;
};

struct Station {
	Id id = NO_ID;
	Id well = NO_ID;
	Id org = NO_ID;
	double x = 0.0;
	double y = 0.0;
	double sensor_range = 0.0;
	double weapon_range = 0.0;
	double hull_radius = 40.0;
	double dock_radius = 80.0;
	double exit_offset_x = 0.0;
	double exit_offset_y = 0.0;
	int32_t berth_capacity = 4;
	std::vector<Id> berths;
	bool open = true;
};

struct Gate {
	Id id = NO_ID;
	Id well = NO_ID;
	double x = 0.0;
	double y = 0.0;
	double radius = 100.0;
};

struct GateLink {
	Id id = NO_ID;
	Id gate = NO_ID;
	Id dest_well = NO_ID;
	Id dest_gate = NO_ID;
	int64_t jump_steps = 0;
	Id fallback_well = NO_ID;
	Id fallback_gate = NO_ID;
};

struct Obstacle {
	Id id = NO_ID;
	Id well = NO_ID;
	double x = 0.0;
	double y = 0.0;
	double radius = 10.0;
};

// L3 预测用的单船快照视图（内部预测/缓存共用，不序列化）。
struct PredictShip {
	Id id = NO_ID;
	Id org = NO_ID;
	double px = 0.0;
	double py = 0.0;
	double vx = 0.0;
	double vy = 0.0;
	// 当前分段剩余秒数；开放航迹为 +inf。分段结束后船停在端点，速度视为 0。
	double t_end = 0.0;
	double collision_radius = 0.0;
	double sensor_range = 0.0;
	double weapon_reach = 0.0;
	// 预测视野内该船最大可能位移上界（航迹分段截断到视野）。
	double travel_collision = 0.0;
	double travel_contact = 0.0;
	int64_t version = 0;
};

// L3 预警候选：按 (due, kind, a, b) 最小堆保存；船航迹/位置变化后旧候选按版本惰性丢弃。
struct WakeCandidate {
	int64_t due = 0;
	int32_t kind = 0;
	Id a = NO_ID;
	Id b = NO_ID;
	int64_t version_a = 0;
	int64_t version_b = 0;
};

struct Well {
	Id id = NO_ID;
	Layer layer = Layer::L3;
	std::vector<Id> ships;
	std::vector<Id> station_ids;
	std::vector<Id> obstacle_ids;
	std::vector<WakeCandidate> wake_heap;
	std::vector<Id> players;
	int64_t left_at_tick = -1;
	int64_t idle_since_tick = -1;
	bool cache_evicted = false;
	int32_t safe_steps = 600;
	bool danger = false;
	bool forced_wake = false;
	bool dirty = true;
	int64_t run_version = 0;
	int64_t layer_generation = 0;
	int64_t last_change_tick = 0;
	// L3 最早接触预警：kind 1/2 为船-船（a/b 都是船），3/4 为船-站，5 为船-障碍。
	int64_t predicted_due_tick = -1;
	int32_t wake_kind = 0;
	Id wake_a = NO_ID;
	Id wake_b = NO_ID;
	int64_t wake_version_a = 0;
	int64_t wake_version_b = 0;
	// 预测加速缓存（不序列化）：按世界步缓存的同井船预测视图与碰撞/接触网格，供单船改道查询近邻。
	bool pred_cache_valid = false;
	int64_t pred_cache_tick = -1;
	double pred_cache_cell_collision = 0.0;
	double pred_cache_cell_contact = 0.0;
	double pred_cache_max_collision = 0.0;
	double pred_cache_max_travel_collision = 0.0;
	double pred_cache_max_travel_contact = 0.0;
	double pred_cache_max_ship_reach = 0.0;
	std::vector<Id> pred_cache_hostile_orgs;
	std::vector<char> pred_cache_contact;
	std::vector<PredictShip> pred_cache_ships;
	std::map<std::pair<int64_t, int64_t>, std::vector<size_t>> pred_cache_collision_grid;
	std::map<std::pair<int64_t, int64_t>, std::vector<size_t>> pred_cache_contact_grid;
};

struct PendingEvent {
	Id id = NO_ID;
	int64_t due_tick = 0;
	EventKind kind = EventKind::PERSON_WAKE;
	Id ship = NO_ID;
	Id person = NO_ID;
	Id station = NO_ID;
	Id gate = NO_ID;
	Id well = NO_ID;
	Id order = NO_ID;
	int64_t order_version = 0;
	int64_t action_seq = 0;
	int64_t location_version = 0;
	int64_t trajectory_version = 0;
	int64_t aux = 0;
};

class WorldSimulation {
public:
	WorldSimulation() = default;
	WorldSimulation(const WorldSimulation &) = delete;
	WorldSimulation &operator=(const WorldSimulation &) = delete;
	WorldSimulation(WorldSimulation &&) noexcept = default;
	WorldSimulation &operator=(WorldSimulation &&) noexcept = default;

	// 配置会清空全部世界状态并递增写权纪元；令牌须重新获取。options 非法时返回 false 且保持原状态不变。
	bool configure(Id seed, const Options &options = Options(), int64_t initial_tick = 0);
	const Options &options() const {
		return _options;
	}

	// 单一写权：同一时刻只允许一个写者持有令牌；同一 writer 重复获取返回原令牌。
	uint64_t acquire_writer(Id writer_id);
	bool release_writer(uint64_t token);
	bool holds_writer(uint64_t token) const {
		return token != 0 && token == _writer_token;
	}
	Status advance(uint64_t token, int64_t target_tick);
	// 推进到 target_tick 后取本步通告与工作量；下一次 advance 会清空。
	const StepReport &last_report() const {
		return _report;
	}
	int64_t now() const {
		return _now;
	}
	Status last_status() const {
		return _last_status;
	}
	const char *last_error() const {
		return _last_error;
	}

	// 注册类接口需要写权令牌。
	Status add_well(uint64_t token, Id well);
	Status add_station(uint64_t token, const StationDef &def);
	Status set_station_open(uint64_t token, Id station, bool open);
	Status add_gate(uint64_t token, const GateDef &def);
	Status add_gate_link(uint64_t token, const GateLinkDef &def);
	// 移除星门及其全部出发/到达链接；正在跃迁的船抵达时按备用出口处理或挂起。
	Status remove_gate(uint64_t token, Id gate);
	Status add_obstacle(uint64_t token, Id obstacle, Id well, double x, double y, double radius);
	Status register_ship(uint64_t token, const ShipInit &init);
	Status update_ship_profile(uint64_t token, Id ship, const ShipProfile &profile);
	Status destroy_ship(uint64_t token, Id ship);

	Status register_person(uint64_t token, Id person);
	Status place_person_aboard(uint64_t token, Id person, Id ship, bool as_pilot);
	Status place_person_station(uint64_t token, Id person, Id station, int32_t room, int64_t busy_until_tick);
	Status place_person_well(uint64_t token, Id person, Id well, double x, double y);
	Status person_go_rest(uint64_t token, Id person, Id station, int32_t room, int64_t until_tick);
	Status recall_person(uint64_t token, Id person, Id ship, bool as_pilot);

	Status set_space_player(uint64_t token, Id well, Id player_id, bool present);
	Status set_hostility(uint64_t token, Id org_a, Id org_b, bool hostile);
	Status set_well_danger(uint64_t token, Id well, bool danger);
	Status set_trajectory(uint64_t token, Id ship, double vx, double vy, int64_t end_tick);
	Status set_trajectory_to(uint64_t token, Id ship, double x, double y, double speed);
	Status set_ship_pose(uint64_t token, Id ship, double x, double y, double vx, double vy);
	// 批量物理姿态写回：先全量校验（令牌、存在、FLYING、井层非 L3、有限值），全部通过后一次提交；失败不留下半更新。
	Status set_ship_poses_batch(uint64_t token, const Id *ids, const double *xs, const double *ys, const double *vxs,
								const double *vys, size_t count);
	Status apply_ship_damage(uint64_t token, Id ship, double shield_damage, double heat_gain);
	// 按船 ID 与用途隔离的持久随机流；只有此调用消耗随机数，查询/快照/切换视角不消耗。
	Status next_random(uint64_t token, Id ship, uint32_t purpose, double &out);

	Status order_move_to_station(uint64_t token, Id ship, Id station, Id task_id, Id fallback_station);
	Status order_undock(uint64_t token, Id ship, Id task_id);
	Status order_dock(uint64_t token, Id ship, Id station, Id task_id, Id fallback_station);
	Status cancel_order(uint64_t token, Id ship);
	// 目的出口失效且无备用出口而挂起的跃迁船，由外部指定新出口后继续抵达流程。
	Status resolve_transit(uint64_t token, Id ship, Id well, Id gate);

	// 只读查询：不唤醒、不推进、不消耗随机数。
	bool get_ship(Id ship, ShipView &out) const;
	// 稠密只读：单船/按井在航名册（max_layer=3 包含 L3；max_layer<=2 仅物理层名册，井为 L3 时为空）。
	bool get_ship_dense(Id ship, ShipDense &out) const;
	bool get_well_ships_dense(Id well, int32_t max_layer, std::vector<ShipDense> &out) const;
	// 在航舰船实际所在井 → 组织（well, org）去重对，按井/组织排序，供敌对接触签名增量使用。
	void active_well_org_pairs(std::vector<std::pair<Id, Id>> &out) const;
	bool get_person(Id person, PersonView &out) const;
	bool get_well(Id well, WellView &out) const;
	bool get_station(Id station, StationView &out) const;
	bool is_hostile(Id org_a, Id org_b) const;
	// 仅供同步读取；修改关系或恢复世界后不得继续借用。
	const std::set<std::pair<Id, Id>> &hostile_pairs() const {
		return _hostile_pairs;
	}
	int64_t pending_event_count() const {
		return static_cast<int64_t>(_events.size());
	}

	// 快照：确定性纯文本（版本头 + 校验和），包含全部世界状态、待处理事件、随机流与选项。
	// save_text 先把资源惰性推进到当前步；load_text 校验失败时保留当前世界不变。恢复会递增写权纪元。
	bool save_text(std::string &out);
	bool load_text(const std::string &text);

private:
	friend struct WorldSnapshotAccess;

	struct Position {
		double x = 0.0;
		double y = 0.0;
	};
	struct Velocity {
		double x = 0.0;
		double y = 0.0;
	};

	// world_simulation.cpp：基础、注册、安置、命令与调度。
	Status ok() const;
	Status fail(Status status, const char *error) const;
	void clear_world();
	bool validate_options(const Options &opt, const char *&error) const;
	Ship *find_ship(Id id);
	const Ship *find_ship(Id id) const;
	Person *find_person(Id id);
	const Person *find_person(Id id) const;
	Station *find_station(Id id);
	const Station *find_station(Id id) const;
	Gate *find_gate(Id id);
	const Gate *find_gate(Id id) const;
	Well *find_well(Id id);
	const Well *find_well(Id id) const;
	Obstacle *find_obstacle(Id id);
	const Obstacle *find_obstacle(Id id) const;
	void rebuild_indices();
	GateLink *find_link(Id gate, Id dest_well);
	const GateLink *find_link(Id gate, Id dest_well) const;
	void advance_ship_resources(Ship &ship, int64_t tick) const;
	Position ship_position_at(const Ship &ship, int64_t tick) const;
	Ship *ship_for_write(uint64_t token, Id ship_id);
	Status check_trajectory(const Ship &ship) const;
	static void store_trajectory(Ship &ship, int64_t tick, Position anchor, Velocity velocity, int64_t due);
	template <typename View> void sample_ship(const Ship &ship, View &out) const;
	void add_event(PendingEvent ev);
	void emit(WorldEvent ev);
	void emit_blocked(Ship &ship, BlockCode code, Id id, int64_t tick);
	void emit_order_completed(Ship &ship, Id station, int64_t tick);
	void purge_ship_order_events(Id ship);
	void set_berth(Ship &ship, Station &station, int32_t berth, int64_t tick);
	void remove_from_well(Ship &ship, Well &well, int64_t tick);
	void insert_into_well(Ship &ship, Well &well);
	Status install_order(Ship &ship, OrderPhase phase, Id station, Id fallback, Id task_id, int64_t tick);
	void plan_route(Ship &ship, Well &well, int64_t tick);
	void step_world();
	void process_events(int64_t tick);
	bool process_person_wake(const PendingEvent &ev, int64_t tick);
	bool process_dock_arrival(const PendingEvent &ev, int64_t tick);
	bool process_gate_arrival(const PendingEvent &ev, int64_t tick);
	bool process_jump_complete(const PendingEvent &ev, int64_t tick);
	void process_undock(int64_t tick);
	void process_dock_waiting(int64_t tick);
	void process_arrival_waiting(int64_t tick);
	void process_wells(int64_t tick);
	void process_physical_orders(int64_t tick);
	bool try_undock(Ship &ship, int64_t tick);
	bool try_dock(Ship &ship, int64_t tick, bool from_arrival);
	bool try_gate(Ship &ship, int64_t tick);
	bool begin_jump(Ship &ship, Well &well, Gate &gate, const GateLink &link, int64_t tick);
	bool complete_arrival(Ship &ship, int64_t tick);
	bool divert_or_block(Ship &ship, BlockCode code, Id id, int64_t tick);
	void switch_layer(Well &well, Layer target, TransitionReason reason, int64_t tick);
	void restore_well_to_physical(Well &well, int64_t tick);
	void export_well_to_trajectory(Well &well, int64_t tick);
	void recalc_safe_and_layer(Well &well, int64_t tick);
	void update_arrival_hold(int64_t tick);

	// world_prediction.cpp：L3 航迹接触/碰撞预警。
	PredictShip make_predict_ship(const Ship &ship, int64_t tick, double collision_horizon,
								  double contact_horizon) const;
	void invalidate_prediction_cache(Well &well);
	void ensure_prediction_cache(Well &well, int64_t tick);
	bool update_prediction_cache_ship(Well &well, const PredictShip &entry, int64_t tick);
	void recompute_predictions(Well &well, int64_t tick);
	// tick<0 时按当前世界步（外部命令在 advance 之前调用）；advance 内部提交请显式传入本步 tick。
	void on_ship_changed(Ship &ship, int64_t tick = -1);
	void refresh_prediction(Well &well);
	void invalidate_predictions(Well &well);
	void mark_all_l3_dirty();

	// world_snapshot.cpp：确定性文本序列化、解析与一致性校验。
	bool parse_text(const std::string &text, WorldSimulation &dst, std::string &error) const;
	bool validate_state(std::string &error) const;

	Options _options;
	Id _seed = 0;
	int64_t _now = 0;
	uint64_t _epoch = 1;
	uint64_t _writer_token = 0;
	Id _writer_id = NO_ID;
	Id _next_order_id = 1;
	Id _next_event_id = 1;
	int64_t _next_transit_serial = 1;
	mutable Status _last_status = Status::OK;
	mutable const char *_last_error = "ok";

	std::map<Id, Well> _wells;
	std::map<Id, Station> _stations;
	std::map<Id, Gate> _gates;
	std::map<Id, GateLink> _gate_links;
	std::map<Id, Obstacle> _obstacles;
	std::map<Id, Ship> _ships;
	std::map<Id, Person> _persons;
	// 非拥有索引：指向 std::map 中稳定节点，热路径（物理写回/预测/事件）避免 O(log n) 树查找。
	std::unordered_map<Id, Ship *> _ship_index;
	std::unordered_map<Id, Well *> _well_index;
	std::unordered_map<Id, Station *> _station_index;
	std::unordered_map<Id, Obstacle *> _obstacle_index;
	std::set<Id> _retired_ships;
	std::set<std::pair<Id, Id>> _hostile_pairs;
	std::vector<PendingEvent> _events;
	std::set<Id> _undock_waiting;
	std::set<Id> _dock_waiting;
	std::set<Id> _arrival_waiting;
	std::map<std::pair<Id, uint32_t>, uint64_t> _rng_states;
	std::map<Id, int32_t> _arrivals_this_step;

	StepReport _report;
	// 两次 advance 之间由外部命令（改航迹/登记）触发的增量预测工作量，并入下一次报告。
	WorkStats _pending_work;
	bool _in_step = false;
};

} // namespace world
