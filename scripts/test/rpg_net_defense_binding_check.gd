extends "res://scripts/test/counted_check_tree.gd"

## 生产接线检查（真实 UniverseState + RpgDefense + RpgDefenseAuthorityPort，经 RpgAuthoritySession 核心协议）：
## peer 绑定→军令权限（政府首脑/长官可下令，陌生人/未登记操作者 forbidden）、军令簿目标版本并发（同 tick 只有一条成功，
## 另一条 version_conflict + 当前状态；刷新版本再试仍被真实 RpgDefense 原子预留拒绝 ship_unavailable）、幂等重放、
## 驻防设置命令（权限/状态/事件）、ShipCommand 控制权限与消费队列、按井快照只含本井防务舰。
const SessionScript := preload("res://scripts/net/rpg_authority_session.gd")
const DefensePortScript := preload("res://scripts/net/rpg_defense_authority_port.gd")

func _run() -> void:
	var s := UniverseState.create_new()
	check(s.defense != null and s.defense is RpgDefense, "真实 UniverseState.create_new 注入 RpgDefense")
	var d: RpgDefense = s.defense
	var port: Variant = DefensePortScript.new()
	check(bool(port.bind(s)), "RpgDefenseAuthorityPort 绑定真实 UniverseState/RpgDefense")
	# 权限夹具：玩家任启明政府首脑；friend 任启明星域卫队直接长官；stranger 无任何职务。
	s.governance.governments[&"qiming_civil"].leader = &"player"
	s.military.qiming_guard.commander = &"friend"
	port.configure_operator(&"player", {"well": &"qiming_hub", "ships": [&"qiming_guard_a", &"qiming_guard_b", &"qiming_guard_c"]})
	port.configure_operator(&"friend", {"well": &"qiming_hub", "ships": []})
	port.configure_operator(&"stranger", {"well": &"qiming_hub", "ships": []})
	var session: Variant = SessionScript.new()
	session.setup(port, {"operator_tokens": {"player": "kp", "friend": "kf", "stranger": "ks"}, "require_token": true, "max_operators": 8})
	var joined := {}
	for row in [["p1", "player", "kp"], ["p2", "friend", "kf"], ["p3", "stranger", "ks"]]:
		var res: Dictionary = session.bind_peer(row[0], {"t": "hello", "operator": row[1], "token": row[2], "last_event_seq": 0})
		joined[row[1]] = res
	check(bool(joined[&"player"].ok) and bool(joined[&"friend"].ok) and bool(joined[&"stranger"].ok), "三个 peer 分别绑定到 player/friend/stranger")
	var join_rows: Array = session.take_outbox()
	var player_snap: Dictionary = {}
	for row in join_rows:
		if row is Dictionary and String(row.get("to", "")) == "p1" and String(row.message.get("t", "")) == "snapshot":
			player_snap = row.message
	check(not player_snap.is_empty() and player_snap.well == &"qiming_hub" and player_snap.you.operator == &"player", "player 加入收到 qiming_hub 本井快照")
	var snap_ids: Array = []
	for row in player_snap.ships:
		snap_ids.append(row.id)
	snap_ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	check(snap_ids.has(&"qiming_guard_a") and snap_ids.has(&"qiming_guard_b") and snap_ids.has(&"qiming_guard_c") and snap_ids.has(&"shield_escort_a"), "快照含 qiming_hub 内的防务舰（卫队/护航队）")
	check(not snap_ids.has(&"iron_guard_a") and not snap_ids.has(&"independent_wing_a") and not snap_ids.has(&"freeport_guard_a"), "按井快照不含 red_iron_belt/shattered_rim 的防务舰")
	var guard_row: Dictionary = {}
	for row in player_snap.ships:
		if row.id == &"qiming_guard_c":
			guard_row = row
	check(not guard_row.is_empty() and StringName(guard_row.owner) == &"qiming_guard" and bool(guard_row.online) and bool(guard_row.viewer_controls), "快照行带所属组织/在线/本人可调舰视图")
	# ---- 初始军令簿状态 ----
	var base_next: int = int(d.orders.next_id)
	check(d.orders_for(&"qiming_guard", true).size() == 1 and int(d.ships[&"qiming_guard_c"].order_id) == 0, "新局卫队仅默认守站令，C 舰空闲")
	check(int(d.ships[&"qiming_guard_c"].hp) > 0 and not d.orders.orders.has(base_next), "军令簿下一编号 %d 尚未占用" % base_next)
	var order_segments := [{"kind": &"patrol", "well": &"qiming_hub", "ships": [&"qiming_guard_c"], "duration_ticks": 600}]
	for kind in [&"military_order", &"military_order_edit"]:
		var invalid := {"kind": kind, "payload": {"org": &"qiming_guard", "segments": order_segments, "options": {"system": true}}}
		check(port.command_permission(&"player", invalid, session).code == "bad_payload", "拒绝网络军令自带系统权限：%s" % kind)
	var malformed := {"kind": &"garrison_update", "payload": {"station": &"qiming_station", "data": []}}
	check(port.command_permission(&"player", malformed, session).code == "bad_payload", "拒绝非字典驻防设置，保留原需求")
	var patrol := order_segments + [{"kind": &"patrol", "well": &"qiming_hub", "ships": [&"qiming_guard_a"]}]
	check(d.issue_order(s, &"player", &"qiming_guard", patrol).code == "garrison_shortage" and d.orders.next_id == base_next,
		"后段预留守站舰也复核驻防，失败不消耗编号")
	# ---- 陌生人 / 未登记操作者下令：权限拒绝 ----
	check(bool(session.receive_command("p3", {"t": "cmd", "seq": 1, "kind": &"military_order", "target_version": base_next,
		"payload": {"org": &"qiming_guard", "segments": order_segments}, "command_id": "stranger-order"}).get("queued", false)), "stranger 军令入队待提交复核")
	var unbound_cmd: Dictionary = session.receive_command("p9", {"t": "cmd", "seq": 1, "kind": &"military_order", "target_version": base_next,
		"payload": {"org": &"qiming_guard", "segments": order_segments}})
	check(not bool(unbound_cmd.get("queued", false)) and unbound_cmd.get("code", "") == "unbound_peer", "未绑定连接命令被拒 unbound_peer")
	session.take_outbox()
	session.advance_tick(1)
	var step1 := _receipts(session.take_outbox())
	check(step1.size() == 1 and not bool(step1[0].ok) and step1[0].code == "forbidden" and step1[0].operator == &"stranger", "无职务 stranger 下单被拒 forbidden")
	check(int(d.orders.next_id) == base_next and d.orders_for(&"qiming_guard", true).size() == 1 and int(d.ships[&"qiming_guard_c"].order_id) == 0, "被拒命令不改动真实军令簿/舰船预留")
	# 未在端口登记的操作者 outsider（即使令牌允许新操作者）：权限拒绝。
	var outsider_bind: Dictionary = session.bind_peer("p8", {"t": "hello", "operator": "outsider", "token": "kx", "last_event_seq": 0})
	session.take_outbox()
	check(not bool(outsider_bind.ok), "未预注册 outsider 无法握手（require_token）")
	# ---- 同 tick 两条军令抢同一艘 C 舰：军令簿目标版本并发 ----
	session.take_outbox()
	check(bool(session.receive_command("p1", {"t": "cmd", "seq": 1, "kind": &"military_order", "target_version": base_next,
		"payload": {"org": &"qiming_guard", "segments": order_segments, "options": {"title": "玩家巡逻"}}, "command_id": "player-order"}).get("queued", false)), "player 下单入队（目标版本=军令簿下一编号）")
	check(bool(session.receive_command("p2", {"t": "cmd", "seq": 1, "kind": &"military_order", "target_version": base_next,
		"payload": {"org": &"qiming_guard", "segments": order_segments, "options": {"title": "长官巡逻"}}, "command_id": "friend-order"}).get("queued", false)), "friend 同 tick 对同一 C 舰下单入队")
	check(session.queued_count() == 2, "两条军令在同一 tick 队列等待提交")
	session.advance_tick(2)
	var race_rows: Array = session.take_outbox()
	var race_receipts := _receipts(race_rows)
	var by_op := {}
	for r in race_receipts:
		by_op[r.operator] = r
	check(race_receipts.size() == 2 and bool(by_op[&"friend"].ok) and int(by_op[&"friend"].result.order_id) == base_next, "同 tick 并发：friend（操作者排序在前）成功获得军令 #%d" % base_next)
	check(not bool(by_op[&"player"].ok) and by_op[&"player"].code == "version_conflict" and int(by_op[&"player"].state.next_order_id) == base_next + 1 and int(by_op[&"player"].state.org_version) == 1, "player 被拒 version_conflict 并收到当前军令簿版本（next_order_id=%d, org v1）" % (base_next + 1))
	check(d.orders_for(&"qiming_guard", true).size() == 2 and int(d.ships[&"qiming_guard_c"].order_id) == base_next and int(d.orders.next_id) == base_next + 1, "真实 RpgDefense 只生成一条新军令并原子预留 C 舰（版本仅 +1）")
	var orders_view: Dictionary = d.order_view(s, base_next)
	check(not orders_view.is_empty() and orders_view.org == &"qiming_guard" and orders_view.type == &"patrol" and String(orders_view.current.ships[0].id) == "qiming_guard_c", "军令簿中 #%d 为真实卫队巡逻令并占用 C" % base_next)
	var race_events: Array = []
	for msg in _msgs(race_rows):
		if String(msg.get("t", "")) == "events":
			for ev in msg.events:
				if ev.kind == &"order_issued":
					race_events.append(ev)
	check(race_events.size() >= 1 and int(race_events[0].payload.order_id) == base_next and StringName(race_events[0].payload.actor) == &"friend" and StringName(race_events[0].well) == &"qiming_hub", "成功军令产生 order_issued 可靠事件（actor=friend, owner=真实 order_id）")
	# ---- 幂等重放：friend 重发同序号/同 command_id → duplicate 原回执，不新增军令 ----
	var dup := _receipts(session.receive_command("p2", {"t": "cmd", "seq": 1, "kind": &"military_order", "target_version": base_next,
		"payload": {"org": &"qiming_guard", "segments": order_segments}, "command_id": "friend-order"}))
	check(dup.size() == 1 and bool(dup[0].duplicate) and bool(dup[0].ok) and int(dup[0].result.order_id) == base_next, "friend 重放同序号/同 command_id 返回 duplicate 原回执")
	check(int(d.orders.next_id) == base_next + 1 and d.orders_for(&"qiming_guard", true).size() == 2, "幂等重放不重复生成军令")
	# ---- player 刷新目标版本后重试抢同一 C 舰：仍被真实 RpgDefense 原子预留拒绝 ship_unavailable（舰船占用，含 busy 原因） ----
	session.take_outbox()
	check(bool(session.receive_command("p1", {"t": "cmd", "seq": 2, "kind": &"military_order", "target_version": base_next + 1,
		"payload": {"org": &"qiming_guard", "segments": order_segments}, "command_id": "player-order-2"}).get("queued", false)), "player 用刷新后的军令簿版本重试同一 C 舰")
	session.advance_tick(3)
	var retry := _receipts(session.take_outbox())
	check(retry.size() == 1 and not bool(retry[0].ok) and retry[0].code == "ship_unavailable" and String(retry[0].reason).contains("已被其他任务占用") and int(retry[0].state.next_order_id) == base_next + 1, "刷新版本重试仍被真实防务拒绝 ship_unavailable（C 已被军令 #%d 占用）并附当前状态" % base_next)
	check(int(d.orders.next_id) == base_next + 1 and int(d.ships[&"qiming_guard_c"].order_id) == base_next and d.orders_for(&"qiming_guard", true).size() == 2, "失败重试不改动军令簿/舰船预留")
	# ---- 玩家通过控股企业指挥盾卫护航队，下令给空闲的 shield_escort_c（正常成功路径） ----
	var shield_segments := [{"kind": &"patrol", "well": &"qiming_hub", "ships": [&"shield_escort_c"], "duration_ticks": 300}]
	check(bool(session.receive_command("p1", {"t": "cmd", "seq": 3, "kind": &"military_order", "target_version": base_next + 1,
		"payload": {"org": &"shield_escort", "segments": shield_segments, "options": {"title": "护航队巡逻"}}, "command_id": "player-shield"}).get("queued", false)), "player 为控股企业下属护航队下单入队")
	session.advance_tick(4)
	var ok_rows: Array = session.take_outbox()
	var ok_receipts := _receipts(ok_rows)
	check(ok_receipts.size() == 1 and bool(ok_receipts[0].ok) and int(ok_receipts[0].result.order_id) == base_next + 1 and ok_receipts[0].operator == &"player", "player 成功下达护航队巡逻令 #%d（经企业控制继承的军权）" % (base_next + 1))
	check(d.orders_for(&"shield_escort", true).size() == 1 and int(d.ships[&"shield_escort_c"].order_id) == base_next + 1 and int(d.orders.next_id) == base_next + 2, "真实 RpgDefense 为 shield_escort 生成军令并预留 shield_escort_c")
	var shield_order: Dictionary = d.order_view(s, base_next + 1)
	check(not shield_order.is_empty() and shield_order.org == &"shield_escort" and shield_order.state == &"active" and int(shield_order.eta_tick) >= 300, "军令实际进入 active 并按实际航程给出 ETA（%d）" % int(shield_order.eta_tick))
	# 快照刷新：同井快照中 shield_escort_c 的 order_id 已更新（dirty well 立即发快照）。
	var snap_after: Dictionary = {}
	for msg in _msgs(ok_rows):
		if String(msg.get("t", "")) == "snapshot" and msg.well == &"qiming_hub" and msg.ships.size() > 0:
			for row in msg.ships:
				if row.id == &"shield_escort_c":
					snap_after = row
	check(not snap_after.is_empty() and int(snap_after.order_id) == base_next + 1, "军令提交后同井快照反映 shield_escort_c 的 order_id=%d" % (base_next + 1))
	# ---- 驻防设置命令（真实政府驻防）：玩家可改（版本=updated_tick），stranger 被拒 ----
	var g_base: int = int(d.garrison_requirement(&"qiming_station").get("updated_tick", 0))
	check(bool(session.receive_command("p3", {"t": "cmd", "seq": 2, "kind": &"garrison_update", "target_version": g_base,
		"payload": {"station": &"qiming_station", "data": {"min_ships": 1}}}).get("queued", false)), "stranger 驻防修改命令入队")
	session.advance_tick(5)
	var g_forbid := _receipts(session.take_outbox())
	check(g_forbid.size() == 1 and not bool(g_forbid[0].ok) and g_forbid[0].code == "forbidden" and int(d.garrison_requirement(&"qiming_station").min_ships) == 2, "无政府控制权的 stranger 修改驻防被拒 forbidden，需求不变")
	check(bool(session.receive_command("p1", {"t": "cmd", "seq": 4, "kind": &"garrison_update", "target_version": g_base,
		"payload": {"station": &"qiming_station", "data": {"min_ships": 3, "priority": 2}}, "command_id": "player-garrison"}).get("queued", false)), "player 政府首脑修改驻防命令入队")
	session.advance_tick(6)
	var g_rows: Array = session.take_outbox()
	var g_ok := _receipts(g_rows)
	check(g_ok.size() == 1 and bool(g_ok[0].ok) and int(g_ok[0].result.requirement.min_ships) == 3 and int(g_ok[0].result.requirement.priority) == 2, "player 修改驻防成功（min_ships=3, priority=2）")
	var g_req: Dictionary = d.garrison_requirement(&"qiming_station")
	var g_st: Dictionary = d.garrison_status(s, &"qiming_station")
	check(int(g_req.min_ships) == 3 and int(g_req.priority) == 2 and int(g_st.gap) == 1 and int(g_st.on_count) == 2, "真实驻防需求/缺口更新（在岗 2/3，缺编 1）")
	var g_ev := false
	for msg in _msgs(g_rows):
		if String(msg.get("t", "")) == "events":
			for ev in msg.events:
				if ev.kind == &"garrison_updated" and int(ev.payload.min_ships) == 3:
					g_ev = true
	check(g_ev, "驻防修改产生 garrison_updated 可靠事件")
	# ---- ShipCommand：player 控制自家舰（映射 qiming_guard_a），stranger/friend 越权被拒，权威输入交宿主消费 ----
	session.take_outbox()
	check(bool(session.receive_ship_input("p1", {"t": "ship", "seq": 1, "ship": &"qiming_guard_a", "input": {"thrust": Vector2(1, 0), "speed": 120.0}}).get("queued", false)), "player 提交本人舰 ShipCommand")
	check(bool(session.receive_ship_input("p3", {"t": "ship", "seq": 1, "ship": &"qiming_guard_a", "input": {"thrust": Vector2(0, 1)}}).get("queued", false)), "stranger 越权提交 ShipCommand 入队")
	check(bool(session.receive_ship_input("p2", {"t": "ship", "seq": 1, "ship": &"qiming_guard_a", "input": {"thrust": Vector2(0, 1)}}).get("queued", false)), "friend（org 长官但不映射该舰）ShipCommand 入队")
	session.advance_tick(7)
	var acks := _by_type(session.take_outbox(), "ship_ack")
	var ack_by_op := {}
	for ack in acks:
		ack_by_op[ack.operator] = ack
	check(bool(ack_by_op[&"player"].ok) and is_equal_approx(float((port.pending_inputs[&"qiming_guard_a"].input as Dictionary).thrust.x), 1.0), "player ShipCommand 校验通过并进入宿主消费队列")
	check(not bool(ack_by_op[&"stranger"].ok) and ack_by_op[&"stranger"].code == "forbidden_ship" and not bool(ack_by_op[&"friend"].ok) and ack_by_op[&"friend"].code == "forbidden_ship", "未控制该舰的 stranger/friend ShipCommand 被拒 forbidden_ship")
	var taken: Dictionary = port.take_ship_inputs()
	check(taken.size() == 1 and taken.has(&"qiming_guard_a") and int(taken[&"qiming_guard_a"].tick) == 7 and StringName(taken[&"qiming_guard_a"].operator) == &"player", "take_ship_inputs 一次取走 player 的输入并清空（含权威 tick/操作者）")
	check(port.take_ship_inputs().is_empty(), "宿主消费后输入队列清空")
	# ---- 权限不足的独立组织：独立舰团长不是 player 时拒令 ----
	check(d.orgs.has(&"independent_wing") and d.orgs.independent_wing.commander == &"", "独立舰团长初始空缺")
	check(bool(session.receive_command("p1", {"t": "cmd", "seq": 5, "kind": &"military_order", "target_version": base_next + 2,
		"payload": {"org": &"independent_wing", "segments": [{"kind": &"patrol", "well": &"shattered_rim", "ships": [&"independent_wing_c"], "duration_ticks": 60}]}}).get("queued", false)), "player 尝试指挥独立舰团入队")
	session.advance_tick(8)
	var ind := _receipts(session.take_outbox())
	check(ind.size() == 1 and not bool(ind[0].ok) and ind[0].code == "forbidden" and d.orders_for(&"independent_wing", true).is_empty(), "无独立舰团职务的 player 被拒 forbidden（真实 military_authority 复核）")
	# 序列化失败不破坏真实世界：快照/恢复仍可用。
	check(d.snapshot().tick == 0 and s.defense == d, "真实防务快照可读且仍为权威实例")
	done("rpg_net_defense_binding")

func _msgs(rows: Variant) -> Array:
	var out: Array = []
	if rows is Dictionary:
		out.append(rows)
		return out
	if rows is Array:
		for row in rows:
			if row is Dictionary:
				out.append(row.message if row.has("message") and row.message is Dictionary else row)
	return out

func _receipts(rows: Variant) -> Array:
	var out: Array = []
	for msg in _msgs(rows):
		if String(msg.get("t", "")) == "receipt":
			out.append(msg)
	return out

func _by_type(rows: Variant, type: String) -> Array:
	var out: Array = []
	for msg in _msgs(rows):
		if String(msg.get("t", "")) == type:
			out.append(msg)
	return out
