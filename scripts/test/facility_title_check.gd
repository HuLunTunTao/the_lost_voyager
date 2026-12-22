extends "res://scripts/test/governance_test_kit.gd"

const Rules := preload("res://scripts/test/civil_economic_invariants.gd")
const SITE := &"forge_station"
const REGION := &"amber_forge"
const TEMP := "user://facility_title_policy_v4.sav"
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
	var required_sites := FacilityRegistry.ASSETS.keys().filter(func(site) -> bool: return s.get_station(site) != null)
	var title_errors := Rules.titles(s.facilities.titles, required_sites)
	check(title_errors.is_empty(), "每处已存在的试点厂房恰有一份有效产权登记：" + ";".join(title_errors))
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
	(desk.get_node("%Expand") as Button).button_pressed = true
	check(buyer.item_count==0 and not (desk.get_node("%Draft") as Control).is_visible_in_tree()
		and not (desk.get_node("%Decision") as Control).is_visible_in_tree()
		and String(desk.get_node("%Reason").text).contains("不开放该资产产权过户")
		and String(desk.get_node("%TransferTerms").text).contains("不可逆停用"),
		"真实产权登记只读，并明确当前 MVP 不开放过户及其原因")
	var before := [seed_title.owner,seed_title.serial,s.ledger.sequence,s.ledger.cash(String(company)),
		s.ledger.cash(String(seller)),s.get_station_operator(SITE),s.governance.region(REGION).holder]
	var direct := s.facilities.purchase_offer(s,&"player",SITE,company,800)
	check(not direct.ok and String(direct.reason).contains("不开放")
		and not s.facilities.purchase_offer(s,&"xingjian",SITE,company,500).ok
		and s.facilities.current(SITE)==null and before==[seed_title.owner,seed_title.serial,s.ledger.sequence,
			s.ledger.cash(String(company)),s.ledger.cash(String(seller)),s.get_station_operator(SITE),s.governance.region(REGION).holder],
		"即使买方资金和签署资格充分，也不能发起会进入不可逆停用的新过户")

	# 兼容已经存在的在途旧报价：存档保留，到期处理时无付款、无过户地关闭。
	var item := FacilityOffer.new()
	item.id = s.facilities.next_id
	s.facilities.next_id += 1
	item.station = SITE
	item.seller = seller
	item.buyer = company
	item.awaiting = seller
	item.title_serial = seed_title.serial
	item.compensation = 800
	item.answer_at = s.clock.cycle+2
	item.deadline = s.clock.cycle+10
	item.note = "测试旧格式在途产权报价"
	s.facilities.offers.push_front(item)
	check(RpgSaveStore.write(s,TEMP).ok,"旧格式在途报价可随当前存档保留")
	var second := RpgSaveStore.read(TEMP)
	check(second.ok and second.state.facilities.current(SITE).id==item.id,
		"独立读回保留在途旧报价及其产权版本")
	await _close(view)
	if not second.ok:
		done("facility_title")
		return
	s = second.state
	var loaded_item := s.facilities.current(SITE)
	var loaded_title := s.facilities.titles[SITE] as FacilityTitle
	var money_b := s.ledger.cash(String(company))
	var money_s := s.ledger.cash(String(seller))
	var blocked := Rules.cash_point(s.ledger)
	s.facilities.advance(s)
	var blocked_errors := Rules.no_payment(blocked, Rules.cash_point(s.ledger))
	check(blocked_errors.is_empty(), "受保护产权报价关闭时不能改写任何账户：" + ";".join(blocked_errors))
	check(loaded_item.status==FacilityOffer.Status.EXPIRED and loaded_title.owner==seller
		and loaded_title.serial==int(before[1]) and s.ledger.cash(String(company))==money_b
		and s.ledger.cash(String(seller))==money_s
		and not s.ledger.journal.history(String(company)).any(func(row: Dictionary) -> bool: return row.ref==loaded_item.case_ref()),
		"旧格式在途报价到期只关闭，不付款、不改产权、运营或治权")
	var alternate := GOV if region_before != GOV else &"iron_civil"
	check(s.governance.force_transfer(s,REGION,alternate) and s.governance.region(REGION).holder==alternate
		and s.facilities.titles[SITE].owner==seller,
		"另行法定交接不会改变原登记产权，也不会因此开放过户")
	check(RpgSaveStore.write(s,TEMP).ok,"关闭旧报价后的状态可保存")
	var third := RpgSaveStore.read(TEMP)
	check(third.ok and third.state.facilities.titles[SITE].owner==seller
		and third.state.facilities.current(SITE).status==FacilityOffer.Status.EXPIRED,
		"读档后仍保持只读产权和已关闭旧报价，不恢复交易")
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
