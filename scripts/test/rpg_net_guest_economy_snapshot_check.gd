extends "res://scripts/test/counted_check_tree.gd"

## 房主会话快照契约扩展（来宾经济/实际泊位/市场版本）独立验收：
## - session 端口可选键 guest_economy / market_versions 严格校验（操作者/商品/站点/泊位范围与唯一性/纯数据/凭据键拒绝）；
## - 旧快照缺少新键仍可读（校验通过；导入后默认未停靠/泊位 -1/默认钱包与货舱容量）；
## - 真实 RpgSessionAuthorityPort export_state/import_state 往返：钱包/货舱/容量/停靠站/泊位/市场版本恢复，
##   房间配置 docked_station 不伪造靠泊，重复 configure_operator 保留实际停靠；
## - 凭据（token/operator_tokens 等）不进入端口快照且被拒绝。
## 运行（独立 HOME）：AUTOMATED_TEST_MUTE_AUDIO=1 CPP_DRAW_TEST_SCRIPT=res://scripts/test/rpg_net_guest_economy_snapshot_check.gd \
##   Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd
const HostSnapshot := preload("res://scripts/net/rpg_host_session_snapshot.gd")
const PortScript := preload("res://scripts/net/rpg_session_authority_port.gd")

func _run() -> void:
	if OS.get_environment("VOYAGER_TEST_USER_DIR_ISOLATED") != "1":
		check(false, "请用隔离用户目录运行本检查")
		done("rpg_net_guest_economy_snapshot")
		return
	_test_contract_validation()
	_test_port_roundtrip_and_defaults()
	done("rpg_net_guest_economy_snapshot")

func _base_port_data() -> Dictionary:
	return {
		"defense": {
			"operators": {
				&"guest": {"operator": &"guest", "well": &"qiming_hub", "ship": &"guest_ship",
					"ships": [&"guest_ship"], "permissions": [&"all"], "control_mode": &"player"},
				&"other": {"operator": &"other", "well": &"qiming_hub", "ship": &"other_ship",
					"ships": [&"other_ship"], "permissions": [&"all"], "control_mode": &"player"},
			},
			"ship_control": {&"guest_ship": &"player", &"other_ship": &"player"},
			"ship_owner": {&"guest_ship": &"guest", &"other_ship": &"other"},
			"offline_since": {},
		},
		"host_operator": &"player",
		"host_ship": &"player",
		"room_name": "contract_room",
	}

func _guest_economy_row() -> Dictionary:
	return {"wallet": 883, "cargo": {"compute_chip": 1, "fusion_cell": 2}, "cargo_capacity": 20,
		"docked_station": &"qiming_station", "berth": 0}

func _guest_ship_row() -> Dictionary:
	return {"operator": &"guest", "well": &"qiming_hub", "entity_id": "guest_ship", "name": "NetPlayer_guest_ship",
		"team": 0, "position": Vector2(-640.0, -200.0), "rotation": 0.4, "rotation_node": 0.4,
		"velocity": Vector2(12.0, -3.0), "hp": 312, "shield": 44.5, "since_last_hit": 0.8,
		"cooling_remaining": 61.0, "overheated": false, "weapons_armed": true,
		"weapons": [{"ammo": 7, "cooldown_left": 0.3, "can_fire": true, "regen_bank": 0.2,
			"sustain_left": 0.0, "damage_accum": 0.0, "firing_team": -1}, {}, {}, {}],
		"dead": false, "death_event_sent": false}

func _port(data: Dictionary) -> Dictionary:
	return {"kind": "session", "data": data}

func _test_contract_validation() -> void:
	# 1) 旧快照（无 guest_economy / market_versions）仍通过严格校验
	var old_data := _base_port_data()
	check(HostSnapshot.validate_port(_port(old_data)).is_empty(), "旧 session 端口快照（缺新可选键）仍通过校验")
	# 2) 新键合法（含空字典与完整值）
	var new_data := _base_port_data()
	new_data["guest_economy"] = {&"guest": _guest_economy_row(), &"other": {"wallet": 0, "cargo": {}, "cargo_capacity": 1, "docked_station": &"", "berth": -1}}
	new_data["market_versions"] = {"qiming_station/compute_chip": 1, "qiming_station/fusion_cell": 0}
	check(HostSnapshot.validate_port(_port(new_data)).is_empty(), "含合法 guest_economy/market_versions 的 session 端口快照通过校验")
	var empty_new := _base_port_data()
	empty_new["guest_economy"] = {}
	empty_new["market_versions"] = {}
	check(HostSnapshot.validate_port(_port(empty_new)).is_empty(), "空 guest_economy/market_versions 字典通过校验")
	# 2b) guest_ships 合法（存活/死亡/空字典）与旧快照兼容
	var ships_data := _base_port_data()
	ships_data["guest_ships"] = {&"guest_ship": _guest_ship_row()}
	check(HostSnapshot.validate_port(_port(ships_data)).is_empty(), "含合法 guest_ships（存活舰体状态）的 session 端口快照通过校验")
	var dead_data := _base_port_data()
	var dead_row := _guest_ship_row()
	dead_row["dead"] = true
	dead_row["death_event_sent"] = true
	dead_row["hp"] = 0
	dead_row["shield"] = 0.0
	dead_data["guest_ships"] = {&"guest_ship": dead_row}
	check(HostSnapshot.validate_port(_port(dead_data)).is_empty(), "guest_ships 死亡状态行通过校验")
	var empty_ships := _base_port_data()
	empty_ships["guest_ships"] = {}
	check(HostSnapshot.validate_port(_port(empty_ships)).is_empty(), "空 guest_ships 字典通过校验")
	check(HostSnapshot.validate_port(_port(_base_port_data())).is_empty(), "旧快照缺 guest_ships 仍通过校验")
	# 3) 结构/操作者/数值/泊位一致性/重复泊位
	var bad_cases: Array = []
	var d: Dictionary
	var row: Dictionary
	d = _base_port_data()
	d["guest_economy"] = []
	bad_cases.append(["guest_economy 非字典", d])
	d = _base_port_data()
	d["guest_economy"] = {&"ghost": _guest_economy_row()}
	bad_cases.append(["未知操作者", d])
	d = _base_port_data()
	d["guest_economy"] = {&"Bad Id!": _guest_economy_row()}
	bad_cases.append(["非法操作者 ID", d])
	bad_cases.append(["负钱包", _bad_economy("wallet", -1)])
	bad_cases.append(["浮点钱包", _bad_economy("wallet", 1.5)])
	bad_cases.append(["货舱容量 0", _bad_economy("cargo_capacity", 0)])
	bad_cases.append(["货舱数量 0", _bad_economy("cargo", {"compute_chip": 0})])
	bad_cases.append(["货舱数量负", _bad_economy("cargo", {"compute_chip": -2})])
	bad_cases.append(["货舱商品名含斜杠", _bad_economy("cargo", {"bad/item": 1})])
	d = _base_port_data()
	row = _guest_economy_row()
	row["docked_station"] = ""
	row["berth"] = 0
	d["guest_economy"] = {&"guest": row}
	bad_cases.append(["未停靠但泊位非 -1", d])
	d = _base_port_data()
	row = _guest_economy_row()
	row["docked_station"] = &"qiming_station"
	row["berth"] = -1
	d["guest_economy"] = {&"guest": row}
	bad_cases.append(["停靠但泊位 -1", d])
	bad_cases.append(["泊位越界", _bad_economy("berth", 64)])
	d = _base_port_data()
	d["guest_economy"] = {&"guest": _guest_economy_row(), &"other": _guest_economy_row()}
	bad_cases.append(["同站同泊位冲突", d])
	bad_cases.append(["来宾经济行未知键", _bad_economy("extra", 1)])
	bad_cases.append(["来宾经济行夹带 token", _bad_economy("token", "leak")])
	bad_cases.append(["货舱夹带 token 键", _bad_economy("cargo", {"compute_chip": 1, "token": 2})])
	# 4) market_versions 校验
	d = _base_port_data()
	d["market_versions"] = []
	bad_cases.append(["market_versions 非字典", d])
	d = _base_port_data()
	d["market_versions"] = {"qiming_station": 1}
	bad_cases.append(["市场键缺商品", d])
	d = _base_port_data()
	d["market_versions"] = {"qiming_station/compute_chip/extra": 1}
	bad_cases.append(["市场键多段", d])
	d = _base_port_data()
	d["market_versions"] = {"/compute_chip": 1}
	bad_cases.append(["市场键空站点", d])
	d = _base_port_data()
	d["market_versions"] = {"qiming_station/compute_chip": -1}
	bad_cases.append(["市场版本负", d])
	d = _base_port_data()
	d["market_versions"] = {"qiming_station/compute_chip": 1.5}
	bad_cases.append(["市场版本浮点", d])
	d = _base_port_data()
	d["market_versions"] = {"qiming_station/compute_chip": 1000000001}
	bad_cases.append(["市场版本越界", d])
	d = _base_port_data()
	d["market_versions"] = {"qiming_station/compute_chip": 1, "operator_tokens": 1}
	bad_cases.append(["市场版本夹带凭据键", d])
	# 4b) guest_ships 严格校验
	d = _base_port_data()
	d["guest_ships"] = []
	bad_cases.append(["guest_ships 非字典", d])
	d = _base_port_data()
	d["guest_ships"] = {"": _guest_ship_row()}
	bad_cases.append(["舰船 ID 空", d])
	d = _base_port_data()
	d["guest_ships"] = {&"guest_ship": []}
	bad_cases.append(["舰体行非字典", d])
	bad_cases.append(["舰体行未知键", _bad_ship("extra", 1)])
	bad_cases.append(["舰体未知操作者", _bad_ship("operator", &"ghost")])
	bad_cases.append(["舰体归属不符（other 不拥有 guest_ship）", _bad_ship("operator", &"other")])
	d = _base_port_data()
	d["defense"]["operators"][&"guest"]["ships"] = [&"guest_ship", &"guest_ship_2"]
	row = _guest_ship_row()
	row["entity_id"] = "guest_ship_2"
	d["guest_ships"] = {&"guest_ship": _guest_ship_row(), &"guest_ship_2": row}
	bad_cases.append(["同一操作者多条舰体记录", d])
	bad_cases.append(["entity_id 与舰船 ID 不一致", _bad_ship("entity_id", "other_ship")])
	bad_cases.append(["舰体井为空", _bad_ship("well", "")])
	bad_cases.append(["舰体名称非字符串", _bad_ship("name", 5)])
	bad_cases.append(["舰体队伍非整数", _bad_ship("team", "0")])
	bad_cases.append(["舰体位置非 Vector2", _bad_ship("position", [1.0, 2.0])])
	bad_cases.append(["舰体速度非有限", _bad_ship("velocity", Vector2(INF, 0.0))])
	bad_cases.append(["舰体朝向非数字", _bad_ship("rotation", "0.5")])
	bad_cases.append(["舰体 HP 负", _bad_ship("hp", -1)])
	bad_cases.append(["舰体 HP 浮点", _bad_ship("hp", 1.5)])
	bad_cases.append(["舰体 HP 越界", _bad_ship("hp", 1000001)])
	bad_cases.append(["舰体护盾负", _bad_ship("shield", -0.5)])
	bad_cases.append(["舰体受击计时负", _bad_ship("since_last_hit", -1.0)])
	bad_cases.append(["舰体散热余量负", _bad_ship("cooling_remaining", -2.0)])
	bad_cases.append(["舰体过热标志非布尔", _bad_ship("overheated", 1)])
	bad_cases.append(["舰体死亡标志非布尔", _bad_ship("dead", "no")])
	bad_cases.append(["舰体武器槽数量不符", _bad_ship("weapons", [{}, {}, {}])])
	bad_cases.append(["舰体武器槽非字典", _bad_ship("weapons", [[], {}, {}, {}])])
	bad_cases.append(["舰体武器行未知键", _bad_ship("weapons", [{"ammo": 1, "extra": 2}, {}, {}, {}])])
	bad_cases.append(["舰体武器弹药负", _bad_ship("weapons", [{"ammo": -1, "cooldown_left": 0.0, "can_fire": false, "regen_bank": 0.0, "sustain_left": 0.0, "damage_accum": 0.0, "firing_team": -1}, {}, {}, {}])])
	bad_cases.append(["舰体武器冷却负", _bad_ship("weapons", [{"ammo": 1, "cooldown_left": -0.1, "can_fire": false, "regen_bank": 0.0, "sustain_left": 0.0, "damage_accum": 0.0, "firing_team": -1}, {}, {}, {}])])
	bad_cases.append(["舰体武器可开火非布尔", _bad_ship("weapons", [{"ammo": 1, "cooldown_left": 0.0, "can_fire": "yes", "regen_bank": 0.0, "sustain_left": 0.0, "damage_accum": 0.0, "firing_team": -1}, {}, {}, {}])])
	bad_cases.append(["舰体武器开火队伍越界", _bad_ship("weapons", [{"ammo": 1, "cooldown_left": 0.0, "can_fire": false, "regen_bank": 0.0, "sustain_left": 0.0, "damage_accum": 0.0, "firing_team": -2}, {}, {}, {}])])
	bad_cases.append(["舰体行夹带 token 凭据键", _bad_ship("token", "leak")])
	for case in bad_cases:
		var label: String = String(case[0])
		var err := HostSnapshot.validate_port(_port(case[1]))
		check(not err.is_empty(), "非法快照被拒绝：" + label + "（%s）" % err)

func _bad_economy(field: String, value: Variant) -> Dictionary:
	var d := _base_port_data()
	var row := _guest_economy_row()
	row[field] = value
	d["guest_economy"] = {&"guest": row}
	return d

func _bad_ship(field: String, value: Variant) -> Dictionary:
	var d := _base_port_data()
	var row := _guest_ship_row()
	row[field] = value
	d["guest_ships"] = {&"guest_ship": row}
	return d

func _test_port_roundtrip_and_defaults() -> void:
	var s := UniverseState.create_new()
	var port: Variant = PortScript.new()
	check(bool(port.bind_session(s, null, {"host_operator": &"player", "host_ship": &"player"})), "真实端口绑定 UniverseState.defense")
	# 1) 房间配置 docked_station 被忽略：新来宾初始未停靠/泊位 -1
	port.configure_operator(&"guest", {"well": &"qiming_hub", "ships": [&"guest_ship"], "ship": &"guest_ship",
		"credits": 500, "cargo": {&"compute_chip": 2}, "cargo_capacity": 12, "docked_station": &"qiming_station"})
	check(StringName(port._operator_docked(&"guest")) == &"" and int(port._operator_berth(&"guest")) == -1, "configure_operator 的 docked_station 配置被忽略（初始未停靠/泊位 -1）")
	check(int(port._operator_wallet(&"guest")) == 500 and int(port._operator_cargo_qty(&"guest", &"compute_chip")) == 2 and int(port._operator_cargo_cap(&"guest")) == 12, "初始钱包/货舱/容量配置生效")
	# 2) 构造已停靠/市场版本状态（经真实端口 import_state，模拟重启后恢复）并导出往返
	var st: Dictionary = port.export_state()
	check(HostSnapshot.validate_port(st).is_empty(), "真实端口导出状态通过快照契约校验")
	check(st.data.has("guest_economy") and st.data.has("market_versions"), "真实端口导出含 guest_economy/market_versions")
	var data: Dictionary = _base_port_data()
	data["defense"]["operators"] = {&"guest": {"operator": &"guest", "well": &"qiming_hub", "ship": &"guest_ship",
		"ships": [&"guest_ship"], "permissions": [&"all"], "control_mode": &"docked", "title": "guest"}}
	data["defense"]["ship_control"] = {&"guest_ship": &"docked"}
	data["defense"]["ship_owner"] = {&"guest_ship": &"guest"}
	data["guest_economy"] = {&"guest": {"wallet": 883, "cargo": {"compute_chip": 1}, "cargo_capacity": 20,
		"docked_station": &"qiming_station", "berth": 0}}
	data["market_versions"] = {"qiming_station/compute_chip": 1, "qiming_station/red_iron_ore": 0}
	data["guest_ships"] = {&"guest_ship": _guest_ship_row()}
	check(port.import_state({"kind": "session", "data": data}), "含新键的有效会话端口快照导入成功")
	check(StringName(port._operator_docked(&"guest")) == &"qiming_station" and int(port._operator_berth(&"guest")) == 0, "导入恢复实际停靠站/泊位 #0")
	check(int(port._operator_wallet(&"guest")) == 883 and int(port._operator_cargo_qty(&"guest", &"compute_chip")) == 1 and int(port._operator_cargo_cap(&"guest")) == 20, "导入恢复钱包/货舱/容量")
	check(int(port._market_version(&"qiming_station", &"compute_chip")) == 1 and int(port._market_version(&"qiming_station", &"red_iron_ore")) == 0, "导入恢复市场版本 compute_chip v1/red_iron_ore v0")
	check(port._ship_records.has(&"guest_ship") and int(port._ship_record(&"guest_ship").get("hp", -1)) == 312 and is_equal_approx(float(port._ship_record(&"guest_ship").get("shield", -1.0)), 44.5), "导入恢复来宾舰持久舰体状态（HP 312/盾 44.5）")
	var exp: Dictionary = port.export_state()
	var exp_row: Dictionary = exp.data.guest_economy.get(&"guest", exp.data.guest_economy.get("guest", {}))
	check(int(exp_row.get("wallet", -1)) == 883 and int(exp_row.get("berth", -1)) == 0 and StringName(String(exp_row.get("docked_station", ""))) == &"qiming_station" and int((exp_row.get("cargo", {}) as Dictionary).get("compute_chip", 0)) == 1 and int(exp_row.get("cargo_capacity", 0)) == 20, "导出快照往返保持钱包/货舱/容量/停靠/泊位")
	check(int(exp.data.market_versions.get("qiming_station/compute_chip", -1)) == 1 and HostSnapshot.validate_port(exp).is_empty(), "导出快照往返保持市场版本并通过校验")
	var exp_ship: Dictionary = exp.data.guest_ships.get(&"guest_ship", exp.data.guest_ships.get("guest_ship", {}))
	check(int(exp_ship.get("hp", -1)) == 312 and is_equal_approx(float(exp_ship.get("shield", -1.0)), 44.5) and int(exp_ship.get("weapons", [{}])[0].get("ammo", -1)) == 7 and is_equal_approx(float(exp_ship.get("cooling_remaining", -1.0)), 61.0) and (exp_ship.get("position", Vector2.ZERO) as Vector2).is_equal_approx(Vector2(-640.0, -200.0)) and not bool(exp_ship.get("dead", true)), "导出快照往返保持来宾舰 HP/盾/弹药/冷却/姿态/存活状态")
	check(not _has_key(exp, "token") and not _has_key(exp, "operator_tokens"), "端口快照不含 token/operator_tokens 凭据字段")
	# 3) 运行期重复 configure_operator（改权限/钱包）保留实际停靠与泊位
	port.configure_operator(&"guest", {"well": &"qiming_hub", "ships": [&"guest_ship"], "ship": &"guest_ship",
		"permissions": [&"order"], "credits": 700, "docked_station": &""})
	check(StringName(port._operator_docked(&"guest")) == &"qiming_station" and int(port._operator_berth(&"guest")) == 0, "重复 configure_operator 不改写实际停靠/泊位（含显式 docked_station 覆盖）")
	check(int(port._operator_wallet(&"guest")) == 700, "重复 configure_operator 可更新钱包配置")
	# 4) 旧快照（无新键）导入：默认未停靠/泊位 -1/默认钱包 1200/容量 20/空货舱，且再次导出写出新键
	var old := _base_port_data()
	old["defense"]["operators"] = {&"guest": {"operator": &"guest", "well": &"qiming_hub", "ship": &"guest_ship",
		"ships": [&"guest_ship"], "permissions": [&"all"], "control_mode": &"player"}}
	old["defense"]["ship_control"] = {&"guest_ship": &"player"}
	old["defense"]["ship_owner"] = {&"guest_ship": &"guest"}
	check(port.import_state({"kind": "session", "data": old}), "旧快照（无 guest_economy/market_versions）导入成功（向后兼容）")
	check(StringName(port._operator_docked(&"guest")) == &"" and int(port._operator_berth(&"guest")) == -1, "旧快照导入后来宾默认未停靠/泊位 -1")
	check(int(port._operator_wallet(&"guest")) == 1200 and int(port._operator_cargo_cap(&"guest")) == 20 and (port._operator_cargo_map(&"guest") as Dictionary).is_empty(), "旧快照导入后来宾默认钱包 1200/容量 20/空货舱")
	check(port._ship_records.is_empty() and (port.export_state().data.guest_ships as Dictionary).is_empty(), "旧快照缺 guest_ships 导入无舰体记录，导出空字典")
	check(port.market_versions.is_empty() and HostSnapshot.validate_port(port.export_state()).is_empty(), "旧快照导入后市场版本为空，再次导出含新可选键且通过校验")
	port.cleanup()

func _has_key(value: Variant, forbidden: String) -> bool:
	match typeof(value):
		TYPE_DICTIONARY:
			for key in (value as Dictionary):
				if str(key).to_lower() == forbidden or _has_key((value as Dictionary)[key], forbidden):
					return true
			return false
		TYPE_ARRAY:
			for item in (value as Array):
				if _has_key(item, forbidden):
					return true
			return false
	return false
