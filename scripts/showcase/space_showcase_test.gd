extends Ground

## 综合验收：三阵营持续混战、多座可全量恢复的太空站、远景行星/恒星。
## 无玩家机。ObserverCamera：观察（无玩家 HUD）/ 跟踪 / 操作。日志和压测钩子是子节点测试组件。

const STATION_SCENE: PackedScene = preload("res://scene/entity/building/space_station.tscn")
const GUARD: NpcProfile = preload("res://resource/ship/npc/guard.tres")
const AGGRESSIVE: NpcProfile = preload("res://resource/ship/npc/aggressive.tres")

const TEAM_COUNT := 3
const ARENA_RADII := Vector3(2000, 2200, 2600)
const STATION_HP := 4000
const STATIONS_PER_TEAM := 2
const STATION_RESTORE_INTERVAL := 40.0

@onready var _bg: ColorRect = $BackgroundLayer/SpaceBackground
@onready var _observer: Camera2D = $ObserverCamera
@onready var _arena: Node2D = $Arena
@onready var _fleet = $FleetSpawner
@onready var _log = $CombatLog

var _bg_mat: ShaderMaterial


func _ready() -> void:
	SafeArea.safe_rect_changed.connect(_layout_tools)
	var bar := $Tools/Bar as Control
	bar.minimum_size_changed.connect(_queue_layout_tools)
	bar.get_node("ControlUnit").visibility_changed.connect(_queue_layout_tools)
	bar.get_node("Back").visibility_changed.connect(_queue_layout_tools)
	_layout_tools()
	player_path = NodePath()
	super._ready()
	$CombatCensusHud/FpsLabel.visibility_changed.connect(_sync_stats_button)
	if _bg:
		if _bg.has_method("shader_material"):
			_bg_mat = _bg.call("shader_material") as ShaderMaterial
		elif _bg.material is ShaderMaterial:
			_bg_mat = _bg.material as ShaderMaterial
	if _observer:
		_observer.make_current()
	if _fleet:
		_fleet.team_count = TEAM_COUNT
		_fleet.fighter_profile = _make_roamer_profile()
		_fleet.guard_profile = _make_guard_profile()
		$CombatBenchHooks.extra_npc_profile = _fleet.fighter_profile
	if _log:
		_log.write(
			"START teams=%d stations/team=%d fighters=%d cruisers=%d mode=%s replace_delay=%.1fs restore=%.0fs"
			% [
				TEAM_COUNT, STATIONS_PER_TEAM,
				int(_fleet.initial_fighters) if _fleet else 0,
				int(_fleet.initial_cruisers) if _fleet else 0,
				"REPLACE" if _fleet and int(_fleet.reinforcement_mode) == FleetSpawner.ReinforcementMode.REPLACE else "WAVES",
				float(_fleet.replace_delay_sec) if _fleet else 0.0,
				STATION_RESTORE_INTERVAL,
			]
		)
	_spawn_stations()
	_setup_nav_grid()
	if _fleet:
		_fleet.spawn_initial()
	_apply_parallax()
	if _log:
		_log.write("READY ships=%d stations=%d" % [
			int(_fleet.spawned_ships) if _fleet else 0,
			int(_log.spawned_stations),
		])
		if not _log.summary_only:
			_log.log_census("SPAWN")
		_log.refresh_status()


func _layout_tools(_rect: Rect2 = Rect2()) -> void:
	var bar := $Tools/Bar as Control
	var available := maxf(1.0, SafeArea.rect_for(get_viewport()).size.x - 376.0)
	var minimum := maxf(1.0, bar.get_combined_minimum_size().x)
	var factor := minf(1.0, available / minimum)
	# 右缘锚定在安全区右侧并随缩放一起收缩；pivot 放到右上角，避免 scale < 1 时向左越界。
	SafeArea.apply_offsets(bar, Vector4(0, 28, -360.0 * factor, 0))
	bar.pivot_offset = Vector2(bar.size.x, 0.0)
	bar.scale = Vector2.ONE * factor


func _queue_layout_tools() -> void:
	_layout_tools.call_deferred()


func _sync_stats_button() -> void:
	$Tools/Bar/Stats.text = "隐藏数据" if $CombatCensusHud.overlay_visible else "显示数据"


func _go_home() -> void:
	SceneManager.change_scene("start_page")


func _process(delta: float) -> void:
	super._process(delta)
	_apply_parallax()


func _apply_parallax() -> void:
	var cam := get_viewport().get_camera_2d()
	if cam == null or _bg_mat == null:
		return
	_bg_mat.set_shader_parameter("offset", cam.global_position)
	if _bg is SpaceBackground:
		(_bg as SpaceBackground).request_bake()


func _make_roamer_profile() -> NpcProfile:
	var profile := AGGRESSIVE.duplicate() as NpcProfile
	profile.engage_radius = 2400.0
	profile.leash_radius = 5200.0
	profile.attack_style = NpcProfile.AttackStyle.BOLD
	profile.flee_hp_ratio = 0.0
	profile.arena_radii = ARENA_RADII
	profile.low_cooling_ratio = 0.1
	profile.max_speed = 360.0
	return profile


func _make_guard_profile() -> NpcProfile:
	var profile := GUARD.duplicate() as NpcProfile
	profile.flee_hp_ratio = 0.0
	profile.arena_radii = ARENA_RADII
	profile.engage_radius = 1800.0
	profile.leash_radius = 1100.0
	profile.max_speed = 340.0
	return profile


func _spawn_stations() -> void:
	for team in TEAM_COUNT:
		var home: Vector2 = _fleet.team_home(team) if _fleet else Vector2.ZERO
		var side: Vector2 = home.normalized().rotated(PI * 0.5) if home.length_squared() > 0.0001 else Vector2.RIGHT
		var spots: Array[Vector2] = [home, home + side * 920.0]
		for i in STATIONS_PER_TEAM:
			_spawn_station(team, i, spots[i])


func _spawn_station(team: int, index: int, pos: Vector2) -> SpaceStation:
	var station := STATION_SCENE.instantiate() as SpaceStation
	station.name = "Station-T%d-%d" % [team, index]
	station.team_id = team
	station.position = pos
	station.hp_max = STATION_HP
	station.portal_print = false
	station.auto_restore = true
	station.restore_interval = STATION_RESTORE_INTERVAL
	station.restore_while_standing = true
	station.turret_infinite_ammo = true
	station.turret_invincible = true
	station.invincible = true
	station.set_meta(&"fleet_uid", "ST%d-%d" % [team, index])
	_arena.add_child(station)
	if _log:
		_log.watch_station(station)
	return station


func _setup_nav_grid() -> void:
	if nav_grid != null:
		return
	var grid := NpcNavGrid.new()
	grid.name = "NavGrid"
	grid.bounds = Rect2(-2400, -2400, 4800, 4800)
	add_child(grid)
	nav_grid = grid
