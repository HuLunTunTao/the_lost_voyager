extends "res://scripts/test/forge_commerce_test_kit.gd"

const SEEDS := [9,47,131]
const CONTRIBUTION := 2500
const HOME := &"red_iron_belt"
const NAME := "折线民用运输"

func _run() -> void:
	RpgSession.set_process(false)
	var stage := OS.get_environment("VOYAGER_MANAGED_DIVIDEND_STAGE")
	if stage=="split":
		await _natural_split()
		await _done_stage(stage)
		return
	for seed: int in SEEDS:
		match stage:
			"write": await _start_and_earn(seed)
			"resume": await _resume_first(seed)
			"reopen": await _reopen_paid(seed)
			_: check(false,"write / resume / reopen")
		_close()
		if current_scene: current_scene.queue_free()
		await process_frame
	done("managed_dividend/"+stage)

func _done_stage(stage: String) -> void:
	_close()
	if current_scene: current_scene.queue_free()
	await process_frame
	done("managed_dividend/"+stage)

func _slot(item: String,seed: int) -> String:
	return "user://managed_dividend_%s_%03d.sav" % [item,seed]

func _start_and_earn(seed: int) -> void:
	if seed==47:
		RpgSession.start_new_session()
	else:
		var vanilla := UniverseState.create_new(seed)
		check(RpgSaveStore.write(vanilla,_slot("new",seed)).ok and RpgSession.continue_saved_game(_slot("new",seed)).ok,
			"原始经济种子通过原有继续入口，无测试资金、货物或特殊航线")
	await _frames()
	var s := RpgSession.state
	if not s: return
	check(s.credits==UniverseState.INITIAL_CREDITS and s.cargo.is_empty(),"真实开局钱包与空舱")
	if not await _xingjian(): return
	var red := await _dock(POWERPORT)
	if not red or not _trade(red,CELL,4,true): return
	if not await _travel(&"qiming_hub") or not _dock_ground(&"qiming_station"): return
	await _frames()
	var before_cash := s.credits
	var finished := await _xingjian()
	check(finished and s.credits==before_cash+950 and s.cargo_qty(CELL)==0,"实际向星舰交付四件，获得普通委托收入")
	if not finished: return
	advance(s,6)
	red = await _dock(POWERPORT)
	if not red or not _trade(red,ORE,12,true) or not _trade(red,CELL,4,true): return
	var forge := await _dock(FORGE)
	if not forge or not _trade(forge,ORE,12,false) or not _trade(forge,CELL,4,false): return
	if s.credits<CONTRIBUTION+EnterpriseService.FEE:
		advance(s,4)
		red = await _dock(POWERPORT)
		if not red or not _trade(red,ORE,10,true): return
		forge = await _dock(FORGE)
		if not forge or not _trade(forge,ORE,10,false): return
	check(s.credits>=CONTRIBUTION+EnterpriseService.FEE,"用正常买卖和委托赚足开业、购船及周转金")
	print("R26 CAPITAL seed=",seed," T=",s.clock.cycle," credits=",s.credits)
	if s.credits<CONTRIBUTION+EnterpriseService.FEE: return
	var panel := await _enterprise()
	if not panel: return
	(panel.get_node("Header/Register") as Button).pressed.emit()
	panel.company_name.text = NAME
	panel.capital.value = CONTRIBUTION
	(panel._form.get_node("%Preview") as Button).pressed.emit()
	var person_before := s.credits
	var mark := s.ledger.sequence
	check(panel.pending and s.ledger.sequence==mark,"登记预览先核对资金与本人 100% 股权，不提前扣款")
	_confirm_enterprise(panel)
	var id := panel.selected
	var co := s.enterprise.company(s,id)
	check(co!=null and co.manager=="player" and s.equity.owners[id].get("player")==EquityGraph.TOTAL
		and s.credits==person_before-CONTRIBUTION-EnterpriseService.FEE and s.ledger.cash(id)==CONTRIBUTION,
		"真实企业注册：本人亲管、独资，现金进原真实账户")
	if not co: return
	_tab_enterprise(panel,EnterprisePanel.Section.POLICY)
	var expansion := _find_button(panel,"禁止受托扩张")
	if expansion:
		expansion.pressed.emit()
		_confirm_enterprise(panel)
	var toggle := panel.find_child("AutoDividendPolicy",true,false) as CheckButton
	check(toggle and not toggle.button_pressed and not toggle.disabled and not co.expansion,
		"个人经理默认不自动分红，可独立禁止扩张后打开")
	if not toggle: return
	toggle.button_pressed = true
	check(co.auto_dividend_configured and co.auto_dividend and s.ledger.cash(id)==CONTRIBUTION and co.paid==0,
		"打开规则没有支付股本")
	_tab_enterprise(panel,EnterprisePanel.Section.ASSETS)
	var selector := panel.find_child("OpenDelivery",true,false) as Button
	if not selector: return
	selector.pressed.emit()
	var picker := panel.find_child("DestinationSearch",true,false) as LineEdit
	if not picker: return
	picker.text = String(HOME)
	picker.text_changed.emit(picker.text)
	var list := panel.find_child("DestinationRows",true,false)
	var berth: Button
	for row in list.get_children():
		if row is Button and row.get_meta("well_id",&"")==HOME: berth = row
	check(berth!=null,"真实交付井面板选择公司的起运区")
	if not berth: return
	berth.pressed.emit()
	var buy := panel.find_child("ConfirmShipPurchase",true,false) as Button
	if not buy or buy.disabled: return
	buy.pressed.emit()
	check(panel.pending,"买船经过单独确认")
	_confirm_enterprise(panel)
	var assets := s.enterprise.assets(s,id)
	check(assets.size()==1 and assets[0].well==HOME and s.ledger.cash(id)==CONTRIBUTION-EnterpriseService.PRICE
		and co.realized==0 and co.paid==0,"购入标准商船并保留真实公司现金，买船非盈利事件")
	if assets.is_empty(): return
	var ship: ConvoyState = assets[0]
	var first_cash := s.credits
	for i in 80:
		advance(s,1)
		if ship.quantity>0 and ship.forecast.get("gross",0)>0 and co.realized==0:
			break
	check(ship.quantity>0 and ship.forecast.get("gross",0)>0 and co.realized==0 and co.paid==0 and s.credits==first_cash,
		"真正装货、有估值的在途单未赚利润，分红和个人账仍为零")
	if seed==47:
		# Isolated control only: reserve cash is deliberately adequate; all forecast inputs
		# come from the actual loaded first trip. The real playthrough is not changed.
		var separate := RpgSaveStore.from_snapshot(RpgSaveStore.snapshot(s).data)
		check(separate.ok,"把真实在途图复制为独立只验未实现利润的诊断对照")
		if separate.ok:
			var probe: UniverseState = separate.state
			var firm := probe.enterprise.company(probe,id)
			probe.ledger.external(id,2000,"诊断对照：仅增加现金，不作经营收入")
			var no_transfer := probe.ledger.sequence
			probe.enterprise.review(probe)
			check(probe.ledger.cash(id)>probe.enterprise.reserve(probe,firm) and firm.realized==0 and firm.paid==0
				and probe.ledger.sequence==no_transfer and probe.enterprise.dividend_receipt(probe,id).is_empty()
				and not probe.enterprise.distribute(probe,"player",id,1,probe.enterprise.quote(probe)).ok,
				"即使有充分准备金，未兑现的在途估值也没有自动或手工可派金额")
	var pre := _times(s,co)
	check(RpgSession.save_game(_slot("inflight",seed)).ok,"实际含预测、托管与未派余额的航次写盘")
	print("R26 INFLIGHT ",seed," ",JSON.stringify(pre))
	_inspect_to_paid(s,co,ship,seed,"continuous")

func _resume_first(seed: int) -> void:
	var loaded := RpgSession.continue_saved_game(_slot("inflight",seed))
	check(loaded.ok,"另一个正常时钟进程打开待交货存档")
	if not loaded.ok: return
	await _frames()
	var s := RpgSession.state
	var co := s.enterprise.company(s,"isa_000001")
	if not co: return
	var ships := s.enterprise.assets(s,co.id)
	if ships.is_empty(): return
	_inspect_to_paid(s,co,ships[0],seed,"restart")

func _inspect_to_paid(s: UniverseState,co: CompanyState,ship: ConvoyState,seed: int,route: String) -> void:
	var company_before := s.ledger.cash(co.id)
	var person_before := s.credits
	check(_reconcile_predividend_wallet(s,person_before),
		"派息前逐行核对普通余额和已署名的附带入账；后一笔只计算股息")
	var high := 0
	for i in 220:
		advance(s,1)
		high = maxi(high,co.realized)
		if co.paid>0: break
	var mark := "dividend/%s/%d" % [co.id,co.last_dividend]
	var rows := _journal(s,"player",mark)
	var claims := _notices(s,mark)
	print("R26 PAY ",seed," ",route," company_before=",company_before," person_before=",person_before,
		" max_realized=",high," time=",s.clock.cycle," holding=",ship.status," ",JSON.stringify(_times(s,co))," rows=",rows,
		" history=",ship.history.slice(0,3))
	check(co.manager=="player" and co.paid>0 and co.realized>=co.paid and rows.size()==1 and rows[0].src==co.id
		and rows[0].amount==co.paid and s.credits==person_before+co.paid and co.payouts.get("player",0)==co.paid
		and claims.size()==1 and not co.expansion and same_accounts(s),"真实净航次盈利触发本人一次按持股实收")
	if rows.is_empty() or claims.is_empty(): return
	check(rows[0].decision=="按企业自动派息方针结算" and s.ledger.cash(co.id)>=s.enterprise.reserve(s,co),
		"账本有原批准方针，且实际结算后不侵蚀真实准备金")
	var view := s.enterprise.dividend_receipt(s,co.id)
	var outgoing := _journal(s,co.id,mark)
	check(view.get("ref")==mark and view.get("total")==363 and view.get("company_after")==2119
		and outgoing.size()==1 and outgoing[0].delta==-363 and outgoing[0].balance==2119
		and rows[0].delta==363 and rows[0].balance==person_before+363 and view.get("player_after")==rows[0].balance
		and view.get("rows")==[{"beneficiary":&"player","amount":363}],
		"凭条只读取真正的公司出账和个人入账同票，不使用报价或今日余额")
	var trip: Dictionary = ship.history.back() if ship.history.size()==1 else {}
	check(trip.get("net")==1212 and trip.get("qty")==8 and trip.get("receipt",{}).get("tax")==19
		and trip.get("sale")==1868 and trip.get("cost")==626 and trip.get("fee")==30,
		"首班八电池真实支付、到站税、净收入减采购航费后得到已实现利润")
	var outcome := _times(s,co)
	var at := s.ledger.sequence
	s.enterprise.review(s)
	check(s.ledger.sequence==at and _notices(s,mark).size()==1,"重看同周期不再入账")
	if route=="continuous":
		var file := FileAccess.open(_slot("unbroken",seed),FileAccess.WRITE)
		if file: file.store_var(outcome)
		check(file!=null,"另存连续运行对照")
	else:
		var file := FileAccess.open(_slot("unbroken",seed),FileAccess.READ)
		check(file!=null and file.get_var(false)==outcome,"独立续跑与连续跑的余额、原始票号、利润和兑付相同")
		check(RpgSession.save_game(_slot("paid",seed)).ok,"正式保存首次自动分红终账")

func _reconcile_predividend_wallet(s: UniverseState, cash: int) -> bool:
	# Only this ordinary playthrough's signed cash movements count; an incidental
	# receipt is not company earnings, a new fixture grant, or a dividend.
	var flows := s.ledger.journal.history("player")
	var running := 0
	var ordinary := 0
	var incidental := 0
	var previous := 0
	for i in range(flows.size()-1,-1,-1):
		var row: Dictionary = flows[i]
		var delta := int(row.delta)
		if int(row.seq)<=previous or delta==0 or absi(delta)!=int(row.amount) \
			or (row.dst!="player" if delta>0 else row.src!="player"):
			return false
		previous = int(row.seq)
		running += delta
		if running!=int(row.balance):
			return false
		match row.reason:
			"新局初始资金", "商品采购", "商品出售", "任务奖励", "股本", "登记费":
				ordinary += delta
			"战利品":
				if delta<=0: return false
				incidental += delta
			_:
				return false
	print("DIVIDEND PREFLOW nominal=",ordinary," incidental=",incidental," actual=",running)
	return ordinary==205 and running==cash and ordinary+incidental==cash


func _reopen_paid(seed: int) -> void:
	var loaded := RpgSession.continue_saved_game(_slot("paid",seed))
	check(loaded.ok,"第三独立进程恢复首笔已到账分红")
	if not loaded.ok: return
	await _frames()
	var s := RpgSession.state
	var co := s.enterprise.company(s,"isa_000001")
	if not co: return
	var bill := "dividend/%s/%d" % [co.id,co.last_dividend]
	var booked := _journal(s,"player",bill)
	var reference := FileAccess.open(_slot("unbroken",seed),FileAccess.READ)
	var expected: Dictionary = reference.get_var(false) if reference else {}
	var personal_after := int(booked[0].balance) if booked.size()==1 else -1
	check(booked.size()==1 and booked[0].src==co.id and booked[0].dst=="player"
		and booked[0].delta==363 and personal_after>=363 and personal_after==expected.get("player"),
		"独立续档以原账与连续执行的实收余额证明原凭条，不使用今天余额")
	var seq := s.ledger.sequence
	var snapshot := _times(s,co)
	s.enterprise.review(s)
	check(s.ledger.sequence==seq and snapshot==_times(s,co) and _notices(s,bill).size()==1,"重启当日不再支付或弹分红")
	var panel := await _enterprise(co.id)
	if not panel: return
	var shell := _tablet()
	shell.inbox_button.pressed.emit()
	await _frames()
	var notices := _notices(s,bill)
	if notices.is_empty(): return
	var row: Dictionary = notices[0]
	var entry := shell.inbox.get_node_or_null("Scroll/List/Message%d" % row.id) as Button
	var opened := entry!=null
	if opened:
		entry.pressed.emit()
		await _frames()
	var stamp := panel.find_child("DividendStamp",true,false) as Label
	check(opened and panel.section==EnterprisePanel.Section.MONEY and row.target.page==&"dividend"
		and String(row.target.filter_id)==bill and row.read and stamp and stamp.tooltip_text==bill
		and (panel.find_child("DividendHeading",true,false) as Control).has_focus(),
		"正本通知打开本公司这一张财务凭条，受领者、真实金额及焦点明确")
	_assert_bill(panel,["实际派息","363 Cr","2,119 Cr","当前经营留存要求","1,200 Cr"],personal_after)
	var appoint := _handover(s,panel,co)
	check(appoint,"真实股东会更换经理；股东还是原本人")
	s.enterprise.review(s)
	check(s.ledger.sequence==seq and snapshot.paid==co.paid and _notices(s,bill).size()==1,
		"同周期经理交接保留原方针与已实收，不触发重复支付")
	_tab_enterprise(panel,EnterprisePanel.Section.MONEY)
	_assert_bill(panel,["363 Cr","2,119 Cr","当前经营留存要求"],personal_after)
	check(panel.find_child("Payout",true,false)==null,"不再拥有经理身份也能看原凭条，但不能手工支付")
	if seed==47:
		var valid := s.enterprise.dividend_receipt(s,co.id,bill)
		var other := "dividend/isa_000002/%d" % co.last_dividend
		check(not valid.is_empty() and s.enterprise.dividend_receipt(s,co.id,other).is_empty()
			and s.enterprise.dividend_receipt(s,co.id,"dividend/%s/%d" % [co.id,co.last_dividend-1]).is_empty(),
			"不同企业、旧错周期不能读到有效金额")
		if opened:
			var wrong := TabletOpenRequest.new(&"enterprise",&"message",co.id)
			wrong.page = &"dividend"
			wrong.filter_id = StringName(other)
			shell._navigate(wrong)
			await _frames()
			_assert_bill(panel,["原凭条不可用"])
			check(panel.find_child("DividendAmounts",true,false)==null,
				"丢失或错关联的凭条明确不可用，不用最新一笔代替")
		var replica := RpgSaveStore.from_snapshot(RpgSaveStore.snapshot(s).data)
		if replica.ok:
			var altered: UniverseState = replica.state
			# Legacy missing source: the already-paid company counters remain untouched.
			var history: Array = altered.ledger.journal.history(co.id)
			for j in range(history.size()-1,-1,-1):
				if history[j].ref==bill: history.remove_at(j)
			check(altered.enterprise.dividend_receipt(altered,co.id,bill).is_empty(),
				"旧存档无公司原流水时，即使汇总仍在也不合成凭条")
		for i in 45:
			if co.paid>snapshot.paid: break
			advance(s,1)
		var latest := s.enterprise.dividend_receipt(s,co.id)
		print("R26 NEXT T=",s.clock.cycle," paid=",co.paid," previous=",bill," latest=",latest.get("ref",""))
		check(co.paid>snapshot.paid and latest.get("ref","")!=bill and latest.get("cycle",0)>=snapshot.last+10,
			"真实后续航次才会在原冷却结束后出现第二笔，交接没有清除冷却")
		if co.paid>snapshot.paid:
			shell.inbox_button.pressed.emit()
			await _frames()
			var earlier := shell.inbox.get_node_or_null("Scroll/List/Message%d" % row.id) as Button
			check(earlier!=null,"第一条凭条仍留在真实消息中心")
			if earlier: earlier.pressed.emit()
			await _frames()
			stamp = panel.find_child("DividendStamp",true,false) as Label
			check(stamp!=null and stamp.tooltip_text==bill and stamp.tooltip_text!=latest.get("ref",""),
				"已有后续分红，第一笔消息仍指向第一笔而非最新一笔")
			_assert_bill(panel,["363 Cr","2,119 Cr"],personal_after)

func _assert_bill(panel: EnterprisePanel,labels: Array,personal_after := -1) -> void:
	var card := panel.find_child("DividendBill",true,false)
	var values: Array[String] = []
	if card:
		for node in card.find_children("*","Label",true,false):
			values.append((node as Label).text)
	for required: String in labels:
		check(values.any(func(text: String) -> bool: return text.contains(required)),"案卷界面显示 "+required)
	if personal_after>=0:
		var amounts := panel.find_child("DividendAmounts",true,false)
		var matching_row := false
		if amounts:
			for line in amounts.get_children():
				if line is HBoxContainer:
					var caption := line.get_child(0).get_child(0) as Label
					var value := line.get_child(1) as Label
					if caption.text=="入账后个人账面":
						matching_row = value.text==TabletReceipt.credits(personal_after)
		check(matching_row,"凭条的原个人余额栏精确对应历史入账，不借用其他金额")

func _natural_split() -> void:
	RpgSession.start_new_session()
	await _frames()
	var s := RpgSession.state
	var station := current_scene as StationInterior
	if not station: return
	station.trigger_interactable(&"npc_lingyin")
	var introduction := _find_button(station._active_modal,"请介绍小胡（免费）")
	check(introduction!=null,"正常游戏中的具名介绍")
	if not introduction: return
	introduction.pressed.emit()
	await _frames()
	var shell := _tablet()
	var willing := _find_button(shell.get_active_app_node(),"愿意一起做生意") if shell else null
	if not willing: return
	willing.pressed.emit()
	check(s.credits==1200 and s.people.xiaohu.willing,"原普通对话，不注资不改期")
	for i in 140:
		advance(s,1)
		if s.enterprise.pending(): break
		if not s.enterprise.founded.is_empty(): break
	await _frames()
	var accept := _find_button(shell.get_active_app_node(),"接受并出资")
	check(s.enterprise.pending() and accept!=null and int(s.enterprise.offer.partner)>0,"真实航运利润后生成有双方真实预算的有限邀约")
	if not accept: return
	accept.pressed.emit()
	var yes := _find_button(shell.get_active_app_node(),"确认")
	if not yes: return
	yes.pressed.emit()
	await _frames()
	for i in 10:
		if not s.enterprise.founded.is_empty(): break
		advance(s,1)
	var id := s.enterprise.founded
	var co := s.enterprise.company(s,id)
	check(co!=null and co.manager=="xiaohu" and s.equity.owners[id].has("player") and s.equity.owners[id].player<5000
		and s.equity.owners[id].has("xiaohu"),"自然成立两人实缴，玩家是少数持有人，不是经理")
	if not co: return
	for i in 200:
		advance(s,1)
		if co.paid>0: break
	var receipt := s.enterprise.dividend_receipt(s,id)
	var ref := "dividend/%s/%d" % [id,co.last_dividend]
	var a := _journal(s,"player",ref)
	var b := _journal(s,"xiaohu",ref)
	check(co.paid>0 and a.size()==1 and b.size()==1 and a[0].amount+b[0].amount==co.paid
		and receipt.get("rows",[]).size()==2 and co.realized>=co.paid and same_accounts(s),
		"自然受托经理首笔自动股息按原股份由企业付给两名真实持有人")
	if a.is_empty() or b.is_empty(): return
	var req := TabletOpenRequest.new(&"enterprise",&"link",id)
	req.page = &"money"
	shell._navigate(req)
	await _frames()
	var panel := shell.get_active_app_node() as EnterprisePanel
	if not panel: return
	_assert_bill(panel,[TabletReceipt.credits(a[0].amount),TabletReceipt.credits(b[0].amount),s.equity.title(&"xiaohu")])
	check(panel.find_child("Payout",true,false)==null,"能看实际分配的少数股东不是有派款权的经理")
	print("R26 SPLIT T=",s.clock.cycle," alloc=",receipt," shares=",s.equity.owners[id])
	var copy := RpgSaveStore.from_snapshot(RpgSaveStore.snapshot(s).data)
	if not copy.ok: return
	var changed: UniverseState = copy.state
	var before := changed.enterprise.dividend_receipt(changed,id,ref)
	# Isolated lawful share transfer API; this unlisted private firm has no secondhand trade UI.
	check(changed.equity.transfer(StringName(id),"xiaohu","bailu",1000)
		and changed.equity.owners[id].has("bailu") and changed.enterprise.dividend_receipt(changed,id,ref)==before,
		"后来持股人变化，旧支付仍是原真实收款者，不按现在股权倒推")
	check(changed.equity.transfer(StringName(id),"player","bailu",changed.equity.owners[id].player)
		and not changed.enterprise.can_read_dividends(changed,id) and changed.enterprise.dividend_receipt(changed,id,ref).is_empty(),
		"不是现任经理、持股人、受托人或控制者，不能通过凭条号浏览公司账")

	var prior_notice := TabletOpenRequest.new(&"enterprise",&"message",id)
	prior_notice.page = &"dividend"
	prior_notice.filter_id = StringName(ref)
	var restricted := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	restricted.setup(changed)
	root.add_child(restricted)
	await _frames()
	restricted._navigate(prior_notice)
	await _frames()
	var limited := restricted.get_active_app_node() as EnterprisePanel
	check(limited!=null and limited.selected!=id and limited.find_child("DividendBill",true,false)==null,
		"失去持股资格后，旧消息不会渗出任何原受领人姓名或账目")
	restricted.restore_time()
	restricted.queue_free()
	await process_frame
	_split_cases()

## E04：先锁定整数分红拆分的边界（等余数、零份额、公司股东、缺账户、余额不足）。
func _split_cases() -> void:
	var s := UniverseState.create_new(47)
	var service := s.enterprise
	var made := service.register(s, "player", "分红拆分核对", 1000, service.quote(s))
	check(made.ok, "建立分红拆分核对企业")
	if not made.ok:
		return
	var id: StringName = made.id
	var co := service.company(s, id)
	for name_text in ["alpha", "zeta", "beta"]:
		s.ledger.open(name_text)
	# 等余数：alpha 与 zeta 同余（0.6），按字符串 ID 升序先补 alpha；zeta 份额 0 不进分录。
	s.equity.owners[id] = {"alpha": 3000.0, "zeta": 3000.0, "beta": 4000.0}
	var seq := s.ledger.sequence
	var split := service._pay_dividend(s, co, 2)
	var alpha := s.ledger.journal.history("alpha")
	var zeta := s.ledger.journal.history("zeta")
	var beta := s.ledger.journal.history("beta")
	check(split.ok and s.ledger.sequence == seq + 2 and alpha.size() == 1 and beta.size() == 1
		and alpha[0].amount == 1 and beta[0].amount == 1 and zeta.is_empty(),
		"等余数按字符串 ID 升序补 1，零份额不产生分录")
	check(s.ledger.cash("alpha") == 1 and s.ledger.cash("beta") == 1 and s.ledger.cash("zeta") == 0
		and s.ledger.cash(id) == 998 and co.paid == 2 and int(co.payouts.get("alpha", 0)) == 1
		and int(co.payouts.get("zeta", -1)) == 0, "整数分配与到账、payouts 一致")
	# 公司股东：股息计入其 realized，不二次分配；余额不足或缺账户时整单拒绝、不部分结算。
	var holder_company: CompanyState = s.equity.companies.get("holding")
	if holder_company and not s.ledger.balances.has("holding"):
		s.ledger.open("holding")
	var holding_before := s.ledger.cash("holding")
	var realized_before := holder_company.realized if holder_company else 0
	s.equity.owners[id] = {"player": 5000.0, "holding": 5000.0}
	var company_part := service._pay_dividend(s, co, 100)
	check(company_part.ok and holder_company != null and holder_company.realized == realized_before + 50
		and s.ledger.cash("holding") == holding_before + 50 and s.ledger.cash("player") == 50
		and co.paid == 102, "公司股东股息入账并累计 realized")
	var before_seq := s.ledger.sequence
	var before_paid := co.paid
	s.equity.owners[id] = {"player": 9000.0, "ghost": 1000.0}
	var missing := service._pay_dividend(s, co, 100)
	check(not missing.ok and missing.reason == "股东账户不存在" and s.ledger.sequence == before_seq
		and co.paid == before_paid, "缺股东账户时拒绝且不写账")
	s.equity.owners[id] = {"player": 10000.0}
	var cash_before := s.ledger.cash(id)
	var over := service._pay_dividend(s, co, cash_before + 1)
	check(not over.ok and over.reason == "分红未入账" and s.ledger.sequence == before_seq
		and co.paid == before_paid and s.ledger.cash(id) == cash_before, "余额不足拒绝整单且不部分结算")

func _enterprise(id := "") -> EnterprisePanel:
	var current := current_scene
	var request := TabletOpenRequest.new(&"enterprise",&"link",id)
	if current is StationInterior:
		(current as StationInterior).open_tablet(&"enterprise","",request)
	elif current is GravityWellGround:
		(current as GravityWellGround).open_tablet(&"enterprise",false,{"request":request})
	else: return null
	await _frames()
	var shell := _tablet()
	if not shell: return null
	shell._navigate(request)
	await process_frame
	return shell.get_active_app_node() as EnterprisePanel

func _tab_enterprise(panel: EnterprisePanel,section: int) -> void:
	(panel.get_node("Tabs").get_child(section) as Button).pressed.emit()

func _confirm_enterprise(panel: EnterprisePanel) -> void:
	(panel.get_node("Confirm/Actions/Yes") as Button).pressed.emit()

func _find_button(node: Node,value: String) -> Button:
	for n in node.find_children("*","Button",true,false):
		var b := n as Button
		if b.text==value and b.is_visible_in_tree() and not b.disabled: return b
	return null

func _handover(s: UniverseState,panel: EnterprisePanel,co: CompanyState) -> bool:
	_tab_enterprise(panel,EnterprisePanel.Section.MEETINGS)
	var choose := panel.find_child("OpenManagerPicker",true,false) as Button
	if not choose or choose.disabled: return false
	choose.pressed.emit()
	var candidate := panel.find_child("Candidate_lingyin",true,false)
	if not candidate: return false
	var b := candidate.find_child("Appoint",true,false) as Button
	if not b or b.disabled: return false
	b.pressed.emit()
	if not panel.pending: return false
	_confirm_enterprise(panel)
	return co.manager=="lingyin" and s.equity.owners[co.id].get("player")==EquityGraph.TOTAL and co.auto_dividend

func _notices(s: UniverseState,reference: String) -> Array:
	return s.tablet.messages.entries.filter(func(row: Dictionary) -> bool: return row.get("economic_ref","")==reference)

func _times(s: UniverseState,co: CompanyState) -> Dictionary:
	return {"cycle":s.clock.cycle,"company":s.ledger.cash(co.id),"player":s.credits,"realized":co.realized,"paid":co.paid,
		"last":co.last_dividend,"sequence":s.ledger.sequence,"payout":co.payouts.duplicate(),"retained":s.enterprise.reserve(s,co)}
