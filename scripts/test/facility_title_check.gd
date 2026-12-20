extends "res://scripts/test/governance_test_kit.gd"

const SITE := &"forge_station"
const REGION := &"amber_forge"
const TEMP := "user://facility_title_replay_v4.sav"
const GOV := &"qiming_civil"

func _run() -> void:
	var path := OS.get_environment("VOYAGER_AUTHENTIC_V3")
	if path.is_empty():
		check(false,"需要旧游戏 v3 写出的真实存档")
		done("facility_title")
		return
	var hash := FileAccess.get_sha256(path)
	var legacy := RpgSaveStore.read(path)
	check(legacy.ok and legacy.get("migrated_from",0)==3 and FileAccess.get_sha256(path)==hash,
		"真实 v3 继续，旧盘不被修改：" + legacy.get("reason",""))
	if not legacy.ok:
		done("facility_title")
		return
	var s: UniverseState = legacy.state
	var seed_title := s.facilities.titles.get(SITE) as FacilityTitle
	check(seed_title and seed_title.owner==&"red_iron_mining" and seed_title.serial==1,"产权从定义迁移，不从当前治权或运营股权推断")
	check(s.people.size()>=14 and PersonDirectory.validate(s).is_empty() and PersonDirectory.for_interactable(&"npc_xingjian")== "xingjian",
		"真实交互、初始政府、任务和企业引用共享人物目录")
	var company := charter_company(s,"民用厂房投资")
	s.ledger.external(String(company),2000,"测试收购预算")
	var seller := seed_title.owner
	var region_before := s.governance.region(REGION).holder
	var operator_before := s.get_station_operator(SITE)
	var view := await _trade(s)
	var desk := view._title_desk
	check(desk and desk.visible,"真实平板交易所展示民用产权登记")
	if not desk:
		done("facility_title")
		return
	var buyer := desk.get_node("%Buyer") as OptionButton
	for idx in buyer.item_count:
		if buyer.get_item_metadata(idx)==company:
			buyer.select(idx)
			buyer.item_selected.emit(idx)
			break
	check(buyer.get_selected_metadata()==company,"真实买方切换到本次投资主体")
	var open := desk.get_node("%Expand") as Button
	open.button_pressed = true
	var form := desk.get_node("%Amount") as SpinBox
	form.value = 30
	check(not s.facilities.purchase_offer(s,&"xingjian",SITE,company,500).ok,"其他角色不能冒签")
	(desk.get_node("%Offer") as Button).pressed.emit()
	advance(s,2)
	check(s.facilities.current(SITE).status==FacilityOffer.Status.REJECTED and seed_title.owner==seller,
		"卖方拒绝独立发生，不改产权")
	form.value = 500
	(desk.get_node("%Offer") as Button).pressed.emit()
	advance(s,2)
	var latest := s.facilities.current(SITE)
	check(latest.status==FacilityOffer.Status.COUNTER and latest.compensation==800 and seed_title.owner==seller
		and (desk.get_node("%Accept") as Button).visible,"卖方还价未付款，实际面板呈现等待买方决定")
	check(not s.facilities.respond(s,&"player",SITE,latest.id,latest.revised-1,true).ok,"旧版本报价不可接受")
	check(RpgSaveStore.write(s,TEMP).ok,"将等待授权补偿的中间状态保存")
	var second := RpgSaveStore.read(TEMP)
	check(second.ok and second.state.facilities.current(SITE).revised==latest.revised,"v4 还价状态和签署顺序可恢复")
	await _close(view)
	if not second.ok:
		done("facility_title")
		return
	s = second.state
	view = await _trade(s)
	desk = view._title_desk
	(desk.get_node("%Expand") as Button).button_pressed = true
	var money_b := s.ledger.cash(String(company))
	var money_s := s.ledger.cash(String(seller))
	var stock := s.market_for(SITE).entries.duplicate(true)
	var shares := s.equity.owners.duplicate(true)
	latest = s.facilities.current(SITE)
	var accepted_revision := latest.revised
	(desk.get_node("%Accept") as Button).pressed.emit()
	var deed: FacilityTitle = s.facilities.titles[SITE]
	check(latest.status==FacilityOffer.Status.TRANSFERRED and deed.owner==company and deed.serial==2 and deed.source==latest.case_ref(),
		"实际 UI 书面接受后才登记新产权、产权来源和版次")
	check(s.ledger.cash(String(company))==money_b-800 and s.ledger.cash(String(seller))==money_s+800 and same_accounts(s),
		"同一游戏总账支付 800 Cr，余额守恒")
	var rows := s.ledger.journal.history(String(company)).filter(func(row: Dictionary) -> bool: return row.ref==latest.case_ref())
	check(rows.size()==1 and rows[0].amount==800 and s.reputation.rating(seller,company)>0,"单笔可核对补偿及归因信誉")
	check(s.get_station_operator(SITE)==operator_before and s.governance.region(REGION).holder==region_before
		and s.market_for(SITE).entries==stock and s.equity.owners==shares,"过户不接管站点、治权、货物或股权")
	var alternate := GOV if region_before != GOV else &"iron_civil"
	check(s.governance.force_transfer(s,REGION,alternate) and s.governance.region(REGION).holder==alternate
		and s.facilities.titles[SITE].owner==company,"另行法定交接不会没收私人产权")
	check(RpgSaveStore.write(s,TEMP).ok,"落盘已完成的合法产权转让")
	var third := RpgSaveStore.read(TEMP)
	check(third.ok and third.state.facilities.titles[SITE].owner==company,"产权可再次跨读盘保留")
	if third.ok:
		var resumed: UniverseState = third.state
		check(not resumed.facilities.respond(resumed,&"player",SITE,latest.id,accepted_revision,true).ok
			and resumed.ledger.cash(String(company))==money_b-800 and same_accounts(resumed),"重放旧答复不重复扣款")
	await _close(view)
	for suffix in ["",".bak"]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TEMP+suffix))
	done("facility_title")

func _trade(s: UniverseState) -> TradePanel:
	s.current_well_id = s.station_well(SITE)
	s.docked_station_id = SITE
	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s,{"station_id":SITE,"allow_trade":true,"initial_app":&"trade"})
	root.add_child(shell)
	shell.select_app(&"trade")
	await process_frame
	return shell.get_active_app_node() as TradePanel

func _close(_panel: TradePanel) -> void:
	for node in root.get_children():
		if node is TabletShell:
			node.restore_time()
			node.queue_free()
	await process_frame
