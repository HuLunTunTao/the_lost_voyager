extends "res://scripts/test/enterprise_checks.gd"

func _run() -> void:
	for seed_value in [47, 9, 131]:
		for scenario in ["A","B","C","D"]:
			compare_replay(seed_value, scenario, "重放不同 %s/%s" % [seed_value,scenario])
			await process_frame
	for scenario in ["A","B","C","D"]:
		simulate(47, scenario, true, true)
	done("rpg_enterprise_long")

## 单情景“首次、重放、比较”：两版入口共用；错误文本由调用方传入以保留原标签。
func compare_replay(seed_value: int, scenario: String, message: String) -> void:
	var first := simulate(seed_value, scenario, false, true)
	var replay := simulate(seed_value, scenario, false, false)
	check(first == replay, message)


func simulate(seed_value: int, scenario: String, fixed: bool, verbose: bool) -> Dictionary:
	var s := UniverseState.create_new(seed_value)
	var svc := s.enterprise
	var ids := []
	if scenario in ["B","C"]:
		svc.introduce(s)
		svc.cooperate(s)
	if scenario == "D":
		ids = setup_firms(s)
	var opening := s.ledger.balances.duplicate()
	var founding := -1
	var dividend := -1
	var answered := false
	var first_profit := -1
	var prefix := "%s/%s/%s" % [seed_value,scenario,"fixture" if fixed else "natural"]
	for i in 1000:
		if fixed:
			fixture(s)
		s.advance_time(12.0)
		if not answered and svc.offer.get("status","") == "待答复":
			var cash := s.credits
			svc.answer(s,"player",svc.offer.id,scenario=="B")
			answered = true
			if scenario == "C":
				check(s.credits == cash, "拒绝扣款")
		if first_profit == -1 and svc.founded != "" and s.equity.companies[svc.founded].realized > 0:
			first_profit = i+1
		if svc.founded != "" and founding == -1:
			founding = i+1
		if not s.equity.companies.values().filter(func(co): return co.paid > 0).is_empty() and dividend == -1:
			dividend = i+1
		var spin := "%s / T%d" % [prefix,i+1]
		var total := 0
		for id in s.ledger.balances:
			total += s.ledger.cash(id)
			check(s.ledger.cash(id)>=0 and s.ledger.history[id].size()<=100, spin+" 账户")
		var net := 0
		for delta in s.ledger.sources.values():
			net += int(delta)
		check(total==s.ledger.net and net==total,spin+" 现金守恒")
		var transit := 0
		var roles := {}
		for id in s.economy.fleet.ships:
			var c: ConvoyState = s.economy.fleet.ships[id]
			transit += c.fee
			check(c.id==id and c.history.size()<=20 and s.equity.operates[id]==c.company,spin+" 船舶")
			if c.captain!="":
				check(not roles.has(c.captain),spin+" 重复船长")
				roles[c.captain] = true
			if not c.history.is_empty():
				var last: Dictionary = c.history[0]
				check(not last.loss or last.sale==0,spin+" 损失与交付")
		check(transit==s.ledger.cash("escrow"),spin+" 托管")
		for co: CompanyState in s.equity.companies.values():
			if co.manager not in ["","player"]:
				check(not roles.has(co.manager),spin+" 重复任职")
				roles[co.manager] = true
			var units := 0.0
			for value in s.equity.owners[co.id].values():
				units += float(value)
			check(is_equal_approx(units,10000.0),spin+" 股权")
		check(s.news_feed.size()<=100 and s.exchange.history.stlg.size()<=120,spin+" 历史")
		for market in s.markets.values():
			for key in s.commodities:
				check(market.stock_of(key)>=0,spin+" 负库存")
		if verbose and (i+1)%50 == 0:
			var spreads := {}
			for cid in s.commodities:
				var buy := 1000000
				var sell := 0
				for market: StationMarketState in s.markets.values():
					if market.stock_of(cid)>0:
						buy = mini(buy,market.buy_price(cid))
					sell = maxi(sell,market.sell_price(cid))
				spreads[cid] = sell-buy if buy!=1000000 else 0
			print(spin, " firms=",svc.founded," ships=",s.economy.fleet.ships.size()," cash=",s.credits," shortages=",s.economy.shortages.keys()," spread=",spreads)
	var stats := {}
	for co: CompanyState in s.equity.companies.values():
		var fleet := svc.assets(s,co.id)
		if not fleet.is_empty():
			stats[co.id] = [opening.get(co.id,0),s.ledger.cash(co.id),co.realized,co.paid,fleet.size(),co.stats,1000-co.stats.last_sale]
	var report := {"first_profit":first_profit,"first_offer":svc.inbox.back() if not svc.inbox.is_empty() else {}, "found":founding,"dividend":dividend,"offer":svc.offer,"cash":s.credits,"stats":stats,"decisions":s.people.xiaohu.decisions,"holdings":s.equity.investments("player")}
	if verbose:
		print("RESULT ",prefix," ",JSON.stringify(report))
	if fixed:
		check(founding>0 and first_profit>0 and dividend>0,prefix+" 创业或分红")
		if scenario=="B":
			check(svc.offer.get("status","")=="已接受" and report.holdings.has(svc.founded),prefix+" 合伙")
		if scenario=="C":
			check(answered and not report.holdings.has(svc.founded),prefix+" 拒绝")
		if scenario=="D":
			check(svc.assets(s,ids[1]).size()>1 and svc.assets(s,ids[0]).size()==1,prefix+" 扩张")
	return report
