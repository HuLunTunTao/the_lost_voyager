#include "godot/npc/npc_runtime.h"
#include "godot/shared/interface_names.h"
#include <algorithm>
#include <cmath>
#include <godot_cpp/classes/scene_tree.hpp>
#include <godot_cpp/core/class_db.hpp>
using namespace godot;
using namespace npc;
using Impl = NpcController::Impl;
constexpr double TARGET_SCAN_SECONDS = 0.75;
constexpr double TARGET_LOCK_SECONDS = 2.0;
constexpr double TARGET_SWITCH_BAN_SECONDS = 2.0;
constexpr double TARGET_CLOSER_PIXELS = 120.0;
constexpr double TARGET_CLOSER_RATIO = 0.72;

static Object *live_hostile(uint64_t handle, int64_t team) {
	Object *target = live(resolve(handle));
	return target && integer(target, symbols().team_id) != team ? target : nullptr;
}
static bool is_known_state(const String &state) {
	return state == "Idle" || state == "Attack" || state == "Flee" || state == "Guard" || state == "Return" ||
		   state == "Travel";
}
void Impl::Profile::read(Object *o) {
	_personality = integer(o, symbols().personality);
	_style = integer(o, symbols().attack_style);
	_duty = integer(o, symbols().duty);
	_engage = number(o, symbols().engage_radius, 900);
	_leash = number(o, symbols().leash_radius, 400);
	_arena = Vector3(o->get(symbols().arena_radii));
	_flee = number(o, symbols().flee_hp_ratio, .15);
	_exit_hp = number(o, symbols().flee_exit_hp_ratio, .5);
	_safe_seconds = number(o, symbols().flee_safe_seconds, 4);
	_low_cooling_ratio = number(o, symbols().low_cooling_ratio, .2);
	_max_speed = number(o, symbols().max_speed, 350);
	_bold = number(o, symbols().bold_range_multiplier, .65);
	_minimum = number(o, symbols().minimum_safe_range, 80);
	_noise = number(o, symbols().aim_noise_deg, 3);
	_hz = number(o, symbols().decision_hz, 6);
	_guard = number(o, symbols().guard_offset, 90);
}
bool Impl::Profile::valid() const {
	if (_arena != Vector3() &&
		(!_arena.is_finite() || _arena.x <= 0 || _arena.x > _arena.y || _arena.y >= _arena.z))
		return false;
	if (_personality < 0 || _personality > 3 || _style < 0 || _style > 1 || _duty < 0 || _duty > 1)
		return false;
	for (double value : {_engage, _leash, _flee, _exit_hp, _safe_seconds, _low_cooling_ratio, _max_speed, _bold,
						 _minimum, _noise, _hz, _guard})
		if (!std::isfinite(value))
			return false;
	return true;
}
Impl::Mode Impl::parse(const String &n) {
	if (n == "Attack")
		return Mode::ATTACK;
	if (n == "Flee")
		return Mode::FLEE;
	if (n == "Guard")
		return Mode::GUARD;
	if (n == "Return")
		return Mode::RETURN;
	if (n == "Travel")
		return Mode::TRAVEL;
	return Mode::IDLE;
}
String Impl::name(Mode mode) {
	switch (mode) {
	case Mode::ATTACK:
		return "Attack";
	case Mode::FLEE:
		return "Flee";
	case Mode::GUARD:
		return "Guard";
	case Mode::RETURN:
		return "Return";
	case Mode::TRAVEL:
		return "Travel";
	default:
		return "Idle";
	}
}
void Impl::transition(Mode next) {
	if (next == _state)
		return;
	_previous = _state;
	_state = next;
	if (_state == Mode::FLEE)
		_safe_elapsed = 0;
}
Object *Impl::guard(Object *context) {
	Variant value = context->get(symbols().guard_target);
	Object *g = validated_object(value);
	if (!g || !Object::cast_to<Node2D>(g)) {
		if (value.get_type() != Variant::NIL)
			context->set(symbols().guard_target, Variant());
		return nullptr;
	}
	if (kind(g, symbols().type_ship) && boolean(g, symbols().is_dead)) {
		context->set(symbols().guard_target, Variant());
		return nullptr;
	}
	if (kind(g, symbols().type_combatant) && !live(g))
		return nullptr;
	return Object::cast_to<Node2D>(g);
}
void Impl::select_target(Object *current, Object *candidate, Vector2 origin) {
	const uint64_t candidate_id = id(candidate);
	const uint64_t current_id = id(current);
	const bool current_damageable = current && !boolean(current, symbols().invincible);
	const bool candidate_damageable = candidate && !boolean(candidate, symbols().invincible);
	const double current_distance = origin.distance_to(position(current));
	const double candidate_distance = origin.distance_to(position(candidate));
	const bool banned = candidate_id == _switch_ban_target && _switch_ban_left > 0.0;
	const bool challenger = current_damageable && candidate_damageable && candidate_id != current_id && !banned &&
							candidate_distance + TARGET_CLOSER_PIXELS <= current_distance &&
							candidate_distance < current_distance * TARGET_CLOSER_RATIO;
	const bool confirmed = challenger && _pending_target == candidate_id;
	// 本轮扫描无有效挑战时清掉上一轮记录，两轮必须相邻。
	_pending_target = challenger ? candidate_id : 0;
	if (current_damageable && (!confirmed || _target_lock_left > 0.0))
		return;
	if (candidate_id != _target) {
		_target = candidate_id;
		_target_lock_left = candidate_damageable ? TARGET_LOCK_SECONDS : 0.0;
		_pending_target = 0;
		if (current_damageable) {
			_switch_ban_target = current_id;
			_switch_ban_left = TARGET_SWITCH_BAN_SECONDS;
		}
	}
}

// NOLINTNEXTLINE(bugprone-easily-swappable-parameters) 船体与 NpcPilot 上下文按位置传递是既有调用契约
void Impl::perceive(Object *ship, Object *context) {
	auto *node = Object::cast_to<Node>(ship);
	if (!node || !node->is_inside_tree()) {
		_target = 0;
		_threat = 0;
		_pending_target = 0;
		_nearest = INFINITY;
		return;
	}
	const int64_t team = integer(ship, symbols().team_id);
	const Vector2 ship_pos = position(ship);
	Object *current = live_hostile(_target, team);
	const bool scan = !_built || _perception_cooldown <= 0.0 || (!current && _target != 0);
	if (!scan) {
		Object *threat = _threat == _target ? current : live_hostile(_threat, team);
		const double locked_distance = current ? ship_pos.distance_to(position(current)) : INFINITY;
		_nearest = threat ? std::min<double>(locked_distance, ship_pos.distance_to(position(threat))) : locked_distance;
		return;
	}
	// 首次立即感知。只给第二次扫描加随机相位，错开同批出生的 NPC。
	_perception_cooldown = TARGET_SCAN_SECONDS + (_built ? 0.0 : _perception_cooldown);
	_built = true;
	const uint64_t ship_id = id(ship);
	ObjectValue r = roster(ship);
	Object *g = guard(context);
	const uint64_t guard_id = id(g);
	const Vector2 origin = _profile._duty == 1 && g ? position(g) : ship_pos;
	uint64_t nearest_id = 0, fallback_ship_id = 0;
	Array allies;
	double nearest_distance = INFINITY, fallback_ship_distance = INFINITY;
	if (r) {
		nearest_id = id(live(r->call(symbols().nearest_hostile_combatant, origin, team, ship)));
		Object *nearest = resolve(nearest_id);
		if (nearest && boolean(nearest, symbols().invincible) && r) {
			const double radius = std::max(_profile.effective() * 1.35, 1200.0);
			if (r->has_method(symbols().nearest_hostile_ship))
				fallback_ship_id = id(live(r->call(symbols().nearest_hostile_ship, origin, team, radius)));
		}
	} else {
		Array list = node->get_tree()->get_nodes_in_group(symbols().combatant);
		const double radius = std::max(_profile.effective() * 1.35, 1200.0);
		for (int64_t i = 0; i < list.size(); ++i) {
			Object *o = live(list[i]);
			if (!o || o == ship)
				continue;
			const bool is_ship = kind(o, symbols().type_ship);
			if (integer(o, symbols().team_id) == team) {
				if (is_ship)
					allies.append(o);
				continue;
			}
			const double distance = position(o).distance_squared_to(origin);
			if (distance < nearest_distance) {
				nearest_distance = distance;
				nearest_id = id(o);
			}
			if (is_ship && !boolean(o, symbols().invincible) && distance <= radius * radius &&
				distance < fallback_ship_distance) {
				fallback_ship_distance = distance;
				fallback_ship_id = id(o);
			}
		}
	}
	if (resolve(ship_id) != ship)
		return;
	current = live_hostile(_target, team);
	Object *nearest = live_hostile(nearest_id, team);
	Object *fallback_ship = live_hostile(fallback_ship_id, team);
	Object *candidate = nearest;
	if (nearest && boolean(nearest, symbols().invincible) && fallback_ship &&
		!boolean(fallback_ship, symbols().invincible) &&
		((current && !boolean(current, symbols().invincible)) ||
		 origin.distance_to(position(fallback_ship)) < origin.distance_to(position(nearest)) * 2.5 + 300.0))
		candidate = fallback_ship;
	select_target(current, candidate, origin);
	Object *target = resolve(_target);
	if (target) {
		_last_pos = position(target);
		_last_valid = true;
	}
	// 选敌粘性不能遮住更近的威胁。两次扫描间继续跟踪已知威胁的位置。
	_threat = id(nearest);
	Object *threat = nearest;
	if (target &&
		(!threat || ship_pos.distance_squared_to(position(target)) < ship_pos.distance_squared_to(position(threat))))
		threat = target;
	_nearest = threat ? ship_pos.distance_to(position(threat)) : INFINITY;
	Vector2 flee;
	if (threat) {
		Vector2 offset = ship_pos - position(threat);
		double d = offset.length_squared();
		// 逃离方向是各无量纲权重的方向和；除以长度平方会得到 1/px 的量，使威胁项远弱于盟友和归位项。
		flee += d < 1 ? Vector2(1, 0) : offset.normalized();
	}
	if (r) {
		Dictionary teams = r->get(symbols().ships_by_team);
		allies = teams.get(integer(ship, symbols().team_id), Array());
	}
	for (int64_t i = 0; i < allies.size(); ++i) {
		Object *o = live(allies[i]);
		if (!kind(o, symbols().type_ship) || o == ship)
			continue;
		Vector2 to = position(o) - position(ship);
		if (to.length_squared() > 1)
			flee += to.normalized() * .2;
	}
	if (_home != position(ship)) {
		Vector2 to = _home - position(ship);
		if (to.length_squared() > 1)
			flee += to.normalized() * .35;
	}
	_flee_direction = flee.length_squared() < .0001 ? -facing(ship) : flee.normalized();
	// threat_near_protectee 是可观察感知字段；保持原查询的 pending 推进时序。
	g = resolve(guard_id);
	if (g && r)
		r->call(symbols().nearest_hostile_combatant, position(g), integer(ship, symbols().team_id), ship);
}
void Impl::tick_state(Object *ship, Object *context, double decision_dt) {
	if (_profile._arena.z > 0) {
		const double radius = position(ship).length();
		if (radius > _profile._arena.z || (_state == Mode::RETURN && radius > _profile._arena.x)) {
			transition(Mode::RETURN);
			return;
		}
		if (_state == Mode::RETURN)
			transition(Mode::IDLE);
	}
	double hp = number(ship, symbols().hp_max) > 0 ? number(ship, symbols().hp) / number(ship, symbols().hp_max) : 1;
	Object *g = guard(context);
	ObjectValue formation = node_property(context, symbols().formation),
				escort = node_property(context, symbols().escort);
	Object *t = live(resolve(_target));
	_target = id(t);
	bool engageable = t && position(ship).distance_to(position(t)) <= _profile.effective();
	switch (_state) {
	case Mode::IDLE:
		if ((escort && g) || (g && _profile._duty == 1))
			transition(Mode::GUARD);
		else if (hp < _profile._flee && _nearest < INFINITY)
			transition(Mode::FLEE);
		else if (formation && !bool(formation->call(symbols().is_arrived)))
			transition(Mode::TRAVEL);
		else if (engageable)
			transition(Mode::ATTACK);
		break;
	case Mode::ATTACK:
		if (hp < _profile._flee)
			transition(Mode::FLEE);
		else if (g && _profile._duty == 1)
			transition(Mode::GUARD);
		else if (_profile._arena.z == 0 && _profile._personality == 2 &&
				 position(ship).distance_to(_home) > _profile._leash)
			transition(Mode::RETURN);
		else if (!t) {
			if (_last_valid) {
				if (position(ship).distance_to(_last_pos) <= 48) {
					_last_valid = false;
					transition(Mode::IDLE);
				}
			} else
				transition(Mode::IDLE);
		}
		break;
	case Mode::FLEE:
		if (_nearest > std::max(_profile.effective() * .75, 200.0))
			_safe_elapsed += decision_dt;
		else
			_safe_elapsed = 0;
		if (hp >= _profile._exit_hp || _safe_elapsed >= _profile._safe_seconds)
			transition(hp < _profile._flee || _previous == Mode::FLEE ? Mode::IDLE : _previous);
		break;
	case Mode::GUARD:
		if (hp < _profile._flee)
			transition(Mode::FLEE);
		else if (!g)
			transition(engageable ? Mode::ATTACK : Mode::IDLE);
		break;
	case Mode::RETURN:
		if (hp < _profile._flee)
			transition(Mode::FLEE);
		else if (position(ship).distance_to(_home) <= 48)
			transition(Mode::IDLE);
		break;
	case Mode::TRAVEL:
		if (hp < _profile._flee && _nearest < INFINITY)
			transition(Mode::FLEE);
		else if (!formation)
			transition(Mode::IDLE);
		else {
			bool arrived = formation->call(symbols().is_arrived);
			if (!formation || (arrived && position(ship).distance_to(Vector2(formation->call(
											  "slot_position", integer(context, symbols().formation_slot)))) <= 56))
				transition(Mode::IDLE);
		}
		break;
	}
}
// NOLINTNEXTLINE(bugprone-easily-swappable-parameters) 船体与 NpcPilot 上下文按位置传递是既有调用契约
void Impl::fill_intent(Object *ship, Object *context) {
	_intent._mode = _state;
	_intent._fire = _intent._target != 0;
	_intent._thrust = !_low_cooling;
	Vector2 pos = position(ship);
	if (_state == Mode::IDLE) {
		_intent._goal = pos;
		_intent._fire = false;
		_intent._thrust = false;
		return;
	}
	if (_state == Mode::TRAVEL) {
		travel_intent(context, pos);
		return;
	}
	if (_state == Mode::RETURN) {
		_intent._grid = id(nav_grid(ship));
		_intent._goal = _profile._arena.z > 0 ? Vector2() : _home;
		return;
	}
	if (_state == Mode::FLEE) {
		_intent._fire = true;
		_intent._thrust = true;
		Vector2 dir = _flee_direction;
		if (dir.length_squared() < .0001)
			dir = -facing(ship);
		_intent._goal = pos + dir.normalized() * 420;
		ObjectValue grid = nav_grid(ship);
		_intent._grid = id(grid);
		if (grid && grid->has_method(symbols().find_path) && grid->has_method(symbols().has_line_of_sight) &&
			!bool(grid->call(symbols().has_line_of_sight, pos, _intent._goal)) && grid) {
			PackedVector2Array path = grid->call(symbols().find_path, pos, _intent._goal, false);
			if (path.size() >= 2)
				_intent._goal = path[1];
		}
		return;
	}
	if (_state == Mode::ATTACK) {
		attack_intent(ship, pos);
		return;
	}
	guard_intent(ship, pos, context);
}
void Impl::travel_intent(Object *context, Vector2 pos) {
	_intent._fire = false;
	ObjectValue formation = node_property(context, symbols().formation);
	if (!formation) {
		node_property(context, symbols().formation);
		_intent._goal = pos;
		return;
	}
	Vector2 slot = formation->call(symbols().slot_position, integer(context, symbols().formation_slot));
	if (!formation) {
		node_property(context, symbols().formation);
		_intent._goal = pos;
		_intent._thrust = false;
		return;
	}
	_intent._ff = formation->get(symbols().anchor_velocity);
	ObjectValue grid = object(formation, symbols().nav_grid);
	_intent._grid = id(grid);
	if (grid && grid->has_method(symbols().has_line_of_sight) &&
		!bool(grid->call(symbols().has_line_of_sight, pos, slot)) && grid) {
		PackedVector2Array path = grid->call(symbols().find_path, pos, slot, false);
		if (path.size() >= 2)
			slot = path[1];
	}
	_intent._goal = slot + _intent._ff * .12;
}
void Impl::attack_intent(Object *ship, Vector2 pos) {
	ObjectValue grid = nav_grid(ship);
	Object *t = live(resolve(_intent._target));
	_intent._grid = id(grid);
	_intent._target = id(t);
	if (!t) {
		_intent._fire = false;
		_intent._goal = _last_valid ? _last_pos : pos;
		if (!_last_valid)
			_intent._thrust = false;
		return;
	}
	Object *host = host_building(t);
	Vector2 away = pos - position(host ? host : t);
	double range = _intent._range;
	if (host) {
		range += extent(host);
		if (away.length_squared() < 1)
			away = position(t) - position(host);
		if (away.length_squared() < .0001)
			away = facing(ship);
		if (away.length_squared() < .0001)
			away = Vector2(1, 0);
	} else if (away.length_squared() < .0001)
		away = Vector2(1, 0);
	Vector2 goal = position(host ? host : t) + away.normalized() * to_real(range);
	bool los = grid && grid->has_method(symbols().has_line_of_sight)
				   ? bool(grid->call(symbols().has_line_of_sight, pos, position(t)))
				   : blocker(ship, t) == nullptr;
	if (!los) {
		_intent._fire = false;
		_intent._goal = approach(ship, t, goal, grid);
	} else
		_intent._goal = goal;
}
void Impl::guard_intent(Object *ship, Vector2 pos, Object *context) {
	ObjectValue escort = node_property(context, symbols().escort);
	Object *g = guard(context);
	Shape prim;
	double inflate;
	if (escort) {
		_intent._goal = escort->call(symbols().slot_position, integer(context, symbols().escort_slot));
		if (!escort) {
			node_property(context, symbols().escort);
			_intent._goal = pos;
			_intent._thrust = false;
			return;
		}
		_intent._ff = escort->get(symbols().protectee_velocity);
		_intent._center = escort->call(symbols().protectee_position);
		if (!escort) {
			node_property(context, symbols().escort);
			_intent._thrust = false;
			return;
		}
		_intent._radius = number(escort, symbols().ring_radius_px);
		g = node_property(escort, symbols().protectee);
		if (kind(g, symbols().type_ship) && boolean(g, symbols().is_dead)) {
			escort->set(symbols().protectee, Variant());
			g = nullptr;
		}
		if (kind(escort, symbols().type_npc_escort)) {
			ObjectValue station = node_property(escort, symbols().station);
			const uint64_t guard_id = id(g);
			if (station && live(station)) {
				route_station(ship, station, false);
				if (_intent._port)
					return;
				if (!escort) {
					_intent._thrust = false;
					return;
				}
				g = resolve(guard_id);
			}
		}
		prim = primary(g);
		inflate = number(escort, symbols().contour_inflate);
	} else {
		if (!g) {
			_intent._goal = pos;
			_intent._thrust = false;
			return;
		}
		if (kind(g, symbols().type_space_station)) {
			route_station(ship, g, true);
			return;
		}
		double hold = std::max(_profile._minimum, _profile._guard);
		_intent._center = position(g);
		_intent._radius = hold;
		prim = primary(g);
		inflate = std::max(hold - (prim.shape.is_valid() ? half_extent(prim) : 16), 16.0);
		Object *t = live(resolve(_intent._target));
		_intent._target = id(t);
		Vector2 away = t ? position(t) - position(g) : pos - position(g);
		if (away.length_squared() < 1) {
			away = facing(ship);
			if (away.length_squared() < .0001)
				away = Vector2(1, 0);
		}
		_intent._goal = prim.shape.is_null() ? position(g) + away.normalized() * to_real(std::max(inflate, 16.0))
											 : ray_surface(prim, position(g), away, inflate);
	}
	if (g && prim.shape.is_valid() && prim.shape->get_class() != StringName("CircleShape2D")) {
		Surface q = query(prim, pos, inflate);
		_intent._contour = true;
		_intent._closest = q.closest;
		_intent._normal = q.normal;
		_intent._sdf = q.sdf;
	}
}
Dictionary Impl::inspect() const {
	Dictionary d;
#ifdef NPC_SANITIZED
	d["sanitizers"] = "address,undefined";
#else
	d["sanitizers"] = "none";
#endif
	d["v_smooth"] = _v_smooth;
	d["heading"] = _heading;
	d["state"] = name(_state);
	d["previous"] = name(_previous);
	d["mode"] = int(_intent._mode);
	d["target_id"] = _intent._target;
	d["primary_target_id"] = _target;
	d["aim"] = _aim;
	d["thrusting"] = _thrusting;
	d["brake_strength"] = _brake_strength;
	d["full_poll_count"] = _full_polls;
	d["motion_sweeps"] = _motion_sweeps;
	d["desired_range"] = _desired_range;
	d["max_range"] = _max_range;
	d["aim_point"] = _aim_point;
	d["primary_slot"] = _primary_slot;
	d["nearest"] = _nearest;
	d["flee_direction"] = _flee_direction;
	d["last_seen_pos"] = _last_pos;
	d["last_seen_valid"] = _last_valid;
	d["move_goal"] = _intent._goal;
	d["port_guidance"] = _intent._port;
	d["port_clearance"] = _intent._port_clearance;
	d["allow_fire"] = _intent._fire;
	d["allow_thrust"] = _intent._thrust;
	d["safe_elapsed"] = _safe_elapsed;
	d["profile_max_speed"] = _profile._max_speed;
	d["cooldown"] = _cooldown;
	d["rng_state"] = _rng.is_valid() ? _rng->get_state() : uint64_t(0);
	return d;
}
NpcController::NpcController() : _impl(std::make_unique<Impl>()) {}
NpcController::~NpcController() = default;
void NpcController::_bind_methods() {
	ClassDB::bind_method(D_METHOD("setup", "profile", "rng", "initial"), &NpcController::setup);
	ClassDB::bind_method(D_METHOD("poll", "ship", "context", "command", "delta", "block_beams"), &NpcController::poll);
	ClassDB::bind_method(D_METHOD("avoid_motion", "ship", "desired"), &NpcController::avoid_motion);
	ClassDB::bind_method(D_METHOD("notify_hit"), &NpcController::notify_hit);
	ClassDB::bind_method(D_METHOD("transition", "state"), &NpcController::transition);
	ClassDB::bind_method(D_METHOD("inspect"), &NpcController::inspect);
	ClassDB::bind_method(D_METHOD("get_mode"), &NpcController::get_mode);
	ClassDB::bind_method(D_METHOD("get_last_error"), &NpcController::get_last_error);
}
bool NpcController::setup(Object *profile, Object *rng, const String &initial) {
	_last_error = ErrorCode::INVALID_INPUT;
	if (!kind(profile, symbols().type_npc_profile) || !Object::cast_to<RandomNumberGenerator>(rng))
		return false;
	if (!is_known_state(initial))
		return false;
	Impl::Profile config;
	config.read(profile);
	if (!config.valid())
		return false;
	_impl = std::make_unique<Impl>();
	auto &s = *_impl;
	s._profile = config;
	s._profile_id = id(profile);
	s._profile_revision = integer(profile, symbols().profile_revision, -1);
	s._rng = Ref<RandomNumberGenerator>(Object::cast_to<RandomNumberGenerator>(rng));
	s._perception_cooldown = s._rng->randf() * TARGET_SCAN_SECONDS;
	s._cooldown = s._rng->randf() / std::max(s._profile._hz, .5);
	s._state = Impl::parse(initial);
	_last_error = ErrorCode::OK;
	return true;
}
bool NpcController::poll(Object *ship, Object *context, Object *command, double delta, bool block_beams) {
	_last_error = ErrorCode::INVALID_INPUT;
	if (!kind(ship, symbols().type_ship) || !kind(context, symbols().type_npc_pilot) ||
		!kind(command, symbols().type_ship_command) || !std::isfinite(delta) || delta < 0)
		return false;
	if (_impl->_rng.is_null()) {
		_last_error = ErrorCode::NOT_READY;
		return false;
	}
	ObjectValue config = object(context, symbols().profile);
	if (!config)
		return false;
	if (!position(ship).is_finite() || !velocity(ship).is_finite() || !facing(ship).is_finite())
		return false;
	Array triggers = command->get(symbols().fire_slots), held_triggers = command->get(symbols().fire_held);
	if (triggers.size() != 4 || held_triggers.size() != 4)
		return false;
	auto &s = *_impl;
	Vector2 candidate_home = s._home_set ? Vector2(context->get(symbols().home_position)) : position(ship);
	if (!candidate_home.is_finite())
		return false;
	const uint64_t ship_id = id(ship), context_id = id(context), command_id = id(command);
	// 入口拒绝不更新配置/时钟/RNG；脚本回调的世界副作用不在事务范围内。
	const auto revision = integer(config, symbols().profile_revision, -1);
	if (s._profile_id != id(config) || revision < 0 || revision != s._profile_revision) {
		if (!kind(config, symbols().type_npc_profile))
			return false;
		Impl::Profile candidate;
		candidate.read(config);
		if (!candidate.valid())
			return false;
		s._profile = candidate;
		s._profile_id = id(config);
		s._profile_revision = revision;
	}
	s._blocked_beams = block_beams;
	s._hit_left = std::max(0.0, s._hit_left - delta);
	s._perception_cooldown = std::max(0.0, s._perception_cooldown - delta);
	s._target_lock_left = std::max(0.0, s._target_lock_left - delta);
	s._switch_ban_left = std::max(0.0, s._switch_ban_left - delta);
	s._decision_elapsed += delta;
	if (!s._home_set) {
		s._home = candidate_home;
		context->set(symbols().home_position, s._home);
		s._home_set = true;
		if (s._state == Impl::Mode::FLEE)
			s._safe_elapsed = 0;
		s._cooldown = 0;
	} else
		s._home = candidate_home;
	s._low_cooling = false;
	if (!boolean(ship, symbols().overheat_disabled)) {
		const double capacity = number(ship, symbols().heat_capacity);
		s._low_cooling =
			capacity > 0 && number(ship, symbols().cooling_remaining) / capacity < s._profile._low_cooling_ratio;
	}
	context->set(symbols().low_cooling, s._low_cooling);
	s._cooldown -= delta;
	if (s._cooldown > 0) {
		Object *t = live(resolve(s._intent._target));
		if (!t && s._intent._target != s._target)
			t = live(resolve(s._target));
		bool firing = false;
		for (int i = 0; i < 4; ++i)
			if (s._intent._fire && (s._fire[i] || s._held[i]))
				firing = true;
		if (firing ||
			(t && position(ship).distance_squared_to(position(t)) <= s._profile.effective() * s._profile.effective()))
			s.evaluate_fire(ship, t, s._last_bold);
		s.steer(ship, delta, false, 0.0);
	} else {
		s._cooldown = 1 / std::max(s._profile._hz, .5);
		++s._full_polls;
		const double decision_dt = s._decision_elapsed;
		s._decision_elapsed = 0.0;
		s.perceive(ship, context);
		s.tick_state(ship, context, decision_dt);
		s._intent = Impl::Intent();
		s._intent._target =
			s._state == Impl::Mode::IDLE || s._state == Impl::Mode::TRAVEL ? 0 : id(live(resolve(s._target)));
		s._last_bold = s._profile._style == 1 && s._state == Impl::Mode::ATTACK;
		s.evaluate_slots(ship, live(resolve(s._intent._target)), s._last_bold);
		s.evaluate_fire(ship, live(resolve(s._intent._target)), s._last_bold);
		s._intent._range = s._desired_range;
		s.fill_intent(ship, context);
		s.steer(ship, delta, true, decision_dt);
	}
	// 晚期拒绝不写入任何命令字段；决策状态已推进，不允许直接脚本重试。
	_last_error = ErrorCode::OUTPUT_CHANGED;
	if (resolve(ship_id) != ship || resolve(context_id) != context || resolve(command_id) != command)
		return false;
	Vector2 direction = s._aim;
	if (!direction.is_finite()) {
		_last_error = ErrorCode::OUTPUT_FAILURE;
		return false;
	}
	if (direction.length_squared() < .0001) {
		direction = facing(ship);
		if (resolve(context_id) != context || resolve(command_id) != command)
			return false;
	} else {
		direction = direction.normalized();
	}
	if (!direction.is_finite()) {
		_last_error = ErrorCode::OUTPUT_FAILURE;
		return false;
	}
	Array fire = command->get(symbols().fire_slots), held = command->get(symbols().fire_held);
	if (fire.size() != 4 || held.size() != 4)
		return false;
	const bool thrust = s._thrusting && s._intent._thrust && (!s._low_cooling || s._intent._mode == Impl::Mode::FLEE);
	std::array<bool, 4> desired_fire{}, desired_held{};
	for (int i = 0; i < 4; ++i) {
		desired_fire[i] = s._intent._fire && s._fire[i];
		desired_held[i] = s._intent._fire && s._held[i];
	}
	command->set(symbols().aim_direction, direction);
	command->set(symbols().thrusting, thrust);
	command->set(symbols().brake_strength, s._brake_strength);
	for (int i = 0; i < 4; ++i) {
		fire[i] = desired_fire[i];
		held[i] = desired_held[i];
	}
	// ShipCommand 的两个 Array 按引用共享，元素已原地写入。
	context->set(symbols().full_poll_count, s._full_polls);
	_last_error = ErrorCode::OK;
	return true;
}
void NpcController::notify_hit() {
	if (_impl->_hit_left <= 0) {
		_impl->_cooldown = 0;
		_impl->_hit_left = .1;
	}
}
bool NpcController::transition(const String &name) {
	if (!is_known_state(name))
		return false;
	if (_impl->_home_set)
		_impl->transition(Impl::parse(name));
	return true;
}
int NpcController::get_mode() const {
	return static_cast<int>(_impl->_intent._mode);
}
Dictionary NpcController::inspect() const {
	return _impl->inspect();
}

String NpcController::get_last_error() const {
	switch (_last_error) {
	case ErrorCode::INVALID_INPUT:
		return "invalid_input";
	case ErrorCode::NOT_READY:
		return "not_ready";
	case ErrorCode::OUTPUT_CHANGED:
		return "output_changed";
	case ErrorCode::OUTPUT_FAILURE:
		return "output_failure";
	default:
		return String();
	}
}
