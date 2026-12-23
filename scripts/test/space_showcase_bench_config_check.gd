extends SceneTree

## Headless：未知 case/span 必须失败；合法配置打印完整解析结果。

const _Assert := preload("res://scripts/test/check_assert.gd")

const _Config := preload("res://scripts/test/space_showcase_bench_config.gd")


func _initialize() -> void:
	var failures: PackedStringArray = []
	for hz in [60, 90, 120]:
		var fixed := _Config.parse(PackedStringArray(["baseline", "short", "--fixed-hz=%d" % hz, "--fixed-tick=1"]))
		_Assert.keep(fixed.ok and fixed.fixed_hz == hz, "fixed clock %d" % hz, failures)
	for args in [["--fixed-hz=90"], ["--fixed-tick=1", "--fixed-hz=0"]]:
		var invalid := _Config.parse(PackedStringArray(["baseline", "short"] + args))
		_Assert.keep(not invalid.ok, "invalid clock accepted", failures)
	var bad := _Config.parse(PackedStringArray(["not_a_real_case", "short"]))
	if bool(bad.get("ok", true)):
		failures.append("unknown case should fail")
	elif not String(bad.get("error", "")).contains("unknown case"):
		failures.append("unknown case error should mention unknown case")
	var bad_span := _Config.parse(PackedStringArray(["--case=baseline", "--span=forever"]))
	_Assert.keep(not (bool(bad_span.get("ok", true))), "unknown span should fail", failures)
	var missing := _Config.parse(PackedStringArray([]))
	_Assert.keep(not (bool(missing.get("ok", true))), "missing case should fail", failures)
	var ok := _Config.parse(PackedStringArray(["--case=baseline", "--span=long", "--probe=0", "--seed=7"]))
	if not bool(ok.get("ok", false)):
		failures.append("valid baseline/long should parse: %s" % String(ok.get("error", "")))
	else:
		_Assert.keep(not (absf(float(ok["warmup"]) - 10.0) > 0.001 or absf(float(ok["sample"]) - 170.0) > 0.001), "long span should be 10/170 (wall 180s)", failures)
		print("config %s" % _Config.dump_config(ok))
	var short_ok := _Config.parse(PackedStringArray(["--case=baseline", "--span=short", "--probe=0"]))
	if not bool(short_ok.get("ok", false)):
		failures.append("short should parse")
	elif absf(float(short_ok["warmup"]) - 3.0) > 0.001 or absf(float(short_ok["sample"]) - 12.0) > 0.001:
		failures.append("short span should be 3/12 (wall 15s)")
	var medium_ok := _Config.parse(PackedStringArray(["--case=baseline", "--span=medium", "--probe=0"]))
	if not bool(medium_ok.get("ok", false)):
		failures.append("medium should parse")
	elif absf(float(medium_ok["warmup"]) - 5.0) > 0.001 or absf(float(medium_ok["sample"]) - 45.0) > 0.001:
		failures.append("medium span should be 5/45 (wall 50s)")
		print("config %s" % _Config.dump_config(ok))
	var stress := _Config.parse(PackedStringArray(["--case=npcs_200", "--span=stress60", "--probe=0"]))
	if not bool(stress.get("ok", false)):
		failures.append("npcs_200/stress60 should parse: %s" % String(stress.get("error", "")))
	else:
		_Assert.keep(not (absf(float(stress["warmup"]) - 5.0) > 0.001 or absf(float(stress["sample"]) - 60.0) > 0.001), "stress60 should be warmup 5 + sample 60", failures)
	var marathon_short := _Config.parse(PackedStringArray(["--case=baseline", "--span=marathon_short", "--probe=0"]))
	if not bool(marathon_short.get("ok", false)):
		failures.append("marathon_short should parse: %s" % String(marathon_short.get("error", "")))
	elif absf(float(marathon_short["warmup"]) - 10.0) > 0.001 or absf(float(marathon_short["sample"]) - 180.0) > 0.001:
		failures.append("marathon_short should be 10/180")
	var marathon := _Config.parse(PackedStringArray(["--case=baseline", "--span=marathon", "--probe=0"]))
	if not bool(marathon.get("ok", false)):
		failures.append("marathon should parse: %s" % String(marathon.get("error", "")))
	elif absf(float(marathon["warmup"]) - 60.0) > 0.001 or absf(float(marathon["sample"]) - 25200.0) > 0.001:
		failures.append("marathon should be 60/25200")
	elif not _Config.is_marathon_span("marathon"):
		failures.append("is_marathon_span should recognize marathon")
		_Assert.keep(not (_Config.find_case("npcs_250").is_empty() or _Config.find_case("npcs_300").is_empty()), "npcs_250 and npcs_300 cases missing", failures)
	var hide_npcs := _Config.find_case("hide_npc_ships")
	var stop_npcs := _Config.find_case("stop_npc_ships")
	if hide_npcs.is_empty() or stop_npcs.is_empty():
		failures.append("hide/stop npc cases missing")
	elif String((hide_npcs["opts"]["isolate"] as Dictionary).get("npcs", "")) != "hide":
		failures.append("hide_npc_ships must be hide-only")
	elif String((stop_npcs["opts"]["isolate"] as Dictionary).get("npcs", "")) != "stop_script":
		failures.append("stop_npc_ships must stop_script")
	var all_no_fire := _Config.find_case("all_no_fire")
	if all_no_fire.is_empty():
		failures.append("all_no_fire case missing")
	else:
		var iso: Dictionary = all_no_fire["opts"]["isolate"]
		_Assert.keep(not (String(iso.get("npcs", "")) != "stop_fire" or String(iso.get("turrets", "")) != "stop_fire"), "all_no_fire must stop NPC and turret fire", failures)
	var projectiles_only := _Config.find_case("projectiles_only")
	if projectiles_only.is_empty():
		failures.append("projectiles_only case missing")
	else:
		var poi: Dictionary = projectiles_only["opts"]["isolate"]
		_Assert.keep(not (String(poi.get("weapons", "")) != "projectiles_only"), "projectiles_only must isolate weapons=projectiles_only", failures)
	if failures.is_empty():
		print("space_showcase_bench_config_check: OK")
		quit(0)
	else:
		for line in failures:
			push_error("space_showcase_bench_config_check: " + line)
		quit(1)
