class_name GameClock
extends RefCounted

## 独立的世界时钟；只负责时间本身，经济与治理通过信号订阅周期。
signal second_elapsed
signal cycle_ending
signal cycle_started(cycle: int)

const PERIOD := 12
var cycle := 0
var seconds := 0
var remainder := 0.0


func advance(delta: float) -> void:
	if not is_finite(delta) or delta <= 0.0:
		return
	remainder += delta
	while remainder >= 1.0:
		remainder -= 1.0
		seconds += 1
		second_elapsed.emit()
		if seconds % PERIOD == 0:
			cycle_ending.emit()
			cycle += 1
			cycle_started.emit(cycle)


func cycle_progress() -> float:
	return clampf((float(seconds % PERIOD) + remainder) / float(PERIOD), 0.0, 1.0)


func cycle_progress_percent() -> int:
	return mini(99, floori(cycle_progress() * 100.0))
