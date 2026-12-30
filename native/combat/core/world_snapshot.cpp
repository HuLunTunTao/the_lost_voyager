#include "core/world_simulation.h"

#include <algorithm>
#include <charconv>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string_view>

// 确定性文本快照。所有浮点按 IEEE-754 位模式写成 d+16 位十六进制，避免区域设置与十进制舍入差异；
// 末尾附 FNV-1a 64 校验和。读档先完整解析到临时世界并通过一致性校验，成功后才替换当前世界。
namespace world {

namespace {

using View = std::string_view;

constexpr uint64_t kMaxSnapshotIds = 100000000ULL;

void put_u(std::string &out, uint64_t value) {
	char buf[32];
	const auto res = std::to_chars(buf, buf + sizeof(buf), value);
	out.append(buf, res.ptr);
	out.push_back(' ');
}

void put_i(std::string &out, int64_t value) {
	char buf[32];
	const auto res = std::to_chars(buf, buf + sizeof(buf), value);
	out.append(buf, res.ptr);
	out.push_back(' ');
}

void put_d(std::string &out, double value) {
	uint64_t bits = 0;
	std::memcpy(&bits, &value, sizeof(bits));
	char buf[32];
	const auto res = std::to_chars(buf, buf + sizeof(buf), bits, 16);
	out.push_back('d');
	const size_t digits = static_cast<size_t>(res.ptr - buf);
	out.append(16 - digits, '0');
	out.append(buf, static_cast<size_t>(digits));
	out.push_back(' ');
}

uint64_t fnv1a(const char *data, size_t size) {
	uint64_t hash = 0xCBF29CE484222325ULL;
	for (size_t i = 0; i < size; ++i) {
		hash ^= static_cast<unsigned char>(data[i]);
		hash *= 0x100000001B3ULL;
	}
	return hash;
}

struct Cursor {
	View line;
	size_t pos = 0;

	explicit Cursor(View text) : line(text) {}

	bool next(View &out) {
		while (pos < line.size() && line[pos] == ' ') {
			++pos;
		}
		if (pos >= line.size()) {
			out = View();
			return false;
		}
		const size_t start = pos;
		while (pos < line.size() && line[pos] != ' ') {
			++pos;
		}
		out = line.substr(start, pos - start);
		return true;
	}

	bool at_end() const {
		size_t p = pos;
		while (p < line.size() && line[p] == ' ') {
			++p;
		}
		return p == line.size();
	}
};

bool to_u(View token, uint64_t &value) {
	if (token.empty()) {
		return false;
	}
	const auto res = std::from_chars(token.data(), token.data() + token.size(), value);
	return res.ec == std::errc() && res.ptr == token.data() + token.size();
}

bool to_i(View token, int64_t &value) {
	if (token.empty()) {
		return false;
	}
	const auto res = std::from_chars(token.data(), token.data() + token.size(), value);
	return res.ec == std::errc() && res.ptr == token.data() + token.size();
}

bool to_d(View token, double &value) {
	if (token.size() != 17 || token[0] != 'd') {
		return false;
	}
	uint64_t bits = 0;
	const auto res = std::from_chars(token.data() + 1, token.data() + token.size(), bits, 16);
	if (res.ec != std::errc() || res.ptr != token.data() + token.size()) {
		return false;
	}
	std::memcpy(&value, &bits, sizeof(value));
	return true;
}

bool rd_u(Cursor &c, uint64_t &out) {
	View t;
	return c.next(t) && to_u(t, out);
}

bool rd_i(Cursor &c, int64_t &out) {
	View t;
	return c.next(t) && to_i(t, out);
}

bool rd_d(Cursor &c, double &out) {
	View t;
	return c.next(t) && to_d(t, out);
}

bool rd_id(Cursor &c, Id &out) {
	uint64_t v = 0;
	if (!rd_u(c, v)) {
		return false;
	}
	out = v;
	return true;
}

bool rd_bool(Cursor &c, bool &out) {
	uint64_t v = 0;
	if (!rd_u(c, v) || v > 1) {
		return false;
	}
	out = v != 0;
	return true;
}

bool rd_enum_i32(Cursor &c, int32_t &out) {
	int64_t v = 0;
	if (!rd_i(c, v) || v < -2147483648LL || v > 2147483647LL) {
		return false;
	}
	out = static_cast<int32_t>(v);
	return true;
}

bool rd_count(Cursor &c, size_t &out) {
	uint64_t v = 0;
	if (!rd_u(c, v) || v > kMaxSnapshotIds) {
		return false;
	}
	out = static_cast<size_t>(v);
	return true;
}

bool read_sorted_ids(Cursor &c, std::vector<Id> &out) {
	size_t count = 0;
	if (!rd_count(c, count)) {
		return false;
	}
	out.clear();
	out.reserve(count);
	for (size_t i = 0; i < count; ++i) {
		Id id = NO_ID;
		if (!rd_id(c, id) || id == NO_ID || (!out.empty() && id <= out.back())) {
			return false;
		}
		out.push_back(id);
	}
	return true;
}

bool read_id_set(Cursor &c, std::set<Id> &out) {
	size_t count = 0;
	if (!rd_count(c, count)) {
		return false;
	}
	out.clear();
	for (size_t i = 0; i < count; ++i) {
		Id id = NO_ID;
		if (!rd_id(c, id) || id == NO_ID || !out.insert(id).second) {
			return false;
		}
	}
	return true;
}

void put_id_set(std::string &out, const std::set<Id> &ids) {
	put_u(out, static_cast<uint64_t>(ids.size()));
	for (Id id : ids) {
		put_u(out, id);
	}
}

bool valid_kind_range(int32_t value, int32_t low, int32_t high) {
	return value >= low && value <= high;
}

bool validate_ship_profile_values(const ShipProfile &p) {
	return p.org != NO_ID && std::isfinite(p.cruise_speed) && p.cruise_speed > 0.0 && std::isfinite(p.sensor_range) &&
		   p.sensor_range >= 0.0 && std::isfinite(p.weapon_reach) && p.weapon_reach >= 0.0 &&
		   std::isfinite(p.collision_radius) && p.collision_radius >= 0.0 && std::isfinite(p.shield_max) &&
		   p.shield_max >= 0.0 && std::isfinite(p.shield) && p.shield >= 0.0 && p.shield <= p.shield_max &&
		   std::isfinite(p.shield_regen_per_sec) && p.shield_regen_per_sec >= 0.0 && p.shield_delay_steps >= 0 &&
		   std::isfinite(p.heat_max) && p.heat_max >= 0.0 && std::isfinite(p.heat) && p.heat >= 0.0 &&
		   p.heat <= p.heat_max && std::isfinite(p.heat_cool_per_sec) && p.heat_cool_per_sec >= 0.0 &&
		   p.jump_range_hops >= 0 && p.jump_range_hops <= 1000;
}

} // namespace

bool WorldSimulation::save_text(std::string &out) {
	for (auto &kv : _ships) {
		advance_ship_resources(kv.second, _now);
	}
	std::string body;
	body.reserve(4096 + _ships.size() * 560 + _persons.size() * 80 + _events.size() * 80);
	body += "WSN1\n";
	body += "O ";
	put_u(body, _seed);
	put_i(body, _options.l1_retain_steps);
	put_i(body, _options.l2_safe_steps);
	put_i(body, _options.idle_cache_steps);
	put_i(body, _options.contact_horizon_steps);
	put_i(body, _options.collision_horizon_steps);
	put_i(body, _options.wake_lead_steps);
	put_i(body, _options.jump_steps);
	put_i(body, _options.exit_capacity);
	put_d(body, _options.dock_radius_default);
	put_d(body, _options.collision_margin);
	put_d(body, _options.default_cruise_speed);
	body += "\nC ";
	put_i(body, _now);
	put_u(body, _next_order_id);
	put_u(body, _next_event_id);
	put_i(body, _next_transit_serial);
	put_u(body, static_cast<uint64_t>(_wells.size()));
	put_u(body, static_cast<uint64_t>(_stations.size()));
	put_u(body, static_cast<uint64_t>(_gates.size()));
	put_u(body, static_cast<uint64_t>(_gate_links.size()));
	put_u(body, static_cast<uint64_t>(_obstacles.size()));
	put_u(body, static_cast<uint64_t>(_ships.size()));
	put_u(body, static_cast<uint64_t>(_persons.size()));
	put_u(body, static_cast<uint64_t>(_events.size()));
	body += "\n";
	for (const auto &pair : _hostile_pairs) {
		body += "X ";
		put_u(body, pair.first);
		put_u(body, pair.second);
		body += "\n";
	}
	for (const auto &kv : _rng_states) {
		body += "R ";
		put_u(body, kv.first.first);
		put_u(body, kv.first.second);
		put_u(body, kv.second);
		body += "\n";
	}
	body += "T ";
	put_u(body, static_cast<uint64_t>(_retired_ships.size()));
	for (Id id : _retired_ships) {
		put_u(body, id);
	}
	body += "\n";
	for (const auto &kv : _wells) {
		const Well &w = kv.second;
		body += "W ";
		put_u(body, w.id);
		put_i(body, static_cast<int64_t>(w.layer));
		put_i(body, w.left_at_tick);
		put_i(body, w.idle_since_tick);
		put_u(body, w.cache_evicted ? 1 : 0);
		put_i(body, w.safe_steps);
		put_u(body, w.danger ? 1 : 0);
		put_u(body, w.forced_wake ? 1 : 0);
		put_u(body, w.dirty ? 1 : 0);
		put_i(body, w.run_version);
		put_i(body, w.layer_generation);
		put_i(body, w.last_change_tick);
		put_i(body, w.predicted_due_tick);
		put_i(body, w.wake_kind);
		put_u(body, w.wake_a);
		put_u(body, w.wake_b);
		put_i(body, w.wake_version_a);
		put_i(body, w.wake_version_b);
		put_u(body, static_cast<uint64_t>(w.ships.size()));
		for (Id id : w.ships) {
			put_u(body, id);
		}
		put_u(body, static_cast<uint64_t>(w.players.size()));
		for (Id id : w.players) {
			put_u(body, id);
		}
		body += "\n";
	}
	for (const auto &kv : _stations) {
		const Station &st = kv.second;
		body += "S ";
		put_u(body, st.id);
		put_u(body, st.well);
		put_u(body, st.org);
		put_d(body, st.x);
		put_d(body, st.y);
		put_d(body, st.sensor_range);
		put_d(body, st.weapon_range);
		put_d(body, st.hull_radius);
		put_d(body, st.dock_radius);
		put_d(body, st.exit_offset_x);
		put_d(body, st.exit_offset_y);
		put_i(body, st.berth_capacity);
		put_u(body, st.open ? 1 : 0);
		put_u(body, static_cast<uint64_t>(st.berths.size()));
		for (Id id : st.berths) {
			put_u(body, id);
		}
		body += "\n";
	}
	for (const auto &kv : _gates) {
		const Gate &g = kv.second;
		body += "G ";
		put_u(body, g.id);
		put_u(body, g.well);
		put_d(body, g.x);
		put_d(body, g.y);
		put_d(body, g.radius);
		body += "\n";
	}
	for (const auto &kv : _gate_links) {
		const GateLink &l = kv.second;
		body += "L ";
		put_u(body, l.id);
		put_u(body, l.gate);
		put_u(body, l.dest_well);
		put_u(body, l.dest_gate);
		put_i(body, l.jump_steps);
		put_u(body, l.fallback_well);
		put_u(body, l.fallback_gate);
		body += "\n";
	}
	for (const auto &kv : _obstacles) {
		const Obstacle &ob = kv.second;
		body += "B ";
		put_u(body, ob.id);
		put_u(body, ob.well);
		put_d(body, ob.x);
		put_d(body, ob.y);
		put_d(body, ob.radius);
		body += "\n";
	}
	for (const auto &kv : _ships) {
		const Ship &s = kv.second;
		body += "K ";
		put_u(body, s.id);
		put_u(body, s.org);
		put_i(body, static_cast<int64_t>(s.loc));
		put_u(body, s.station);
		put_i(body, s.berth);
		put_u(body, s.well);
		put_d(body, s.x);
		put_d(body, s.y);
		put_d(body, s.vx);
		put_d(body, s.vy);
		put_u(body, s.from_well);
		put_u(body, s.to_well);
		put_u(body, s.from_gate);
		put_u(body, s.to_gate);
		put_u(body, s.fallback_well);
		put_u(body, s.fallback_gate);
		put_i(body, s.depart_tick);
		put_i(body, s.arrive_tick);
		put_i(body, s.transit_serial);
		put_u(body, s.transit_waiting ? 1 : 0);
		put_u(body, s.transit_suspended ? 1 : 0);
		put_i(body, s.arrival_hold_steps);
		put_u(body, s.pilot);
		put_u(body, s.cargo_ready ? 1 : 0);
		put_d(body, s.cruise_speed);
		put_d(body, s.sensor_range);
		put_d(body, s.weapon_reach);
		put_d(body, s.collision_radius);
		put_d(body, s.shield_max);
		put_d(body, s.shield);
		put_d(body, s.shield_regen_per_sec);
		put_i(body, s.shield_delay_steps);
		put_i(body, s.last_damage_tick);
		put_d(body, s.heat_max);
		put_d(body, s.heat);
		put_d(body, s.heat_cool_per_sec);
		put_i(body, s.jump_range_hops);
		put_i(body, s.resource_tick);
		put_u(body, s.traj_valid ? 1 : 0);
		put_i(body, s.traj_version);
		put_i(body, s.traj_start_tick);
		put_d(body, s.traj_x);
		put_d(body, s.traj_y);
		put_d(body, s.traj_vx);
		put_d(body, s.traj_vy);
		put_i(body, s.traj_end_tick);
		put_i(body, s.location_version);
		put_i(body, s.order_version);
		put_i(body, s.action_seq);
		put_u(body, s.order.id);
		put_i(body, static_cast<int64_t>(s.order.phase));
		put_u(body, s.order.dest_station);
		put_u(body, s.order.fallback_station);
		put_u(body, s.order.dest_well);
		put_u(body, s.order.gate);
		put_u(body, s.order.task_id);
		put_i(body, static_cast<int64_t>(s.order.blocked));
		put_i(body, s.order.blocked_tick);
		put_u(body, s.order.blocked_id);
		body += "\n";
	}
	for (const auto &kv : _persons) {
		const Person &p = kv.second;
		body += "P ";
		put_u(body, p.id);
		put_i(body, static_cast<int64_t>(p.kind));
		put_u(body, p.ship);
		put_u(body, p.station);
		put_i(body, p.room);
		put_u(body, p.well);
		put_d(body, p.x);
		put_d(body, p.y);
		put_u(body, p.busy ? 1 : 0);
		put_i(body, p.busy_until_tick);
		put_i(body, p.location_version);
		put_i(body, p.activity_version);
		body += "\n";
	}
	for (const PendingEvent &ev : _events) {
		body += "E ";
		put_u(body, ev.id);
		put_i(body, ev.due_tick);
		put_i(body, static_cast<int64_t>(ev.kind));
		put_u(body, ev.ship);
		put_u(body, ev.person);
		put_u(body, ev.station);
		put_u(body, ev.gate);
		put_u(body, ev.well);
		put_u(body, ev.order);
		put_i(body, ev.order_version);
		put_i(body, ev.action_seq);
		put_i(body, ev.location_version);
		put_i(body, ev.trajectory_version);
		put_i(body, ev.aux);
		body += "\n";
	}
	body += "D ";
	put_id_set(body, _dock_waiting);
	body += "\nU ";
	put_id_set(body, _undock_waiting);
	body += "\nA ";
	put_id_set(body, _arrival_waiting);
	body += "\n";
	const uint64_t hash = fnv1a(body.data(), body.size());
	out.clear();
	out.reserve(body.size() + 24);
	out.append(body);
	out += "F ";
	char hex[32];
	const auto res = std::to_chars(hex, hex + sizeof(hex), hash, 16);
	const size_t hex_len = static_cast<size_t>(res.ptr - hex);
	out.append(16 - hex_len, '0');
	out.append(hex, hex_len);
	out.push_back('\n');
	ok();
	return true;
}

bool WorldSimulation::parse_text(const std::string &text, WorldSimulation &dst, std::string &error) const {
	std::vector<View> lines;
	{
		const char *base = text.data();
		const size_t size = text.size();
		size_t start = 0;
		while (start < size) {
			size_t end = text.find('\n', start);
			if (end == std::string::npos) {
				error = "snapshot_missing_newline";
				return false;
			}
			View line(base + start, end - start);
			if (!line.empty() && line.back() == '\r') {
				line.remove_suffix(1);
			}
			lines.push_back(line);
			start = end + 1;
		}
	}
	if (lines.size() < 4 || lines.front() != "WSN1") {
		error = "snapshot_header";
		return false;
	}
	{
		View footer = lines.back();
		uint64_t expected = 0;
		uint64_t actual = 0;
		if (footer.size() != 18 || footer[0] != 'F' || footer[1] != ' ') {
			error = "snapshot_footer";
			return false;
		}
		{
			const View digits = footer.substr(2);
			const auto res = std::from_chars(digits.data(), digits.data() + digits.size(), expected, 16);
			if (res.ec != std::errc() || res.ptr != digits.data() + digits.size()) {
				error = "snapshot_footer";
				return false;
			}
		}
		const size_t footer_offset = static_cast<size_t>(footer.data() - text.data());
		actual = fnv1a(text.data(), footer_offset);
		if (actual != expected) {
			error = "snapshot_checksum";
			return false;
		}
	}

	dst.clear_world();
	dst._options = Options();
	dst._seed = 0;
	dst._epoch = 1;
	dst._writer_token = 0;
	dst._writer_id = NO_ID;

	size_t want_wells = 0;
	size_t want_stations = 0;
	size_t want_gates = 0;
	size_t want_links = 0;
	size_t want_obstacles = 0;
	size_t want_ships = 0;
	size_t want_persons = 0;
	size_t want_events = 0;
	bool saw_control = false;

	for (size_t li = 1; li + 1 < lines.size(); ++li) {
		const View line = lines[li];
		Cursor c(line);
		View tag;
		if (!c.next(tag) || tag.empty()) {
			error = "snapshot_empty_line";
			return false;
		}
		if (tag == "O") {
			uint64_t seed = 0;
			int64_t i[8] = {0, 0, 0, 0, 0, 0, 0, 0};
			double d[3] = {0.0, 0.0, 0.0};
			if (!rd_u(c, seed) || !rd_i(c, i[0]) || !rd_i(c, i[1]) || !rd_i(c, i[2]) || !rd_i(c, i[3]) ||
				!rd_i(c, i[4]) || !rd_i(c, i[5]) || !rd_i(c, i[6]) || !rd_i(c, i[7]) || !rd_d(c, d[0]) ||
				!rd_d(c, d[1]) || !rd_d(c, d[2]) || !c.at_end()) {
				error = "snapshot_options";
				return false;
			}
			dst._seed = seed;
			dst._options.l1_retain_steps = i[0];
			dst._options.l2_safe_steps =
				static_cast<int32_t>(std::max<int64_t>(0, std::min<int64_t>(i[1], 1000000000LL)));
			if (i[1] < 0 || i[1] > 1000000000LL) {
				error = "snapshot_options";
				return false;
			}
			dst._options.idle_cache_steps = i[2];
			dst._options.contact_horizon_steps = i[3];
			dst._options.collision_horizon_steps = i[4];
			dst._options.wake_lead_steps =
				static_cast<int32_t>(std::max<int64_t>(0, std::min<int64_t>(i[5], 1000000LL)));
			if (i[5] < 0 || i[5] > 1000000LL) {
				error = "snapshot_options";
				return false;
			}
			dst._options.jump_steps = i[6];
			if (i[7] < 0 || i[7] > 1000000LL) {
				error = "snapshot_options";
				return false;
			}
			dst._options.exit_capacity = static_cast<int32_t>(i[7]);
			dst._options.dock_radius_default = d[0];
			dst._options.collision_margin = d[1];
			dst._options.default_cruise_speed = d[2];
		} else if (tag == "C") {
			int64_t now = 0;
			uint64_t next_order = 0;
			uint64_t next_event = 0;
			int64_t next_serial = 0;
			uint64_t counts[8] = {0, 0, 0, 0, 0, 0, 0, 0};
			if (!rd_i(c, now) || !rd_u(c, next_order) || !rd_u(c, next_event) || !rd_i(c, next_serial)) {
				error = "snapshot_control";
				return false;
			}
			for (uint64_t &count : counts) {
				if (!rd_u(c, count) || count > kMaxSnapshotIds) {
					error = "snapshot_control";
					return false;
				}
			}
			if (!c.at_end()) {
				error = "snapshot_control";
				return false;
			}
			dst._now = now;
			dst._next_order_id = next_order;
			dst._next_event_id = next_event;
			dst._next_transit_serial = next_serial;
			want_wells = static_cast<size_t>(counts[0]);
			want_stations = static_cast<size_t>(counts[1]);
			want_gates = static_cast<size_t>(counts[2]);
			want_links = static_cast<size_t>(counts[3]);
			want_obstacles = static_cast<size_t>(counts[4]);
			want_ships = static_cast<size_t>(counts[5]);
			want_persons = static_cast<size_t>(counts[6]);
			want_events = static_cast<size_t>(counts[7]);
			saw_control = true;
		} else if (tag == "X") {
			Id a = NO_ID;
			Id b = NO_ID;
			if (!rd_id(c, a) || !rd_id(c, b) || !c.at_end() || a == NO_ID || b == NO_ID || a >= b ||
				!dst._hostile_pairs.insert({a, b}).second) {
				error = "snapshot_hostility";
				return false;
			}
		} else if (tag == "R") {
			Id ship = NO_ID;
			uint64_t purpose = 0;
			uint64_t state = 0;
			if (!rd_id(c, ship) || !rd_u(c, purpose) || !rd_u(c, state) || !c.at_end() || ship == NO_ID ||
				purpose > 0xFFFFFFFFULL ||
				!dst._rng_states.emplace(std::make_pair(ship, static_cast<uint32_t>(purpose)), state).second) {
				error = "snapshot_rng";
				return false;
			}
		} else if (tag == "T") {
			size_t count = 0;
			if (!rd_count(c, count)) {
				error = "snapshot_retired";
				return false;
			}
			for (size_t i = 0; i < count; ++i) {
				Id id = NO_ID;
				if (!rd_id(c, id) || id == NO_ID || !dst._retired_ships.insert(id).second) {
					error = "snapshot_retired";
					return false;
				}
			}
			if (!c.at_end()) {
				error = "snapshot_retired";
				return false;
			}
		} else if (tag == "W") {
			Well w;
			int64_t layer = 0;
			int32_t safe_steps = 0;
			int64_t wake_kind = 0;
			if (!rd_id(c, w.id) || !rd_i(c, layer) || !rd_i(c, w.left_at_tick) || !rd_i(c, w.idle_since_tick) ||
				!rd_bool(c, w.cache_evicted) || !rd_enum_i32(c, safe_steps) || !rd_bool(c, w.danger) ||
				!rd_bool(c, w.forced_wake) || !rd_bool(c, w.dirty) || !rd_i(c, w.run_version) ||
				!rd_i(c, w.layer_generation) || !rd_i(c, w.last_change_tick) || !rd_i(c, w.predicted_due_tick) ||
				!rd_i(c, wake_kind) || !rd_id(c, w.wake_a) || !rd_id(c, w.wake_b) || !rd_i(c, w.wake_version_a) ||
				!rd_i(c, w.wake_version_b) || !read_sorted_ids(c, w.ships) || !read_sorted_ids(c, w.players) ||
				!c.at_end() || !valid_kind_range(static_cast<int32_t>(layer), 0, 3) ||
				!valid_kind_range(static_cast<int32_t>(wake_kind), 0, 5) || w.id == NO_ID) {
				error = "snapshot_well";
				return false;
			}
			w.layer = static_cast<Layer>(layer);
			w.safe_steps = safe_steps;
			w.wake_kind = static_cast<int32_t>(wake_kind);
			if (dst._wells.find(w.id) != dst._wells.end()) {
				error = "snapshot_well_duplicate";
				return false;
			}
			dst._wells.emplace(w.id, std::move(w));
		} else if (tag == "S") {
			Station st;
			int64_t capacity = 0;
			size_t berth_count = 0;
			if (!rd_id(c, st.id) || !rd_id(c, st.well) || !rd_id(c, st.org) || !rd_d(c, st.x) || !rd_d(c, st.y) ||
				!rd_d(c, st.sensor_range) || !rd_d(c, st.weapon_range) || !rd_d(c, st.hull_radius) ||
				!rd_d(c, st.dock_radius) || !rd_d(c, st.exit_offset_x) || !rd_d(c, st.exit_offset_y) ||
				!rd_i(c, capacity) || !rd_bool(c, st.open) || !rd_count(c, berth_count) || capacity < 0 ||
				capacity > 100000 || static_cast<size_t>(capacity) != berth_count) {
				error = "snapshot_station";
				return false;
			}
			st.berth_capacity = static_cast<int32_t>(capacity);
			st.berths.resize(berth_count);
			for (size_t i = 0; i < berth_count; ++i) {
				if (!rd_id(c, st.berths[i])) {
					error = "snapshot_station";
					return false;
				}
			}
			if (!c.at_end() || st.id == NO_ID || st.well == NO_ID || st.org == NO_ID ||
				!dst._stations.emplace(st.id, std::move(st)).second) {
				error = "snapshot_station_duplicate";
				return false;
			}
		} else if (tag == "G") {
			Gate g;
			if (!rd_id(c, g.id) || !rd_id(c, g.well) || !rd_d(c, g.x) || !rd_d(c, g.y) || !rd_d(c, g.radius) ||
				!c.at_end() || g.id == NO_ID || !dst._gates.emplace(g.id, g).second) {
				error = "snapshot_gate";
				return false;
			}
		} else if (tag == "L") {
			GateLink l;
			if (!rd_id(c, l.id) || !rd_id(c, l.gate) || !rd_id(c, l.dest_well) || !rd_id(c, l.dest_gate) ||
				!rd_i(c, l.jump_steps) || !rd_id(c, l.fallback_well) || !rd_id(c, l.fallback_gate) || !c.at_end() ||
				l.id == NO_ID || !dst._gate_links.emplace(l.id, l).second) {
				error = "snapshot_link";
				return false;
			}
		} else if (tag == "B") {
			Obstacle ob;
			if (!rd_id(c, ob.id) || !rd_id(c, ob.well) || !rd_d(c, ob.x) || !rd_d(c, ob.y) || !rd_d(c, ob.radius) ||
				!c.at_end() || ob.id == NO_ID || !dst._obstacles.emplace(ob.id, ob).second) {
				error = "snapshot_obstacle";
				return false;
			}
		} else if (tag == "K") {
			Ship s;
			int64_t loc = 0;
			int64_t phase = 0;
			int64_t blocked = 0;
			int64_t jump_hops = 0;
			if (!rd_id(c, s.id) || !rd_id(c, s.org) || !rd_i(c, loc) || !rd_id(c, s.station) ||
				!rd_enum_i32(c, s.berth) || !rd_id(c, s.well) || !rd_d(c, s.x) || !rd_d(c, s.y) || !rd_d(c, s.vx) ||
				!rd_d(c, s.vy) || !rd_id(c, s.from_well) || !rd_id(c, s.to_well) || !rd_id(c, s.from_gate) ||
				!rd_id(c, s.to_gate) || !rd_id(c, s.fallback_well) || !rd_id(c, s.fallback_gate) ||
				!rd_i(c, s.depart_tick) || !rd_i(c, s.arrive_tick) || !rd_i(c, s.transit_serial) ||
				!rd_bool(c, s.transit_waiting) || !rd_bool(c, s.transit_suspended) || !rd_i(c, s.arrival_hold_steps) ||
				!rd_id(c, s.pilot) || !rd_bool(c, s.cargo_ready) || !rd_d(c, s.cruise_speed) ||
				!rd_d(c, s.sensor_range) || !rd_d(c, s.weapon_reach) || !rd_d(c, s.collision_radius) ||
				!rd_d(c, s.shield_max) || !rd_d(c, s.shield) || !rd_d(c, s.shield_regen_per_sec) ||
				!rd_i(c, s.shield_delay_steps) || !rd_i(c, s.last_damage_tick) || !rd_d(c, s.heat_max) ||
				!rd_d(c, s.heat) || !rd_d(c, s.heat_cool_per_sec) || !rd_i(c, jump_hops) || !rd_i(c, s.resource_tick) ||
				!rd_bool(c, s.traj_valid) || !rd_i(c, s.traj_version) || !rd_i(c, s.traj_start_tick) ||
				!rd_d(c, s.traj_x) || !rd_d(c, s.traj_y) || !rd_d(c, s.traj_vx) || !rd_d(c, s.traj_vy) ||
				!rd_i(c, s.traj_end_tick) || !rd_i(c, s.location_version) || !rd_i(c, s.order_version) ||
				!rd_i(c, s.action_seq) || !rd_id(c, s.order.id) || !rd_i(c, phase) || !rd_id(c, s.order.dest_station) ||
				!rd_id(c, s.order.fallback_station) || !rd_id(c, s.order.dest_well) || !rd_id(c, s.order.gate) ||
				!rd_id(c, s.order.task_id) || !rd_i(c, blocked) || !rd_i(c, s.order.blocked_tick) ||
				!rd_id(c, s.order.blocked_id) || !c.at_end() || !valid_kind_range(static_cast<int32_t>(loc), 1, 3) ||
				!valid_kind_range(static_cast<int32_t>(phase), 0, 6) ||
				!valid_kind_range(static_cast<int32_t>(blocked), 0, 8) || jump_hops < 0 || jump_hops > 1000) {
				error = "snapshot_ship";
				return false;
			}
			s.loc = static_cast<LocationKind>(loc);
			s.jump_range_hops = static_cast<int32_t>(jump_hops);
			s.order.phase = static_cast<OrderPhase>(phase);
			s.order.blocked = static_cast<BlockCode>(blocked);
			if (dst._ships.find(s.id) != dst._ships.end() || !dst._ships.emplace(s.id, s).second) {
				error = "snapshot_ship_duplicate";
				return false;
			}
		} else if (tag == "P") {
			Person p;
			int64_t kind = 0;
			if (!rd_id(c, p.id) || !rd_i(c, kind) || !rd_id(c, p.ship) || !rd_id(c, p.station) ||
				!rd_enum_i32(c, p.room) || !rd_id(c, p.well) || !rd_d(c, p.x) || !rd_d(c, p.y) || !rd_bool(c, p.busy) ||
				!rd_i(c, p.busy_until_tick) || !rd_i(c, p.location_version) || !rd_i(c, p.activity_version) ||
				!c.at_end() || !valid_kind_range(static_cast<int32_t>(kind), 0, 3)) {
				error = "snapshot_person";
				return false;
			}
			p.kind = static_cast<PersonKind>(kind);
			if (!dst._persons.emplace(p.id, p).second) {
				error = "snapshot_person_duplicate";
				return false;
			}
		} else if (tag == "E") {
			PendingEvent ev;
			int64_t kind = 0;
			if (!rd_id(c, ev.id) || !rd_i(c, ev.due_tick) || !rd_i(c, kind) || !rd_id(c, ev.ship) ||
				!rd_id(c, ev.person) || !rd_id(c, ev.station) || !rd_id(c, ev.gate) || !rd_id(c, ev.well) ||
				!rd_id(c, ev.order) || !rd_i(c, ev.order_version) || !rd_i(c, ev.action_seq) ||
				!rd_i(c, ev.location_version) || !rd_i(c, ev.trajectory_version) || !rd_i(c, ev.aux) || !c.at_end() ||
				!valid_kind_range(static_cast<int32_t>(kind), 1, 4)) {
				error = "snapshot_event";
				return false;
			}
			ev.kind = static_cast<EventKind>(kind);
			dst._events.push_back(ev);
		} else if (tag == "D") {
			if (!read_id_set(c, dst._dock_waiting) || !c.at_end()) {
				error = "snapshot_dock_waiting";
				return false;
			}
		} else if (tag == "U") {
			if (!read_id_set(c, dst._undock_waiting) || !c.at_end()) {
				error = "snapshot_undock_waiting";
				return false;
			}
		} else if (tag == "A") {
			if (!read_id_set(c, dst._arrival_waiting) || !c.at_end()) {
				error = "snapshot_arrival_waiting";
				return false;
			}
		} else {
			error = "snapshot_unknown_record";
			return false;
		}
	}
	if (!saw_control || dst._wells.size() != want_wells || dst._stations.size() != want_stations ||
		dst._gates.size() != want_gates || dst._gate_links.size() != want_links ||
		dst._obstacles.size() != want_obstacles || dst._ships.size() != want_ships ||
		dst._persons.size() != want_persons || dst._events.size() != want_events) {
		error = "snapshot_count_mismatch";
		return false;
	}
	dst.rebuild_indices();
	if (!dst.validate_state(error)) {
		return false;
	}
	// 每井站点/障碍索引由权威表重建，保持与注册顺序无关的升序。
	for (auto &kv : dst._wells) {
		kv.second.station_ids.clear();
		kv.second.obstacle_ids.clear();
	}
	for (const auto &kv : dst._stations) {
		dst._wells[kv.second.well].station_ids.push_back(kv.first);
	}
	for (const auto &kv : dst._obstacles) {
		dst._wells[kv.second.well].obstacle_ids.push_back(kv.first);
	}
	// L3 预测候选堆不写入快照；恢复时按存档步整井重建候选堆与预测摘要，使读档后的快照与存档一致。
	for (auto &kv : dst._wells) {
		Well &well = kv.second;
		if (well.layer == Layer::L3) {
			well.wake_heap.clear();
			well.dirty = true;
			dst.recompute_predictions(well, dst._now);
		}
	}
	dst._report = StepReport{};
	dst._pending_work = WorkStats{};
	dst._in_step = false;
	return true;
}

bool WorldSimulation::validate_state(std::string &error) const {
	const char *opt_error = "";
	if (!validate_options(_options, opt_error)) {
		error = opt_error;
		return false;
	}
	if (_now < 0 || _next_order_id == NO_ID || _next_event_id == NO_ID || _next_transit_serial < 1) {
		error = "validate_control";
		return false;
	}
	// 井与在航名册
	for (const auto &kv : _wells) {
		const Well &w = kv.second;
		if (w.id == NO_ID || w.id != kv.first || static_cast<int32_t>(w.layer) < 0 ||
			static_cast<int32_t>(w.layer) > 3 || w.safe_steps < 0 || w.safe_steps > _options.l2_safe_steps ||
			w.wake_kind < 0 || w.wake_kind > 5) {
			error = "validate_well";
			return false;
		}
		if (w.danger && w.safe_steps != 0) {
			error = "validate_well_danger";
			return false;
		}
		if (w.forced_wake && w.layer != Layer::L3) {
			error = "validate_well_forced_wake";
			return false;
		}
		if (!std::is_sorted(w.ships.begin(), w.ships.end()) ||
			std::adjacent_find(w.ships.begin(), w.ships.end()) != w.ships.end()) {
			error = "validate_well_ships_sorted";
			return false;
		}
		for (Id id : w.ships) {
			const Ship *ship = find_ship(id);
			if (!ship || ship->loc != LocationKind::FLYING || ship->well != w.id) {
				error = "validate_well_roster";
				return false;
			}
		}
		if (!std::is_sorted(w.players.begin(), w.players.end()) ||
			std::adjacent_find(w.players.begin(), w.players.end()) != w.players.end()) {
			error = "validate_well_players";
			return false;
		}
		for (Id id : w.players) {
			if (id == NO_ID) {
				error = "validate_well_players";
				return false;
			}
		}
		if (w.left_at_tick < -1 || w.left_at_tick > _now) {
			error = "validate_well_left_tick";
			return false;
		}
		if (w.predicted_due_tick >= 0) {
			if (w.layer != Layer::L3 || w.dirty || w.wake_kind < 1 || w.wake_kind > 5) {
				error = "validate_well_prediction";
				return false;
			}
			const Ship *a = find_ship(w.wake_a);
			if (!a || a->loc != LocationKind::FLYING || a->well != w.id) {
				error = "validate_well_wake_witness";
				return false;
			}
			if (w.wake_kind <= 2) {
				const Ship *b = find_ship(w.wake_b);
				if (!b || b == a || b->loc != LocationKind::FLYING || b->well != w.id) {
					error = "validate_well_wake_witness";
					return false;
				}
			} else if (w.wake_kind == 3 || w.wake_kind == 4) {
				if (!find_station(w.wake_b)) {
					error = "validate_well_wake_station";
					return false;
				}
			} else if (_obstacles.find(w.wake_b) == _obstacles.end()) {
				error = "validate_well_wake_obstacle";
				return false;
			}
		}
	}
	// 站点与泊位双向一致
	for (const auto &kv : _stations) {
		const Station &st = kv.second;
		if (st.id == NO_ID || st.id != kv.first || !find_well(st.well) || st.org == NO_ID || st.berth_capacity < 0 ||
			st.berth_capacity > 100000 || st.berths.size() != static_cast<size_t>(st.berth_capacity) ||
			!std::isfinite(st.x) || !std::isfinite(st.y) || !std::isfinite(st.sensor_range) || st.sensor_range < 0.0 ||
			!std::isfinite(st.weapon_range) || st.weapon_range < 0.0 || !std::isfinite(st.hull_radius) ||
			st.hull_radius < 0.0 || !std::isfinite(st.dock_radius) || st.dock_radius <= 0.0 ||
			!std::isfinite(st.exit_offset_x) || !std::isfinite(st.exit_offset_y)) {
			error = "validate_station";
			return false;
		}
		for (size_t i = 0; i < st.berths.size(); ++i) {
			const Id ship_id = st.berths[i];
			if (ship_id == NO_ID) {
				continue;
			}
			const Ship *ship = find_ship(ship_id);
			if (!ship || ship->loc != LocationKind::BERTH || ship->station != st.id ||
				ship->berth != static_cast<int32_t>(i)) {
				error = "validate_station_berth";
				return false;
			}
		}
	}
	// 星门、链接与障碍
	for (const auto &kv : _gates) {
		const Gate &g = kv.second;
		if (g.id == NO_ID || g.id != kv.first || !find_well(g.well) || !std::isfinite(g.x) || !std::isfinite(g.y) ||
			!std::isfinite(g.radius) || g.radius <= 0.0) {
			error = "validate_gate";
			return false;
		}
	}
	for (const auto &kv : _gate_links) {
		const GateLink &l = kv.second;
		const Gate *gate = find_gate(l.gate);
		const Gate *dest_gate = find_gate(l.dest_gate);
		if (l.id == NO_ID || l.id != kv.first || !gate || !find_well(l.dest_well) || !dest_gate ||
			dest_gate->well != l.dest_well || l.jump_steps < 0 || l.jump_steps > 1000000000LL) {
			error = "validate_gate_link";
			return false;
		}
		if ((l.fallback_well == NO_ID) != (l.fallback_gate == NO_ID)) {
			error = "validate_gate_link_fallback";
			return false;
		}
		if (l.fallback_well != NO_ID) {
			const Gate *fb = find_gate(l.fallback_gate);
			if (!find_well(l.fallback_well) || !fb || fb->well != l.fallback_well) {
				error = "validate_gate_link_fallback";
				return false;
			}
		}
	}
	for (const auto &kv : _obstacles) {
		const Obstacle &ob = kv.second;
		if (ob.id == NO_ID || ob.id != kv.first || !find_well(ob.well) || !std::isfinite(ob.x) ||
			!std::isfinite(ob.y) || !std::isfinite(ob.radius) || ob.radius <= 0.0) {
			error = "validate_obstacle";
			return false;
		}
	}
	for (const auto &pair : _hostile_pairs) {
		if (pair.first == NO_ID || pair.second == NO_ID || pair.first >= pair.second) {
			error = "validate_hostility";
			return false;
		}
	}
	// 船：位置唯一、版本、订单、乘员引用
	std::set<Id> seen_orders;
	for (const auto &kv : _ships) {
		const Ship &s = kv.second;
		if (s.id == NO_ID || s.id != kv.first || s.org == NO_ID ||
			!valid_kind_range(static_cast<int32_t>(s.loc), 1, 3) ||
			!valid_kind_range(static_cast<int32_t>(s.order.phase), 0, 6) ||
			!valid_kind_range(static_cast<int32_t>(s.order.blocked), 0, 8)) {
			error = "validate_ship";
			return false;
		}
		ShipProfile p;
		p.org = s.org;
		p.cruise_speed = s.cruise_speed;
		p.sensor_range = s.sensor_range;
		p.weapon_reach = s.weapon_reach;
		p.collision_radius = s.collision_radius;
		p.shield_max = s.shield_max;
		p.shield = s.shield;
		p.shield_regen_per_sec = s.shield_regen_per_sec;
		p.shield_delay_steps = s.shield_delay_steps;
		p.heat_max = s.heat_max;
		p.heat = s.heat;
		p.heat_cool_per_sec = s.heat_cool_per_sec;
		p.jump_range_hops = s.jump_range_hops;
		if (!validate_ship_profile_values(p) || !std::isfinite(s.heat) || !std::isfinite(s.shield) ||
			!std::isfinite(s.x) || !std::isfinite(s.y) || !std::isfinite(s.vx) || !std::isfinite(s.vy) ||
			!std::isfinite(s.traj_x) || !std::isfinite(s.traj_y) || !std::isfinite(s.traj_vx) ||
			!std::isfinite(s.traj_vy)) {
			error = "validate_ship_profile";
			return false;
		}
		if (s.location_version < 0 || s.traj_version < 0 || s.order_version < 0 || s.action_seq < 0 ||
			s.resource_tick < 0 || s.resource_tick > _now || s.last_damage_tick < -1 || s.last_damage_tick > _now) {
			error = "validate_ship_versions";
			return false;
		}
		if (s.pilot != NO_ID) {
			const Person *pilot = find_person(s.pilot);
			if (!pilot || pilot->kind != PersonKind::ABOARD || pilot->ship != s.id) {
				error = "validate_ship_pilot";
				return false;
			}
		}
		const Order &o = s.order;
		if (o.phase != OrderPhase::NONE && o.phase != OrderPhase::CANCELLED) {
			if (o.id == NO_ID || !seen_orders.insert(o.id).second || o.id >= _next_order_id) {
				error = "validate_order_id";
				return false;
			}
		}
		if (o.dest_station != NO_ID) {
			const Station *dest = find_station(o.dest_station);
			if (!dest || !find_well(dest->well) || (o.dest_well != NO_ID && o.dest_well != dest->well)) {
				error = "validate_order_destination";
				return false;
			}
		}
		if (o.fallback_station != NO_ID) {
			const Station *fb = find_station(o.fallback_station);
			const Station *dest = find_station(o.dest_station);
			if (!fb || !dest || fb->well != dest->well) {
				error = "validate_order_fallback";
				return false;
			}
		}
		bool listed_undock = _undock_waiting.find(s.id) != _undock_waiting.end();
		if (s.loc == LocationKind::BERTH) {
			const Station *st = find_station(s.station);
			if (!st || s.well != NO_ID || s.berth < 0 || s.berth >= st->berth_capacity ||
				st->berths[static_cast<size_t>(s.berth)] != s.id || s.traj_valid) {
				error = "validate_ship_berth";
				return false;
			}
			if (o.phase == OrderPhase::WAIT_UNDOCK) {
				if (!listed_undock) {
					error = "validate_ship_undock_waiting";
					return false;
				}
			} else if (listed_undock) {
				error = "validate_ship_undock_waiting";
				return false;
			}
			if (o.phase != OrderPhase::NONE && o.phase != OrderPhase::WAIT_UNDOCK && o.phase != OrderPhase::COMPLETED &&
				o.phase != OrderPhase::CANCELLED) {
				error = "validate_ship_berth_order";
				return false;
			}
		} else if (s.loc == LocationKind::FLYING) {
			const Well *w = find_well(s.well);
			if (!w || s.station != NO_ID || s.berth != -1 || listed_undock ||
				!std::binary_search(w->ships.begin(), w->ships.end(), s.id)) {
				error = "validate_ship_flying";
				return false;
			}
			if (s.traj_valid != (w->layer == Layer::L3)) {
				error = "validate_ship_trajectory_layer";
				return false;
			}
			if (s.traj_end_tick < -1 || s.traj_start_tick > _now) {
				error = "validate_ship_trajectory";
				return false;
			}
			if (o.phase == OrderPhase::WAIT_UNDOCK || o.phase == OrderPhase::TRANSIT) {
				error = "validate_ship_flying_order";
				return false;
			}
			if (o.phase == OrderPhase::DOCKING) {
				const Station *dest = find_station(o.dest_station);
				if (!dest || dest->well != w->id) {
					error = "validate_ship_docking";
					return false;
				}
			}
			if (o.phase == OrderPhase::TO_GATE) {
				const Gate *gate = find_gate(o.gate);
				if (!gate || gate->well != w->id || o.dest_well == NO_ID) {
					error = "validate_ship_to_gate";
					return false;
				}
			}
		} else if (s.loc == LocationKind::TRANSIT) {
			if (s.well != NO_ID || s.station != NO_ID || s.berth != -1 || s.traj_valid || s.transit_serial < 1 ||
				s.arrive_tick < s.depart_tick || s.arrival_hold_steps < 0 || !find_well(s.from_well) ||
				!find_well(s.to_well)) {
				error = "validate_ship_transit";
				return false;
			}
			if (s.transit_waiting) {
				if (s.transit_suspended || s.arrive_tick > _now ||
					_arrival_waiting.find(s.id) == _arrival_waiting.end()) {
					error = "validate_ship_arrival_waiting";
					return false;
				}
			} else if (_arrival_waiting.find(s.id) != _arrival_waiting.end()) {
				error = "validate_ship_arrival_waiting";
				return false;
			}
			if (o.phase != OrderPhase::TRANSIT && o.phase != OrderPhase::CANCELLED && o.phase != OrderPhase::NONE &&
				o.phase != OrderPhase::COMPLETED) {
				error = "validate_ship_transit_order";
				return false;
			}
			if (o.phase == OrderPhase::TRANSIT && o.dest_well == NO_ID) {
				error = "validate_ship_transit_order";
				return false;
			}
		}
	}
	// 人员：唯一位置与引用
	for (const auto &kv : _persons) {
		const Person &p = kv.second;
		if (p.id == NO_ID || p.id != kv.first || !valid_kind_range(static_cast<int32_t>(p.kind), 0, 3) || p.room < 0 ||
			p.location_version < 0 || p.activity_version < 0 || !std::isfinite(p.x) || !std::isfinite(p.y)) {
			error = "validate_person";
			return false;
		}
		if (p.kind == PersonKind::ABOARD) {
			if (!find_ship(p.ship) || p.station != NO_ID || p.well != NO_ID || p.busy) {
				error = "validate_person_aboard";
				return false;
			}
		} else if (p.kind == PersonKind::STATION) {
			if (!find_station(p.station) || p.ship != NO_ID || p.well != NO_ID ||
				(p.busy && p.busy_until_tick <= _now)) {
				error = "validate_person_station";
				return false;
			}
			if (!p.busy && p.busy_until_tick != 0) {
				error = "validate_person_station_busy";
				return false;
			}
		} else if (p.kind == PersonKind::WELL_ENTITY) {
			if (!find_well(p.well) || p.ship != NO_ID || p.station != NO_ID || p.busy) {
				error = "validate_person_well";
				return false;
			}
		} else if (p.ship != NO_ID || p.station != NO_ID || p.well != NO_ID || p.busy) {
			error = "validate_person_none";
			return false;
		}
	}
	// 事件队列：唯一 ID、单调、引用与版本
	for (size_t i = 0; i < _events.size(); ++i) {
		const PendingEvent &ev = _events[i];
		if (ev.id == NO_ID || ev.id >= _next_event_id || ev.due_tick <= _now ||
			!valid_kind_range(static_cast<int32_t>(ev.kind), 1, 4)) {
			error = "validate_event";
			return false;
		}
		if (i > 0 && (ev.due_tick < _events[i - 1].due_tick ||
					  (ev.due_tick == _events[i - 1].due_tick && ev.id <= _events[i - 1].id))) {
			error = "validate_event_order";
			return false;
		}
		if (ev.kind == EventKind::PERSON_WAKE) {
			const Person *p = find_person(ev.person);
			if (!p || p->kind != PersonKind::STATION || !p->busy || p->location_version != ev.location_version ||
				p->activity_version != ev.aux || p->busy_until_tick != ev.due_tick) {
				error = "validate_event_person";
				return false;
			}
		} else if (ev.kind == EventKind::DOCK_ARRIVAL || ev.kind == EventKind::GATE_ARRIVAL) {
			// 到期事件可能已被改派/拦截/物理靠泊作废而仍留在队列等待到期丢弃；这里只校验引用存在。
			if (!find_ship(ev.ship)) {
				error = "validate_event_arrival";
				return false;
			}
		} else if (ev.kind == EventKind::JUMP_COMPLETE) {
			const Ship *s = find_ship(ev.ship);
			if (!s || s->loc != LocationKind::TRANSIT || s->transit_serial != ev.aux ||
				s->location_version != ev.location_version || s->arrive_tick != ev.due_tick || s->transit_suspended ||
				s->arrive_tick < 0 || s->transit_serial >= _next_transit_serial) {
				error = "validate_event_jump";
				return false;
			}
		}
	}
	for (Id id : _dock_waiting) {
		const Ship *s = find_ship(id);
		if (!s || s->loc != LocationKind::FLYING || s->order.phase != OrderPhase::DOCKING) {
			error = "validate_dock_waiting";
			return false;
		}
		const Well *w = find_well(s->well);
		if (!w || w->layer != Layer::L3) {
			error = "validate_dock_waiting_layer";
			return false;
		}
	}
	for (Id id : _arrival_waiting) {
		const Ship *s = find_ship(id);
		if (!s || s->loc != LocationKind::TRANSIT || !s->transit_waiting || s->transit_suspended) {
			error = "validate_arrival_waiting";
			return false;
		}
	}
	for (Id id : _undock_waiting) {
		const Ship *s = find_ship(id);
		if (!s || s->loc != LocationKind::BERTH || s->order.phase != OrderPhase::WAIT_UNDOCK) {
			error = "validate_undock_waiting";
			return false;
		}
	}
	for (Id id : _retired_ships) {
		if (id == NO_ID || _ships.find(id) != _ships.end()) {
			error = "validate_retired";
			return false;
		}
	}
	for (const auto &kv : _rng_states) {
		if (kv.first.first == NO_ID) {
			error = "validate_rng";
			return false;
		}
	}
	return true;
}

bool WorldSimulation::load_text(const std::string &text) {
	WorldSimulation loaded;
	std::string error;
	if (!parse_text(text, loaded, error)) {
		fail(Status::STALE_SNAPSHOT, "invalid_snapshot");
		return false;
	}
	uint64_t next_epoch = _epoch + 1;
	if (next_epoch == 0) {
		next_epoch = 1;
	}
	*this = std::move(loaded);
	rebuild_indices();
	_epoch = next_epoch;
	_writer_token = 0;
	_writer_id = NO_ID;
	ok();
	return true;
}

} // namespace world
