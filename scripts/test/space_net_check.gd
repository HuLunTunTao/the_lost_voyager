extends "res://scripts/test/automated_check_tree.gd"

const _Scope := preload("res://scripts/entity/battle_scope.gd")
var failures := 0

func _initialize() -> void:
	_run.call_deferred()

## 从当前前景宿主与 WorldRuntime 查询真实受管商船实体（不再读旧 ConvoyTraffic.live 装饰表）。
func _host_convoy(ground: GravityWellGround, id: StringName) -> Ship:
	if ground == null or not is_instance_valid(ground):
		return null
	var host: Variant = ground.battle_host()
	if host == null:
		return null
	for item in host.ships():
		if not is_instance_valid(item):
			continue
		var ship := item as Ship
		if ship != null and not ship.is_dead and _Scope.entity_id_of(ship) == id:
			return ship
	return null

func check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error(message)

func _frames(n: int = 5) -> void:
	for i in n:
		await process_frame

func _capture(id: String) -> void:
	if DisplayServer.get_name() != "headless" and OS.get_environment("SPACENET_CAPTURE") == "1":
		await RenderingServer.frame_post_draw
		var image := root.get_texture().get_image()
		image.resize(1100, 600)
		image.save_png("res://.godot/net_" + id + ".png")

func _run() -> void:
	RpgSession.start_new_session()
	await _frames()
	var station := current_scene as StationInterior
	var state := RpgSession.state
	state.advance_time(12 * 32)
	Engine.time_scale = 0.75
	station.open_tablet(&"finance")
	await _frames()
	check(is_equal_approx(Engine.time_scale, 0.2) and not paused, "站内慢放未生效")
	var panel := (station._active_modal as TabletShell).get_active_app_node() as SpaceNetPanel
	var receipts := state.tablet.messages.unread(&"finance")
	panel.exchange.quantity.value = 2
	panel.exchange._trade(&"buy")
	check(state.tablet.messages.unread(&"finance") == receipts+1, "成交消息缺失")
	state.exchange.order(state,&"stlg",&"buy",0)
	check(state.tablet.messages.unread(&"finance") == receipts+1, "失败交易产生通知")
	check(state.exchange.positions.get("stlg", {}).get("qty",0) == 2, "星网买入数量")
	for index in 3:
		panel.select_tab(index)
		await _frames()
		check(panel.size.x > 0 and panel.size.y > 0 and panel.page.size.x <= panel.scroller.size.x + 1, "页面溢出 %d" % index)
		await _capture(str(index))
		if index == 0:
			var candles := panel.exchange.chart
			candles.jump_event(-1)
			await _frames()
			check(candles.selected >= 0, "K 线事件跳转")
			await _capture("cursor")
			var before := candles.selected
			panel.exchange.get_node("%Expand").button_pressed = true
			await _frames()
			check(candles.size.y >= 550 and candles.selected == before, "展开行情状态丢失")
			await _capture("expanded")
			panel.exchange.get_node("%Expand").button_pressed = false
		if index == 1:
			check(panel.eye.chart.company == panel.eye.subject, "中心实体未绑定")
			await _navigation(panel.eye)
		if index == 2:
			var market_ui := panel.market
			check(market_ui._opportunities.size() > 0 and market_ui._shown.size() > 0, "大宗行情通未列出跑商机会")
			check(market_ui._shown.size() <= CommodityPage.MAX_OPPORTUNITIES, "跑商机会超出展示上限")
			check(market_ui._opportunity_cards.size() == market_ui._shown.size(), "跑商机会行数不符")
			var positive_only := true
			for opportunity: Dictionary in market_ui._shown:
				if int(opportunity["spread"]) <= 0:
					positive_only = false
			check(positive_only, "跑商机会混入非正价差")
			var shown_commodities := {}
			for opportunity: Dictionary in market_ui._shown:
				shown_commodities[opportunity["commodity"]] = true
			check(shown_commodities.size() == market_ui._shown.size(), "跑商机会应按商品去重")
			var default_selected := market_ui._selected
			market_ui.select_commodity(&"red_iron_ore")
			var quote_rows := market_ui.get_node("%QuoteRows")
			var expected_quotes := 0
			for sid in state.markets:
				var quote_market := state.market_for(StringName(sid)) as StationMarketState
				if quote_market != null and quote_market.has_commodity(&"red_iron_ore"):
					expected_quotes += 1
			check(default_selected != &"" and quote_rows.get_child_count() == expected_quotes, "选中商品未列全所有挂牌站")
			check(
				quote_rows.get_node_or_null("Quote_pier_seven") != null
				and quote_rows.get_node_or_null("Quote_silver_ring") != null,
				"非主站市场被漏掉"
			)
			var selected_title := market_ui.get_node("%QuoteSelected") as Label
			check(
				selected_title.text == state.commodities[&"red_iron_ore"].display_name
				and market_ui._selected == &"red_iron_ore",
				"选中商品标题未更新"
			)
			check(market_ui._best_route_for(&"red_iron_ore").get("spread", 0) > 0, "选中商品未给出最优路线")
			await _frames(1)
			check(panel.page.size.y <= panel.scroller.size.y + 1, "行情页仍有整页纵向滚动")
			var opportunity_panel := market_ui.get_node("Body/Columns/Opportunities") as Control
			var quote_panel := market_ui.get_node("Body/Columns/Quotes") as Control
			var routes_panel := market_ui.get_node("Body/Routes") as Control
			var fixed_rects := [
				opportunity_panel.get_rect(),
				quote_panel.get_rect(),
				routes_panel.get_rect(),
				market_ui.get_rect(),
			]
			for scroll_name in ["%OpportunityScroll", "%QuoteScroll", "%TrafficScroll"]:
				check(market_ui.get_node(scroll_name) is ScrollContainer, "内容滚动容器缺失 " + scroll_name)
			var quote_scroll := market_ui.get_node("%QuoteScroll") as ScrollContainer
			check(
				(quote_scroll.get_child(0) as Control).size.y > quote_scroll.size.y,
				"站点报价内容未在模块内滚动"
			)
			market_ui.select_commodity(&"freight_component")
			await _frames(1)
			check(
				[
					opportunity_panel.get_rect(),
					quote_panel.get_rect(),
					routes_panel.get_rect(),
					market_ui.get_rect(),
				] == fixed_rects,
				"切换商品后模块位置或尺寸变化"
			)
		state.advance_time(12)
		await _frames()
	panel._inspect(&"startup")
	await _frames()
	var tablet := station._active_modal as TabletShell
	tablet.select_app(&"social")
	await _frames()
	var social := tablet.get_active_app_node() as SocialPanel
	check(not panel.can_process() and not panel.visible, "金融进入后台仍在处理界面")
	check(state.last_tablet_app == &"social" and social != null, "社交应用未独立")
	await _capture("social")
	social._turn(1)
	state.push_news("测试", "不打断阅读", "刷新")
	await _frames()
	check(social._page_index == 1 and social.page.get_child_count() == 8, "新帖打断历史浏览")
	social._latest()
	social._search_box.text = "不打断阅读"
	await social._filter()
	check(social._matches.size() == 1, "快讯关键词搜索")
	# 扩展临时快照，不改变正式会话的 100 条留存限制。
	for i in 10000:
		social._posts.append({"tag":"测试","title":"测试动态 %d" % i,"detail":"搜索样本"})
	social._search_box.text = "动态 1"
	social._filter()
	social._search_box.text = "动态 9999"
	await social._filter()
	await _frames()
	print("news search rows=", social._posts.size(), " max_batch_usec=", social._max_batch_usec)
	check(social._matches.size() == 1, "大列表检索")
	social._search_box.text = ""
	social._filter()
	social._turn(1000)
	check(social.page.get_child_count() == 8, "分页控件数量无界")
	social._link(&"red_iron_mining", true)
	panel = tablet.get_active_app_node() as SpaceNetPanel
	check(panel.eye.subject == &"red_iron_mining" and state.net_tab == 1, "社交股权跳转错误")
	tablet.select_app(&"social")
	(tablet.get_active_app_node() as SocialPanel)._link(&"stlg", false)
	panel = tablet.get_active_app_node() as SpaceNetPanel
	check(panel.exchange.ticker == &"stlg" and state.net_tab == 0, "社交股票跳转错误")
	panel.exchange.quantity.value = 2
	panel.exchange._trade(&"sell")
	check(state.exchange.positions.is_empty(), "星网卖出")
	(station._active_modal as TabletShell).select_app(&"trade")
	await _frames()
	var trade := station._active_modal.get_active_app_node() as TradePanel
	var cash := state.credits
	state.markets.qiming_station.execute_sell(trade._selected, 5)
	state.market_changed.emit()
	trade._ticket._do_trade()
	check(state.credits == cash, "未确认变价订单")
	station.close_active_modal()
	check(is_equal_approx(Engine.time_scale, 0.75), "未恢复先前速度")
	Engine.time_scale = 1
	RpgSession.start_new_session(false)
	await _frames()
	state = RpgSession.state
	var ground := current_scene as GravityWellGround
	state.advance_time(12)
	await _frames()
	var c: ConvoyState = state.economy.fleet.ships.express1
	var info: Dictionary = state.world.ship_info_for("convoy:express1")
	var ship: Ship = _host_convoy(ground, c.id)
	check(c.physical and ship != null, "未物化")
	check(String(info.get("location", "")) == "flying"
		and int(info.get("well", 0)) == state.world.well_native_id(&"qiming_hub"), "原生世界未记录井内飞行")
	if ship == null:
		finish_check(1)
		return
	ground.open_tablet(&"finance")
	await _frames()
	ground.get_player_ship().hit(1)
	check(is_equal_approx(Engine.time_scale, 1.0) and ground._active_modal == null, "受击未收起")
	ship.hit(25)
	await _frames()
	var hp := ship.hp
	check(c.hp == hp, "受击未同步到商船权威状态")
	RpgSession.enter_gravity_well(&"red_iron_belt")
	await _frames()
	ground = current_scene as GravityWellGround
	var leave_info: Dictionary = state.world.ship_info_for("convoy:express1")
	var leave_pos := Vector2(float(leave_info.get("x", 0.0)), float(leave_info.get("y", 0.0)))
	check(_host_convoy(ground, c.id) == null and c.hp == hp and c.airborne(), "离井丢失船体状态")
	check(String(leave_info.get("location", "")) == "flying"
		and int(leave_info.get("well", 0)) == state.world.well_native_id(&"qiming_hub"), "离井后原生世界未继续推进")
	for i in 6:
		await process_frame
	var later_info: Dictionary = state.world.ship_info_for("convoy:express1")
	var later_loc := String(later_info.get("location", ""))
	var later_pos := Vector2(float(later_info.get("x", 0.0)), float(later_info.get("y", 0.0)))
	check(later_loc in ["flying", "transit"] and c.hp == hp and c.airborne()
		and (later_loc == "transit" or later_pos.distance_to(leave_pos) > 0.01), "离井后商船未继续演化")
	RpgSession.enter_gravity_well(&"qiming_hub")
	await _frames()
	ground = current_scene as GravityWellGround
	ship = _host_convoy(ground, c.id)
	var return_info: Dictionary = state.world.ship_info_for("convoy:express1")
	check(ship != null and ship.hp == hp and ship.team_id == 0, "回井状态错误")
	check(String(return_info.get("location", "")) == "flying"
		and int(return_info.get("well", 0)) == state.world.well_native_id(&"qiming_hub"), "折返未找到同一持久商船")
	if ship == null:
		finish_check(1)
		return
	ground.get_player_ship().position = ship.position + Vector2(0, 200)
	ground._traffic.raid(c.id, ground.get_player_ship())
	check(c.targeted and ship.team_id == 2, "未选中商船")
	ship.hit(9999)
	check(c.phase == ConvoyState.Phase.REBUILD and state.used_cargo() > 0, "劫掠未结算")
	# 切到独立新局，让无人干扰的真实商船自行驶入星门。
	RpgSession.start_new_session(false)
	await _frames()
	state = RpgSession.state
	ground = current_scene as GravityWellGround
	state.advance_time(12)
	await _frames()
	c = state.economy.fleet.ships.express1
	ground.get_player_ship().position = Vector2(0, 800)
	await _capture("ship")
	# 启明港改走接驳弯道后单程约 2,400 px，且会为交叉口让行，约 20 秒才驶出星门。
	# 旧的 18 秒上限对应已删除的直线航线，给自然航行留出余量。
	var deadline := state.clock.seconds + 30
	while c.physical and state.clock.seconds < deadline:
		await process_frame
	var gate_info: Dictionary = state.world.ship_info_for("convoy:express1")
	check(c.phase == ConvoyState.Phase.JUMPING and not c.physical
		and String(gate_info.get("location", "")) == "transit", "商船未能自行驶入星门")
	print("space_net_check failures=", failures, " muted=", AudioServer.is_bus_mute(0))
	finish_check(1 if failures else 0)


func _navigation(panel: EquityBrowser) -> void:
	var chart := panel.chart
	var g := panel.state.equity
	check(chart.upstream.red_iron_mining == 0.08 and chart.downstream.red_iron_mining == 0.7, "交叉持股方向")
	check(not g.directory("spv").size() and not g.investments(&"tycoon").has("spv"), "未披露实体泄露")
	if DisplayServer.get_name() != "headless":
		chart.zoom = 1.1
		chart.pan = Vector2(11, 10)
		chart.queue_redraw()
		await _frames()
		var point := Vector2.ZERO
		for hit in chart.hits:
			if hit.id == "red_iron_mining":
				point = chart.size * 0.5 + chart.pan + hit.rect.get_center() * chart.zoom
		for pressed: bool in [true, false]:
			var click := InputEventMouseButton.new()
			click.position = chart.get_global_transform_with_canvas() * point
			click.button_index = MOUSE_BUTTON_LEFT
			click.pressed = pressed
			root.push_input(click, true)
		await _frames()
		check(panel.subject == &"red_iron_mining", "缩放后点击跳转")
		panel._go_back()
		check(panel.subject == &"stlg", "返回上个主体")
	panel._toggle_mode()
	check(is_equal_approx(chart.upstream.holding, 0.574), "穿透路径合并")
	panel._toggle_mode()
	panel._query.text = "qcom"
	panel._search_entities()
	check(panel._matches.size() == 1, "股票代码检索")
	panel._jump_result(0)
	check(panel.subject == &"qiming_commerce", "搜索跳转")
	panel._go_back()
	var original := panel.state.equity
	g = EquityGraph.new()
	panel.state.equity = g
	for i in 1000:
		var id := "sample%d" % i
		g.companies[id] = CompanyState.new(id, "控股样本 %d" % i)
		g.owners[id] = {"stlg":10000.0}
	g.owners.sample0 = {"sample1":10000.0}
	g.owners.sample1 = {"sample2":10000.0}
	g.owners.sample2 = {"sample0":10000.0}
	g.invalidate()
	panel.select_company(&"sample0")
	check(chart.loops.size() == 3, "三方持股环")
	panel.select_company(&"stlg")
	panel._turn(1)
	check(chart.downstream.size() == 5 and chart.upstream.is_empty(), "关系分页")
	panel._query.text = "控股样本"
	panel._search_entities()
	check(panel._matches.size() == 1000 and panel._results.item_count == 8, "目录分页")
	await _frames()
	await _capture("directory")
	panel.state.equity = original
	panel._history.clear()
	panel.select_company(&"stlg")
