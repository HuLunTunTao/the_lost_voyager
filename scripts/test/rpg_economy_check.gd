extends "res://scripts/test/automated_check_tree.gd"

var failures := 0
var checks := 0

func _initialize() -> void:
	_run.call_deferred()

func check(ok: bool, message: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		push_error(message)

func _run() -> void:
	_ship_switch_check()
	_weapon_equip_check()
	_delivery_check()
	_round_trip_check()
	_order_quote_check()
	var s := UniverseState.create_new(9)
	var graph := s.equity
	var exposure := graph.exposure(&"red_iron_mining")
	check(is_equal_approx(exposure.weights.holding, 0.685) and not exposure.cycles.is_empty(), "穿透或防环错误")
	check(graph.controller(&"shattered_freeport") == "未披露", "实控人泄露")
	s.reveal_intel(100)
	s.reveal_intel(100)
	check(graph.controller(&"shattered_freeport") == "天穹财阀" and s.credits == 1100, "情报未生效或重复扣款")
	var exchange := s.exchange
	exchange.order(s, &"stlg", &"buy", 4)
	check(s.credits == 698 and graph.owners.stlg.player == 4, "买入记账")
	exchange.order(s, &"stlg", &"sell", 4)
	check(s.credits == 1096 and not graph.owners.stlg.has("player"), "卖出记账")
	s.advance_time(11.9)
	check(s.clock.cycle == 0, "提前结算")
	s.advance_time(0.2)
	var fleet := s.economy.fleet
	var c: ConvoyState = fleet.ships.iron
	check(c.airborne() and c.quantity > 0, "矿运未发货")
	var cash := s.credits
	exchange.order(s, &"stlg", &"short", 10)
	var price: int = exchange.prices.stlg
	c.physical = true
	c.targeted = true
	s.advance_time(5)
	check(c.phase == ConvoyState.Phase.OUTBOUND, "物化商船被后台结算")
	var loot := fleet.destroy(s, c, c.trip)
	check(loot > 0 and fleet.destroy(s, c, c.trip) == 0, "残骸重复结算")
	check(exchange.prices.stlg < price and graph.companies.stlg.consolidated_result < 0, "损失未穿透")
	exchange.order(s, &"stlg", &"cover", 3)
	exchange.order(s, &"stlg", &"cover", 7)
	check(s.credits > cash and exchange.positions.is_empty(), "分批平空")
	exchange.order(s, &"stlg", &"short", 2)
	cash = s.credits
	exchange.mark(s, &"stlg", 400)
	check(s.credits == cash and exchange.positions.is_empty(), "保证金外损失")
	s.story_flags["xingjian_angel_voucher"] = true
	s.venture.start(s)
	s.venture.invest(s)
	check(graph.owners.startup.player > 500 and fleet.ships.size() == 5, "创投入股")
	for i in 1000:
		s.advance_time(12.0)
		for market: StationMarketState in s.markets.values():
			for cid in market.entries:
				var stock := market.stock_of(cid)
				check(stock >= 0 and stock <= market.target_stock_of(cid) * 2 + 12 and market.buy_price(cid) > 0, "库存与价格")
	check(s.venture.series_a and graph.owners.startup.fund == 2000.0, "试航未完成")
	s.venture.sell(s, false)
	s.venture.sell(s, true)
	check(not graph.owners.startup.has("player"), "退出失败")
	for row: Dictionary in graph.owners.values():
		var total := 0.0
		for units in row.values():
			total += units
		check(is_equal_approx(total, EquityGraph.TOTAL), "股权不守恒")
	check(exchange.history.stlg.size() == 120 and s.news_feed.size() == 100, "历史窗口")
	print("rpg_economy_check failures=", failures, " trials=", s.venture.trials, " prices=", exchange.prices)
	print("rpg_economy_check COMPLETE checks=", checks, " failures=", failures)
	finish_check(1 if failures else 0)


func _delivery_check() -> void:
	var s := UniverseState.create_new(47)
	s.advance_time(12)
	var fleet := s.economy.fleet
	var c: ConvoyState = fleet.ships.express1
	var dest := s.market_for(c.destination_station)
	var qty := c.quantity
	var cid := c.commodity
	var stock := dest.stock_of(cid)
	var journey := c.trip
	fleet.arrive(s, c, journey)
	check(c.phase == ConvoyState.Phase.JUMPING and dest.stock_of(cid) == stock, "出港提前售货")
	s.advance_time(6)
	check(c.phase == ConvoyState.Phase.INBOUND and c.well == c.destination, "跃迁到达失败")
	fleet.arrive(s, c, journey)
	var result: int = s.equity.companies.stlg.operating_result
	fleet.arrive(s, c, journey)
	check(qty > 0 and dest.stock_of(cid) == stock + qty and result > 0, "进港补货或盈利错误")
	check(result == s.equity.companies.stlg.operating_result and c.quantity == 0, "重复售货")


func _ship_switch_check() -> void:
	var s := UniverseState.create_new()
	var fighter := s.active_ship_id
	var cruiser := &"battlecruiser"
	var price := int(s.ship_catalog[cruiser].price)
	s.active_ship_hp = 100
	s.active_ship_weapon_ammo = [0, 3, -1, 7]
	var original := s.active_ship_weapon_ammo
	var initial_cash := s.credits
	check(not s.buy_or_switch_ship(cruiser).ok and s.credits == initial_cash and not s.owned_ships.has(cruiser), "余额不足仍购入")
	check(s.buy_or_switch_ship(fighter).ok and s.active_ship_hp == 100 and s.active_ship_weapon_ammo == [0, 3, -1, 7], "重复选择当前舰重置状态")
	s.credits = price + 500
	check(s.buy_or_switch_ship(cruiser).ok and s.credits == 500, "首次购舰扣款错误")
	check(s.active_ship_hp == s.active_loadout().hp_max and s.active_ship_weapon_ammo == [-1, -1, -1, -1], "新舰初始状态错误")
	original[0] = 9
	s.active_ship_hp = 200
	s.active_ship_weapon_ammo[1] = 0
	s.cargo[&"fusion_cell"] = 21
	check(not s.buy_or_switch_ship(fighter).ok and s.active_ship_id == cruiser and s.active_ship_hp == 200 and s.active_ship_weapon_ammo[1] == 0, "超载切舰改变当前舰状态")
	s.cargo.clear()
	check(s.buy_or_switch_ship(fighter).ok and s.credits == 500, "切回自有舰重复收费")
	check(s.active_ship_hp == 100 and s.active_ship_weapon_ammo == [0, 3, -1, 7], "未恢复停放舰的独立状态")
	var cost := s.repair_cost()
	check(s.repair_active_ship().ok and s.credits == 500 - cost, "显式维修未正确收费")
	check(s.buy_or_switch_ship(cruiser).ok and s.active_ship_hp == 200 and s.active_ship_weapon_ammo == [-1, 0, -1, -1], "维修影响其他舰")
	check(s.buy_or_switch_ship(fighter).ok and s.active_ship_hp == s.active_loadout().hp_max and s.active_ship_weapon_ammo == [-1, -1, -1, -1], "维修结果未保留")


func _round_trip_check() -> void:
	var s := UniverseState.create_new(47,false)
	var station := &"qiming_station"
	var cid := &"compute_chip"
	var market := s.market_for(station)
	market.entries[cid].stock = 5
	var before := s.credits
	var buy := s.buy_commodity(station, cid, 2)
	var quote := s.preview_sell(station, cid, 2)
	check(market.sell_price(cid) == quote.rows[0].unit_price, "单件卖价与报价不符")
	var held := s.cargo_qty(cid)
	var cash := s.credits
	var sequence := s.ledger.sequence
	var original_stock := market.stock_of(cid)
	market.entries[cid].stock += 1
	var stale := s.sell_commodity(station, cid, 2, quote.signature)
	check(not stale.ok and stale.get("stale", false), "库存已变仍接受旧卖单")
	check(s.ledger.sequence == sequence and s.credits == cash and s.cargo_qty(cid) == held and market.stock_of(cid) == original_stock + 1, "旧卖单产生了部分结算")
	market.entries[cid].stock = original_stock
	var sell := s.sell_commodity(station, cid, 2, quote.signature)
	check(sell.ok and sell.receipt == quote.receipt and s.credits == quote.credits_after, "税收回执或实收金额与确认单不符")
	check(buy.ok and sell.ok and sell.gain == quote.total and s.credits < before, "同站反向交易盈利或报价不符")
	check(market.stock_of(cid) == 5 and s.cargo_qty(cid) == 0, "同站往返未复原库存")


func _order_quote_check() -> void:
	var s := UniverseState.create_new()
	var exchange := s.exchange
	var id := &"stlg"
	for action in [&"buy", &"sell", &"short", &"cover"]:
		var before := s.credits
		var quote := exchange.preview_order(s, id, action, 2)
		check(not quote.has("error") and s.credits == before, "订单预览失败或改变余额")
		exchange.order(s, id, action, 2)
		check(s.credits - before == quote.cash and exchange.trades[0].fee == quote.fee, "订单预览和实际结算不符")
		check(not exchange.trades[0].liquidation, "普通成交标为强平")
	exchange.order(s, id, &"short", 2)
	var before := s.credits
	exchange.mark(s, id, 400)
	var trade: Dictionary = exchange.trades[0]
	check(trade.liquidation and trade.released == 100 and trade.realized == -600, "强平流水缺少保证金或盈亏")
	check(trade.fee == 0 and trade.nominal_fee == 4 and trade.shortfall == 500 and trade.cash == 0 and s.credits == before, "强平亏损封顶或手续费错误")


## E05：换装两处共同动作的固定结果（四槽、规格、索引、空备件、钱不足、旧件回仓、弹药 -1）。
func _weapon_equip_check() -> void:
	var s := UniverseState.create_new()
	check(s.active_loadout().weapons.size() == 4, "起始战机固定四槽")
	var cash := s.credits
	check(not s.buy_and_equip_weapon(&"rapid_gun", -1).ok and not s.buy_and_equip_weapon(&"rapid_gun", 4).ok
		and s.credits == cash, "无效槽位索引被拒且不扣款")
	check(not s.equip_owned_weapon(0, 4).ok and not s.equip_owned_weapon(-1, 0).ok
		and not s.equip_owned_weapon(0, -1).ok, "无效槽位或备件索引被拒")
	s.credits = 5000
	var reject := s.buy_and_equip_weapon(&"heavy_railgun", 0)
	check(not reject.ok and reject.reason == "当前舰船硬点拒绝 重型 规格（需先换装巡洋舰）" and s.credits == 5000,
		"战机拒绝重型规格且不扣款")
	var original_slot0 := s.active_loadout().weapons[0]
	var original_slot1 := s.active_loadout().weapons[1]
	s.active_ship_weapon_ammo[0] = 7
	s.credits = 0
	var poor := s.buy_and_equip_weapon(&"rapid_gun", 0)
	check(not poor.ok and poor.reason == "信用点不足（需要 420）" and s.active_ship_weapon_ammo[0] == 7
		and s.owned_weapons.is_empty(), "钱不足被拒且不动槽位或弹药")
	s.credits = 5000
	var bought := s.buy_and_equip_weapon(&"rapid_gun", 0)
	check(bought.ok and bought.spent == 420 and s.credits == 4580
		and s.active_loadout().weapons[0].display_name == "轻型速射机炮"
		and s.active_ship_weapon_ammo[0] == -1 and s.owned_weapons.size() == 1
		and is_same(s.owned_weapons[0], original_slot0), "购买换装扣款、旧武器回仓、指定槽弹药 -1")
	check(not is_same(s.active_loadout().weapons[0], s.weapon_shop[0]["loadout"]), "购买路径深拷贝商店模板")
	s.active_ship_weapon_ammo[1] = 5
	var spare := s.owned_weapons[0]
	var equipped := s.equip_owned_weapon(0, 1)
	check(equipped.ok and is_same(s.active_loadout().weapons[1], spare) and s.active_ship_weapon_ammo[1] == -1
		and s.owned_weapons.size() == 1 and is_same(s.owned_weapons[0], original_slot1),
		"仓库换装用原对象、旧件回仓、指定槽弹药 -1")
	check(not s.equip_owned_weapon(99, 0).ok, "仓库无此备件被拒")
	s.owned_weapons.append(null)
	var empty := s.equip_owned_weapon(s.owned_weapons.size() - 1, 0)
	check(not empty.ok and empty.reason == "当前舰船硬点拒绝 重型 规格", "空备件被拒")
	s.owned_weapons.pop_back()
	var loadout := s.active_loadout()
	loadout.weapons.resize(2)
	var padded := s.buy_and_equip_weapon(&"ap_cannon", 3)
	check(padded.ok and loadout.weapons.size() == 4 and loadout.weapons[2] == null
		and loadout.weapons[3].display_name == "轻型穿甲重弹", "购买换装补足四槽")
	check(s.credits == 4060 and s.owned_weapons.size() == 1 and is_same(s.owned_weapons[0], original_slot1),
		"补足四槽不误回收空槽")
