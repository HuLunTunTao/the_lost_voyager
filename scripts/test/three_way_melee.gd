extends Ground

## 三方混战验收场：蓝 / 红 / 绿，战机 + 巡洋，障碍穿插。
## 血量按导弹齐射和激光 DPS 加厚，避免刚接触就团灭。
## 日志打到控制台，并写入 user://three_way_melee.log。

const FIGHTER_SCENE: PackedScene = preload("res://scene/entity/ship/ship.tscn")
const CRUISER_SCENE: PackedScene = preload("res://scene/entity/ship/battlecruiser_ship.tscn")
const ROCK_SCENE: PackedScene = preload("res://scene/entity/obstacle/rock.tscn")
const BUILDING_SCENE: PackedScene = preload("res://scene/entity/building/building.tscn")
const FIGHTER_LOADOUT: ShipLoadout = preload("res://resource/ship/default_ship_loadout.tres")
const CRUISER_LOADOUT: ShipLoadout = preload("res://resource/ship/battlecruiser_loadout.tres")
const AGGRESSIVE: NpcProfile = preload("res://resource/ship/npc/aggressive.tres")
const BLUE_FRAMES: SpriteFrames = preload("res://resource/double_plane_sprite_frame/blue_plane_sprite_frame.tres")
const RED_FRAMES: SpriteFrames = preload("res://resource/double_plane_sprite_frame/red_plane_sprite_frame.tres")
const PIXEL_FONT: FontFile = preload("res://resource/font/fusion-pixel-12px-monospaced-zh_hans.ttf")

const TEAM_COUNT := 3
const FIGHTERS_PER_TEAM := 5
const CRUISERS_PER_TEAM := 2
const FIGHTER_HP := 900
const CRUISER_HP := 2800
const BUILDING_HP := 800
const HOME_RADIUS := 1180.0
const SCORE_INTERVAL := 5.0
const STATUS_INTERVAL := 0.25
const HIT_LOG_DAMAGE := 40
const HIT_QUIET := 0.25
const HP_BAND := 20
const LOG_PATH := "user://three_way_melee.log"

const TEAM_NAMES: PackedStringArray = ["T0-blue", "T1-red", "T2-green"]
const TEAM_TINTS: Array[Color] = [
	Color(0.55, 0.78, 1.0, 1.0),
	Color(1.0, 0.42, 0.42, 1.0),
	Color(0.32, 1.0, 0.48, 1.0),
]

@onready var _arena: Node2D = $Arena
@onready var _status_label: Label = $StatusLayer/StatusLabel

var _fight_profile: NpcProfile
var _player: Ship
var _cam: Camera2D
var _log_file: FileAccess
var _started_usec: int = 0
var _score_acc: float = 0.0
var _status_acc: float = 0.0
var _ended: bool = false
var _last_hp: Dictionary = {}
var _last_band: Dictionary = {}
var _last_hit_log_at: Dictionary = {}
var _spawned_at: Dictionary = {}
var _spawned_ships: int = 0
var _spawned_rocks: int = 0
var _spawned_buildings: int = 0
var _last_status: String = ""


func _ready() -> void:
	super._ready()
	_started_usec = Time.get_ticks_usec()
	_open_log()
	_fight_profile = _make_fight_profile()
	_log(
		"START teams=%d fighters=%d cruisers=%d fighter_hp=%d cruiser_hp=%d"
		% [TEAM_COUNT, FIGHTERS_PER_TEAM, CRUISERS_PER_TEAM, FIGHTER_HP, CRUISER_HP]
	)
	_spawn_obstacles()
	_spawn_fleets()
	if _player:
		bind_player_hud_to(_player)
		_attach_camera(_player)
	_log("READY ships=%d rocks=%d buildings=%d" % [_spawned_ships, _spawned_rocks, _spawned_buildings])
	_log_score("SPAWN")
	_refresh_status()


func _process(delta: float) -> void:
	super._process(delta)
	_score_acc += delta
	if _score_acc >= SCORE_INTERVAL:
		_score_acc = 0.0
		if not _ended:
			_log_score("TICK")
	_update_spectator_camera()
	_status_acc += delta
	if _status_acc >= STATUS_INTERVAL:
		_status_acc = 0.0
		_refresh_status()


func _exit_tree() -> void:
	if _log_file:
		_log_file.flush()
		_log_file.close()
		_log_file = null


func _make_fight_profile() -> NpcProfile:
	var profile := AGGRESSIVE.duplicate() as NpcProfile
	# 有效接战半径 = engage * 1.5；拉大 leash，避免追到中央又被拽回家。
	profile.engage_radius = 2200.0
	profile.leash_radius = 4800.0
	profile.attack_style = NpcProfile.AttackStyle.BOLD
	profile.flee_hp_ratio = 0.08
	profile.flee_exit_hp_ratio = 0.35
	profile.low_cooling_ratio = 0.1
	profile.max_speed = 360.0
	return profile


func _spawn_fleets() -> void:
	for team in TEAM_COUNT:
		var home := _team_home(team)
		var inward := -home.normalized()
		var side := inward.rotated(PI * 0.5)
		for i in CRUISERS_PER_TEAM:
			var offset := side * (float(i) - 0.5) * 170.0
			var is_player := team == 0 and i == 0
			_spawn_ship(CRUISER_SCENE, team, "Cruiser", i, home + offset, inward, is_player)
		for i in FIGHTERS_PER_TEAM:
			var lane := (float(i) - float(FIGHTERS_PER_TEAM - 1) * 0.5) / 2.0
			var pos := home + inward * 210.0 + side * lane * 150.0
			_spawn_ship(FIGHTER_SCENE, team, "Fighter", i, pos, inward, false)


func _spawn_ship(
		packed: PackedScene,
		team: int,
		kind: String,
		index: int,
		pos: Vector2,
		inward: Vector2,
		is_player: bool
	) -> Ship:
	var ship := packed.instantiate() as Ship
	var is_cruiser := packed == CRUISER_SCENE
	if is_player:
		ship.name = "PlayerShip"
	else:
		ship.name = "T%d-%s-%d" % [team, kind, index]
	ship.team_id = team
	ship.position = pos
	ship.loadout = _boosted_loadout(is_cruiser)
	ship.hull_tint = TEAM_TINTS[team]
	ship.use_player_pilot = is_player
	if not is_player:
		ship.npc_profile = _fight_profile
	if not is_cruiser:
		if team == 1:
			ship.player_frames = RED_FRAMES
			ship.npc_frames = RED_FRAMES
		else:
			# 绿队用蓝精灵 + 绿色 modulate，避免红帧乘绿变成泥色。
			ship.player_frames = BLUE_FRAMES
			ship.npc_frames = BLUE_FRAMES
	_arena.add_child(ship)
	var rot := ship.get_node_or_null("RotationNode") as Node2D
	if rot and inward.length_squared() > 0.0001:
		rot.rotation = inward.angle()
	_wire_ship(ship)
	_spawned_ships += 1
	if is_player:
		_player = ship
	var hp_line := "%s  %s  team=%d hp=%d/%d cooling=%.0f pos=(%.0f,%.0f)%s" % [
		"SPAWN",
		ship.name,
		team,
		ship.hp,
		ship.hp_max,
		ship.cooling_remaining,
		ship.global_position.x,
		ship.global_position.y,
		"  PLAYER" if is_player else "",
	]
	_log(hp_line)
	return ship


func _boosted_loadout(is_cruiser: bool) -> ShipLoadout:
	var src := CRUISER_LOADOUT if is_cruiser else FIGHTER_LOADOUT
	var loadout := src.duplicate(true) as ShipLoadout
	if is_cruiser:
		loadout.hp_max = CRUISER_HP
		loadout.heat_capacity = 480.0
		loadout.heat_per_second = 7.0
	else:
		loadout.hp_max = FIGHTER_HP
		loadout.heat_capacity = 420.0
		loadout.heat_per_second = 5.0
	return loadout


func _wire_ship(ship: Ship) -> void:
	var id := ship.get_instance_id()
	_last_hp[id] = ship.hp
	_last_band[id] = _hp_band(ship)
	_spawned_at[id] = _elapsed()
	ship.took_hit.connect(_on_ship_hit.bind(ship))
	ship.tree_exiting.connect(_on_ship_exiting.bind(ship))


func _spawn_obstacles() -> void:
	_spawn_rock(Vector2.ZERO, 4.2, "Rock-center")
	for i in 6:
		var pos := Vector2.from_angle(TAU * float(i) / 6.0) * 230.0
		_spawn_rock(pos, 2.6, "Rock-hex-%d" % i)
	for i in 6:
		# 放在两队夹角上，当中路掩体。
		var pos := Vector2.from_angle(deg_to_rad(60.0 + 120.0 * float(i % 3)) + TAU * float(i / 3) * 0.04) * (520.0 + float(i / 3) * 40.0)
		_spawn_rock(pos, 3.0, "Rock-gap-%d" % i)
	for team in TEAM_COUNT:
		var home := _team_home(team)
		var inward := -home.normalized()
		_spawn_rock(home + inward * 310.0, 3.4, "Rock-home-%d" % team)
	var building_spots: Array[Vector2] = [
		Vector2.from_angle(deg_to_rad(60.0)) * 430.0,
		Vector2.from_angle(deg_to_rad(180.0)) * 430.0,
		Vector2.from_angle(deg_to_rad(300.0)) * 430.0,
		Vector2.from_angle(deg_to_rad(0.0)) * 760.0,
		Vector2.from_angle(deg_to_rad(120.0)) * 760.0,
	]
	for i in building_spots.size():
		_spawn_building(building_spots[i], 1.6 if i < 3 else 1.35, "Building-%d" % i)


func _spawn_rock(pos: Vector2, scale: float, node_name: String) -> void:
	var rock := ROCK_SCENE.instantiate() as Node2D
	rock.name = node_name
	rock.position = pos
	rock.scale = Vector2(scale, scale)
	rock.rotation = pos.angle()
	_arena.add_child(rock)
	_spawned_rocks += 1


func _spawn_building(pos: Vector2, scale: float, node_name: String) -> void:
	var building := BUILDING_SCENE.instantiate() as Building
	building.name = node_name
	building.position = pos
	building.scale = Vector2(scale, scale)
	building.rotation = pos.angle() + PI * 0.5
	building.hp_max = BUILDING_HP
	_arena.add_child(building)
	building.destroyed.connect(_on_building_destroyed.bind(building))
	_spawned_buildings += 1
	_log("SPAWN  %s  hp=%d/%d pos=(%.0f,%.0f)" % [
		building.name, building.hp, building.hp_max, pos.x, pos.y
	])


func _attach_camera(ship: Ship) -> void:
	_cam = Camera2D.new()
	_cam.name = "Camera2D"
	_cam.zoom = Vector2(0.42, 0.42)
	_cam.position_smoothing_enabled = true
	_cam.position_smoothing_speed = 6.0
	ship.add_child(_cam)
	_cam.make_current()


func _update_spectator_camera() -> void:
	if _cam == null:
		return
	if is_instance_valid(_player) and not _player.is_dead and _cam.get_parent() == _player:
		return
	var acc := Vector2.ZERO
	var n := 0
	for node in get_tree().get_nodes_in_group("plane"):
		if node is Ship and not (node as Ship).is_dead:
			acc += (node as Ship).global_position
			n += 1
	if n > 0:
		_cam.global_position = acc / float(n)
	_cam.zoom = Vector2(0.34, 0.34)


func _on_ship_hit(ship: Ship) -> void:
	if not is_instance_valid(ship):
		return
	var id := ship.get_instance_id()
	var prev: int = int(_last_hp.get(id, ship.hp_max))
	var dmg := prev - ship.hp
	_last_hp[id] = ship.hp
	var band := _hp_band(ship)
	var prev_band: int = int(_last_band.get(id, 99))
	var crossed := band != prev_band
	_last_band[id] = band
	var lethal := ship.hp <= 0
	if not lethal and not crossed:
		if dmg < HIT_LOG_DAMAGE:
			return
		var last_at := float(_last_hit_log_at.get(id, -999.0))
		if (_elapsed() - last_at) < HIT_QUIET:
			return
	_last_hit_log_at[id] = _elapsed()
	# HIT 只落盘，不 print / flush，避免齐射把主线程卡在 I/O。
	_log("HIT   %s  %d/%d  (-%d)  %d%%" % [
		ship.name, ship.hp, ship.hp_max, dmg, _hp_pct(ship)
	], false, false)
	# took_hit 在 _die / queue_free 之前，先把镜头从玩家船上卸下来。
	if ship == _player and ship.hp <= 0:
		_detach_camera_from_player()


func _on_ship_exiting(ship: Ship) -> void:
	if ship == null:
		return
	var id := ship.get_instance_id()
	# 切场景 / 无头退出也会 tree_exiting；只有战斗死亡才记 DEAD。
	if ship.is_dead or ship.hp <= 0:
		var lived := _elapsed() - float(_spawned_at.get(id, 0.0))
		_log("DEAD  %s  team=%d  hp=%d/%d  lived=%.1fs" % [
			ship.name, ship.team_id, ship.hp, ship.hp_max, lived
		], true, true)
	_last_hp.erase(id)
	_last_band.erase(id)
	_last_hit_log_at.erase(id)
	_spawned_at.erase(id)
	# 死亡当帧还在树里，下一帧再判胜负。
	call_deferred("_check_winner")


func _detach_camera_from_player() -> void:
	if _cam == null or not is_instance_valid(_cam):
		return
	var pos := _cam.global_position
	_cam.reparent(self)
	_cam.global_position = pos
	_cam.make_current()


func _on_building_destroyed(building: Building) -> void:
	_log("DOWN  %s  building destroyed" % building.name, true, true)
	_check_winner()


func _check_winner() -> void:
	if _ended or not is_inside_tree():
		return
	var alive_by_team: Array[int] = [0, 0, 0]
	var any := 0
	for node in get_tree().get_nodes_in_group("plane"):
		if not (node is Ship) or (node as Ship).is_dead:
			continue
		var team := clampi((node as Ship).team_id, 0, TEAM_COUNT - 1)
		alive_by_team[team] += 1
		any += 1
	if any <= 0:
		_ended = true
		_log("DRAW  all ships down")
		_log_score("END")
		return
	var living_teams := 0
	var winner := -1
	for team in TEAM_COUNT:
		if alive_by_team[team] > 0:
			living_teams += 1
			winner = team
	if living_teams == 1:
		_ended = true
		_log("WIN   %s  remaining=%d" % [TEAM_NAMES[winner], alive_by_team[winner]])
		_log_score("END")


func _log_score(tag: String) -> void:
	var parts: PackedStringArray = []
	var hp_sum: Array[int] = [0, 0, 0]
	var hp_max_sum: Array[int] = [0, 0, 0]
	var cooling_sum: Array[float] = [0.0, 0.0, 0.0]
	var capacity_sum: Array[float] = [0.0, 0.0, 0.0]
	var alive: Array[int] = [0, 0, 0]
	for node in get_tree().get_nodes_in_group("plane"):
		if not (node is Ship) or (node as Ship).is_dead:
			continue
		var ship := node as Ship
		var team := clampi(ship.team_id, 0, TEAM_COUNT - 1)
		alive[team] += 1
		hp_sum[team] += ship.hp
		hp_max_sum[team] += ship.hp_max
		cooling_sum[team] += ship.cooling_remaining
		capacity_sum[team] += ship.heat_capacity
	for team in TEAM_COUNT:
		var roster := CRUISERS_PER_TEAM + FIGHTERS_PER_TEAM
		var cooling_pct := 0
		if capacity_sum[team] > 0.0:
			cooling_pct = int(100.0 * cooling_sum[team] / capacity_sum[team])
		parts.append("%s=%d/%d(hp %d/%d cooling %d%%)" % [
			TEAM_NAMES[team],
			alive[team],
			roster,
			hp_sum[team],
			hp_max_sum[team],
			cooling_pct,
		])
	var obstacles := 0
	if is_inside_tree():
		obstacles = get_tree().get_nodes_in_group("obstacle").size()
	_log("%s  %s  obstacles=%d" % [tag, "  ".join(parts), obstacles])


func _refresh_status() -> void:
	if _status_label == null:
		return
	var lines: PackedStringArray = ["3-WAY  t=%.1f%s" % [_elapsed(), "  ENDED" if _ended else ""]]
	for team in TEAM_COUNT:
		var alive := 0
		var hp := 0
		var hp_max := 0
		for node in get_tree().get_nodes_in_group("plane"):
			if not (node is Ship) or (node as Ship).is_dead:
				continue
			var ship := node as Ship
			if ship.team_id != team:
				continue
			alive += 1
			hp += ship.hp
			hp_max += ship.hp_max
		lines.append("%s  ships %d  hp %d/%d" % [TEAM_NAMES[team], alive, hp, hp_max])
	if is_instance_valid(_player) and not _player.is_dead:
		lines.append("YOU  %s  %d/%d" % [_player.name, _player.hp, _player.hp_max])
	else:
		lines.append("YOU  down  (spectator)")
	var text := "\n".join(lines)
	if text != _last_status:
		_status_label.text = text
		_last_status = text


func _team_home(team: int) -> Vector2:
	return Vector2.from_angle(-PI * 0.5 + TAU * float(team) / float(TEAM_COUNT)) * HOME_RADIUS


func _hp_band(ship: Ship) -> int:
	if ship.hp_max <= 0:
		return 0
	# ceil 让 99% 仍算满格，激光每 tick 十几滴血不会刷屏。
	return int(ceil(100.0 * float(maxi(ship.hp, 0)) / float(ship.hp_max) / float(HP_BAND)))


func _hp_pct(ship: Ship) -> int:
	if ship.hp_max <= 0:
		return 0
	return int(100.0 * float(ship.hp) / float(ship.hp_max))


func _elapsed() -> float:
	return float(Time.get_ticks_usec() - _started_usec) / 1_000_000.0


func _open_log() -> void:
	_log_file = FileAccess.open(LOG_PATH, FileAccess.WRITE)
	var abs_path := ProjectSettings.globalize_path(LOG_PATH)
	if _log_file == null:
		push_error("three_way_melee: cannot write %s (%s)" % [abs_path, FileAccess.get_open_error()])
		print("[3way] log file unavailable: %s" % abs_path)
		return
	print("[3way] log file: %s" % abs_path)


func _log(msg: String, to_console: bool = true, flush_now: bool = true) -> void:
	var line := "[3way t=%.1f] %s" % [_elapsed(), msg]
	if to_console:
		print(line)
	if _log_file:
		_log_file.store_line(line)
		if flush_now:
			_log_file.flush()
