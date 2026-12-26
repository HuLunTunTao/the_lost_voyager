class_name ShipAmmoHud
extends CanvasLayer

@export var subject: Node:
	set(value):
		subject = value
		_bind_enemy_indicator()
		set_process(subject != null)
		if is_node_ready():
			refresh()

@onready var vitality: VitalityHud = $Root/VBox/Vitality
@onready var slot_rows: Array[WeaponSlotHud] = [
	$Root/VBox/Slot0,
	$Root/VBox/Slot1,
	$Root/VBox/Slot2,
	$Root/VBox/Slot3,
]
@onready var heat_row: HeatRowHud = $Root/VBox/Heat
@onready var _enemy_indicator: EnemyIndicator = $EnemyIndicator


func _ready() -> void:
	_bind_enemy_indicator()
	set_process(subject != null)
	refresh()


func _bind_enemy_indicator() -> void:
	if not is_node_ready():
		return
	if _enemy_indicator:
		_enemy_indicator.bind_unit(subject as Node2D if subject is Node2D else null)


func _process(_delta: float) -> void:
	if subject == null:
		set_process(false)
		return
	refresh()


func refresh() -> void:
	if not is_node_ready():
		return
	var live := _live_subject()
	var is_ship := live is Ship
	var armed := (live as Ship).weapons_armed if is_ship else true
	var missile: MissileWeapon
	for i in slot_rows.size():
		var weapon: Weapon = null
		if live != null and "weapon_slots" in live:
			var slots: Array = live.weapon_slots
			if i < slots.size() and is_instance_valid(slots[i]):
				weapon = slots[i].weapon if slots[i].get("weapon") else null
		if armed and weapon is MissileWeapon:
			missile = weapon
		slot_rows[i].refresh(InputPrompt.slot_label(i), weapon)
		slot_rows[i].visible = armed and (weapon != null or is_ship)
	$MissileLockMarker.follow(missile.lock_target if missile and missile.has_lock() else null)
	$LockPaint.visible = missile != null and missile.is_painting
	if $LockPaint.visible:
		var canvas := get_viewport().get_canvas_transform()
		$LockPaint.points = PackedVector2Array([canvas * missile.paint_from, canvas * missile.paint_to])
	if vitality:
		vitality.refresh(live)
	if heat_row == null:
		return
	heat_row.visible = is_ship
	if is_ship:
		var live_ship := live as Ship
		heat_row.refresh(live_ship.heat_ratio, live_ship.overheated)
	else:
		heat_row.refresh(0.0, false)


func _live_subject() -> Node:
	if is_instance_valid(subject):
		return subject
	if subject != null:
		subject = null
	return null


