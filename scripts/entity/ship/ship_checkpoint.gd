extends RefCounted

## 舰体和武器字段由战场与来宾存档共用。来宾记录不含光束端点，恢复时保留原有数值限幅。
static func capture(ship: Ship, entity_id: String, guest_record: bool = false) -> Dictionary:
	var weapons: Array = []
	for slot in ship.weapon_slots:
		if not is_instance_valid(slot) or not is_instance_valid(slot.weapon):
			weapons.append({})
			continue
		var weapon: Weapon = slot.weapon
		var laser := weapon as LaserWeapon
		var row := {
			"ammo": weapon.ammo,
			"cooldown_left": weapon.cooldown_left,
			"can_fire": weapon.can_fire,
			"regen_bank": weapon._ammo_regen_bank,
			"sustain_left": float(laser.get("_sustain_left")) if laser != null else 0.0,
			"damage_accum": float(laser.get("_damage_accum")) if laser != null else 0.0,
			"firing_team": int(laser.get("_firing_team_id")) if laser != null else -1,
		}
		if laser != null and not guest_record:
			var beam := laser.export_battle_beam()
			row["beam_target"] = beam.get("target_position", Vector2.ZERO)
			row["pulse_serial"] = int(beam.get("pulse_serial", 0))
		weapons.append(row)
	return {
		"entity_id": entity_id,
		"name": String(ship.name),
		"team": ship.team_id,
		"position": ship.position,
		"rotation": ship.rotation,
		"rotation_node": ship.rotation_node.rotation if is_instance_valid(ship.rotation_node) else 0.0,
		"velocity": ship.velocity,
		"hp": ship.hp,
		"shield": ship.shield,
		"since_last_hit": ship._since_last_hit,
		"cooling_remaining": ship.cooling_remaining,
		"overheated": ship.overheated,
		"weapons_armed": ship.weapons_armed,
		"weapons": weapons,
	}


static func restore_body(ship: Ship, row: Dictionary, guest_record: bool = false) -> void:
	if not guest_record or row.get("position") is Vector2:
		ship.position = row.get("position", ship.position)
	ship.rotation = float(row.get("rotation", ship.rotation))
	if ship.rotation_node != null:
		ship.rotation_node.rotation = float(row.get("rotation_node", ship.rotation_node.rotation))
	if not guest_record or row.get("velocity") is Vector2:
		ship.velocity = row.get("velocity", ship.velocity)
	var hp := int(row.get("hp", ship.hp))
	var shield := float(row.get("shield", ship.shield))
	var since_last_hit := float(row.get("since_last_hit", ship._since_last_hit))
	var cooling := float(row.get("cooling_remaining", ship.cooling_remaining))
	ship.hp = clampi(hp, 0, ship.hp_max) if guest_record else hp
	ship.shield = clampf(shield, 0.0, ship.shield_max) if guest_record else shield
	ship._since_last_hit = maxf(0.0, since_last_hit) if guest_record else since_last_hit
	ship.cooling_remaining = clampf(cooling, 0.0, ship.heat_capacity) if guest_record else cooling
	ship.overheated = bool(row.get("overheated", ship.overheated))
	ship.weapons_armed = bool(row.get("weapons_armed", ship.weapons_armed))


static func restore_weapons(ship: Ship, rows: Variant, guest_record: bool = false) -> void:
	if not rows is Array:
		return
	for i in mini(rows.size(), ship.weapon_slots.size()):
		var row: Variant = rows[i]
		if not row is Dictionary or row.is_empty():
			continue
		var slot := ship.weapon_slots[i]
		if not is_instance_valid(slot) or not is_instance_valid(slot.weapon):
			continue
		var weapon: Weapon = slot.weapon
		weapon.ammo = clampi(int(row.get("ammo", weapon.ammo)), 0, weapon.max_ammo)
		var cooldown := float(row.get("cooldown_left", weapon.cooldown_left))
		weapon.cooldown_left = maxf(0.0, cooldown) if guest_record else cooldown
		weapon.can_fire = bool(row.get("can_fire", weapon.can_fire))
		weapon._ammo_regen_bank = float(row.get("regen_bank", weapon._ammo_regen_bank))
		if weapon is LaserWeapon:
			(weapon as LaserWeapon).restore_battle_state(
				float(row.get("sustain_left", 0.0)),
				float(row.get("damage_accum", 0.0)),
				int(row.get("firing_team", -1)),
				Vector2.ZERO if guest_record else row.get("beam_target", Vector2.ZERO) as Vector2,
				-1 if guest_record else int(row.get("pulse_serial", -1)))
