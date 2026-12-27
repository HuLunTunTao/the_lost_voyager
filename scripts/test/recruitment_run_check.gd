extends "res://scripts/test/automated_check_tree.gd"

## 验收首页入口、首波、清波强化、掉落效果与结算。

const _Assert := preload("res://scripts/test/check_assert.gd")

var _failures: PackedStringArray = []
var _ground: RecruitmentGround


func _initialize() -> void:
	var home := load("res://scene/ui/page/start_page.tscn") as PackedScene
	var game := load("res://scene/ground/recruitment_ground.tscn") as PackedScene
	if home == null or game == null:
		_failures.append("home or game scene missing")
		_finish()
		return
	var page := home.instantiate() as Control
	root.add_child(page)
	current_scene = page
	_Assert.keep(not (page.get_node_or_null("Content/ChallengeButton") == null), "challenge entry missing", _failures)
	(page.get_node("Content/ChallengeButton") as Button).pressed.emit()
	_check_route.call_deferred()


func _check_route() -> void:
	for i in 12:
		await process_frame
		_ground = current_scene as RecruitmentGround
		if _ground != null:
			break
	if _ground == null:
		_failures.append("challenge button did not open the game")
		_finish()
		return
	_run_check.call_deferred()


func _run_check() -> void:
	await process_frame
	_Assert.keep(AudioManager.music.state == &"battle", "wave one music", _failures)
	var player := _ground.get_node("PlayerShip") as Ship
	var enemies := _ground.get_node("Enemies") as Node2D
	var hud := _ground.player_hud as RecruitmentHud
	_Assert.keep(player is BattlecruiserShip, "player is not the battlecruiser", _failures)
	_Assert.keep(not (player.hp_max != 1500 or player.hp != 1500), "player HP loadout not applied", _failures)
	_Assert.keep(is_equal_approx(player.shield_max, 90.0), "player shield %s, expected 90" % player.shield_max, _failures)
	_Assert.keep(is_equal_approx(player.loadout.heat_per_second, 14.0), "player heat rate %s, expected 14.0" % player.loadout.heat_per_second, _failures)
	_Assert.keep(is_equal_approx(player.loadout.cooling_per_second, 50.0), "player cooling %s, expected 50.0" % player.loadout.cooling_per_second, _failures)
	var q := player.weapon_slots[0].weapon
	var e := player.weapon_slots[2].weapon
	_Assert.keep(q != null and q.get("damage") == 58 and is_equal_approx(q.cooldown, 0.3) and q.max_ammo == 72 and is_equal_approx(q.ammo_regen_per_sec, 4.0), "Q loadout was not applied once from the tres", _failures)
	_Assert.keep(e != null and e.get("damage") == 48 and is_equal_approx(e.cooldown, 0.45), "E loadout was not applied once from the tres", _failures)
	_Assert.keep(player.weapon_slots[1].weapon is MissileWeapon, "W missile missing", _failures)
	var disk := load("res://resource/ship/recruitment_battlecruiser_loadout.tres") as ShipLoadout
	_Assert.keep(player.loadout != disk and player.loadout.weapons[0] != disk.weapons[0], "run loadout aliases the tres or its Q weapon", _failures)
	_Assert.keep(not (player.get_node("Pilot") is not PlayerMousePilot), "manual player pilot missing", _failures)
	_Assert.keep(not (player.weapon_slots[0].weapon == null or not (player.weapon_slots[3].weapon is LaserWeapon)), "battlecruiser weapons not equipped", _failures)
	_Assert.keep(not (player.loadout.weapons[3].kind != WeaponLoadout.Kind.LASER), "B weapon loadout is not laser", _failures)
	_Assert.keep(not (_ground.get_node_or_null("CelestialLayer/PlanetParallax/SpacePlanet") == null or _ground.get_node_or_null("CelestialLayer/StarParallax/SpaceStar") == null), "earth or sun background missing", _failures)
	_Assert.keep(not (_ground.get_node_or_null("Camera2D") == null), "arena follow camera missing", _failures)
	_Assert.keep(not (hud == null or hud.subject != player), "player HUD not bound", _failures)
	_Assert.keep(hud != null and hud._exit_button != null and hud._exit_button.visible and hud._exit_button.text == "退出挑战",
		"challenge exit button missing", _failures)
	_Assert.keep(hud != null and hud._top_bar != null and hud._top_bar._location_label.text == "三分钟挑战"
		and hud._top_bar._quest_label.text.begins_with("第 1 波"),
		"arcade top bar did not reuse the RPG top bar slots", _failures)
	_Assert.keep(hud != null and (hud.get_node("Root/VBox") as Control).offset_top >= 112.0,
		"arcade ship status HUD overlaps the top bar", _failures)
	_Assert.keep(not (int(_ground.get("_wave")) != 1 or int(_ground.get("_remaining")) != 2), "first wave not spawned", _failures)
	for child in enemies.get_children():
		var enemy := child as Ship
		_Assert.keep(not (enemy.npc_profile.flee_hp_ratio != 0.0 or enemy.npc_profile.attack_style != NpcProfile.AttackStyle.BOLD), "enemy is not committed to attack", _failures)
		_Assert.keep(not (enemy.global_position.length() >= RecruitmentGround.ARENA_RADIUS), "enemy spawned outside the arena", _failures)
	player.global_position = Vector2(1000.0, 0.0)
	player.velocity = Vector2(100.0, 0.0)
	_ground._keep_ship_in_arena(player)
	_Assert.keep(not (player.global_position.length() > RecruitmentGround.ARENA_RADIUS - player.hull_radius() + 0.1 or player.velocity.x > 0.1), "arena boundary did not contain the player", _failures)
	player.global_position = Vector2.ZERO
	player.velocity = Vector2.ZERO
	player.global_position = Vector2(220.0, 0.0)
	for _i in 24:
		await physics_frame
		await process_frame
	var camera := _ground.get_node("Camera2D") as Camera2D
	_Assert.keep(not (camera.global_position.distance_to(player.global_position) > 20.0),
		"arcade camera did not follow the player", _failures)
	player.global_position = Vector2.ZERO
	player.velocity = Vector2.ZERO
	var released_ship := Ship.new()
	released_ship.free()
	_ground._keep_ship_in_arena(released_ship)
	var damage_before := player.loadout.weapons[0].damage
	var pickup_scene := load("res://scene/entity/item/recruitment_pickup.tscn") as PackedScene
	var pickup := pickup_scene.instantiate() as RecruitmentPickup
	pickup.kind = RecruitmentPickup.Kind.ATTACK
	pickup.amount = 0.1
	pickup.position = player.global_position
	pickup.picked.connect(_ground._on_pickup_collected)
	_ground.get_node("Pickups").add_child(pickup)
	for i in 3:
		await physics_frame
	_Assert.keep(not (player.loadout.weapons[0].damage <= damage_before), "attack pickup collision did not increase damage", _failures)
	var q_weapon := player.weapon_slots[0].weapon
	q_weapon.ammo = 3
	q_weapon.cooldown_left = 0.17
	q_weapon._ammo_regen_bank = 0.4
	_ground._apply_weapon_modifiers()
	_Assert.keep(q_weapon.ammo == 3, "upgrade reset ammo to %s" % q_weapon.ammo, _failures)
	_Assert.keep(is_equal_approx(q_weapon.cooldown_left, 0.17), "upgrade reset cooldown_left to %s" % q_weapon.cooldown_left, _failures)
	_Assert.keep(is_equal_approx(q_weapon._ammo_regen_bank, 0.4), "upgrade reset ammo regen bank to %s" % q_weapon._ammo_regen_bank, _failures)
	_Assert.keep(disk.weapons[0].damage == 58, "upgrade leaked into the tres Q damage", _failures)
	player.hp = 100
	_ground._on_pickup_collected(RecruitmentPickup.Kind.HEAL, 48.0)
	_Assert.keep(not (player.hp != 148), "heal pickup did not restore HP", _failures)
	for child in enemies.get_children():
		(child as Ship).hit(100000)
	_Assert.keep(not (int(_ground.get("_state")) != RecruitmentGround.RunState.WAVE_CLEARED),
		"cleared wave did not enter the clear prompt state", _failures)
	_Assert.keep(hud != null and hud._banner_root != null and hud._banner_root.visible
		and hud._banner_title.text == "第 1 波已肃清", "wave clear text prompt missing", _failures)
	_Assert.keep(not hud._overlay.visible, "upgrade overlay appeared before the 0.5s prompt delay", _failures)
	await create_timer(RecruitmentGround.WAVE_CLEAR_SECONDS + 0.1).timeout
	_Assert.keep(not (int(_ground.get("_state")) != RecruitmentGround.RunState.CHOOSING),
		"cleared wave did not offer upgrade after the prompt", _failures)
	_Assert.keep(hud._overlay.visible and hud._modal_root.visible and not hud._banner_root.visible,
		"upgrade overlay not shown after the prompt", _failures)
	_ground._on_upgrade_selected("hull")
	_Assert.keep(not (player.hp_max != 1590 or int(_ground.get("_wave")) != 2), "upgrade or next wave failed", _failures)
	for wave in range(2, 6):
		var track: StringName = [&"battle", &"surge", &"surge", &"boss"][wave - 2]
		_Assert.keep(AudioManager.music.state == track, "music wave %d" % wave, _failures)
		for child in enemies.get_children():
			var enemy := child as Ship
			if enemy != null and not enemy.is_dead:
				enemy.hit(100000)
		if wave < 5:
			_Assert.keep(not (int(_ground.get("_state")) != RecruitmentGround.RunState.WAVE_CLEARED),
				"wave %d clear prompt missing" % wave, _failures)
			_ground.set("_clear_left", 0.0)
			await process_frame
			await process_frame
			_Assert.keep(not (int(_ground.get("_state")) != RecruitmentGround.RunState.CHOOSING),
				"wave %d did not offer upgrade after the prompt" % wave, _failures)
			_Assert.keep(AudioManager.music.state == &"orbit", "upgrade interlude", _failures)
			_ground._on_upgrade_selected("attack")
		else:
			_Assert.keep(not (int(_ground.get("_state")) != RecruitmentGround.RunState.WAVE_CLEARED),
				"final wave did not show the clear prompt", _failures)
			_Assert.keep(hud._banner_root.visible and hud._banner_title.text == "五波全清！",
				"final wave clear prompt missing", _failures)
			await create_timer(RecruitmentGround.WAVE_CLEAR_SECONDS + 0.1).timeout
	_Assert.keep(not (int(_ground.get("_state")) != RecruitmentGround.RunState.FINISHED), "final wave did not finish the run", _failures)
	_Assert.keep(not (int(_ground.get("_kills")) != 31), "unexpected total kill count", _failures)
	_Assert.keep(hud._title.text == "挑战胜利" and hud._hint.text.begins_with("五波全清！"),
		"final victory title or subtitle missing", _failures)
	_Assert.keep(hud._stats_panel.visible and hud._stats_row.get_child_count() >= 7,
		"final victory stats missing", _failures)
	_Assert.keep(not hud._exit_button.visible and not hud._zoom_button.visible and not hud._top_bar._nav.visible,
		"result overlay should hide top bar actions", _failures)
	_Assert.keep(AudioManager.music.state == &"victory", "victory cue", _failures)
	var previous_id := _ground.get_instance_id()
	hud.replay_requested.emit()
	var replayed: RecruitmentGround
	for i in 12:
		await process_frame
		replayed = current_scene as RecruitmentGround
		if replayed != null and replayed.get_instance_id() != previous_id:
			break
	if replayed == null or replayed.get_instance_id() == previous_id or int(replayed.get("_wave")) != 1:
		_failures.append("replay button did not restart the run")
	else:
		replayed.set("_time_left", 0.0)
		for _i in 5:
			await process_frame
			if int(replayed.get("_state")) == RecruitmentGround.RunState.FINISHED:
				break
		_Assert.keep(not (int(replayed.get("_state")) != RecruitmentGround.RunState.FINISHED), "three-minute limit did not end the run", _failures)
		_Assert.keep(AudioManager.music.state == &"defeat", "defeat cue", _failures)
		(replayed.player_hud as RecruitmentHud).home_requested.emit()
	for i in 12:
		await process_frame
		if current_scene != null and current_scene.name == "StartPage":
			break
	_Assert.keep(not (current_scene == null or current_scene.name != "StartPage"), "result home button did not return to the Page", _failures)
	_finish()


func _finish() -> void:
	if _failures.is_empty():
		print("recruitment_run_check: OK")
		finish_check(0)
	else:
		for line in _failures:
			push_error("recruitment_run_check: " + line)
		finish_check(1)
