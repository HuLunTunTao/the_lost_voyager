extends Node

const Settings := preload("res://scripts/ui/external/app_settings.gd")
const Music := preload("res://scripts/audio/music_director.gd")
const World := preload("res://scripts/audio/world_audio.gd")
const Bank := preload("res://scripts/audio/sound_bank.gd")

var transit := AudioStreamPlayer.new()
var jump_pending := false
var music := Music.new()
var world := World.new()
var ui_pool: Array[AudioStreamPlayer] = []
var ui_times := {}
var closed := false
var automatic := false
var adaptive := false
var tension := 0.0
var quiet := 0.0


func _enter_tree() -> void:
	process_mode = PROCESS_MODE_ALWAYS
	automatic = OS.get_environment("AUTOMATED_TEST_MUTE_AUDIO") == "1" or not OS.get_environment("SHOWCASE_RUN").is_empty()
	for arg in OS.get_cmdline_args():
		if arg.ends_with("_benchmark.gd") or arg.ends_with("_bench.gd"):
			automatic = true
	if automatic:
		AudioServer.set_bus_mute(0, true)
	Settings.apply_audio()


func _ready() -> void:
	JetAudio.service = self
	transit.bus = &"Environment"
	add_child(transit)
	add_child(music)
	add_child(world)
	world.process_mode = PROCESS_MODE_PAUSABLE
	for i in 5:
		var player := AudioStreamPlayer.new()
		player.bus = &"UI"
		add_child(player)
		ui_pool.append(player)
	get_tree().node_added.connect(_watch_button)
	get_tree().scene_changed.connect(_scene_changed)


func _watch_button(node: Node) -> void:
	if not node is BaseButton or node.has_meta(&"silent") or node.get_viewport() != get_viewport():
		return
	var click := play_ui.bind(&"back" if node.name in [&"Back", &"Cancel", &"Close"] else &"click")
	if not node.pressed.is_connected(click):
		node.pressed.connect(click)
	var tick := play_ui.bind(&"tick")
	if not node.focus_entered.is_connected(_focus_tick):
		node.focus_entered.connect(_focus_tick)
	if not DisplayServer.is_touchscreen_available() and not node.mouse_entered.is_connected(tick):
		node.mouse_entered.connect(tick)


func _focus_tick() -> void:
	if Input.is_action_pressed("ui_up") or Input.is_action_pressed("ui_down") or Input.is_action_pressed("ui_left") or Input.is_action_pressed("ui_right"):
		play_ui(&"tick")


func play_ui(key: StringName) -> void:
	if closed or not Bank.EVENTS.has(key):
		return
	var spec: Array = Bank.EVENTS[key]
	var now := Time.get_ticks_msec()
	if spec[0] != &"UI" or now - int(ui_times.get(key, -1000)) < spec[3]:
		return
	ui_times[key] = now
	for player in ui_pool:
		if not player.playing:
			player.stream = spec[4][0]
			player.volume_linear = spec[1]
			player.play()
			return


func _scene_changed() -> void:
	var scene := get_tree().current_scene
	if closed or not scene:
		return
	world.bind_scene(scene)
	if jump_pending:
		jump_pending = false
		_arrival(scene)
	tension = 0.0
	quiet = 0.0
	var scripted := scene.scene_file_path.ends_with("/recruitment_ground.tscn")
	adaptive = scene.has_method("get_player_ship") and not scripted
	if scripted:
		return # 波次在 _ready 时已选择曲目。
	match scene.scene_file_path.get_file():
		"start_page.tscn", "multiplayer_connect_page.tscn", "arcade_page.tscn", "developer_page.tscn":
			music.select(&"home")
		"audio_lab.tscn", "startup_loading.tscn":
			music.select(&"", 0.3)
		_:
			music.select(&"orbit" if adaptive or scene.scene_file_path.ends_with("station_interior.tscn") else &"")


func play_world(key: StringName, at: Vector2, local := false, source: Node2D = null) -> void:
	if closed:
		return
	if adaptive and local and key in [&"hurt", &"shield", &"break", &"laser", &"missile", &"cannon", &"heavy", &"plasma", &"melee"]:
		quiet = 0.0
		tension = minf(12.0, tension + (3.0 if key == &"hurt" else 1.0))
	world.play_at(key, at, local, source)


func _process(delta: float) -> void:
	# 性能脚本直接指定 current_scene 时不会触发 scene_changed。
	if not closed and get_tree().current_scene != null and world.scene_root != get_tree().current_scene:
		_scene_changed()
	if not adaptive or closed or get_tree().paused:
		return
	quiet += delta
	tension = maxf(0, tension - delta * 0.85)
	if quiet > 8.0:
		music.select(&"orbit", 2.5)
	elif tension >= 7.0:
		music.select(&"surge")
	elif (tension >= 1.5 and music.state == &"orbit") or (music.state == &"surge" and tension < 2.0):
		music.select(&"battle")


func shutdown() -> void:
	if closed:
		return
	closed = true
	music.set_process(false)
	world.shutdown()
	JetAudio.retire(transit)
	for player in ui_pool + music.decks:
		JetAudio.retire(player)


func _exit_tree() -> void:
	if JetAudio.service == self:
		JetAudio.shutdown()


## 切场请求成功后旧世界已经离树，穿越声由全局服务持有。
func begin_jump() -> void:
	if closed:
		return
	jump_pending = true
	var spec: Array = Bank.EVENTS[&"gate_transit"]
	transit.stream = spec[4][0]
	transit.volume_linear = spec[1]
	transit.play()


func _arrival(destination: Node) -> void:
	if transit.playing:
		await transit.finished
	if not closed and is_instance_valid(destination) and destination == get_tree().current_scene:
		world.play_at(&"gate_arrival", Vector2.ZERO, true)
