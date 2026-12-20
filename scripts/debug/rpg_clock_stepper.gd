extends RefCounted
## 调试/测试只发真实时钟的秒级脉冲；不写账本、库存或时钟内部字段。
const MAX_SECONDS := 1200

static func until(state: UniverseState, condition: Callable, limit: int, owner: Node = null) -> Dictionary:
	if not OS.is_debug_build() or not state or not condition.is_valid() or limit < 0 or limit > MAX_SECONDS:
		return {"ok":false,"reason":&"invalid","elapsed":0}
	if is_instance_valid(owner) and owner.is_processing():
		return {"ok":false,"reason":&"live_clock","elapsed":0}
	var start := state.clock.seconds
	for _second in range(limit + 1):
		if bool(condition.call(state)):
			return {"ok":true,"reason":&"reached","elapsed":state.clock.seconds-start}
		if _second == limit:
			break
		state.advance_time(1.0)
	return {"ok":false,"reason":&"limit","elapsed":state.clock.seconds-start}
