extends "res://scripts/test/supply_route_test_kit.gd"

## 三叉（forge）系列共享夹具：forge_commerce / public_forge_refit / private_batch_shipyard / managed_dividend 共用。
## 具体用例的 _run、阶段函数与断言留在各自脚本。

const CASH_OWNER := ForgeCommerce.OWNER
const CASH_EARNED := ForgeCommerce.EARNED

func _open_desk(trade: TradePanel) -> ForgeCommerceDesk:
	var desk := trade._forge_desk
	check(desk!=null and desk.is_visible_in_tree(),"真实三叉大宗交易页内独立的私有批次柜台")
	if desk:
		var expand := desk.get_node("%Expand") as Button
		expand.button_pressed = true
	return desk

func _reopen_desk() -> ForgeCommerceDesk:
	if current_scene is StationInterior:
		(current_scene as StationInterior)._open_trade_panel()
		await _frames()
	var tablet := _tablet()
	var trade := tablet.get_active_app_node() as TradePanel if tablet else null
	check(trade!=null,"实际非步行站接入的平板在存档恢复后重新打开贸易页")
	return _open_desk(trade) if trade else null

func _button_checkout(desk: ForgeCommerceDesk) -> bool:
	var confirm := desk.get_node("%Confirm") as Button
	(desk.get_node("%Action") as Button).pressed.emit()
	if desk._signed.is_empty() or confirm.disabled: return false
	confirm.pressed.emit()
	return (desk.get_node("%Feedback") as Label).visible

func _buy_private(s: UniverseState,desk: ForgeCommerceDesk) -> bool:
	var pilot := s.forge_commerce
	var offer := pilot.product_quote(s)
	check(offer.ok and offer.receipt.gross<=s.credits,"用户拥有实际信用点和货舱可支付整批公司商品")
	if not offer.ok: return false
	var funds := s.credits
	var firm := s.ledger.cash(CASH_OWNER)
	var earned := s.ledger.cash(CASH_EARNED)
	var total := s.ledger.net
	var before := _public(s)
	var units := s.cargo_qty(PART)
	var success := _button_checkout(desk)
	var receipt := pilot.last_sale
	var book := _journal(s,String(CASH_OWNER),receipt.get("ref",""))
	var retained := _journal(s,CASH_EARNED,receipt.get("ref",""))
	check(success and pilot.phase==ForgeCommerce.Phase.INPUTS and s.cargo_qty(PART)==units+3 \
		and s.credits==funds-receipt.gross and s.ledger.net==total and s.ledger.cash(CASH_OWNER)==firm \
		and s.ledger.cash(CASH_EARNED)==earned+receipt.net and _public(s)==before \
		and _valid_tax(s,receipt) and book.size()==2 and retained.size()==1 \
		and book.any(func(row: Dictionary) -> bool: return row.src=="player" and row.dst==CASH_OWNER and row.amount==receipt.net) \
		and retained[0].src==CASH_OWNER and retained[0].dst==CASH_EARNED,
		"私有成交只从实际玩家支付，经营方收款后专账划转一次，单税，无公共货物")
	print("FORGE ACTUAL SALE ",JSON.stringify(receipt))
	var mark := s.ledger.sequence
	check(not pilot.deliver_output(s,offer.signature).ok and s.ledger.sequence==mark,"重放原实际购买单不重付")
	return success and pilot.phase==ForgeCommerce.Phase.INPUTS

func _valid_tax(s: UniverseState, receipt: Dictionary) -> bool:
	var rows := _journal(s,s.governance.region(ForgeCommerce.WELL).treasury,receipt.ref)
	return receipt.tax>0 and receipt.gross-receipt.tax==receipt.net and rows.size()==1 and rows[0].amount==receipt.tax \
		and rows[0].src==receipt.from and rows[0].reason=="商品税 · 地方留存"

func _public(s: UniverseState) -> Array:
	var market := s.market_for(FORGE)
	return [market.stock_of(ORE),market.stock_of(CELL),market.stock_of(PART),s.supply.procurement,
		s.ledger.cash(CivilianSupply.CONTRACT_ACCOUNT),s.supply.trace_seq,s.supply.plant.batches,
		s.governance.region(ForgeCommerce.WELL).activity.sales,s.governance.region(ForgeCommerce.WELL).activity.units]
