extends "res://scripts/test/counted_check_tree.gd"

var _deaths := 0


func _run() -> void:
	var host := Node2D.new()
	root.add_child(host)
	current_scene = host
	var armor := ShipLoadout.new()
	armor.energy_resist = 0.5
	var turret := preload("res://scene/entity/building/station_turret.tscn").instantiate() as StationTurret
	for unit in [Building.new(), turret]:
		host.add_child(unit)
		unit.armor = armor
		var initial: int = unit.hp
		unit.hit(5.0, CombatDamage.Type.ENERGY)
		check(unit.hp == initial - 3, "能量减免后应四舍五入")
		unit.hit(0.6)
		unit.hit(-3.0)
		check(unit.hp == initial - 4, "环境伤不吃甲，负伤害不能回血")
		unit.free()
	var ship := preload("res://scene/entity/ship/multiplayer_ship.tscn").instantiate() as MultiplayerShip
	ship.loadout = ShipLoadout.make_default()
	ship.loadout.shield_max = 20
	ship.loadout.shield_regen_delay = 0
	ship.loadout.shield_regen_per_sec = 10
	host.add_child(ship)
	ship.died.connect(func() -> void: _deaths += 1)
	ship.loadout.kinetic_resist = 0.5
	ship.hit(20, CombatDamage.Type.KINETIC)
	check(ship.shield == 10 and ship.hp == ship.hp_max, "联机舰先减免再扣盾")
	CombatReplay.uses_fixed_tick = true
	ship._process(0.1)
	check(ship.shield == 10, "固定时钟不能在渲染帧重复回血")
	ship._physics_process(0.1)
	check(is_equal_approx(ship.shield, 11.0), "联机物理帧只恢复一次护盾")
	CombatReplay.reset()
	var laser := ship.weapon_slots[1].weapon as LaserWeapon
	laser._do_fire(ship, Vector2.RIGHT, ship.team_id)
	check(laser._beam.is_casting, "激光未开启")
	ship.hit(ship.hp + ship.shield)
	ship.hit(10)
	check(_deaths == 1 and ship.is_dead and ship.is_queued_for_deletion(), "死亡流程应只执行一次")
	check(ship.collision_layer == 0 and not laser._beam.is_casting, "死亡时关闭碰撞与激光")
	check(ship.has_multiplayer_game_over_called and not Global.is_last_game_win, "本机阵亡应判负")
	if failures == 0:
		print("combat_integration_check: OK")
	done("combat_integration_check")
