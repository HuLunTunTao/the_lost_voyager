extends "res://scripts/test/automated_check_tree.gd"

var errors := PackedStringArray()


func _initialize() -> void:
	_run.call_deferred()


func _expect(ok: bool, message: String) -> void:
	if not ok:
		errors.append(message)
		push_error(message)


func _run() -> void:
	var manager := root.get_node("AudioManager")
	var music: Node = manager.music
	var world: Node = manager.world
	_expect(AudioServer.is_bus_mute(0), "automated startup must be silent")
	for bus in [&"Engine", &"Weapon", &"Impact", &"Explosion", &"UI", &"BGM", &"Stinger"]:
		var index := AudioServer.get_bus_index(bus)
		var parent := &"Music" if bus in [&"BGM", &"Stinger"] else &"SFX"
		_expect(index > 0 and AudioServer.get_bus_send(index) == parent, "bad routing " + bus)
	change_scene_to_file("res://scene/ui/page/start_page.tscn")
	await scene_changed
	await process_frame
	_expect(music.state == &"home", "home music")
	_expect(current_scene.get_node("Content/Stage/BottomRight").pressed.get_connections().size() >= 2, "button sound binding")
	var first: AudioStreamPlayer = music.decks[music.active]
	var playback := first.get_stream_playback()
	music.select(&"home")
	_expect(first.get_stream_playback() == playback, "same track restarted")
	playback = null
	current_scene.get_node("Content/Stage/BottomRight").pressed.emit()
	await scene_changed
	await process_frame
	var hub := current_scene
	_expect(hub.name == "DeveloperPage", "developer hub entry")
	var audio_entry := hub.get_node_or_null("Content/Stage/MenuScroll/MenuList/AudioLab") as Button
	_expect(audio_entry != null and String(audio_entry.get("title")) == "音频实验室"
		and String(audio_entry.get("target_scene")) == "audio_lab",
		"audio lab feature entry")
	_expect(music.state == &"home", "developer hub music")
	audio_entry.pressed.emit()
	await scene_changed
	await process_frame
	var lab := current_scene
	_expect(lab.has_method("_mode"), "lab entry")
	lab._gate(&"gate_open")
	await create_timer(0.15).timeout
	_expect(world.field.playing and world.field.stream.loop and world.field.bus == &"Environment", "gate field loop")
	lab._gate(&"gate_close")
	await create_timer(0.6).timeout
	_expect(not world.field.playing, "gate field fade")
	lab._mode("hold")
	await create_timer(0.35).timeout
	var id: int = lab.probe.get_instance_id()
	_expect(world.slots.has(id), "engine allocation")
	if world.slots.has(id):
		var voice: AudioStreamPlayer2D = world.slots[id].voice
		var level := voice.volume_linear
		var start := voice.get_stream_playback()
		lab._mode("")
		await create_timer(0.06).timeout
		lab._mode("hold")
		await create_timer(0.16).timeout
		_expect(voice.playing and voice.get_stream_playback() == start, "short tap restarted loop")
		start = null
		lab.distance.value = 1500
		await create_timer(0.42).timeout
		var layer: AudioStreamPlayer2D = world.slots[id].layer
		_expect(layer.volume_linear > 0.0 and layer.volume_linear < level * 0.25, "distance gain")
		_expect(layer.playing and layer.volume_linear > voice.volume_linear, "far engine tone")
		print("engine near=", level, " far=", layer.volume_linear)
	lab._mode("fleet")
	await create_timer(0.55).timeout
	_expect(world.slots.size() == world.budget, "200-ship voice limit")
	lab._music(&"battle")
	await create_timer(0.15).timeout
	lab._music(&"boss")
	await process_frame
	_expect(music.decks[0].playing and music.decks[1].playing, "crossfade")
	lab._shot(&"ship")
	lab._stop()
	lab._stop()
	lab._mode("fly")
	await create_timer(0.15).timeout
	lab._back()
	await scene_changed
	await process_frame
	_expect(world.slots.is_empty() and music.state == &"home", "scene cleanup")
	_expect(current_scene.name == "DeveloperPage", "audio lab should return to developer hub")
	current_scene.get_node("Content/Stage/TopRight").pressed.emit()
	await scene_changed
	await process_frame
	_expect(current_scene.name == "StartPage", "developer hub back button")
	_expect(AudioServer.is_bus_mute(0), "auto mute after transitions")
	print("audio_lab_check failures=", errors.size(), " muted=", AudioServer.is_bus_mute(0))
	finish_check(errors.size())
