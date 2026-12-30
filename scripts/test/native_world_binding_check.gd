extends SceneTree

## 验证实际加载的 GDExtension 能建立世界、推进并恢复快照。
func _initialize() -> void:
	var world := NativeWorldSimulation.new()
	if not world.configure(47):
		_fail("configure")
		return
	var token := world.acquire_writer(1)
	if token == 0 or world.add_well(token, 1) != 0:
		_fail("register well")
		return
	world.advance(token, 60)
	if world.now() != 60:
		_fail("advance")
		return
	var restored := NativeWorldSimulation.new()
	if not restored.restore(world.snapshot()) or restored.now() != 60:
		_fail("restore")
		return
	var restored_token := restored.acquire_writer(1)
	if restored_token == 0:
		_fail("restore writer")
		return
	restored.advance(restored_token, 120)
	if restored.now() != 120:
		_fail("advance after restore")
		return
	print("native_world_binding_check: OK tick=", restored.now())
	quit()


func _fail(step: String) -> void:
	printerr("native_world_binding_check: failed at ", step)
	quit(1)
