extends RefCounted

## 多井战斗无头测试共用的小工具：固定指令驾驶员、舰船/配装工厂。

const SHIP_SCENE := preload("res://scene/entity/ship/ship.tscn")
const STATION_SCENE := preload("res://scene/entity/building/space_station.tscn")


class FixedPilot extends Pilot:
	## 每步原样返回指定指令，用于不依赖 AI 的确定性武器验收。
	func _init() -> void:
		command = ShipCommand.new()


static func make_command(aim: Vector2 = Vector2.RIGHT) -> ShipCommand:
	var cmd := ShipCommand.new()
	cmd.aim_direction = aim
	return cmd


static func make_pilot(cmd: ShipCommand = null) -> FixedPilot:
	var pilot := FixedPilot.new()
	if cmd != null:
		pilot.command = cmd
	return pilot


static func make_ship(
	team: int,
	pos: Vector2,
	ship_name: String,
	pilot: Pilot = null,
	loadout: ShipLoadout = null,
	armed: bool = false
) -> Ship:
	var ship := SHIP_SCENE.instantiate() as Ship
	ship.name = ship_name
	ship.team_id = team
	ship.position = pos
	ship.use_player_pilot = false
	ship.npc_profile = null
	ship.weapons_armed = armed
	ship.infinite_ammo = false
	ship.overheat_disabled = true
	if pilot != null:
		ship.assigned_pilot = pilot
	if loadout != null:
		ship.loadout = loadout
	return ship


static func make_loadout(
	hp: int = 500,
	shield: float = 0.0,
	kinetic_resist: float = 0.0,
	energy_resist: float = 0.0,
	explosive_resist: float = 0.0
) -> ShipLoadout:
	var loadout := ShipLoadout.make_default()
	loadout.hp_max = hp
	loadout.shield_max = shield
	loadout.shield_regen_delay = 999.0
	loadout.shield_regen_per_sec = 0.0
	loadout.kinetic_resist = kinetic_resist
	loadout.energy_resist = energy_resist
	loadout.explosive_resist = explosive_resist
	return loadout


static func make_missile_def(copy_from: WeaponLoadout = null) -> WeaponLoadout:
	var def: WeaponLoadout = copy_from.duplicate(true) if copy_from != null else WeaponLoadout.new()
	def.kind = WeaponLoadout.Kind.MISSILE
	def.size = WeaponLoadout.Size.MEDIUM
	def.damage = 30
	def.bullet_speed = 420
	def.max_range = 900.0
	def.cooldown = 1.0
	def.max_ammo = 10
	def.ammo_cost = 1
	def.ammo_regen_per_sec = 0.0
	def.damage_type = CombatDamage.Type.EXPLOSIVE
	def.display_name = "测试导弹"
	return def


static func count_events(host: BattlefieldHost, filter: Dictionary = {}) -> int:
	var count := 0
	for event in host.get_damage_events():
		var ok := true
		for key in filter:
			if event.get(key) != filter[key]:
				ok = false
				break
		if ok:
			count += 1
	return count


static func sum_field(events: Array, field: String) -> float:
	var total := 0.0
	for event in events:
		total += float(event.get(field, 0.0))
	return total


static func events_for(host: BattlefieldHost, target: Object, source_kind: StringName = &"") -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if target == null:
		return out
	var id := target.get_instance_id()
	for event in host.get_damage_events():
		if int(event["target_id"]) != id:
			continue
		if not source_kind.is_empty() and StringName(event["source_kind"]) != source_kind:
			continue
		out.append(event)
	return out
