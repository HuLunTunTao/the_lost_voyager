extends "res://scripts/test/counted_check_tree.gd"

## 来宾只读重力井场景离线检查（不联网、无本地 UniverseState）：
## 场景解析/未入房状态、无 RpgBattleHosts、HUD/按钮/顶栏、只读呈现舰船节点关闭处理且不注册战斗宿主、
## 快照插值数学（样本间插值/短时外推/外推上限保持）、快照主题与舰船行吸收、客户端防务面板未入房时走网关拒绝。
## 运行（独立 HOME）：AUTOMATED_TEST_MUTE_AUDIO=1 CPP_DRAW_TEST_SCRIPT=res://scripts/test/rpg_net_guest_scene_check.gd \
##   Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd
const GuestScene: PackedScene = preload("res://scene/ground/rpg_guest_well.tscn")
const ShipInput := preload("res://scripts/net/rpg_ship_input.gd")
const Gateway := preload("res://scripts/net/rpg_net_gateway.gd")
const DefensePanelScript := preload("res://scripts/net/rpg_guest_defense_panel.gd")
const BattleScopeScript := preload("res://scripts/entity/battle_scope.gd")

func _run() -> void:
	if OS.get_environment("VOYAGER_TEST_USER_DIR_ISOLATED") != "1":
		check(false, "请用隔离用户目录运行本检查")
		done("rpg_net_guest_scene")
		return
	RpgSession.reset()
	check(RpgSession.state == null and RpgSession.net_runtime_or_null() == null, "检查开始：无本地 UniverseState、未加入房间")
	var guest: Node = GuestScene.instantiate()
	root.add_child(guest)
	for i in 4:
		await process_frame
	check(guest != null and guest.name == "RpgGuestWell", "来宾重力井场景可实例化")
	check(RpgSession.state == null and RpgSession.net_client_active == false, "场景实例化不创建本地 UniverseState")
	check(root.get_node_or_null("RpgBattleHosts") == null, "来宾场景不创建 RpgBattleHosts / RpgBattleService")
	check(guest.status() == &"left" and guest.status_text().contains("未加入房间"), "未入房时状态为 left 并提示未加入房间")
	var banner := guest.find_child("GuestBanner", true, false) as Label
	check(banner != null and banner.visible and banner.text.contains("未加入房间"), "未入房时显示连接状态横幅")
	check(guest.find_child("GuestTopBar", true, false) != null and guest.find_child("GuestStatusPanel", true, false) != null, "复用 RpgTopBar 顶栏并显示来宾状态面板")
	for btn_name in ["DisconnectButton", "ReconnectButton", "DefenseButton", "LeaveButton"]:
		check(guest.find_child(btn_name, true, false) is Button, "来宾 HUD 提供按钮 " + btn_name)
	var panel: Variant = guest.defense_panel()
	check(panel != null and panel is PanelContainer and panel.visible == false, "来宾防务面板存在且默认隐藏（点「军令」展开）")
	# ---- 插值数学 ----
	guest.interpolation_delay_ms = 140.0
	guest.max_extrapolation_ms = 140.0
	var samples: Array = [
		{"tick": 100, "recv_ms": 1000, "x": 0.0, "y": 0.0, "vx": 60.0, "vy": 0.0, "rotation": 0.0},
		{"tick": 106, "recv_ms": 1000, "x": 60.0, "y": 0.0, "vx": 60.0, "vy": 0.0, "rotation": 0.5},
	]
	var r_hold: Dictionary = guest.call("_sample_at", samples, 1000)
	check(r_hold.mode == "hold" and is_equal_approx(r_hold.pos.x, 0.0), "渲染时钟早于首样本时保持首样本（不倒退）")
	var r_buf: Dictionary = guest.call("_sample_at", samples, 1050)
	# render_tick = 106 + 50ms*0.06 - 8.4 = 100.6 → alpha 0.1 → x=6
	check(r_buf.mode == "buffered" and absf(r_buf.pos.x - 6.0) < 0.6 and absf(r_buf.rot - 0.05) < 0.02, "样本间线性插值位置/朝向（tick 100.6 → x≈6, rot≈0.05）")
	var r_buf2: Dictionary = guest.call("_sample_at", samples, 1100)
	# render_tick = 106 + 6 - 8.4 = 103.6 → alpha 0.6 → x=36
	check(r_buf2.mode == "buffered" and absf(r_buf2.pos.x - 36.0) < 0.6, "样本间插值中段（tick 103.6 → x≈36）")
	var r_end: Dictionary = guest.call("_sample_at", samples, 1140)
	check(r_end.mode == "buffered" and absf(r_end.pos.x - 60.0) < 0.6, "延迟窗口到达末样本时落在末样本位置（x≈60）")
	var r_ext: Dictionary = guest.call("_sample_at", samples, 1200)
	# render_tick = 106 + 12 - 8.4 = 109.6 → 超出末样本 3.6 tick = 60ms ≤ 140ms → 外推 x = 60 + 60*0.06 = 63.6
	check(r_ext.mode == "extrapolated" and absf(r_ext.pos.x - 63.6) < 0.6, "快照迟到时按末速度短时外推（60ms → x≈63.6）")
	var r_cap: Dictionary = guest.call("_sample_at", samples, 1400)
	# 超出 200ms > 140ms → 外推封顶 140ms → x = 60 + 60*0.14 = 68.4 并保持
	check(r_cap.mode == "hold" and absf(r_cap.pos.x - 68.4) < 0.6, "外推超过上限后保持封顶位置（不无限漂移/不跳变）")
	check(is_equal_approx(float(r_cap.rot), 0.5), "外推/保持阶段朝向取末样本朝向")
	samples.append({"tick": 112, "recv_ms": 1100, "x": 120.0, "y": 0.0, "vx": 60.0, "vy": 0.0, "rotation": 1.0})
	var earlier: Dictionary = guest._sample_at(samples, 1100)
	check(earlier.pos.is_equal_approx(r_buf2.pos), "新快照到达时渲染时钟仍在前一对样本之间，位置连续")
	# ---- 只读呈现舰船：关闭处理、不注册战斗宿主、无本地结算 ----
	var row := {"id": &"guest_ship", "name": "NetPlayer_guest_ship", "x": 120.0, "y": -40.0, "vx": 10.0, "vy": 0.0, "rotation": 0.3,
		"hp": 480, "max_hp": 500, "shield": 120.0, "alive": true, "operator": &"guest", "role": &"player", "viewer_controls": true,
		"scene_path": "res://scene/entity/ship/ship.tscn", "weapons_armed": true}
	guest.call("_ingest_ship_row", row, {}, 1000, 100)
	var ship_node: Ship = guest.ship_node(&"guest_ship")
	check(ship_node != null and is_instance_valid(ship_node), "来宾舰船节点按快照行创建（复用 Ship 场景美术）")
	check(ship_node.is_processing() == false and ship_node.is_physics_processing() == false, "只读呈现舰船关闭 _process/_physics_process（不跑本地物理/武器/命中）")
	check(ship_node.get_parent() == guest.get_node("Ships"), "呈现舰船挂在场景 Ships 根下")
	check(BattleScopeScript.is_manual(ship_node) == false and not ship_node.has_meta(&"battle_host"), "呈现舰船未注册任何战斗宿主（不结算命中）")
	check(not ship_node.use_player_pilot and ship_node.get("_pilot") is IdlePilot, "呈现舰船不使用本地玩家驾驶员（仅显示）")
	check(ship_node.position.is_equal_approx(Vector2(120.0, -40.0)) and ship_node.rotation_node != null and is_equal_approx(ship_node.rotation_node.rotation, 0.3), "初始位置/朝向取快照")
	# 吸收快照：设置本机舰、主题、道具、样本与视觉状态
	var snap := {"t": "snapshot", "well": &"qiming_hub", "well_name": "启明港", "tick": 200,
		"theme": {"bg_color": [0.1, 0.2, 0.3, 1.0]},
		"gate": {"x": 1760.0, "y": 0.0, "name": "星图跃迁门"},
		"stations": [{"id": &"qiming_station", "name": "启明站", "x": -360.0, "y": 0.0, "primary": true}],
		"ships": [row, {"id": &"player", "name": "PlayerShip", "x": -400.0, "y": 10.0, "vx": 0.0, "vy": 0.0, "rotation": 0.0,
			"hp": 800, "max_hp": 800, "shield": 180.0, "alive": true, "operator": &"player", "role": &"player", "viewer_controls": false,
			"scene_path": "res://scene/entity/ship/ship.tscn", "weapons_armed": true}]}
	guest.call("_ingest_snapshot", snap)
	check(guest.own_ship_id() == &"guest_ship" and guest.own_node() == ship_node, "快照 viewer_controls=true 的舰设为本机玩家舰")
	check(guest.well_id() == &"qiming_hub" and guest.well_id() != &"", "吸收快照记录当前井")
	check(guest.snapshot_ship_ids() == [&"guest_ship", &"player"], "快照舰船列表含本机舰与房主舰")
	check(guest.ship_node(&"player") != null and guest.ship_node(&"player").is_processing() == false, "其他玩家舰同样为只读呈现节点")
	check(guest.get_node("WorldObjects").get_child_count() >= 2, "按快照生成站/星门静态美术道具（复用 SpaceStation/JumpGate 场景）")
	var bg: SpaceBackground = guest.get_node("BackgroundLayer/SpaceBackground")
	var bg_col: Color = bg.shader_material().get_shader_parameter("bg_color")
	check(absf(bg_col.r - 0.1) < 0.001 and absf(bg_col.b - 0.3) < 0.001, "按快照 theme 应用本井星空底色（复用 SpaceBackground 着色）")
	check(guest.get_node("WorldObjects").get_child_count() == 2, "同井后续快照不重复生成道具")
	# 输入纯数据编码：ShipCommand -> 白名单字典 -> 再次解析保持语义
	var cmd := ShipCommand.new()
	cmd.aim_direction = Vector2(0, -1)
	cmd.thrusting = true
	cmd.thrust_strength = 0.8
	cmd.brake_strength = 0.0
	cmd.fire_slots[0] = true
	var wire: Dictionary = ShipInput.from_command(cmd)
	check(is_equal_approx((wire.aim as Vector2).y, -1.0) and bool(wire.thrusting) and is_equal_approx(float(wire.thrust_strength), 0.8) and bool(wire.fire_slots[0]) and not bool(wire.fire_slots[1]), "来宾输入 ShipCommand 转为纯数据白名单（aim/thrust/fire 槽）")
	var sanitized: Dictionary = ShipInput.sanitize({"aim": Vector2(0, 0), "thrusting": true, "thrust_strength": 5.0, "brake_strength": 0.5, "unknown": 123})
	check(is_equal_approx(float(sanitized.thrust_strength), 1.0) and bool(sanitized.thrusting) == false and not sanitized.has("unknown"), "输入规范化：强度夹取、制动时取消推进、丢弃未知字段")
	# 未入房时防务面板走同一网关：客户端无本地防务实例 → 网关明确拒绝 not_in_room，不崩溃不旁路
	panel.bind(null, &"guest")
	var g_res: Dictionary = panel.submit_order(&"qiming_guard", [&"qiming_guard_b"], &"qiming_hub", &"patrol", 300)
	check(not bool(g_res.get("ok", true)) and StringName(g_res.get("code", &"")) == &"not_in_room", "未入房时客户端防务网关拒绝 not_in_room（同一 RpgNetGateway）")
	check(not Gateway.is_networked(), "未入房时网关 is_networked=false")
	var view := preload("res://scripts/net/rpg_net_client_view.gd").new()
	view.apply_snapshot({"tick": 10, "wallet": 81, "cargo": {"ore": 2}, "market_versions": {"port/ore": 3}})
	var old := {"seq": 2, "tick": 10, "ok": true, "duplicate": true, "result": {"wallet": 1, "cargo": {}},
		"state": {"market_key": "port/ore", "version": 1}}
	view.apply_receipt(old)
	view.apply_receipt(old.merged({"seq": 3, "tick": 9, "duplicate": false}, true))
	check(view.receipts.size() == 2 and view.wallet == 81 and view.cargo == {"ore": 2} and view.market_versions["port/ore"] == 3,
		"幂等重放和早于快照的回执可查询，不能回滚钱包、货物或市场版本")
	var submit := {"seq": 4, "tick": 11, "kind": &"policy_batch_submit", "ok": true,
		"result": {"batch_id": 7, "wells": ["qiming_hub"], "status": "pending"}, "state": {"policy_versions": {"qiming_hub": 2}}}
	view.apply_receipt(submit)
	check(RpgPolicyBook.batch_wells(view.pending_batch(7)) == [&"qiming_hub"] and view.policy_version(&"qiming_hub") == 2,
		"下一份快照到达前也能按提交回执计算撤回版本")
	view.apply_snapshot({"tick": 11, "pending_batches": [{"id": 7, "wells": ["qiming_hub"]}]})
	view.apply_receipt({"seq": 5, "tick": 12, "kind": &"policy_batch_withdraw", "ok": true, "result": {"batch_id": 7}})
	view.apply_receipt(submit.merged({"duplicate": true}))
	check(view.pending_batches.is_empty(), "撤回清除快照中的批次，重放原提交回执不会重建它")
	var packet := {"t": "events", "events": [{"seq": 3}, {"seq": 1}, {"seq": 3}, null], "latest_seq": 7, "replay": true}
	var client := RpgAuthorityClient.new()
	client._handle_message(packet)
	var added := view.apply_events(packet)
	check(added.size() == 2 and added[0].seq == 3 and view.apply_events(packet).is_empty() and view.events[0].seq == 1
		and view.events == client.event_log and view.replay_events == 2 and client.stats.replays == 2
		and view.event_seq == 7 and client.last_event_seq == 3, "事件只通知新增行，按序归档，重连游标只记录已收到的事件")
	var full := {"t": "welcome", "ok": true, "resync": "full", "event_seq": 1, "tick": 1}
	client._handle_message(full)
	view.apply_welcome(full)
	client._handle_message({"t": "snapshot", "event_seq": 1})
	check(client.last_event_seq == 1 and view.event_seq == 1 and client.event_log.is_empty() and view.events.is_empty(),
		"房主读回较早存档，全量重同步重置来宾事件游标和日志")
	client.free()
	guest.queue_free()
	await process_frame
	check(RpgSession.state == null, "全程无本地 UniverseState")
	done("rpg_net_guest_scene")
