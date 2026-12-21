extends "res://scripts/test/governance_test_kit.gd"

const SITE := ForgeCommerce.STATION
const BUYER := &"qiming_civil"
const SELLER := ForgeCommerce.OWNER
const COMPENSATION := 800
const SAVE := "user://facility_title_stock_guard.sav"


func _run() -> void:
	var mode := OS.get_environment("VOYAGER_STOCK_GUARD_STAGE")
	if mode == "resume":
		await _resume_pending()
	elif mode == "write" or mode.is_empty():
		await _manual_counter()
		_automatic_offer()
		_frozen_legacy_shape()
		_write_pending()
	else:
		check(false, "VOYAGER_STOCK_GUARD_STAGE 只接受 write 或 resume")
	done("facility_title_stock_guard/" + (mode if not mode.is_empty() else "run"))


func _write_pending() -> void:
	var s := _fixture()
	check(s.facilities.purchase_offer(s, &"player", SITE, BUYER, COMPENSATION).ok,
		"保存前建立真实未到期产权报价")
	if not _purchase_inputs(s):
		return
	check(s.facilities.current(SITE).active() and s.forge_commerce.phase == ForgeCommerce.Phase.PROCESSING,
		"保存前同时存在在途报价与已付款封存原料")
	check(RpgSaveStore.write(s, SAVE).ok, "写入独立进程继续的产权保护存档")


func _resume_pending() -> void:
	RpgSession.set_process(false)
	var loaded := RpgSession.continue_saved_game(SAVE)
	check(loaded.ok, "新进程通过正常继续入口读取产权保护存档")
	if not loaded.ok:
		return
	for i in 4:
		await process_frame
	RpgSession.set_process(false)
	var s := RpgSession.state
	check(RpgSession.dock_station(SITE) and s.docked_station_id == SITE,
		"读档后通过真实停靠入口靠泊三叉")
	var item := s.facilities.current(SITE)
	check(item != null and item.active() and s.forge_commerce.phase == ForgeCommerce.Phase.PROCESSING
		and s.facilities.title_transfer_block(s, SITE).contains("私有批次"),
		"独立进程保留在途报价、已付款原料和过户阻塞")
	if not item:
		return
	_time(s, item.answer_at)
	var before := _protected(s)
	s.facilities.advance(s)
	check(item.status == FacilityOffer.Status.OFFER and item.revised == 1 and before == _protected(s)
		and _money_rows(s, item).is_empty(),
		"读档后的自动答复周期仍不划款、不改产权或货物")
	_time(s, s.forge_commerce.due)
	s.forge_commerce.advance(s, s.clock.cycle)
	before = _protected(s)
	s.facilities.advance(s)
	check(s.forge_commerce.phase == ForgeCommerce.Phase.PRODUCT
		and item.status == FacilityOffer.Status.OFFER and before == _protected(s),
		"读档后成品未售仍不能自动过户")
	if not _sell_product(s):
		return
	s.facilities.advance(s)
	check(item.status == FacilityOffer.Status.TRANSFERRED
		and _title(s).owner == BUYER and _money_rows(s, item).size() == 1,
		"读档后正常售罄恢复合法过户且只付款一次")


func _fixture() -> UniverseState:
	var s := UniverseState.create_new()
	# Isolated civil fixture: eligibility, starting budget, and physically carried inputs.
	# Both the factory purchase and its sale below use their actual quote and ledger gates.
	var government := s.governance.governments[BUYER] as GovernmentState
	government.leader = &"player"
	var capital := s.governance.region(government.capital)
	s.ledger.external(capital.treasury,1000,"测试夹具：民用资产收购预算")
	s.current_well_id = ForgeCommerce.WELL
	s.docked_station_id = SITE
	s.cargo[ForgeCommerce.ORE] = 3
	s.cargo[ForgeCommerce.CELL] = 1
	return s


func _time(s: UniverseState,cycle: int) -> void:
	# Isolate transaction ordering; no unrelated simulation callbacks add purchases or taxes.
	s.clock.cycle = cycle
	s.clock.seconds = cycle * GameClock.PERIOD
	s.ledger.cycle = cycle


func _title(s: UniverseState) -> FacilityTitle:
	return s.facilities.titles[SITE] as FacilityTitle


func _protected(s: UniverseState) -> Array:
	var deed := _title(s)
	var plant := s.forge_commerce
	return [deed.owner,deed.serial,deed.source,s.get_station_operator(SITE),s.governance.region(ForgeCommerce.WELL).holder,
		s.ledger.sequence,s.ledger.balances.duplicate(),s.cargo.duplicate(),plant.phase,plant.owned_inputs.duplicate(),plant.owned_output,
		s.forge_refit.phase,s.ledger.cash(PublicForgeRefit.ESCROW)]


func _money_rows(s: UniverseState,offer: FacilityOffer) -> Array:
	return s.ledger.journal.history(String(SELLER)).filter(func(row: Dictionary) -> bool: return row.ref==offer.case_ref())


func _purchase_inputs(s: UniverseState) -> bool:
	var quote := s.forge_commerce.input_quote(s)
	var paid: bool = quote.ok and s.forge_commerce.accept_inputs(s,quote.signature).ok
	check(paid and s.forge_commerce.phase==ForgeCommerce.Phase.PROCESSING
		and s.forge_commerce.owned_inputs==ForgeCommerce.INPUTS,"原企业通过真实原料报价付款并取得批料")
	return paid


func _sell_product(s: UniverseState) -> bool:
	var quote := s.forge_commerce.product_quote(s)
	var sold: bool = quote.ok and s.forge_commerce.deliver_output(s,quote.signature).ok
	check(sold and s.forge_commerce.owned_output==0 and s.cargo_qty(ForgeCommerce.OUTPUT)==ForgeCommerce.OUTPUT_QTY
		and s.facilities.title_transfer_block(s,SITE).is_empty(),"真实成品交易完成后才解除保护")
	return sold


func _manual_counter() -> void:
	var s := _fixture()
	var shell := load("res://scene/ui/component/tablet/tablet_shell.tscn").instantiate() as TabletShell
	shell.setup(s,{"station_id":SITE,"allow_trade":true,"initial_app":&"trade"})
	root.add_child(shell)
	shell.select_app(&"trade")
	await process_frame
	var app := shell.get_active_app_node() as TradePanel
	if app and app._title_desk:
		_manual_at_desk(s,app._title_desk)
	else:
		check(false,"原交易所展示产权登记工作台")
	shell.restore_time()
	shell.queue_free()
	await process_frame


func _manual_at_desk(s: UniverseState,desk: FacilityTitleDesk) -> void:
	desk.get_node("%Expand").button_pressed = true
	var buyers := desk.get_node("%Buyer") as OptionButton
	for i in buyers.item_count:
		if buyers.get_item_metadata(i)==BUYER:
			buyers.select(i)
			buyers.item_selected.emit(i)
			break
	check(buyers.get_selected_metadata()==BUYER and desk.get_node("%TransferTerms").is_visible_in_tree(),
		"实际表单列出合法买家和运营、治权及无主动转卖说明")
	if buyers.get_selected_metadata()!=BUYER: return
	var amount := desk.get_node("%Amount") as SpinBox
	amount.value = 500
	desk.get_node("%Offer").pressed.emit()
	var item := s.facilities.current(SITE)
	check(item and item.active(),"在批次开始前，通过真实表单发出收购")
	if not item: return
	_time(s,item.answer_at)
	s.facilities.advance(s)
	var accept := desk.get_node("%Accept") as Button
	check(item.status==FacilityOffer.Status.COUNTER and accept.is_visible_in_tree() and not accept.disabled,
		"实际卖方还价，起初可确认")
	var rev := item.revised
	if not _purchase_inputs(s): return
	var before := _protected(s)
	check(accept.disabled and not s.facilities.purchase_offer(s,&"player",SITE,BUYER,COMPENSATION).ok
		and String(desk.get_node("%Reason").text).contains("私有批次"),"付款领料后冻结提交与接受")
	accept.pressed.emit()
	check(before==_protected(s) and item.status==FacilityOffer.Status.COUNTER and _money_rows(s,item).is_empty(),
		"在途还价遇到已付款原料：旧确认不划款、不改产权或货物")
	_time(s,s.forge_commerce.due)
	s.forge_commerce.advance(s,s.clock.cycle)
	s.market_changed.emit()
	before = _protected(s)
	check(s.forge_commerce.phase==ForgeCommerce.Phase.PRODUCT and accept.disabled and
		not s.facilities.respond(s,&"player",SITE,item.id,rev,true).ok and before==_protected(s),
		"已加工但未售，仍不能经交易域绕过确认")
	if not _sell_product(s): return
	before = _protected(s)
	check(not accept.disabled,"正式出售后恢复此前未到期报价的确认")
	accept.pressed.emit()
	var rows := _money_rows(s,item)
	check(rows.size()==1 and rows[0].amount==COMPENSATION and _title(s).owner==BUYER
		and _title(s).serial==int(before[1])+1 and _title(s).source==item.case_ref()
		and s.get_station_operator(SITE)==before[3] and s.governance.region(ForgeCommerce.WELL).holder==before[4]
		and s.forge_refit.phase==before[11] and s.ledger.cash(PublicForgeRefit.ESCROW)==before[12] and same_accounts(s),
		"正式售罄后正常完成单笔补偿与过户，运营、治权和公共工程资金均不动")


func _automatic_offer() -> void:
	var s := _fixture()
	check(s.facilities.purchase_offer(s,&"player",SITE,BUYER,COMPENSATION).ok,
		"在批次开始前建立达到自动签署条件的既有报价")
	var item := s.facilities.current(SITE)
	if not item or not _purchase_inputs(s): return
	var revision := item.revised
	_time(s,item.answer_at)
	var before := _protected(s)
	s.facilities.advance(s)
	check(item.status==FacilityOffer.Status.OFFER and item.revised==revision and before==_protected(s)
		and _money_rows(s,item).is_empty(),"到达自动答复时仍有已付原料：继续等待，无付款或过户")
	s.forge_commerce.advance(s,s.clock.cycle)
	before = _protected(s)
	s.facilities.advance(s)
	check(s.forge_commerce.phase==ForgeCommerce.Phase.PRODUCT and item.status==FacilityOffer.Status.OFFER
		and item.revised==revision and before==_protected(s),"成品仍未出售，自动签署同样不动")
	if not _sell_product(s): return
	s.facilities.advance(s)
	check(item.status==FacilityOffer.Status.TRANSFERRED and _title(s).owner==BUYER and _money_rows(s,item).size()==1,
		"货物出售且旧报价未过期时恢复合法自动签署")
	before = _protected(s)
	s.facilities.advance(s)
	check(before==_protected(s) and _money_rows(s,item).size()==1,"同一报价后续周期不重复付款")


func _frozen_legacy_shape() -> void:
	var s := _fixture()
	if not _purchase_inputs(s): return
	# Reproduce already-frozen historic state without forcing any recovery in production.
	_title(s).owner = &"qiming_commerce"
	var before := _protected(s)
	s.facilities.advance(s)
	check(s.facilities.title_transfer_block(s,SITE).contains("暂停") and before==_protected(s),
		"旧状态的已付批次继续保留，不暗改产权、挪库存或退款")
