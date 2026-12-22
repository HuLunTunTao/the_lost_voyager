#pragma once

#include "core/combat_candidate_index.h"

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/vector2.hpp>

class CombatCandidateQuery : public godot::RefCounted {
	GDCLASS(CombatCandidateQuery, godot::RefCounted)

	combat::CombatCandidateIndex _index;
	std::vector<int64_t> _scratch;
	std::vector<combat::CandidateUpdate> _updates;
	godot::PackedInt64Array _output;
	bool _ready = false;
	enum class ErrorCode : uint8_t { OK, INVALID_INPUT, NOT_READY, INDEX_ERROR };
	ErrorCode _last_error = ErrorCode::NOT_READY;

protected:
	static void _bind_methods();

public:
	static godot::Object *nearest_combatant(const godot::Array &units, const godot::Dictionary &entries,
											godot::Vector2 origin, int64_t team, godot::Object *except, double radius);
	static godot::Object *nearest_station_ship(const godot::Array &ships, godot::Vector2 origin, int64_t team,
											   double radius);
	enum class QueryStatus : uint8_t { OK, NOT_READY, INVALID_INPUT, UNSUPPORTED_RANGE, OUTPUT_FAILURE };
	// cells 为交错 x/y；ids 必须唯一非零，输入顺序保持每个桶的原顺序。校验失败保留旧索引。
	bool replace_snapshot(const godot::PackedInt64Array &ids, const godot::PackedInt32Array &cells);
	// 每个 ID 对应 operation 与 x/y，REMOVE=0、APPEND=1；失败保留当前完整索引。
	bool apply_updates(const godot::PackedInt64Array &ids, const godot::PackedInt32Array &cells,
					   const godot::PackedInt32Array &operations);
	godot::String get_last_error() const;
	// 空间查询只支持空间路径及 cell radius ≤64；失败明确返回，绝不截断候选。
	godot::Dictionary query(godot::Vector2 from, double radius);
	// 调用者拥有可写的整数 Array；成功复用输出，失败保留原内容。返回 QueryStatus 的整数值。
	// 原生模拟内部借用同一索引；输出归调用者，回调不会覆盖。
	bool query_ids(godot::Vector2 from, double radius, std::vector<int64_t> &out);
	int64_t query_into(godot::Vector2 from, double radius, godot::Array out);
};
