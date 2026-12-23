class_name ShipCommand
extends RefCounted

## 本帧对舰船的输入意图。Pilot 写入，Ship 读取。
var aim_direction: Vector2 = Vector2.RIGHT
var thrusting: bool = false
## 推进强度（0～1）；非模拟输入默认满推力，以兼容 NPC 和旧调用方。
var thrust_strength: float = 1.0
## 反向喷气强度（0～1）。有输入时优先于前进，持续按住可在停稳后倒车。
var brake_strength: float = 0.0
## 仅消除惯性，取消此前的倒车阶段；停稳后不再反向加速。
var brake_only: bool = false
var fire_slots: Array[bool]
## 本帧按住。导弹用这个画锁定线；其它武器仍看 fire_slots 的按下沿。
var fire_held: Array[bool]


func _init() -> void:
	fire_slots = [false, false, false, false]
	fire_held = [false, false, false, false]
