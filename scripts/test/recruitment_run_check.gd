extends "res://scripts/test/automated_check_tree.gd"

## 验收首页入口、街机二级页、首波、清波强化、掉落效果、结算入榜、留言与返回排行。

const _Assert := preload("res://scripts/test/check_assert.gd")
const ArcadeLeaderboard := preload("res://scripts/arcade/arcade_leaderboard.gd")

var _failures: PackedStringArray = []
var _ground: RecruitmentGround
var _arcade_page: Control


func _initialize() -> void:
	# 本检查会写入并清空街机排行榜；没有隔离用户目录就直接失败，避免碰到日常战绩。
	if OS.get_environment("VOYAGER_TEST_USER_DIR_ISOLATED") != "1":
		_failures.append("请用隔离用户目录运行本检查")
		_finish()
		return
	ArcadeLeaderboard.clear()
	var home := load("res://scene/ui/page/start_page.tscn") as PackedScene
	var game := load("res://scene/ground/recruitment_ground.tscn") as PackedScene
	if home == null or game == null:
		_failures.append("home or game scene missing")
		_finish()
		return
	var page := home.instantiate() as Control
	root.add_child(page)
	current_scene = page
	_Assert.keep(not (page.get_node_or_null("Content/Stage/MenuScroll/MenuList/ChallengeButton") == null), "challenge entry missing", _failures)
	(page.get_node("Content/Stage/MenuScroll/MenuList/ChallengeButton") as Button).pressed.emit()
	_check_arcade_route.call_deferred()


func _check_arcade_route() -> void:
	for i in 12:
		await process_frame
		_arcade_page = current_scene as Control
		if _arcade_page != null and _arcade_page.name == "ArcadePage":
			break
	if _arcade_page == null or _arcade_page.name != "ArcadePage":
		_failures.append("challenge button did not open the arcade page")
		_finish()
		return
	_Assert.keep(_arcade_page.get_node_or_null("Content/Body/ListPanel/ListBox/ListScroll/Rows") != null
		and _arcade_page.get_node_or_null("Content/SummaryPanel/SummaryRow/Best/Value") != null,
		"arcade ranking list or summary missing", _failures)
	_Assert.keep(_arcade_page._empty_state.visible and _arcade_page._records.is_empty(),
		"arcade page should start with an empty ranking", _failures)
	_Assert.keep(_arcade_page._detail_title.text == "战绩详情" and _arcade_page._comment_text.text == "暂无留言",
		"empty ranking should show placeholder detail", _failures)
	var start_button := _arcade_page.get_node_or_null("Content/Footer/StartButton") as Button
	_Assert.keep(start_button != null and start_button.text == "开始挑战", "arcade start button missing", _failures)
	if start_button != null:
		start_button.pressed.emit()
	_check_route.call_deferred()


func _check_route() -> void:
	for i in 12:
		await process_frame
		_ground = current_scene as RecruitmentGround
		if _ground != null:
			break
	if _ground == null:
		_failures.append("arcade start button did not open the game")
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
	_Assert.keep(ArcadeLeaderboard.count() == 0, "unfinished run should not be recorded", _failures)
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
	_Assert.keep(PlayerInputService.has_open_modal(),
		"upgrade overlay should block flight input", _failures)
	_ground._on_upgrade_selected("hull")
	_Assert.keep(not PlayerInputService.has_open_modal(),
		"closing upgrade overlay should release modal input", _failures)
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
			# 结算瞬间仍按住推进：先登记引擎声源，再在同一帧触发 _finish 冻结飞船。
			player._set_thrust_audio(true)
			_ground._finish(true, "五波全清！")
			await process_frame
			await process_frame
	_Assert.keep(not (int(_ground.get("_state")) != RecruitmentGround.RunState.FINISHED), "final wave did not finish the run", _failures)
	_Assert.keep(not (int(_ground.get("_kills")) != 31), "unexpected total kill count", _failures)
	_Assert.keep(hud._title.text == "挑战胜利" and hud._hint.text.begins_with("五波全清！"),
		"final victory title or subtitle missing", _failures)
	_Assert.keep(hud._stats_panel.visible and hud._stats_row.get_child_count() >= 9,
		"final victory stats missing", _failures)
	_Assert.keep(not hud._exit_button.visible and not hud._zoom_button.visible and not hud._top_bar._nav.visible,
		"result overlay should hide top bar actions", _failures)
	_Assert.keep(PlayerInputService.has_open_modal()
		and PlayerInputService.current_mode() == PlayerInputService.InputMode.UI_MODAL,
		"result overlay should block flight input", _failures)
	_Assert.keep(AudioManager.music.state == &"victory", "victory cue", _failures)
	# 冻结后的飞船不能残留在推进声源登记里，也不能被音频服务反复重新分配并重播引擎起音。
	var world := AudioManager.world
	var player_id := player.get_instance_id()
	_Assert.keep(not JetAudio._owner_thrusting.has(player_id),
		"finished ship kept thrust audio registration", _failures)
	var start_before: int = world.times.get("startself", -2)
	await create_timer(1.1).timeout
	_Assert.keep(not JetAudio._owner_thrusting.has(player_id) and not world.slots.has(player_id),
		"finished ship re-entered engine audio slots", _failures)
	_Assert.keep(int(world.times.get("startself", -2)) == start_before,
		"finished ship kept replaying engine start sound", _failures)
	# 通关自动入榜，结算面板显示得分、名次与留言输入框。
	var records := ArcadeLeaderboard.list_records()
	_Assert.keep(records.size() == 1, "finished run was not recorded", _failures)
	var record: Dictionary = records[0] if not records.is_empty() else {}
	var expected_score := ArcadeLeaderboard.compute_score(5, 31, true, float(record.get("time_left_seconds", 0)))
	_Assert.keep(bool(record.get("won", false)) and int(record.get("waves_cleared", 0)) == 5
		and int(record.get("total_waves", 0)) == 5 and int(record.get("kills", 0)) == 31
		and int(record.get("played_at", 0)) > 0 and int(record.get("elapsed_seconds", 0)) > 0,
		"recorded run missing time, waves or kills", _failures)
	_Assert.keep(int(record.get("score", 0)) == expected_score and expected_score > 8000,
		"recorded score mismatch", _failures)
	_Assert.keep(int(record.get("time_left_seconds", 0)) > 0 and hud._stat_score.text == str(expected_score),
		"result score not shown", _failures)
	_Assert.keep(hud._record_note.visible and hud._record_note.text == "已记录 · 新纪录！排行榜第 1 名",
		"result leaderboard rank missing", _failures)
	_Assert.keep(hud._comment_row.visible and hud._comment_input.editable and not hud._comment_submit.disabled,
		"result comment input missing", _failures)
	hud._comment_input.text = "五波全清测试留言"
	hud._comment_input.text_submitted.emit(hud._comment_input.text)
	records = ArcadeLeaderboard.list_records()
	_Assert.keep(not records.is_empty() and String(records[0].get("comment", "")) == "五波全清测试留言",
		"comment was not saved to the leaderboard", _failures)
	_Assert.keep(hud._record_note.text == "留言已保存 · 新纪录！排行榜第 1 名" and hud._comment_submit.text == "已保存",
		"comment save feedback missing", _failures)
	# 触控链路：点入留言框后不该直接弹被遮住的键盘，而是打开顶部编辑条并预填当前留言。
	PlayerInputService.set_prompt_device(InputPrompt.Device.TOUCH)
	hud._comment_input.grab_focus()
	await process_frame
	await process_frame
	_Assert.keep(hud._touch_editor.visible and not hud._comment_input.has_focus()
		and hud._touch_comment_input.text == "五波全清测试留言"
		and hud._touch_comment_count.text == "8/%d" % ArcadeLeaderboard.MAX_COMMENT_LENGTH,
		"touch comment editor should open on focus with existing comment and count", _failures)
	_Assert.keep(hud.comment_text() == "五波全清测试留言", "touch comment editor text not committed to HUD", _failures)
	hud._touch_comment_input.text = "触控留言测试"
	hud._on_touch_comment_done()
	await process_frame
	records = ArcadeLeaderboard.list_records()
	_Assert.keep(not hud._touch_editor.visible and not records.is_empty()
		and String(records[0].get("comment", "")) == "触控留言测试",
		"touch comment editor did not save and close", _failures)
	PlayerInputService.set_prompt_device(InputPrompt.Device.KEYBOARD)
	hud._comment_input.text = "五波全清测试留言"
	hud._comment_input.text_submitted.emit(hud._comment_input.text)
	# 再玩一次：留言仍然保留；超时失败也会作为第二局入榜。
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
		_Assert.keep(not PlayerInputService.has_open_modal(),
			"replay should release the result overlay modal", _failures)
		replayed.set("_time_left", 0.0)
		for _i in 5:
			await process_frame
			if int(replayed.get("_state")) == RecruitmentGround.RunState.FINISHED:
				break
		_Assert.keep(not (int(replayed.get("_state")) != RecruitmentGround.RunState.FINISHED), "three-minute limit did not end the run", _failures)
		_Assert.keep(AudioManager.music.state == &"defeat", "defeat cue", _failures)
		records = ArcadeLeaderboard.list_records()
		_Assert.keep(records.size() == 2 and bool(records[0].get("won", false)) and not bool(records[1].get("won", false))
			and String(records[0].get("comment", "")) == "五波全清测试留言",
			"defeat run or comment persistence mismatch", _failures)
		var defeat_hud := replayed.player_hud as RecruitmentHud
		_Assert.keep(defeat_hud._record_note.text == "已记录 · 排行榜第 2 名" and defeat_hud._stat_score.text == "0",
			"defeat result rank or score missing", _failures)
		defeat_hud.home_requested.emit()
	var back_to_arcade: Control
	for i in 12:
		await process_frame
		back_to_arcade = current_scene as Control
		if back_to_arcade != null and back_to_arcade.name == "ArcadePage":
			break
	if back_to_arcade == null or back_to_arcade.name != "ArcadePage":
		_failures.append("result leaderboard button did not return to the ArcadePage")
	else:
		_Assert.keep(back_to_arcade._records.size() == 2, "arcade page did not reload the ranking", _failures)
		_Assert.keep(back_to_arcade._best_value.text == str(expected_score) and back_to_arcade._runs_value.text == "2"
			and back_to_arcade._wins_value.text == "1" and back_to_arcade._fastest_value.text != "-",
			"arcade summary mismatch", _failures)
		_Assert.keep(back_to_arcade._comment_text.text == "五波全清测试留言"
			and back_to_arcade._detail_title.text == "第 1 名 · 挑战胜利",
			"arcade detail did not show the saved comment", _failures)
		_Assert.keep(back_to_arcade._row_buttons.size() == 2 and not back_to_arcade._empty_state.visible
			and back_to_arcade._list_scroll.visible,
			"arcade ranking rows missing", _failures)
		back_to_arcade._row_buttons[1].pressed.emit()
		_Assert.keep(back_to_arcade._detail_title.text == "第 2 名 · 挑战失败"
			and back_to_arcade._comment_text.text == "暂无留言",
			"selecting another row did not update the detail", _failures)
		back_to_arcade._back_button.pressed.emit()
	for i in 12:
		await process_frame
		if current_scene != null and current_scene.name == "StartPage":
			break
	_Assert.keep(not (current_scene == null or current_scene.name != "StartPage"), "arcade back button did not return to the start page", _failures)
	if current_scene != null and current_scene.name == "StartPage":
		var description := current_scene.get_node("Content/Stage/MenuScroll/MenuList/ChallengeButton/Description") as Label
		_Assert.keep(description.text.contains("上局 0 分"), "start page arcade summary missing", _failures)
	ArcadeLeaderboard.clear()
	_finish()


func _finish() -> void:
	ArcadeLeaderboard.clear()
	if _failures.is_empty():
		print("recruitment_run_check: OK")
		finish_check(0)
	else:
		for line in _failures:
			push_error("recruitment_run_check: " + line)
		finish_check(1)
