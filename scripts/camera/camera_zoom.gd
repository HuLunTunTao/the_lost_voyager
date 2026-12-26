extends RefCounted

## 镜头缩放共享参数与平滑公式；RPG 飞行相机与三阵营混战观察相机共用同一套手感。
const MIN: float = 1.0
const MAX: float = 2.8
const STEP: float = 1.14
const SMOOTH: float = 10.0
const EPSILON: float = 0.0005


static func clamp_zoom(value: float) -> float:
	if not is_finite(value):
		return MIN
	return clampf(value, MIN, MAX)


static func smooth(current: float, target: float, delta: float, speed: float = SMOOTH) -> float:
	return lerpf(current, target, 1.0 - exp(-speed * delta))
