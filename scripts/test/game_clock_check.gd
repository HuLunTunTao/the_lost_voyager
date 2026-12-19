extends "res://scripts/test/automated_check_tree.gd"

var failures := 0
var checks := 0


func _initialize() -> void:
	_run.call_deferred()


func check(ok: bool, message: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		if failures < 8:
			push_error(message)


func done(label: String) -> void:
	print(label, " COMPLETE checks=", checks, " failures=", failures, " muted=",AudioServer.is_bus_mute(0))
	finish_check(1 if failures else 0)


func _run() -> void:
	var clock := GameClock.new()
	var calls := {"second": 0, "ending": [], "started": [], "seen": 0}
	clock.second_elapsed.connect(func() -> void: calls.second += 1)
	clock.cycle_ending.connect(func() -> void: calls.ending.append(calls.seen))
	clock.cycle_started.connect(func(cycle: int) -> void:
		calls.started.append(cycle)
		calls.seen = cycle
	)

	clock.advance(0.5)
	check(clock.seconds == 0 and is_equal_approx(clock.remainder, 0.5), "不足一秒只积累余数")
	check(is_equal_approx(clock.cycle_progress(), 0.5 / 12.0), "时钟直接从自身余量给出进度")
	check(calls.second == 0 and calls.ending.is_empty() and calls.started.is_empty(), "未满一秒不发事件")

	clock.advance(0.5)
	check(clock.seconds == 1 and is_zero_approx(clock.remainder) and calls.second == 1, "满一秒发出一次事件")

	clock.advance(11.0)
	check(clock.seconds == 12 and clock.cycle == 1, "12 秒只推进一个周期")
	check(calls.second == 12, "每秒都发 per-second 事件")
	check(calls.ending == [0], "周期结束事件发生在周期编号递增之前")
	check(calls.started == [1], "周期开始事件带新周期")
	check(clock.cycle_progress() == 0.0, "周期开始后进度归零")

	clock.advance(6.0)
	check(clock.cycle == 1 and clock.cycle_progress_percent() == 50, "跨周期后进度继续更新")
	clock.advance(6.0)
	check(clock.cycle == 2 and calls.ending == [0, 1] and calls.started == [1, 2], "第二个周期结束顺序一致")

	var s := UniverseState.create_new()
	check(s.clock is GameClock and s.clock.cycle == 0, "世界状态持有独立时钟")
	s.advance_time(6.0)
	check(s.clock.cycle == 0 and s.clock.cycle_progress_percent() == 50, "世界只推进自己的时钟")
	s.advance_time(6.0)
	check(s.clock.cycle == 1 and s.ledger.cycle == 1, "时钟周期边界仍驱动经济系统")
	check(s.clock.cycle == 1, "经济系统不另行推进周期")
	done("game_clock")
