class_name NpcProfile
extends Resource

enum Personality { NORMAL, AGGRESSIVE, DEFENSIVE, COWARD }
enum AttackStyle { NORMAL, BOLD }
enum Duty { FREE, GUARD }

@export var personality: Personality = Personality.NORMAL
## 普通进攻重视武器理想距离；大胆进攻会压近并提高持续施压意愿
@export var attack_style: AttackStyle = AttackStyle.NORMAL
## GUARD 是职责，不是性格；任何性格都可承担保护任务
@export var duty: Duty = Duty.FREE
## 主动追击半径；DEFENSIVE 只在此半径内应战
@export var engage_radius: float = 900.0
## 离「家」/保护对象超过此距离就回头（DEFENSIVE / GUARD 用）
@export var leash_radius: float = 400.0
## HP 低于此比例进入 FLEE（NORMAL=0.15，COWARD=0.7）
@export var flee_hp_ratio: float = 0.15
## FLEE 后 HP 回到此比例以上，或脱离威胁 N 秒才回战，避免阈值边缘抖动
@export var flee_exit_hp_ratio: float = 0.5
@export var flee_safe_seconds: float = 4.0
## 剩余散热余量低于此比例不再主动追击，只滑行 / 转向开火
@export var low_cooling_ratio: float = 0.2
## 目标速度上限，避免常数阻尼下无限加速
@export var max_speed: float = 350.0
## 大胆进攻的压近比例与防撞下限
@export var bold_range_multiplier: float = 0.65
@export var minimum_safe_range: float = 80.0
## 手感参数：瞄准抖动（度）、决策频率（Hz）
@export var aim_noise_deg: float = 3.0
@export var decision_hz: float = 6.0
## 保护行为：在保护对象与威胁连线上、距保护对象多远站位
@export var guard_offset: float = 90.0


func effective_engage_radius() -> float:
	if personality == Personality.AGGRESSIVE:
		return engage_radius * 1.5
	return engage_radius


func hp_ratio_of(ship: Ship) -> float:
	if ship == null or ship.hp_max <= 0:
		return 1.0
	return float(ship.hp) / float(ship.hp_max)


## HP 低于进入线才逃；等于阈值不进入，避免贴线抖动。
static func should_enter_flee(hp_ratio: float, flee_hp_ratio: float) -> bool:
	return hp_ratio < flee_hp_ratio


## 离开逃跑：HP 回到退出线，或已安全足够久。进入/退出双阈值构成滞回。
static func should_exit_flee(
		hp_ratio: float,
		flee_exit_hp_ratio: float,
		flee_safe_seconds: float,
		safe_elapsed: float
	) -> bool:
	if hp_ratio >= flee_exit_hp_ratio:
		return true
	if safe_elapsed >= flee_safe_seconds:
		return true
	return false
