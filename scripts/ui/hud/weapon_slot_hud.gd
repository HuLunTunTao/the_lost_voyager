class_name WeaponSlotHud
extends VBoxContainer

enum State { READY, COOLDOWN, DRY, PAINTING, LOCKED }

var prompt_text: String = ""
var weapon_name: String = ""
var shots: int = 0
var state: State = State.READY

@onready var _prompt: Label = $Top/Prompt
@onready var _name: Label = $Top/Name
@onready var _shots: Label = $Top/Shots
@onready var _ammo_bar: ProgressBar = $AmmoBar
@onready var _cd_bar: ProgressBar = $CdBar


func refresh(prompt: String, weapon: Weapon) -> void:
	prompt_text = prompt
	if weapon == null:
		weapon_name = ""
		shots = 0
		state = State.DRY
		_apply_visuals(Color(0.5, 0.5, 0.5, 1.0), 0.0, 0.0)
		return
	var raw: Variant = weapon.get("display_name")
	weapon_name = String(raw) if raw else ""
	var lock_text := ""
	if weapon is MissileWeapon:
		lock_text = (weapon as MissileWeapon).lock_status_text()
		if not lock_text.is_empty():
			weapon_name = "%s %s" % [weapon_name, lock_text]
	shots = 0
	if weapon.ammo_cost > 0:
		shots = int(weapon.ammo / weapon.ammo_cost)
	var ammo_ratio := 0.0
	if weapon.max_ammo > 0:
		ammo_ratio = float(weapon.ammo) / float(weapon.max_ammo)
	var tint := Color(0.55, 0.58, 0.65, 1.0)
	if "color" in weapon:
		tint = weapon.color
	if weapon.ammo < weapon.ammo_cost:
		state = State.DRY
		_apply_visuals(tint, ammo_ratio, 0.0)
		return
	if not weapon.can_fire:
		state = State.COOLDOWN
		var cd_ratio := 0.0
		if weapon.cooldown > 0.0:
			cd_ratio = clampf(weapon.cooldown_left / weapon.cooldown, 0.0, 1.0)
		_apply_visuals(tint, ammo_ratio, cd_ratio)
		return
	if lock_text == "瞄准中":
		state = State.PAINTING
		_apply_visuals(tint, ammo_ratio, 0.0)
		return
	if lock_text == "已锁定":
		state = State.LOCKED
		_apply_visuals(tint, ammo_ratio, 0.0)
		return
	state = State.READY
	_apply_visuals(tint, ammo_ratio, 0.0)


func _apply_visuals(tint: Color, ammo_ratio: float, cd_ratio: float) -> void:
	if _prompt == null:
		return
	_prompt.text = prompt_text
	_name.text = weapon_name
	_shots.text = str(shots)
	_ammo_bar.value = ammo_ratio * 100.0
	var fill := _ammo_bar.get_theme_stylebox("fill").duplicate() as StyleBoxFlat
	if fill:
		fill.bg_color = tint
		_ammo_bar.add_theme_stylebox_override("fill", fill)
	# 始终占位，避免 CD 条显隐把下面的行顶来顶去。
	_cd_bar.value = cd_ratio * 100.0
	match state:
		State.READY:
			modulate = Color.WHITE
			_prompt.modulate = Color.WHITE
		State.COOLDOWN:
			modulate = Color(0.72, 0.72, 0.78, 1.0)
			_prompt.modulate = Color(0.7, 0.75, 0.85, 1.0)
		State.DRY:
			modulate = Color(1.0, 0.42, 0.42, 1.0)
			_prompt.modulate = Color(1.0, 0.55, 0.55, 1.0)
		State.PAINTING:
			modulate = Color(1.0, 0.82, 0.78, 1.0)
			_prompt.modulate = Color(1.0, 0.45, 0.32, 1.0)
		State.LOCKED:
			modulate = Color(1.0, 0.7, 0.7, 1.0)
			_prompt.modulate = Color(1.0, 0.22, 0.18, 1.0)
