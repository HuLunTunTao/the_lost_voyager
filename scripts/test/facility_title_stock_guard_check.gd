extends "res://scripts/test/governance_test_kit.gd"

const SITE := ForgeCommerce.STATION
const BUYER := &"qiming_civil"
const SELLER := ForgeCommerce.OWNER
const COMPENSATION := 800
const SAVE := "user://facility_title_stock_guard.sav"


func _run() -> void:
	var mode := OS.get_environment("VOYAGER_STOCK_GUARD_STAGE")
	if mode == "resume":
		await _resume_legacy_offer()
	elif mode == "write" or mode.is_empty():
		_protected_assets()
		_frozen_legacy_shape()
		_write_legacy_offer()
	else:
		check(false, "VOYAGER_STOCK_GUARD_STAGE 只接受 write 或 resume")
	done("facility_title_stock_guard/" + (mode if not mode.is_empty() else "run"))


func _fixture() -> UniverseState:
	var s := UniverseState.create_new()
	# Isolated civil fixture: eligibility, starting budget, and physically carried inputs.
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
	check(sold and s.forge_commerce.owned_output==0 and s.cargo_qty(ForgeCommerce.OUTPUT)==ForgeCommerce.OUTPUT_QTY,
		"原产权与运营未变时，真实成品仍可正常交付")
	return sold


func _protected_assets() -> void:
	var s := _fixture()
	var before := _protected(s)
	var offered := s.facilities.purchase_offer(s,&"player",SITE,BUYER,COMPENSATION)
	check(not offered.ok and String(offered.reason).contains("不开放")
		and s.facilities.buyers(s,SITE).is_empty() and s.facilities.current(SITE)==null and before==_protected(s),
		"未结清库存之外，当前 MVP 也不允许发起会永久停用柜台的新过户")
	if not _purchase_inputs(s):
		return
	before = _protected(s)
	offered = s.facilities.purchase_offer(s,&"player",SITE,BUYER,COMPENSATION)
	check(not offered.ok and before==_protected(s),
		"已付款封存原料期间仍无任何产权、账户或货物副作用")
	_time(s,s.forge_commerce.due)
	s.forge_commerce.advance(s,s.clock.cycle)
	check(s.forge_commerce.phase==ForgeCommerce.Phase.PRODUCT and _title(s).owner==SELLER,
		"原制造不受只读产权登记影响并继续完成")
	_sell_product(s)
	check(_title(s).owner==SELLER and s.facilities.current(SITE)==null and same_accounts(s),
		"成品正常售出后仍不开放后排产权过户")


func _legacy_offer(s: UniverseState) -> FacilityOffer:
	var item := FacilityOffer.new()
	item.id = s.facilities.next_id
	s.facilities.next_id += 1
	item.station = SITE
	item.seller = SELLER
	item.buyer = BUYER
	item.awaiting = SELLER
	item.title_serial = _title(s).serial
	item.compensation = COMPENSATION
	item.answer_at = s.clock.cycle+2
	item.deadline = s.clock.cycle+10
	item.note = "测试旧格式在途产权报价"
	s.facilities.offers.push_front(item)
	return item


func _write_legacy_offer() -> void:
	var s := _fixture()
	var item := _legacy_offer(s)
	check(item.active() and RpgSaveStore.write(s, SAVE).ok,
		"保存前建立真实旧格式在途产权报价")


func _resume_legacy_offer() -> void:
	RpgSession.set_process(false)
	var loaded := RpgSession.continue_saved_game(SAVE)
	check(loaded.ok, "新进程通过正常继续入口读取旧格式在途报价")
	if not loaded.ok:
		return
	for i in 4:
		await process_frame
	RpgSession.set_process(false)
	var s := RpgSession.state
	check(RpgSession.dock_station(SITE) and s.docked_station_id==SITE,
		"读档后通过真实停靠入口靠泊三叉")
	var item := s.facilities.current(SITE)
	check(item!=null and item.active() and s.facilities.title_transfer_block(s,SITE).contains("不开放")
		and s.facilities.buyers(s,SITE).is_empty(),
		"独立进程保留旧在途报价，但当前登记规则明确只读")
	if not item:
		return
	_time(s,item.answer_at)
	var before := _protected(s)
	s.facilities.advance(s)
	check(item.status==FacilityOffer.Status.EXPIRED and before==_protected(s)
		and _money_rows(s,item).is_empty(),
		"旧在途报价到期只关闭，不划款、不改产权、运营、治权或货物")
	var private := s.facilities.purchase_offer(s,&"player",SITE,BUYER,COMPENSATION)
	check(not private.ok and s.facilities.current(SITE)==item and item.status==FacilityOffer.Status.EXPIRED,
		"关闭旧报价后也不能重新发起新过户")


func _frozen_legacy_shape() -> void:
	var s := _fixture()
	if not _purchase_inputs(s):
		return
	# Reproduce already-frozen historic state without forcing any recovery in production.
	_title(s).owner = &"qiming_commerce"
	var before := _protected(s)
	s.facilities.advance(s)
	check(s.facilities.title_transfer_block(s,SITE).contains("暂停") and before==_protected(s),
		"历史已过户冻结档继续保留，不暗改产权、挪库存或退款")
