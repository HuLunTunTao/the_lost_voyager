extends "res://scripts/test/automated_check_tree.gd"

## 覆盖脱树池所有权、跨重载归还、退出幂等性及音频池退出。
const _Assert := preload("res://scripts/test/check_assert.gd")

var _failures: PackedStringArray = []

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	var prewarm := root.get_node("VfxPrewarm")
	prewarm.cancel_prewarm()
	await process_frame
	await process_frame
	ExplosionFx.begin_session()
	for cycle in 3:
		ExplosionFx.warm_sprite_pool()
		var old_ids: Array[int] = []
		for fx in ExplosionFx._sprite_pool:
			old_ids.append(fx.get_instance_id())
		_expect(old_ids.size() == ExplosionFx.POOL_SIZE, "warm pool capacity")
		var active := ExplosionFx.acquire_sprite()
		var active_id := active.get_instance_id()
		root.add_child(active)
		ExplosionFx.reload_baked_assets()
		for id in old_ids:
			if id != active_id:
				_expect(not is_instance_id_valid(id), "reload must free detached idle node")
		_expect(ExplosionFx.release_sprite_to_pool(active), "old-generation return handled")
		await process_frame
		await process_frame
		_expect(not is_instance_id_valid(active_id), "old-generation node freed")
		ExplosionFx.warm_sprite_pool()
		var idle_ids: Array[int] = []
		for fx in ExplosionFx._sprite_pool:
			idle_ids.append(fx.get_instance_id())
		var closing := ExplosionFx.acquire_sprite()
		var closing_id := closing.get_instance_id()
		root.add_child(closing)
		ExplosionFx.shutdown()
		ExplosionFx.shutdown()
		for id in idle_ids:
			if id != closing_id:
				_expect(not is_instance_id_valid(id), "shutdown must free detached idle node")
		_expect(ExplosionFx.acquire_sprite() == null, "shutdown blocks new allocations")
		ExplosionFx.warm_sprite_pool()
		_expect(ExplosionFx._sprite_pool.is_empty(), "shutdown blocks rewarm")
		_expect(ExplosionFx.release_sprite_to_pool(closing), "closing return handled")
		await process_frame
		await process_frame
		_expect(not is_instance_id_valid(closing_id), "closing active node freed")
		ExplosionFx.begin_session()

	var audio := root.get_node("AudioManager")
	audio.music.select(&"battle")
	audio.play_ui(&"click")
	audio.play_world(&"ship", Vector2.ZERO)
	await process_frame
	_expect(audio.music.decks[audio.music.active].playing, "music starts")
	_expect(audio.ui_pool[0].playing, "UI starts")
	JetAudio.shutdown()
	JetAudio.shutdown()
	audio.play_world(&"ship", Vector2.ZERO)
	audio.play_ui(&"click")
	_expect(JetAudio.service == null, "shutdown blocks new audio")
	for voice in audio.ui_pool + audio.music.decks + audio.world.shots + audio.world.engines + audio.world.layers:
		_expect(not voice.playing and voice.stream == null, "playback released")
	if _failures.is_empty():
		print("runtime_cleanup_check: OK cycles=3 driver=%s" % AudioServer.get_driver_name())
		finish_check(0)
	else:
		for failure in _failures:
			printerr("runtime_cleanup_check: FAIL ", failure)
		finish_check(1)

func _expect(condition: bool, message: String) -> void:
	_Assert.keep(condition, message, _failures)
