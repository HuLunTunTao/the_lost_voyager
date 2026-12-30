#pragma once

#include <array>
#include <cstdint>
#include <godot_cpp/classes/physics_ray_query_parameters2d.hpp>
#include <godot_cpp/classes/random_number_generator.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <memory>

// 主线程驾驶员决策；跨帧实体仅保存 ObjectID，场景与武器仍由现有脚本执行。
class NpcController : public godot::RefCounted {
	GDCLASS(NpcController, godot::RefCounted)
public:
	struct Impl;

private:
	std::unique_ptr<Impl> _impl;
	enum class ErrorCode : uint8_t { OK, INVALID_INPUT, NOT_READY, OUTPUT_CHANGED, OUTPUT_FAILURE };
	ErrorCode _last_error = ErrorCode::NOT_READY;

protected:
	static void _bind_methods();

public:
	NpcController();
	~NpcController();
	bool setup(godot::Object *profile, godot::Object *rng, const godot::String &initial);
	bool poll(godot::Object *ship, godot::Object *context, godot::Object *command, double delta, bool block_beams);
	// 商船只需局部导航，无需初始化战斗状态机。
	godot::Vector2 avoid_motion(godot::Object *ship, godot::Vector2 desired);
	void notify_hit();
	bool transition(const godot::String &state);
	godot::Dictionary inspect() const;
	// 检查点：对象引用只以持久实体键（battle_entity_id）表示，不写入临时节点 ID。
	godot::Dictionary snapshot_state() const;
	// 从检查点恢复；refs 为持久实体键 -> 重建后的节点。不存在/死亡/敌对校验失败的引用清理为 0。
	bool restore_state(const godot::Dictionary &data, godot::Object *ship, const godot::Dictionary &refs);
	int get_mode() const;
	// 空串表示成功；非法输入与晚期输出拒绝分别处理，调用方不得盲目重试。
	godot::String get_last_error() const;
};
