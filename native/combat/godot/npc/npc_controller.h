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
	int get_mode() const;
	// 空串表示成功；非法输入与晚期输出拒绝分别处理，调用方不得盲目重试。
	godot::String get_last_error() const;
};
