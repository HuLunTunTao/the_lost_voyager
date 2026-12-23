extends RefCounted

## 太空 Showcase 基准命令行工具。未知测试档位或时长必须立即失败。

const SHOWCASE_SCENE := "res://scene/test/space_showcase_test.tscn"

const SPANS := {
	"short": {"warmup": 3.0, "sample": 12.0},
	"medium": {"warmup": 5.0, "sample": 45.0},
	"stress60": {"warmup": 5.0, "sample": 60.0},
	"long": {"warmup": 10.0, "sample": 170.0},
	"endurance": {"warmup": 10.0, "sample": 590.0},
	"marathon_short": {"warmup": 10.0, "sample": 180.0},
	"marathon_36m": {"warmup": 10.0, "sample": 2160.0},
	"marathon": {"warmup": 60.0, "sample": 25200.0},
}

const CASES: Array[Dictionary] = [
	{"name": "baseline", "opts": {}},
	{"name": "reinforce_replace", "opts": {"reinforcement_mode": "replace"}},
	{"name": "hide_background", "opts": {"isolate": {"background": "hide"}}},
	{"name": "stop_background", "opts": {"isolate": {"background": "stop_script"}}},
	{"name": "hide_celestial", "opts": {"isolate": {"celestial": "hide"}}},
	{"name": "stop_celestial", "opts": {"isolate": {"celestial": "stop_script"}}},
	{"name": "hide_portal", "opts": {"isolate": {"portal": "hide"}}},
	{"name": "stop_portal_collision", "opts": {"isolate": {"portal": "stop_collision"}}},
	{"name": "hide_hud", "opts": {"isolate": {"hud": "hide"}}},
	{"name": "stop_hud", "opts": {"isolate": {"hud": "stop_script"}}},
	{"name": "hide_stations", "opts": {"isolate": {"stations": "hide"}}},
	{"name": "stop_stations", "opts": {"isolate": {"stations": "stop_script"}}},
	{"name": "hide_npc_ships", "opts": {"isolate": {"npcs": "hide"}}},
	{"name": "stop_npc_ships", "opts": {"isolate": {"npcs": "stop_script"}}},
	{"name": "npc_no_collision", "opts": {"isolate": {"npcs": "stop_collision"}}},
	{"name": "npc_no_fire", "opts": {"isolate": {"npcs": "stop_fire"}}},
	{"name": "all_no_fire", "opts": {"isolate": {"npcs": "stop_fire", "turrets": "stop_fire"}}},
	{"name": "turrets_hide", "opts": {"isolate": {"turrets": "hide"}}},
	{"name": "turrets_stop_physics", "opts": {"isolate": {"turrets": "stop_physics"}}},
	{"name": "turrets_no_fire", "opts": {"isolate": {"turrets": "stop_fire"}}},
	{"name": "projectiles_only", "opts": {"isolate": {"weapons": "projectiles_only"}}},
	{"name": "turrets_0", "opts": {"turret_count": 0}},
	{"name": "turrets_12", "opts": {"turret_count": 12}},
	{"name": "turrets_24", "opts": {"turret_count": 24}},
	{"name": "turrets_48", "opts": {"turret_count": 48}},
	{"name": "npcs_24", "opts": {"npc_count": 24}},
	{"name": "npcs_30", "opts": {"npc_count": 30}},
	{"name": "npcs_72", "opts": {"npc_count": 72}},
	{"name": "npcs_150", "opts": {"npc_count": 150}},
	{"name": "npcs_200", "opts": {"npc_count": 200}},
	{"name": "npcs_250", "opts": {"npc_count": 250}},
	{"name": "npcs_300", "opts": {"npc_count": 300}},
	# 旧名保留并映射到真实语义，避免再把“隐藏”当成停火。
	{"name": "no_background_shader", "opts": {"isolate": {"background": "hide"}}},
	{"name": "no_celestial_shaders", "opts": {"isolate": {"celestial": "stop_script"}}},
	{"name": "no_portal", "opts": {"isolate": {"portal": "hide"}}},
	{"name": "no_station_turrets", "opts": {"isolate": {"stations": "stop_script"}}},
	{"name": "no_npc_ships", "opts": {"isolate": {"npcs": "stop_script"}}},
	{"name": "no_hud", "opts": {"isolate": {"hud": "hide"}}},
	{"name": "combat_idle", "opts": {"isolate": {"turrets": "stop_physics"}}},
	{"name": "combat_fire", "opts": {}},
]


static func case_names() -> PackedStringArray:
	var names: PackedStringArray = []
	for item in CASES:
		names.append(String(item["name"]))
	return names


static func find_case(token: String) -> Dictionary:
	for item in CASES:
		if String(item["name"]) == token:
			return item
	return {}


static func parse(args: PackedStringArray) -> Dictionary:
	var cfg := {
		"ok": true,
		"error": "",
		"case": "",
		"span": "",
		"warmup": -1.0,
		"sample": -1.0,
		"out": "",
		"probe": false,
		"seed": -1,
		"record": "",
		"replay": "",
		"fixed_tick": false,
		"fixed_hz": 0,
		"vsync": -1,
		"max_fps": -1,
		"revision": "",
		"opts": {},
	}
	var positional: PackedStringArray = []
	for raw in args:
		var arg := String(raw)
		if arg.begins_with("--"):
			var body := arg.substr(2)
			var key := body
			var value := "1"
			var eq := body.find("=")
			if eq >= 0:
				key = body.substr(0, eq)
				value = body.substr(eq + 1)
			var err := _apply_flag(cfg, key, value)
			if not err.is_empty():
				return _fail("unknown or invalid flag --%s: %s" % [key, err])
		else:
			positional.append(arg)
	if positional.size() >= 1 and String(cfg["case"]).is_empty():
		cfg["case"] = positional[0]
	if positional.size() >= 2 and String(cfg["span"]).is_empty():
		cfg["span"] = positional[1]
	if positional.size() >= 3:
		return _fail("unexpected extra argument: %s" % positional[2])
	if String(cfg["case"]).is_empty():
		return _fail("missing --case (known: %s)" % ", ".join(case_names()))
	var case_row := find_case(String(cfg["case"]))
	if case_row.is_empty():
		return _fail("unknown case '%s' (known: %s)" % [cfg["case"], ", ".join(case_names())])
	cfg["opts"] = (case_row["opts"] as Dictionary).duplicate(true)
	if String(cfg["span"]).is_empty() and float(cfg["warmup"]) < 0.0 and float(cfg["sample"]) < 0.0:
		return _fail("missing --span or --warmup/--sample (known spans: %s)" % ", ".join(_span_names()))
	if not String(cfg["span"]).is_empty():
		if not SPANS.has(String(cfg["span"])):
			return _fail("unknown span '%s' (known: %s)" % [cfg["span"], ", ".join(_span_names())])
		var span: Dictionary = SPANS[String(cfg["span"])]
		if float(cfg["warmup"]) < 0.0:
			cfg["warmup"] = float(span["warmup"])
		if float(cfg["sample"]) < 0.0:
			cfg["sample"] = float(span["sample"])
	if float(cfg["warmup"]) < 0.0 or float(cfg["sample"]) < 0.0:
		return _fail("warmup and sample must both be set")
	if float(cfg["sample"]) <= 0.0:
		return _fail("sample duration must be > 0")
	if int(cfg["fixed_hz"]) > 0 and not cfg["fixed_tick"]:
		return _fail("--fixed-hz requires --fixed-tick=1")
	return cfg


static func is_marathon_span(span: String) -> bool:
	return span == "marathon" or span == "marathon_short" or span == "marathon_36m"


static func dump_config(cfg: Dictionary) -> String:
	var keys := cfg.keys()
	keys.sort()
	var parts: PackedStringArray = []
	for key in keys:
		if key == "ok" or key == "error":
			continue
		parts.append("%s=%s" % [String(key), _fmt(cfg[key])])
	return " ".join(parts)


static func _apply_flag(cfg: Dictionary, key: String, value: String) -> String:
	match key:
		"case":
			cfg["case"] = value
		"span":
			cfg["span"] = value
		"warmup":
			if not value.is_valid_float():
				return "not a number"
			cfg["warmup"] = float(value)
		"sample":
			if not value.is_valid_float():
				return "not a number"
			cfg["sample"] = float(value)
		"out":
			cfg["out"] = value
		"probe":
			cfg["probe"] = _truthy(value)
		"seed":
			if not value.is_valid_int():
				return "not an int"
			cfg["seed"] = int(value)
		"record":
			cfg["record"] = value
			cfg["fixed_tick"] = true
		"replay":
			cfg["replay"] = value
			cfg["fixed_tick"] = true
		"fixed-tick", "fixed_tick":
			cfg["fixed_tick"] = _truthy(value)
		"fixed-hz":
			if value not in ["60", "90", "120"]:
				return "expected 60, 90 or 120"
			cfg["fixed_hz"] = int(value)
		"vsync":
			if not value.is_valid_int():
				return "not an int"
			cfg["vsync"] = int(value)
		"max-fps", "max_fps":
			if not value.is_valid_int():
				return "not an int"
			cfg["max_fps"] = int(value)
		"revision":
			cfg["revision"] = value
		_:
			return "unsupported"
	return ""


static func _span_names() -> PackedStringArray:
	var names: PackedStringArray = []
	for key in SPANS.keys():
		names.append(String(key))
	names.sort()
	return names


static func _fail(message: String) -> Dictionary:
	return {"ok": false, "error": message}


static func _truthy(value: String) -> bool:
	var v := value.to_lower()
	return v == "1" or v == "true" or v == "yes" or v == "on"


static func _fmt(value: Variant) -> String:
	if value is Dictionary:
		return JSON.stringify(value)
	return str(value)
