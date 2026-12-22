#include "godot/candidate/combat_candidate_query.h"

#include "godot/shared/combat_support.h"
#include "godot/shared/interface_names.h"
#include <cmath>
#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <limits>
#include <unordered_set>
#include <utility>

// 三帧共享候选成员，位置、死亡和换队仍按炮台扫描时刻判断。边界严格小于射程。
// NOLINTNEXTLINE(bugprone-easily-swappable-parameters) 与名册查询一致，按阵营、半径绑定具名参数。
godot::Object *CombatCandidateQuery::nearest_station_ship(const godot::Array &ships, godot::Vector2 origin,
														  int64_t team, double radius) {
	if (!origin.is_finite() || !std::isfinite(radius) || radius < 0)
		return nullptr;
	double best = radius * radius;
	uint64_t target = 0;
	for (int64_t i = 0; i < ships.size(); ++i) {
		auto *ship = godot::Object::cast_to<godot::Node2D>(npc::validated_object(ships[i]));
		if (!ship)
			continue;
		const double distance = origin.distance_squared_to(ship->get_global_position());
		if (!(distance < best))
			continue;
		const auto handle = npc::id(ship);
		if (npc::boolean(ship, npc::symbols().is_dead) ||
			npc::integer(npc::resolve(handle), npc::symbols().team_id) == team || !npc::resolve(handle))
			continue;
		best = distance;
		target = handle;
	}
	return npc::resolve(target);
}

// 全场感知不遍历 129×129 个格子。只对可能更近的单位查阵营、存活及原注册顺序。
godot::Object *CombatCandidateQuery::nearest_combatant(const godot::Array &units, const godot::Dictionary &entries,
													   godot::Vector2 origin, int64_t team, godot::Object *except,
													   double radius) {
	if (!origin.is_finite() || !std::isfinite(radius) || radius < 0)
		return nullptr;
	double best = radius * radius;
	uint64_t target = 0;
	int64_t best_order = std::numeric_limits<int64_t>::max();
	for (int64_t i = 0; i < units.size(); ++i) {
		auto *node = godot::Object::cast_to<godot::Node2D>(npc::validated_object(units[i]));
		if (!node || node == except)
			continue;
		const double distance = origin.distance_squared_to(node->get_global_position());
		if (!(distance < best || (target && distance == best)))
			continue;
		const auto handle = npc::id(node);
		if (npc::integer(node, npc::symbols().team_id) == team || !npc::live(npc::resolve(handle)))
			continue;
		const godot::Variant entry = entries.get(handle, godot::Variant());
		if (entry.get_type() != godot::Variant::DICTIONARY)
			continue;
		const int64_t order = godot::Dictionary(entry).get("order", 0);
		if (distance == best && order >= best_order)
			continue;
		best_order = order;
		best = distance;
		target = handle;
	}
	return npc::resolve(target);
}

void CombatCandidateQuery::_bind_methods() {
	godot::ClassDB::bind_static_method(
		"CombatCandidateQuery",
		godot::D_METHOD("nearest_combatant", "units", "entries", "origin", "team", "except", "radius"),
		&CombatCandidateQuery::nearest_combatant);
	godot::ClassDB::bind_static_method("CombatCandidateQuery",
									   godot::D_METHOD("nearest_station_ship", "ships", "origin", "team", "radius"),
									   &CombatCandidateQuery::nearest_station_ship);
	godot::ClassDB::bind_method(godot::D_METHOD("get_last_error"), &CombatCandidateQuery::get_last_error);
	godot::ClassDB::bind_method(godot::D_METHOD("replace_snapshot", "ids", "cells"),
								&CombatCandidateQuery::replace_snapshot);
	godot::ClassDB::bind_method(godot::D_METHOD("query", "from", "radius"), &CombatCandidateQuery::query);
	godot::ClassDB::bind_method(godot::D_METHOD("query_into", "from", "radius", "out"),
								&CombatCandidateQuery::query_into);
	godot::ClassDB::bind_method(godot::D_METHOD("apply_updates", "ids", "cells", "operations"),
								&CombatCandidateQuery::apply_updates);
}

bool CombatCandidateQuery::apply_updates(const godot::PackedInt64Array &ids, const godot::PackedInt32Array &cells,
										 const godot::PackedInt32Array &operations) {
	_last_error = _ready ? ErrorCode::INVALID_INPUT : ErrorCode::NOT_READY;
	if (!_ready || cells.size() % 2 != 0 || ids.size() != cells.size() / 2 || operations.size() != ids.size()) {
		return false;
	}
	_updates.clear();
	_updates.reserve(static_cast<std::size_t>(ids.size()));
	for (int64_t i = 0; i < ids.size(); ++i) {
		if (operations[i] != 0 && operations[i] != 1) {
			return false;
		}
		_updates.push_back(
			{static_cast<combat::CandidateOperation>(operations[i]), {cells[i * 2], cells[i * 2 + 1]}, ids[i]});
	}
	if (!_index.apply_updates(_updates)) {
		_last_error = ErrorCode::INDEX_ERROR;
		return false;
	}
	_last_error = ErrorCode::OK;
	return true;
}

bool CombatCandidateQuery::replace_snapshot(const godot::PackedInt64Array &ids, const godot::PackedInt32Array &cells) {
	_last_error = ErrorCode::INVALID_INPUT;
	if (cells.size() % 2 != 0 || ids.size() != cells.size() / 2) {
		return false;
	}
	std::unordered_set<int64_t> seen;
	for (int64_t i = 0; i < ids.size(); ++i) {
		if (ids[i] == 0 || !seen.insert(ids[i]).second) {
			return false;
		}
	}
	combat::CombatCandidateIndex next;
	const auto *id = ids.ptr();
	const auto *cell = cells.ptr();
	for (int64_t i = 0; i < ids.size(); ++i) {
		if (!next.append({cell[i * 2], cell[i * 2 + 1]}, id[i]))
			return false;
	}
	_index = std::move(next);
	_ready = true;
	_last_error = ErrorCode::OK;
	return true;
}

godot::Dictionary CombatCandidateQuery::query(godot::Vector2 from, double radius) {
	godot::Dictionary result;
	result["ok"] = false;
	result["status"] = "not_ready";
	if (!_ready) {
		result["error"] = "candidate index not ready";
		return result;
	}
	const auto status = _index.query_status({from.x, from.y}, radius, _scratch);
	if (status != combat::CandidateQueryStatus::OK) {
		result["status"] =
			status == combat::CandidateQueryStatus::INVALID_INPUT ? "invalid_input" : "unsupported_range";
		result["error"] = "invalid or unsupported candidate query";
		return result;
	}
	if (_output.resize(static_cast<int64_t>(_scratch.size())) != godot::OK) {
		result["status"] = "output_failure";
		result["error"] = "candidate output allocation failed";
		return result;
	}
	// 指针仅在本次写入中借用；引擎容器以 COW 保持前一次返回结果不变。
	if (!_scratch.empty()) {
		std::copy(_scratch.begin(), _scratch.end(), _output.ptrw());
	}
	result["ok"] = true;
	result["status"] = "ok";
	result["ids"] = _output;
	return result;
}

int64_t CombatCandidateQuery::query_into(godot::Vector2 from, double radius, godot::Array out) {
	if (!_ready) {
		return static_cast<int64_t>(QueryStatus::NOT_READY);
	}
	// Array 按引用共享；拒绝只读或其他元素类型，避免引擎报错或写入途中发生对象转换。
	const auto element_type = out.get_typed_builtin();
	if (out.is_read_only() || (element_type != godot::Variant::NIL && element_type != godot::Variant::INT)) {
		return static_cast<int64_t>(QueryStatus::OUTPUT_FAILURE);
	}
	const auto status = _index.query_status({from.x, from.y}, radius, _scratch);
	if (status != combat::CandidateQueryStatus::OK) {
		return static_cast<int64_t>(status == combat::CandidateQueryStatus::INVALID_INPUT
										? QueryStatus::INVALID_INPUT
										: QueryStatus::UNSUPPORTED_RANGE);
	}
	if (_scratch.size() > static_cast<std::size_t>(std::numeric_limits<int64_t>::max()) ||
		out.resize(static_cast<int64_t>(_scratch.size())) != godot::OK) {
		return static_cast<int64_t>(QueryStatus::OUTPUT_FAILURE);
	}
	for (std::size_t i = 0; i < _scratch.size(); ++i) {
		out[static_cast<int64_t>(i)] = _scratch[i];
	}
	return static_cast<int64_t>(QueryStatus::OK);
}

godot::String CombatCandidateQuery::get_last_error() const {
	switch (_last_error) {
	case ErrorCode::INVALID_INPUT:
		return "invalid_input";
	case ErrorCode::NOT_READY:
		return "not_ready";
	case ErrorCode::INDEX_ERROR:
		return "index_error";
	default:
		return godot::String();
	}
}

bool CombatCandidateQuery::query_ids(godot::Vector2 from, double radius, std::vector<int64_t> &out) {
	return _ready && _index.query_status({from.x, from.y}, radius, out) == combat::CandidateQueryStatus::OK;
}
