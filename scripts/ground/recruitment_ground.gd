class_name RecruitmentGround
extends Ground

const ENEMY_SCENE: PackedScene = preload("res://scene/entity/ship/ship.tscn")
const CRUISER_SCENE: PackedScene = preload("res://scene/entity/ship/battlecruiser_ship.tscn")
const PICKUP_SCENE: PackedScene = preload("res://scene/entity/item/recruitment_pickup.tscn")
const AGGRESSIVE_PROFILE: NpcProfile = preload("res://resource/ship/npc/aggressive.tres")
const FlightCameraZoom := preload("res://scripts/camera/flight_camera_zoom.gd")
const AppSettings := preload("res://scripts/ui/external/app_settings.gd")
const ArcadeLeaderboard := preload("res://scripts/arcade/arcade_leaderboard.gd")
const RUN_SECONDS: float = 180.0
const CHOICE_SECONDS: float = 5.0
const WAVE_CLEAR_SECONDS: float = 0.5
const WAVE_COUNTS: Array[int] = [2, 4, 6, 8, 10]
const ARENA_RADIUS: float = 650.0
const SPAWN_RADIUS: float = 380.0

enum RunState { FIGHTING, WAVE_CLEARED, CHOOSING, FINISHED }

@onready var _player: Ship = $PlayerShip
@onready var _enemies: Node2D = $Enemies
@onready var _pickups: Node2D = $Pickups
@onready var _background: SpaceBackground = $BackgroundLayer/SpaceBackground
@onready var _camera: Camera2D = $Camera2D

var _hud: RecruitmentHud
var _camera_zoom := FlightCameraZoom.new()
var _rng := RandomNumberGenerator.new()
var _state: RunState = RunState.FIGHTING
var _time_left: float = RUN_SECONDS
var _choice_left: float = 0.0
var _clear_left: float = 0.0
var _previous_player_position: Vector2
var _wave: int = 0
var _remaining: int = 0
var _kills: int = 0
var _attack_multiplier: float = 1.0
var _cooldown_multiplier: float = 1.0
var _base_damage: Array[int] = []
var _base_cooldown: Array[float] = []
var _offers: Array[Dictionary] = []
var _rush_profile: NpcProfile
var _record_id: int = -1
var _record_rank: int = 0


func _ready() -> void:
	super._ready()
	# 镜头缩放范围与重力井共用 CameraZoom；连续非整数缩放可能让像素精灵线条错相。
	_rng.randomize()
	_rush_profile = AGGRESSIVE_PROFILE.duplicate(true) as NpcProfile
	_rush_profile.personality = NpcProfile.Personality.AGGRESSIVE
	_rush_profile.attack_style = NpcProfile.AttackStyle.BOLD
	_rush_profile.duty = NpcProfile.Duty.FREE
	_rush_profile.flee_hp_ratio = 0.0
	_rush_profile.engage_radius = 1000.0
	_setup_player()
	_hud = player_hud as RecruitmentHud
	if _hud != null:
		_hud.upgrade_selected.connect(_on_upgrade_selected)
		_hud.replay_requested.connect(_on_replay_requested)
		_hud.home_requested.connect(_on_home_requested)
		_hud.comment_submitted.connect(_on_comment_submitted)
	_player.died.connect(_on_player_died)
	if _camera != null:
		_camera.make_current()
		_camera_zoom.bind(_camera, AppSettings.load_arcade_zoom())
		_camera_zoom.changed.connect(_on_camera_zoom_changed)
		_camera.global_position = _player.global_position
		_previous_player_position = _player.global_position
	if _hud != null:
		_hud.zoom_pressed.connect(_camera_zoom.toggle)
		_hud.set_zoom_label(_camera_zoom.label())
	if PlayerInputService != null and not PlayerInputService.mode_changed.is_connected(_on_input_mode_changed):
		PlayerInputService.mode_changed.connect(_on_input_mode_changed)
	if PlayerInputService != null and not PlayerInputService.input_device_changed.is_connected(_on_input_device_changed):
		PlayerInputService.input_device_changed.connect(_on_input_device_changed)
	_spawn_next_wave()
	queue_redraw()


func _exit_tree() -> void:
	AppSettings.save_arcade_zoom(_camera_zoom.target())
	if PlayerInputService != null and PlayerInputService.mode_changed.is_connected(_on_input_mode_changed):
		PlayerInputService.mode_changed.disconnect(_on_input_mode_changed)
	if PlayerInputService != null and PlayerInputService.input_device_changed.is_connected(_on_input_device_changed):
		PlayerInputService.input_device_changed.disconnect(_on_input_device_changed)


func _notification(what: int) -> void:
	if what in [NOTIFICATION_APPLICATION_FOCUS_OUT, NOTIFICATION_APPLICATION_PAUSED, NOTIFICATION_WM_WINDOW_FOCUS_OUT]:
		_camera_zoom.reset_pinch()


func _unhandled_input(event: InputEvent) -> void:
	if _state == RunState.FINISHED:
		return
	if PlayerInputService.current_mode() != PlayerInputService.InputMode.SPACE_FLIGHT:
		return
	if _camera_zoom.handle_input(event):
		get_viewport().set_input_as_handled()


func _on_camera_zoom_changed(_value: float) -> void:
	if _hud != null:
		_hud.set_zoom_label(_camera_zoom.label())


func set_camera_zoom(value: float, smooth: bool = true) -> void:
	_camera_zoom.set_target(value, smooth)


func toggle_camera_zoom() -> void:
	_camera_zoom.toggle()


func camera_zoom_target() -> float:
	return _camera_zoom.target()


func _on_input_mode_changed(_old_mode: PlayerInputService.InputMode, _new_mode: PlayerInputService.InputMode) -> void:
	_camera_zoom.reset_pinch()


func _on_input_device_changed(_device: InputPrompt.Device, _style: InputPrompt.JoyStyle) -> void:
	_camera_zoom.reset_pinch()
	if _hud != null:
		_hud.set_zoom_label(_camera_zoom.label())


func _process(delta: float) -> void:
	super._process(delta)
	# 与 RPG 重力井同一套跟随相机：物理帧之间插值，再按指数平滑靠近。
	if _camera != null and is_instance_valid(_player):
		var target := _previous_player_position.lerp(_player.global_position, Engine.get_physics_interpolation_fraction())
		_camera.global_position = _camera.global_position.lerp(target, minf(1.0, delta * 8.0))
	if _camera != null:
		(_background.material as ShaderMaterial).set_shader_parameter("offset", _camera.global_position)
	_camera_zoom.tick(delta)
	if _state == RunState.FINISHED:
		return
	_time_left = maxf(0.0, _time_left - delta)
	# 清波提示期间不判超时，避免最后一艘敌舰刚击毁却因时间到判负。
	if _time_left <= 0.0 and _state != RunState.WAVE_CLEARED:
		_finish(false, "时间到")
		return
	if _state == RunState.WAVE_CLEARED:
		_clear_left = maxf(0.0, _clear_left - delta)
		if _clear_left <= 0.0:
			if _wave >= WAVE_COUNTS.size():
				_finish(true, "五波全清！")
			else:
				_begin_upgrade_choice()
		_refresh_hud()
		return
	if _state == RunState.CHOOSING:
		_choice_left -= delta
		if _hud != null:
			_hud.update_choice_time(_choice_left)
		if _choice_left <= 0.0 and not _offers.is_empty():
			_on_upgrade_selected(String(_offers[0]["id"]))
	_refresh_hud()


func _physics_process(delta: float) -> void:
	super._physics_process(delta)
	_keep_ship_in_arena(_player)
	for child in _enemies.get_children():
		_keep_ship_in_arena(child)
	# 父节点先于子船执行，记录本次移动前的位置，供相机在两个物理帧之间插值。
	if is_instance_valid(_player):
		_previous_player_position = _player.global_position


func _draw() -> void:
	draw_arc(Vector2.ZERO, ARENA_RADIUS, 0.0, TAU, 128, Color(0.3, 0.65, 1.0, 0.3), 2.0, true)


func _keep_ship_in_arena(candidate: Variant) -> void:
	# 敌舰死亡后会 queue_free；类型检查前先过滤已经失效的引用。
	if not is_instance_valid(candidate) or not (candidate is Ship):
		return
	var ship := candidate as Ship
	if ship.is_dead or ship.is_queued_for_deletion():
		return
	var limit := ARENA_RADIUS - ship.hull_radius()
	var distance := ship.global_position.length()
	if distance <= limit:
		return
	var outward := ship.global_position / distance
	ship.global_position = outward * limit
	var outward_speed := ship.velocity.dot(outward)
	if outward_speed > 0.0:
		ship.velocity -= outward * outward_speed


func _setup_player() -> void:
	# 船体和武器数值在 recruitment_battlecruiser_loadout.tres。
	# Ship._ready 已经按那份资源装配。这里只留一份本局可写的副本，供强化改写。
	var loadout := _player.loadout.duplicate(true) as ShipLoadout
	_player.loadout = loadout
	_base_damage.clear()
	_base_cooldown.clear()
	for definition in loadout.weapons:
		if definition == null:
			_base_damage.append(0)
			_base_cooldown.append(0.0)
			continue
		_base_damage.append(definition.damage)
		_base_cooldown.append(definition.cooldown)


func _spawn_next_wave() -> void:
	_wave += 1
	AudioManager.music.select(&"boss" if _wave == WAVE_COUNTS.size() else (&"surge" if _wave >= 3 else &"battle"), 0.8)
	_state = RunState.FIGHTING
	_remaining = 0
	var count := WAVE_COUNTS[_wave - 1]
	for i in count:
		_spawn_enemy(i, count, false)
	if _wave == WAVE_COUNTS.size():
		_spawn_enemy(count, count + 1, true)
	_refresh_hud()


func _spawn_enemy(index: int, total: int, boss: bool) -> void:
	var packed := CRUISER_SCENE if boss else ENEMY_SCENE
	var enemy := packed.instantiate() as Ship
	if enemy == null:
		return
	enemy.name = "Wave%dEnemy%d" % [_wave, index]
	enemy.team_id = 1
	enemy.use_player_pilot = false
	enemy.npc_profile = _rush_profile
	enemy.infinite_ammo = true
	enemy.overheat_disabled = true
	enemy.hull_tint = Color(1.0, 0.49, 0.51)
	var loadout := enemy.loadout.duplicate(true) as ShipLoadout if boss else ShipLoadout.make_default()
	loadout.hp_max = 760 if boss else 70 + _wave * 22
	loadout.shield_max = 70.0 if boss else 0.0
	for definition in loadout.weapons:
		if definition == null:
			continue
		definition.damage = maxi(4, int(round(float(definition.damage) * (0.05 + 0.015 * _wave))))
		definition.cooldown *= 1.8
	enemy.loadout = loadout
	var angle := TAU * (float(index) + _rng.randf_range(-0.22, 0.22)) / float(total)
	var radius := SPAWN_RADIUS + _rng.randf_range(-45.0, 45.0)
	enemy.position = _player.global_position + Vector2.from_angle(angle) * radius
	enemy.died.connect(_on_enemy_died.bind(enemy))
	_enemies.add_child(enemy)
	_remaining += 1


func _on_enemy_died(enemy: Ship) -> void:
	if _state != RunState.FIGHTING:
		return
	_remaining = maxi(0, _remaining - 1)
	_kills += 1
	_spawn_drop(enemy.global_position)
	if _remaining > 0:
		return
	_begin_wave_clear()


func _spawn_drop(at: Vector2) -> void:
	var kind := -1
	if _kills == 1:
		kind = RecruitmentPickup.Kind.ATTACK
	elif _kills == 3:
		kind = RecruitmentPickup.Kind.HEAL
	else:
		var roll := _rng.randf()
		if roll < (0.35 if _player.hp < _player.hp_max / 2 else 0.2):
			kind = RecruitmentPickup.Kind.HEAL
		elif roll < 0.38:
			kind = RecruitmentPickup.Kind.ATTACK
	if kind < 0:
		return
	var pickup := PICKUP_SCENE.instantiate() as RecruitmentPickup
	pickup.kind = kind as RecruitmentPickup.Kind
	pickup.amount = 48.0 if kind == RecruitmentPickup.Kind.HEAL else 0.1
	pickup.position = at
	pickup.picked.connect(_on_pickup_collected)
	_pickups.add_child(pickup)


func _on_pickup_collected(kind: RecruitmentPickup.Kind, amount: float) -> void:
	if _state == RunState.FINISHED or not is_instance_valid(_player):
		return
	if kind == RecruitmentPickup.Kind.HEAL:
		_player.add_hp(int(amount))
	else:
		_attack_multiplier = minf(2.0, _attack_multiplier + amount)
		_apply_weapon_modifiers()
	_refresh_hud()


func _begin_wave_clear() -> void:
	_state = RunState.WAVE_CLEARED
	_clear_left = WAVE_CLEAR_SECONDS
	_player.invincible = true
	if _hud != null:
		if _wave >= WAVE_COUNTS.size():
			_hud.show_wave_clear("五波全清！", "全部敌舰已肃清 · 即将结算战绩")
		else:
			_hud.show_wave_clear("第 %d 波已肃清" % _wave, "强化选择即将出现")
	_refresh_hud()


func _begin_upgrade_choice() -> void:
	AudioManager.music.select(&"orbit", 0.9)
	AudioManager.play_ui(&"reward")
	_state = RunState.CHOOSING
	_choice_left = CHOICE_SECONDS
	_player.invincible = true
	var deck: Array[String] = ["attack", "hull", "cooldown", "shield", "thrust"]
	deck.shuffle()
	_offers.clear()
	for i in 3:
		_offers.append(_upgrade_offer(deck[i]))
	if _hud != null:
		_hud.show_upgrades(_offers, CHOICE_SECONDS)


func _upgrade_offer(upgrade_id: String) -> Dictionary:
	match upgrade_id:
		"attack":
			return {"id": upgrade_id, "title": "强化火力", "detail": "所有武器伤害 +20%"}
		"hull":
			return {"id": upgrade_id, "title": "扩容装甲", "detail": "最大 HP +90，立即恢复 90"}
		"cooldown":
			return {"id": upgrade_id, "title": "极速装填", "detail": "所有武器冷却 -15%"}
		"shield":
			return {"id": upgrade_id, "title": "护盾强化", "detail": "护盾上限 +60，立即补满"}
		_:
			return {"id": upgrade_id, "title": "引擎增压", "detail": "推进加速度 +20%"}


func _on_upgrade_selected(upgrade_id: String) -> void:
	if _state != RunState.CHOOSING:
		return
	match upgrade_id:
		"attack":
			_attack_multiplier = minf(2.0, _attack_multiplier + 0.2)
			_apply_weapon_modifiers()
		"hull":
			_player.loadout.hp_max += 90
			_player.add_hp(90)
		"cooldown":
			_cooldown_multiplier *= 0.85
			_apply_weapon_modifiers()
		"shield":
			_player.loadout.shield_max += 60.0
			_player.shield = _player.shield_max
		"thrust":
			_player.loadout.propulsion_acceleration *= 1.2
	_player.invincible = false
	_offers.clear()
	if _hud != null:
		_hud.hide_upgrades()
	_spawn_next_wave()


func _apply_weapon_modifiers() -> void:
	for i in mini(_player.loadout.weapons.size(), _player.weapon_slots.size()):
		var definition := _player.loadout.weapons[i]
		if definition == null:
			continue
		definition.damage = maxi(1, int(round(float(_base_damage[i]) * _attack_multiplier)))
		definition.cooldown = maxf(0.1, _base_cooldown[i] * _cooldown_multiplier)
		var weapon := _player.weapon_slots[i].weapon
		if weapon == null:
			continue
		# 只改这一发需要的伤害和冷却。弹药、回弹累计和剩余冷却留在武器上。
		weapon.cooldown = definition.cooldown
		if weapon is LaserWeapon:
			(weapon as LaserWeapon).damage_per_second = float(definition.damage)
		elif "damage" in weapon:
			weapon.set("damage", definition.damage)


func _on_player_died() -> void:
	_finish(false, "飞船坠毁")


func _on_comment_submitted(text: String) -> void:
	if _record_id < 0:
		if _hud != null:
			_hud.show_comment_status(false, _record_rank)
		return
	var result := ArcadeLeaderboard.set_comment(_record_id, text)
	if _hud != null:
		_hud.show_comment_status(bool(result.get("ok", false)), _record_rank)


## 结算面板离开前（再玩一次/查看排行）把输入框里尚未提交的留言一并写入。
func _commit_comment() -> void:
	if _hud == null or _record_id < 0:
		return
	var result := ArcadeLeaderboard.set_comment(_record_id, _hud.comment_text())
	if not bool(result.get("ok", false)):
		push_warning("街机留言保存失败")


func _on_replay_requested() -> void:
	_commit_comment()
	get_tree().reload_current_scene()


func _on_home_requested() -> void:
	_commit_comment()
	SceneManager.change_scene("arcade_page")


func _finish(won: bool, title: String) -> void:
	if _state == RunState.FINISHED:
		return
	_state = RunState.FINISHED
	AudioManager.music.select(&"victory" if won else &"defeat", 0.45)
	_camera_zoom.set_target(_camera_zoom.target(), false)
	AppSettings.save_arcade_zoom(_camera_zoom.target())
	var completed := _wave if won else maxi(0, _wave - 1)
	var elapsed := clampi(int(round(RUN_SECONDS - _time_left)), 0, int(RUN_SECONDS))
	var seconds_left := maxi(0, int(ceil(_time_left)))
	var attack_bonus := int(round((_attack_multiplier - 1.0) * 100.0))
	var score := ArcadeLeaderboard.compute_score(completed, _kills, won, float(seconds_left))
	var stats: Array[Dictionary] = [
		{"label": "守住波次", "value": "%d / %d" % [completed, WAVE_COUNTS.size()]},
		{"label": "击毁敌舰", "value": str(_kills)},
		{"label": "用时", "value": ArcadeLeaderboard.format_clock(elapsed)},
		{"label": "攻击加成", "value": "+%d%%" % attack_bonus},
		{"label": "本局得分", "value": str(score)},
	]
	var subtitle := title
	if won:
		subtitle = "%s · 剩余 %02d:%02d" % [title, seconds_left / 60, seconds_left % 60]
	# 每局完成立即入榜；留言随后按同一 id 更新，直接重开或退出也不会丢。
	var saved := ArcadeLeaderboard.add_record({
		"played_at": int(Time.get_unix_time_from_system()),
		"elapsed_seconds": elapsed,
		"time_left_seconds": seconds_left,
		"won": won,
		"reason": title,
		"waves_cleared": completed,
		"total_waves": WAVE_COUNTS.size(),
		"kills": _kills,
		"attack_bonus": attack_bonus,
		"score": score,
	})
	_record_id = int(saved.get("id", -1)) if bool(saved.get("ok", false)) else -1
	_record_rank = int(saved.get("rank", 0))
	if _hud != null:
		_hud.show_result("挑战胜利" if won else "挑战失败", subtitle, won, stats, {
			"recorded": _record_id >= 0,
			"rank": _record_rank,
			"score": score,
			"comment": "",
		})
	set_process(false)
	for enemy in _enemies.get_children():
		enemy.process_mode = Node.PROCESS_MODE_DISABLED
	if is_instance_valid(_player):
		_player.release_combat_audio()
		_player.process_mode = Node.PROCESS_MODE_DISABLED


func _refresh_hud() -> void:
	if _hud != null:
		_hud.set_run_status(_time_left, _wave, WAVE_COUNTS.size(), _remaining, _kills,
			int(round((_attack_multiplier - 1.0) * 100.0)))
