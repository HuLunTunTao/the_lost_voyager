extends RefCounted

# 总线、线性增益、最远距离、同类最短间隔（毫秒）、素材变体。
const FIELD := preload("res://resource/sound/gate/field.ogg")
const EVENTS := {
	&"gate_open": [&"Environment", 0.32, 1550.0, 700, [preload("res://resource/sound/gate/open.ogg")]],
	&"gate_close": [&"Environment", 0.3, 1550.0, 700, [preload("res://resource/sound/gate/close.ogg")]],
	&"gate_ready": [&"Environment", 0.14, 1550.0, 700, [preload("res://resource/sound/gate/ready.ogg")]],
	&"gate_transit": [&"Environment", 0.34, 1550.0, 700, [preload("res://resource/sound/gate/transit.ogg")]],
	&"gate_arrival": [&"Environment", 0.26, 1550.0, 700, [preload("res://resource/sound/gate/arrival.ogg")]],
	&"distant": [&"Engine", 0.19, 2300.0, 110, [
		preload("res://resource/sound/engine/distant.ogg")
	]],
	&"pass": [&"Engine", 0.19, 2300.0, 110, [
		preload("res://resource/sound/engine/pass.ogg")
	]],
	&"start": [&"Engine", 0.19, 2300.0, 110, [
		preload("res://resource/sound/engine/start.ogg")
	]],
	&"stop": [&"Engine", 0.19, 2300.0, 110, [
		preload("res://resource/sound/engine/stop.ogg")
	]],
	&"thrust": [&"Engine", 0.19, 2300.0, 110, [
		preload("res://resource/sound/engine/thrust.ogg")
	]],
	&"burst": [&"Explosion", 0.45, 4300.0, 65, [
		preload("res://resource/sound/explosion/burst.ogg"),
		preload("res://resource/sound/explosion/burst2.ogg"),
		preload("res://resource/sound/explosion/burst3.ogg")
	]],
	&"ship": [&"Explosion", 0.45, 6000.0, 65, [
		preload("res://resource/sound/explosion/ship.ogg"),
		preload("res://resource/sound/explosion/ship2.ogg"),
		preload("res://resource/sound/explosion/ship3.ogg")
	]],
	&"break": [&"Impact", 0.24, 1500.0, 55, [
		preload("res://resource/sound/impact/break.ogg"),
		preload("res://resource/sound/impact/break2.ogg"),
		preload("res://resource/sound/impact/break3.ogg")
	]],
	&"hurt": [&"Impact", 0.24, 1500.0, 55, [
		preload("res://resource/sound/impact/hurt.ogg"),
		preload("res://resource/sound/impact/hurt2.ogg"),
		preload("res://resource/sound/impact/hurt3.ogg")
	]],
	&"metal": [&"Impact", 0.24, 1500.0, 55, [
		preload("res://resource/sound/impact/metal.ogg"),
		preload("res://resource/sound/impact/metal2.ogg"),
		preload("res://resource/sound/impact/metal3.ogg")
	]],
	&"shield": [&"Impact", 0.24, 1500.0, 55, [
		preload("res://resource/sound/impact/shield.ogg"),
		preload("res://resource/sound/impact/shield2.ogg"),
		preload("res://resource/sound/impact/shield3.ogg")
	]],
	&"back": [&"UI", 0.14, 0.0, 55, [
		preload("res://resource/sound/ui/back.ogg")
	]],
	&"click": [&"UI", 0.14, 0.0, 55, [
		preload("res://resource/sound/ui/click.ogg")
	]],
	&"error": [&"UI", 0.14, 0.0, 55, [
		preload("res://resource/sound/ui/error.ogg")
	]],
	&"reward": [&"UI", 0.14, 0.0, 55, [
		preload("res://resource/sound/ui/reward.ogg")
	]],
	&"tick": [&"UI", 0.055, 0.0, 55, [
		preload("res://resource/sound/ui/tick.ogg")
	]],
	&"cannon": [&"Weapon", 0.27, 2600.0, 38, [
		preload("res://resource/sound/weapon/cannon.ogg"),
		preload("res://resource/sound/weapon/cannon2.ogg"),
		preload("res://resource/sound/weapon/cannon3.ogg")
	]],
	&"heavy": [&"Weapon", 0.27, 2600.0, 38, [
		preload("res://resource/sound/weapon/heavy.ogg"),
		preload("res://resource/sound/weapon/heavy2.ogg"),
		preload("res://resource/sound/weapon/heavy3.ogg")
	]],
	&"laser": [&"Weapon", 0.27, 2600.0, 38, [
		preload("res://resource/sound/weapon/laser.ogg"),
		preload("res://resource/sound/weapon/laser2.ogg"),
		preload("res://resource/sound/weapon/laser3.ogg")
	]],
	&"melee": [&"Weapon", 0.27, 2600.0, 38, [
		preload("res://resource/sound/weapon/melee.ogg"),
		preload("res://resource/sound/weapon/melee2.ogg"),
		preload("res://resource/sound/weapon/melee3.ogg")
	]],
	&"missile": [&"Weapon", 0.27, 2600.0, 38, [
		preload("res://resource/sound/weapon/missile.ogg"),
		preload("res://resource/sound/weapon/missile2.ogg"),
		preload("res://resource/sound/weapon/missile3.ogg")
	]],
	&"plasma": [&"Weapon", 0.27, 2600.0, 38, [
		preload("res://resource/sound/weapon/plasma.ogg"),
		preload("res://resource/sound/weapon/plasma2.ogg"),
		preload("res://resource/sound/weapon/plasma3.ogg")
	]],
}
