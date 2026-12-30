extends "res://scripts/test/counted_check_tree.gd"

## RPG 权威会话核心回归（无 ENet、无 UniverseState）：peer→操作者绑定与令牌、自报身份忽略、
## 业务命令权限/序号/目标版本/幂等去重、同 tick 抢同一舰与最后一件货、ShipCommand 权限与顺序、
## 按井快照/事件过滤、断线留船（托管并继续受击）与重连（快照优先+缺失事件回放/缺口全量）、重连接管。
const SessionScript := preload("res://scripts/net/rpg_authority_session.gd")
const MemoryPortScript := preload("res://scripts/net/rpg_memory_authority_port.gd")
const Protocol := preload("res://scripts/net/rpg_auth_protocol.gd")

func _run() -> void:
	_core_flow()
	_gap_and_limits()
	_field_limits()
	done("rpg_net_core")

func _world_config() -> Dictionary:
	return {
		"operators": {
			"alpha": {"well": &"qiming_hub", "ship": &"alpha_ship", "permissions": [&"all"], "name": "甲"},
			"beta": {"well": &"qiming_hub", "ship": &"beta_ship", "permissions": [&"all"], "name": "乙"},
			"gamma": {"well": &"red_iron_belt", "ship": &"gamma_ship", "permissions": [&"all"], "name": "丙"},
			"delta": {"well": &"qiming_hub", "ship": &"delta_ship", "permissions": [&"trade"], "name": "丁"},
		},
		"ships": [
			{"id": &"alpha_ship", "name": "甲舰", "well": &"qiming_hub", "hp": 100, "max_hp": 100, "owner": &"alpha"},
			{"id": &"beta_ship", "name": "乙舰", "well": &"qiming_hub", "hp": 100, "max_hp": 100, "owner": &"beta"},
			{"id": &"delta_ship", "name": "丁舰", "well": &"qiming_hub", "hp": 100, "max_hp": 100, "owner": &"delta"},
			{"id": &"gamma_ship", "name": "丙舰", "well": &"red_iron_belt", "hp": 100, "max_hp": 100, "owner": &"gamma"},
			{"id": &"shared_ship", "name": "待占舰", "well": &"qiming_hub", "hp": 80, "max_hp": 80, "owner": &""},
			{"id": &"spoof_ship", "name": "自报测试舰", "well": &"qiming_hub", "hp": 60, "max_hp": 60, "owner": &""},
			{"id": &"race_ship", "name": "争抢舰", "well": &"qiming_hub", "hp": 50, "max_hp": 50, "owner": &""},
			{"id": &"red_free", "name": "赤铁待占舰", "well": &"red_iron_belt", "hp": 40, "max_hp": 40, "owner": &""},
		],
		"items": [
			{"id": &"last_item", "name": "最后一件货", "well": &"qiming_hub", "stock": 1, "price": 30, "version": 1},
			{"id": &"last_item_2", "name": "第二件测试货", "well": &"qiming_hub", "stock": 1, "price": 30, "version": 1},
			{"id": &"red_item", "name": "赤铁货", "well": &"red_iron_belt", "stock": 2, "price": 10, "version": 1},
		],
		"offline_damage_per_tick": 1,
		"hazard_wells": {"qiming_hub": {"damage": 2, "period": 10, "source": &"hazard"}},
	}

func _new_session(extra: Dictionary = {}) -> Array:
	var port: Variant = MemoryPortScript.new()
	port.configure(_world_config())
	var opts := {"operator_tokens": {"alpha": "ka", "beta": "kb", "gamma": "kg", "delta": "kd"}, "require_token": true}
	for key in extra:
		opts[key] = extra[key]
	var session: Variant = SessionScript.new()
	session.setup(port, opts)
	return [session, port]

func _hello(session: Variant, peer: String, operator: String, token: String, last_event: int = 0) -> Dictionary:
	return session.bind_peer(peer, {"t": "hello", "v": 1, "operator": operator, "token": token, "last_event_seq": last_event})

## 将 outbox 行（{to,message}）/消息字典/消息数组统一成消息数组。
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

func _by_type(rows: Variant, type: String) -> Array:
	var out: Array = []
	for msg in _msgs(rows):
		if String(msg.get("t", "")) == type:
			out.append(msg)
	return out

func _receipts(rows: Variant) -> Array:
	return _by_type(rows, "receipt")

func _rows_by_type(rows: Variant, type: String) -> Array:
	var out: Array = []
	if rows is Array:
		for row in rows:
			if row is Dictionary and row.has("message") and String(row.message.get("t", "")) == type:
				out.append(row)
	return out

## 推进一个 tick 并取回原始 outbox 行（含 to/close）。
func _commit_rows(session: Variant) -> Array:
	session.advance_tick(session.tick + 1)
	return session.take_outbox()

func _commit_msgs(session: Variant) -> Array:
	return _msgs(_commit_rows(session))

func _core_flow() -> void:
	var pair := _new_session()
	var session: Variant = pair[0]
	var port: Variant = pair[1]
	# ---- 绑定与令牌 ----
	var bad := _hello(session, "p1", "alpha", "wrong")
	var bad_out := _msgs(session.take_outbox())
	check(not bool(bad.ok) and bad.code == "auth_failed" and bad_out.size() == 1 and not bool(bad_out[0].ok) and bad_out[0].code == "auth_failed", "令牌错误握手被拒绝并返回 welcome auth_failed")
	check(not session.is_operator_online(&"alpha"), "被拒握手不绑定操作者")
	var bad_id := _hello(session, "p0", "Bad-ID", "x")
	session.take_outbox()
	check(not bool(bad_id.ok) and bad_id.code == "bad_operator", "非法操作者 ID 被拒")
	var a := _hello(session, "p1", "alpha", "ka")
	var a_out := _msgs(session.take_outbox())
	check(bool(a.ok) and not bool(a.resume) and a.resync == "full" and bool(session.is_operator_online(&"alpha")), "正确令牌把 peer 绑定到操作者 alpha（首次加入）")
	check(a_out.size() == 2 and String(a_out[0].t) == "welcome" and bool(a_out[0].ok) and a_out[0].operator == &"alpha" and bool(a_out[0].resume) == false, "握手先回 welcome（含操作者/首次加入）")
	check(String(a_out[1].t) == "snapshot" and a_out[1].well == &"qiming_hub" and a_out[1].you.operator == &"alpha" and bool(a_out[1].you.online), "紧随 welcome 下发本井快照与本人视图")
	check(a_out[1].ships.size() == 6, "qiming_hub 快照含本井 6 艘舰（含尚未绑定的在册舰）")
	var a_ship_ids: Array = []
	for row in a_out[1].ships:
		a_ship_ids.append(row.id)
	a_ship_ids.sort_custom(func(x: Variant, y: Variant) -> bool: return String(x) < String(y))
	check(a_ship_ids == [&"alpha_ship", &"beta_ship", &"delta_ship", &"race_ship", &"shared_ship", &"spoof_ship"], "按井快照仅含 qiming_hub 舰船（无 red_iron_belt 泄漏）")
	check(a_out[1].items.size() == 2 and a_out[1].items[0].id == &"last_item" and a_out[1].items[1].id == &"last_item_2", "快照仅含本井商品")
	var b := _hello(session, "p2", "beta", "kb")
	session.take_outbox()
	check(bool(b.ok) and bool(session.is_operator_online(&"beta")), "beta 绑定 peer p2")
	var g := _hello(session, "p3", "gamma", "kg")
	var g_out := _msgs(session.take_outbox())
	check(bool(g.ok) and g_out[1].well == &"red_iron_belt" and g_out[1].ships.size() == 2 and g_out[1].ships[0].id == &"gamma_ship" and g_out[1].ships[1].id == &"red_free", "不同井操作者只收到自己井的 2 艘舰快照")
	check(g_out[1].items.size() == 1 and g_out[1].items[0].id == &"red_item", "不同井商品不串井")
	var d := _hello(session, "p4", "delta", "kd")
	session.take_outbox()
	check(bool(d.ok), "delta（仅 trade 权限）绑定 peer p4")
	var again_hello := _hello(session, "p1", "alpha", "ka")
	var again_out := _msgs(session.take_outbox())
	check(bool(again_hello.ok) and bool(again_hello.get("already_bound", false)) and again_out.size() == 2, "同一连接重复 hello 幂等重发 welcome+快照")
	var hijack := _hello(session, "p5", "alpha", "wrong")
	session.take_outbox()
	check(not bool(hijack.ok) and hijack.code == "auth_failed", "不同连接冒用在线操作者且令牌错误被拒")
	var newcomer := _hello(session, "p6", "omega", "k")
	var newcomer_out := _msgs(session.take_outbox())
	check(not bool(newcomer.ok) and newcomer_out[0].code == "auth_failed", "require_token 下未预注册操作者被拒")

	# ---- 无绑定 peer / 协议格式错误 ----
	session.handle_packet("p9", {"t": "cmd", "seq": 1, "kind": &"claim_ship", "target_version": 1, "payload": {}})
	var err_out := _msgs(session.take_outbox())
	check(session.queued_count() == 0 and err_out.size() == 1 and err_out[0].t == "error" and err_out[0].code == "unbound_peer", "未绑定 peer 命令不入队并收到 error unbound_peer")
	session.handle_packet("p1", {"t": "cmd", "seq": 1, "kind": &"claim_ship", "target_version": 1, "payload": "oops"})
	var bad_payload := _receipts(session.take_outbox())
	check(bad_payload.size() == 1 and not bool(bad_payload[0].ok) and bad_payload[0].code == "bad_payload", "payload 非字典即时拒绝")
	session.handle_packet("p1", {"t": "cmd", "seq": 2, "kind": &"claim_ship", "target_version": "v1", "payload": {}})
	var bad_ver := _receipts(session.take_outbox())
	check(bad_ver.size() == 1 and bad_ver[0].code == "bad_target_version", "缺失/非整数 target_version 即时拒绝")
	session.handle_packet("p1", {"t": "cmd", "seq": 0, "kind": &"claim_ship", "target_version": 1, "payload": {}})
	var bad_seq := _receipts(session.take_outbox())
	check(bad_seq.size() == 1 and bad_seq[0].code == "bad_seq", "非正序号即时拒绝")
	session.take_outbox()

	# ---- 自报 operator 被忽略：执行身份只取 peer 绑定 ----
	var spoof_send: Dictionary = session.receive_command("p1", {"t": "cmd", "operator": "beta", "seq": 1, "kind": &"claim_ship", "target_version": 1, "payload": {"ship_id": &"spoof_ship", "operator": "beta"}, "command_id": "claim-spoof"})
	check(bool(spoof_send.get("queued", false)) and spoof_send.operator == &"alpha", "入队按 peer 绑定记为 alpha，忽略自报 operator")
	check(int(session.stats.spoofed_operator) == 1, "记录客户端自报身份不一致")
	var pend_msg := _receipts(session.receive_command("p1", {"t": "cmd", "operator": "beta", "seq": 1, "kind": &"claim_ship", "target_version": 1, "payload": {"ship_id": &"spoof_ship"}, "command_id": "claim-spoof"}))
	check(pend_msg.size() == 1 and bool(pend_msg[0].duplicate) and bool(pend_msg[0].pending) and pend_msg[0].code == "pending", "提交前同序号重试返回 pending 幂等占位")
	var pending_retry: Dictionary = session.receive_command("p1", {"seq": 2, "kind": &"claim_ship", "target_version": 1, "command_id": "claim-spoof"})
	check(pending_retry.get("pending", false) and pending_retry.seq == 2 and pending_retry.duplicate_original_seq == 1 and session.last_seq[&"alpha"] == 1,
		"排队期间换序号重试同一命令，关联原序号且不占用下一序号")
	session.take_outbox()
	check(session.queued_count() == 1, "排队重试不重复入队")
	var step_msgs := _commit_msgs(session)
	var receipts := _receipts(step_msgs)
	check(receipts.size() == 1 and bool(receipts[0].ok) and receipts[0].operator == &"alpha" and receipts[0].result.owner == &"alpha", "tick 提交后 spoof_ship 归 alpha（非 beta）")
	check(port.ships[&"spoof_ship"].owner == &"alpha" and int(port.ships[&"spoof_ship"].order_version) == 2, "领域状态只在 alpha 名下 +1 版本")
	check(int(session.stats.commands_applied) == 1 and int(session.stats.commands_rejected) == 0, "提交计数正确")
	# 提交后重复同 seq / 同 command_id：返回原回执 duplicate，不再变更。
	var dup1 := _receipts(session.receive_command("p1", {"t": "cmd", "seq": 1, "kind": &"claim_ship", "target_version": 1, "payload": {"ship_id": &"spoof_ship"}, "command_id": "claim-spoof"}))
	check(dup1.size() == 1 and bool(dup1[0].duplicate) and bool(dup1[0].ok) and int(dup1[0].seq) == 1 and dup1[0].result.owner == &"alpha", "重放同序号返回原始成功回执（duplicate）")
	check(int(port.ships[&"spoof_ship"].order_version) == 2 and session.queued_count() == 0, "重放不重复执行命令、不占版本")
	session.take_outbox()
	var dup2 := _receipts(session.receive_command("p1", {"t": "cmd", "seq": 2, "kind": &"claim_ship", "target_version": 1, "payload": {"ship_id": &"spoof_ship"}, "command_id": "claim-spoof"}))
	check(dup2.size() == 1 and bool(dup2[0].duplicate) and int(dup2[0].duplicate_original_seq) == 1, "换新序号但同 command_id 仍返回原回执（幂等键）")
	check(int(port.ships[&"spoof_ship"].order_version) == 2, "幂等键命中不改状态")
	session.take_outbox()
	# 序号 2 未被占用：新的 seq 2 正常入队（版本冲突验证）。
	var reuse_seq: Dictionary = session.receive_command("p1", {"t": "cmd", "seq": 2, "kind": &"claim_ship", "target_version": 5, "payload": {"ship_id": &"shared_ship"}})
	check(bool(reuse_seq.get("queued", false)), "幂等键重放不消耗序号，新命令可用下一序号")
	var version_msgs := _receipts(_commit_msgs(session))
	check(version_msgs.size() == 1 and not bool(version_msgs[0].ok) and version_msgs[0].code == "version_conflict" and int(version_msgs[0].state.order_version) == 1, "目标版本不匹配被拒并回报当前版本")
	check(StringName(port.ships[&"shared_ship"].owner).is_empty(), "版本冲突不产生状态变更")
	var mixed: Dictionary = session.receive_command("p1", {"seq": 2, "kind": &"claim_ship", "target_version": 1, "command_id": "claim-spoof"})
	check(mixed.duplicate and mixed.duplicate_original_seq == 2 and mixed.code == "version_conflict", "已占用的序号优先于另一条命令的幂等键")
	var out_of_order := _receipts(session.receive_command("p1", {"t": "cmd", "seq": 1, "kind": &"buy_item", "target_version": 1, "payload": {"item_id": &"last_item"}}))
	check(out_of_order.size() == 1 and bool(out_of_order[0].duplicate), "同已接受序号重发不同命令返回原回执（序号幂等优先）")
	check(int(port.items[&"last_item"].stock) == 1, "同序号重发不产生购买副作用")
	session.take_outbox()
	# ---- 权限拒绝（delta 只有 trade） ----
	var dq: Dictionary = session.receive_command("p4", {"t": "cmd", "seq": 1, "kind": &"claim_ship", "target_version": 1, "payload": {"ship_id": &"race_ship"}})
	check(bool(dq.get("queued", false)), "无 claim 权限的命令仍入队，提交时复核权限")
	var d_out := _receipts(_commit_msgs(session))
	check(d_out.size() == 1 and not bool(d_out[0].ok) and d_out[0].code == "forbidden" and d_out[0].operator == &"delta", "提交复核权限拒绝 forbidden")
	check(StringName(port.ships[&"race_ship"].owner).is_empty() and int(session.stats.forbidden) == 1, "权限拒绝不产生状态变更")
	# ---- 同 tick 抢同一艘舰 ----
	session.take_outbox()
	check(bool(session.receive_command("p1", {"t": "cmd", "seq": 10, "kind": &"claim_ship", "target_version": 1, "payload": {"ship_id": &"race_ship"}, "command_id": "race-a"}).get("queued", false)), "alpha 抢舰命令入队")
	check(bool(session.receive_command("p2", {"t": "cmd", "seq": 1, "kind": &"claim_ship", "target_version": 1, "payload": {"ship_id": &"race_ship"}, "command_id": "race-b"}).get("queued", false)), "beta 同 tick 抢舰命令入队")
	check(session.queued_count() == 2, "两条抢舰命令同时在队列等待同一 tick")
	var race_rows := _commit_rows(session)
	var race_receipts := _receipts(race_rows)
	var race_by_op := {}
	for r in race_receipts:
		race_by_op[r.operator] = r
	check(race_receipts.size() == 2 and bool(race_by_op[&"alpha"].ok) and race_by_op[&"alpha"].result.owner == &"alpha" and int(race_by_op[&"alpha"].result.order_version) == 2, "同 tick 抢同一舰：alpha（稳定顺序在前）成功并升版")
	check(not bool(race_by_op[&"beta"].ok) and race_by_op[&"beta"].code == "version_conflict" and race_by_op[&"beta"].state.owner == &"alpha" and int(race_by_op[&"beta"].state.order_version) == 2, "beta 被拒 version_conflict 并收到当前状态（owner=alpha, v2）")
	check(StringName(port.ships[&"race_ship"].owner) == &"alpha" and int(port.ships[&"race_ship"].order_version) == 2, "领域状态只提交一次（版本仅 +1）")
	check(int(session.stats.commands_applied) == 2 and int(session.stats.commands_rejected) == 3 and int(session.stats.version_conflicts) == 2, "成功/拒绝/版本冲突计数准确")
	var race_snap_b := _rows_by_type(race_rows, "snapshot")
	var has_beta_snap := false
	for row in race_snap_b:
		if row.to == "p2":
			has_beta_snap = true
	check(has_beta_snap, "抢舰所在井（脏井）立即向同井连接 beta 发快照")
	check(bool(session.receive_command("p2", {"t": "cmd", "seq": 2, "kind": &"claim_ship", "target_version": 2, "payload": {"ship_id": &"race_ship"}}).get("queued", false)), "beta 用当前版本重试")
	var retry := _receipts(_commit_msgs(session))
	check(retry.size() == 1 and not bool(retry[0].ok) and retry[0].code == "ship_busy", "占用者仍是 alpha，beta 重试被拒 ship_busy")
	check(bool(session.receive_command("p2", {"t": "cmd", "seq": 3, "kind": &"claim_ship", "target_version": 1, "payload": {"ship_id": &"race_ship"}}).get("queued", false)), "beta 用旧版本重试")
	var retry2 := _receipts(_commit_msgs(session))
	check(retry2.size() == 1 and not bool(retry2[0].ok) and retry2[0].code == "version_conflict" and int(retry2[0].state.order_version) == 2, "旧版本重试被拒 version_conflict 并回报当前版本")
	# ---- 最后一件货：alpha/beta 同 tick 抢 ----
	check(bool(session.receive_command("p1", {"t": "cmd", "seq": 11, "kind": &"buy_item", "target_version": 1, "payload": {"item_id": &"last_item", "qty": 1}, "command_id": "buy-a"}).get("queued", false)), "alpha 抢最后一件货入队")
	check(bool(session.receive_command("p2", {"t": "cmd", "seq": 4, "kind": &"buy_item", "target_version": 1, "payload": {"item_id": &"last_item", "qty": 1}, "command_id": "buy-b"}).get("queued", false)), "beta 同 tick 抢最后一件货入队")
	var buy_rows := _commit_rows(session)
	var buy_msgs := _msgs(buy_rows)
	var buy_receipts := _receipts(buy_rows)
	var buy_by_op := {}
	for r in buy_receipts:
		buy_by_op[r.operator] = r
	check(bool(buy_by_op[&"alpha"].ok) and int(buy_by_op[&"alpha"].result.remaining) == 0 and int(buy_by_op[&"alpha"].result.version) == 2, "最后一件货由 alpha 成功买下（剩余 0，版本 2）")
	check(not bool(buy_by_op[&"beta"].ok) and buy_by_op[&"beta"].code == "version_conflict" and int(buy_by_op[&"beta"].state.stock) == 0 and int(buy_by_op[&"beta"].state.version) == 2, "beta 被拒并收到当前状态（stock=0, v2）")
	check(int(port.items[&"last_item"].stock) == 0, "库存只扣减一次，不为负")
	var sold_by_seq: Dictionary = {}
	for msg in buy_msgs:
		if String(msg.get("t", "")) == "events":
			for ev in msg.events:
				if ev.kind == &"item_sold":
					sold_by_seq[int(ev.seq)] = ev
	check(sold_by_seq.size() == 1 and (sold_by_seq.values()[0] as Dictionary).payload.buyer == &"alpha" and int(sold_by_seq.values()[0].payload.remaining) == 0, "仅产生一条 item_sold 可靠事件（同事件按井投递，无重复成交）")
	check(bool(session.receive_command("p2", {"t": "cmd", "seq": 5, "kind": &"buy_item", "target_version": 2, "payload": {"item_id": &"last_item", "qty": 1}}).get("queued", false)), "beta 用 v2 重试购买")
	var sold_out := _receipts(_commit_msgs(session))
	check(sold_out.size() == 1 and not bool(sold_out[0].ok) and sold_out[0].code == "sold_out" and int(sold_out[0].state.stock) == 0, "库存不足返回 sold_out 与当前状态")
	check(bool(session.receive_command("p4", {"t": "cmd", "seq": 2, "kind": &"buy_item", "target_version": 1, "payload": {"item_id": &"last_item_2"}}).get("queued", false)), "delta 有 trade 权限可购买本井商品")
	var delta_buy := _receipts(_commit_msgs(session))
	check(delta_buy.size() == 1 and bool(delta_buy[0].ok) and int(delta_buy[0].result.remaining) == 0, "delta 购买成功")
	check(bool(session.receive_command("p3", {"t": "cmd", "seq": 1, "kind": &"buy_item", "target_version": 1, "payload": {"item_id": &"red_item"}}).get("queued", false)), "gamma 购买本井 red_item")
	var gamma_buy := _receipts(_commit_msgs(session))
	check(gamma_buy.size() == 1 and bool(gamma_buy[0].ok) and int(gamma_buy[0].result.remaining) == 1, "gamma 在赤铁矿带购买成功")

	# ---- ShipCommand 输入：权限、顺序、序号 ----
	session.take_outbox()
	var sin1: Dictionary = session.receive_ship_input("p1", {"t": "ship", "seq": 1, "ship": &"alpha_ship", "input": {"thrust": Vector2(1, 0), "speed": 120.0}})
	check(bool(sin1.get("queued", false)), "alpha 提交本人舰 ShipCommand")
	var ship_msgs := _commit_msgs(session)
	var acks := _by_type(ship_msgs, "ship_ack")
	check(acks.size() == 1 and bool(acks[0].ok) and int(acks[0].seq) == 1 and int(acks[0].tick) == session.tick, "ShipCommand 在 tick 边界应用并回 ship_ack（含应用 tick）")
	check(is_equal_approx(float(port.ships[&"alpha_ship"].vx), 120.0) and int(port.ships[&"alpha_ship"].last_input_tick) == session.tick, "ShipCommand 写入领域输入")
	check(bool(session.receive_ship_input("p2", {"t": "ship", "seq": 1, "ship": &"alpha_ship", "input": {"thrust": Vector2(1, 0)}}).get("queued", false)), "beta 越权提交他人舰 ShipCommand 入队")
	var forb := _by_type(_commit_msgs(session), "ship_ack")
	check(forb.size() == 1 and not bool(forb[0].ok) and forb[0].code == "forbidden_ship", "非本人舰 ShipCommand 被拒 forbidden_ship")
	check(is_equal_approx(float(port.ships[&"alpha_ship"].vx), 120.0), "被拒输入不改变舰船")
	var spoof_before: int = int(session.stats.spoofed_operator)
	check(bool(session.receive_ship_input("p2", {"t": "ship", "operator": "alpha", "seq": 2, "ship": &"alpha_ship", "input": {"thrust": Vector2(0, 1)}}).get("queued", false)), "beta 自报 operator=alpha 的输入按绑定身份入队")
	var spoof_ship_ack := _by_type(_commit_msgs(session), "ship_ack")
	check(spoof_ship_ack.size() == 1 and not bool(spoof_ship_ack[0].ok) and spoof_ship_ack[0].code == "forbidden_ship" and spoof_ship_ack[0].operator == &"beta", "自报身份不生效：仍以 beta 判定 forbidden_ship")
	check(int(session.stats.spoofed_operator) == spoof_before + 1, "ShipCommand 自报身份不一致也计入统计")
	check(bool(session.receive_ship_input("p1", {"t": "ship", "seq": 2, "ship": &"alpha_ship", "input": {"thrust": Vector2(0, 1), "speed": 120.0}}).get("queued", false)), "alpha 输入 seq2 入队")
	check(bool(session.receive_ship_input("p1", {"t": "ship", "seq": 3, "ship": &"alpha_ship", "input": {"thrust": Vector2(-1, 0), "speed": 120.0}}).get("queued", false)), "alpha 输入 seq3 入队")
	var ordered := _by_type(_commit_msgs(session), "ship_ack")
	var ok_seqs: Array = []
	for row in ordered:
		if bool(row.ok):
			ok_seqs.append(int(row.seq))
	check(ok_seqs == [2, 3] and is_equal_approx(float(port.ships[&"alpha_ship"].vx), -120.0) and is_zero_approx(float(port.ships[&"alpha_ship"].vy)), "同 tick 多条 ShipCommand 按到达顺序应用，后发生效")
	var stale_ack := _by_type(session.receive_ship_input("p1", {"t": "ship", "seq": 2, "ship": &"alpha_ship", "input": {"thrust": Vector2(1, 1)}}), "ship_ack")
	check(stale_ack.size() == 1 and not bool(stale_ack[0].ok) and bool(stale_ack[0].get("stale", false)) and stale_ack[0].code == "stale_sequence", "ShipCommand 序号过期立即拒绝 stale")
	check(session.queued_count() == 0, "过期输入不入队")
	session.take_outbox()

	# ---- 快照心跳与事件按井/定向过滤 ----
	var tick0: int = session.tick
	var heartbeat_msgs: Array = []
	for i in 6:
		heartbeat_msgs.append_array(_commit_msgs(session))
	check(_by_type(heartbeat_msgs, "snapshot").size() >= 4, "每 6 tick 心跳向所有在线操作者发送本井快照")
	check(int(session.tick) == tick0 + 6, "权威 tick 推进准确")
	check(bool(session.receive_command("p1", {"t": "cmd", "seq": 12, "kind": &"move_ship", "target_version": 1, "payload": {"ship_id": &"alpha_ship", "well_id": &"red_iron_belt", "x": 10.0, "y": 20.0}}).get("queued", false)), "alpha 调动本人舰到赤铁矿带")
	var move_rows := _commit_rows(session)
	var alpha_new_snap: Dictionary = {}
	for row in _rows_by_type(move_rows, "snapshot"):
		if row.to == "p1":
			alpha_new_snap = row.message
	check(not alpha_new_snap.is_empty() and alpha_new_snap.well == &"red_iron_belt" and alpha_new_snap.you.well == &"red_iron_belt", "操作者移动后立即收到新井快照（well=red_iron_belt）")
	var moved_ids: Array = []
	for row in alpha_new_snap.ships:
		moved_ids.append(row.id)
	check(moved_ids.has(&"alpha_ship") and moved_ids.has(&"gamma_ship") and moved_ids.has(&"red_free") and not moved_ids.has(&"beta_ship"), "新井快照含赤铁矿带舰船且不含启明港舰船")
	check(alpha_new_snap.you.ship == &"alpha_ship", "本人视图跟随移动后的舰")
	check(port.operators[&"alpha"].well == &"red_iron_belt", "领域操作者位置随 move_ship 更新")
	# 按井/定向事件：赤铁矿带事件到 alpha(p1) 与 gamma(p3)，不到启明港的 beta(p2)/delta(p4)。
	session.take_outbox()
	var e1: Dictionary = session.record_event(&"market_report", &"red_iron_belt", {"text": "赤铁行情"})
	var e1_peers: Array = []
	for row in _rows_by_type(session.take_outbox(), "events"):
		e1_peers.append(row.to)
	e1_peers.sort()
	check(e1_peers == ["p1", "p3"], "按井事件只投递给当前位于该井的在线操作者（alpha/gamma）")
	var e2: Dictionary = session.record_event(&"private_intel", &"", {"code": "only-gamma"}, [&"gamma"])
	var e2_peers: Array = []
	for row in _rows_by_type(session.take_outbox(), "events"):
		e2_peers.append(row.to)
	check(int(e2.seq) == int(e1.seq) + 1 and e2_peers == ["p3"], "定向事件只投递给目标操作者（gamma/p3）")
	var e3: Dictionary = session.record_event(&"hub_news", &"qiming_hub", {"text": "启明消息"})
	var e3_peers: Array = []
	for row in _rows_by_type(session.take_outbox(), "events"):
		e3_peers.append(row.to)
	e3_peers.sort()
	check(e3_peers == ["p2", "p4"], "按井事件只投递给当前位于该井的在线操作者（beta/delta）")
	check(int(e1.seq) < int(e2.seq) and int(e2.seq) < int(e3.seq) and int(e3.seq) == session.event_seq, "可靠事件序号单调连续")
	# 领域 tick 事件：启明港每 10 tick hazard；alpha 已迁出不在启明港 hazard 内。
	session.take_outbox()
	var beta_hp_before: int = int(port.ships[&"beta_ship"].hp)
	var alpha_hp_before: int = int(port.ships[&"alpha_ship"].hp)
	while session.tick % 10 != 0:
		_commit_msgs(session)
	session.take_outbox()
	_commit_msgs(session)
	check(int(port.ships[&"beta_ship"].hp) == beta_hp_before - 2, "领域 tick hazard 事件生效（启明港 beta_ship -2）")
	check(int(port.ships[&"alpha_ship"].hp) == alpha_hp_before, "已迁往赤铁矿带的 alpha_ship 不再受启明港 hazard")

	# ---- 断线留船与重连（beta 留在 qiming_hub） ----
	var beta_last_seen: int = session.event_seq - 1
	session.take_outbox()
	var beta_before: int = int(port.ships[&"beta_ship"].hp)
	check(bool(session.receive_command("p2", {"t": "cmd", "seq": 6, "kind": &"buy_item", "command_id": "retry-buy", "target_version": 1, "payload": {"item_id": &"last_item_2"}}).get("queued", false)), "beta 断线前有排队未提交命令")
	var off: Dictionary = session.unbind_peer("p2", "timeout")
	check(bool(off.ok) and off.operator == &"beta" and off.ship == &"beta_ship" and off.control == &"autopilot_evacuate", "断线：操作者转离线，所驾舰转入 autopilot_evacuate 托管")
	check(int(off.dropped_commands) == 1 and session.queued_count() == 0, "断线丢弃该操作者未提交命令")
	check(not session.command_ids.get(&"beta", {}).has("retry-buy"), "断线解除未执行命令的幂等键")
	check(not session.is_operator_online(&"beta") and port.ships.has(&"beta_ship") and StringName(port.ships[&"beta_ship"].control) == &"autopilot_evacuate", "断线留船：舰船保留在领域并转托管（不删除）")
	var off_rows: Array = session.take_outbox()
	var off_events: Array = []
	var off_snaps: Array = []
	for msg in _msgs(off_rows):
		if String(msg.get("t", "")) == "events":
			for ev in msg.events:
				if ev.kind == &"operator_offline":
					off_events.append(ev)
	for row in _rows_by_type(off_rows, "snapshot"):
		if row.to == "p4":
			off_snaps.append(row.message)
	check(off_events.size() >= 1 and off_events[0].payload.operator == &"beta" and off_events[0].payload.ship == &"beta_ship" and off_events[0].payload.control == &"autopilot_evacuate", "断线产生 operator_offline 可靠事件（含托管方式）")
	check(not off_snaps.is_empty(), "同井在线观察者 delta 立即收到断线后的新快照")
	var beta_row_alpha: Dictionary = {}
	if not off_snaps.is_empty():
		for row in off_snaps[0].ships:
			if row.id == &"beta_ship":
				beta_row_alpha = row
	check(not beta_row_alpha.is_empty() and bool(beta_row_alpha.online) == false and beta_row_alpha.control == &"autopilot_evacuate", "他人快照中离线操作者的舰仍在井内，online=false/autopilot_evacuate")
	for i in 15:
		_commit_msgs(session)
	var beta_during: int = int(port.ships[&"beta_ship"].hp)
	check(beta_during == beta_before - 15 - 2, "断线期间舰船继续受击（离线每 tick 1 + 启明港 hazard 2），不因掉线脱战不受伤害")
	check(not bool(port.ships[&"beta_ship"].destroyed) and port.ships.has(&"beta_ship"), "断线期间舰船仍保留在册（未移除）")
	session.take_outbox()
	var re := _hello(session, "p2b", "beta", "kb", beta_last_seen)
	var re_out := _msgs(session.take_outbox())
	check(bool(re.ok) and bool(re.resume) and re.resync == "events" and int(re.missed) >= 1, "beta 带 last_event_seq 重连：resume=true, resync=events, 有缺失事件")
	check(re_out.size() == 3 and String(re_out[0].t) == "welcome" and bool(re_out[0].ok) and String(re_out[1].t) == "snapshot" and String(re_out[2].t) == "events", "重连顺序：welcome → 权威快照 → 缺失事件回放（先拿快照再补事件）")
	check(bool(re_out[2].replay) and int(re_out[2].since) == beta_last_seen and (re_out[2].events as Array).size() == int(re.missed), "缺失事件回放带 replay=true 与 since 序号")
	var replay_events: Array = re_out[2].events
	var replay_seq_ok := true
	var prev_seq: int = beta_last_seen
	var replay_has_offline := false
	var replay_has_own_damage := false
	for ev in replay_events:
		if int(ev.seq) <= prev_seq:
			replay_seq_ok = false
		prev_seq = int(ev.seq)
		if ev.kind == &"operator_offline":
			replay_has_offline = true
		if ev.kind == &"ship_damaged" and StringName(ev.payload.ship) == &"beta_ship":
			replay_has_own_damage = true
	check(replay_seq_ok and int(replay_events.back().seq) == int(re_out[1].event_seq), "回放事件序号严格递增且覆盖到快照 event_seq")
	check(replay_has_offline and replay_has_own_damage, "回放含断线/受击事件（beta 离线期间被托管受击）")
	var re_snap: Dictionary = re_out[1]
	var beta_snap_row: Dictionary = {}
	for row in re_snap.ships:
		if row.id == &"beta_ship":
			beta_snap_row = row
	check(not beta_snap_row.is_empty() and int(beta_snap_row.hp) == beta_during and bool(beta_snap_row.online) and beta_snap_row.control == &"player" and bool(beta_snap_row.viewer_controls), "重连快照保留原舰与受击后 HP，恢复 online/control=player 与本人控制视图")
	check(re_snap.you.operator == &"beta" and re_snap.you.ship == &"beta_ship" and bool(re_snap.you.online), "本人视图恢复为 beta/beta_ship")
	check(session.is_operator_online(&"beta") and session.peer_of(&"beta") == "p2b" and StringName(port.ships[&"beta_ship"].control) == &"player", "绑定迁移到新连接并恢复领域控制权")
	# 重连后继续发输入/命令正常（旧序号延续）。
	check(bool(session.receive_ship_input("p2b", {"t": "ship", "seq": 3, "ship": &"beta_ship", "input": {"thrust": Vector2(0, -1), "speed": 60.0}}).get("queued", false)), "重连后 beta 在旧 ShipCommand 序号后继续提交")
	var post_ack := _by_type(_commit_msgs(session), "ship_ack")
	check(post_ack.size() == 1 and bool(post_ack[0].ok) and int(post_ack[0].seq) == 3 and is_equal_approx(float(port.ships[&"beta_ship"].vy), -60.0), "重连后 ShipCommand 正常应用")
	# 断线时丢弃的排队命令已消耗序号 6（其回执未送达）；客户端重连后应使用更大序号（重发旧序号得到 stale）。
	var stale_resend := _receipts(session.receive_command("p2b", {"t": "cmd", "seq": 6, "kind": &"buy_item", "target_version": 2, "payload": {"item_id": &"last_item"}}))
	check(stale_resend.size() == 1 and not bool(stale_resend[0].ok) and stale_resend[0].code == "stale_sequence", "断线丢弃的命令占用序号：重连后重发旧序号返回 stale_sequence")
	session.take_outbox()
	check(bool(session.receive_command("p2b", {"t": "cmd", "seq": 7, "kind": &"buy_item", "target_version": 2, "payload": {"item_id": &"last_item"}}).get("queued", false)), "重连后 beta 用新序号提交业务命令")
	var after_re_buy := _receipts(_commit_msgs(session))
	check(after_re_buy.size() == 1 and not bool(after_re_buy[0].ok) and after_re_buy[0].code == "sold_out", "重连后业务命令正常得到权威裁决（sold_out）")
	# 重连接管：beta 在线时新连接带令牌接管并踢旧连接。
	check(session.receive_command("p2b", {"seq": 8, "kind": &"buy_item", "target_version": 1, "command_id": "retry-buy"}).get("queued", false), "断线后可用新序号重试未执行命令")
	var cur_seq: int = session.event_seq
	var tk := _hello(session, "p2c", "beta", "kb", cur_seq)
	var tk_rows: Array = session.take_outbox()
	check(bool(tk.ok) and bool(tk.resume) and bool(tk.takeover) and tk.peer == "p2c", "同一操作者新连接带令牌接管在线旧连接（重连竞争）")
	check(not session.peers.has("p2b") and session.peer_of(&"beta") == "p2c", "旧 peer 解绑，新 peer 生效")
	check(not session.command_ids.get(&"beta", {}).has("retry-buy") and session.queued_count() == 0, "接管也清除旧连接的排队命令和幂等键")
	var kicked_rows := _rows_by_type(tk_rows, "kicked")
	check(kicked_rows.size() == 1 and kicked_rows[0].to == "p2b" and bool(kicked_rows[0].get("close", false)) and kicked_rows[0].message.reason == "replaced_by_reconnect", "被接管旧连接收到 kicked(replaced_by_reconnect) 且标记关闭")
	check(int(session.stats.takeovers) == 1 and int(session.stats.disconnects) == 1, "接管/断线统计正确")
	session.take_outbox()
	session.handle_packet("p2b", {"t": "cmd", "seq": 7, "kind": &"buy_item", "target_version": 1, "payload": {"item_id": &"red_item"}})
	var old_out := _msgs(session.take_outbox())
	check(session.queued_count() == 0 and old_out.size() == 1 and old_out[0].t == "error" and old_out[0].code == "unbound_peer", "被接管旧连接后续命令被拒")
	var bad_re := _hello(session, "p2d", "beta", "wrong", cur_seq)
	session.take_outbox()
	check(not bool(bad_re.ok) and bad_re.code == "auth_failed", "重连令牌错误被拒")

func _gap_and_limits() -> void:
	var pair := _new_session({"max_events": 6, "snapshot_interval": 100})
	var session: Variant = pair[0]
	_hello(session, "p1", "alpha", "ka")
	_hello(session, "p2", "beta", "kb")
	session.take_outbox()
	var old_seq: int = session.event_seq
	for i in 10:
		session.record_event(&"noise", &"qiming_hub", {"i": i})
	session.take_outbox()
	session.unbind_peer("p2", "timeout")
	session.take_outbox()
	var gap_re := _hello(session, "p2b", "beta", "kb", old_seq)
	var gap_out := _msgs(session.take_outbox())
	check(bool(gap_re.ok) and gap_re.resync == "full" and gap_out.size() == 2 and String(gap_out[1].t) == "snapshot", "缺失事件已超出事件环时重连降级为全量快照（resync=full，无回放）")
	check(int(session.oldest_event_seq) > old_seq + 1, "事件环按 max_events 截断并推进 oldest_event_seq")
	var first_like := _hello(session, "p3", "gamma", "kg", 0)
	session.take_outbox()
	check(bool(first_like.ok) and first_like.resync == "full", "last_event_seq=0 视为首次同步（full）")
	var ahead := _hello(session, "p4", "delta", "kd", 999999)
	session.take_outbox()
	check(bool(ahead.ok) and ahead.resync == "full", "客户端事件序号超前服务器时降级全量快照")
	var resumed := _hello(session, "p4b", "delta", "kd", 999999)
	check(resumed.resume and resumed.resync == "full" and session.operators[&"delta"].last_event_seq == 0,
		"重连旧档时丢弃超前游标")
	session.handle_packet("p4b", {"t": "ack", "seq": 2})
	session.handle_packet("p4b", {"t": "ack", "seq": 999999})
	check(session.operators[&"delta"].last_event_seq == 2 and RpgHostSessionSnapshot.validate_session(session.export_state()).is_empty(),
		"超前确认不覆盖有效游标，房主仍能保存")
	var limited := _new_session({"max_operators": 1, "operator_tokens": {}, "require_token": false})
	var s2: Variant = limited[0]
	var first: Dictionary = s2.bind_peer("q1", {"t": "hello", "operator": "solo", "token": ""})
	s2.take_outbox()
	var second: Dictionary = s2.bind_peer("q2", {"t": "hello", "operator": "second", "token": ""})
	var second_out := _msgs(s2.take_outbox())
	check(bool(first.ok) and not bool(second.ok) and second.code == "server_full" and second_out[0].code == "server_full", "超过 max_operators 拒绝 server_full")
	var s4p := _new_session({"allow_new_operators": false, "require_token": false, "operator_tokens": {}})
	var s4: Variant = s4p[0]
	var denied: Dictionary = s4.bind_peer("r2", {"t": "hello", "operator": "anyone", "token": ""})
	s4.take_outbox()
	check(not bool(denied.ok) and denied.code == "operator_unknown", "allow_new_operators=false 拒绝新操作者 operator_unknown")
	var no_take := _new_session({"allow_takeover": false})
	var s5: Variant = no_take[0]
	_hello(s5, "t1", "alpha", "ka")
	s5.take_outbox()
	var taken: Dictionary = _hello(s5, "t2", "alpha", "ka", 0)
	var taken_out := _msgs(s5.take_outbox())
	check(not bool(taken.ok) and taken.code == "operator_online" and taken_out[0].code == "operator_online", "allow_takeover=false 时在线操作者第二连接被拒 operator_online")
	# 协议编解码与边界。
	var encoded := Protocol.encode({"t": "hello", "v": 1, "operator": "alpha", "n": 3, "arr": [1, "x", Vector2(1, 2)]})
	var decoded := Protocol.decode(encoded)
	check(not encoded.is_empty() and decoded.get("operator", "") == "alpha" and int(decoded.get("n", 0)) == 3 and (decoded.get("arr", []) as Array).size() == 3, "协议纯数据编解码往返正确")
	check(Protocol.decode(PackedByteArray()).is_empty() and Protocol.decode("not bytes".to_utf8_buffer()).is_empty(), "空包/非字典包解码返回空")
	check(Protocol.encode({"bad": RefCounted.new()}).is_empty(), "含对象的包编码被拒")
	check(Protocol.valid_operator_id("alpha_2") and not Protocol.valid_operator_id("Alpha") and not Protocol.valid_operator_id("a-b") and not Protocol.valid_operator_id(""), "操作者 ID 校验规则")
	s5.handle_packet("t1", {"t": "bogus", "v": 1})
	var unknown_type := _msgs(s5.take_outbox())
	s5.handle_packet("t1", {})
	var empty_pkt := _msgs(s5.take_outbox())
	check(unknown_type.size() == 1 and unknown_type[0].code == "unknown_type" and empty_pkt.size() == 1 and empty_pkt[0].code == "malformed", "未知消息类型/空消息回 error")
	s5.handle_packet("t1", {"t": "cmd", "v": 99, "seq": 1})
	var badv := _msgs(s5.take_outbox())
	check(badv.size() == 1 and badv[0].code == "bad_version", "协议版本不匹配被拒")

## 手工构造合法魔数线格式（绕过 encode 的校验，专门验证 decode 侧长度上限）。
func _wire(message: Dictionary) -> PackedByteArray:
	var body: PackedByteArray = var_to_bytes(message)
	var out := PackedByteArray()
	out.resize(Protocol.MAGIC.size() + body.size())
	for i in Protocol.MAGIC.size():
		out[i] = int(Protocol.MAGIC[i])
	for i in body.size():
		out[Protocol.MAGIC.size() + i] = body[i]
	return out

## 字段需求长度上限：普通字符串值 512 / StringName 值 64 / 字典键 64；
## 信封字段 token 128、client 48、command_id 64、kind 48、ship 64；正常值与超长值均验证。
func _field_limits() -> void:
	var key_max := "k".repeat(Protocol.MAX_KEY_LEN)
	var ok_msg: Dictionary = {"t": "cmd", "v": 1, "seq": 1, "kind": "claim_ship", "target_version": 0,
		"command_id": "c".repeat(Protocol.MAX_COMMAND_ID_LEN),
		"payload": {"note": "a".repeat(Protocol.MAX_STRING_LEN), "ship": StringName("s".repeat(Protocol.MAX_NAME_LEN)),
			key_max: "标题", "labels": ["x".repeat(Protocol.MAX_STRING_LEN)]}}
	var ok_bytes := Protocol.encode(ok_msg)
	var ok_decoded := Protocol.decode(ok_bytes)
	check(not ok_bytes.is_empty() and String(ok_decoded.get("command_id", "")) == "c".repeat(Protocol.MAX_COMMAND_ID_LEN)
		and String(ok_decoded.payload.note).length() == Protocol.MAX_STRING_LEN and String(ok_decoded.payload.ship).length() == Protocol.MAX_NAME_LEN,
		"上限内字符串值/StringName 值/键/command_id 正常编解码")
	check(Protocol.encode({"t": "cmd", "payload": {"note": "a".repeat(Protocol.MAX_STRING_LEN + 1)}}).is_empty()
		and Protocol.decode(_wire({"t": "cmd", "payload": {"note": "a".repeat(Protocol.MAX_STRING_LEN + 1)}})).is_empty(),
		"普通字符串值超过 %d 字符编码/解码均被拒" % Protocol.MAX_STRING_LEN)
	check(Protocol.encode({"t": "cmd", "payload": {"ship": StringName("s".repeat(Protocol.MAX_NAME_LEN + 1))}}).is_empty()
		and Protocol.decode(_wire({"t": "cmd", "payload": {"ship": StringName("s".repeat(Protocol.MAX_NAME_LEN + 1))}})).is_empty(),
		"StringName 值超过 %d 字符编码/解码均被拒" % Protocol.MAX_NAME_LEN)
	check(Protocol.encode({"t": "cmd", "payload": {("k".repeat(Protocol.MAX_KEY_LEN + 1)): 1}}).is_empty()
		and Protocol.decode(_wire({"t": "cmd", "payload": {("k".repeat(Protocol.MAX_KEY_LEN + 1)): 1}})).is_empty(),
		"字典键超过 %d 字符编码/解码均被拒" % Protocol.MAX_KEY_LEN)
	check(Protocol.valid_plain({"ok": "a".repeat(Protocol.MAX_STRING_LEN)}) and not Protocol.valid_plain({"bad": "a".repeat(Protocol.MAX_STRING_LEN + 1)})
		and not Protocol.valid_plain({"bad": StringName("x".repeat(Protocol.MAX_NAME_LEN + 1))}), "valid_plain 按 String/StringName 不同上限校验")
	var sp := _new_session({"require_token": false, "operator_tokens": {}})
	var s: Variant = sp[0]
	var bad_token: Dictionary = s.bind_peer("l1", {"t": "hello", "v": 1, "operator": "longtoken", "token": "t".repeat(Protocol.MAX_TOKEN_LEN + 1)})
	var bad_token_out := _msgs(s.take_outbox())
	check(not bool(bad_token.ok) and bad_token.code == "bad_token" and bad_token_out.size() == 1 and bad_token_out[0].code == "bad_token" and not s.operators.has(&"longtoken"), "hello 令牌超过 %d 字符被拒 bad_token" % Protocol.MAX_TOKEN_LEN)
	var bad_client: Dictionary = s.bind_peer("l1", {"t": "hello", "v": 1, "operator": "longclient", "client": "c".repeat(Protocol.MAX_CLIENT_LEN + 1)})
	s.take_outbox()
	check(not bool(bad_client.ok) and bad_client.code == "bad_client" and not s.operators.has(&"longclient"), "hello 客户端标识超过 %d 字符被拒 bad_client" % Protocol.MAX_CLIENT_LEN)
	var good_hello: Dictionary = s.bind_peer("l1", {"t": "hello", "v": 1, "operator": "longclient", "token": "t".repeat(Protocol.MAX_TOKEN_LEN), "client": "c".repeat(Protocol.MAX_CLIENT_LEN)})
	s.take_outbox()
	check(bool(good_hello.ok), "恰好达到上限的令牌/客户端标识可正常加入")
	var long_cid: Dictionary = s.receive_command("l1", {"t": "cmd", "v": 1, "seq": 1, "kind": &"claim_ship", "target_version": 0, "payload": {"ship_id": &"race_ship"}, "command_id": "c".repeat(Protocol.MAX_COMMAND_ID_LEN + 1)})
	s.take_outbox()
	check(not bool(long_cid.get("queued", false)) and long_cid.code == "bad_command_id" and int(s.last_seq.get(&"longclient", 0)) == 0, "command_id 超过 %d 字符即时拒绝 bad_command_id 且不占序号" % Protocol.MAX_COMMAND_ID_LEN)
	var long_kind: Dictionary = s.receive_command("l1", {"t": "cmd", "v": 1, "seq": 1, "kind": StringName("k".repeat(Protocol.MAX_KIND_LEN + 1)), "target_version": 0, "payload": {}})
	s.take_outbox()
	check(not bool(long_kind.get("queued", false)) and long_kind.code == "bad_command" and int(s.last_seq.get(&"longclient", 0)) == 0, "命令类型超过 %d 字符即时拒绝 bad_command 且不占序号" % Protocol.MAX_KIND_LEN)
	var long_payload: Dictionary = s.receive_command("l1", {"t": "cmd", "v": 1, "seq": 1, "kind": &"claim_ship", "target_version": 0, "payload": {"note": "a".repeat(Protocol.MAX_STRING_LEN + 1)}})
	s.take_outbox()
	check(not bool(long_payload.get("queued", false)) and long_payload.code == "bad_payload" and int(s.last_seq.get(&"longclient", 0)) == 0, "payload 字符串值超长即时拒绝 bad_payload 且不占序号")
	var long_shipval: Dictionary = s.receive_command("l1", {"t": "cmd", "v": 1, "seq": 1, "kind": &"claim_ship", "target_version": 0, "payload": {"ship_id": StringName("s".repeat(Protocol.MAX_NAME_LEN + 1))}})
	s.take_outbox()
	check(not bool(long_shipval.get("queued", false)) and long_shipval.code == "bad_payload" and int(s.last_seq.get(&"longclient", 0)) == 0, "payload StringName 值超长即时拒绝 bad_payload")
	var ok_cmd: Dictionary = s.receive_command("l1", {"t": "cmd", "v": 1, "seq": 1, "kind": &"claim_ship", "target_version": 0, "payload": {"ship_id": &"race_ship", "note": "a".repeat(Protocol.MAX_STRING_LEN)}, "command_id": "c".repeat(Protocol.MAX_COMMAND_ID_LEN)})
	s.take_outbox()
	check(bool(ok_cmd.get("queued", false)), "同序号随后用上限内字段正常入队（此前超长拒绝未污染序号）")
	s.advance_tick(1)
	s.take_outbox()
	var long_ship: Dictionary = s.receive_ship_input("l1", {"t": "ship", "v": 1, "seq": 1, "ship": "s".repeat(Protocol.MAX_NAME_LEN + 1), "input": {}})
	s.take_outbox()
	check(not bool(long_ship.get("ok", false)) and long_ship.code == "bad_input" and int(s.last_ship_seq.get(&"longclient", 0)) == 0, "ShipCommand 舰船标识超过 %d 字符被拒 bad_input 且不占序号" % Protocol.MAX_NAME_LEN)
	var bad_input: Dictionary = s.receive_ship_input("l1", {"t": "ship", "v": 1, "seq": 1, "ship": &"alpha_ship", "input": "not-a-dict"})
	s.take_outbox()
	check(not bool(bad_input.get("ok", false)) and bad_input.code == "bad_input" and int(s.last_ship_seq.get(&"longclient", 0)) == 0, "ShipCommand input 非字典被拒 bad_input 且不占序号")
	var long_input: Dictionary = s.receive_ship_input("l1", {"t": "ship", "v": 1, "seq": 1, "ship": &"alpha_ship", "input": {"label": "x".repeat(Protocol.MAX_STRING_LEN + 1)}})
	s.take_outbox()
	check(not bool(long_input.get("ok", false)) and long_input.code == "bad_input" and int(s.last_ship_seq.get(&"longclient", 0)) == 0, "ShipCommand input 字符串值超长被拒 bad_input 且不占序号")
	var ok_ship: Dictionary = s.receive_ship_input("l1", {"t": "ship", "v": 1, "seq": 1, "ship": &"alpha_ship", "input": {"label": "x".repeat(Protocol.MAX_STRING_LEN)}})
	s.take_outbox()
	check(bool(ok_ship.get("ok", false)) and int(s.last_ship_seq.get(&"longclient", 0)) == 1, "ShipCommand 上限内字段正常入队（此前超长拒绝未污染序号）")
