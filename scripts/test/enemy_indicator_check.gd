extends SceneTree

## Headless：环直径跟视口短边；箭头在环外；环内敌人不画箭头。


const _Assert := preload("res://scripts/test/check_assert.gd")

func _initialize() -> void:
	var failures: PackedStringArray = []
	var ring := EnemyIndicator.radius_from_view(Vector2(2200, 1200), 0.8)
	_Assert.keep(not (absf(ring - 480.0) > 0.01), "1200*0.8/2 should be 480, got %s" % ring, failures)
	var tall := EnemyIndicator.radius_from_view(Vector2(800, 1600), 0.8)
	_Assert.keep(not (absf(tall - 320.0) > 0.01), "800*0.8/2 should be 320, got %s" % tall, failures)
	var arrow_r := EnemyIndicator.arrow_radius_outside(480.0, 38.5, 6.0)
	_Assert.keep(not (arrow_r <= 480.0), "arrow radius should sit outside the ring", failures)
	_Assert.keep(not (EnemyIndicator.enemy_needs_arrow(200.0, 480.0)), "enemy inside the ring should not need an arrow", failures)
	_Assert.keep(EnemyIndicator.enemy_needs_arrow(500.0, 480.0), "enemy outside the ring should need an arrow", failures)
	var safe := Rect2(0, 0, 1200, 1136)
	_Assert.keep(is_equal_approx(EnemyIndicator.ring_radius_for_center(Vector2(600, 568), safe, 480.0), 480.0),
		"ring keeps base radius when it fits the safe area", failures)
	_Assert.keep(is_equal_approx(EnemyIndicator.ring_radius_for_center(Vector2(600, 1000), safe, 480.0), 136.0),
		"ring shrinks to stay inside the safe area instead of disappearing", failures)
	_Assert.keep(is_equal_approx(EnemyIndicator.ring_radius_for_center(Vector2(600, 1000), safe, 480.0, 2.0), 68.0),
		"ring fit accounts for canvas scale", failures)
	_Assert.keep(EnemyIndicator.ring_radius_for_center(Vector2(-10, 500), safe, 480.0) == 0.0,
		"ring hides only when the player leaves the safe area", failures)
	if failures.is_empty():
		print("enemy_indicator_check: OK")
		quit(0)
	else:
		for line in failures:
			push_error("enemy_indicator_check: " + line)
		quit(1)
