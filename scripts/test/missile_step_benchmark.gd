extends "res://scripts/test/automated_check_tree.gd"

## 隔离诊断，使用默认 60 Hz 的物理步长。2 秒内弹体仍在飞行，排除爆炸和 GPU 绘制。
## 通过 deferred_check_runner.gd 启动，重复测量同一批次，跳过每轮前 10 步的分配。
func _initialize() -> void:
	var stage := Node2D.new()
	root.add_child(stage)
	current_scene = stage
	var scene := load("res://scene/entity/ship/battlecruiser_ship.tscn") as PackedScene
	var owner := scene.instantiate() as Ship
	var target := scene.instantiate() as Ship
	target.team_id = 1
	stage.add_child(owner)
	stage.add_child(target)
	target.position = Vector2(820, 0)
	await physics_frame
	await physics_frame
	if Engine.physics_ticks_per_second != 60:
		push_error("missile_step_benchmark requires 60 Hz")
		finish_check(1)
		return
	for n in [0, 18, 36, 144]:
		var times: Array[int] = []
		for trial in 12:
			var batch := MissileWeapon.Batch.new() as MissileSimulation
			stage.add_child(batch)
			for i in range(n / 6):
				if not batch.launch_volley(Vector2.ZERO, Vector2(320, 0), owner, target, 76, 0, 40, 3):
					finish_check(1)
					return
			batch.set_physics_process(false)
			for tick in 120:
				var start := Time.get_ticks_usec()
				batch.notification(Node.NOTIFICATION_PHYSICS_PROCESS)
				var elapsed := Time.get_ticks_usec() - start
				if tick >= 10:
					times.append(elapsed)
			if batch.get_live_count() != n or (n > 0 and batch.get_child(0).multimesh.instance_count == 0):
				push_error("simulation did not run")
				finish_check(1)
				return
			batch.free()
		times.sort()
		print("N=", n, " median_us=", times[times.size() / 2], " p95_us=", times[ceili(times.size() * 0.95) - 1])
	finish_check()
