extends Node

## 战场服务的唯一权威 60Hz 时钟驱动：挂在 RpgBattleHosts 容器下，随场景切换常驻。
## 只调用 service.step(state, delta)（内部按整数 1/60 累积成绝对 tick）；
## 若世界运行时已接管时钟（service.externally_driven = true）则本驱动不推进任何井。

var service_ref: WeakRef
var state_ref: WeakRef


func _physics_process(delta: float) -> void:
	var service: Variant = service_ref.get_ref() if service_ref != null else null
	if service == null or not is_instance_valid(service):
		return
	if bool(service.get("externally_driven")):
		return
	var state: Variant = state_ref.get_ref() if state_ref != null else null
	# 会话强制唯一权威时钟：直接跟随 UniverseState.absolute_tick()（由 GameClock 换算的 60Hz 绝对步）。
	if state != null and state is Object and (state as Object).has_method(&"absolute_tick"):
		service.advance_clock(state, int((state as Object).call(&"absolute_tick")))
		return
	service.step(state, delta)
