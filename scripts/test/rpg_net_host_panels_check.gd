extends "res://scripts/test/counted_check_tree.gd"

## 房主在多人房间内使用现有 UI 面板经同一网关下单验收（真实 UniverseState + RpgSession.host_net_room + 真实面板场景）：
## - TradeTicketPanel：停靠启明站选商品 → 点交易按钮 → 先提示「已提交至权威端（序号、目标版本）」→ 权威回执后刷新并提示购入/售出，
##   真实市场库存/钱包/货舱随权威提交变化；
## - PolicyPanel：草案提交保护贸易 → 先提示已提交权威端 → 回执后进入待生效并提示已排程；撤回批次同样经网关 → 回执后提示已撤回。
## 运行（独立 HOME）：AUTOMATED_TEST_MUTE_AUDIO=1 CPP_DRAW_TEST_SCRIPT=res://scripts/test/rpg_net_host_panels_check.gd \
##   Godot --headless --path . -s res://scripts/test/deferred_check_runner.gd
const TradeTicketScene: PackedScene = preload("res://scene/ui/component/tablet/app/trade/ticket.tscn")
const PolicyPanelScene: PackedScene = preload("res://scene/ui/component/tablet/app/governance/policy_panel.tscn")
const Gateway := preload("res://scripts/net/rpg_net_gateway.gd")

func _run() -> void:
	if OS.get_environment("VOYAGER_TEST_USER_DIR_ISOLATED") != "1":
		check(false, "请用隔离用户目录运行本检查")
		done("rpg_net_host_panels")
		return
	# 保持 RpgSession 自动时钟开启（真实时间推进唯一权威世界；房主运行时按 absolute_tick 提交命令并回执）。
	RpgSession.start_new_session(false)
	var ground: GravityWellGround = null
	for i in 40:
		await process_frame
		ground = current_scene as GravityWellGround
		if ground != null and is_instance_valid(ground) and ground._battle_host != null and ground._player != null:
			break
	check(ground != null and ground._battle_host != null, "正常入口新局进井就绪")
	var s: UniverseState = RpgSession.state
	s.current_well_id = &"qiming_hub"
	s.docked_station_id = &"qiming_station"
	var gov: StringName = StringName((s.governance.region(&"qiming_hub") as RegionalState).holder)
	s.governance.governments[gov].leader = &"player"
	var udp := PacketPeerUDP.new()
	var err := udp.bind(0, "127.0.0.1")
	var port := udp.get_local_port() if err == OK else 43320
	udp.close()
	var res: Dictionary = RpgSession.host_net_room({"port": port, "room_name": "host_panels_check", "operators": {}})
	check(bool(res.get("ok", false)) and String(res.get("mode", "")) == "host", "房主开房成功")
	var rt: Node = RpgSession.net_runtime_or_null()
	check(rt != null and rt.is_host(), "运行时为房主模式")
	if rt == null:
		done("rpg_net_host_panels")
		return
	await process_frame
	# ---- TradeTicketPanel（真实市场交易 UI）----
	var ticket: Variant = TradeTicketScene.instantiate()
	root.add_child(ticket)
	await process_frame
	ticket.setup(s, &"qiming_station")
	await process_frame
	var market: StationMarketState = s.market_for(&"qiming_station")
	var stock0 := market.stock_of(&"fusion_cell")
	var credits0 := int(s.credits)
	ticket.select_commodity(&"fusion_cell")
	await process_frame
	ticket._set_mode(true)
	await process_frame
	await _check_requote(ticket, rt, s, market)
	var req0 := int(rt.local_next_seq) + 1
	ticket._do_trade()
	var fb_buy := String(ticket._feedback_label.text)
	check(fb_buy.contains("已提交至权威端") and fb_buy.contains("序号 %d" % req0) and fb_buy.contains("目标版本 0"), "交易单买入先提交至权威端（序号 %d，市场版本 0）" % req0)
	check(market.stock_of(&"fusion_cell") == stock0 and int(s.credits) == credits0, "提交当帧真实市场/钱包尚未变化（权威 tick 提交）")
	var ok_buy := false
	for i in 80:
		await process_frame
		if String(ticket._feedback_label.text).contains("购入") and market.stock_of(&"fusion_cell") == stock0 - 1:
			ok_buy = true
			break
	check(ok_buy and int(s.cargo.get(&"fusion_cell", 0)) == 1 and int(s.credits) < credits0, "权威回执到达后交易单刷新并提示购入，真实库存/货舱/钱包变化")
	check(int(rt.local_snapshot.get("market_versions", {}).get("qiming_station/fusion_cell", -1)) >= 1 or int(rt.port_obj.market_versions.get("qiming_station/fusion_cell", -1)) == 1, "房主市场版本 fusion_cell 推进到 v1")
	ticket._set_mode(false)
	await process_frame
	await _check_requote(ticket, rt, s, market)
	ticket._do_trade()
	var fb_sell := String(ticket._feedback_label.text)
	check(fb_sell.contains("已提交至权威端") and fb_sell.contains("目标版本 1"), "交易单卖出先提交至权威端（市场版本 1）")
	var ok_sell := false
	for i in 80:
		await process_frame
		if String(ticket._feedback_label.text).contains("售出") and market.stock_of(&"fusion_cell") == stock0:
			ok_sell = true
			break
	check(ok_sell and int(s.cargo.get(&"fusion_cell", 0)) == 0 and int(rt.port_obj.market_versions.get("qiming_station/fusion_cell", -1)) == 2, "权威回执后交易单提示售出，库存恢复、货舱清空、市场版本 v2")
	ticket.queue_free()
	await process_frame
	# ---- PolicyPanel（统一政府政策面板，保护贸易发布/撤回走同一网关）----
	var panel: Variant = PolicyPanelScene.instantiate()
	# 独立实例化时 Tabs 容器未标 unique_name_in_owner（嵌入组织页时由外层场景提供）；此处显式标记使 %Tabs 可解析。
	var tabs_node := panel.find_child("Tabs", true, false) as Node
	if tabs_node != null:
		tabs_node.unique_name_in_owner = true
	root.add_child(panel)
	await process_frame
	panel.bind(s, gov)
	await process_frame
	panel._drafts[String(gov)] = {"qiming_hub|protect_trade": {"well": &"qiming_hub", "policy_id": &"protect_trade", "value": true, "old": false}}
	panel._tab = "draft"
	var p_seq := int(rt.local_next_seq) + 1
	var ver0 := int((s.governance.region(&"qiming_hub") as RegionalState).version)
	panel._confirm_submit()
	var p_fb := String(panel.get_node("%Feedback").text)
	check(p_fb.contains("已提交至权威端") and p_fb.contains("序号 %d" % p_seq) and p_fb.contains("目标版本 %d" % ver0), "政策面板提交保护贸易先入权威网关队列（序号 %d，政策版本 %d）" % [p_seq, ver0])
	check(s.governance.policy_batches(s, gov, "pending").is_empty(), "提交当帧真实政策簿尚无待生效批次")
	var pending_ok := false
	for i in 80:
		await process_frame
		if s.governance.policy_batches(s, gov, "pending").size() == 1 and String(panel.get_node("%Feedback").text).contains("已排程"):
			pending_ok = true
			break
	check(pending_ok and panel._tab == "pending", "权威回执到达后政策面板提示已排程并切到待生效页签")
	var batch_id := int((s.governance.policy_batches(s, gov, "pending")[0] as Dictionary).id)
	check(batch_id > 0 and not bool((s.governance.region(&"qiming_hub") as RegionalState).protect_trade), "真实政策批次 #%d 待生效（保护贸易尚未生效）" % batch_id)
	var w_seq := int(rt.local_next_seq) + 1
	panel._withdraw_batch(batch_id)
	var w_fb := String(panel.get_node("%Feedback").text)
	check(w_fb.contains("已提交至权威端") and w_fb.contains("序号 %d" % w_seq), "政策面板撤回批次先入权威网关队列（序号 %d）" % w_seq)
	var wd_ok := false
	for i in 80:
		await process_frame
		if s.governance.policy_batches(s, gov, "pending").is_empty() and String(panel.get_node("%Feedback").text).contains("已撤回"):
			wd_ok = true
			break
	check(wd_ok and s.governance.policy_batches(s, gov, "withdrawn").size() == 1, "权威回执到达后政策面板提示已撤回，真实批次转 withdrawn")
	var draft := {"qiming_hub|protect_trade": {"value": true}}
	panel._drafts[String(gov)] = draft.duplicate(true)
	panel._drafts[String(gov)]["qiming_hub|protect_trade"].value = false
	panel._finish_submit({"ok": true}, gov, draft)
	check(panel.draft_count(gov) == 1, "排队期间修改的草案不能被上一次成功回执删除")
	panel._drafts[String(gov)] = draft.duplicate(true)
	panel.bind(s, &"iron_civil")
	var current_tab: String = panel._tab
	panel._finish_submit({"ok": true}, gov, draft)
	check(panel._gov == &"iron_civil" and panel._tab == current_tab and panel.draft_count(gov) == 0,
		"切换政府后只清理原政府已提交的草稿，保留当前页签")
	panel.queue_free()
	await process_frame
	var calls := []
	var retry_opts := {"command_id": "host-panel-retry"}
	var request := Gateway.market_buy(s, null, &"player", &"qiming_station", &"fusion_cell", 1, -1, retry_opts)
	var in_trade := []
	s.market_changed.connect(func() -> void:
		in_trade.append(Gateway.market_buy(s, null, &"player", &"qiming_station", &"fusion_cell", 1, -1, retry_opts))
		in_trade.append(rt.session.export_state().is_empty())
		in_trade.append(rt.session.advance_tick().get("code")), CONNECT_ONE_SHOT)
	var callback := func(msg: Dictionary) -> void:
		calls.append(msg.seq)
		if calls.size() == 1:
			rt._notify_receipt(msg)
	check(Gateway.await_receipt(request, callback) and not Gateway.await_receipt({"ok": false}, callback), "仅排队成功的命令等待回执")
	var retry := Gateway.market_buy(s, null, &"player", &"qiming_station", &"fusion_cell", 1, -1, retry_opts)
	check(retry.queued and retry.seq == request.seq and Gateway.await_receipt(retry, callback), "房主换序号重试仍等待首次提交，不把 pending 当成交")
	var repeated := []
	var alias := request.merged({"seq": request.seq + 20}, true)
	Gateway.await_receipt(alias, func(msg: Dictionary) -> void: repeated.append(msg.seq))
	rt._notify_receipt(alias.merged({"pending": true, "duplicate_original_seq": request.seq}))
	rt._notify_receipt(request.merged({"kind": &"dock"}, true))
	rt._notify_receipt(request.merged({"operator": &"guest"}, true))
	rt._notify_receipt(request.merged({"pending": true}))
	check(calls.is_empty(), "同序号不同类别、操作者或 pending 通知不消费等待项")
	for i in 80:
		await process_frame
		if not calls.is_empty(): break
	check(calls == [request.seq] and repeated == calls, "不同订阅者均收到原序号最终回执，重复订阅和回调重入只交付一次")
	check(in_trade.size() == 3 and in_trade[0].seq == request.seq and in_trade[1] and in_trade[2] == "tick_in_progress"
		and rt.session.queued_count() == 0, "成交信号同步重试关联原单，不导出半步快照或重入推进")
	var late := Gateway.market_sell(s, null, &"player", &"qiming_station", &"fusion_cell", 1)
	check(Gateway.await_receipt(late, callback), "退出前存在尚未结算的交易")
	RpgSession.leave_net_room("host_panels_done")
	rt._notify_receipt(late)
	check(calls.size() == 1 and not Gateway.await_receipt(late, callback), "离房清除回调且不能重新订阅旧请求")
	check(RpgSession.net_mode() == &"off" and RpgSession.state == s, "退出房间后本地会话保留")
	done("rpg_net_host_panels")

func _check_requote(ticket: TradeTicketPanel, rt: Node, s: UniverseState, market: StationMarketState) -> void:
	var cash := s.credits
	var held := s.cargo_qty(&"fusion_cell")
	var stock := market.stock_of(&"fusion_cell")
	var seq := int(rt.local_next_seq) + 1
	ticket._do_trade()
	# 模拟等待权威 tick 期间的商船到货。网络市场版本未变，交易单仍须重新确认。
	market.execute_sell(&"fusion_cell", 1)
	for i in 80:
		await process_frame
		if rt.local_receipts.has(seq): break
	check(rt.local_receipts.get(seq, {}).get("code") == "stale_quote" and s.credits == cash and s.cargo_qty(&"fusion_cell") == held
		and market.stock_of(&"fusion_cell") == stock + 1, "排队期间库存变化，拒绝过期%s报价且不动账" % ("买入" if ticket._buy_mode else "卖出"))
	market.execute_buy(&"fusion_cell", 1)
	ticket.refresh()
