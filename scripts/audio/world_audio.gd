extends Node2D

const Bank := preload("res://scripts/audio/sound_bank.gd")
const RADIUS := 2300.0
var rng := RandomNumberGenerator.new()
var field: AudioStreamPlayer2D
var gate_open := false
var gate_ready := false
var shots: Array[AudioStreamPlayer2D] = []
var engines: Array[AudioStreamPlayer2D] = []
var layers: Array[AudioStreamPlayer2D] = []
var slots := {}
var times := {}
var tracked := {}
var listener: Node2D
var center := Vector2.ZERO
var scene_root: Node
var scan_in := 0.0
var preview: Node2D
var preview_power := 0.0
var preview_pitch := 1.0
var budget := 6 if OS.has_feature("mobile") else 12


func _ready() -> void:
	rng.randomize()
	field = _voice()
	field.bus = &"Environment"
	for i in (24 if OS.has_feature("mobile") else 44):
		shots.append(_voice())
	# 自机固定一席，另留两个位置供远近切换时淡出。
	for i in budget + 3:
		engines.append(_voice())
		layers.append(_voice())


func _voice() -> AudioStreamPlayer2D:
	var player := AudioStreamPlayer2D.new()
	player.max_distance = 1000000.0
	add_child(player)
	return player


func bind_scene(scene: Node) -> void:
	clear_world()
	scene_root = scene
	if not scene.tree_exiting.is_connected(clear_world):
		scene.tree_exiting.connect(clear_world, CONNECT_ONE_SHOT)
	_locate()


func clear_world() -> void:
	gate_open = false
	gate_ready = false
	for player in shots + engines + layers + [field]:
		if player.stream:
			JetAudio.retire(player)
	slots.clear()
	times.clear()
	tracked.clear()
	scene_root = null
	listener = null
	preview = null
	preview_power = 0.0
	scan_in = 0.0


func shutdown() -> void:
	set_process(false)
	clear_world()


func _locate() -> void:
	if scene_root.has_method("get_player_ship"):
		listener = scene_root.get_player_ship() as Node2D
	var camera := get_viewport().get_camera_2d()
	center = listener.global_position if is_instance_valid(listener) else (camera.get_screen_center_position() if camera else Vector2.ZERO)


func _position_voice(player: AudioStreamPlayer2D, offset: Vector2) -> void:
	# 距离在世界坐标中计算。只把方位投影到屏幕，镜头缩放不改变响度。
	var half := get_viewport_rect().size * 0.5
	var pan := clampf(offset.x / maxf(530.0, offset.length()), -1.0, 1.0)
	player.global_position = get_canvas_transform().affine_inverse() * (half + Vector2(half.x * pan, 0))


func _gain(distance: float, reach: float) -> float:
	return (1.0 - smoothstep(reach * 0.55, reach, distance)) / (1.0 + pow(distance / 540.0, 1.55))


func play_at(key: StringName, at: Vector2, local := false, source: Node2D = null) -> void:
	if not Bank.EVENTS.has(key) or key in [&"thrust", &"distant"]:
		return
	var spec: Array = Bank.EVENTS[key]
	var offset := Vector2.ZERO if local else at - center
	var distance := offset.length()
	if distance >= spec[2]:
		return
	var now := Time.get_ticks_msec()
	var bucket := String(key) + ("self" if local else ("far" if distance > 900 else "near"))
	if now - int(times.get(bucket, -1000)) < spec[3]:
		return
	var level := float(spec[1]) * (1.0 if local else 0.72 * _gain(distance, spec[2]))
	var player: AudioStreamPlayer2D
	var lowest := level * (2.0 if local else 0.75)
	for i in range(0 if local else 5, shots.size()):
		var voice := shots[i]
		if not voice.playing:
			player = voice
			break
		if voice.volume_linear < lowest:
			lowest = voice.volume_linear
			player = voice
	if not player:
		return
	times[bucket] = now
	player.stop()
	tracked.erase(player)
	if source or (not local and spec[0] == &"Explosion"):
		tracked[player] = {"source": source, "moving": source != null, "at": at, "spec": spec, "local": local}
	player.bus = spec[0]
	player.volume_linear = level
	player.pitch_scale = 1.0 if key == &"laser" else rng.randf_range(0.956, 1.044)
	player.stream = spec[4][rng.randi_range(0, spec[4].size() - 1)]
	_position_voice(player, offset)
	player.play()


func stop_beam(source: Node2D) -> void:
	for voice in tracked.keys():
		if tracked[voice].source == source:
			voice.stop()
			tracked.erase(voice)


func _process(delta: float) -> void:
	if not is_instance_valid(scene_root):
		return
	_locate()
	# 自机不等待下一轮 NPC 筛选，短按推进也能起音。已冻结的飞船不能重新进入声源槽位。
	if is_instance_valid(listener) and listener.can_process():
		var id := listener.get_instance_id()
		if JetAudio._owner_thrusting.has(id) and not slots.has(id):
			_assign(listener, true)
	scan_in -= delta
	if scan_in <= 0.0:
		scan_in = 0.08
		_rank()
	for id in slots.keys():
		_update_engine(id, slots[id], delta)
	for voice in tracked.keys():
		var info: Dictionary = tracked[voice]
		if not voice.playing or (info.moving and (not is_instance_valid(info.source) or not info.source.is_inside_tree())):
			voice.stop()
			tracked.erase(voice)
			continue
		if info.moving:
			info.at = info.source.global_position
		var offset := Vector2.ZERO if info.local else Vector2(info.at) - center
		_position_voice(voice, offset)
		if not info.local:
			voice.volume_linear = info.spec[1] * 0.72 * _gain(offset.length(), info.spec[2])


func _rank() -> void:
	JetAudio.prune_inactive()
	var candidates: Array = []
	for id in JetAudio._owner_thrusting:
		var ship := JetAudio._owner_thrusting[id] as Node2D
		if not is_instance_valid(ship) or not ship.is_inside_tree() or not ship.can_process() or not scene_root.is_ancestor_of(ship):
			continue
		var d := center.distance_squared_to(ship.global_position)
		if ship != listener and d < RADIUS * RADIUS:
			candidates.append([d * (0.75 if slots.has(id) else 1.0), ship])
	candidates.sort_custom(func(a, b): return a[0] < b[0])
	for id in slots:
		slots[id].selected = false
	for i in mini(budget, candidates.size()):
		_assign(candidates[i][1], false)
	if is_instance_valid(listener) and JetAudio._owner_thrusting.has(listener.get_instance_id()):
		_assign(listener, true)
	if is_instance_valid(preview) and preview_power > 0.0:
		_assign(preview, false)


func _assign(ship: Node2D, local: bool) -> void:
	var id := ship.get_instance_id()
	if slots.has(id):
		slots[id].selected = true
		return
	for i in range(0 if local else 1, 1 if local else engines.size()):
		var voice := engines[i]
		if voice.playing:
			continue
		var layer := layers[i]
		voice.bus = &"Engine"
		layer.bus = &"Engine"
		voice.stream = Bank.EVENTS[&"thrust"][4][0]
		layer.stream = Bank.EVENTS[&"distant"][4][0]
		layer.volume_linear = 0.0
		voice.volume_linear = 0.0
		voice.pitch_scale = 1.0
		_position_voice(voice, ship.global_position - center)
		voice.play(rng.randf_range(0.0, 7.9))
		slots[id] = {"voice": voice, "ship": ship, "selected": true, "local": local,
			"idle": 0.0, "age": 0.0, "layer": layer, "offset": ship.global_position - center,
			"passed": false, "tail": false}
		if local or ship == preview:
			play_at(&"start", ship.global_position, local)
		return


func _update_engine(id: int, slot: Dictionary, delta: float) -> void:
	var voice: AudioStreamPlayer2D = slot.voice
	var layer: AudioStreamPlayer2D = slot.layer
	var ship: Node2D = slot.ship if is_instance_valid(slot.ship) else null
	var live := ship != null and ship.is_inside_tree() and ship.can_process()
	var power := 0.0
	var pitch := 1.0
	if live and slot.selected:
		if ship == preview:
			power = preview_power
			pitch = preview_pitch
		elif "audio_power" in ship and JetAudio._owner_thrusting.has(id):
			power = ship.audio_power
			pitch = ship.loadout.engine_pitch if ship.loadout else 1.0
			if ship.brake_strength > 0.0:
				pitch *= 0.86
	if power <= 0.0:
		slot.idle += delta
		voice.volume_linear *= exp(-delta * 18.0)
		layer.volume_linear *= exp(-delta * 18.0)
		if live and (slot.local or ship == preview) and slot.idle > 0.14 and slot.age > 0.18 and not slot.tail:
			slot.tail = true
			play_at(&"stop", ship.global_position, slot.local)
		if slot.idle > (0.42 if slot.local else 0.23):
			voice.stop()
			layer.stop()
			slots.erase(id)
		return
	slot.idle = 0.0
	slot.tail = false
	slot.age += delta
	var offset := Vector2.ZERO if slot.local else ship.global_position - center
	var distance := offset.length()
	var velocity := (offset - Vector2(slot.offset)) / maxf(0.001, delta)
	var radial := velocity.dot(offset.normalized())
	if distance < 300 and velocity.length() > 620 and radial > 0 and not slot.passed:
		play_at(&"pass", ship.global_position)
		slot.passed = true
	elif distance > 580:
		slot.passed = false
	slot.offset = offset
	var gain := (0.25 if slot.local else 0.17) * sqrt(power) * _gain(distance, RADIUS)
	# 近、远两层按功率交叉混合，跨过距离阈值不重启主循环。
	var mix := smoothstep(550.0, 1500.0, distance)
	var blend := 1.0 - exp(-delta * 24.0)
	_position_voice(voice, offset)
	voice.volume_linear = lerpf(voice.volume_linear, gain * sqrt(1.0 - mix), blend)
	layer.volume_linear = lerpf(layer.volume_linear, gain * sqrt(mix), blend)
	layer.position = voice.position
	if mix > 0.0 and not layer.playing:
		layer.play(voice.get_playback_position())
	elif mix == 0.0 and layer.volume_linear < 0.0005 and layer.playing:
		layer.stop()
	pitch *= (0.88 + 0.16 * power) * clampf(1.0 - radial * 0.00013, 0.8, 1.2)
	voice.pitch_scale = lerpf(voice.pitch_scale, pitch, 1.0 - exp(-delta * 13.0))
	layer.pitch_scale = voice.pitch_scale


## 以门面实际进度驱动，避免在开合边缘反复起音。
func update_gate(at: Vector2, progress: Vector2, ready_to_jump: bool, delta: float) -> void:
	if not gate_open and progress.x >= 0.12:
		gate_open = true
		play_at(&"gate_open", at)
	elif gate_open and progress.x <= 0.06:
		gate_open = false
		play_at(&"gate_close", at)
	if ready_to_jump and not gate_ready:
		play_at(&"gate_ready", at, true)
	gate_ready = ready_to_jump
	mix_field(at, progress, delta)


func mix_field(at: Vector2, progress: Vector2, delta: float) -> void:
	var offset := at - center
	var gain := _gain(offset.length(), 1450.0) * progress.x * (0.092 + 0.05 * progress.y)
	if gain <= 0.0001 and (not field.playing or field.volume_linear < 0.0005):
		if field.playing:
			field.stop()
		return
	if not field.playing:
		field.stream = Bank.FIELD
		field.volume_linear = 0.0
		field.play()
	_position_voice(field, offset)
	field.volume_linear = lerpf(field.volume_linear, gain, 1.0 - exp(-delta * 14.0))
	field.pitch_scale = 0.84 + progress.x * 0.16 + progress.y * 0.14
